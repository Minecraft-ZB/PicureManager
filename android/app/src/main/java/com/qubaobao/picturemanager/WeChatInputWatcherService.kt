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
 * Watches WeChat / WeCom chat input boxes, voice-to-text overlays, AND newly arrived/sent
 * text or voice-transcribed message bubbles so the floating helper can auto-suggest car-mod
 * sample photos without re-typing.
 * NEVER performs any clicks, gestures, text injection, or automated sending (zero WeChat ban risk).
 */
class WeChatInputWatcherService : AccessibilityService() {

    companion object {
        private val WATCHED_PACKAGES = setOf("com.tencent.mm", "com.tencent.wework")
        private val TIME_OR_VOICE_LEN_REGEX = Regex(
            "^(\\d{1,2}:\\d{2}|\\d+[\"”秒']|昨天.*|前天.*|星期.*|\\d{4}年.*|上午.*|下午.*|凌晨.*|晚上.*)$"
        )
        private val UI_NOISE_EXACT = setOf(
            "发送", "按住 说话", "按住说话", "松开 结束", "松开发送", "松开取消",
            "滑到这里取消", "转文字", "滑到这里转文字", "文", "语音", "表情",
            "微信", "通讯录", "发现", "我", "已读", "未读", "撤回了一条消息",
            "正在转换...", "语音转文字"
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
                if (text != null) {
                    emitCandidate(text, fromBubble = false)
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
        val r = Runnable { scanActiveWeChatWindow() }
        scanRunnable = r
        mainHandler.postDelayed(r, 380)
    }

    private fun scanActiveWeChatWindow() {
        val root = try {
            rootInActiveWindow
        } catch (_: Exception) {
            null
        } ?: return

        try {
            val editTexts = mutableListOf<String>()
            var hasChatBarMarker = false
            var chatListNode: AccessibilityNodeInfo? = null

            fun walkTop(node: AccessibilityNodeInfo, depth: Int) {
                if (depth > 18) return
                val cls = node.className?.toString().orEmpty()
                val txt = node.text?.toString()?.trim().orEmpty()
                val desc = node.contentDescription?.toString()?.trim().orEmpty()

                if (cls.contains("EditText", ignoreCase = true) && !node.isPassword) {
                    hasChatBarMarker = true
                    if (txt.length >= 2) editTexts.add(txt)
                }
                if (txt == "按住 说话" || txt == "按住说话" || txt == "发送" || desc.contains("切换到按住说话") || desc.contains("切换到键盘")) {
                    hasChatBarMarker = true
                }
                if (chatListNode == null && (cls.contains("RecyclerView") || cls.contains("ListView")) && node.childCount > 0) {
                    chatListNode = node
                }

                for (i in 0 until node.childCount) {
                    val ch = node.getChild(i) ?: continue
                    walkTop(ch, depth + 1)
                }
            }

            walkTop(root, 0)

            // 1. Any live EditText (includes typing, keyboard voice dictation, and WeChat's slide-up voice-to-text preview!)
            val liveInput = editTexts.lastOrNull()
            if (!liveInput.isNullOrBlank()) {
                emitCandidate(liveInput, fromBubble = false)
                return
            }

            // 2. Inside a chat window: inspect the newest 2 text bubbles (catches WeChat voice-to-text sent messages & customer inquiries!)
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
                        collectLeafTexts(ch, d + 1)
                    }
                }
                // Only inspect the last 4 chat list rows for speed and focus on newest messages
                val startIdx = (listNode.childCount - 4).coerceAtLeast(0)
                for (i in startIdx until listNode.childCount) {
                    val row = listNode.getChild(i) ?: continue
                    collectLeafTexts(row, 0)
                }

                val newest = bubbleTexts.lastOrNull()
                if (!newest.isNullOrBlank()) {
                    emitCandidate(newest, fromBubble = true)
                }
            }
        } catch (_: Exception) {
        }
    }

    private fun isMeaningfulMessage(t: String): Boolean {
        if (t.length < 2 || t.length > 120) return false
        if (t in UI_NOISE_EXACT) return false
        if (TIME_OR_VOICE_LEN_REGEX.matches(t)) return false
        return true
    }

    private fun emitCandidate(raw: String, fromBubble: Boolean) {
        val trimmed = raw.trim()
        if (trimmed.length < 2) return
        val snippet = if (trimmed.length > 80) trimmed.takeLast(80) else trimmed

        if (fromBubble) {
            if (snippet in seenBubbles) return
            seenBubbles.add(snippet)
            if (seenBubbles.size > 50) {
                val first = seenBubbles.firstOrNull()
                if (first != null) seenBubbles.remove(first)
            }
        } else {
            if (snippet == lastRawInput && System.currentTimeMillis() - lastInputTimeMs < 3000) return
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
                    val nodeText = src.text?.toString()
                    if (!nodeText.isNullOrBlank()) return nodeText
                }
            } finally {
                @Suppress("DEPRECATION")
                src.recycle()
            }
        }
        if (cls.contains("EditText", ignoreCase = true) && !event.isPassword) {
            val joined = event.text?.joinToString("")?.trim()
            if (!joined.isNullOrBlank()) return joined
        }
        return null
    }
}
