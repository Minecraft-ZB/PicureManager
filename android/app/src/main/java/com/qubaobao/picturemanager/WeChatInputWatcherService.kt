package com.qubaobao.picturemanager

import android.accessibilityservice.AccessibilityService
import android.content.Context
import android.provider.Settings
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo

/**
 * STRICTLY READ-ONLY AccessibilityService:
 * Watches WeChat / WeCom EditText text changes so the floating helper can automatically
 * detect car-mod intent as you type or voice-dictate — NEVER performs any clicks, gestures,
 * text injection, or automated sending (zero WeChat anti-bot risk).
 */
class WeChatInputWatcherService : AccessibilityService() {

    companion object {
        private val WATCHED_PACKAGES = setOf("com.tencent.mm", "com.tencent.wework")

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

    override fun onServiceConnected() {
        super.onServiceConnected()
        isConnected = true
    }

    override fun onDestroy() {
        isConnected = false
        super.onDestroy()
    }

    override fun onInterrupt() {
        // No-op
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        if (event == null) return
        val pkg = event.packageName?.toString() ?: return
        if (pkg !in WATCHED_PACKAGES) return

        if (event.eventType == AccessibilityEvent.TYPE_VIEW_TEXT_CHANGED) {
            val text = extractEditText(event) ?: return
            val trimmed = text.trim()
            // Ignore empty clears (e.g. right after user hits Send!) so last matched car intent stays ready
            if (trimmed.length < 2) return
            // Skip overly long pasted paragraphs
            val snippet = if (trimmed.length > 80) trimmed.takeLast(80) else trimmed
            if (snippet == lastRawInput) return

            lastRawInput = snippet
            lastInputTimeMs = System.currentTimeMillis()
            listener?.invoke(snippet)
        }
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
        // Fallback to event.text when WeChat obscures node source
        if (cls.contains("EditText", ignoreCase = true) && !event.isPassword) {
            val joined = event.text?.joinToString("")?.trim()
            if (!joined.isNullOrBlank()) return joined
        }
        return null
    }
}
