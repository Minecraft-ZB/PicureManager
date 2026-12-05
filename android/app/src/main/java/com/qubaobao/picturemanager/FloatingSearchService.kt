package com.qubaobao.picturemanager

import android.Manifest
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
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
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
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import androidx.recyclerview.widget.GridLayoutManager
import androidx.recyclerview.widget.RecyclerView
import java.io.File
import java.util.Locale
import java.util.concurrent.Executors
import kotlin.math.abs

class FloatingSearchService : Service() {

    companion object {
        @Volatile
        var isRunning: Boolean = false
        private const val CHANNEL_ID = "qbb_floating_search"
        private const val NOTIF_ID = 202612
        private const val PRIVATE_AUTO_RESET_MS = 5 * 60 * 1000L
        private const val AUTO_SUGGEST_TTL_MS = 90 * 1000L
        private val QUICK_CHIPS = listOf(
            "库里南", "大G", "帕拉梅拉", "Urus", "揽胜", "卫士",
            "赛那", "坦克700", "Mansory", "前杠", "轮毂", "散件"
        )
    }

    private lateinit var wm: WindowManager
    private val mainHandler = Handler(Looper.getMainLooper())
    private val netPool = Executors.newFixedThreadPool(4)

    private var bubbleView: TextView? = null
    private var bubbleParams: WindowManager.LayoutParams? = null
    private var stripView: View? = null
    private var panelView: View? = null
    private var previewView: View? = null

    private var searchInput: EditText? = null
    private var micBtn: Button? = null
    private var privBtn: Button? = null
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
    private var searchDebounce: Runnable? = null

    private var autoDebounce: Runnable? = null
    private var autoHideStripRunnable: Runnable? = null
    private var lastAutoQuery: String = ""
    private var lastAutoTotal: Int = 0
    private var lastAutoTimeMs: Long = 0L
    private var lastAutoItems: List<PictureItem> = emptyList()

    private var speechRecognizer: SpeechRecognizer? = null
    private var isListening: Boolean = false

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        isRunning = true
        wm = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        startAsForeground()
        showBubble()
        checkCapabilitiesAsync()
        WeChatInputWatcherService.listener = { rawText ->
            onWeChatTextChanged(rawText)
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        return START_STICKY
    }

    override fun onDestroy() {
        isRunning = false
        WeChatInputWatcherService.listener = null
        stopVoiceRecognition()
        removeViewSafe(previewView)
        removeViewSafe(stripView)
        removeViewSafe(panelView)
        removeViewSafe(bubbleView)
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

    private fun checkCapabilitiesAsync() {
        val url = Prefs.getServerUrl(this)
        val tok = Prefs.getApiToken(this)
        if (url.isBlank() || tok.isBlank()) return
        netPool.execute {
            try {
                val stats = ApiClient.fetchStats(url, tok)
                canAccessPrivate = stats.canAccessPrivate
                if (!canAccessPrivate) scopeMode = "sample"
                mainHandler.post { updatePrivateButtonUi() }
            } catch (_: Exception) {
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

    // ==================== 1. Edge-Snapping Floating Bubble ====================

    private fun showBubble() {
        if (bubbleView != null) {
            bubbleView?.visibility = View.VISIBLE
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
                cornerRadius = dp(24).toFloat()
                setStroke(dp(2), Color.parseColor("#7DD3FC"))
            }
            elevation = dp(6).toFloat()
        }

        val dm = resources.displayMetrics
        val defaultY = dm.heightPixels / 3
        val lp = WindowManager.LayoutParams(
            dp(54),
            dp(54),
            overlayType(),
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.TOP or Gravity.END
            x = dp(6)
            y = Prefs.getBubbleY(this@FloatingSearchService, defaultY)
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
                        lp.y = (startY + dy.toInt()).coerceIn(dp(60), dm.heightPixels - dp(120))
                        wm.updateViewLayout(pill, lp)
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

    // ==================== 1B. Live Read-Only WeChat Input Auto-Suggest Strip ====================

    private fun onWeChatTextChanged(rawText: String) {
        mainHandler.post {
            autoDebounce?.let { mainHandler.removeCallbacks(it) }
            val task = Runnable { fetchAutoSuggestion(rawText) }
            autoDebounce = task
            mainHandler.postDelayed(task, 280)
        }
    }

    private fun fetchAutoSuggestion(rawSentence: String) {
        val url = Prefs.getServerUrl(this)
        val tok = Prefs.getApiToken(this)
        if (url.isBlank() || tok.isBlank()) return

        netPool.execute {
            try {
                // mode=sentence is server-enforced scope=sample only and silent on casual chat
                val res = ApiClient.search(url, tok, rawSentence, scope = "sample", limit = 12, offset = 0, mode = "sentence")
                if (!res.triggered || res.items.isEmpty() || res.suggestedQuery.isBlank()) {
                    return@execute
                }
                mainHandler.post {
                    lastAutoQuery = res.suggestedQuery
                    lastAutoTotal = res.total
                    lastAutoItems = res.items
                    lastAutoTimeMs = System.currentTimeMillis()
                    updateBubbleBadge(res.total)

                    val panelVisible = panelView?.visibility == View.VISIBLE
                    if (!panelVisible && previewView == null) {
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
                setColor(Color.parseColor("#EE059669"))
                cornerRadius = dp(24).toFloat()
                setStroke(dp(2), Color.parseColor("#6EE7B7"))
            }
        } else {
            pill.text = "找图"
            pill.textSize = 13f
            pill.background = GradientDrawable().apply {
                setColor(Color.parseColor("#E60284C7"))
                cornerRadius = dp(24).toFloat()
                setStroke(dp(2), Color.parseColor("#7DD3FC"))
            }
        }
    }

    private fun dismissQuickStrip() {
        autoHideStripRunnable?.let { mainHandler.removeCallbacks(it) }
        removeViewSafe(stripView)
        stripView = null
    }

    private fun showQuickSuggestionStrip(suggestedQuery: String, total: Int, items: List<PictureItem>) {
        dismissQuickStrip()

        val bar = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = GradientDrawable().apply {
                setColor(Color.parseColor("#F00B0F17"))
                cornerRadius = dp(12).toFloat()
                setStroke(dp(1), Color.parseColor("#38BDF8"))
            }
            setPadding(dp(10), dp(8), dp(10), dp(8))
            elevation = dp(8).toFloat()
        }

        // Top row: matched concept label + Expand All + Dismiss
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
            textSize = 11f
            setTextColor(Color.parseColor("#082F49"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            background = roundedBg(Color.parseColor("#38BDF8"), 0, 8)
            setPadding(dp(8), dp(3), dp(8), dp(3))
            setOnClickListener {
                dismissQuickStrip()
                openPanel(prefillQuery = suggestedQuery)
            }
        }
        val closeX = TextView(this).apply {
            text = " × "
            textSize = 15f
            setTextColor(Color.parseColor("#94A3B8"))
            setPadding(dp(6), 0, dp(2), 0)
            setOnClickListener { dismissQuickStrip() }
        }
        hdr.addView(label, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(6) })
        hdr.addView(expandBtn, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT))
        hdr.addView(closeX, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT))
        bar.addView(hdr)

        // Horizontal quick thumbnail row (tap any thumbnail -> instant HD preview & send!)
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
                    dismissQuickStrip()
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

        val lp = WindowManager.LayoutParams(
            WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.WRAP_CONTENT,
            overlayType(),
            // FLAG_NOT_FOCUSABLE ensures this strip NEVER steals WeChat keyboard focus while typing!
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL,
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL
            x = 0
            y = dp(42)
            width = resources.displayMetrics.widthPixels - dp(20)
        }

        stripView = bar
        wm.addView(bar, lp)

        val hideTask = Runnable { dismissQuickStrip() }
        autoHideStripRunnable = hideTask
        mainHandler.postDelayed(hideTask, 45_000L)
    }

    // ==================== 2. Expandable Half-Screen Search Overlay ====================

    private fun openPanel(prefillQuery: String? = null) {
        dismissQuickStrip()
        bubbleView?.visibility = View.GONE
        updateBubbleBadge(0)
        // Auto-reset private scope back to 'sample' after idle > 5 min to prevent accidental leaks
        if (lastCollapseTimeMs > 0 && System.currentTimeMillis() - lastCollapseTimeMs > PRIVATE_AUTO_RESET_MS) {
            scopeMode = "sample"
        }

        // Determine auto-prefill: explicit query OR fresh (<90s) WeChat auto-detected car intent!
        val autoQuery = prefillQuery ?: if (
            lastAutoQuery.isNotBlank() &&
            System.currentTimeMillis() - lastAutoTimeMs <= AUTO_SUGGEST_TTL_MS
        ) lastAutoQuery else null

        if (panelView != null) {
            panelView?.visibility = View.VISIBLE
            panelView?.requestFocus()
            updatePrivateButtonUi()
            if (!autoQuery.isNullOrBlank()) {
                searchInput?.setText(autoQuery)
                searchInput?.setSelection(autoQuery.length)
                triggerSearchNow()
            } else if (currentItems.isEmpty()) {
                triggerSearchNow()
            }
            return
        }

        val dm = resources.displayMetrics
        val panelHeight = (dm.heightPixels * 0.62f).toInt()

        // Custom root intercepts system Back gesture AND outside taps to auto-collapse smoothly
        val root = object : LinearLayout(this) {
            override fun dispatchKeyEvent(event: KeyEvent): Boolean {
                if (event.keyCode == KeyEvent.KEYCODE_BACK && event.action == KeyEvent.ACTION_UP) {
                    collapsePanel()
                    return true
                }
                return super.dispatchKeyEvent(event)
            }

            override fun onTouchEvent(event: MotionEvent): Boolean {
                if (event.action == MotionEvent.ACTION_OUTSIDE) {
                    collapsePanel()
                    return true
                }
                return super.onTouchEvent(event)
            }
        }.apply {
            orientation = LinearLayout.VERTICAL
            isFocusableInTouchMode = true
            background = GradientDrawable().apply {
                setColor(Color.parseColor("#FA0D1320"))
                cornerRadii = floatArrayOf(
                    dp(16).toFloat(), dp(16).toFloat(),
                    dp(16).toFloat(), dp(16).toFloat(),
                    0f, 0f, 0f, 0f
                )
                setStroke(dp(2), Color.parseColor("#38BDF8"))
            }
            setPadding(dp(10), dp(10), dp(10), dp(8))
        }

        // Row 1A: Compact Header Bar (Title + Status + Private Toggle + Collapse)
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
        statusText = statTv

        val priv = Button(this).apply {
            textSize = 12f
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(10), 0, dp(10), 0)
            minWidth = 0
            minimumWidth = 0
            setOnClickListener { cyclePrivateScope() }
        }
        privBtn = priv

        val closeBtn = Button(this).apply {
            text = "收起 ✕"
            textSize = 12f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(12), 0, dp(12), 0)
            minWidth = 0
            minimumWidth = 0
            background = roundedBg(Color.parseColor("#EA580C"), Color.parseColor("#FB923C"), 8)
            setOnClickListener { collapsePanel() }
        }

        headerRow.addView(statTv, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(6) })
        headerRow.addView(priv, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, dp(34)).apply { rightMargin = dp(6) })
        headerRow.addView(closeBtn, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, dp(34)))
        root.addView(headerRow)

        // Row 1B: Spacious Full-Width Search Input (with embedded clear X) + Big Voice Button
        val searchRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }

        val inputWrap = FrameLayout(this)
        val clearBtn = TextView(this).apply {
            text = "✕"
            textSize = 15f
            setTextColor(Color.parseColor("#F8FAFC"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            gravity = Gravity.CENTER
            visibility = View.GONE
            setOnClickListener {
                searchInput?.setText("")
                triggerSearchNow()
            }
        }

        val input = EditText(this).apply {
            hint = "说话或输入车型（如：库里南前杠、大鸡63）"
            textSize = 15f
            setTextColor(Color.WHITE)
            setHintTextColor(Color.parseColor("#94A3B8"))
            background = roundedBg(Color.parseColor("#182338"), Color.parseColor("#38BDF8"), 10)
            setPadding(dp(12), dp(8), dp(36), dp(8))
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
                override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {}
                override fun afterTextChanged(s: Editable?) {
                    clearBtn.visibility = if (s.isNullOrEmpty()) View.GONE else View.VISIBLE
                    scheduleSearch()
                }
            })
        }
        searchInput = input

        inputWrap.addView(input, FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, dp(46)))
        inputWrap.addView(clearBtn, FrameLayout.LayoutParams(dp(36), dp(46), Gravity.END or Gravity.CENTER_VERTICAL))

        val mic = Button(this).apply {
            text = "🎤 说话"
            textSize = 14f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(10), 0, dp(10), 0)
            minWidth = 0
            minimumWidth = 0
            background = roundedBg(Color.parseColor("#0EA5E9"), Color.parseColor("#7DD3FC"), 10)
            setOnClickListener { toggleVoiceInput() }
        }
        micBtn = mic

        searchRow.addView(inputWrap, LinearLayout.LayoutParams(0, dp(46), 1f).apply { rightMargin = dp(6) })
        searchRow.addView(mic, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, dp(46)))
        root.addView(searchRow)

        // Row 2: Quick Hot Brand Chips (High-Contrast)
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
                background = roundedBg(Color.parseColor("#1E3A5F"), Color.parseColor("#38BDF8"), 16)
                setPadding(dp(12), dp(5), dp(12), dp(5))
                setOnClickListener {
                    searchInput?.setText(kw)
                    searchInput?.setSelection(kw.length)
                    triggerSearchNow()
                }
            }
            chipRow.addView(chip, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { rightMargin = dp(6) })
        }
        chipScroll.addView(chipRow)
        root.addView(chipScroll)

        // Row 3: Live Intent Understanding Line
        val intentTv = TextView(this).apply {
            textSize = 11f
            setTextColor(Color.parseColor("#6EE7B7"))
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            setPadding(dp(2), 0, dp(2), dp(4))
        }
        intentText = intentTv
        root.addView(intentTv)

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
        root.addView(rv, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f))

        // Row 5: Bottom Multi-Select Action Bar (hidden until >=1 selected)
        val bottomBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            visibility = View.GONE
            setPadding(0, dp(6), 0, dp(2))
        }
        val clearSelBtn = Button(this).apply {
            text = "清空勾选"
            textSize = 13f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            background = roundedBg(Color.parseColor("#EA580C"), Color.parseColor("#FB923C"), 10)
            setOnClickListener {
                selectedMap.clear()
                updateMultiBarUi()
                adapter?.notifyDataSetChanged()
            }
        }
        val sendMulti = Button(this).apply {
            text = "发给微信好友"
            textSize = 15f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            background = roundedBg(Color.parseColor("#07C160"), Color.parseColor("#4ADE80"), 10)
            setOnClickListener { shareSelectedBatch() }
        }
        multiSendBtn = sendMulti
        bottomBar.addView(clearSelBtn, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, dp(44)).apply { rightMargin = dp(8) })
        bottomBar.addView(sendMulti, LinearLayout.LayoutParams(0, dp(44), 1f))
        multiBar = bottomBar
        root.addView(bottomBar)

        val lp = WindowManager.LayoutParams(
            WindowManager.LayoutParams.MATCH_PARENT,
            panelHeight,
            overlayType(),
            WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or WindowManager.LayoutParams.FLAG_WATCH_OUTSIDE_TOUCH,
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.BOTTOM
            softInputMode = WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE
        }

        panelView = root
        wm.addView(root, lp)
        root.requestFocus()
        updatePrivateButtonUi()
        if (!autoQuery.isNullOrBlank()) {
            searchInput?.setText(autoQuery)
            searchInput?.setSelection(autoQuery.length)
        }
        triggerSearchNow()
    }

    private fun collapsePanel() {
        stopVoiceRecognition()
        searchInput?.let { hideKeyboard(it) }
        removeViewSafe(previewView)
        previewView = null
        panelView?.visibility = View.GONE
        bubbleView?.visibility = View.VISIBLE
        lastCollapseTimeMs = System.currentTimeMillis()
    }

    private fun hideKeyboard(view: View) {
        val imm = getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager
        imm.hideSoftInputFromWindow(view.windowToken, 0)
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
                btn.background = roundedBg(Color.parseColor("#312E81"), Color.parseColor("#818CF8"), 8)
            }
            "all" -> {
                btn.text = "含私密"
                btn.setTextColor(Color.WHITE)
                btn.background = roundedBg(Color.parseColor("#B91C1C"), Color.parseColor("#FCA5A5"), 8)
            }
            else -> {
                btn.text = "仅私密"
                btn.setTextColor(Color.WHITE)
                btn.background = roundedBg(Color.parseColor("#DC2626"), Color.parseColor("#FECACA"), 8)
            }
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

    // ==================== 3. Live Voice Recognition (with Graceful Fallback) ====================

    private fun toggleVoiceInput() {
        if (isListening) {
            stopVoiceRecognition()
            return
        }
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            Toast.makeText(this, "请先在主界面开启麦克风权限，或直接点搜索框用输入法语音键说话", Toast.LENGTH_LONG).show()
            return
        }
        if (!SpeechRecognizer.isRecognitionAvailable(this)) {
            Toast.makeText(this, "当前系统未装语音识别服务：直接点输入框用键盘自带语音键说话即可！", Toast.LENGTH_LONG).show()
            searchInput?.requestFocus()
            return
        }
        try {
            stopVoiceRecognition()
            val sr = SpeechRecognizer.createSpeechRecognizer(this)
            sr.setRecognitionListener(object : RecognitionListener {
                override fun onReadyForSpeech(params: Bundle?) {
                    isListening = true
                    micBtn?.background = roundedBg(Color.parseColor("#DC2626"), 0, 10)
                    statusText?.text = "🎤 请说话..."
                }
                override fun onBeginningOfSpeech() {}
                override fun onRmsChanged(rmsdB: Float) {}
                override fun onBufferReceived(buffer: ByteArray?) {}
                override fun onEndOfSpeech() {
                    isListening = false
                    micBtn?.background = roundedBg(Color.parseColor("#0284C7"), 0, 10)
                }
                override fun onError(error: Int) {
                    isListening = false
                    micBtn?.background = roundedBg(Color.parseColor("#0284C7"), 0, 10)
                    statusText?.text = "语音未听清（可直接点输入框用键盘语音）"
                }
                override fun onResults(results: Bundle?) {
                    isListening = false
                    micBtn?.background = roundedBg(Color.parseColor("#0284C7"), 0, 10)
                    val list = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                    val spoken = list?.firstOrNull()?.trim().orEmpty()
                    if (spoken.isNotEmpty()) {
                        searchInput?.setText(spoken)
                        searchInput?.setSelection(spoken.length)
                        triggerSearchNow()
                    }
                }
                override fun onPartialResults(partialResults: Bundle?) {
                    val spoken = partialResults?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull()?.trim().orEmpty()
                    if (spoken.isNotEmpty()) {
                        searchInput?.setText(spoken)
                        searchInput?.setSelection(spoken.length)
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
            Toast.makeText(this, "调起系统语音失败，可直接点搜索框用输入法语音键说话", Toast.LENGTH_LONG).show()
        }
    }

    private fun stopVoiceRecognition() {
        isListening = false
        micBtn?.background = roundedBg(Color.parseColor("#0284C7"), 0, 10)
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

    private fun triggerSearchNow() {
        val url = Prefs.getServerUrl(this)
        val tok = Prefs.getApiToken(this)
        if (url.isBlank() || tok.isBlank()) {
            statusText?.text = "未配置服务器"
            return
        }
        val query = searchInput?.text?.toString()?.trim().orEmpty()
        val scope = scopeMode
        statusText?.text = "搜图中..."

        netPool.execute {
            try {
                val res = ApiClient.search(url, tok, query, scope, limit = 60, offset = 0)
                mainHandler.post {
                    currentItems = res.items
                    adapter?.notifyDataSetChanged()
                    statusText?.text = "${res.total}张 · ${res.latencyMs}ms"
                    val notes = (res.parsedNotes + res.residuals).joinToString(" · ")
                    intentText?.text = if (notes.isNotBlank()) "理解：$notes" else ""
                }
            } catch (e: Exception) {
                mainHandler.post {
                    statusText?.text = "失败：${e.message?.take(18)}"
                }
            }
        }
    }

    // ==================== 5. Fullscreen HD Preview & Dual-Channel WeChat Send ====================

    private fun openPreviewModal(startIdx: Int) {
        if (startIdx !in currentItems.indices) return
        removeViewSafe(previewView)
        var idx = startIdx

        val overlay = object : FrameLayout(this) {
            override fun dispatchKeyEvent(event: KeyEvent): Boolean {
                if (event.keyCode == KeyEvent.KEYCODE_BACK && event.action == KeyEvent.ACTION_UP) {
                    removeViewSafe(previewView)
                    previewView = null
                    return true
                }
                return super.dispatchKeyEvent(event)
            }
        }.apply {
            isFocusableInTouchMode = true
            setBackgroundColor(Color.parseColor("#E6000000"))
            setPadding(dp(12), dp(36), dp(12), dp(24))
            // Tap dark area outside preview card to dismiss immediately
            setOnClickListener {
                removeViewSafe(previewView)
                previewView = null
            }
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
            background = roundedBg(Color.parseColor("#EA580C"), Color.parseColor("#FB923C"), 8)
            setOnClickListener {
                removeViewSafe(previewView)
                previewView = null
            }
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

        // Prev / Select / Next row (High-Contrast)
        val navRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            setPadding(0, dp(8), 0, dp(8))
        }
        val prevBtn = Button(this).apply {
            text = "◀ 上一张"
            textSize = 13f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            background = roundedBg(Color.parseColor("#1D4ED8"), Color.parseColor("#60A5FA"), 8)
        }
        val selBtn = Button(this).apply {
            textSize = 13f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            background = roundedBg(Color.parseColor("#B45309"), Color.parseColor("#FBBF24"), 8)
        }
        val nextBtn = Button(this).apply {
            text = "下一张 ▶"
            textSize = 13f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            background = roundedBg(Color.parseColor("#1D4ED8"), Color.parseColor("#60A5FA"), 8)
        }
        navRow.addView(prevBtn, LinearLayout.LayoutParams(0, dp(42), 1f).apply { rightMargin = dp(6) })
        navRow.addView(selBtn, LinearLayout.LayoutParams(0, dp(42), 1f).apply { rightMargin = dp(6) })
        navRow.addView(nextBtn, LinearLayout.LayoutParams(0, dp(42), 1f))
        card.addView(navRow)

        // Dual zero-risk send buttons (Bright Sky Blue + Official WeChat Green #07C160)
        val actionRow = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        val bubbleSendBtn = Button(this).apply {
            text = "⚡ 存最新(微信+气泡)"
            textSize = 13f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            background = roundedBg(Color.parseColor("#0284C7"), Color.parseColor("#7DD3FC"), 10)
        }
        val wxShareBtn = Button(this).apply {
            text = "📤 发给微信好友"
            textSize = 14f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            background = roundedBg(Color.parseColor("#07C160"), Color.parseColor("#4ADE80"), 10)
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
            selBtn.background = roundedBg(
                if (isSel) Color.parseColor("#07C160") else Color.parseColor("#B45309"),
                if (isSel) Color.parseColor("#4ADE80") else Color.parseColor("#FBBF24"),
                8
            )

            // Show cached thumb immediately while HD preview loads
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

        prevBtn.setOnClickListener {
            if (idx > 0) { idx--; bindCurrent() }
        }
        nextBtn.setOnClickListener {
            if (idx < currentItems.size - 1) { idx++; bindCurrent() }
        }
        selBtn.setOnClickListener {
            toggleSelect(currentItems[idx])
            bindCurrent()
        }
        bubbleSendBtn.setOnClickListener {
            sendSingleViaGalleryBubble(currentItems[idx])
        }
        wxShareBtn.setOnClickListener {
            shareSingleToWeChat(currentItems[idx])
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
        )
        previewView = overlay
        wm.addView(overlay, lp)
        overlay.requestFocus()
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
                    collapsePanel()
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
                    collapsePanel()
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
                    collapsePanel()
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
                if (selected) Color.parseColor("#10B981") else Color.parseColor("#880F172A"),
                if (selected) Color.parseColor("#6EE7B7") else Color.parseColor("#94A3B8"),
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
