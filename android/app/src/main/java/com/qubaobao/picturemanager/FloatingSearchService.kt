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
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.ImageDecoder
import android.graphics.PixelFormat
import android.graphics.Rect
import android.graphics.drawable.AnimatedImageDrawable
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.StateListDrawable
import android.net.Uri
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
import android.view.GestureDetector
import android.view.Gravity
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.VelocityTracker
import android.view.View
import android.view.ViewConfiguration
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
import android.widget.ProgressBar
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import android.widget.VideoView
import android.window.OnBackInvokedCallback
import android.window.OnBackInvokedDispatcher
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import androidx.recyclerview.widget.GridLayoutManager
import androidx.recyclerview.widget.LinearLayoutManager
import androidx.recyclerview.widget.PagerSnapHelper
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
            "大G", "W463", "W464", "前杠", "后杠", "中网", "机盖", "轮毂", "卡钳",
            "尾翼", "碳纤维", "散件", "巴博斯", "Mansory", "库里南", "帕拉梅拉",
            "Urus", "揽胜", "卫士", "赛那", "坦克700"
        )
    }

    /**
     * Full-screen overlay root container that reliably intercepts system edge-back
     * gestures on BOTH normal apps AND the Android Home Screen / Launcher
     * (Android 13+ OnBackInvokedCallback PRIORITY_OVERLAY + legacy KEYCODE_BACK +
     * raw penetrated edge-swipe fallback for HyperOS/MIUI Desktop).
     */
    private inner class BackAwareFrameLayout(
        ctx: Context,
        private val edgeSlopDp: Int = 28,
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
            val edgeSlop = dp(edgeSlopDp).toFloat()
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
     * Bottom-anchored resizable sheet:
     *   1. Smoothly animates desiredHeightPx between Half-Screen and Full-Screen, clamping cleanly above IME.
     *   2. Intercepts downward pull gestures from ANYWHERE on the sheet once the grid is scrolled to the top,
     *      allowing effortless 1-finger pull-down-to-close right after opening!
     */
    private inner class ResizableSheetLayout(
        ctx: Context,
        var desiredHeightPx: Int,
    ) : LinearLayout(ctx) {
        var canChildScrollUp: () -> Boolean = { false }
        var isExcludedFromPullIntercept: (MotionEvent) -> Boolean = { false }
        var onPullStart: () -> Unit = {}
        var onPullMove: (dy: Float) -> Unit = {}
        var onPullEnd: (vy: Float) -> Unit = {}

        private val touchSlopPx: Float = ViewConfiguration.get(ctx).scaledTouchSlop.toFloat()
        private var downRawX = 0f
        private var topAnchorRawY = 0f
        private var pullAnchorY = 0f
        private var pullIntercepting = false
        private var touchExcluded = false
        private var pullVt: VelocityTracker? = null

        private fun addRawVelocity(ev: MotionEvent) {
            val rawEv = MotionEvent.obtain(ev)
            try {
                rawEv.setLocation(ev.rawX, ev.rawY)
                pullVt?.addMovement(rawEv)
            } finally {
                rawEv.recycle()
            }
        }

        override fun dispatchTouchEvent(ev: MotionEvent): Boolean {
            when (ev.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    downRawX = ev.rawX
                    topAnchorRawY = ev.rawY
                    pullIntercepting = false
                    touchExcluded = isExcludedFromPullIntercept(ev)
                    pullVt?.recycle()
                    pullVt = VelocityTracker.obtain()
                    addRawVelocity(ev)
                    return super.dispatchTouchEvent(ev)
                }
                MotionEvent.ACTION_MOVE -> {
                    addRawVelocity(ev)
                    if (pullIntercepting) {
                        onPullMove(ev.rawY - pullAnchorY)
                        return true
                    }
                    if (!touchExcluded) {
                        if (canChildScrollUp()) {
                            // Keep updating anchor while RecyclerView scrolls back to item 0 for a seamless handoff!
                            downRawX = ev.rawX
                            topAnchorRawY = ev.rawY
                        } else {
                            val dx = ev.rawX - downRawX
                            val dy = ev.rawY - topAnchorRawY
                            if (dy > touchSlopPx && dy > abs(dx) * 1.35f) {
                                pullIntercepting = true
                                pullAnchorY = ev.rawY
                                val cancelEv = MotionEvent.obtain(ev).apply { action = MotionEvent.ACTION_CANCEL }
                                try {
                                    super.dispatchTouchEvent(cancelEv)
                                } finally {
                                    cancelEv.recycle()
                                }
                                onPullStart()
                                return true
                            }
                        }
                    }
                    return super.dispatchTouchEvent(ev)
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                    if (pullIntercepting) {
                        addRawVelocity(ev)
                        pullVt?.computeCurrentVelocity(1000)
                        val vy = pullVt?.yVelocity ?: 0f
                        pullVt?.recycle()
                        pullVt = null
                        pullIntercepting = false
                        onPullEnd(vy)
                        return true
                    }
                    pullVt?.recycle()
                    pullVt = null
                    return super.dispatchTouchEvent(ev)
                }
            }
            return super.dispatchTouchEvent(ev)
        }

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
    private var contactStripView: View? = null
    private var contactStripHideRunnable: Runnable? = null

    private var panelContainer: View? = null
    private var panelDimScrim: View? = null
    private var panelSheet: ResizableSheetLayout? = null
    private var panelParams: WindowManager.LayoutParams? = null
    private var sheetHeightAnimator: ValueAnimator? = null
    private var isPanelFullScreen: Boolean = false

    private var previewContainer: View? = null
    private var previewCardView: View? = null
    private var folderPickerContainer: View? = null
    private var aiProfilePickerContainer: View? = null
    private var tagEditorContainer: View? = null

    private var searchInput: EditText? = null
    private var clearBtnView: Button? = null
    private var micBtn: Button? = null
    private var privBtn: Button? = null
    private var fullToggleBtn: Button? = null
    private var updatePillBtn: Button? = null
    private var folderFilterBtn: TextView? = null
    private var aiSearchBtn: TextView? = null
    private var aiResultBanner: LinearLayout? = null
    private var aiResultTitleTv: TextView? = null
    private var aiResultBodyTv: TextView? = null
    private var aiLoadingOverlay: LinearLayout? = null
    private var aiLoadingProfileTv: TextView? = null
    private var aiLoadingTimerTv: TextView? = null
    private var aiLoadingTicker: Runnable? = null
    private var aiSearchStartedAtMs: Long = 0L
    private val quickChipViews = LinkedHashMap<String, TextView>()
    private var intentText: TextView? = null
    private var statusText: TextView? = null
    private var multiBar: LinearLayout? = null
    private var multiDeleteBtn: Button? = null
    private var multiSaveBtn: Button? = null
    private var multiSendBtn: Button? = null
    private var multiDeleteConfirmUntilMs: Long = 0L
    private var gridRv: RecyclerView? = null
    private var adapter: ThumbAdapter? = null

    private var currentItems: List<PictureItem> = emptyList()
    private var currentTotalMatches: Int = 0
    private var currentLoadedQuery: String = ""
    private var currentLoadedScope: String = "sample"
    private var currentLoadedFolders: List<String> = emptyList()
    private var isLoadingMore: Boolean = false
    private var isAiSearchResultActive: Boolean = false
    private val selectedMap = LinkedHashMap<String, PictureItem>()
    private var selectedFolders: LinkedHashSet<String> = LinkedHashSet()
    private var cachedFolders: List<FolderItem> = emptyList()
    private var cachedFoldersScope: String = ""
    private var scopeMode: String = "sample" // sample | all | private
    private var canAccessPrivate: Boolean = true
    private var lastCollapseTimeMs: Long = 0L
    private var lastManualQuery: String = ""
    private var lastQueryChatTitle: String = ""
    private var currentQueryFromAuto: Boolean = false
    private var searchDebounce: Runnable? = null
    private var suppressWatcherOnce: Boolean = false
    private var isPanelAnimatingOut: Boolean = false
    private var isPreviewAnimatingOut: Boolean = false

    // Voice & clear state guards
    private var lastKeystrokeTimeMs: Long = 0L
    private var querySettledForVoiceReplace: Boolean = false
    private var autoDebounce: Runnable? = null
    private var autoHideStripRunnable: Runnable? = null
    private var tempGalleryCleanupRunnable: Runnable? = null
    private var lastAutoQuery: String = ""
    private var lastAutoTimeMs: Long = 0L
    private var lastAutoChatTitle: String = ""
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
        scheduleTempGalleryCleanup(delayMs = 1500L)
        LocalSyncManager.registerObserver(this)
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
        LocalSyncManager.unregisterObserver(this)
        WeChatInputWatcherService.listener = null
        searchDebounce?.let { mainHandler.removeCallbacks(it) }
        stopAiLoadingTicker()
        autoDebounce?.let { mainHandler.removeCallbacks(it) }
        autoHideStripRunnable?.let { mainHandler.removeCallbacks(it) }
        contactStripHideRunnable?.let { mainHandler.removeCallbacks(it) }
        tempGalleryCleanupRunnable?.let { mainHandler.removeCallbacks(it) }
        tempGalleryCleanupRunnable = null
        sheetHeightAnimator?.cancel()
        sheetHeightAnimator = null
        stopVoiceRecognition()
        cancelAndRemoveView(tagEditorContainer)
        cancelAndRemoveView(aiProfilePickerContainer)
        cancelAndRemoveView(folderPickerContainer)
        cancelAndRemoveView(previewContainer)
        cancelAndRemoveView(stripView)
        cancelAndRemoveView(contactStripView)
        cancelAndRemoveView(panelContainer)
        cancelAndRemoveView(bubbleView)
        tagEditorContainer = null
        aiProfilePickerContainer = null
        folderPickerContainer = null
        previewContainer = null
        previewCardView = null
        stripView = null
        contactStripView = null
        panelContainer = null
        panelDimScrim = null
        panelSheet = null
        panelParams = null
        bubbleView = null
        val appCtx = applicationContext
        Thread { WeChatSender.cleanupExpiredTempGallery(appCtx) }.start()
        netPool.shutdownNow()
        super.onDestroy()
    }

    private fun scheduleTempGalleryCleanup(delayMs: Long = WeChatSender.TEMP_GALLERY_TTL_MS + 2000L) {
        tempGalleryCleanupRunnable?.let { mainHandler.removeCallbacks(it) }
        val r = Runnable {
            tempGalleryCleanupRunnable = null
            if (!isRunning) return@Runnable
            netPool.execute {
                val remainMs = WeChatSender.cleanupExpiredTempGallery(this)
                if (remainMs > 0L && isRunning) {
                    mainHandler.post {
                        if (isRunning && tempGalleryCleanupRunnable == null) {
                            scheduleTempGalleryCleanup(remainMs.coerceAtLeast(3000L) + 1500L)
                        }
                    }
                }
            }
        }
        tempGalleryCleanupRunnable = r
        mainHandler.postDelayed(r, delayMs.coerceAtLeast(500L))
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
            setColor(Color.parseColor("#F814161D"))
            cornerRadii = floatArrayOf(r, r, r, r, 0f, 0f, 0f, 0f)
            setStroke(dp(1), Color.parseColor("#2E3240"))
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

    private fun isPointInView(v: View, rawX: Float, rawY: Float): Boolean {
        val loc = IntArray(2)
        v.getLocationOnScreen(loc)
        return rawX >= loc[0] && rawX <= loc[0] + v.width && rawY >= loc[1] && rawY <= loc[1] + v.height
    }

    private fun shortChatLabel(maxLen: Int = 5): String {
        val t = WeChatInputWatcherService.getFreshChatTitle()
        if (t.isBlank()) return ""
        return if (t.length > maxLen) t.take(maxLen) + "…" else t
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
        refreshQuickChipsHighlight(text)
    }

    private fun isQuickChipInQuery(query: String, kw: String): Boolean {
        val q = query.trim()
        if (q.isEmpty()) return false
        val tokens = q.split(Regex("\\s+")).filter { it.isNotBlank() }
        if (tokens.any { it.equals(kw, ignoreCase = true) }) return true
        return Regex("(?<![a-zA-Z0-9/])${Regex.escape(kw)}(?![a-zA-Z0-9/])", RegexOption.IGNORE_CASE)
            .containsMatchIn(q)
    }

    private fun refreshQuickChipsHighlight(queryOverride: String? = null) {
        if (quickChipViews.isEmpty()) return
        val cur = (queryOverride ?: searchInput?.text?.toString().orEmpty()).trim()
        for ((kw, tv) in quickChipViews) {
            val active = isQuickChipInQuery(cur, kw)
            if (active) {
                tv.setTextColor(Color.WHITE)
                tv.background = clickableBg(
                    Color.parseColor("#0A84FF"),
                    Color.parseColor("#0070E0"),
                    Color.parseColor("#60A5FA"),
                    16
                )
            } else {
                tv.setTextColor(Color.parseColor("#E5E5EA"))
                tv.background = clickableBg(
                    Color.parseColor("#222634"),
                    Color.parseColor("#0A84FF"),
                    Color.parseColor("#35394A"),
                    16
                )
            }
        }
    }

    private fun toggleOrAppendQuickChip(kw: String) {
        val cur = searchInput?.text?.toString()?.trim().orEmpty()
        val tokens = cur.split(Regex("\\s+")).filter { it.isNotBlank() }.toMutableList()
        val exactIdx = tokens.indexOfFirst { it.equals(kw, ignoreCase = true) }
        val nextQuery = when {
            exactIdx >= 0 -> {
                tokens.removeAt(exactIdx)
                tokens.joinToString(" ")
            }
            cur.isNotBlank() && isQuickChipInQuery(cur, kw) -> {
                cur.replaceFirst(
                    Regex("(?<![a-zA-Z0-9/])${Regex.escape(kw)}(?![a-zA-Z0-9/])", RegexOption.IGNORE_CASE),
                    " "
                ).replace(Regex("\\s+"), " ").trim()
            }
            cur.isBlank() -> kw
            else -> "$cur $kw"
        }
        currentQueryFromAuto = false
        lastManualQuery = nextQuery
        val chatNow = WeChatInputWatcherService.getFreshChatTitle()
        if (chatNow.isNotBlank()) lastQueryChatTitle = chatNow
        setQueryProgrammatically(nextQuery, markSettled = true)
        triggerSearchNow()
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
        lastAutoChatTitle = ""
        lastManualQuery = ""
        lastQueryChatTitle = ""
        currentQueryFromAuto = false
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
                setColor(Color.parseColor("#EB0A84FF"))
                cornerRadius = dp(27).toFloat()
                setStroke(dp(1), Color.parseColor("#66FFFFFF"))
            }
            elevation = dp(8).toFloat()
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
                    pill.animate().cancel()
                    pill.animate().scaleX(0.90f).scaleY(0.90f).setDuration(85L).start()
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
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                    pill.animate().cancel()
                    pill.animate().scaleX(1f).scaleY(1f).setDuration(200L).setInterpolator(UiKit.APPLE_SPRING).start()
                    if (ev.action == MotionEvent.ACTION_UP) {
                        if (!moved) {
                            UiKit.hapticTick(pill)
                            openPanel()
                        } else {
                            Prefs.setBubbleY(this@FloatingSearchService, lp.y)
                        }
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
                val activeFolders = Prefs.getSelectedFolders(this)
                val res = ApiClient.search(
                    url,
                    tok,
                    rawSentence,
                    scope = "sample",
                    limit = 12,
                    offset = 0,
                    mode = "sentence",
                    folders = activeFolders
                )
                if (!res.triggered || res.items.isEmpty() || res.suggestedQuery.isBlank()) {
                    return@execute
                }
                mainHandler.post {
                    if (!isRunning) return@post
                    val now = System.currentTimeMillis()
                    if (res.suggestedQuery == dismissedAutoQuery && now - dismissedAutoTimeMs < 3_000L) {
                        return@post
                    }
                    lastAutoQuery = res.suggestedQuery
                    lastAutoTimeMs = now
                    lastAutoChatTitle = WeChatInputWatcherService.getFreshChatTitle()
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
                setColor(Color.parseColor("#EB30D158"))
                cornerRadius = dp(27).toFloat()
                setStroke(dp(1), Color.parseColor("#88FFFFFF"))
            }
        } else {
            pill.text = "找图"
            pill.textSize = 13f
            pill.background = GradientDrawable().apply {
                setColor(Color.parseColor("#EB0A84FF"))
                cornerRadius = dp(27).toFloat()
                setStroke(dp(1), Color.parseColor("#66FFFFFF"))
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
                setColor(Color.parseColor("#F614161D"))
                cornerRadius = dp(16).toFloat()
                setStroke(dp(1), Color.parseColor("#2E3240"))
            }
            setPadding(dp(12), dp(9), dp(12), dp(10))
            elevation = dp(10).toFloat()
        }

        val hdr = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        val label = TextView(this).apply {
            text = "✨ 识别：$suggestedQuery（${total}张）"
            textSize = 12.5f
            setTextColor(Color.parseColor("#64D2FF"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        val expandBtn = TextView(this).apply {
            text = "展开全部"
            textSize = 12f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            background = clickableBg(Color.parseColor("#0A84FF"), Color.parseColor("#0070E0"), 0, 10)
            setPadding(dp(10), dp(4), dp(10), dp(4))
            UiKit.attachSpringPress(this, 0.95f)
            setOnClickListener {
                UiKit.hapticTick(this)
                dismissQuickStrip(animated = false)
                openPanel(prefillQuery = suggestedQuery)
            }
        }
        val closeX = TextView(this).apply {
            text = " ✕ "
            textSize = 13f
            setTextColor(Color.parseColor("#98989F"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            background = clickableBg(Color.parseColor("#252834"), Color.parseColor("#35394A"), 0, 10)
            setPadding(dp(6), dp(3), dp(6), dp(3))
            UiKit.attachSpringPress(this, 0.92f)
            setOnClickListener {
                UiKit.hapticTick(this)
                dismissQuickStrip(animated = true)
            }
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

    // ==================== 1C. Contact Paste-Helper Strip (For 10,000+ WeChat Contacts!) ====================

    private fun dismissContactHelperStrip(animated: Boolean = true) {
        contactStripHideRunnable?.let { mainHandler.removeCallbacks(it) }
        val wrapper = contactStripView as? ViewGroup
        val v = contactStripView ?: return
        contactStripView = null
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
            .translationY(-dp(72).toFloat())
            .alpha(0f)
            .setDuration(150)
            .setInterpolator(AccelerateInterpolator())
            .setListener(object : AnimatorListenerAdapter() {
                override fun onAnimationEnd(animation: Animator) = finishRemove()
                override fun onAnimationCancel(animation: Animator) = finishRemove()
            })
            .start()
    }

    /**
     * Floating top reminder shown when entering WeChat's ShareImgUI contact picker:
     * displays the exact current chat contact name (already copied to clipboard!) so users with
     * 10,000+ contacts just tap WeChat's search box and paste once instead of scrolling!
     */
    private fun showContactPasteHelperStrip(contactName: String) {
        if (!isRunning || contactName.isBlank()) return
        dismissContactHelperStrip(animated = false)

        val wrapper = FrameLayout(this)
        val bar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            background = GradientDrawable().apply {
                setColor(Color.parseColor("#F5064E3B"))
                cornerRadius = dp(12).toFloat()
                setStroke(dp(2), Color.parseColor("#34D399"))
            }
            setPadding(dp(12), dp(8), dp(10), dp(8))
            elevation = dp(8).toFloat()
        }

        val tv = TextView(this).apply {
            text = "📋 已复制当前对话「$contactName」· 点微信顶部搜索粘贴直达"
            textSize = 12f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            maxLines = 2
            ellipsize = TextUtils.TruncateAt.END
        }
        val recopyBtn = TextView(this).apply {
            text = "重复制"
            textSize = 11.5f
            setTextColor(Color.parseColor("#052E16"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            background = clickableBg(Color.parseColor("#34D399"), Color.parseColor("#10B981"), 0, 8)
            setPadding(dp(8), dp(4), dp(8), dp(4))
            setOnClickListener {
                WeChatSender.copyTextToClipboard(this@FloatingSearchService, "WeChatContact", contactName)
                Toast.makeText(this@FloatingSearchService, "已复制「$contactName」", Toast.LENGTH_SHORT).show()
            }
        }
        val closeX = TextView(this).apply {
            text = " ✕ "
            textSize = 13f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            background = clickableBg(Color.parseColor("#EA580C"), Color.parseColor("#C2410C"), 0, 8)
            setPadding(dp(5), dp(3), dp(5), dp(3))
            setOnClickListener { dismissContactHelperStrip(animated = true) }
        }

        bar.addView(tv, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(8) })
        bar.addView(recopyBtn, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply { rightMargin = dp(6) })
        bar.addView(closeX, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT))
        wrapper.addView(bar, FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.WRAP_CONTENT))

        val lp = WindowManager.LayoutParams(
            WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.WRAP_CONTENT,
            overlayType(),
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL,
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL
            x = 0
            y = dp(44)
            width = resources.displayMetrics.widthPixels - dp(20)
            windowAnimations = 0
        }

        bar.translationY = -dp(72).toFloat()
        bar.alpha = 0f
        contactStripView = wrapper
        wm.addView(wrapper, lp)
        bar.animate()
            .translationY(0f)
            .alpha(1f)
            .setDuration(190)
            .setInterpolator(DecelerateInterpolator())
            .start()

        val hideTask = Runnable { dismissContactHelperStrip(animated = true) }
        contactStripHideRunnable = hideTask
        mainHandler.postDelayed(hideTask, 14_000L)
    }

    // ==================== 2. Half-Screen <-> Full-Screen Draggable Bottom Sheet ====================

    private fun openPanel(prefillQuery: String? = null) {
        if (!isRunning) return
        if (isPanelAnimatingOut && panelContainer != null) {
            collapsePanel(immediate = true)
        }
        if (panelContainer != null) {
            if (!prefillQuery.isNullOrBlank()) {
                currentQueryFromAuto = true
                val anyAutoClear = Prefs.isAutoClearSearchEnabled(this) &&
                    (Prefs.isAutoClearOnChatSwitchEnabled(this) || Prefs.isAutoClearOnTimeoutEnabled(this))
                if (anyAutoClear) {
                    lastManualQuery = prefillQuery
                }
                val chatNow = WeChatInputWatcherService.getFreshChatTitle()
                if (chatNow.isNotBlank()) lastQueryChatTitle = chatNow
                setQueryProgrammatically(prefillQuery, markSettled = true)
                triggerSearchNow()
            }
            return
        }

        isPanelAnimatingOut = false
        isPanelFullScreen = false
        selectedFolders = Prefs.getSelectedFolders(this)
        // Capture the live WeChat chat header right BEFORE adding our overlay so even switching chats without typing shows the exact contact name!
        WeChatInputWatcherService.refreshChatTitleNow()
        dismissQuickStrip(animated = false)
        dismissContactHelperStrip(animated = false)
        bubbleView?.let { b ->
            b.animate().setListener(null).cancel()
            b.scaleX = 1f
            b.scaleY = 1f
            b.alpha = 1f
            b.visibility = View.GONE
        }
        updateBubbleBadge(0)
        checkCapabilitiesAndUpdateAsync(forceUpdateCheck = false)
        netPool.execute { WeChatSender.cleanupExpiredTempGallery(this) }

        val now = System.currentTimeMillis()
        if (lastCollapseTimeMs > 0 && now - lastCollapseTimeMs > PRIVATE_AUTO_RESET_MS) {
            scopeMode = "sample"
        }

        val currentChatTitle = WeChatInputWatcherService.getFreshChatTitle()
        val autoClearMaster = Prefs.isAutoClearSearchEnabled(this)
        val clearOnChatSwitch = autoClearMaster && Prefs.isAutoClearOnChatSwitchEnabled(this)
        val clearOnTimeout = autoClearMaster && Prefs.isAutoClearOnTimeoutEnabled(this)
        val anyAutoClearActive = clearOnChatSwitch || clearOnTimeout
        val autoClearMs = Prefs.getAutoClearSearchSeconds(this) * 1000L

        if (anyAutoClearActive) {
            val timedOut = clearOnTimeout && lastCollapseTimeMs > 0L && (now - lastCollapseTimeMs) >= autoClearMs
            val chatSwitched = clearOnChatSwitch &&
                currentChatTitle.isNotBlank() &&
                lastQueryChatTitle.isNotBlank() &&
                currentChatTitle != lastQueryChatTitle
            if (timedOut || chatSwitched) {
                lastManualQuery = ""
                lastQueryChatTitle = ""
                currentQueryFromAuto = false
            }
        } else if (currentQueryFromAuto) {
            lastManualQuery = ""
            currentQueryFromAuto = false
        }

        val autoTtlMs = maxOf(AUTO_SUGGEST_TTL_MS, if (clearOnTimeout) autoClearMs else 0L)
        val autoChatSwitched = clearOnChatSwitch &&
            currentChatTitle.isNotBlank() &&
            lastAutoChatTitle.isNotBlank() &&
            currentChatTitle != lastAutoChatTitle
        if (autoChatSwitched || (lastAutoTimeMs > 0L && now - lastAutoTimeMs > autoTtlMs)) {
            lastAutoQuery = ""
            lastAutoTimeMs = 0L
            lastAutoChatTitle = ""
        }

        val initialQuery = when {
            !prefillQuery.isNullOrBlank() -> {
                currentQueryFromAuto = true
                if (anyAutoClearActive) {
                    lastManualQuery = prefillQuery
                }
                if (currentChatTitle.isNotBlank()) lastQueryChatTitle = currentChatTitle
                prefillQuery
            }
            lastAutoQuery.isNotBlank() -> {
                val q = lastAutoQuery
                lastAutoQuery = ""
                lastAutoTimeMs = 0L
                lastAutoChatTitle = ""
                currentQueryFromAuto = true
                if (anyAutoClearActive) {
                    lastManualQuery = q
                }
                if (currentChatTitle.isNotBlank()) lastQueryChatTitle = currentChatTitle
                q
            }
            else -> {
                currentQueryFromAuto = false
                if (lastManualQuery.isNotBlank() && currentChatTitle.isNotBlank()) {
                    lastQueryChatTitle = currentChatTitle
                }
                lastManualQuery
            }
        }

        val dm = resources.displayMetrics
        val halfHeightPx = (dm.heightPixels * 0.62f).toInt()

        val container = BackAwareFrameLayout(this, edgeSlopDp = 28) { collapsePanel() }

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

        // Unified sheet drag engine (shared by BOTH top drag handle AND list-top pull-down!)
        var dragBaseH = halfHeightPx
        fun applySheetDragMove(dy: Float) {
            val fullH = getFullHeightPx()
            val proposedH = dragBaseH - dy.toInt()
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

        fun finishSheetDrag(vy: Float) {
            val fullH = getFullHeightPx()
            val curH = sheetCard.desiredHeightPx
            val downOffset = sheetCard.translationY
            val midH = (halfHeightPx + fullH) / 2

            val shouldClose = downOffset > dp(68) ||
                (downOffset > dp(14) && vy > 700f) ||
                (!isPanelFullScreen && vy > 1100f && curH <= halfHeightPx + dp(12)) ||
                (isPanelFullScreen && downOffset > dp(32) && vy > 1350f)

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
        }

        fun attachSheetDragTouch(targetView: View, toggleOnTap: Boolean) {
            var downRawY = 0f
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
                        dragBaseH = sheetCard.desiredHeightPx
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
                            applySheetDragMove(dy)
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
                        finishSheetDrag(vy)
                        moved = false
                        true
                    }
                    else -> false
                }
            }
        }

        // Top Drag Handle Bar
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
                val intent = Intent(this@FloatingSearchService, MainActivity::class.java).apply {
                    putExtra(MainActivity.EXTRA_AUTO_UPDATE, true)
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                }
                startActivity(intent)
                mainHandler.postDelayed({ collapsePanel(immediate = true) }, 120)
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
            setTextColor(Color.parseColor("#E5E5EA"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(10), 0, dp(10), 0)
            minWidth = 0
            minimumWidth = 0
            background = clickableBg(Color.parseColor("#252834"), Color.parseColor("#35394A"), Color.parseColor("#3A3F52"), 10)
            UiKit.attachSpringPress(this, 0.94f)
            setOnClickListener {
                UiKit.hapticTick(this)
                collapsePanel()
            }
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
            textSize = 12.5f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(10), 0, dp(10), 0)
            minWidth = dp(48)
            minimumWidth = dp(48)
            background = clickableBg(Color.parseColor("#FF9F0A"), Color.parseColor("#D98200"), 0, 12)
            visibility = if (initialQuery.isEmpty()) View.GONE else View.VISIBLE
            UiKit.attachSpringPress(this, 0.94f)
            setOnClickListener {
                UiKit.hapticTick(this)
                clearQueryCompletely(runEmptySearch = true)
            }
        }
        clearBtnView = clearBtn

        val input = EditText(this).apply {
            hint = "说话或输入车型（如：库里南前杠、大鸡63）"
            textSize = 15f
            setTextColor(Color.WHITE)
            setHintTextColor(Color.parseColor("#8E8E93"))
            background = roundedBg(Color.parseColor("#1D202A"), Color.parseColor("#35394A"), 12)
            setPadding(dp(13), dp(8), dp(10), dp(8))
            isSingleLine = true
            imeOptions = EditorInfo.IME_ACTION_SEARCH
            setOnEditorActionListener { _, actionId, _ ->
                if (actionId == EditorInfo.IME_ACTION_SEARCH) {
                    hideKeyboard(this)
                    triggerSearchNow()
                    true
                } else false
            }
            addTextChangedListener(object : TextWatcher {
                override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
                override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {
                    if (!suppressWatcherOnce) {
                        lastKeystrokeTimeMs = System.currentTimeMillis()
                        querySettledForVoiceReplace = false
                    }
                }

                override fun afterTextChanged(s: Editable?) {
                    val cur = s?.toString().orEmpty()
                    clearBtn.visibility = if (cur.isEmpty()) View.GONE else View.VISIBLE
                    if (!suppressWatcherOnce) {
                        if (cur.isEmpty()) {
                            if (lastManualQuery.isNotBlank()) {
                                dismissedAutoQuery = lastManualQuery
                                dismissedAutoTimeMs = System.currentTimeMillis()
                            }
                            lastAutoQuery = ""
                            lastAutoTimeMs = 0L
                            lastAutoChatTitle = ""
                            querySettledForVoiceReplace = false
                        }
                        currentQueryFromAuto = false
                        lastManualQuery = cur.trim()
                        val chatNow = WeChatInputWatcherService.getFreshChatTitle()
                        if (chatNow.isNotBlank()) lastQueryChatTitle = chatNow
                        refreshQuickChipsHighlight(cur)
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

        // Row 2: Sticky Folder Scope Pill + Quick Hot Brand Chips
        val chipBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, dp(8), 0, dp(6))
        }
        val folderPill = TextView(this).apply {
            textSize = 12.5f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(10), dp(5), dp(10), dp(5))
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            setOnClickListener { openFolderPickerModal() }
        }
        folderFilterBtn = folderPill
        updateFolderFilterPillUi()
        chipBar.addView(folderPill, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.WRAP_CONTENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { rightMargin = dp(6) })

        // Split Ergonomic AI Deep Search Pill: [ ✨ AI深搜 | ▾ ] (1-tap search + 1-tap switch profile!)
        val aiSplitPill = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            background = roundedBg(Color.parseColor("#4F46E5"), Color.parseColor("#818CF8"), 16)
        }
        val aiPill = TextView(this).apply {
            text = "✨ AI深搜"
            textSize = 12.5f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(10), dp(5), dp(7), dp(5))
            maxLines = 1
            UiKit.attachSpringPress(this, 0.95f)
            setOnClickListener {
                UiKit.hapticTick(this)
                triggerAiDeepSearch()
            }
            setOnLongClickListener {
                UiKit.hapticTick(this)
                openAiProfileQuickPicker()
                true
            }
        }
        val aiSplitDivider = View(this).apply {
            setBackgroundColor(Color.parseColor("#66C7D2FE"))
        }
        val aiSwitchArrow = TextView(this).apply {
            text = "▾"
            contentDescription = "切换AI方案"
            textSize = 12.5f
            setTextColor(Color.parseColor("#E0E7FF"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(7), dp(5), dp(9), dp(5))
            UiKit.attachSpringPress(this, 0.92f)
            setOnClickListener {
                UiKit.hapticTick(this)
                openAiProfileQuickPicker()
            }
        }
        aiSplitPill.addView(aiPill)
        aiSplitPill.addView(aiSplitDivider, LinearLayout.LayoutParams(dp(1), dp(14)))
        aiSplitPill.addView(aiSwitchArrow)
        aiSearchBtn = aiPill
        chipBar.addView(aiSplitPill, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.WRAP_CONTENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { rightMargin = dp(6) })

        val chipScroll = HorizontalScrollView(this).apply { isHorizontalScrollBarEnabled = false }
        val chipRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
        }
        quickChipViews.clear()
        for (kw in QUICK_CHIPS) {
            val chip = TextView(this).apply {
                text = kw
                textSize = 13f
                setTextColor(Color.parseColor("#E5E5EA"))
                setTypeface(typeface, android.graphics.Typeface.BOLD)
                background = clickableBg(Color.parseColor("#222634"), Color.parseColor("#0A84FF"), Color.parseColor("#35394A"), 16)
                setPadding(dp(12), dp(5), dp(12), dp(5))
                UiKit.attachSpringPress(this, 0.94f)
                setOnClickListener {
                    UiKit.hapticTick(this)
                    toggleOrAppendQuickChip(kw)
                }
            }
            quickChipViews[kw] = chip
            chipRow.addView(chip, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { rightMargin = dp(6) })
        }
        refreshQuickChipsHighlight(initialQuery)
        chipScroll.addView(chipRow)
        chipBar.addView(chipScroll, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        sheetCard.addView(chipBar)

        // Row 3: Live Intent Understanding Line + Collapsible Multi-Line AI Result Banner
        val intentTv = TextView(this).apply {
            textSize = 11f
            setTextColor(Color.parseColor("#6EE7B7"))
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            setPadding(dp(2), 0, dp(2), dp(4))
        }
        intentText = intentTv
        sheetCard.addView(intentTv)

        val aiBanner = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = roundedBg(Color.parseColor("#181B38"), Color.parseColor("#4F46E5"), 12)
            setPadding(dp(11), dp(8), dp(10), dp(8))
            visibility = View.GONE
        }
        val aiBannerHdr = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, 0, 0, dp(4))
        }
        val aiBannerTitle = TextView(this).apply {
            textSize = 11.5f
            setTextColor(Color.parseColor("#A5B4FC"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        val aiBannerSwitchPill = TextView(this).apply {
            text = "切换方案 ▾"
            textSize = 11f
            setTextColor(Color.parseColor("#E0E7FF"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(8), dp(3), dp(8), dp(3))
            background = clickableBg(Color.parseColor("#2A2E5C"), Color.parseColor("#373C75"), Color.parseColor("#6366F1"), 9)
            UiKit.attachSpringPress(this, 0.94f)
            setOnClickListener {
                UiKit.hapticTick(this)
                openAiProfileQuickPicker()
            }
        }
        aiBannerHdr.addView(aiBannerTitle, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(8) })
        aiBannerHdr.addView(aiBannerSwitchPill)
        val aiBannerBody = TextView(this).apply {
            textSize = 12.5f
            setTextColor(Color.parseColor("#EEF2FF"))
            maxLines = 3
            ellipsize = TextUtils.TruncateAt.END
            setLineSpacing(dp(2).toFloat(), 1.0f)
        }
        aiBanner.addView(aiBannerHdr)
        aiBanner.addView(aiBannerBody)
        aiResultBanner = aiBanner
        aiResultTitleTv = aiBannerTitle
        aiResultBodyTv = aiBannerBody
        sheetCard.addView(aiBanner, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(6) })

        // Row 4: 3-Column Fast Thumbnail Grid + Centered AI Thinking State Overlay
        val gridHost = FrameLayout(this)
        val gridLm = GridLayoutManager(this@FloatingSearchService, 3)
        val rv = RecyclerView(this).apply {
            layoutManager = gridLm
            overScrollMode = View.OVER_SCROLL_NEVER
        }
        val thumbAdapter = ThumbAdapter(
            onItemClick = { idx -> openPreviewModal(idx) },
            onSelectToggle = { item -> toggleSelect(item) }
        )
        adapter = thumbAdapter
        gridRv = rv
        rv.adapter = thumbAdapter
        rv.addOnScrollListener(object : RecyclerView.OnScrollListener() {
            override fun onScrolled(recyclerView: RecyclerView, dx: Int, dy: Int) {
                if (dy <= 0 || isLoadingMore) return
                val lastVis = gridLm.findLastVisibleItemPosition()
                if (currentItems.size < currentTotalMatches && lastVis >= currentItems.size - 9) {
                    loadMoreResults()
                }
            }
        })
        gridHost.addView(rv, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT
        ))

        val aiLoadingWrap = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            setBackgroundColor(Color.parseColor("#E60F121C"))
            setPadding(dp(20), dp(16), dp(20), dp(16))
            visibility = View.GONE
            isClickable = true
        }
        val aiLoadingCard = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            background = roundedBg(Color.parseColor("#181B38"), Color.parseColor("#6366F1"), 16)
            setPadding(dp(20), dp(18), dp(20), dp(16))
        }
        val spinner = ProgressBar(this).apply {
            isIndeterminate = true
            indeterminateTintList = ColorStateList.valueOf(Color.parseColor("#818CF8"))
        }
        aiLoadingCard.addView(spinner, LinearLayout.LayoutParams(dp(34), dp(34)).apply { bottomMargin = dp(10) })
        aiLoadingCard.addView(TextView(this).apply {
            text = "✨ AI 正在深度搜图"
            textSize = 15.5f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            gravity = Gravity.CENTER
        })
        val loadProfTv = TextView(this).apply {
            textSize = 12f
            setTextColor(Color.parseColor("#A5B4FC"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(10), dp(3), dp(10), dp(3))
            background = roundedBg(Color.parseColor("#262A54"), Color.parseColor("#4F46E5"), 10)
            gravity = Gravity.CENTER
        }
        aiLoadingProfileTv = loadProfTv
        aiLoadingCard.addView(loadProfTv, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { topMargin = dp(8); bottomMargin = dp(8) })
        val loadTimerTv = TextView(this).apply {
            textSize = 12f
            setTextColor(Color.parseColor("#CBD5E1"))
            gravity = Gravity.CENTER
            setLineSpacing(dp(2).toFloat(), 1.0f)
        }
        aiLoadingTimerTv = loadTimerTv
        aiLoadingCard.addView(loadTimerTv, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(12) })

        val loadActionRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER
        }
        val loadSwitchBtn = TextView(this).apply {
            text = "切换方案"
            textSize = 12.5f
            setTextColor(Color.parseColor("#E0E7FF"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(14), dp(7), dp(14), dp(7))
            background = clickableBg(Color.parseColor("#2A2E5C"), Color.parseColor("#373C75"), Color.parseColor("#6366F1"), 10)
            setOnClickListener { openAiProfileQuickPicker() }
        }
        val loadCancelBtn = TextView(this).apply {
            text = "取消"
            textSize = 12.5f
            setTextColor(Color.parseColor("#CBD5E1"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(14), dp(7), dp(14), dp(7))
            background = clickableBg(Color.parseColor("#25293A"), Color.parseColor("#353A50"), Color.parseColor("#3F455E"), 10)
            setOnClickListener {
                searchSeq.incrementAndGet()
                stopAiLoadingTicker()
                aiLoadingOverlay?.visibility = View.GONE
                aiSearchBtn?.text = "✨ AI深搜"
                isAiSearchResultActive = false
                statusText?.text = "取宝宝找图 · 已取消 AI 深搜"
            }
        }
        loadActionRow.addView(loadSwitchBtn, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { rightMargin = dp(10) })
        loadActionRow.addView(loadCancelBtn)
        aiLoadingCard.addView(loadActionRow)
        aiLoadingWrap.addView(aiLoadingCard, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ))
        aiLoadingOverlay = aiLoadingWrap
        gridHost.addView(aiLoadingWrap, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT
        ))
        sheetCard.addView(gridHost, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f))

        // Wire list-top seamless pull-down-to-close into ResizableSheetLayout!
        sheetCard.canChildScrollUp = { rv.canScrollVertically(-1) }
        sheetCard.isExcludedFromPullIntercept = { ev ->
            isPointInView(handleWrap, ev.rawX, ev.rawY) ||
                isPointInView(statTv, ev.rawX, ev.rawY) ||
                isPointInView(chipBar, ev.rawX, ev.rawY)
        }
        sheetCard.onPullStart = {
            sheetHeightAnimator?.cancel()
            sheetHeightAnimator = null
            sheetCard.animate().setListener(null).cancel()
            searchInput?.let { hideKeyboard(it) }
            dragBaseH = sheetCard.desiredHeightPx
        }
        sheetCard.onPullMove = { dy ->
            // List-top pull only drags downward (never hijacks scrolling thumbnails upward!)
            applySheetDragMove(dy.coerceAtLeast(0f))
        }
        sheetCard.onPullEnd = { vy ->
            finishSheetDrag(vy)
        }

        // Row 5: Bottom Multi-Select Action Bar (ZERO 10,000-contact scrolling for batch sends!)
        val bottomBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            visibility = if (selectedMap.isNotEmpty()) View.VISIBLE else View.GONE
            setPadding(0, dp(6), 0, dp(2))
        }
        val clearSelBtn = Button(this).apply {
            text = "清空"
            textSize = 12.5f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(10), 0, dp(10), 0)
            minWidth = 0
            minimumWidth = 0
            background = clickableBg(Color.parseColor("#EA580C"), Color.parseColor("#C2410C"), Color.parseColor("#FB923C"), 10)
            setOnClickListener {
                selectedMap.clear()
                updateMultiBarUi()
                adapter?.notifyDataSetChanged()
            }
        }
        val delMultiBtn = Button(this).apply {
            text = "🗑"
            textSize = 12.5f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(9), 0, dp(9), 0)
            minWidth = 0
            minimumWidth = 0
            background = clickableBg(Color.parseColor("#991B1B"), Color.parseColor("#7F1D1D"), Color.parseColor("#F87171"), 10)
            setOnClickListener {
                val deletable = selectedMap.values.filter { it.canDelete && it.libraryId.isNotBlank() }
                if (deletable.isEmpty()) {
                    Toast.makeText(this@FloatingSearchService, "所选项目均为只读共享，无法删除", Toast.LENGTH_SHORT).show()
                    return@setOnClickListener
                }
                val now = System.currentTimeMillis()
                if (now > multiDeleteConfirmUntilMs) {
                    multiDeleteConfirmUntilMs = now + 3500L
                    text = "确认删(${deletable.size})?"
                    background = clickableBg(Color.parseColor("#DC2626"), Color.parseColor("#B91C1C"), Color.parseColor("#FCA5A5"), 10)
                    Toast.makeText(this@FloatingSearchService, "再点一次「确认删」移入回收站（保留30天，可随时恢复）", Toast.LENGTH_SHORT).show()
                    mainHandler.postDelayed({
                        if (System.currentTimeMillis() >= multiDeleteConfirmUntilMs) {
                            updateMultiBarUi()
                        }
                    }, 3600L)
                } else {
                    multiDeleteConfirmUntilMs = 0L
                    deleteSelectedBatch(deletable)
                }
            }
        }
        val saveMultiCurrent = Button(this).apply {
            textSize = 13f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(6), 0, dp(6), 0)
            background = clickableBg(Color.parseColor("#07C160"), Color.parseColor("#059669"), Color.parseColor("#4ADE80"), 10)
            setOnClickListener { saveSelectedBatchToCurrentChat() }
        }
        val sendMulti = Button(this).apply {
            textSize = 13f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(6), 0, dp(6), 0)
            background = clickableBg(Color.parseColor("#0284C7"), Color.parseColor("#0369A1"), Color.parseColor("#7DD3FC"), 10)
            setOnClickListener { shareSelectedBatch() }
        }
        multiDeleteBtn = delMultiBtn
        multiSaveBtn = saveMultiCurrent
        multiSendBtn = sendMulti
        bottomBar.addView(clearSelBtn, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, dp(44)).apply { rightMargin = dp(5) })
        bottomBar.addView(delMultiBtn, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, dp(44)).apply { rightMargin = dp(5) })
        bottomBar.addView(saveMultiCurrent, LinearLayout.LayoutParams(0, dp(44), 1.08f).apply { rightMargin = dp(5) })
        bottomBar.addView(sendMulti, LinearLayout.LayoutParams(0, dp(44), 1f))
        multiBar = bottomBar
        sheetCard.addView(bottomBar)
        updateMultiBarUi()

        container.addView(sheetCard, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.WRAP_CONTENT,
            Gravity.BOTTOM
        ))

        val lp = WindowManager.LayoutParams(
            WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.MATCH_PARENT,
            overlayType(),
            0,
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.BOTTOM
            softInputMode = WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE
            windowAnimations = 0
        }

        sheetCard.translationY = halfHeightPx.toFloat()
        panelContainer = container
        panelDimScrim = dimScrim
        panelSheet = sheetCard
        panelParams = lp

        wm.addView(container, lp)
        sheetCard.animate()
            .translationY(0f)
            .setDuration(250)
            .setInterpolator(UiKit.APPLE_EASE_OUT)
            .start()
        dimScrim.animate()
            .alpha(1f)
            .setDuration(210)
            .setInterpolator(UiKit.APPLE_EASE_OUT)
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
     */
    private fun collapsePanel(immediate: Boolean = false) {
        if (isPanelAnimatingOut && !immediate) return
        sheetHeightAnimator?.cancel()
        sheetHeightAnimator = null
        stopVoiceRecognition()
        searchInput?.let { hideKeyboard(it) }
        closeAiProfilePicker()
        closeFolderPicker()
        closePreviewModal(immediate = true)
        lastCollapseTimeMs = System.currentTimeMillis()
        val chatAtClose = WeChatInputWatcherService.getFreshChatTitle()
        if (chatAtClose.isNotBlank()) lastQueryChatTitle = chatAtClose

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
                folderFilterBtn = null
                aiSearchBtn = null
                stopAiLoadingTicker()
                aiResultBanner = null
                aiResultTitleTv = null
                aiResultBodyTv = null
                aiLoadingOverlay = null
                aiLoadingProfileTv = null
                aiLoadingTimerTv = null
                isAiSearchResultActive = false
                quickChipViews.clear()
                intentText = null
                statusText = null
                multiBar = null
                multiDeleteBtn = null
                multiSaveBtn = null
                multiSendBtn = null
                gridRv = null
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

        panelParams?.let { lp ->
            lp.flags = lp.flags or WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE
            // Android 12+ requires <= 0.80 alpha for untrusted touch-through windows
            lp.alpha = 0.79f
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
        cachedFolders = emptyList()
        cachedFoldersScope = ""
        updatePrivateButtonUi()
        triggerSearchNow()
    }

    private fun updateFolderFilterPillUi() {
        val pill = folderFilterBtn ?: return
        val count = selectedFolders.size
        if (count == 0) {
            pill.text = "📁 全部 ▾"
            pill.setTextColor(Color.parseColor("#CBD5E1"))
            pill.background = clickableBg(Color.parseColor("#1E293B"), Color.parseColor("#334155"), Color.parseColor("#475569"), 16)
        } else {
            val label = if (count == 1) {
                val first = selectedFolders.first()
                if (first.length > 6) first.take(5) + "…" else first
            } else {
                "${count}目录"
            }
            pill.text = "📁 $label ▾"
            pill.setTextColor(Color.WHITE)
            pill.background = clickableBg(Color.parseColor("#0F766E"), Color.parseColor("#0D9488"), Color.parseColor("#2DD4BF"), 16)
        }
    }

    private fun closeFolderPicker() {
        val v = folderPickerContainer ?: return
        folderPickerContainer = null
        removeViewImmediateSafe(v)
    }

    private fun openFolderPickerModal() {
        if (!isRunning) return
        closeFolderPicker()
        searchInput?.let { hideKeyboard(it) }

        val draft = LinkedHashSet(selectedFolders)

        val overlay = BackAwareFrameLayout(this, edgeSlopDp = 24) { closeFolderPicker() }.apply {
            setBackgroundColor(Color.parseColor("#CC000000"))
            setPadding(dp(18), dp(64), dp(18), dp(48))
            setOnClickListener { closeFolderPicker() }
        }

        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = roundedBg(Color.parseColor("#131926"), Color.parseColor("#2DD4BF"), 14)
            setPadding(dp(14), dp(14), dp(14), dp(14))
            isClickable = true
        }

        val hdr = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, 0, 0, dp(8))
        }
        hdr.addView(TextView(this).apply {
            text = "📁 限定搜索文件夹（可多选）"
            textSize = 15f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
        }, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        val closeBtn = Button(this).apply {
            text = "关闭"
            textSize = 12.5f
            setTextColor(Color.WHITE)
            background = clickableBg(Color.parseColor("#334155"), Color.parseColor("#475569"), 0, 8)
            setOnClickListener { closeFolderPicker() }
        }
        hdr.addView(closeBtn, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, dp(34)))
        card.addView(hdr)

        val listContainer = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
        }
        val scroll = ScrollView(this).apply {
            overScrollMode = View.OVER_SCROLL_NEVER
            addView(listContainer)
        }
        card.addView(scroll, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            0,
            1f
        ).apply { bottomMargin = dp(10) })

        fun applySelectionAndClose() {
            selectedFolders = LinkedHashSet(draft)
            Prefs.setSelectedFolders(this, selectedFolders)
            updateFolderFilterPillUi()
            closeFolderPicker()
            triggerSearchNow()
        }

        fun renderFolderRows(folders: List<FolderItem>) {
            listContainer.removeAllViews()

            val allSelected = draft.isEmpty()
            val allRow = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                setPadding(dp(12), dp(11), dp(12), dp(11))
                background = clickableBg(
                    if (allSelected) Color.parseColor("#0F766E") else Color.parseColor("#0F172A"),
                    Color.parseColor("#115E59"),
                    if (allSelected) Color.parseColor("#2DD4BF") else Color.parseColor("#334155"),
                    10
                )
                setOnClickListener {
                    draft.clear()
                    applySelectionAndClose()
                }
            }
            allRow.addView(TextView(this).apply {
                text = if (allSelected) "✅ 全部文件夹（不限范围）" else "🌐 全部文件夹（不限范围）"
                textSize = 13.5f
                setTextColor(Color.WHITE)
                setTypeface(typeface, android.graphics.Typeface.BOLD)
            }, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
            val totalSum = folders.sumOf { it.count }
            allRow.addView(TextView(this).apply {
                text = "${totalSum}张"
                textSize = 12f
                setTextColor(Color.parseColor("#99F6E4"))
            })
            listContainer.addView(allRow, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { bottomMargin = dp(8) })

            if (folders.isEmpty()) {
                listContainer.addView(TextView(this).apply {
                    text = "当前图库暂无文件夹记录"
                    textSize = 13f
                    setTextColor(Color.parseColor("#94A3B8"))
                    setPadding(dp(8), dp(12), dp(8), dp(12))
                })
                return
            }

            for (f in folders) {
                val checked = draft.contains(f.name)
                val row = LinearLayout(this).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER_VERTICAL
                    setPadding(dp(12), dp(10), dp(12), dp(10))
                    background = clickableBg(
                        if (checked) Color.parseColor("#134E4A") else Color.parseColor("#1E293B"),
                        Color.parseColor("#0F766E"),
                        if (checked) Color.parseColor("#2DD4BF") else Color.parseColor("#334155"),
                        10
                    )
                    setOnClickListener {
                        if (draft.contains(f.name)) draft.remove(f.name) else draft.add(f.name)
                        renderFolderRows(folders)
                    }
                }
                row.addView(TextView(this).apply {
                    text = if (checked) "☑ ${f.name}" else "☐ ${f.name}"
                    textSize = 13.5f
                    setTextColor(if (checked) Color.parseColor("#CCFBF1") else Color.WHITE)
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.END
                }, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(8) })
                row.addView(TextView(this).apply {
                    text = "${f.count}张"
                    textSize = 12f
                    setTextColor(if (checked) Color.parseColor("#5EEAD4") else Color.parseColor("#94A3B8"))
                })
                listContainer.addView(row, LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT
                ).apply { bottomMargin = dp(6) })
            }
        }

        val btnRow = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        val resetBtn = Button(this).apply {
            text = "重置全部"
            textSize = 13.5f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            background = clickableBg(Color.parseColor("#334155"), Color.parseColor("#475569"), 0, 10)
            setOnClickListener {
                draft.clear()
                applySelectionAndClose()
            }
        }
        val confirmBtn = Button(this).apply {
            text = "✅ 确定筛选"
            textSize = 13.5f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            background = clickableBg(Color.parseColor("#0D9488"), Color.parseColor("#0F766E"), Color.parseColor("#2DD4BF"), 10)
            setOnClickListener { applySelectionAndClose() }
        }
        btnRow.addView(resetBtn, LinearLayout.LayoutParams(0, dp(44), 0.9f).apply { rightMargin = dp(8) })
        btnRow.addView(confirmBtn, LinearLayout.LayoutParams(0, dp(44), 1.3f))
        card.addView(btnRow)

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
        ).apply { windowAnimations = 0 }

        folderPickerContainer = overlay
        wm.addView(overlay, lp)

        val curScope = scopeMode
        if (cachedFolders.isNotEmpty() && cachedFoldersScope == curScope) {
            renderFolderRows(cachedFolders)
        } else {
            listContainer.addView(TextView(this).apply {
                text = "正在加载文件夹列表..."
                textSize = 13f
                setTextColor(Color.parseColor("#94A3B8"))
                setPadding(dp(8), dp(14), dp(8), dp(14))
            })
        }

        val url = Prefs.getServerUrl(this)
        val tok = Prefs.getApiToken(this)
        if (url.isNotBlank() && tok.isNotBlank()) {
            netPool.execute {
                try {
                    val fresh = ApiClient.fetchFolders(url, tok, curScope)
                    mainHandler.post {
                        cachedFolders = fresh
                        cachedFoldersScope = curScope
                        if (folderPickerContainer === overlay) {
                            renderFolderRows(fresh)
                        }
                    }
                } catch (e: Exception) {
                    mainHandler.post {
                        if (folderPickerContainer === overlay && cachedFolders.isEmpty()) {
                            listContainer.removeAllViews()
                            listContainer.addView(TextView(this@FloatingSearchService).apply {
                                text = "加载文件夹失败：${e.message?.take(30)}"
                                textSize = 13f
                                setTextColor(Color.parseColor("#F87171"))
                                setPadding(dp(8), dp(12), dp(8), dp(12))
                            })
                        }
                    }
                }
            }
        }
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
            btn.background = clickableBg(Color.parseColor("#FF453A"), Color.parseColor("#D9382E"), 0, 12)
        } else {
            btn.text = "🎤 说话"
            btn.background = clickableBg(Color.parseColor("#0A84FF"), Color.parseColor("#0070E0"), 0, 12)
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
        val hasDeletable = selectedMap.values.any { it.canDelete && it.libraryId.isNotBlank() }
        multiDeleteBtn?.visibility = if (hasDeletable) View.VISIBLE else View.GONE
        multiDeleteBtn?.text = "🗑"
        multiDeleteBtn?.background = clickableBg(Color.parseColor("#991B1B"), Color.parseColor("#7F1D1D"), Color.parseColor("#F87171"), 10)
        multiDeleteConfirmUntilMs = 0L
        val chatTag = shortChatLabel(4)
        multiSaveBtn?.text = if (chatTag.isNotBlank()) "⚡ 发给「$chatTag」($n)" else "⚡ 存给当前聊天($n)"
        multiSendBtn?.text = if (chatTag.isNotBlank()) "📤 转发「$chatTag」($n)" else "📤 转发微信($n)"
    }

    private fun deleteSelectedBatch(targets: List<PictureItem>) {
        val url = Prefs.getServerUrl(this)
        val tok = Prefs.getApiToken(this)
        if (url.isBlank() || tok.isBlank() || targets.isEmpty()) return
        Toast.makeText(this, "正在删除 ${targets.size} 项...", Toast.LENGTH_SHORT).show()
        netPool.execute {
            try {
                val pairs = targets.map { Pair(it.libraryId, it.id) }
                val (deletedCount, errMsg) = ApiClient.deleteItemsBatch(url, tok, pairs)
                mainHandler.post {
                    val deletedIds = targets.mapTo(HashSet()) { it.id }
                    if (deletedCount > 0) {
                        for (id in deletedIds) selectedMap.remove(id)
                        currentItems = currentItems.filterNot { it.id in deletedIds }
                        currentTotalMatches = (currentTotalMatches - deletedCount).coerceAtLeast(currentItems.size)
                        cachedFolders = emptyList()
                        cachedFoldersScope = ""
                        updateMultiBarUi()
                        adapter?.notifyDataSetChanged()
                        statusText?.text = "取宝宝找图 · ${currentTotalMatches}张"
                        Toast.makeText(this, "✅ 已移入回收站（$deletedCount 项 · 保留30天）", Toast.LENGTH_SHORT).show()
                    } else {
                        Toast.makeText(this, "删除失败：$errMsg", Toast.LENGTH_LONG).show()
                    }
                }
            } catch (e: Exception) {
                mainHandler.post {
                    Toast.makeText(this, "删除失败：${e.message}", Toast.LENGTH_LONG).show()
                }
            }
        }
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
                        currentQueryFromAuto = false
                        lastManualQuery = spoken
                        val chatNow = WeChatInputWatcherService.getFreshChatTitle()
                        if (chatNow.isNotBlank()) lastQueryChatTitle = chatNow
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

    // ==================== 4. Search Execution ====================

    private fun scheduleSearch() {
        searchDebounce?.let { mainHandler.removeCallbacks(it) }
        val r = Runnable { triggerSearchNow() }
        searchDebounce = r
        mainHandler.postDelayed(r, 150)
    }

    private fun closeAiProfilePicker() {
        val v = aiProfilePickerContainer ?: return
        aiProfilePickerContainer = null
        removeViewImmediateSafe(v)
    }

    private fun openAiProfileQuickPicker() {
        if (!isRunning) return
        closeAiProfilePicker()
        searchInput?.let { hideKeyboard(it) }

        val profiles = Prefs.getAiSearchProfiles(this)
        val active = Prefs.getActiveAiSearchProfile(this)

        val overlay = BackAwareFrameLayout(this, edgeSlopDp = 24) { closeAiProfilePicker() }.apply {
            setBackgroundColor(Color.parseColor("#CC000000"))
            setPadding(dp(20), dp(80), dp(20), dp(64))
            setOnClickListener { closeAiProfilePicker() }
        }

        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = roundedBg(Color.parseColor("#131926"), Color.parseColor("#818CF8"), 16)
            setPadding(dp(16), dp(14), dp(16), dp(14))
            isClickable = true
        }

        val hdr = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, 0, 0, dp(4))
        }
        hdr.addView(TextView(this).apply {
            text = "✨ 切换 AI 深度搜图方案"
            textSize = 15.5f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
        }, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        hdr.addView(TextView(this).apply {
            text = " ✕ "
            textSize = 14f
            setTextColor(Color.parseColor("#94A3B8"))
            setPadding(dp(8), dp(4), dp(8), dp(4))
            setOnClickListener { closeAiProfilePicker() }
        })
        card.addView(hdr)

        card.addView(TextView(this).apply {
            text = "选择默认方案后，点「✨ AI深搜」立即生效；可在 App「设置」中新增或编辑更多方案。"
            textSize = 11.5f
            setTextColor(Color.parseColor("#94A3B8"))
            setPadding(0, 0, 0, dp(10))
        })

        val scroll = ScrollView(this).apply { isVerticalScrollBarEnabled = false }
        val listBox = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        for (p in profiles) {
            val selected = p.id == active.id
            val row = LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL
                setPadding(dp(12), dp(10), dp(12), dp(10))
                background = clickableBg(
                    if (selected) Color.parseColor("#1E1B4B") else Color.parseColor("#1E293B"),
                    Color.parseColor("#312E81"),
                    if (selected) Color.parseColor("#818CF8") else Color.parseColor("#334155"),
                    11
                )
                setOnClickListener {
                    Prefs.setActiveAiSearchProfileId(this@FloatingSearchService, p.id)
                    closeAiProfilePicker()
                    Toast.makeText(this@FloatingSearchService, "✅ 已切换 AI 方案：${p.name}", Toast.LENGTH_SHORT).show()
                    val qNow = searchInput?.text?.toString()?.trim().orEmpty()
                    if (qNow.isNotBlank()) {
                        triggerAiDeepSearch()
                    }
                }
            }
            val topLine = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
            }
            topLine.addView(TextView(this).apply {
                text = if (selected) "✅ ${p.name}" else p.name
                textSize = 13.5f
                setTextColor(Color.WHITE)
                setTypeface(typeface, android.graphics.Typeface.BOLD)
                maxLines = 1
                ellipsize = TextUtils.TruncateAt.END
            }, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(6) })
            topLine.addView(TextView(this).apply {
                text = if (p.isCustomApi()) "方案一 API" else "方案二 免费"
                textSize = 10.5f
                setTextColor(if (p.isCustomApi()) Color.parseColor("#93C5FD") else Color.parseColor("#6EE7B7"))
            })
            row.addView(topLine)
            row.addView(TextView(this).apply {
                text = p.subtitle()
                textSize = 11.5f
                setTextColor(if (selected) Color.parseColor("#C7D2FE") else Color.parseColor("#94A3B8"))
                maxLines = 1
                ellipsize = TextUtils.TruncateAt.END
                setPadding(0, dp(3), 0, 0)
            })
            listBox.addView(row, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { bottomMargin = dp(8) })
        }
        scroll.addView(listBox)
        card.addView(scroll, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f
        ).apply { bottomMargin = dp(8) })

        val closeBtn = Button(this).apply {
            text = "关闭"
            textSize = 13f
            setTextColor(Color.WHITE)
            background = clickableBg(Color.parseColor("#334155"), Color.parseColor("#475569"), 0, 10)
            setOnClickListener { closeAiProfilePicker() }
        }
        card.addView(closeBtn, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, dp(42)))

        overlay.addView(card, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.WRAP_CONTENT,
            Gravity.CENTER
        ))

        val lp = WindowManager.LayoutParams(
            WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.MATCH_PARENT,
            overlayType(),
            WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
            PixelFormat.TRANSLUCENT
        ).apply { windowAnimations = 0 }

        aiProfilePickerContainer = overlay
        wm.addView(overlay, lp)
    }

    private fun stopAiLoadingTicker() {
        aiLoadingTicker?.let { mainHandler.removeCallbacks(it) }
        aiLoadingTicker = null
    }

    private fun startAiLoadingTicker(profile: AiSearchProfile) {
        stopAiLoadingTicker()
        aiSearchStartedAtMs = System.currentTimeMillis()
        val etaHint = if (profile.isCustomApi()) "自定义 API 通常 3~10 秒" else "免费通道通常 15~35 秒"
        val tick = object : Runnable {
            override fun run() {
                if (aiLoadingOverlay?.visibility != View.VISIBLE) return
                val sec = ((System.currentTimeMillis() - aiSearchStartedAtMs) / 1000L).coerceAtLeast(0L)
                val step = when {
                    sec < 4L -> "正在理解你的抽象描述并扩写检索词..."
                    sec < 14L -> "正在全库宽召回候选图并进行语义精排..."
                    else -> "AI 正在仔细比对候选图片细节与标签..."
                }
                aiLoadingTimerTv?.text = "$step\n已思考 ${sec}s · $etaHint"
                mainHandler.postDelayed(this, 1000L)
            }
        }
        aiLoadingTicker = tick
        tick.run()
    }

    private fun triggerAiDeepSearch() {
        val url = Prefs.getServerUrl(this)
        val tok = Prefs.getApiToken(this)
        if (url.isBlank() || tok.isBlank()) {
            statusText?.text = "未配置服务器"
            return
        }
        val query = searchInput?.text?.toString()?.trim().orEmpty()
        if (query.isBlank()) {
            searchInput?.let { inp ->
                inp.hint = "输入抽象描述，点 ✨ AI深搜"
                showKeyboard(inp)
            }
            Toast.makeText(this, "请先输入抽象描述，再点「✨ AI深搜」", Toast.LENGTH_SHORT).show()
            return
        }
        val profile = Prefs.getActiveAiSearchProfile(this)
        if (profile.isCustomApi() && (profile.apiUrl.isBlank() || profile.apiKey.isBlank())) {
            Toast.makeText(this, "当前方案「${profile.name}」未填 API 地址或密钥，请切换方案或去设置补充", Toast.LENGTH_LONG).show()
            openAiProfileQuickPicker()
            return
        }

        searchDebounce?.let { mainHandler.removeCallbacks(it) }
        searchInput?.let { hideKeyboard(it) }

        val scope = scopeMode
        val folders = selectedFolders.toList()
        val reqSeq = searchSeq.incrementAndGet()
        isLoadingMore = false
        isAiSearchResultActive = true
        currentLoadedQuery = query
        currentLoadedScope = scope
        currentLoadedFolders = folders

        aiSearchBtn?.text = "✨ 思考中…"
        statusText?.text = "✨ AI深搜 · 思考中..."
        intentText?.visibility = View.GONE
        aiResultBanner?.visibility = View.GONE
        val kindTag = if (profile.isCustomApi()) "方案一 · 自定义 API" else "方案二 · 新加坡免费通道"
        aiLoadingProfileTv?.text = "${profile.name}（$kindTag）"
        aiLoadingOverlay?.visibility = View.VISIBLE
        startAiLoadingTicker(profile)

        Thread {
            try {
                val res = ApiClient.aiSearch(
                    serverUrl = url,
                    token = tok,
                    query = query,
                    profile = profile,
                    scope = scope,
                    folders = folders,
                    limit = 24,
                )
                mainHandler.post {
                    if (reqSeq != searchSeq.get()) return@post
                    stopAiLoadingTicker()
                    aiLoadingOverlay?.visibility = View.GONE
                    aiSearchBtn?.text = "✨ AI深搜"
                    currentItems = res.items
                    currentTotalMatches = res.items.size
                    adapter?.notifyDataSetChanged()
                    gridRv?.scrollToPosition(0)
                    val secText = if (res.latencyMs >= 1000) String.format("%.1fs", res.latencyMs / 1000.0) else "${res.latencyMs}ms"
                    statusText?.text = "✨ AI深搜 · ${res.total}张 ($secText)"
                    val note = res.explanation.ifBlank { res.intentSummary }.ifBlank {
                        if (res.expandedQueries.isNotEmpty()) "已扩词：${res.expandedQueries.take(3).joinToString(" / ")}" else "已完成 AI 深度筛选"
                    }
                    val fbTag = if (res.fallbackUsed) " · 扩词回退" else ""
                    aiResultTitleTv?.text = "✨ AI 理解 · ${res.profileName}$fbTag"
                    aiResultBodyTv?.text = note
                    aiResultBanner?.visibility = View.VISIBLE
                    intentText?.visibility = View.GONE
                }
            } catch (e: Exception) {
                mainHandler.post {
                    if (reqSeq != searchSeq.get()) return@post
                    stopAiLoadingTicker()
                    aiLoadingOverlay?.visibility = View.GONE
                    aiSearchBtn?.text = "✨ AI深搜"
                    isAiSearchResultActive = false
                    val errMsg = e.message?.take(60) ?: "请求异常"
                    statusText?.text = "✨ AI深搜失败"
                    aiResultTitleTv?.text = "❌ ${profile.name} 请求失败"
                    aiResultBodyTv?.text = "$errMsg（点右侧「切换方案」可换用其他方案）"
                    aiResultBanner?.visibility = View.VISIBLE
                    intentText?.visibility = View.GONE
                    Toast.makeText(this@FloatingSearchService, "AI 搜图失败：$errMsg", Toast.LENGTH_LONG).show()
                }
            }
        }.start()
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
        val folders = selectedFolders.toList()
        val reqSeq = searchSeq.incrementAndGet()
        isLoadingMore = false
        isAiSearchResultActive = false
        stopAiLoadingTicker()
        aiLoadingOverlay?.visibility = View.GONE
        aiResultBanner?.visibility = View.GONE
        intentText?.visibility = View.VISIBLE
        aiSearchBtn?.text = "✨ AI深搜"
        currentLoadedQuery = query
        currentLoadedScope = scope
        currentLoadedFolders = folders
        statusText?.text = "取宝宝找图 · 搜索中..."

        netPool.execute {
            try {
                val res = ApiClient.search(url, tok, query, scope, limit = 60, offset = 0, folders = folders)
                mainHandler.post {
                    if (reqSeq != searchSeq.get()) return@post
                    currentItems = res.items
                    currentTotalMatches = res.total
                    adapter?.notifyDataSetChanged()
                    gridRv?.scrollToPosition(0)
                    statusText?.text = "取宝宝找图 · ${res.total}张 (${res.latencyMs}ms)"
                    val notes = (res.parsedNotes + res.residuals).joinToString(" · ")
                    val folderNote = if (folders.isNotEmpty()) "📁 ${folders.joinToString("、")}" else ""
                    intentText?.text = when {
                        notes.isNotBlank() && folderNote.isNotBlank() -> "$folderNote  |  理解：$notes"
                        notes.isNotBlank() -> "理解：$notes"
                        folderNote.isNotBlank() -> "限定范围：$folderNote"
                        res.total == 0 && query.isBlank() -> "当前已启用仓库暂无图片 · 请在主界面「仓库管理」启用或同步新图"
                        else -> ""
                    }
                }
            } catch (e: Exception) {
                mainHandler.post {
                    if (reqSeq != searchSeq.get()) return@post
                    statusText?.text = "搜索失败：${e.message?.take(18)}"
                }
            }
        }
    }

    private fun loadMoreResults() {
        if (isLoadingMore || isAiSearchResultActive || currentItems.size >= currentTotalMatches) return
        val url = Prefs.getServerUrl(this)
        val tok = Prefs.getApiToken(this)
        if (url.isBlank() || tok.isBlank()) return
        val reqSeq = searchSeq.get()
        val query = currentLoadedQuery
        val scope = currentLoadedScope
        val folders = currentLoadedFolders
        val nextOffset = currentItems.size
        isLoadingMore = true

        netPool.execute {
            try {
                val res = ApiClient.search(url, tok, query, scope, limit = 60, offset = nextOffset, folders = folders)
                mainHandler.post {
                    isLoadingMore = false
                    if (reqSeq != searchSeq.get() || res.items.isEmpty()) return@post
                    val oldSize = currentItems.size
                    val existingIds = currentItems.mapTo(HashSet(oldSize)) { it.id }
                    val fresh = res.items.filter { it.id !in existingIds }
                    if (fresh.isNotEmpty()) {
                        currentItems = currentItems + fresh
                        currentTotalMatches = res.total
                        adapter?.notifyItemRangeInserted(oldSize, fresh.size)
                    } else {
                        currentTotalMatches = currentItems.size
                    }
                }
            } catch (_: Exception) {
                mainHandler.post { isLoadingMore = false }
            }
        }
    }

    // ==================== 5. Fullscreen Swipeable HD Preview (PagerSnapHelper + Zero Flash-Back) ====================

    private fun closeFloatingTagEditor() {
        val v = tagEditorContainer ?: return
        tagEditorContainer = null
        cancelAndRemoveView(v)
    }

    private fun closePreviewModal(immediate: Boolean = false) {
        closeFloatingTagEditor()
        MediaVideoPlayerView.stopAllGlobal()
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
        val previewItems = currentItems.toMutableList()
        var idx = startIdx
        var delConfirmUntilMs = 0L

        // Tighter edgeSlop (16dp) so horizontal photo swiping across the middle 92% NEVER triggers edge-back!
        val overlay = BackAwareFrameLayout(this, edgeSlopDp = 16) { closePreviewModal() }.apply {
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
        val tagBtn = Button(this).apply {
            text = "🏷️"
            textSize = 13f
            setTextColor(Color.parseColor("#E9D5FF"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(8), 0, dp(8), 0)
            minWidth = 0
            minimumWidth = 0
            background = clickableBg(Color.parseColor("#4C1D95"), Color.parseColor("#5B21B6"), Color.parseColor("#A78BFA"), 8)
        }
        val starBtn = Button(this).apply {
            text = "☆"
            textSize = 13.5f
            setTextColor(Color.parseColor("#CBD5E1"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(9), 0, dp(9), 0)
            minWidth = 0
            minimumWidth = 0
            background = clickableBg(Color.parseColor("#1E293B"), Color.parseColor("#334155"), Color.parseColor("#475569"), 8)
        }
        val deleteBtn = Button(this).apply {
            text = "🗑 删除"
            textSize = 12.5f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(8), 0, dp(8), 0)
            minWidth = 0
            minimumWidth = 0
            background = clickableBg(Color.parseColor("#991B1B"), Color.parseColor("#7F1D1D"), Color.parseColor("#F87171"), 8)
            visibility = View.GONE
        }
        val closeBtn = Button(this).apply {
            text = "关闭 ✕"
            textSize = 13f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(10), 0, dp(10), 0)
            minWidth = 0
            minimumWidth = 0
            background = clickableBg(Color.parseColor("#EA580C"), Color.parseColor("#C2410C"), Color.parseColor("#FB923C"), 8)
            setOnClickListener { closePreviewModal() }
        }
        headerRow.addView(titleTv, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(5) })
        headerRow.addView(tagBtn, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, dp(36)).apply { rightMargin = dp(5) })
        headerRow.addView(starBtn, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, dp(36)).apply { rightMargin = dp(5) })
        headerRow.addView(deleteBtn, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, dp(36)).apply { rightMargin = dp(5) })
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

        // Smooth 120Hz Horizontal Swipe Pager (PagerSnapHelper + adjacent HD prefetch!)
        val pagerLm = LinearLayoutManager(this, LinearLayoutManager.HORIZONTAL, false)
        val snapHelper = PagerSnapHelper()
        val pagerRv = RecyclerView(this).apply {
            layoutManager = pagerLm
            setBackgroundColor(Color.BLACK)
            overScrollMode = View.OVER_SCROLL_NEVER
        }
        val pagerAdapter = PreviewPagerAdapter(
            items = previewItems,
            onSwipeDownDismiss = { closePreviewModal(immediate = true) },
            onDismissDragProgress = { p ->
                val clamped = p.coerceIn(0f, 1f)
                card.alpha = (1f - clamped * 0.45f).coerceIn(0.35f, 1f)
                val bgAlpha = ((1f - clamped * 0.78f) * 230f).toInt().coerceIn(24, 230)
                overlay.setBackgroundColor(Color.argb(bgAlpha, 0, 0, 0))
            },
        )
        pagerRv.adapter = pagerAdapter
        snapHelper.attachToRecyclerView(pagerRv)
        card.addView(pagerRv, LinearLayout.LayoutParams(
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

        val chatShort = shortChatLabel(5)
        val actionRow = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        val bubbleSendBtn = Button(this).apply {
            text = if (chatShort.isNotBlank()) "⚡ 存原图给「$chatShort」" else "⚡ 存相册发原图"
            textSize = 12.5f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(6), 0, dp(6), 0)
            minWidth = 0
            minimumWidth = 0
            background = clickableBg(Color.parseColor("#07C160"), Color.parseColor("#059669"), Color.parseColor("#4ADE80"), 10)
        }
        val fileShareBtn = Button(this).apply {
            text = "📎 原文件"
            textSize = 12.5f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(8), 0, dp(8), 0)
            minWidth = 0
            minimumWidth = 0
            background = clickableBg(Color.parseColor("#4F46E5"), Color.parseColor("#4338CA"), Color.parseColor("#818CF8"), 10)
        }
        val wxShareBtn = Button(this).apply {
            text = "📤 快捷转发"
            textSize = 12.5f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(6), 0, dp(6), 0)
            minWidth = 0
            minimumWidth = 0
            background = clickableBg(Color.parseColor("#0284C7"), Color.parseColor("#0369A1"), Color.parseColor("#7DD3FC"), 10)
        }
        actionRow.addView(bubbleSendBtn, LinearLayout.LayoutParams(0, dp(50), 1.35f).apply { rightMargin = dp(6) })
        actionRow.addView(fileShareBtn, LinearLayout.LayoutParams(0, dp(50), 0.85f).apply { rightMargin = dp(6) })
        actionRow.addView(wxShareBtn, LinearLayout.LayoutParams(0, dp(50), 0.9f))
        card.addView(actionRow)

        fun prefetchNeighbors(centerPos: Int) {
            val url = Prefs.getServerUrl(this)
            val tok = Prefs.getApiToken(this)
            if (url.isBlank() || tok.isBlank()) return
            for (delta in listOf(-1, 1)) {
                val p = centerPos + delta
                if (p in previewItems.indices) {
                    val it = previewItems[p]
                    if (it.mediaKind == "video") continue
                    val key = "p_${it.id}"
                    if (ApiClient.getCachedBitmap(key) == null && it.mediaKind != "gif") {
                        netPool.execute {
                            ApiClient.loadBitmap(this, url, tok, it.previewUrl.ifBlank { it.originalUrl }, key, "previews")
                        }
                    }
                }
            }
        }

        fun bindStarBtn(starred: Boolean) {
            if (starred) {
                starBtn.text = "⭐"
                starBtn.setTextColor(Color.parseColor("#FDE68A"))
                starBtn.background = clickableBg(Color.parseColor("#78350F"), Color.parseColor("#92400E"), Color.parseColor("#F59E0B"), 8)
            } else {
                starBtn.text = "☆"
                starBtn.setTextColor(Color.parseColor("#CBD5E1"))
                starBtn.background = clickableBg(Color.parseColor("#1E293B"), Color.parseColor("#334155"), Color.parseColor("#475569"), 8)
            }
        }

        fun bindMeta() {
            if (idx !in previewItems.indices) return
            val item = previewItems[idx]
            delConfirmUntilMs = 0L
            tagBtn.visibility = if (item.libraryId.isNotBlank()) View.VISIBLE else View.GONE
            starBtn.visibility = if (item.libraryId.isNotBlank()) View.VISIBLE else View.GONE
            bindStarBtn(item.starred)
            deleteBtn.visibility = if (item.canDelete && item.libraryId.isNotBlank()) View.VISIBLE else View.GONE
            deleteBtn.text = "🗑 删除"
            deleteBtn.background = clickableBg(Color.parseColor("#991B1B"), Color.parseColor("#7F1D1D"), Color.parseColor("#F87171"), 8)
            val kindTag = when (item.mediaKind) {
                "gif" -> "[GIF] "
                "video" -> "[视频 ${item.formatDuration()}] ".trimEnd() + " "
                else -> ""
            }
            titleTv.text = "(${idx + 1}/${previewItems.size}) $kindTag${item.displayTitle()}"
            warnTv.visibility = if (item.isPrivate) View.VISIBLE else View.GONE
            val fmtInfo = listOf(
                if (item.libraryName.isNotBlank()) "仓库:${item.libraryName}" else "",
                item.ext.uppercase(),
                item.formatSize(),
                if (item.width > 0 && item.height > 0) "${item.width}×${item.height}" else "",
                if (item.mediaKind == "video") item.formatDuration() else ""
            ).filter { it.isNotBlank() }.joinToString(" · ")
            val hint = when (item.mediaKind) {
                "video" -> "(支持进度条/倍速/静音 · 下滑退出 · 左右切图)"
                "gif" -> "(原画GIF动图 · 双指缩放 · 下滑退出)"
                else -> "(原图无损 · 双指缩放 · 双击放大 · 下滑退出)"
            }
            val metaLine = listOf(item.parts.joinToString("·"), item.color, fmtInfo, hint).filter { it.isNotBlank() }.joinToString("  ")
            descTv.text = "${item.summary}\n$metaLine".trim()
            val isSel = selectedMap.containsKey(item.id)
            selBtn.text = if (isSel) "✅ 已勾选(${selectedMap.size})" else "☐ 勾选多发"
            selBtn.background = clickableBg(
                if (isSel) Color.parseColor("#07C160") else Color.parseColor("#D97706"),
                if (isSel) Color.parseColor("#059669") else Color.parseColor("#B45309"),
                if (isSel) Color.parseColor("#4ADE80") else Color.parseColor("#FDE68A"),
                8
            )
            prevBtn.alpha = if (idx > 0) 1f else 0.45f
            nextBtn.alpha = if (idx < previewItems.size - 1) 1f else 0.45f
            prefetchNeighbors(idx)
        }

        tagBtn.setOnClickListener {
            if (idx !in previewItems.indices) return@setOnClickListener
            val item = previewItems[idx]
            if (item.libraryId.isBlank()) return@setOnClickListener
            UiKit.hapticTick(tagBtn)
            openFloatingTagEditorOverlay(item) { updated ->
                val pIdx = previewItems.indexOfFirst { it.id == item.id && it.libraryId == item.libraryId }
                if (pIdx >= 0) previewItems[pIdx] = updated
                currentItems = currentItems.map {
                    if (it.id == item.id && it.libraryId == item.libraryId) updated else it
                }
                if (previewContainer === overlay) bindMeta()
                adapter?.notifyDataSetChanged()
            }
        }

        starBtn.setOnClickListener {
            if (idx !in previewItems.indices) return@setOnClickListener
            val item = previewItems[idx]
            if (item.libraryId.isBlank()) return@setOnClickListener
            UiKit.hapticTick(starBtn)
            val nextStar = !item.starred
            val updatedItem = item.copy(starred = nextStar)
            previewItems[idx] = updatedItem
            currentItems = currentItems.map {
                if (it.id == item.id && it.libraryId == item.libraryId) it.copy(starred = nextStar) else it
            }
            bindStarBtn(nextStar)
            adapter?.notifyDataSetChanged()

            val url = Prefs.getServerUrl(this)
            val tok = Prefs.getApiToken(this)
            netPool.execute {
                val (ok, err) = try {
                    ApiClient.setItemStarred(url, tok, item.libraryId, item.id, nextStar)
                } catch (e: Exception) {
                    Pair(false, e.message ?: "网络异常")
                }
                mainHandler.post {
                    if (ok) {
                        Toast.makeText(
                            this,
                            if (nextStar) "⭐ 已收藏置顶" else "已取消收藏",
                            Toast.LENGTH_SHORT
                        ).show()
                    } else {
                        val revertIdx = previewItems.indexOfFirst { it.id == item.id && it.libraryId == item.libraryId }
                        if (revertIdx >= 0) previewItems[revertIdx] = previewItems[revertIdx].copy(starred = item.starred)
                        currentItems = currentItems.map {
                            if (it.id == item.id && it.libraryId == item.libraryId) it.copy(starred = item.starred) else it
                        }
                        if (previewContainer === overlay && idx == revertIdx) bindStarBtn(item.starred)
                        adapter?.notifyDataSetChanged()
                        Toast.makeText(this, err.ifBlank { "收藏失败" }, Toast.LENGTH_SHORT).show()
                    }
                }
            }
        }

        deleteBtn.setOnClickListener {
            if (idx !in previewItems.indices) return@setOnClickListener
            val item = previewItems[idx]
            if (!item.canDelete || item.libraryId.isBlank()) return@setOnClickListener
            val now = System.currentTimeMillis()
            if (now > delConfirmUntilMs) {
                delConfirmUntilMs = now + 3500L
                deleteBtn.text = "确认删除?"
                deleteBtn.background = clickableBg(Color.parseColor("#DC2626"), Color.parseColor("#B91C1C"), Color.parseColor("#FCA5A5"), 8)
                Toast.makeText(this, "再点一次「确认删除?」移入回收站（保留30天，可随时恢复）", Toast.LENGTH_SHORT).show()
                mainHandler.postDelayed({
                    if (previewContainer === overlay && System.currentTimeMillis() >= delConfirmUntilMs) {
                        deleteBtn.text = "🗑 删除"
                        deleteBtn.background = clickableBg(Color.parseColor("#991B1B"), Color.parseColor("#7F1D1D"), Color.parseColor("#F87171"), 8)
                    }
                }, 3600L)
            } else {
                delConfirmUntilMs = 0L
                deleteBtn.text = "删除中..."
                val url = Prefs.getServerUrl(this)
                val tok = Prefs.getApiToken(this)
                netPool.execute {
                    try {
                        ApiClient.deleteSingleItem(url, tok, item.libraryId, item.id)
                        mainHandler.post {
                            selectedMap.remove(item.id)
                            currentItems = currentItems.filterNot { it.id == item.id }
                            currentTotalMatches = (currentTotalMatches - 1).coerceAtLeast(currentItems.size)
                            cachedFolders = emptyList()
                            cachedFoldersScope = ""
                            updateMultiBarUi()
                            adapter?.notifyDataSetChanged()
                            statusText?.text = "取宝宝找图 · ${currentTotalMatches}张"
                            Toast.makeText(this, "✅ 已移入回收站（保留30天，可随时恢复）", Toast.LENGTH_SHORT).show()

                            MediaVideoPlayerView.stopAllGlobal()
                            val rmPos = previewItems.indexOfFirst { it.id == item.id }
                            if (rmPos >= 0) {
                                previewItems.removeAt(rmPos)
                                pagerAdapter.notifyDataSetChanged()
                            }
                            if (previewItems.isEmpty()) {
                                closePreviewModal()
                            } else {
                                idx = idx.coerceIn(0, previewItems.size - 1)
                                pagerRv.scrollToPosition(idx)
                                bindMeta()
                            }
                        }
                    } catch (e: Exception) {
                        mainHandler.post {
                            deleteBtn.text = "🗑 删除"
                            Toast.makeText(this, "删除失败：${e.message}", Toast.LENGTH_LONG).show()
                        }
                    }
                }
            }
        }

        pagerRv.addOnScrollListener(object : RecyclerView.OnScrollListener() {
            private fun syncSnapPos() {
                val snapped = snapHelper.findSnapView(pagerLm) ?: return
                val pos = pagerLm.getPosition(snapped)
                if (pos in previewItems.indices && pos != idx) {
                    idx = pos
                    var activeVideo: MediaVideoPlayerView? = null
                    for (i in 0 until pagerRv.childCount) {
                        val child = pagerRv.getChildAt(i) ?: continue
                        val cPos = pagerRv.getChildAdapterPosition(child)
                        val vp = child.findViewWithTag<MediaVideoPlayerView>("qbb_video_player")
                        if (cPos == pos) {
                            activeVideo = vp
                        } else {
                            vp?.stopAndReset()
                        }
                    }
                    MediaVideoPlayerView.stopAllGlobal(except = activeVideo)
                    bindMeta()
                }
            }

            override fun onScrolled(recyclerView: RecyclerView, dx: Int, dy: Int) {
                if (dx != 0) syncSnapPos()
            }

            override fun onScrollStateChanged(recyclerView: RecyclerView, newState: Int) {
                if (newState == RecyclerView.SCROLL_STATE_DRAGGING) {
                    MediaVideoPlayerView.pauseAllGlobal()
                } else if (newState == RecyclerView.SCROLL_STATE_IDLE) {
                    syncSnapPos()
                }
            }
        })

        prevBtn.setOnClickListener {
            if (idx > 0) {
                MediaVideoPlayerView.stopAllGlobal()
                idx--
                pagerRv.smoothScrollToPosition(idx)
                bindMeta()
            }
        }
        nextBtn.setOnClickListener {
            if (idx < previewItems.size - 1) {
                MediaVideoPlayerView.stopAllGlobal()
                idx++
                pagerRv.smoothScrollToPosition(idx)
                bindMeta()
            }
        }
        selBtn.setOnClickListener {
            if (idx in previewItems.indices) {
                toggleSelect(previewItems[idx])
                bindMeta()
            }
        }
        bubbleSendBtn.setOnClickListener {
            if (idx in previewItems.indices) sendSingleViaGalleryBubble(previewItems[idx])
        }
        fileShareBtn.setOnClickListener {
            if (idx in previewItems.indices) shareSingleAsFileToWeChat(previewItems[idx])
        }
        wxShareBtn.setOnClickListener {
            if (idx in previewItems.indices) shareSingleToWeChat(previewItems[idx])
        }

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
        pagerRv.scrollToPosition(startIdx)
        card.animate()
            .scaleX(1f)
            .scaleY(1f)
            .alpha(1f)
            .setDuration(170)
            .setInterpolator(DecelerateInterpolator())
            .start()
        bindMeta()
    }

    private fun openFloatingTagEditorOverlay(item: PictureItem, onUpdated: (PictureItem) -> Unit) {
        if (!isRunning || item.libraryId.isBlank()) return
        closeFloatingTagEditor()
        val url = Prefs.getServerUrl(this)
        val tok = Prefs.getApiToken(this)
        if (url.isBlank() || tok.isBlank()) {
            Toast.makeText(this, "请先配置服务器登录", Toast.LENGTH_SHORT).show()
            return
        }

        val workingUserTags = LinkedHashSet(item.userTags)
        val workingBlocked = LinkedHashSet(item.blockedTags)
        val bareExtNoise = setOf("jpg", "jpeg", "png", "webp", "heic", "heif", "bmp", "gif", "mp4", "mov", "mkv", "webm")
        val rawAiTags = LinkedHashSet<String>().apply {
            for (v in listOf(item.brand, item.model, item.year, item.kit, item.color)) {
                val t = v.trim()
                if (t.isNotBlank() && t != "未知") add(t)
            }
            for (p in item.parts) {
                val t = p.trim()
                if (t.isNotBlank() && t.lowercase() !in bareExtNoise) add(t)
            }
            for (a in item.aliases) {
                val t = a.trim()
                if (t.isNotBlank() && t.lowercase() !in bareExtNoise) add(t)
            }
            for (b in item.blockedTags) {
                val t = b.trim()
                if (t.isNotBlank()) add(t)
            }
        }
        var quickTags: List<QuickTagItem> = emptyList()

        fun parseTagTokens(raw: String): List<String> =
            raw.split(',', '，', '、', ';', '；', ' ', '\n', '\t')
                .map { it.trim() }
                .filter { it.isNotEmpty() }
                .distinct()

        fun buildChip(
            label: String,
            bgHex: String,
            strokeHex: String,
            textHex: String,
            strike: Boolean = false,
            onClick: () -> Unit,
        ): TextView = TextView(this).apply {
            text = label
            textSize = 12f
            setTextColor(Color.parseColor(textHex))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            if (strike) paintFlags = paintFlags or android.graphics.Paint.STRIKE_THRU_TEXT_FLAG
            setPadding(dp(10), dp(5), dp(10), dp(5))
            background = roundedBg(Color.parseColor(bgHex), Color.parseColor(strokeHex), 14)
            setOnClickListener {
                UiKit.hapticTick(this)
                onClick()
            }
        }

        fun fillWrappedChips(box: LinearLayout, views: List<View>, emptyText: String) {
            box.removeAllViews()
            if (views.isEmpty()) {
                box.addView(TextView(this).apply {
                    text = emptyText
                    textSize = 11.5f
                    setTextColor(Color.parseColor("#64748B"))
                    setPadding(dp(2), dp(3), dp(2), dp(3))
                })
                return
            }
            var row = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
            var rowChars = 0
            for (v in views) {
                val len = ((v as? TextView)?.text?.length ?: 4).coerceAtLeast(3) + 2
                if (row.childCount > 0 && rowChars + len > 18) {
                    box.addView(row, LinearLayout.LayoutParams(
                        LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
                    ).apply { bottomMargin = dp(6) })
                    row = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
                    rowChars = 0
                }
                row.addView(v, LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT
                ).apply { rightMargin = dp(6) })
                rowChars += len
            }
            if (row.childCount > 0) box.addView(row)
        }

        val overlay = BackAwareFrameLayout(this, edgeSlopDp = 24) { closeFloatingTagEditor() }.apply {
            setBackgroundColor(Color.parseColor("#CC000000"))
            setPadding(dp(16), dp(48), dp(16), dp(36))
            setOnClickListener { closeFloatingTagEditor() }
        }
        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = roundedBg(Color.parseColor("#131926"), Color.parseColor("#A78BFA"), 16)
            setPadding(dp(14), dp(14), dp(14), dp(14))
            isClickable = true
        }
        card.addView(TextView(this).apply {
            text = "🏷️ 编辑标签（新旧图库通用）"
            textSize = 16f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
        })
        card.addView(TextView(this).apply {
            text = "人工标签搜图权重最高且永不覆盖；轻点下方 AI 标签可屏蔽错词"
            textSize = 11.5f
            setTextColor(Color.parseColor("#94A3B8"))
            setPadding(0, dp(3), 0, dp(8))
        })

        val scroll = ScrollView(this).apply { isVerticalScrollBarEnabled = false }
        val body = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        scroll.addView(body)

        body.addView(TextView(this).apply {
            text = "人工标签（点 × 移除）"
            textSize = 12f
            setTextColor(Color.parseColor("#93C5FD"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(0, dp(2), 0, dp(5))
        })
        val userBox = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        body.addView(userBox, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(8) })

        val addRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        val tagInput = EditText(this).apply {
            hint = "输入标签（空格/逗号隔开）"
            textSize = 13.5f
            setTextColor(Color.WHITE)
            setHintTextColor(Color.parseColor("#64748B"))
            background = roundedBg(Color.parseColor("#1E293B"), Color.parseColor("#334155"), 10)
            setPadding(dp(10), dp(7), dp(10), dp(7))
            isSingleLine = true
        }
        val addBtn = Button(this).apply {
            text = "+添加"
            textSize = 12f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(10), 0, dp(10), 0)
            minWidth = 0
            minimumWidth = 0
            background = clickableBg(Color.parseColor("#0A84FF"), Color.parseColor("#0070E0"), 0, 10)
        }
        val quickSaveBtn = Button(this).apply {
            text = "⭐常用"
            textSize = 12f
            setTextColor(Color.parseColor("#FCD34D"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(9), 0, dp(9), 0)
            minWidth = 0
            minimumWidth = 0
            background = clickableBg(Color.parseColor("#232632"), Color.parseColor("#334155"), Color.parseColor("#475569"), 10)
        }
        addRow.addView(tagInput, LinearLayout.LayoutParams(0, dp(40), 1f).apply { rightMargin = dp(5) })
        addRow.addView(addBtn, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, dp(40)).apply { rightMargin = dp(5) })
        addRow.addView(quickSaveBtn, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, dp(40)))
        body.addView(addRow, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(10) })

        body.addView(TextView(this).apply {
            text = "⭐ 常用快捷标签（轻点贴标）"
            textSize = 12f
            setTextColor(Color.parseColor("#FCD34D"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(0, dp(2), 0, dp(5))
        })
        val quickBox = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        body.addView(quickBox, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(10) })

        body.addView(TextView(this).apply {
            text = "🤖 AI 识别标签（轻点屏蔽错词）"
            textSize = 12f
            setTextColor(Color.parseColor("#94A3B8"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(0, dp(2), 0, dp(5))
        })
        val aiBox = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        body.addView(aiBox, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(8) })

        val blkHdr = TextView(this).apply {
            text = "🚫 已屏蔽错词（轻点恢复）"
            textSize = 12f
            setTextColor(Color.parseColor("#FCA5A5"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(0, dp(2), 0, dp(5))
        }
        val blkBox = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        body.addView(blkHdr)
        body.addView(blkBox, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(10) })

        body.addView(TextView(this).apply {
            text = "一句话摘要（可选修改）"
            textSize = 12f
            setTextColor(Color.parseColor("#94A3B8"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(0, dp(2), 0, dp(5))
        })
        val summaryInput = EditText(this).apply {
            setText(item.summary)
            hint = "便于搜索的中文描述"
            textSize = 13.5f
            setTextColor(Color.WHITE)
            setHintTextColor(Color.parseColor("#64748B"))
            background = roundedBg(Color.parseColor("#1E293B"), Color.parseColor("#334155"), 10)
            setPadding(dp(10), dp(7), dp(10), dp(7))
            isSingleLine = true
        }
        body.addView(summaryInput, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, dp(40)
        ).apply { bottomMargin = dp(6) })

        fun renderChips() {
            fillWrappedChips(
                userBox,
                workingUserTags.map { t ->
                    buildChip("$t ×", "#123055", "#0A84FF", "#E0F2FE") {
                        workingUserTags.remove(t)
                        renderChips()
                    }
                },
                "暂无人工标签，输入或点下方快捷胶囊即可添加"
            )
            fillWrappedChips(
                quickBox,
                quickTags.map { qt ->
                    val active = workingUserTags.contains(qt.tag)
                    buildChip(
                        if (active) "✓ ${qt.tag}" else "+ ${qt.tag}",
                        if (active) "#164E63" else "#1C212E",
                        if (active) "#38BDF8" else "#334155",
                        if (active) "#E0F2FE" else "#CBD5E1"
                    ) {
                        if (active) workingUserTags.remove(qt.tag) else workingUserTags.add(qt.tag)
                        renderChips()
                    }
                },
                "暂无常用快捷标签，填词点「⭐常用」可沉淀"
            )
            val activeAi = rawAiTags.filter { !workingBlocked.contains(it) }.take(20)
            fillWrappedChips(
                aiBox,
                activeAi.map { t ->
                    buildChip(t, "#181C26", "#2C3244", "#CBD5E1") {
                        workingBlocked.add(t)
                        renderChips()
                    }
                },
                "暂无 AI 标签"
            )
            blkHdr.visibility = if (workingBlocked.isEmpty()) View.GONE else View.VISIBLE
            blkBox.visibility = if (workingBlocked.isEmpty()) View.GONE else View.VISIBLE
            fillWrappedChips(
                blkBox,
                workingBlocked.map { t ->
                    buildChip("$t ↺", "#3B151B", "#EF4444", "#FECACA", strike = true) {
                        workingBlocked.remove(t)
                        renderChips()
                    }
                },
                ""
            )
        }

        addBtn.setOnClickListener {
            val tokens = parseTagTokens(tagInput.text.toString())
            if (tokens.isEmpty()) {
                Toast.makeText(this, "请输入标签词", Toast.LENGTH_SHORT).show()
                return@setOnClickListener
            }
            for (t in tokens) {
                workingUserTags.add(t)
                workingBlocked.remove(t)
            }
            tagInput.setText("")
            renderChips()
        }
        quickSaveBtn.setOnClickListener {
            val tokens = parseTagTokens(tagInput.text.toString())
            if (tokens.isEmpty()) {
                Toast.makeText(this, "请先填写要存为常用的词", Toast.LENGTH_SHORT).show()
                return@setOnClickListener
            }
            for (t in tokens) {
                workingUserTags.add(t)
                workingBlocked.remove(t)
            }
            tagInput.setText("")
            renderChips()
            netPool.execute {
                var latest: List<QuickTagItem>? = null
                for (t in tokens) latest = ApiClient.addQuickTag(url, tok, t) ?: latest
                val finalLatest = latest
                mainHandler.post {
                    if (finalLatest != null && tagEditorContainer === overlay) {
                        quickTags = finalLatest
                        renderChips()
                        Toast.makeText(this, "⭐ 已存为常用快捷标签", Toast.LENGTH_SHORT).show()
                    }
                }
            }
        }

        val btnRow = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        val cancelBtn = Button(this).apply {
            text = "取消"
            textSize = 13.5f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            background = clickableBg(Color.parseColor("#334155"), Color.parseColor("#475569"), 0, 10)
            setOnClickListener { closeFloatingTagEditor() }
        }
        val saveBtn = Button(this).apply {
            text = "✅ 保存标签"
            textSize = 13.5f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            background = clickableBg(Color.parseColor("#0A84FF"), Color.parseColor("#0070E0"), Color.parseColor("#60A5FA"), 10)
            setOnClickListener {
                for (t in parseTagTokens(tagInput.text.toString())) {
                    workingUserTags.add(t)
                    workingBlocked.remove(t)
                }
                val nextSummary = summaryInput.text.toString().trim()
                val uList = workingUserTags.toList()
                val bList = workingBlocked.toList()
                isEnabled = false
                text = "保存中..."
                netPool.execute {
                    val res = try {
                        ApiClient.updateItemTags(url, tok, item.libraryId, item.id, uList, bList, nextSummary)
                    } catch (e: Exception) {
                        TagEditResult(ok = false, error = e.message ?: "保存失败")
                    }
                    mainHandler.post {
                        if (res.ok) {
                            closeFloatingTagEditor()
                            onUpdated(
                                item.copy(
                                    userTags = res.userTags,
                                    blockedTags = res.blockedTags,
                                    parts = res.parts,
                                    aliases = res.aliases,
                                    summary = res.summary,
                                )
                            )
                            Toast.makeText(this@FloatingSearchService, "✅ 标签已保存", Toast.LENGTH_SHORT).show()
                        } else {
                            isEnabled = true
                            text = "✅ 保存标签"
                            Toast.makeText(this@FloatingSearchService, res.error.ifBlank { "保存失败" }, Toast.LENGTH_LONG).show()
                        }
                    }
                }
            }
        }
        btnRow.addView(cancelBtn, LinearLayout.LayoutParams(0, dp(44), 0.9f).apply { rightMargin = dp(8) })
        btnRow.addView(saveBtn, LinearLayout.LayoutParams(0, dp(44), 1.3f))

        card.addView(scroll, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f
        ).apply { bottomMargin = dp(10) })
        card.addView(btnRow)
        overlay.addView(card, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT
        ))

        val lp = WindowManager.LayoutParams(
            WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.MATCH_PARENT,
            overlayType(),
            WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
            PixelFormat.TRANSLUCENT
        ).apply {
            softInputMode = WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE
            windowAnimations = 0
        }
        tagEditorContainer = overlay
        wm.addView(overlay, lp)
        renderChips()

        netPool.execute {
            val loaded = ApiClient.listQuickTags(url, tok)
            mainHandler.post {
                if (tagEditorContainer === overlay) {
                    quickTags = loaded
                    renderChips()
                }
            }
        }
    }

    private fun prepareContactPasteHelperIfKnown() {
        val fullChatName = WeChatInputWatcherService.getFreshChatTitle()
        if (fullChatName.isNotBlank()) {
            WeChatSender.copyTextToClipboard(this, "WeChatContact", fullChatName)
            mainHandler.postDelayed({ showContactPasteHelperStrip(fullChatName) }, 220)
        }
    }

    private fun sendSingleViaGalleryBubble(item: PictureItem) {
        val url = Prefs.getServerUrl(this)
        val tok = Prefs.getApiToken(this)
        val kindLabel = when (item.mediaKind) {
            "video" -> "原画视频"
            "gif" -> "原画动图"
            else -> "无损原图"
        }
        val pullMsg = if (!item.hotPresent) "☁️ 正在从云端原图库拉取$kindLabel..." else "正在拉取$kindLabel..."
        Toast.makeText(this, pullMsg, Toast.LENGTH_SHORT).show()
        netPool.execute {
            WeChatSender.cleanupExpiredTempGallery(this)
            val file = ApiClient.ensureDiskFile(this, url, tok, item.originalUrl, "share/orig_${item.id}.${item.ext}")
            val ok = if (file != null) {
                WeChatSender.saveToLatestGallery(this, file, item.id, mimeType = item.mime, ext = item.ext, mediaKind = item.mediaKind)
            } else {
                false
            }
            if (ok && item.libraryId.isNotBlank()) {
                ApiClient.recordItemsSent(url, tok, listOf(item.libraryId to item.id))
            }
            mainHandler.post {
                if (ok && file != null) {
                    if (item.mediaKind != "video") {
                        WeChatSender.copyImageUriToClipboard(this, file)
                    }
                    scheduleTempGalleryCleanup()
                    val chat = shortChatLabel(8)
                    val targetNote = if (chat.isNotBlank()) "给「$chat」" else "给当前聊天"
                    collapsePanel(immediate = true)
                    Toast.makeText(
                        this,
                        "✅ 已存无损$kindLabel$targetNote！点微信「+ → 相册」勾「原图」发不压缩（90秒自动清空）",
                        Toast.LENGTH_LONG
                    ).show()
                } else {
                    Toast.makeText(this, "保存失败，请检查网络或相册权限", Toast.LENGTH_SHORT).show()
                }
            }
        }
    }

    private fun shareSingleAsFileToWeChat(item: PictureItem) {
        val url = Prefs.getServerUrl(this)
        val tok = Prefs.getApiToken(this)
        val pullMsg = if (!item.hotPresent) "☁️ 正在从 Google 云盘拉取 100% 无损原文件..." else "正在准备 100% 无损原文件..."
        Toast.makeText(this, pullMsg, Toast.LENGTH_SHORT).show()
        netPool.execute {
            val file = ApiClient.ensureDiskFile(this, url, tok, item.originalUrl, "share/orig_${item.id}.${item.ext}")
            if (file != null && item.libraryId.isNotBlank()) {
                ApiClient.recordItemsSent(url, tok, listOf(item.libraryId to item.id))
            }
            mainHandler.post {
                if (file != null) {
                    prepareContactPasteHelperIfKnown()
                    WeChatSender.shareMediaAsFileToWeChat(this, file, preferWeChat = true)
                    mainHandler.postDelayed({ collapsePanel(immediate = true) }, 120)
                } else {
                    Toast.makeText(this, "原文件下载失败", Toast.LENGTH_SHORT).show()
                }
            }
        }
    }

    private fun shareSingleToWeChat(item: PictureItem) {
        val url = Prefs.getServerUrl(this)
        val tok = Prefs.getApiToken(this)
        val pullMsg = if (!item.hotPresent) "☁️ 正在从云盘拉取 100% 无损原文件..." else "正在准备无损原文件..."
        Toast.makeText(this, pullMsg, Toast.LENGTH_SHORT).show()
        netPool.execute {
            val file = ApiClient.ensureDiskFile(this, url, tok, item.originalUrl, "share/orig_${item.id}.${item.ext}")
            if (file != null && item.libraryId.isNotBlank()) {
                ApiClient.recordItemsSent(url, tok, listOf(item.libraryId to item.id))
            }
            mainHandler.post {
                if (file != null) {
                    prepareContactPasteHelperIfKnown()
                    WeChatSender.shareMediaToWeChat(this, listOf(file), listOf(item.mime))
                    mainHandler.postDelayed({ collapsePanel(immediate = true) }, 120)
                } else {
                    Toast.makeText(this, "文件下载失败", Toast.LENGTH_SHORT).show()
                }
            }
        }
    }

    private fun saveSelectedBatchToCurrentChat() {
        val picks = selectedMap.values.toList().take(9)
        if (picks.isEmpty()) return
        val url = Prefs.getServerUrl(this)
        val tok = Prefs.getApiToken(this)
        Toast.makeText(this, "正在按序准备 ${picks.size} 个无损原文件...", Toast.LENGTH_SHORT).show()
        netPool.execute {
            WeChatSender.cleanupExpiredTempGallery(this)
            val pairs = mutableListOf<Pair<PictureItem, File>>()
            for (item in picks) {
                val f = ApiClient.ensureDiskFile(this, url, tok, item.originalUrl, "share/orig_${item.id}.${item.ext}")
                if (f != null) pairs.add(Pair(item, f))
            }
            val savedCount = WeChatSender.saveBatchToLatestGallery(this, pairs)
            if (savedCount > 0) {
                ApiClient.recordItemsSent(url, tok, pairs.mapNotNull { (it, _) ->
                    if (it.libraryId.isNotBlank()) it.libraryId to it.id else null
                })
            }
            mainHandler.post {
                if (savedCount > 0) {
                    scheduleTempGalleryCleanup()
                    selectedMap.clear()
                    updateMultiBarUi()
                    adapter?.notifyDataSetChanged()
                    val chat = shortChatLabel(8)
                    val targetNote = if (chat.isNotBlank()) "给「$chat」" else "给当前聊天"
                    collapsePanel(immediate = true)
                    Toast.makeText(
                        this,
                        "✅ 已备好 $savedCount 个最新原文件$targetNote！点微信「+ → 相册」前 $savedCount 项发（90秒后自动清相册·0残留）",
                        Toast.LENGTH_LONG
                    ).show()
                } else {
                    Toast.makeText(this, "保存失败，请检查网络或相册权限", Toast.LENGTH_SHORT).show()
                }
            }
        }
    }

    private fun shareSelectedBatch() {
        val picks = selectedMap.values.toList().take(9)
        if (picks.isEmpty()) return
        val url = Prefs.getServerUrl(this)
        val tok = Prefs.getApiToken(this)
        Toast.makeText(this, "正在准备 ${picks.size} 个无损原文件...", Toast.LENGTH_SHORT).show()
        netPool.execute {
            val files = mutableListOf<File>()
            val mimes = mutableListOf<String>()
            val sentPairs = mutableListOf<Pair<String, String>>()
            for (item in picks) {
                val f = ApiClient.ensureDiskFile(this, url, tok, item.originalUrl, "share/orig_${item.id}.${item.ext}")
                if (f != null) {
                    files.add(f)
                    mimes.add(item.mime)
                    if (item.libraryId.isNotBlank()) sentPairs.add(item.libraryId to item.id)
                }
            }
            if (sentPairs.isNotEmpty()) {
                ApiClient.recordItemsSent(url, tok, sentPairs)
            }
            mainHandler.post {
                if (files.isNotEmpty()) {
                    selectedMap.clear()
                    updateMultiBarUi()
                    adapter?.notifyDataSetChanged()
                    prepareContactPasteHelperIfKnown()
                    WeChatSender.shareMediaToWeChat(this, files, mimes)
                    mainHandler.postDelayed({ collapsePanel(immediate = true) }, 120)
                } else {
                    Toast.makeText(this, "原文件下载失败", Toast.LENGTH_SHORT).show()
                }
            }
        }
    }

    // ==================== 6. Adapters (Lossless Image/GIF/Video Preview Pager + 3-Column Thumbnail Grid) ====================

    private inner class PreviewPagerAdapter(
        private val items: MutableList<PictureItem>,
        private val onSwipeDownDismiss: () -> Unit,
        private val onDismissDragProgress: (Float) -> Unit,
    ) : RecyclerView.Adapter<PreviewPagerAdapter.PVH>() {

        inner class PVH(
            val root: FrameLayout,
            val img: InteractivePhotoView,
            val videoPlayer: MediaVideoPlayerView,
            val playBtn: TextView,
            var animDrawable: android.graphics.drawable.Drawable? = null,
        ) : RecyclerView.ViewHolder(root)

        private fun resetMediaHolder(holder: PVH) {
            holder.img.resetZoom()
            holder.img.visibility = View.VISIBLE
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                val d = holder.animDrawable
                if (d is AnimatedImageDrawable) {
                    try { d.stop() } catch (_: Exception) {}
                }
            }
            holder.animDrawable = null
            holder.videoPlayer.stopAndReset()
            holder.videoPlayer.visibility = View.GONE
            holder.playBtn.visibility = View.GONE
        }

        override fun onCreateViewHolder(parent: ViewGroup, viewType: Int): PVH {
            val root = FrameLayout(parent.context).apply {
                layoutParams = RecyclerView.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.MATCH_PARENT
                )
                setBackgroundColor(Color.BLACK)
            }
            val iv = InteractivePhotoView(parent.context).apply {
                setBackgroundColor(Color.BLACK)
                onSwipeDownDismiss = this@PreviewPagerAdapter.onSwipeDownDismiss
                onDismissDragProgress = this@PreviewPagerAdapter.onDismissDragProgress
            }
            root.addView(iv, FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT
            ))

            val videoPlayer = MediaVideoPlayerView(parent.context, bottomControlsOffsetDp = 12).apply {
                visibility = View.GONE
                onSwipeDownDismiss = this@PreviewPagerAdapter.onSwipeDownDismiss
                onDismissDragProgress = this@PreviewPagerAdapter.onDismissDragProgress
            }
            root.addView(videoPlayer, FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT
            ))

            val playBtn = TextView(parent.context).apply {
                textSize = 14f
                setTextColor(Color.WHITE)
                setTypeface(typeface, android.graphics.Typeface.BOLD)
                background = clickableBg(Color.parseColor("#CC0F172A"), Color.parseColor("#EE1E293B"), Color.parseColor("#38BDF8"), 24)
                setPadding(dp(18), dp(10), dp(18), dp(10))
                visibility = View.GONE
            }
            root.addView(playBtn, FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
                Gravity.CENTER
            ))

            return PVH(root, iv, videoPlayer, playBtn)
        }

        override fun onViewDetachedFromWindow(holder: PVH) {
            holder.videoPlayer.stopAndReset()
            if (holder.videoPlayer.visibility == View.VISIBLE) {
                holder.videoPlayer.visibility = View.GONE
                holder.img.visibility = View.VISIBLE
                val p = holder.bindingAdapterPosition
                if (p in items.indices && items[p].mediaKind == "video") {
                    holder.playBtn.visibility = View.VISIBLE
                }
            }
            super.onViewDetachedFromWindow(holder)
        }

        override fun onViewRecycled(holder: PVH) {
            resetMediaHolder(holder)
            super.onViewRecycled(holder)
        }

        override fun getItemCount(): Int = items.size

        override fun onBindViewHolder(holder: PVH, position: Int) {
            resetMediaHolder(holder)
            val item = items[position]
            val bindTag = "orig_${item.id}"
            holder.img.tag = bindTag
            val url = Prefs.getServerUrl(this@FloatingSearchService)
            val tok = Prefs.getApiToken(this@FloatingSearchService)

            // Instant thumbnail placeholder
            holder.img.setImageBitmap(ApiClient.getCachedBitmap("t_${item.id}"))

            if (item.mediaKind == "video") {
                val durStr = item.formatDuration()
                val szStr = item.formatSize()
                val meta = listOf(durStr, szStr).filter { it.isNotBlank() }.joinToString(" · ")
                holder.playBtn.text = if (meta.isNotBlank()) "▶ 播放原画视频 ($meta)" else "▶ 播放原画视频"
                holder.playBtn.visibility = View.VISIBLE
                holder.playBtn.setOnClickListener {
                    holder.playBtn.visibility = View.GONE
                    holder.img.visibility = View.GONE
                    holder.videoPlayer.visibility = View.VISIBLE
                    if (item.sizeBytes > 100L * 1024L * 1024L || (!item.hotPresent && item.sizeBytes > 20L * 1024L * 1024L)) {
                        holder.videoPlayer.playRemoteStream("$url${item.originalUrl}", mapOf("X-API-Token" to tok))
                        return@setOnClickListener
                    }
                    holder.videoPlayer.showLoading(if (!item.hotPresent) "☁️ 正在从云端原图库拉取视频..." else "正在缓冲原画视频...")
                    netPool.execute {
                        val file = ApiClient.ensureDiskFile(
                            this@FloatingSearchService,
                            url,
                            tok,
                            item.originalUrl,
                            "share/orig_${item.id}.${item.ext}"
                        )
                        mainHandler.post {
                            if (holder.img.tag != bindTag || previewContainer == null || !holder.videoPlayer.isAttachedToWindow) {
                                holder.videoPlayer.stopAndReset()
                                return@post
                            }
                            if (file != null) {
                                holder.videoPlayer.playLocalFile(file)
                            } else {
                                holder.videoPlayer.stopAndReset()
                                holder.videoPlayer.visibility = View.GONE
                                holder.img.visibility = View.VISIBLE
                                holder.playBtn.visibility = View.VISIBLE
                                holder.playBtn.text = "❌ 视频加载失败，点此重试"
                            }
                        }
                    }
                }
                return
            }

            if (item.mediaKind == "gif" && Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                netPool.execute {
                    val file = ApiClient.ensureDiskFile(
                        this@FloatingSearchService,
                        url,
                        tok,
                        item.originalUrl,
                        "share/orig_${item.id}.${item.ext}"
                    )
                    if (file != null) {
                        val drawable = try {
                            ImageDecoder.decodeDrawable(ImageDecoder.createSource(file))
                        } catch (_: Exception) {
                            null
                        }
                        mainHandler.post {
                            if (holder.img.tag != bindTag) return@post
                            if (drawable != null) {
                                holder.img.setImageDrawable(drawable)
                                if (drawable is AnimatedImageDrawable) {
                                    holder.animDrawable = drawable
                                    drawable.start()
                                }
                            }
                        }
                    }
                }
                return
            }

            val hdKey = "p_${item.id}"
            val cachedHd = ApiClient.getCachedBitmap(hdKey)
            if (cachedHd != null) {
                holder.img.setImageBitmap(cachedHd)
                return
            }
            val pvUrl = item.previewUrl.ifBlank { item.originalUrl }
            val pvRel = if (item.hasPreview && item.previewUrl.isNotBlank()) "previews/pv_${item.id}.jpg" else "share/orig_${item.id}.${item.ext}"
            netPool.execute {
                val file = ApiClient.ensureDiskFile(
                    this@FloatingSearchService,
                    url,
                    tok,
                    pvUrl,
                    pvRel
                )
                val hd = if (file != null) ApiClient.decodeBoundedBitmap(file, 2048) else null
                if (hd != null) {
                    mainHandler.post {
                        if (holder.img.tag == bindTag) {
                            holder.img.setImageBitmap(hd)
                        }
                    }
                }
            }
        }
    }

    private inner class ThumbAdapter(
        private val onItemClick: (Int) -> Unit,
        private val onSelectToggle: (PictureItem) -> Unit,
    ) : RecyclerView.Adapter<ThumbAdapter.VH>() {

        inner class VH(
            val container: FrameLayout,
            val img: ImageView,
            val title: TextView,
            val privBadge: TextView,
            val starBadge: TextView,
            val mediaBadge: TextView,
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

            val starBadge = TextView(parent.context).apply {
                text = "⭐"
                textSize = 9.5f
                background = roundedBg(Color.parseColor("#B30F172A"), Color.parseColor("#F59E0B"), 6)
                setPadding(dp(4), dp(1), dp(4), dp(1))
                visibility = View.GONE
            }
            box.addView(starBadge, FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT,
                Gravity.BOTTOM or Gravity.END
            ).apply { setMargins(0, 0, dp(4), dp(28)) })

            val mediaBadge = TextView(parent.context).apply {
                textSize = 9.5f
                setTextColor(Color.WHITE)
                setTypeface(typeface, android.graphics.Typeface.BOLD)
                setPadding(dp(5), dp(1), dp(5), dp(1))
                visibility = View.GONE
            }
            box.addView(mediaBadge, FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT,
                Gravity.BOTTOM or Gravity.START
            ).apply { setMargins(dp(4), 0, 0, dp(28)) })

            val checkBtn = TextView(parent.context).apply {
                textSize = 11f
                setTextColor(Color.WHITE)
                gravity = Gravity.CENTER
            }
            box.addView(checkBtn, FrameLayout.LayoutParams(
                dp(26), dp(26), Gravity.TOP or Gravity.END
            ).apply { setMargins(0, dp(3), dp(3), 0) })

            return VH(box, img, title, privBadge, starBadge, mediaBadge, checkBtn)
        }

        override fun getItemCount(): Int = currentItems.size

        override fun onBindViewHolder(holder: VH, position: Int) {
            val item = currentItems[position]
            holder.title.text = item.displayTitle()
            holder.privBadge.visibility = if (item.isPrivate) View.VISIBLE else View.GONE
            holder.starBadge.visibility = if (item.starred) View.VISIBLE else View.GONE

            when (item.mediaKind) {
                "gif" -> {
                    holder.mediaBadge.text = "GIF"
                    holder.mediaBadge.background = roundedBg(Color.parseColor("#CC7C3AED"), 0, 4)
                    holder.mediaBadge.visibility = View.VISIBLE
                }
                "video" -> {
                    val d = item.formatDuration()
                    holder.mediaBadge.text = if (d.isNotBlank()) "▶ $d" else "▶ 视频"
                    holder.mediaBadge.background = roundedBg(Color.parseColor("#CC0F172A"), Color.parseColor("#38BDF8"), 4)
                    holder.mediaBadge.visibility = View.VISIBLE
                }
                else -> {
                    holder.mediaBadge.visibility = View.GONE
                }
            }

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
