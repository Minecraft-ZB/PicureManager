package com.qubaobao.picturemanager

import android.Manifest
import android.animation.Animator
import android.animation.AnimatorListenerAdapter
import android.animation.ValueAnimator
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.StateListDrawable
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.text.Editable
import android.text.TextUtils
import android.text.TextWatcher
import android.view.Gravity
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.VelocityTracker
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.view.animation.AccelerateInterpolator
import android.view.animation.DecelerateInterpolator
import android.view.inputmethod.BaseInputConnection
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast
import android.window.OnBackInvokedCallback
import android.window.OnBackInvokedDispatcher
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import androidx.recyclerview.widget.GridLayoutManager
import androidx.recyclerview.widget.RecyclerView
import java.io.File
import java.util.Locale
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger
import kotlin.math.abs

class FloatingSearchService : Service() {

    companion object {
        @Volatile
        var isRunning: Boolean = false
        private const val CHANNEL_ID = "qbb_floating_search"
        private const val NOTIF_ID = 202612
        private const val PRIVATE_AUTO_RESET_MS = 5 * 60 * 1000L
        private const val AUTO_SUGGEST_TTL_MS = 90 * 1000L
        private const val UPDATE_CHECK_INTERVAL_MS = 6 * 60 * 60 * 1000L
        private val QUICK_CHIPS = listOf(
            "库里南", "大G", "帕拉梅拉", "Urus", "揽胜", "卫士",
            "赛那", "坦克700", "Mansory", "前杠", "轮毂", "散件"
        )
    }

    /**
     * Full-screen overlay root container that reliably intercepts system edge-back
     * gestures on BOTH normal apps AND the Android Home Screen / Launcher
     * (via Android 13+ OnBackInvokedCallback PRIORITY_OVERLAY + legacy dispatchKeyEvent).
     */
    private inner class BackAwareFrameLayout(
        ctx: Context,
        private val onBackTriggered: () -> Unit,
    ) : FrameLayout(ctx) {
        private var backCallbackObj: Any? = null
        private var edgeTracking: Int = 0 // 0 = none, 1 = left edge, 2 = right edge
        private var edgeDownRawX: Float = 0f
        private var edgeDownRawY: Float = 0f
        private var edgeConsumed: Boolean = false

        init {
            isFocusable = true
            isFocusableInTouchMode = true
        }

        override fun onAttachedToWindow() {
            super.onAttachedToWindow()
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                try {
                    val cb = OnBackInvokedCallback { onBackTriggered() }
                    findOnBackInvokedDispatcher()?.registerOnBackInvokedCallback(
                        OnBackInvokedDispatcher.PRIORITY_OVERLAY,
                        cb
                    )
                    backCallbackObj = cb
                } catch (_: Exception) {
                }
            }
            post { requestFocus() }
        }

        override fun onDetachedFromWindow() {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                val cb = backCallbackObj as? OnBackInvokedCallback
                if (cb != null) {
                    try {
                        findOnBackInvokedDispatcher()?.unregisterOnBackInvokedCallback(cb)
                    } catch (_: Exception) {
                    }
                }
                backCallbackObj = null
            }
            super.onDetachedFromWindow()
        }

        override fun dispatchTouchEvent(ev: MotionEvent): Boolean {
            // Handle raw edge-back swipes penetrated by Launcher on HyperOS / MIUI Desktop
            // (where GestureStubView disables system back and passes the raw swipe into our overlay!)
            val edgeSlop = dp(28).toFloat()
            val screenW = resources.displayMetrics.widthPixels.toFloat()
            when (ev.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    edgeDownRawX = ev.rawX
                    edgeDownRawY = ev.rawY
                    edgeConsumed = false
                    edgeTracking = when {
                        ev.rawX <= edgeSlop -> 1
                        ev.rawX >= screenW - edgeSlop -> 2
                        else -> 0
                    }
                }
                MotionEvent.ACTION_MOVE -> {
                    if (edgeTracking != 0 && !edgeConsumed) {
                        val dx = ev.rawX - edgeDownRawX
                        val dy = ev.rawY - edgeDownRawY
                        val inward = if (edgeTracking == 1) dx else -dx
                        if (abs(dy) > dp(24) && abs(dy) > abs(dx)) {
                            edgeTracking = 0
                        } else if (inward > dp(52) && inward > abs(dy) * 1.4f) {
                            edgeConsumed = true
                            edgeTracking = 0
                            val cancelEv = MotionEvent.obtain(ev).apply { action = MotionEvent.ACTION_CANCEL }
                            try {
                                super.dispatchTouchEvent(cancelEv)
                            } finally {
                                cancelEv.recycle()
                            }
                            onBackTriggered()
                            return true
                        }
                    }
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                    val wasConsumed = edgeConsumed
                    edgeTracking = 0
                    edgeConsumed = false
                    if (wasConsumed) return true
                }
            }
            return super.dispatchTouchEvent(ev)
        }

        override fun dispatchKeyEvent(event: KeyEvent): Boolean {
            if (event.keyCode == KeyEvent.KEYCODE_BACK) {
                if (event.action == KeyEvent.ACTION_DOWN) {
                    return true
                }
                if (event.action == KeyEvent.ACTION_UP && !event.isCanceled) {
                    onBackTriggered()
                    return true
                }
                return true
            }
            return super.dispatchKeyEvent(event)
        }
    }

    /**
     * Bottom-anchored resizable sheet whose desired height smoothly animates between
     * half-screen and full-screen, and automatically clamps cleanly above the soft keyboard.
     */
    private inner class ResizableSheetLayout(
        ctx: Context,
        var desiredHeightPx: Int,
    ) : LinearLayout(ctx) {
        override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            val availH = MeasureSpec.getSize(heightMeasureSpec)
            val targetH = if (availH > 0) {
                val minH = dp(240).coerceAtMost(availH)
                desiredHeightPx.coerceIn(minH, availH)
            } else {
                desiredHeightPx
            }
            super.onMeasure(
                widthMeasureSpec,
                MeasureSpec.makeMeasureSpec(targetH, MeasureSpec.EXACTLY)
            )
        }
    }

    private lateinit var wm: WindowManager
    private val mainHandler = Handler(Looper.getMainLooper())
    private val netPool = Executors.newFixedThreadPool(4)
    private val searchSeq = AtomicInteger(0)

    private var bubbleView: TextView? = null
    private var bubbleParams: WindowManager.LayoutParams? = null
    private var stripView: View? = null

    private var panelContainer: View? = null
    private var panelDimScrim: View? = null
    private var panelSheet: ResizableSheetLayout? = null
    private var panelParams: WindowManager.LayoutParams? = null
    private var sheetHeightAnimator: ValueAnimator? = null
    private var isPanelFullScreen: Boolean = false

    private var previewContainer: View? = null
    private var previewCardView: View? = null

    private var searchInput: EditText? = null
    private var clearBtnView: Button? = null
    private var micBtn: Button? = null
    private var privBtn: Button? = null
    private var fullToggleBtn: Button? = null
    private var updatePillBtn: Button? = null
    private var intentText: TextView? = null
    private var statusText: TextView? = null
    private var multiBar: LinearLayout? = null
    private var multiSendBtn: Button? = null
    private var adapter: ThumbAdapter? = null

    private var currentItems: List<PictureItem> = emptyList()
    private val selectedMap = LinkedHashMap<String, PictureItem>()
    private var scopeMode: String = "sample" // sample | all | private
    private var canAccessPrivate: Boolean = true
    private var lastCollapseTimeMs: Long = 0L
    private var lastManualQuery: String = ""
    private var searchDebounce: Runnable? = null
    private var suppressWatcherOnce: Boolean = false
    private var isPanelAnimatingOut: Boolean = false
    private var isPreviewAnimatingOut: Boolean = false

    // Voice & clear state guards
    private var lastKeystrokeTimeMs: Long = 0L
    private var querySettledForVoiceReplace: Boolean = false
    private var autoDebounce: Runnable? = null
    private var autoHideStripRunnable: Runnable? = null
    private var lastAutoQuery: String = ""
    private var lastAutoTimeMs: Long = 0L
    private var dismissedAutoQuery: String = ""
    private var dismissedAutoTimeMs: Long = 0L

    // Silent update badge state
    private var availableUpdate: AppUpdateInfo? = null
    private var lastUpdateCheckMs: Long = 0L

    private var speechRecognizer: SpeechRecognizer? = null
    private var isListening: Boolean = false

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        isRunning = true
        wm = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        startAsForeground()
        showBubble()
        checkCapabilitiesAndUpdateAsync()
        WeChatInputWatcherService.listener = { rawText ->
            onWeChatTextChanged(rawText)
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        WeChatInputWatcherService.listener = { rawText ->
            onWeChatTextChanged(rawText)
        }
        return START_STICKY
    }

    override fun onDestroy() {
        isRunning = false
        WeChatInputWatcherService.listener = null
        searchDebounce?.let { mainHandler.removeCallbacks(it) }
        autoDebounce?.let { mainHandler.removeCallbacks(it) }
        autoHideStripRunnable?.let { mainHandler.removeCallbacks(it) }
        sheetHeightAnimator?.cancel()
        sheetHeightAnimator = null
        stopVoiceRecognition()
        cancelAndRemoveView(previewContainer)
        cancelAndRemoveView(stripView)
        cancelAndRemoveView(panelContainer)
        cancelAndRemoveView(bubbleView)
        previewContainer = null
        previewCardView = null
        stripView = null
        panelContainer = null
        panelDimScrim = null
        panelSheet = null
        panelParams = null
        bubbleView = null
        netPool.shutdownNow()
        super.onDestroy()
    }

    private fun dp(v: Int): Int = (v * resources.displayMetrics.density).toInt()

    private fun roundedBg(fillColor: Int, strokeColor: Int = 0, radiusDp: Int = 10): GradientDrawable {
        return GradientDrawable().apply {
            setColor(fillColor)
            cornerRadius = dp(radiusDp).toFloat()
            if (strokeColor != 0) setStroke(dp(1), strokeColor)
        }
    }

    private fun sheetBg(topRadiusDp: Int): GradientDrawable {
        val r = dp(topRadiusDp).toFloat()
        return GradientDrawable().apply {
            setColor(Color.parseColor("#FA0D1320"))
            cornerRadii = floatArrayOf(r, r, r, r, 0f, 0f, 0f, 0f)
            setStroke(dp(2), Color.parseColor("#38BDF8"))
        }
    }

    private fun clickableBg(normalColor: Int, pressedColor: Int, strokeColor: Int = 0, radiusDp: Int = 10): StateListDrawable {
        return StateListDrawable().apply {
            addState(intArrayOf(android.R.attr.state_pressed), roundedBg(pressedColor, strokeColor, radiusDp))
            addState(intArrayOf(), roundedBg(normalColor, strokeColor, radiusDp))
        }
    }

    private fun overlayType(): Int {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        } else {
            @Suppress("DEPRECATION")
            WindowManager.LayoutParams.TYPE_PHONE
        }
    }

    private fun startAsForeground() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            val ch = NotificationChannel(CHANNEL_ID, "找图悬浮球保活", NotificationManager.IMPORTANCE_LOW)
            nm.createNotificationChannel(ch)
        }
        val pi = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        val notif: Notification = NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle("取宝宝找图悬浮球运行中")
            .setContentText("点击屏幕右侧悬浮球即可随时搜图发微信")
            .setSmallIcon(android.R.drawable.ic_menu_search)
            .setContentIntent(pi)
            .setOngoing(true)
            .build()

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(NOTIF_ID, notif, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        } else {
            startForeground(NOTIF_ID, notif)
        }
    }

    private fun checkCapabilitiesAndUpdateAsync(forceUpdateCheck: Boolean = false) {
        val url = Prefs.getServerUrl(this)
        val tok = Prefs.getApiToken(this)
        if (url.isBlank() || tok.isBlank()) return
        val now = System.currentTimeMillis()
        val shouldCheckUpdate = forceUpdateCheck || (now - lastUpdateCheckMs > UPDATE_CHECK_INTERVAL_MS)
        if (shouldCheckUpdate) lastUpdateCheckMs = now

        netPool.execute {
            try {
                val stats = ApiClient.fetchStats(url, tok)
                canAccessPrivate = stats.canAccessPrivate
                if (!canAccessPrivate) scopeMode = "sample"
                mainHandler.post { updatePrivateButtonUi() }
            } catch (_: Exception) {
            }
            if (shouldCheckUpdate) {
                try {
                    val curCode = AppUpdater.getCurrentVersionCode(this)
                    val info = AppUpdater.checkLatest(url, tok)
                    if (info.available && info.versionCode > curCode) {
                        availableUpdate = info
                        mainHandler.post { updateHeaderUpdatePillUi() }
                    } else {
                        availableUpdate = null
                        mainHandler.post { updateHeaderUpdatePillUi() }
                    }
                } catch (_: Exception) {
                }
            }
        }
    }

    private fun removeViewSafe(v: View?) {
        if (v != null) {
            try {
                wm.removeView(v)
            } catch (_: Exception) {
            }
        }
    }

    private fun removeViewImmediateSafe(v: View?) {
        if (v == null) return
        try {
            wm.removeViewImmediate(v)
        } catch (_: Exception) {
            removeViewSafe(v)
        }
    }

    private fun cancelAndRemoveView(v: View?) {
        if (v != null) {
            v.animate().setListener(null).cancel()
            v.visibility = View.INVISIBLE
            removeViewImmediateSafe(v)
        }
    }

    private fun setQueryProgrammatically(text: String, markSettled: Boolean = true) {
        val input = searchInput ?: return
        suppressWatcherOnce = true
        try {
            input.text?.let { BaseInputConnection.removeComposingSpans(it) }
            input.setText(text)
            input.setSelection(text.length)
        } finally {
            suppressWatcherOnce = false
        }
        clearBtnView?.visibility = if (text.isEmpty()) View.GONE else View.VISIBLE
        querySettledForVoiceReplace = markSettled && text.isNotBlank()
    }

    private fun clearQueryCompletely(runEmptySearch: Boolean = true) {
        searchDebounce?.let { mainHandler.removeCallbacks(it) }
        val prevShown = searchInput?.text?.toString()?.trim().orEmpty()
        if (prevShown.isNotBlank()) {
            dismissedAutoQuery = prevShown
            dismissedAutoTimeMs = System.currentTimeMillis()
        } else if (lastAutoQuery.isNotBlank()) {
            dismissedAutoQuery = lastAutoQuery
            dismissedAutoTimeMs = System.currentTimeMillis()
        }
        lastAutoQuery = ""
        lastAutoTimeMs = 0L
        lastManualQuery = ""
        querySettledForVoiceReplace = false
        updateBubbleBadge(0)
        setQueryProgrammatically("", markSettled = false)
        searchInput?.let { inp ->
            try {
                val imm = getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager
                imm.restartInput(inp)
            } catch (_: Exception) {
            }
        }
        if (runEmptySearch) {
            triggerSearchNow()
        }
    }

    // ==================== 1. Edge-Snapping Floating Bubble ====================

    private fun showBubble(animatePop: Boolean = false) {
        if (!isRunning) return
        val existing = bubbleView
        if (existing != null) {
            existing.animate().setListener(null).cancel()
            existing.visibility = View.VISIBLE
            if (animatePop) {
                existing.scaleX = 0.65f
                existing.scaleY = 0.65f
                existing.alpha = 0f
                existing.animate()
                    .scaleX(1f).scaleY(1f).alpha(1f)
                    .setDuration(170)
                    .setInterpolator(DecelerateInterpolator())
                    .start()
            } else {
                existing.scaleX = 1f
                existing.scaleY = 1f
                existing.alpha = 1f
            }
            return
        }

        val pill = TextView(this).apply {
            text = "找图"
            textSize = 13f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            gravity = Gravity.CENTER
            background = GradientDrawable().apply {
                setColor(Color.parseColor("#E60284C7"))
                cornerRadius = dp(26).toFloat()
                setStroke(dp(2), Color.parseColor("#7DD3FC"))
            }
            elevation = dp(6).toFloat()
        }

        val dm = resources.displayMetrics
        val defaultY = dm.heightPixels / 3
        val minY = dp(60)
        val maxY = (dm.heightPixels - dp(140)).coerceAtLeast(minY)
        val lp = WindowManager.LayoutParams(
            dp(54),
            dp(54),
            overlayType(),
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.TOP or Gravity.END
            x = dp(6)
            y = Prefs.getBubbleY(this@FloatingSearchService, defaultY).coerceIn(minY, maxY)
            windowAnimations = 0
        }

        var downRawX = 0f
        var downRawY = 0f
        var startY = 0
        var moved = false

        pill.setOnTouchListener { _, ev ->
            when (ev.action) {
                MotionEvent.ACTION_DOWN -> {
                    downRawX = ev.rawX
                    downRawY = ev.rawY
                    startY = lp.y
                    moved = false
                    true
                }
                MotionEvent.ACTION_MOVE -> {
                    val dx = ev.rawX - downRawX
                    val dy = ev.rawY - downRawY
                    if (abs(dx) > dp(6) || abs(dy) > dp(6)) {
                        moved = true
                        val curMaxY = (resources.displayMetrics.heightPixels - dp(140)).coerceAtLeast(dp(60))
                        lp.y = (startY + dy.toInt()).coerceIn(dp(60), curMaxY)
                        try {
                            wm.updateViewLayout(pill, lp)
                        } catch (_: Exception) {
                        }
                    }
                    true
                }
                MotionEvent.ACTION_UP -> {
                    if (!moved) {
                        openPanel()
                    } else {
                        Prefs.setBubbleY(this@FloatingSearchService, lp.y)
                    }
                    true
                }
                else -> false
            }
        }

        bubbleParams = lp
        bubbleView = pill
        wm.addView(pill, lp)
    }

    // ==================== 1B. Live Read-Only WeChat Auto-Suggest Strip ====================

    private fun onWeChatTextChanged(rawText: String) {
        if (!isRunning) return
        mainHandler.post {
            autoDebounce?.let { mainHandler.removeCallbacks(it) }
            val task = Runnable { fetchAutoSuggestion(rawText) }
            autoDebounce = task
            mainHandler.postDelayed(task, 260)
        }
    }

    private fun fetchAutoSuggestion(rawSentence: String) {
        if (!isRunning) return
        val url = Prefs.getServerUrl(this)
        val tok = Prefs.getApiToken(this)
        if (url.isBlank() || tok.isBlank()) return

        netPool.execute {
            try {
                val res = ApiClient.search(url, tok, rawSentence, scope = "sample", limit = 12, offset = 0, mode = "sentence")
                if (!res.triggered || res.items.isEmpty() || res.suggestedQuery.isBlank()) {
                    return@execute
                }
                mainHandler.post {
                    if (!isRunning) return@post
                    val now = System.currentTimeMillis()
                    // Only drop an in-flight race response right after tapping Clear (3s),
                    // never block freshly re-typing the same keyword in WeChat moments later!
                    if (res.suggestedQuery == dismissedAutoQuery && now - dismissedAutoTimeMs < 3_000L) {
                        return@post
                    }
                    lastAutoQuery = res.suggestedQuery
                    lastAutoTimeMs = now
                    updateBubbleBadge(res.total)

                    if (panelContainer == null && previewContainer == null) {
                        showQuickSuggestionStrip(res.suggestedQuery, res.total, res.items)
                    }
                }
            } catch (_: Exception) {
            }
        }
    }

    private fun updateBubbleBadge(matchCount: Int) {
        val pill = bubbleView ?: return
        if (matchCount > 0) {
            pill.text = "找图\n$matchCount"
            pill.textSize = 11f
            pill.background = GradientDrawable().apply {
                setColor(Color.parseColor("#EE07C160"))
                cornerRadius = dp(26).toFloat()
                setStroke(dp(2), Color.parseColor("#6EE7B7"))
            }
        } else {
            pill.text = "找图"
            pill.textSize = 13f
            pill.background = GradientDrawable().apply {
                setColor(Color.parseColor("#E60284C7"))
                cornerRadius = dp(26).toFloat()
                setStroke(dp(2), Color.parseColor("#7DD3FC"))
            }
        }
    }

    private fun dismissQuickStrip(animated: Boolean = true) {
        autoHideStripRunnable?.let { mainHandler.removeCallbacks(it) }
        val wrapper = stripView as? ViewGroup
        val v = stripView ?: return
        stripView = null
        val content = wrapper?.getChildAt(0) ?: v
        content.animate().setListener(null).cancel()
        if (!animated) {
            v.visibility = View.INVISIBLE
            removeViewImmediateSafe(v)
            return
        }
        var removed = false
        fun finishRemove() {
            if (removed) return
            removed = true
            content.alpha = 0f
            content.visibility = View.INVISIBLE
            v.visibility = View.INVISIBLE
            removeViewImmediateSafe(v)
        }
        content.animate()
            .translationY(-dp(96).toFloat())
            .alpha(0f)
            .setDuration(160)
            .setInterpolator(AccelerateInterpolator())
            .setListener(object : AnimatorListenerAdapter() {
                override fun onAnimationEnd(animation: Animator) = finishRemove()
                override fun onAnimationCancel(animation: Animator) = finishRemove()
            })
            .start()
    }

    private fun showQuickSuggestionStrip(suggestedQuery: String, total: Int, items: List<PictureItem>) {
        if (!isRunning) return
        dismissQuickStrip(animated = false)

        val wrapper = FrameLayout(this)
        val bar = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = GradientDrawable().apply {
                setColor(Color.parseColor("#F50B0F17"))
                cornerRadius = dp(12).toFloat()
                setStroke(dp(2), Color.parseColor("#38BDF8"))
            }
            setPadding(dp(10), dp(8), dp(10), dp(8))
            elevation = dp(8).toFloat()
        }

        val hdr = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        val label = TextView(this).apply {
            text = "✨ 识别：$suggestedQuery（${total}张）"
            textSize = 12f
            setTextColor(Color.parseColor("#7DD3FC"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        val expandBtn = TextView(this).apply {
            text = "展开全部"
            textSize = 12f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            background = clickableBg(Color.parseColor("#0EA5E9"), Color.parseColor("#0284C7"), Color.parseColor("#7DD3FC"), 8)
            setPadding(dp(9), dp(4), dp(9), dp(4))
            setOnClickListener {
                dismissQuickStrip(animated = false)
                openPanel(prefillQuery = suggestedQuery)
            }
        }
        val closeX = TextView(this).apply {
            text = " ✕ "
            textSize = 14f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            background = clickableBg(Color.parseColor("#EA580C"), Color.parseColor("#C2410C"), 0, 8)
            setPadding(dp(6), dp(3), dp(6), dp(3))
            setOnClickListener { dismissQuickStrip(animated = true) }
        }
        hdr.addView(label, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(6) })
        hdr.addView(expandBtn, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply { rightMargin = dp(6) })
        hdr.addView(closeX, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT))
        bar.addView(hdr)

        val scroll = HorizontalScrollView(this).apply { isHorizontalScrollBarEnabled = false }
        val row = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            setPadding(0, dp(6), 0, 0)
        }
        val url = Prefs.getServerUrl(this)
        val tok = Prefs.getApiToken(this)

        items.take(10).forEachIndexed { idx, item ->
            val thumb = ImageView(this).apply {
                scaleType = ImageView.ScaleType.CENTER_CROP
                background = roundedBg(Color.parseColor("#131926"), Color.parseColor("#334155"), 8)
                clipToOutline = true
                setOnClickListener {
                    dismissQuickStrip(animated = false)
                    currentItems = items
                    openPreviewModal(idx)
                }
            }
            val lpImg = LinearLayout.LayoutParams(dp(68), dp(68)).apply { rightMargin = dp(6) }
            row.addView(thumb, lpImg)

            val cacheKey = "t_${item.id}"
            val cached = ApiClient.getCachedBitmap(cacheKey)
            if (cached != null) {
                thumb.setImageBitmap(cached)
            } else {
                netPool.execute {
                    val bmp = ApiClient.loadBitmap(this, url, tok, item.thumbUrl, cacheKey, "thumbs")
                    if (bmp != null) {
                        mainHandler.post { thumb.setImageBitmap(bmp) }
                    }
                }
            }
        }
        scroll.addView(row)
        bar.addView(scroll)
        wrapper.addView(bar, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.WRAP_CONTENT
        ))

        val lp = WindowManager.LayoutParams(
            WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.WRAP_CONTENT,
            overlayType(),
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL,
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL
            x = 0
            y = dp(42)
            width = resources.displayMetrics.widthPixels - dp(20)
            windowAnimations = 0
        }

        bar.translationY = -dp(96).toFloat()
        bar.alpha = 0f
        stripView = wrapper
        wm.addView(wrapper, lp)
        bar.animate()
            .translationY(0f)
            .alpha(1f)
            .setDuration(200)
            .setInterpolator(DecelerateInterpolator())
            .start()

        val hideTask = Runnable { dismissQuickStrip(animated = true) }
        autoHideStripRunnable = hideTask
        mainHandler.postDelayed(hideTask, 45_000L)
    }

    // ==================== 2. Half-Screen <-> Full-Screen Draggable Bottom Sheet ====================

    private fun openPanel(prefillQuery: String? = null) {
        if (!isRunning) return
        if (isPanelAnimatingOut && panelContainer != null) {
            collapsePanel(immediate = true)
        }
        if (panelContainer != null) {
            if (!prefillQuery.isNullOrBlank()) {
                lastManualQuery = prefillQuery
                setQueryProgrammatically(prefillQuery, markSettled = true)
                triggerSearchNow()
            }
            return
        }

        isPanelAnimatingOut = false
        isPanelFullScreen = false
        dismissQuickStrip(animated = false)
        bubbleView?.let { b ->
            b.animate().setListener(null).cancel()
            b.scaleX = 1f
            b.scaleY = 1f
            b.alpha = 1f
            b.visibility = View.GONE
        }
        updateBubbleBadge(0)
        checkCapabilitiesAndUpdateAsync(forceUpdateCheck = false)

        if (lastCollapseTimeMs > 0 && System.currentTimeMillis() - lastCollapseTimeMs > PRIVATE_AUTO_RESET_MS) {
            scopeMode = "sample"
        }

        val initialQuery = when {
            !prefillQuery.isNullOrBlank() -> prefillQuery
            lastAutoQuery.isNotBlank() && System.currentTimeMillis() - lastAutoTimeMs <= AUTO_SUGGEST_TTL_MS -> {
                val q = lastAutoQuery
                lastAutoQuery = ""
                lastAutoTimeMs = 0L
                q
            }
            else -> lastManualQuery
        }

        val dm = resources.displayMetrics
        val halfHeightPx = (dm.heightPixels * 0.62f).toInt()

        // Full-screen transparent overlay host:
        // 1) Guarantees reliable edge-back gesture on Launcher/Desktop & apps via OnBackInvokedCallback
        // 2) Animates child sheetCard smoothly without WindowManager root-view flash-back
        // 3) Supports buttery 60fps drag up to Full-Screen and down to Half-Screen / Close
        val container = BackAwareFrameLayout(this) { collapsePanel() }

        val dimScrim = View(this).apply {
            setBackgroundColor(Color.parseColor("#66000000"))
            alpha = 0f
            setOnClickListener { collapsePanel() }
        }
        container.addView(dimScrim, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.MATCH_PARENT
        ))

        val sheetCard = ResizableSheetLayout(this, halfHeightPx).apply {
            orientation = LinearLayout.VERTICAL
            isClickable = true
            background = sheetBg(18)
            setPadding(dp(10), dp(4), dp(10), dp(8))
        }

        fun getFullHeightPx(): Int {
            val ch = container.height
            return if (ch > halfHeightPx) {
                // Leave 34dp below status bar so dragging handle down never pulls the system notification shade
                (ch - dp(34)).coerceAtLeast(halfHeightPx)
            } else {
                (dm.heightPixels * 0.88f).toInt()
            }
        }

        fun updateFullToggleUi() {
            fullToggleBtn?.text = if (isPanelFullScreen) "半屏" else "全屏"
            sheetCard.background = sheetBg(if (isPanelFullScreen) 12 else 18)
        }

        fun snapSheetState(expanded: Boolean, animate: Boolean = true) {
            sheetHeightAnimator?.cancel()
            sheetHeightAnimator = null
            val targetH = if (expanded) getFullHeightPx() else halfHeightPx
            isPanelFullScreen = expanded
            updateFullToggleUi()

            if (!animate) {
                sheetCard.animate().setListener(null).cancel()
                sheetCard.translationY = 0f
                sheetCard.desiredHeightPx = targetH
                sheetCard.requestLayout()
                dimScrim.animate().setListener(null).cancel()
                dimScrim.alpha = 1f
                return
            }

            if (sheetCard.translationY != 0f) {
                sheetCard.animate()
                    .setListener(null)
                    .translationY(0f)
                    .setDuration(190)
                    .setInterpolator(DecelerateInterpolator(1.5f))
                    .start()
            }
            dimScrim.animate().setListener(null).alpha(1f).setDuration(180).start()

            val startH = sheetCard.desiredHeightPx
            if (startH != targetH) {
                val anim = ValueAnimator.ofInt(startH, targetH).apply {
                    duration = 220
                    interpolator = DecelerateInterpolator(1.6f)
                    addUpdateListener { va ->
                        sheetCard.desiredHeightPx = va.animatedValue as Int
                        sheetCard.requestLayout()
                    }
                }
                sheetHeightAnimator = anim
                anim.start()
            }
        }

        // Shared smooth vertical drag touch handler (works on top handle bar AND header title area!)
        fun attachSheetDragTouch(targetView: View, toggleOnTap: Boolean) {
            var downRawY = 0f
            var startH = halfHeightPx
            var moved = false
            var vt: VelocityTracker? = null

            fun recordRawVelocity(ev: MotionEvent) {
                val rawEv = MotionEvent.obtain(ev)
                try {
                    rawEv.setLocation(ev.rawX, ev.rawY)
                    vt?.addMovement(rawEv)
                } finally {
                    rawEv.recycle()
                }
            }

            targetView.setOnTouchListener { _, ev ->
                when (ev.actionMasked) {
                    MotionEvent.ACTION_DOWN -> {
                        sheetHeightAnimator?.cancel()
                        sheetHeightAnimator = null
                        sheetCard.animate().setListener(null).cancel()
                        downRawY = ev.rawY
                        startH = sheetCard.desiredHeightPx
                        moved = false
                        vt?.recycle()
                        vt = VelocityTracker.obtain()
                        recordRawVelocity(ev)
                        true
                    }
                    MotionEvent.ACTION_MOVE -> {
                        recordRawVelocity(ev)
                        val dy = ev.rawY - downRawY
                        if (!moved && abs(dy) > dp(5)) {
                            moved = true
                            searchInput?.let { hideKeyboard(it) }
                        }
                        if (moved) {
                            val fullH = getFullHeightPx()
                            val proposedH = startH - dy.toInt()
                            if (proposedH >= halfHeightPx) {
                                val clampedH = proposedH.coerceIn(halfHeightPx, fullH)
                                sheetCard.translationY = 0f
                                sheetCard.desiredHeightPx = clampedH
                                sheetCard.requestLayout()
                                dimScrim.alpha = 1f
                            } else {
                                if (sheetCard.desiredHeightPx != halfHeightPx) {
                                    sheetCard.desiredHeightPx = halfHeightPx
                                    sheetCard.requestLayout()
                                }
                                val downOffset = (halfHeightPx - proposedH).toFloat().coerceAtLeast(0f)
                                sheetCard.translationY = downOffset
                                dimScrim.alpha = (1f - (downOffset / halfHeightPx.toFloat())).coerceIn(0f, 1f)
                            }
                        }
                        true
                    }
                    MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                        recordRawVelocity(ev)
                        vt?.computeCurrentVelocity(1000)
                        val vy = vt?.yVelocity ?: 0f
                        vt?.recycle()
                        vt = null

                        if (!moved) {
                            if (toggleOnTap) {
                                snapSheetState(!isPanelFullScreen, animate = true)
                            }
                            return@setOnTouchListener true
                        }

                        val fullH = getFullHeightPx()
                        val curH = sheetCard.desiredHeightPx
                        val downOffset = sheetCard.translationY
                        val midH = (halfHeightPx + fullH) / 2

                        val shouldClose = downOffset > dp(72) ||
                            (downOffset > dp(16) && vy > 750f) ||
                            (!isPanelFullScreen && vy > 1200f && curH <= halfHeightPx + dp(12)) ||
                            (isPanelFullScreen && downOffset > dp(36) && vy > 1400f)

                        if (shouldClose) {
                            collapsePanel()
                        } else {
                            val shouldExpand = when {
                                vy < -750f -> true
                                vy > 750f -> false
                                !isPanelFullScreen -> curH > halfHeightPx + dp(52)
                                else -> curH >= fullH - dp(56) && curH >= midH
                            }
                            snapSheetState(shouldExpand, animate = true)
                        }
                        moved = false
                        true
                    }
                    else -> false
                }
            }
        }

        // Top Drag Handle Bar (drag UP -> Full-Screen, drag DOWN -> Half-Screen / Close, tap -> toggle!)
        val handleWrap = FrameLayout(this).apply {
            setPadding(0, dp(8), 0, dp(10))
        }
        val handlePill = View(this).apply {
            background = roundedBg(Color.parseColor("#94A3B8"), 0, 3)
        }
        handleWrap.addView(handlePill, FrameLayout.LayoutParams(dp(48), dp(4), Gravity.CENTER))
        attachSheetDragTouch(handleWrap, toggleOnTap = true)
        sheetCard.addView(handleWrap, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT))

        // Row 1A: Header Bar (Status + Update Pill + Full/Half Toggle + Private Toggle + Collapse)
        val headerRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(2), 0, 0, dp(6))
        }
        val statTv = TextView(this).apply {
            text = "取宝宝找图 · 加载中..."
            textSize = 13f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        attachSheetDragTouch(statTv, toggleOnTap = false)
        statusText = statTv

        val updPill = Button(this).apply {
            text = "🆕 更新"
            textSize = 11f
            setTextColor(Color.parseColor("#052E16"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(7), 0, dp(7), 0)
            minWidth = 0
            minimumWidth = 0
            background = clickableBg(Color.parseColor("#10B981"), Color.parseColor("#059669"), Color.parseColor("#6EE7B7"), 8)
            visibility = View.GONE
            setOnClickListener {
                collapsePanel(immediate = true)
                val intent = Intent(this@FloatingSearchService, MainActivity::class.java).apply {
                    putExtra(MainActivity.EXTRA_AUTO_UPDATE, true)
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                }
                startActivity(intent)
            }
        }
        updatePillBtn = updPill

        val fullBtn = Button(this).apply {
            text = "全屏"
            textSize = 11.5f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(8), 0, dp(8), 0)
            minWidth = 0
            minimumWidth = 0
            background = clickableBg(Color.parseColor("#1E3A5F"), Color.parseColor("#0284C7"), Color.parseColor("#38BDF8"), 8)
            setOnClickListener { snapSheetState(!isPanelFullScreen, animate = true) }
        }
        fullToggleBtn = fullBtn

        val priv = Button(this).apply {
            textSize = 11.5f
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(8), 0, dp(8), 0)
            minWidth = 0
            minimumWidth = 0
            setOnClickListener { cyclePrivateScope() }
        }
        privBtn = priv

        val closeBtn = Button(this).apply {
            text = "收起 ✕"
            textSize = 11.5f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(10), 0, dp(10), 0)
            minWidth = 0
            minimumWidth = 0
            background = clickableBg(Color.parseColor("#EA580C"), Color.parseColor("#C2410C"), Color.parseColor("#FB923C"), 8)
            setOnClickListener { collapsePanel() }
        }

        headerRow.addView(statTv, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(5) })
        headerRow.addView(updPill, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, dp(32)).apply { rightMargin = dp(4) })
        headerRow.addView(fullBtn, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, dp(32)).apply { rightMargin = dp(4) })
        headerRow.addView(priv, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, dp(32)).apply { rightMargin = dp(4) })
        headerRow.addView(closeBtn, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, dp(32)))
        sheetCard.addView(headerRow)

        // Row 1B: Full-Width Search Input + Dedicated Clear Button + Big Voice Button
        val searchRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }

        val clearBtn = Button(this).apply {
            text = "清空"
            textSize = 12f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(10), 0, dp(10), 0)
            minWidth = dp(48)
            minimumWidth = dp(48)
            background = clickableBg(Color.parseColor("#D97706"), Color.parseColor("#B45309"), Color.parseColor("#FDE68A"), 10)
            visibility = if (initialQuery.isEmpty()) View.GONE else View.VISIBLE
            setOnClickListener { clearQueryCompletely(runEmptySearch = true) }
        }
        clearBtnView = clearBtn

        val input = EditText(this).apply {
            hint = "说话或输入车型（如：库里南前杠、大鸡63）"
            textSize = 15f
            setTextColor(Color.WHITE)
            setHintTextColor(Color.parseColor("#94A3B8"))
            background = roundedBg(Color.parseColor("#182338"), Color.parseColor("#38BDF8"), 10)
            setPadding(dp(12), dp(8), dp(10), dp(8))
            isSingleLine = true
            setSelectAllOnFocus(true)
            imeOptions = EditorInfo.IME_ACTION_SEARCH
            setOnEditorActionListener { _, actionId, _ ->
                if (actionId == EditorInfo.IME_ACTION_SEARCH) {
                    hideKeyboard(this)
                    triggerSearchNow()
                    true
                } else false
            }
            addTextChangedListener(object : TextWatcher {
                private var prevLen = 0
                private var prevSettled = false
                private var pendingTrimPrefixEnd = -1
                private var pendingTrimSuffixFrom = -1

                override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {
                    pendingTrimPrefixEnd = -1
                    pendingTrimSuffixFrom = -1
                    if (suppressWatcherOnce) return
                    val oldStr = s?.toString().orEmpty()
                    prevLen = oldStr.length
                    prevSettled = oldStr.trim().length >= 2 &&
                        (querySettledForVoiceReplace || (System.currentTimeMillis() - lastKeystrokeTimeMs > 1200L))
                }

                override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {
                    if (suppressWatcherOnce) return
                    val now = System.currentTimeMillis()
                    if (before == 0 && count == 1) {
                        lastKeystrokeTimeMs = now
                        querySettledForVoiceReplace = false
                        return
                    }
                    if (prevSettled && before == 0 && count >= 2 && s != null) {
                        val inserted = s.subSequence(start, (start + count).coerceAtMost(s.length)).toString()
                        val looksLikePhrase = inserted.any { it.code in 0x4E00..0x9FFF } || inserted.trim().length >= 3
                        if (looksLikePhrase) {
                            if (start == prevLen) {
                                pendingTrimPrefixEnd = start
                                return
                            } else if (start == 0) {
                                pendingTrimSuffixFrom = count
                                return
                            }
                        }
                    }
                    lastKeystrokeTimeMs = now
                    querySettledForVoiceReplace = false
                }

                override fun afterTextChanged(s: Editable?) {
                    if (!suppressWatcherOnce && s != null) {
                        if (pendingTrimPrefixEnd in 1..s.length) {
                            val cut = pendingTrimPrefixEnd
                            pendingTrimPrefixEnd = -1
                            suppressWatcherOnce = true
                            try {
                                s.delete(0, cut)
                            } finally {
                                suppressWatcherOnce = false
                            }
                            lastKeystrokeTimeMs = System.currentTimeMillis()
                            querySettledForVoiceReplace = false
                        } else if (pendingTrimSuffixFrom in 1 until s.length) {
                            val cut = pendingTrimSuffixFrom
                            pendingTrimSuffixFrom = -1
                            suppressWatcherOnce = true
                            try {
                                s.delete(cut, s.length)
                            } finally {
                                suppressWatcherOnce = false
                            }
                            lastKeystrokeTimeMs = System.currentTimeMillis()
                            querySettledForVoiceReplace = false
                        }
                    }

                    val cur = s?.toString().orEmpty()
                    clearBtn.visibility = if (cur.isEmpty()) View.GONE else View.VISIBLE
                    if (cur.isEmpty() && !suppressWatcherOnce) {
                        if (lastManualQuery.isNotBlank()) {
                            dismissedAutoQuery = lastManualQuery
                            dismissedAutoTimeMs = System.currentTimeMillis()
                        }
                        lastAutoQuery = ""
                        lastAutoTimeMs = 0L
                        querySettledForVoiceReplace = false
                    }
                    lastManualQuery = cur.trim()
                    if (!suppressWatcherOnce) {
                        scheduleSearch()
                    }
                }
            })
        }
        searchInput = input

        val mic = Button(this).apply {
            text = "🎤 说话"
            textSize = 14f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(10), 0, dp(10), 0)
            minWidth = 0
            minimumWidth = 0
            setOnClickListener { toggleVoiceInput() }
        }
        micBtn = mic
        setMicVisual(listening = false)

        searchRow.addView(input, LinearLayout.LayoutParams(0, dp(46), 1f).apply { rightMargin = dp(6) })
        searchRow.addView(clearBtn, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, dp(46)).apply { rightMargin = dp(6) })
        searchRow.addView(mic, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, dp(46)))
        sheetCard.addView(searchRow)

        // Row 2: Quick Hot Brand Chips
        val chipScroll = HorizontalScrollView(this).apply { isHorizontalScrollBarEnabled = false }
        val chipRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            setPadding(0, dp(8), 0, dp(6))
        }
        for (kw in QUICK_CHIPS) {
            val chip = TextView(this).apply {
                text = kw
                textSize = 13f
                setTextColor(Color.WHITE)
                setTypeface(typeface, android.graphics.Typeface.BOLD)
                background = clickableBg(Color.parseColor("#1E3A5F"), Color.parseColor("#0284C7"), Color.parseColor("#38BDF8"), 16)
                setPadding(dp(12), dp(5), dp(12), dp(5))
                setOnClickListener {
                    lastManualQuery = kw
                    setQueryProgrammatically(kw, markSettled = true)
                    triggerSearchNow()
                }
            }
            chipRow.addView(chip, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { rightMargin = dp(6) })
        }
        chipScroll.addView(chipRow)
        sheetCard.addView(chipScroll)

        // Row 3: Live Intent Understanding Line
        val intentTv = TextView(this).apply {
            textSize = 11f
            setTextColor(Color.parseColor("#6EE7B7"))
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            setPadding(dp(2), 0, dp(2), dp(4))
        }
        intentText = intentTv
        sheetCard.addView(intentTv)

        // Row 4: 3-Column Fast Thumbnail Grid
        val rv = RecyclerView(this).apply {
            layoutManager = GridLayoutManager(this@FloatingSearchService, 3)
        }
        val thumbAdapter = ThumbAdapter(
            onItemClick = { idx -> openPreviewModal(idx) },
            onSelectToggle = { item -> toggleSelect(item) }
        )
        adapter = thumbAdapter
        rv.adapter = thumbAdapter
        sheetCard.addView(rv, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f))

        // Row 5: Bottom Multi-Select Action Bar
        val bottomBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            visibility = if (selectedMap.isNotEmpty()) View.VISIBLE else View.GONE
            setPadding(0, dp(6), 0, dp(2))
        }
        val clearSelBtn = Button(this).apply {
            text = "清空勾选"
            textSize = 13f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            background = clickableBg(Color.parseColor("#EA580C"), Color.parseColor("#C2410C"), Color.parseColor("#FB923C"), 10)
            setOnClickListener {
                selectedMap.clear()
                updateMultiBarUi()
                adapter?.notifyDataSetChanged()
            }
        }
        val sendMulti = Button(this).apply {
            text = "发给微信好友（已选 ${selectedMap.size} 张）"
            textSize = 15f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            background = clickableBg(Color.parseColor("#07C160"), Color.parseColor("#059669"), Color.parseColor("#4ADE80"), 10)
            setOnClickListener { shareSelectedBatch() }
        }
        multiSendBtn = sendMulti
        bottomBar.addView(clearSelBtn, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, dp(44)).apply { rightMargin = dp(8) })
        bottomBar.addView(sendMulti, LinearLayout.LayoutParams(0, dp(44), 1f))
        multiBar = bottomBar
        sheetCard.addView(bottomBar)

        container.addView(sheetCard, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.WRAP_CONTENT,
            Gravity.BOTTOM
        ))

        val lp = WindowManager.LayoutParams(
            WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.MATCH_PARENT,
            overlayType(),
            0, // Focusable & modal while open -> reliable back gesture on Launcher/Desktop & apps
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.BOTTOM
            softInputMode = WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE
            windowAnimations = 0 // Prevent OEM default window transitions from fighting our animations
        }

        sheetCard.translationY = halfHeightPx.toFloat()
        panelContainer = container
        panelDimScrim = dimScrim
        panelSheet = sheetCard
        panelParams = lp

        wm.addView(container, lp)
        sheetCard.animate()
            .translationY(0f)
            .setDuration(220)
            .setInterpolator(DecelerateInterpolator(1.6f))
            .start()
        dimScrim.animate()
            .alpha(1f)
            .setDuration(200)
            .start()

        updatePrivateButtonUi()
        updateHeaderUpdatePillUi()
        if (initialQuery.isNotBlank()) {
            setQueryProgrammatically(initialQuery, markSettled = true)
        }
        triggerSearchNow()
    }

    /**
     * Smoothly slides child sheetCard off the bottom while fading scrim,
     * hides views BEFORE immediate WindowManager detach -> ZERO 1-frame flash-back!
     * Also releases touch/focus at t=0ms so WeChat's bottom "按住 说话" responds instantly.
     */
    private fun collapsePanel(immediate: Boolean = false) {
        if (isPanelAnimatingOut && !immediate) return
        sheetHeightAnimator?.cancel()
        sheetHeightAnimator = null
        stopVoiceRecognition()
        searchInput?.let { hideKeyboard(it) }
        closePreviewModal(immediate = true)
        lastCollapseTimeMs = System.currentTimeMillis()

        val container = panelContainer
        val sheet = panelSheet
        val scrim = panelDimScrim
        if (container == null) {
            isPanelAnimatingOut = false
            showBubble(animatePop = !immediate)
            return
        }

        var detached = false
        fun detachNow() {
            if (detached) return
            detached = true
            // Synchronously hide before immediate detach so SurfaceFlinger NEVER renders a flash-back frame!
            sheet?.alpha = 0f
            sheet?.visibility = View.INVISIBLE
            scrim?.alpha = 0f
            scrim?.visibility = View.INVISIBLE
            container.visibility = View.INVISIBLE
            removeViewImmediateSafe(container)

            if (panelContainer === container) {
                panelContainer = null
                panelDimScrim = null
                panelSheet = null
                panelParams = null
                isPanelFullScreen = false
                searchInput = null
                clearBtnView = null
                micBtn = null
                privBtn = null
                fullToggleBtn = null
                updatePillBtn = null
                intentText = null
                statusText = null
                multiBar = null
                multiSendBtn = null
                adapter = null
            }
            isPanelAnimatingOut = false
            showBubble(animatePop = !immediate)
        }

        sheet?.animate()?.setListener(null)?.cancel()
        scrim?.animate()?.setListener(null)?.cancel()
        if (immediate || sheet == null) {
            detachNow()
            return
        }

        // Release focus & touch interception immediately at t=0ms so WeChat underneath works right away
        panelParams?.let { lp ->
            lp.flags = lp.flags or WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE
            try {
                wm.updateViewLayout(container, lp)
            } catch (_: Exception) {
            }
        }

        isPanelAnimatingOut = true
        val sheetH = if (sheet.height > 0) sheet.height.toFloat() else sheet.desiredHeightPx.toFloat()
        val slideTargetY = sheetH + dp(36)
        val remainRatio = ((slideTargetY - sheet.translationY) / slideTargetY).coerceIn(0.25f, 1f)
        val dur = (200L * remainRatio).toLong().coerceIn(90L, 210L)

        scrim?.animate()
            ?.alpha(0f)
            ?.setDuration(dur)
            ?.start()

        sheet.animate()
            .translationY(slideTargetY)
            .setDuration(dur)
            .setInterpolator(AccelerateInterpolator(1.3f))
            .setListener(object : AnimatorListenerAdapter() {
                override fun onAnimationEnd(animation: Animator) = detachNow()
                override fun onAnimationCancel(animation: Animator) = detachNow()
            })
            .start()
    }

    private fun hideKeyboard(view: View) {
        try {
            val imm = getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager
            imm.hideSoftInputFromWindow(view.windowToken, 0)
        } catch (_: Exception) {
        }
    }

    private fun showKeyboard(view: View) {
        view.requestFocus()
        view.postDelayed({
            try {
                val imm = getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager
                imm.showSoftInput(view, InputMethodManager.SHOW_IMPLICIT)
            } catch (_: Exception) {
            }
        }, 60)
    }

    private fun updateHeaderUpdatePillUi() {
        val pill = updatePillBtn ?: return
        val upd = availableUpdate
        if (upd != null) {
            pill.text = "🆕 更新"
            pill.visibility = View.VISIBLE
        } else {
            pill.visibility = View.GONE
        }
    }

    private fun cyclePrivateScope() {
        if (!canAccessPrivate) return
        scopeMode = when (scopeMode) {
            "sample" -> "all"
            "all" -> "private"
            else -> "sample"
        }
        updatePrivateButtonUi()
        triggerSearchNow()
    }

    private fun updatePrivateButtonUi() {
        val btn = privBtn ?: return
        if (!canAccessPrivate) {
            btn.visibility = View.GONE
            return
        }
        btn.visibility = View.VISIBLE
        when (scopeMode) {
            "sample" -> {
                btn.text = "私密:关"
                btn.setTextColor(Color.parseColor("#E0E7FF"))
                btn.background = clickableBg(Color.parseColor("#312E81"), Color.parseColor("#3730A3"), Color.parseColor("#818CF8"), 8)
            }
            "all" -> {
                btn.text = "含私密"
                btn.setTextColor(Color.WHITE)
                btn.background = clickableBg(Color.parseColor("#B91C1C"), Color.parseColor("#991B1B"), Color.parseColor("#FCA5A5"), 8)
            }
            else -> {
                btn.text = "仅私密"
                btn.setTextColor(Color.WHITE)
                btn.background = clickableBg(Color.parseColor("#DC2626"), Color.parseColor("#B91C1C"), Color.parseColor("#FECACA"), 8)
            }
        }
    }

    private fun setMicVisual(listening: Boolean) {
        val btn = micBtn ?: return
        if (listening) {
            btn.text = "⏹ 停止"
            btn.background = clickableBg(Color.parseColor("#DC2626"), Color.parseColor("#B91C1C"), Color.parseColor("#FCA5A5"), 10)
        } else {
            btn.text = "🎤 说话"
            btn.background = clickableBg(Color.parseColor("#0EA5E9"), Color.parseColor("#0284C7"), Color.parseColor("#7DD3FC"), 10)
        }
    }

    private fun toggleSelect(item: PictureItem) {
        if (selectedMap.containsKey(item.id)) {
            selectedMap.remove(item.id)
        } else {
            if (selectedMap.size >= 9) {
                Toast.makeText(this, "微信一次最多发 9 张图", Toast.LENGTH_SHORT).show()
                return
            }
            selectedMap[item.id] = item
        }
        updateMultiBarUi()
        adapter?.notifyDataSetChanged()
    }

    private fun updateMultiBarUi() {
        val n = selectedMap.size
        multiBar?.visibility = if (n > 0) View.VISIBLE else View.GONE
        multiSendBtn?.text = "发给微信好友（已选 $n 张）"
    }

    // ==================== 3. Live Voice Recognition (Auto-Clears Old Query!) ====================

    private fun fallbackToKeyboardVoice(reasonToast: String) {
        clearQueryCompletely(runEmptySearch = false)
        searchInput?.let { inp ->
            inp.hint = "已清空，请点键盘自带语音键说话"
            showKeyboard(inp)
        }
        Toast.makeText(this, reasonToast, Toast.LENGTH_LONG).show()
    }

    private fun toggleVoiceInput() {
        if (isListening) {
            stopVoiceRecognition()
            return
        }
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            fallbackToKeyboardVoice("未授予录音权限：已自动清框，可直接点键盘自带语音键说话")
            return
        }
        if (!SpeechRecognizer.isRecognitionAvailable(this)) {
            fallbackToKeyboardVoice("已自动清框：请直接点键盘自带语音键说话！")
            return
        }
        try {
            stopVoiceRecognition()
            clearQueryCompletely(runEmptySearch = false)
            searchInput?.hint = "🎤 正在听，请说出车型或配件..."

            val sr = SpeechRecognizer.createSpeechRecognizer(this)
            sr.setRecognitionListener(object : RecognitionListener {
                override fun onReadyForSpeech(params: Bundle?) {
                    isListening = true
                    setMicVisual(listening = true)
                    statusText?.text = "🎤 正在听，请说话..."
                }
                override fun onBeginningOfSpeech() {}
                override fun onRmsChanged(rmsdB: Float) {}
                override fun onBufferReceived(buffer: ByteArray?) {}
                override fun onEndOfSpeech() {
                    isListening = false
                    setMicVisual(listening = false)
                }
                override fun onError(error: Int) {
                    isListening = false
                    setMicVisual(listening = false)
                    searchInput?.hint = "说话或输入车型（如：库里南前杠、大鸡63）"
                    val isServiceBroken = error == SpeechRecognizer.ERROR_CLIENT ||
                        error == SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS ||
                        error == SpeechRecognizer.ERROR_NETWORK ||
                        error == SpeechRecognizer.ERROR_SERVER
                    if (isServiceBroken) {
                        statusText?.text = "系统语音暂不可用，请用键盘语音"
                        searchInput?.let { showKeyboard(it) }
                    } else {
                        statusText?.text = "语音未听清（可直接点输入框用键盘语音）"
                    }
                }
                override fun onResults(results: Bundle?) {
                    isListening = false
                    setMicVisual(listening = false)
                    searchInput?.hint = "说话或输入车型（如：库里南前杠、大鸡63）"
                    val spoken = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull()?.trim().orEmpty()
                    if (spoken.isNotEmpty()) {
                        lastManualQuery = spoken
                        setQueryProgrammatically(spoken, markSettled = true)
                        triggerSearchNow()
                    }
                }
                override fun onPartialResults(partialResults: Bundle?) {
                    val spoken = partialResults?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull()?.trim().orEmpty()
                    if (spoken.isNotEmpty()) {
                        setQueryProgrammatically(spoken, markSettled = false)
                    }
                }
                override fun onEvent(eventType: Int, params: Bundle?) {}
            })
            val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                putExtra(RecognizerIntent.EXTRA_LANGUAGE, Locale.CHINA.toLanguageTag())
                putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
                putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
            }
            speechRecognizer = sr
            sr.startListening(intent)
        } catch (_: Exception) {
            fallbackToKeyboardVoice("已自动清框，请直接点键盘自带语音键说话")
        }
    }

    private fun stopVoiceRecognition() {
        isListening = false
        setMicVisual(listening = false)
        try {
            speechRecognizer?.stopListening()
            speechRecognizer?.destroy()
        } catch (_: Exception) {
        }
        speechRecognizer = null
    }

    // ==================== 4. Search Execution (Sequence-Guarded Against Out-of-Order Overwrites!) ====================

    private fun scheduleSearch() {
        searchDebounce?.let { mainHandler.removeCallbacks(it) }
        val r = Runnable { triggerSearchNow() }
        searchDebounce = r
        mainHandler.postDelayed(r, 150)
    }

    private fun triggerSearchNow() {
        val url = Prefs.getServerUrl(this)
        val tok = Prefs.getApiToken(this)
        if (url.isBlank() || tok.isBlank()) {
            statusText?.text = "未配置服务器"
            return
        }
        val query = searchInput?.text?.toString()?.trim().orEmpty()
        val scope = scopeMode
        val reqSeq = searchSeq.incrementAndGet()
        statusText?.text = "取宝宝找图 · 搜索中..."

        netPool.execute {
            try {
                val res = ApiClient.search(url, tok, query, scope, limit = 60, offset = 0)
                mainHandler.post {
                    if (reqSeq != searchSeq.get()) return@post
                    currentItems = res.items
                    adapter?.notifyDataSetChanged()
                    statusText?.text = "取宝宝找图 · ${res.total}张 (${res.latencyMs}ms)"
                    val notes = (res.parsedNotes + res.residuals).joinToString(" · ")
                    intentText?.text = if (notes.isNotBlank()) "理解：$notes" else ""
                }
            } catch (e: Exception) {
                mainHandler.post {
                    if (reqSeq != searchSeq.get()) return@post
                    statusText?.text = "搜索失败：${e.message?.take(18)}"
                }
            }
        }
    }

    // ==================== 5. Fullscreen HD Preview (Zero Flash-Back + Desktop Back Gesture) ====================

    private fun closePreviewModal(immediate: Boolean = false) {
        if (isPreviewAnimatingOut && !immediate) return
        val container = previewContainer ?: return
        val card = previewCardView
        card?.animate()?.setListener(null)?.cancel()
        container.animate().setListener(null).cancel()

        var removed = false
        fun finishRemove() {
            if (removed) return
            removed = true
            card?.alpha = 0f
            card?.visibility = View.INVISIBLE
            container.visibility = View.INVISIBLE
            removeViewImmediateSafe(container)
            if (previewContainer === container) {
                previewContainer = null
                previewCardView = null
            }
            isPreviewAnimatingOut = false
        }

        if (immediate || card == null) {
            finishRemove()
            return
        }

        isPreviewAnimatingOut = true
        card.animate()
            .scaleX(0.93f)
            .scaleY(0.93f)
            .alpha(0f)
            .setDuration(150)
            .setInterpolator(AccelerateInterpolator())
            .setListener(object : AnimatorListenerAdapter() {
                override fun onAnimationEnd(animation: Animator) = finishRemove()
                override fun onAnimationCancel(animation: Animator) = finishRemove()
            })
            .start()
    }

    private fun openPreviewModal(startIdx: Int) {
        if (!isRunning || startIdx !in currentItems.indices) return
        closePreviewModal(immediate = true)
        var idx = startIdx

        val overlay = BackAwareFrameLayout(this) { closePreviewModal() }.apply {
            setBackgroundColor(Color.parseColor("#E6000000"))
            setPadding(dp(12), dp(36), dp(12), dp(24))
            setOnClickListener { closePreviewModal() }
        }

        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = roundedBg(Color.parseColor("#131926"), Color.parseColor("#38BDF8"), 14)
            setPadding(dp(12), dp(12), dp(12), dp(12))
            isClickable = true
        }

        val headerRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        val titleTv = TextView(this).apply {
            textSize = 15f
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setTextColor(Color.WHITE)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        val closeBtn = Button(this).apply {
            text = "关闭 ✕"
            textSize = 13f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            background = clickableBg(Color.parseColor("#EA580C"), Color.parseColor("#C2410C"), Color.parseColor("#FB923C"), 8)
            setOnClickListener { closePreviewModal() }
        }
        headerRow.addView(titleTv, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(8) })
        headerRow.addView(closeBtn, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, dp(36)))
        card.addView(headerRow)

        val warnTv = TextView(this).apply {
            text = "⚠️ 私密家庭照片 · 请确认不是发给客户！"
            textSize = 12f
            setTextColor(Color.WHITE)
            gravity = Gravity.CENTER
            background = roundedBg(Color.parseColor("#DC2626"), 0, 6)
            setPadding(dp(8), dp(4), dp(8), dp(4))
            visibility = View.GONE
        }
        card.addView(warnTv, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { topMargin = dp(6) })

        val imgView = ImageView(this).apply {
            scaleType = ImageView.ScaleType.FIT_CENTER
            setBackgroundColor(Color.BLACK)
        }
        card.addView(imgView, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            0,
            1f
        ).apply { topMargin = dp(8); bottomMargin = dp(8) })

        val descTv = TextView(this).apply {
            textSize = 12f
            setTextColor(Color.parseColor("#E2E8F0"))
            maxLines = 3
        }
        card.addView(descTv)

        val navRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            setPadding(0, dp(8), 0, dp(8))
        }
        val prevBtn = Button(this).apply {
            text = "◀ 上一张"
            textSize = 13f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            background = clickableBg(Color.parseColor("#1D4ED8"), Color.parseColor("#1E40AF"), Color.parseColor("#60A5FA"), 8)
        }
        val selBtn = Button(this).apply {
            textSize = 13f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
        }
        val nextBtn = Button(this).apply {
            text = "下一张 ▶"
            textSize = 13f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            background = clickableBg(Color.parseColor("#1D4ED8"), Color.parseColor("#1E40AF"), Color.parseColor("#60A5FA"), 8)
        }
        navRow.addView(prevBtn, LinearLayout.LayoutParams(0, dp(42), 1f).apply { rightMargin = dp(6) })
        navRow.addView(selBtn, LinearLayout.LayoutParams(0, dp(42), 1f).apply { rightMargin = dp(6) })
        navRow.addView(nextBtn, LinearLayout.LayoutParams(0, dp(42), 1f))
        card.addView(navRow)

        val actionRow = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        val bubbleSendBtn = Button(this).apply {
            text = "⚡ 存最新(微信+气泡)"
            textSize = 13f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            background = clickableBg(Color.parseColor("#0284C7"), Color.parseColor("#0369A1"), Color.parseColor("#7DD3FC"), 10)
        }
        val wxShareBtn = Button(this).apply {
            text = "📤 发给微信好友"
            textSize = 14f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            background = clickableBg(Color.parseColor("#07C160"), Color.parseColor("#059669"), Color.parseColor("#4ADE80"), 10)
        }
        actionRow.addView(bubbleSendBtn, LinearLayout.LayoutParams(0, dp(50), 1f).apply { rightMargin = dp(8) })
        actionRow.addView(wxShareBtn, LinearLayout.LayoutParams(0, dp(50), 1f))
        card.addView(actionRow)

        fun bindCurrent() {
            val item = currentItems[idx]
            titleTv.text = "(${idx + 1}/${currentItems.size}) ${item.displayTitle()}"
            warnTv.visibility = if (item.isPrivate) View.VISIBLE else View.GONE
            descTv.text = "${item.summary}\n${item.parts.joinToString("·")}  ${item.color}  ${item.width}×${item.height}".trim()
            val isSel = selectedMap.containsKey(item.id)
            selBtn.text = if (isSel) "✅ 已勾选(${selectedMap.size})" else "☐ 勾选多发"
            selBtn.background = clickableBg(
                if (isSel) Color.parseColor("#07C160") else Color.parseColor("#D97706"),
                if (isSel) Color.parseColor("#059669") else Color.parseColor("#B45309"),
                if (isSel) Color.parseColor("#4ADE80") else Color.parseColor("#FDE68A"),
                8
            )

            imgView.setImageBitmap(ApiClient.getCachedBitmap("t_${item.id}"))
            val url = Prefs.getServerUrl(this)
            val tok = Prefs.getApiToken(this)
            val expectedId = item.id
            netPool.execute {
                val hd = ApiClient.loadBitmap(this, url, tok, item.previewUrl, "p_${item.id}", "share")
                if (hd != null) {
                    mainHandler.post {
                        if (idx in currentItems.indices && currentItems[idx].id == expectedId) {
                            imgView.setImageBitmap(hd)
                        }
                    }
                }
            }
        }

        prevBtn.setOnClickListener { if (idx > 0) { idx--; bindCurrent() } }
        nextBtn.setOnClickListener { if (idx < currentItems.size - 1) { idx++; bindCurrent() } }
        selBtn.setOnClickListener { toggleSelect(currentItems[idx]); bindCurrent() }
        bubbleSendBtn.setOnClickListener { sendSingleViaGalleryBubble(currentItems[idx]) }
        wxShareBtn.setOnClickListener { shareSingleToWeChat(currentItems[idx]) }

        overlay.addView(card, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.MATCH_PARENT
        ))

        val lp = WindowManager.LayoutParams(
            WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.MATCH_PARENT,
            overlayType(),
            WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
            PixelFormat.TRANSLUCENT
        ).apply {
            windowAnimations = 0
        }
        card.scaleX = 0.93f
        card.scaleY = 0.93f
        card.alpha = 0f
        previewContainer = overlay
        previewCardView = card
        wm.addView(overlay, lp)
        card.animate()
            .scaleX(1f)
            .scaleY(1f)
            .alpha(1f)
            .setDuration(170)
            .setInterpolator(DecelerateInterpolator())
            .start()
        bindCurrent()
    }

    private fun sendSingleViaGalleryBubble(item: PictureItem) {
        val url = Prefs.getServerUrl(this)
        val tok = Prefs.getApiToken(this)
        Toast.makeText(this, "正在拉取高清图...", Toast.LENGTH_SHORT).show()
        netPool.execute {
            val file = ApiClient.ensureDiskFile(this, url, tok, item.previewUrl, "share/p_${item.id}.jpg")
            val ok = if (file != null) WeChatSender.saveToLatestGallery(this, file, item.id) else false
            mainHandler.post {
                if (ok) {
                    collapsePanel(immediate = true)
                    Toast.makeText(this, "✅ 已存最新照片！点微信右下角「+」即可看到发图气泡", Toast.LENGTH_LONG).show()
                } else {
                    Toast.makeText(this, "保存失败，请检查网络或相册权限", Toast.LENGTH_SHORT).show()
                }
            }
        }
    }

    private fun shareSingleToWeChat(item: PictureItem) {
        val url = Prefs.getServerUrl(this)
        val tok = Prefs.getApiToken(this)
        Toast.makeText(this, "正在准备高清图...", Toast.LENGTH_SHORT).show()
        netPool.execute {
            val file = ApiClient.ensureDiskFile(this, url, tok, item.previewUrl, "share/p_${item.id}.jpg")
            mainHandler.post {
                if (file != null) {
                    collapsePanel(immediate = true)
                    WeChatSender.shareImagesToWeChat(this, listOf(file))
                } else {
                    Toast.makeText(this, "图片下载失败", Toast.LENGTH_SHORT).show()
                }
            }
        }
    }

    private fun shareSelectedBatch() {
        val picks = selectedMap.values.toList().take(9)
        if (picks.isEmpty()) return
        val url = Prefs.getServerUrl(this)
        val tok = Prefs.getApiToken(this)
        Toast.makeText(this, "正在准备 ${picks.size} 张高清图...", Toast.LENGTH_SHORT).show()
        netPool.execute {
            val files = mutableListOf<File>()
            for (item in picks) {
                val f = ApiClient.ensureDiskFile(this, url, tok, item.previewUrl, "share/p_${item.id}.jpg")
                if (f != null) files.add(f)
            }
            mainHandler.post {
                if (files.isNotEmpty()) {
                    selectedMap.clear()
                    updateMultiBarUi()
                    adapter?.notifyDataSetChanged()
                    collapsePanel(immediate = true)
                    WeChatSender.shareImagesToWeChat(this, files)
                } else {
                    Toast.makeText(this, "高清图下载失败", Toast.LENGTH_SHORT).show()
                }
            }
        }
    }

    // ==================== 6. Fast 3-Column Grid Adapter ====================

    private inner class ThumbAdapter(
        private val onItemClick: (Int) -> Unit,
        private val onSelectToggle: (PictureItem) -> Unit,
    ) : RecyclerView.Adapter<ThumbAdapter.VH>() {

        inner class VH(
            val container: FrameLayout,
            val img: ImageView,
            val title: TextView,
            val privBadge: TextView,
            val checkBtn: TextView,
        ) : RecyclerView.ViewHolder(container)

        override fun onCreateViewHolder(parent: ViewGroup, viewType: Int): VH {
            val cellH = (resources.displayMetrics.widthPixels - dp(36)) / 3
            val box = FrameLayout(parent.context).apply {
                layoutParams = RecyclerView.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    cellH + dp(26)
                ).apply { setMargins(dp(3), dp(3), dp(3), dp(3)) }
                background = roundedBg(Color.parseColor("#131926"), Color.parseColor("#263147"), 8)
            }
            val img = ImageView(parent.context).apply {
                scaleType = ImageView.ScaleType.CENTER_CROP
                setBackgroundColor(Color.parseColor("#05080F"))
            }
            box.addView(img, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, cellH))

            val title = TextView(parent.context).apply {
                textSize = 10f
                setTextColor(Color.parseColor("#E2E8F0"))
                maxLines = 1
                ellipsize = TextUtils.TruncateAt.END
                gravity = Gravity.CENTER_VERTICAL
                setPadding(dp(4), 0, dp(4), 0)
            }
            box.addView(title, FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, dp(24), Gravity.BOTTOM
            ))

            val privBadge = TextView(parent.context).apply {
                text = "私密"
                textSize = 9f
                setTextColor(Color.WHITE)
                setTypeface(typeface, android.graphics.Typeface.BOLD)
                background = roundedBg(Color.parseColor("#DC2626"), 0, 4)
                setPadding(dp(4), dp(1), dp(4), dp(1))
                visibility = View.GONE
            }
            box.addView(privBadge, FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT,
                Gravity.TOP or Gravity.START
            ).apply { setMargins(dp(4), dp(4), 0, 0) })

            val checkBtn = TextView(parent.context).apply {
                textSize = 11f
                setTextColor(Color.WHITE)
                gravity = Gravity.CENTER
            }
            box.addView(checkBtn, FrameLayout.LayoutParams(
                dp(26), dp(26), Gravity.TOP or Gravity.END
            ).apply { setMargins(0, dp(3), dp(3), 0) })

            return VH(box, img, title, privBadge, checkBtn)
        }

        override fun getItemCount(): Int = currentItems.size

        override fun onBindViewHolder(holder: VH, position: Int) {
            val item = currentItems[position]
            holder.title.text = item.displayTitle()
            holder.privBadge.visibility = if (item.isPrivate) View.VISIBLE else View.GONE

            val selected = selectedMap.containsKey(item.id)
            holder.checkBtn.text = if (selected) "✓" else ""
            holder.checkBtn.background = roundedBg(
                if (selected) Color.parseColor("#07C160") else Color.parseColor("#990F172A"),
                if (selected) Color.parseColor("#6EE7B7") else Color.parseColor("#CBD5E1"),
                13
            )

            holder.container.setOnClickListener {
                val pos = holder.bindingAdapterPosition
                if (pos != RecyclerView.NO_POSITION) onItemClick(pos)
            }
            holder.checkBtn.setOnClickListener { onSelectToggle(item) }

            val cacheKey = "t_${item.id}"
            holder.img.tag = cacheKey
            val cached = ApiClient.getCachedBitmap(cacheKey)
            if (cached != null) {
                holder.img.setImageBitmap(cached)
            } else {
                holder.img.setImageBitmap(null)
                val url = Prefs.getServerUrl(this@FloatingSearchService)
                val tok = Prefs.getApiToken(this@FloatingSearchService)
                netPool.execute {
                    val bmp = ApiClient.loadBitmap(this@FloatingSearchService, url, tok, item.thumbUrl, cacheKey, "thumbs")
                    if (bmp != null) {
                        mainHandler.post {
                            if (holder.img.tag == cacheKey) {
                                holder.img.setImageBitmap(bmp)
                            }
                        }
                    }
                }
            }
        }
    }
}
