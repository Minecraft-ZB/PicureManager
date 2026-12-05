package com.qubaobao.picturemanager

import android.accessibilityservice.AccessibilityService
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo

/**
 * STRICTLY READ-ONLY AccessibilityService:
 * Watches WeChat / WeCom across all interactive windows of those two packages:
 *   1. Chat EditText input (typing & keyboard voice dictation)
 *   2. WeChat slide-up "转文字" voice-to-text overlay window (EditText OR TextView preview)
 *   3. Newest unseen text / transcribed voice message bubbles at the bottom of active chat
 * NEVER performs any clicks, gestures, text injection, or automated sending (zero WeChat ban risk).
 */
class WeChatInputWatcherService : AccessibilityService() {

    companion object {
        private val WATCHED_PACKAGES = setOf("com.tencent.mm", "com.tencent.wework")
        private val TIME_OR_VOICE_LEN_REGEX = Regex(
            "^(\\d{1,2}:\\d{2}|\\d+[\"”秒']|昨天.*|前天.*|星期.*|\\d{4}年.*|上午.*|下午.*|凌晨.*|晚上.*)$"
        )
        private val UI_NOISE_EXACT = setOf(
            "发送", "发送文字", "发送原语音", "原语音", "按住 说话", "按住说话", "松开 结束",
            "松开发送", "松开取消", "松开转文字", "上滑取消", "取消", "滑到这里取消",
            "转文字", "滑到这里转文字", "语音转文字", "文", "语音", "表情", "微信", "通讯录",
            "发现", "我", "已读", "未读", "撤回了一条消息", "正在转换...", "正在识别...",
            "正在识别", "识别中...", "转文字中...", "转换失败", "转文字失败", "没有听清楚",
            "说话时间太短", "说完了", "轻触编辑", "点击编辑", "点击重听", "语音已转文字",
            "语音输入", "切换语言", "普通话", "粤语", "英语"
        )
        private val VOICE_OVERLAY_MARKERS = setOf(
            "发送文字", "发送原语音", "滑到这里转文字", "松开转文字", "转文字",
            "正在转换...", "正在识别...", "正在识别", "轻触编辑", "滑到这里取消"
        )

        @Volatile
        var isConnected: Boolean = false
            private set

        @Volatile
        var lastRawInput: String = ""
            private set

        @Volatile
        var lastInputTimeMs: Long = 0L
            private set

        @Volatile
        var listener: ((String) -> Unit)? = null

        fun isEnabledInSettings(ctx: Context): Boolean {
            val enabled = Settings.Secure.getString(
                ctx.contentResolver,
                Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES
            ) ?: return false
            val target = "${ctx.packageName}/${WeChatInputWatcherService::class.java.name}"
            val shortTarget = "${ctx.packageName}/.${WeChatInputWatcherService::class.java.simpleName}"
            return enabled.split(':').any { it.equals(target, true) || it.equals(shortTarget, true) }
        }
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private var scanRunnable: Runnable? = null
    private val seenBubbles = LinkedHashSet<String>()
    private var lastEmittedEditText: String = ""
    private var lastEmittedVoiceOverlay: String = ""

    override fun onServiceConnected() {
        super.onServiceConnected()
        isConnected = true
    }

    override fun onDestroy() {
        isConnected = false
        scanRunnable?.let { mainHandler.removeCallbacks(it) }
        super.onDestroy()
    }

    override fun onInterrupt() {
        // No-op
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        if (event == null) return
        val pkg = event.packageName?.toString() ?: return
        if (pkg !in WATCHED_PACKAGES) return

        when (event.eventType) {
            AccessibilityEvent.TYPE_VIEW_TEXT_CHANGED -> {
                val text = extractEditText(event)
                if (text.isNullOrBlank()) {
                    // User cleared WeChat's own EditText -> allow future fresh typing of same text
                    lastEmittedEditText = ""
                } else {
                    emitCandidate(text, SourceKind.EDIT_TEXT)
                }
            }
            AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED,
            AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED -> {
                scheduleWindowScan()
            }
        }
    }

    private fun scheduleWindowScan() {
        scanRunnable?.let { mainHandler.removeCallbacks(it) }
        val r = Runnable { scanActiveWeChatWindows() }
        scanRunnable = r
        mainHandler.postDelayed(r, 260)
    }

    private enum class SourceKind { EDIT_TEXT, VOICE_OVERLAY, CHAT_BUBBLE }

    private fun collectTargetRoots(): List<AccessibilityNodeInfo> {
        val roots = ArrayList<AccessibilityNodeInfo>(4)
        try {
            val winList = windows
            if (!winList.isNullOrEmpty()) {
                for (w in winList) {
                    val r = try { w.root } catch (_: Exception) { null } ?: continue
                    val pkg = r.packageName?.toString().orEmpty()
                    if (pkg in WATCHED_PACKAGES) {
                        roots.add(r)
                    } else {
                        recycleSafe(r)
                    }
                }
            }
        } catch (_: Exception) {
        }
        if (roots.isEmpty()) {
            val active = try { rootInActiveWindow } catch (_: Exception) { null }
            if (active != null) {
                val pkg = active.packageName?.toString().orEmpty()
                if (pkg in WATCHED_PACKAGES) {
                    roots.add(active)
                } else {
                    recycleSafe(active)
                }
            }
        }
        return roots
    }

    private fun scanActiveWeChatWindows() {
        val roots = collectTargetRoots()
        if (roots.isEmpty()) return

        val ownedNodes = ArrayList<AccessibilityNodeInfo>(128)
        ownedNodes.addAll(roots)

        try {
            val editTexts = mutableListOf<String>()
            val voiceOverlayTexts = mutableListOf<String>()
            var sawAnyEditTextNode = false
            var hasChatBarMarker = false
            var hasVoiceOverlayMarker = false
            var chatListNode: AccessibilityNodeInfo? = null

            fun walkWindow(node: AccessibilityNodeInfo, depth: Int, insideList: Boolean) {
                if (depth > 18) return
                val cls = node.className?.toString().orEmpty()
                val txt = node.text?.toString()?.trim().orEmpty()
                val desc = node.contentDescription?.toString()?.trim().orEmpty()

                val isList = cls.contains("RecyclerView") || cls.contains("ListView")
                if (isList && node.childCount > 0 && chatListNode == null) {
                    chatListNode = node
                }
                val nowInsideList = insideList || isList

                if (cls.contains("EditText", ignoreCase = true) && !node.isPassword) {
                    sawAnyEditTextNode = true
                    hasChatBarMarker = true
                    if (isMeaningfulMessage(txt)) editTexts.add(txt)
                }
                if (txt in VOICE_OVERLAY_MARKERS || desc in VOICE_OVERLAY_MARKERS) {
                    hasVoiceOverlayMarker = true
                }
                if (txt == "按住 说话" || txt == "按住说话" || txt == "发送" ||
                    desc.contains("切换到按住说话") || desc.contains("切换到键盘")
                ) {
                    hasChatBarMarker = true
                }
                // Only collect non-list TextViews for the slide-up voice-to-text overlay so old chat messages never pollute it!
                if (!nowInsideList && cls.contains("TextView", ignoreCase = true) && !node.isPassword && isMeaningfulMessage(txt)) {
                    voiceOverlayTexts.add(txt)
                }

                for (i in 0 until node.childCount) {
                    val ch = node.getChild(i) ?: continue
                    ownedNodes.add(ch)
                    walkWindow(ch, depth + 1, nowInsideList)
                }
            }

            for (root in roots) {
                walkWindow(root, 0, false)
            }

            // Reset stale EditText dedupe once WeChat's input box is genuinely empty
            if (sawAnyEditTextNode && editTexts.isEmpty()) {
                lastEmittedEditText = ""
            }
            if (!hasVoiceOverlayMarker) {
                lastEmittedVoiceOverlay = ""
            }

            // 1. Live EditText (typing, keyboard voice dictation, or editable voice-to-text preview)
            val liveInput = editTexts.lastOrNull()
            if (!liveInput.isNullOrBlank()) {
                emitCandidate(liveInput, SourceKind.EDIT_TEXT)
                return
            }

            // 2. WeChat slide-up voice-to-text overlay rendered as TextView (often in a separate interactive window!)
            if (hasVoiceOverlayMarker && voiceOverlayTexts.isNotEmpty()) {
                val best = voiceOverlayTexts.maxByOrNull { it.length }
                if (!best.isNullOrBlank()) {
                    emitCandidate(best, SourceKind.VOICE_OVERLAY)
                    return
                }
            }

            // 3. Newest unseen text or voice-transcribed message bubbles in last 4 chat rows
            val listNode = chatListNode
            if (hasChatBarMarker && listNode != null) {
                val bubbleTexts = mutableListOf<String>()
                fun collectLeafTexts(n: AccessibilityNodeInfo, d: Int) {
                    if (d > 12) return
                    val c = n.className?.toString().orEmpty()
                    if (c.contains("TextView", ignoreCase = true) && !n.isPassword) {
                        val t = n.text?.toString()?.trim().orEmpty()
                        if (isMeaningfulMessage(t)) {
                            bubbleTexts.add(t)
                        }
                    }
                    for (i in 0 until n.childCount) {
                        val ch = n.getChild(i) ?: continue
                        ownedNodes.add(ch)
                        collectLeafTexts(ch, d + 1)
                    }
                }
                val startIdx = (listNode.childCount - 4).coerceAtLeast(0)
                for (i in startIdx until listNode.childCount) {
                    val row = listNode.getChild(i) ?: continue
                    ownedNodes.add(row)
                    collectLeafTexts(row, 0)
                }

                // Walk from newest to oldest and pick the newest unseen bubble (handles tapping "转文字" on a recent voice bubble!)
                val newestUnseen = bubbleTexts.asReversed().firstOrNull { cand ->
                    val snip = if (cand.length > 80) cand.takeLast(80) else cand
                    snip !in seenBubbles
                }
                if (!newestUnseen.isNullOrBlank()) {
                    emitCandidate(newestUnseen, SourceKind.CHAT_BUBBLE)
                }
            }
        } catch (_: Exception) {
        } finally {
            for (n in ownedNodes) {
                recycleSafe(n)
            }
        }
    }

    private fun recycleSafe(node: AccessibilityNodeInfo?) {
        if (node == null) return
        try {
            @Suppress("DEPRECATION")
            node.recycle()
        } catch (_: Exception) {
        }
    }

    private fun isMeaningfulMessage(t: String): Boolean {
        if (t.length < 2 || t.length > 120) return false
        if (t in UI_NOISE_EXACT) return false
        if (TIME_OR_VOICE_LEN_REGEX.matches(t)) return false
        return true
    }

    private fun emitCandidate(raw: String, kind: SourceKind) {
        val trimmed = raw.trim()
        if (trimmed.length < 2) return
        val snippet = if (trimmed.length > 80) trimmed.takeLast(80) else trimmed

        when (kind) {
            SourceKind.EDIT_TEXT -> {
                // Never re-emit the exact same WeChat EditText repeatedly when user collapses our panel!
                if (snippet == lastEmittedEditText) return
                lastEmittedEditText = snippet
            }
            SourceKind.VOICE_OVERLAY -> {
                if (snippet == lastEmittedVoiceOverlay) return
                lastEmittedVoiceOverlay = snippet
            }
            SourceKind.CHAT_BUBBLE -> {
                if (snippet in seenBubbles) return
                seenBubbles.add(snippet)
                if (seenBubbles.size > 60) {
                    val first = seenBubbles.firstOrNull()
                    if (first != null) seenBubbles.remove(first)
                }
            }
        }

        lastRawInput = snippet
        lastInputTimeMs = System.currentTimeMillis()
        listener?.invoke(snippet)
    }

    private fun extractEditText(event: AccessibilityEvent): String? {
        val cls = event.className?.toString().orEmpty()
        val src: AccessibilityNodeInfo? = event.source
        if (src != null) {
            try {
                if (src.isPassword) return null
                val srcCls = src.className?.toString().orEmpty()
                if (srcCls.contains("EditText", ignoreCase = true) || cls.contains("EditText", ignoreCase = true)) {
                    return src.text?.toString()
                }
            } finally {
                recycleSafe(src)
            }
        }
        if (cls.contains("EditText", ignoreCase = true) && !event.isPassword) {
            return event.text?.joinToString("")?.trim()
        }
        return null
    }
}
