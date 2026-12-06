package com.qubaobao.picturemanager

import android.Manifest
import android.app.AppOpsManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.StateListDrawable
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.os.Process
import android.provider.Settings
import android.text.InputType
import android.view.Gravity
import android.view.View
import android.widget.Button
import android.widget.CheckBox
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import androidx.activity.OnBackPressedCallback
import androidx.appcompat.app.AlertDialog
import androidx.appcompat.app.AppCompatActivity
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import java.util.Locale
import java.util.concurrent.Executors

class MainActivity : AppCompatActivity() {

    companion object {
        const val EXTRA_AUTO_UPDATE = "extra_auto_update"
    }

    private val ioExecutor = Executors.newSingleThreadExecutor()
    private val thumbExecutor = Executors.newFixedThreadPool(2)
    private lateinit var urlInput: EditText
    private lateinit var tokenInput: EditText
    private lateinit var statusText: TextView
    private lateinit var homeGalleryCardTitle: TextView
    private lateinit var homeGalleryCardSub: TextView
    private lateinit var accountSummaryText: TextView
    private lateinit var accountActionRow: LinearLayout
    private lateinit var localSyncBtn: Button
    private lateinit var trashBtn: Button
    private lateinit var syncStatusText: TextView
    private lateinit var serverConfigBox: LinearLayout
    private lateinit var toggleServerCfgBtn: TextView
    private lateinit var overlayBtn: Button
    private lateinit var micBtn: Button
    private lateinit var watcherBtn: Button
    private lateinit var bgPopupBtn: Button
    private lateinit var keepAliveBtn: Button
    private lateinit var toggleServiceBtn: Button
    private lateinit var updateBannerBtn: Button
    private lateinit var checkUpdateBtn: Button
    private lateinit var homeTabView: ScrollView
    private lateinit var galleryController: GalleryTabController
    private lateinit var settingsTabView: ScrollView
    private lateinit var bottomNavBar: LinearLayout
    private val navTabViews = mutableListOf<Triple<LinearLayout, View, Pair<TextView, TextView>>>()
    private var currentTabIndex: Int = 0
    private var currentProfile: UserProfile? = null
    private var pendingUpdateInfo: AppUpdateInfo? = null
    private var isUpdating: Boolean = false
    private var resumeUpdateAfterInstallPerm: Boolean = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.statusBarColor = Color.parseColor("#0A0E14")
        window.navigationBarColor = Color.parseColor("#0F1623")
        buildUi()
        onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() {
                if (currentTabIndex == 1 && galleryController.handleBackPressed()) {
                    return
                }
                if (currentTabIndex != 0) {
                    selectTab(0)
                    return
                }
                isEnabled = false
                onBackPressedDispatcher.onBackPressed()
            }
        })
        refreshPermissionBadges()
        renderAccountCardUi()
        val autoUpdateNow = intent?.getBooleanExtra(EXTRA_AUTO_UPDATE, false) == true
        if (Prefs.isConfigured(this)) {
            refreshAccountProfileAsync()
            galleryController.refreshLibraries(silent = true)
            checkForUpdates(silent = !autoUpdateNow)
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (intent.getBooleanExtra(EXTRA_AUTO_UPDATE, false) && Prefs.isConfigured(this)) {
            checkForUpdates(silent = false)
        }
    }

    override fun onResume() {
        super.onResume()
        refreshPermissionBadges()
        renderSyncButtonUi()
        if (Prefs.isConfigured(this)) {
            refreshAccountProfileAsync()
        }
        LocalSyncManager.progressListener = { prog ->
            renderSyncProgress(prog)
            if (!prog.running && prog.uploadedCount > 0) {
                refreshAccountProfileAsync()
            }
        }
        val appCtx = applicationContext
        Thread { WeChatSender.cleanupExpiredTempGallery(appCtx) }.start()
        if (resumeUpdateAfterInstallPerm && AppUpdater.canInstallApks(this)) {
            resumeUpdateAfterInstallPerm = false
            val info = pendingUpdateInfo
            if (info != null && !isUpdating) {
                startDownloadAndInstall(info)
            }
        }
    }

    override fun onPause() {
        LocalSyncManager.progressListener = null
        super.onPause()
    }

    private fun dp(v: Int): Int = (v * resources.displayMetrics.density).toInt()

    private fun roundedBg(fillColor: Int, strokeColor: Int = 0, radiusDp: Int = 12): GradientDrawable {
        return GradientDrawable().apply {
            setColor(fillColor)
            cornerRadius = dp(radiusDp).toFloat()
            if (strokeColor != 0) setStroke(dp(1), strokeColor)
        }
    }

    private fun clickableBg(normalColor: Int, pressedColor: Int, strokeColor: Int = 0, radiusDp: Int = 12): StateListDrawable {
        return StateListDrawable().apply {
            addState(intArrayOf(android.R.attr.state_pressed), roundedBg(pressedColor, strokeColor, radiusDp))
            addState(intArrayOf(), roundedBg(normalColor, strokeColor, radiusDp))
        }
    }

    private fun buildUi() {
        val shell = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(Color.parseColor("#0A0E14"))
        }

        val tabContainer = FrameLayout(this)

        // ==================== TAB 0: 🏠 首页（悬浮球 + 权限状态 + 图库速览） ====================
        homeTabView = ScrollView(this).apply {
            setBackgroundColor(Color.parseColor("#0A0E14"))
        }
        val homeRoot = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(18), dp(22), dp(18), dp(24))
        }

        homeRoot.addView(TextView(this).apply {
            text = "取宝宝找图助手"
            textSize = 23f
            setTextColor(Color.parseColor("#F8FAFC"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
        })
        homeRoot.addView(TextView(this).apply {
            text = "微信贴边悬浮搜图 · 手机相册式图库 · 原图无损同步"
            textSize = 13f
            setTextColor(Color.parseColor("#94A3B8"))
            setPadding(0, dp(4), 0, dp(16))
        })

        // Auto-Update Banner (hidden unless server has newer APK)
        updateBannerBtn = Button(this).apply {
            visibility = View.GONE
            textSize = 13.5f
            setTextColor(Color.parseColor("#052E16"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            background = clickableBg(Color.parseColor("#10B981"), Color.parseColor("#059669"), Color.parseColor("#6EE7B7"), 12)
            setPadding(dp(12), dp(10), dp(12), dp(10))
            setOnClickListener {
                val info = pendingUpdateInfo
                if (info != null) startDownloadAndInstall(info)
                else checkForUpdates(silent = false)
            }
        }
        homeRoot.addView(updateBannerBtn, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(12) })

        // Quick Gallery Summary Card (1-tap jump to 🖼️ 图库 tab)
        val homeGalleryCard = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            background = clickableBg(Color.parseColor("#141B26"), Color.parseColor("#1E293B"), Color.parseColor("#263348"), 14)
            setPadding(dp(16), dp(14), dp(14), dp(14))
            setOnClickListener { selectTab(1) }
        }
        val hgCol = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        homeGalleryCardTitle = TextView(this).apply {
            text = "🖼️ 我的云端图库"
            textSize = 15.5f
            setTextColor(Color.parseColor("#F1F5F9"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
        }
        homeGalleryCardSub = TextView(this).apply {
            text = if (Prefs.isConfigured(this@MainActivity)) "正在同步图库与上传配置..." else "请先在底部「我的」登录邮箱账号"
            textSize = 12.5f
            setTextColor(Color.parseColor("#94A3B8"))
            setPadding(0, dp(3), 0, 0)
        }
        hgCol.addView(homeGalleryCardTitle)
        hgCol.addView(homeGalleryCardSub)
        homeGalleryCard.addView(hgCol, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        homeGalleryCard.addView(TextView(this).apply {
            text = "进入图库 ›"
            textSize = 13f
            setTextColor(Color.parseColor("#38BDF8"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(8), dp(4), dp(2), dp(4))
        })
        homeRoot.addView(homeGalleryCard, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(14) })

        // Floating Ball & Permissions Card
        val permCard = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = roundedBg(Color.parseColor("#141B26"), Color.parseColor("#1F2A3C"), 14)
            setPadding(dp(16), dp(16), dp(16), dp(16))
        }
        permCard.addView(TextView(this).apply {
            text = "微信贴边悬浮搜图与权限状态"
            textSize = 15f
            setTextColor(Color.parseColor("#F1F5F9"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(0, 0, 0, dp(12))
        })

        overlayBtn = Button(this).apply {
            textSize = 13.5f
            setTextColor(Color.WHITE)
            isAllCaps = false
            setOnClickListener {
                startActivity(Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:$packageName")))
            }
        }
        micBtn = Button(this).apply {
            textSize = 13.5f
            setTextColor(Color.WHITE)
            isAllCaps = false
            setOnClickListener { requestRuntimePermissions() }
        }
        watcherBtn = Button(this).apply {
            textSize = 13.5f
            setTextColor(Color.WHITE)
            isAllCaps = false
            setOnClickListener {
                Toast.makeText(
                    this@MainActivity,
                    "请在列表找到「取宝宝找图 · 微信输入框只读感应」并开启；若开关变灰，请到应用详情右上角点“允许受限设置”",
                    Toast.LENGTH_LONG
                ).show()
                startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
            }
        }
        bgPopupBtn = Button(this).apply {
            textSize = 13.5f
            setTextColor(Color.WHITE)
            isAllCaps = false
            visibility = View.GONE
            setOnClickListener { openMiuiPermissionSettings() }
        }
        keepAliveBtn = Button(this).apply {
            textSize = 13.5f
            setTextColor(Color.WHITE)
            isAllCaps = false
            setOnClickListener { openKeepAliveSettings() }
        }
        toggleServiceBtn = Button(this).apply {
            textSize = 15.5f
            isAllCaps = false
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setOnClickListener { toggleFloatingService() }
        }

        val lpBtn = LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, dp(46)
        ).apply { bottomMargin = dp(9) }

        permCard.addView(overlayBtn, lpBtn)
        permCard.addView(micBtn, lpBtn)
        permCard.addView(watcherBtn, lpBtn)
        permCard.addView(bgPopupBtn, lpBtn)
        permCard.addView(keepAliveBtn, lpBtn)
        permCard.addView(toggleServiceBtn, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, dp(52)
        ).apply { topMargin = dp(6) })

        homeRoot.addView(permCard)
        homeTabView.addView(homeRoot)

        // ==================== TAB 1: 🖼️ 图库（独立手机相册式图库页面） ====================
        galleryController = GalleryTabController(
            activity = this,
            onOpenTrash = { openTrashDialog() },
            onDataMutated = { refreshAccountProfileAsync() },
            onImmersiveChanged = { immersive ->
                bottomNavBar.visibility = if (immersive) View.GONE else View.VISIBLE
            },
        )
        galleryController.rootView.visibility = View.GONE

        // ==================== TAB 2: ⚙️ 我的（邮箱账号、无损同步、30天回收站、服务器与更新） ====================
        settingsTabView = ScrollView(this).apply {
            setBackgroundColor(Color.parseColor("#0A0E14"))
            visibility = View.GONE
        }
        val settingsRoot = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(18), dp(22), dp(18), dp(28))
        }
        settingsRoot.addView(TextView(this).apply {
            text = "我的与设置"
            textSize = 22f
            setTextColor(Color.parseColor("#F8FAFC"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(0, 0, 0, dp(14))
        })

        // Account & Server Card
        val cfgCard = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = roundedBg(Color.parseColor("#141B26"), Color.parseColor("#1F2A3C"), 14)
            setPadding(dp(16), dp(16), dp(16), dp(16))
        }
        val cfgHdr = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, 0, 0, dp(10))
        }
        cfgHdr.addView(TextView(this).apply {
            text = "邮箱账号与云端连接"
            textSize = 15f
            setTextColor(Color.parseColor("#F1F5F9"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
        }, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))

        toggleServerCfgBtn = TextView(this).apply {
            text = if (Prefs.isConfigured(this@MainActivity)) "⚙ 服务器/口令 ▾" else "⚙ 收起配置 ▴"
            textSize = 12f
            setTextColor(Color.parseColor("#7DD3FC"))
            setPadding(dp(10), dp(5), dp(10), dp(5))
            background = clickableBg(Color.parseColor("#1E293B"), Color.parseColor("#334155"), Color.parseColor("#334155"), 8)
            setOnClickListener {
                val show = serverConfigBox.visibility != View.VISIBLE
                serverConfigBox.visibility = if (show) View.VISIBLE else View.GONE
                text = if (show) "⚙ 收起配置 ▴" else "⚙ 服务器/口令 ▾"
            }
        }
        cfgHdr.addView(toggleServerCfgBtn)
        cfgCard.addView(cfgHdr)

        accountSummaryText = TextView(this).apply {
            textSize = 13.5f
            setTextColor(Color.parseColor("#CBD5E1"))
            setPadding(0, 0, 0, dp(10))
        }
        cfgCard.addView(accountSummaryText)

        accountActionRow = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        cfgCard.addView(accountActionRow, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(8) })

        serverConfigBox = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            visibility = if (Prefs.isConfigured(this@MainActivity)) View.GONE else View.VISIBLE
            setPadding(0, dp(6), 0, 0)
        }
        urlInput = EditText(this).apply {
            hint = "服务地址，例如 http://你的服务器IP"
            setText(Prefs.getServerUrl(this@MainActivity))
            setTextColor(Color.WHITE)
            setHintTextColor(Color.parseColor("#64748B"))
            background = roundedBg(Color.parseColor("#0A0E14"), Color.parseColor("#334155"), 10)
            setPadding(dp(12), dp(10), dp(12), dp(10))
            textSize = 14f
            isSingleLine = true
        }
        tokenInput = EditText(this).apply {
            hint = "（可选）旧版访问口令，或直接点上方邮箱登录"
            setText(Prefs.getApiToken(this@MainActivity))
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD
            setTextColor(Color.WHITE)
            setHintTextColor(Color.parseColor("#64748B"))
            background = roundedBg(Color.parseColor("#0A0E14"), Color.parseColor("#334155"), 10)
            setPadding(dp(12), dp(10), dp(12), dp(10))
            textSize = 14f
            isSingleLine = true
        }
        val lpField = LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(8) }
        serverConfigBox.addView(urlInput, lpField)
        serverConfigBox.addView(tokenInput, lpField)

        val testBtn = Button(this).apply {
            text = "保存服务地址 / 口令并测试"
            textSize = 13.5f
            isAllCaps = false
            setTextColor(Color.parseColor("#082F49"))
            background = clickableBg(Color.parseColor("#38BDF8"), Color.parseColor("#0284C7"), 0, 10)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setOnClickListener { saveAndTest() }
        }
        serverConfigBox.addView(testBtn, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, dp(44)))
        cfgCard.addView(serverConfigBox)

        statusText = TextView(this).apply {
            text = if (Prefs.isConfigured(this@MainActivity)) "正在同步图库账号状态..." else "先填写服务器地址，再用邮箱登录或输入邀请码注册"
            textSize = 12.5f
            setTextColor(Color.parseColor("#94A3B8"))
            setPadding(0, dp(8), 0, 0)
        }
        cfgCard.addView(statusText)
        settingsRoot.addView(cfgCard, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(14) })

        // Local Lossless Sync & 30-Day Trash Card
        val toolsCard = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = roundedBg(Color.parseColor("#141B26"), Color.parseColor("#1F2A3C"), 14)
            setPadding(dp(16), dp(16), dp(16), dp(16))
        }
        toolsCard.addView(TextView(this).apply {
            text = "同步与数据安全"
            textSize = 15f
            setTextColor(Color.parseColor("#F1F5F9"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(0, 0, 0, dp(10))
        })

        localSyncBtn = Button(this).apply {
            textSize = 13.5f
            isAllCaps = false
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            background = clickableBg(Color.parseColor("#0F766E"), Color.parseColor("#115E59"), Color.parseColor("#2DD4BF"), 10)
            setOnClickListener { openLocalSyncDialog() }
        }
        toolsCard.addView(localSyncBtn, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, dp(46)
        ).apply { bottomMargin = dp(8) })

        syncStatusText = TextView(this).apply {
            textSize = 12f
            setTextColor(Color.parseColor("#99F6E4"))
            visibility = View.GONE
            setPadding(0, 0, 0, dp(8))
        }
        toolsCard.addView(syncStatusText)

        trashBtn = Button(this).apply {
            text = "🗑️ 回收站（保留 30 天）"
            textSize = 13.5f
            isAllCaps = false
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            background = clickableBg(Color.parseColor("#1E293B"), Color.parseColor("#334155"), Color.parseColor("#475569"), 10)
            setOnClickListener { openTrashDialog() }
        }
        toolsCard.addView(trashBtn, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, dp(46)
        ).apply { bottomMargin = dp(10) })

        val curVerName = AppUpdater.getCurrentVersionName(this)
        checkUpdateBtn = Button(this).apply {
            text = "🔄 检查应用内自动更新（当前 v$curVerName）"
            textSize = 13f
            isAllCaps = false
            setTextColor(Color.parseColor("#E2E8F0"))
            background = clickableBg(Color.parseColor("#1E293B"), Color.parseColor("#334155"), Color.parseColor("#475569"), 10)
            setOnClickListener { checkForUpdates(silent = false) }
        }
        toolsCard.addView(checkUpdateBtn, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, dp(44)))
        settingsRoot.addView(toolsCard, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(14) })

        // Usage Tips Card
        val tipCard = TextView(this).apply {
            background = roundedBg(Color.parseColor("#111827"), Color.parseColor("#1F2937"), 12)
            setPadding(dp(14), dp(12), dp(14), dp(12))
            textSize = 12.5f
            setTextColor(Color.parseColor("#94A3B8"))
            setLineSpacing(dp(4).toFloat(), 1.0f)
            text = """
使用小贴士：
1. 仿手机相册体验：点击底部「图库」可按相册封面查看所有图库，点进图库后支持双指捏合缩放预览尺寸（2~5 列）、长按多选、跨图库无损复制/移动与 30 天回收站恢复。
2. 所有图库平权管理：历史样品库、历史家庭库与新建图库功能一致，点封面右上角 ⚙ 均可自由勾选为「搜图」或「上传目标」、开关 AI 分类或分享给其他账号。
3. 微信零封号发图：在首页开启贴边悬浮搜图球，切到微信边打字/说话边出图，单图或多选存给当前聊天，90 秒自动零残留清理。
            """.trimIndent()
        }
        settingsRoot.addView(tipCard)
        settingsTabView.addView(settingsRoot)

        tabContainer.addView(homeTabView, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT
        ))
        tabContainer.addView(galleryController.rootView, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT
        ))
        tabContainer.addView(settingsTabView, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT
        ))
        shell.addView(tabContainer, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f))

        // ==================== Bottom Navigation Bar (固定底边栏) ====================
        bottomNavBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            setBackgroundColor(Color.parseColor("#0F1623"))
            elevation = dp(8).toFloat()
        }
        val dividerLine = View(this).apply { setBackgroundColor(Color.parseColor("#1F2A3C")) }
        shell.addView(dividerLine, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, dp(1)))

        val tabSpecs = listOf(
            Pair("🏠", "首页"),
            Pair("🖼️", "图库"),
            Pair("⚙️", "我的"),
        )
        navTabViews.clear()
        tabSpecs.forEachIndexed { idx, (icon, label) ->
            val item = LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL
                gravity = Gravity.CENTER_HORIZONTAL
                setPadding(0, 0, 0, dp(6))
                setOnClickListener { selectTab(idx) }
            }
            val indicator = View(this).apply {
                background = roundedBg(Color.parseColor("#38BDF8"), 0, 2)
                visibility = if (idx == 0) View.VISIBLE else View.INVISIBLE
            }
            item.addView(indicator, LinearLayout.LayoutParams(dp(28), dp(3)).apply { bottomMargin = dp(5) })

            val iconTv = TextView(this).apply {
                text = icon
                textSize = 18f
                gravity = Gravity.CENTER
            }
            val labelTv = TextView(this).apply {
                text = label
                textSize = 11.5f
                gravity = Gravity.CENTER
                setPadding(0, dp(1), 0, 0)
            }
            item.addView(iconTv)
            item.addView(labelTv)
            navTabViews.add(Triple(item, indicator, Pair(iconTv, labelTv)))
            bottomNavBar.addView(item, LinearLayout.LayoutParams(0, dp(60), 1f))
        }
        shell.addView(bottomNavBar, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, dp(60)))

        renderSyncButtonUi()
        selectTab(0)
        setContentView(shell)
    }

    private fun selectTab(idx: Int) {
        currentTabIndex = idx
        homeTabView.visibility = if (idx == 0) View.VISIBLE else View.GONE
        galleryController.rootView.visibility = if (idx == 1) View.VISIBLE else View.GONE
        settingsTabView.visibility = if (idx == 2) View.VISIBLE else View.GONE

        navTabViews.forEachIndexed { i, (_, indicator, texts) ->
            val active = i == idx
            indicator.visibility = if (active) View.VISIBLE else View.INVISIBLE
            texts.second.setTextColor(Color.parseColor(if (active) "#38BDF8" else "#64748B"))
            texts.second.setTypeface(null, if (active) android.graphics.Typeface.BOLD else android.graphics.Typeface.NORMAL)
            texts.first.alpha = if (active) 1f else 0.65f
        }
        if (idx == 1 && Prefs.isConfigured(this)) {
            galleryController.refreshLibraries(silent = true)
        }
    }

    private fun ensureServerUrlReady(): String? {
        val fromInput = urlInput.text.toString().trim().trimEnd('/')
        val url = if (fromInput.startsWith("http://") || fromInput.startsWith("https://")) {
            Prefs.setServerUrl(this, fromInput)
            fromInput
        } else {
            Prefs.getServerUrl(this)
        }
        if (!url.startsWith("http://") && !url.startsWith("https://")) {
            serverConfigBox.visibility = View.VISIBLE
            toggleServerCfgBtn.text = "⚙ 收起配置 ▴"
            Toast.makeText(this, "请先在上方填写服务器地址（http://...）", Toast.LENGTH_LONG).show()
            return null
        }
        return url
    }

    private fun renderAccountCardUi() {
        accountActionRow.removeAllViews()
        val configured = Prefs.isConfigured(this)
        val prof = currentProfile
        val email = prof?.email?.ifBlank { Prefs.getUserEmail(this) } ?: Prefs.getUserEmail(this)
        val isOwner = prof?.isOwner ?: Prefs.isOwner(this)

        fun makeActionBtn(label: String, bg: String, pressed: String, stroke: String, onClick: () -> Unit): Button {
            return Button(this).apply {
                text = label
                textSize = 13f
                setTextColor(Color.WHITE)
                setTypeface(typeface, android.graphics.Typeface.BOLD)
                background = clickableBg(Color.parseColor(bg), Color.parseColor(pressed), Color.parseColor(stroke), 10)
                setOnClickListener { onClick() }
            }
        }

        if (!configured) {
            accountSummaryText.text = "尚未登录独立图库账号（支持邮箱登录或凭邀请码注册）"
            accountSummaryText.setTextColor(Color.parseColor("#94A3B8"))
            val loginBtn = makeActionBtn("📧 邮箱登录", "#0284C7", "#0369A1", "#38BDF8") { showEmailLoginDialog() }
            val regBtn = makeActionBtn("✨ 邀请码注册", "#059669", "#047857", "#34D399") { showEmailRegisterDialog() }
            accountActionRow.addView(loginBtn, LinearLayout.LayoutParams(0, dp(42), 1f).apply { rightMargin = dp(8) })
            accountActionRow.addView(regBtn, LinearLayout.LayoutParams(0, dp(42), 1f))
            return
        }

        if (email.isBlank()) {
            val totalNote = prof?.let { "（${it.totalItems}张）" }.orEmpty()
            accountSummaryText.text = if (isOwner) {
                "👑 主管理员图库已连接$totalNote · 建议绑定邮箱免输口令"
            } else {
                "🔑 已通过口令连接图库$totalNote"
            }
            accountSummaryText.setTextColor(Color.parseColor("#FDE68A"))
            val bindBtn = makeActionBtn("📧 绑定主邮箱", "#0284C7", "#0369A1", "#38BDF8") { showBindEmailDialog() }
            val invBtn = makeActionBtn("🎟️ 生成邀请码", "#7C3AED", "#6D28D9", "#A78BFA") { showCreateInviteDialog() }
            val logoutBtn = makeActionBtn("🔄 切换账号", "#334155", "#475569", "#64748B") { performLogout() }
            accountActionRow.addView(bindBtn, LinearLayout.LayoutParams(0, dp(42), 1.05f).apply { rightMargin = dp(6) })
            if (isOwner) {
                accountActionRow.addView(invBtn, LinearLayout.LayoutParams(0, dp(42), 1.05f).apply { rightMargin = dp(6) })
            }
            accountActionRow.addView(logoutBtn, LinearLayout.LayoutParams(0, dp(42), 0.9f))
        } else {
            val roleTag = if (isOwner) "👑 主管理员" else "📁 独立图库"
            val totalNote = prof?.let { " · ${it.totalItems}张" }.orEmpty()
            accountSummaryText.text = "$roleTag：$email$totalNote"
            accountSummaryText.setTextColor(Color.parseColor("#6EE7B7"))
            if (isOwner) {
                val invBtn = makeActionBtn("🎟️ 生成邀请码", "#7C3AED", "#6D28D9", "#A78BFA") { showCreateInviteDialog() }
                val logoutBtn = makeActionBtn("🔄 切换 / 退出", "#334155", "#475569", "#64748B") { performLogout() }
                accountActionRow.addView(invBtn, LinearLayout.LayoutParams(0, dp(42), 1.15f).apply { rightMargin = dp(8) })
                accountActionRow.addView(logoutBtn, LinearLayout.LayoutParams(0, dp(42), 0.85f))
            } else {
                val bindBtn = makeActionBtn("📧 修改邮箱", "#1D4ED8", "#1E40AF", "#60A5FA") { showBindEmailDialog() }
                val logoutBtn = makeActionBtn("🔄 切换 / 退出", "#334155", "#475569", "#64748B") { performLogout() }
                accountActionRow.addView(bindBtn, LinearLayout.LayoutParams(0, dp(42), 1f).apply { rightMargin = dp(8) })
                accountActionRow.addView(logoutBtn, LinearLayout.LayoutParams(0, dp(42), 1f))
            }
        }
    }

    private fun refreshAccountProfileAsync() {
        val url = Prefs.getServerUrl(this)
        val tok = Prefs.getApiToken(this)
        if (url.isBlank() || tok.isBlank()) return
        ioExecutor.execute {
            try {
                val prof = ApiClient.fetchMe(url, tok)
                val stats = ApiClient.fetchStats(url, tok)
                Prefs.setUserEmail(this, prof.email)
                Prefs.setUserDisplayName(this, prof.displayName)
                Prefs.setIsOwner(this, prof.isOwner)
                runOnUiThread {
                    currentProfile = prof
                    renderAccountCardUi()
                    renderSyncButtonUi()
                    val privNote = if (stats.canAccessPrivate && stats.privateActive > 0) "，私密 ${stats.privateActive} 张" else ""
                    val uploadNote = if (stats.uploadLibraryCount > 0) {
                        " · 上传(${stats.uploadLibraryCount}库)"
                    } else {
                        " · 未选上传库"
                    }
                    val usedNote = if (stats.usedBytes > 0L && stats.quotaMaxBytes > 0L) {
                        val usedMb = String.format(Locale.US, "%.1fMB", stats.usedBytes / 1048576.0)
                        val maxGb = String.format(Locale.US, "%.0fGB", stats.quotaMaxBytes / 1073741824.0)
                        " · $usedMb/$maxGb"
                    } else ""
                    statusText.text = "✅ 使用 ${stats.enabledLibraryCount}/${stats.totalLibraryCount} 库（${stats.sampleActive}张$privNote）$uploadNote$usedNote"
                    statusText.setTextColor(Color.parseColor("#10B981"))
                    homeGalleryCardTitle.text = "🖼️ 云端图库（共 ${stats.totalLibraryCount} 个）"
                    val trashSuffix = if (stats.trashCount > 0) " · 回收站 ${stats.trashCount} 项" else ""
                    homeGalleryCardSub.text = "搜图 ${stats.enabledLibraryCount} 库 · 上传 ${stats.uploadLibraryCount} 库$trashSuffix"
                    homeGalleryCardSub.setTextColor(Color.parseColor("#94A3B8"))
                    galleryController.updateTrashBadge(stats.trashCount)
                    if (currentTabIndex == 1) {
                        galleryController.refreshLibraries(silent = true)
                    }
                }
            } catch (e: Exception) {
                runOnUiThread {
                    statusText.text = "连接提示：${e.message}"
                    statusText.setTextColor(Color.parseColor("#F59E0B"))
                }
            }
        }
    }

    private fun buildDialogInput(hintText: String, isPassword: Boolean = false, preset: String = ""): EditText {
        return EditText(this).apply {
            hint = hintText
            setText(preset)
            isSingleLine = true
            textSize = 14f
            inputType = if (isPassword) {
                InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
            } else {
                InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_EMAIL_ADDRESS
            }
            setPadding(dp(12), dp(10), dp(12), dp(10))
        }
    }

    private fun showEmailLoginDialog() {
        val url = ensureServerUrlReady() ?: return
        val box = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(20), dp(12), dp(20), dp(4))
        }
        val emailEt = buildDialogInput("输入已绑定的邮箱", preset = Prefs.getUserEmail(this))
        val pwdEt = buildDialogInput("输入登录密码", isPassword = true)
        box.addView(emailEt)
        box.addView(pwdEt)

        AlertDialog.Builder(this)
            .setTitle("📧 邮箱账号登录")
            .setView(box)
            .setNegativeButton("取消", null)
            .setPositiveButton("登录") { _, _ ->
                val em = emailEt.text.toString().trim()
                val pw = pwdEt.text.toString()
                statusText.text = "正在登录 $em ..."
                statusText.setTextColor(Color.parseColor("#38BDF8"))
                ioExecutor.execute {
                    try {
                        val res = ApiClient.loginWithEmail(url, em, pw)
                        Prefs.saveAccountSession(this, res.token, res.user.email, res.user.displayName, res.user.isOwner)
                        ApiClient.clearMemoryCache()
                        runOnUiThread {
                            currentProfile = res.user
                            tokenInput.setText(res.token)
                            serverConfigBox.visibility = View.GONE
                            toggleServerCfgBtn.text = "⚙ 服务器/口令 ▾"
                            renderAccountCardUi()
                            refreshAccountProfileAsync()
                            Toast.makeText(this, "✅ 欢迎回来：${res.user.email}", Toast.LENGTH_SHORT).show()
                        }
                    } catch (e: Exception) {
                        runOnUiThread {
                            statusText.text = "❌ 登录失败：${e.message}"
                            statusText.setTextColor(Color.parseColor("#F87171"))
                            Toast.makeText(this, "登录失败：${e.message}", Toast.LENGTH_LONG).show()
                        }
                    }
                }
            }
            .show()
    }

    private fun showEmailRegisterDialog() {
        val url = ensureServerUrlReady() ?: return
        val box = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(20), dp(12), dp(20), dp(4))
        }
        val emailEt = buildDialogInput("输入你的邮箱（每个邮箱独立图库）")
        val pwdEt = buildDialogInput("设置登录密码（至少 6 位）", isPassword = true)
        val invEt = buildDialogInput("输入管理员邀请码（如 QBB-XXXX-YYYY）")
        box.addView(emailEt)
        box.addView(pwdEt)
        box.addView(invEt)

        AlertDialog.Builder(this)
            .setTitle("✨ 邀请码注册独立图库")
            .setView(box)
            .setNegativeButton("取消", null)
            .setPositiveButton("注册并登录") { _, _ ->
                val em = emailEt.text.toString().trim()
                val pw = pwdEt.text.toString()
                val code = invEt.text.toString().trim()
                statusText.text = "正在注册独立图库..."
                statusText.setTextColor(Color.parseColor("#38BDF8"))
                ioExecutor.execute {
                    try {
                        val res = ApiClient.registerWithEmail(url, em, pw, code)
                        Prefs.saveAccountSession(this, res.token, res.user.email, res.user.displayName, res.user.isOwner)
                        ApiClient.clearMemoryCache()
                        runOnUiThread {
                            currentProfile = res.user
                            tokenInput.setText(res.token)
                            serverConfigBox.visibility = View.GONE
                            toggleServerCfgBtn.text = "⚙ 服务器/口令 ▾"
                            renderAccountCardUi()
                            refreshAccountProfileAsync()
                            Toast.makeText(this, "✅ 注册成功！已进入你的独立图库", Toast.LENGTH_LONG).show()
                        }
                    } catch (e: Exception) {
                        runOnUiThread {
                            statusText.text = "❌ 注册失败：${e.message}"
                            statusText.setTextColor(Color.parseColor("#F87171"))
                            Toast.makeText(this, "注册失败：${e.message}", Toast.LENGTH_LONG).show()
                        }
                    }
                }
            }
            .show()
    }

    private fun showBindEmailDialog() {
        val url = ensureServerUrlReady() ?: return
        val tok = Prefs.getApiToken(this)
        if (tok.isBlank()) return
        val alreadyBound = currentProfile?.emailBound == true
        val box = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(20), dp(12), dp(20), dp(4))
        }
        val emailEt = buildDialogInput("输入要绑定的邮箱", preset = Prefs.getUserEmail(this))
        val curPwdEt = if (alreadyBound) buildDialogInput("输入当前密码", isPassword = true) else null
        val newPwdEt = buildDialogInput(if (alreadyBound) "新密码（不改可留空）" else "设置至少 6 位登录密码", isPassword = true)
        box.addView(emailEt)
        if (curPwdEt != null) box.addView(curPwdEt)
        box.addView(newPwdEt)

        AlertDialog.Builder(this)
            .setTitle(if (alreadyBound) "📧 修改绑定邮箱" else "📧 绑定主管理员邮箱")
            .setMessage("绑定后可在任意设备直接用「邮箱 + 密码」登录你的完整图库，无需再记长口令。")
            .setView(box)
            .setNegativeButton("取消", null)
            .setPositiveButton("确定绑定") { _, _ ->
                val em = emailEt.text.toString().trim()
                val curPw = curPwdEt?.text?.toString().orEmpty()
                val newPw = newPwdEt.text.toString()
                ioExecutor.execute {
                    try {
                        val res = ApiClient.bindEmail(url, tok, em, newPw, curPw)
                        Prefs.saveAccountSession(this, res.token, res.user.email, res.user.displayName, res.user.isOwner)
                        runOnUiThread {
                            currentProfile = res.user
                            tokenInput.setText(res.token)
                            renderAccountCardUi()
                            refreshAccountProfileAsync()
                            Toast.makeText(this, "✅ 邮箱绑定成功：${res.user.email}", Toast.LENGTH_LONG).show()
                        }
                    } catch (e: Exception) {
                        runOnUiThread {
                            Toast.makeText(this, "绑定失败：${e.message}", Toast.LENGTH_LONG).show()
                        }
                    }
                }
            }
            .show()
    }

    private fun showCreateInviteDialog() {
        val url = ensureServerUrlReady() ?: return
        val tok = Prefs.getApiToken(this)
        if (tok.isBlank()) return
        val box = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(20), dp(12), dp(20), dp(4))
        }
        val noteEt = buildDialogInput("备注（例如：同事老张，可留空）")
        box.addView(noteEt)

        AlertDialog.Builder(this)
            .setTitle("🎟️ 生成独立图库邀请码")
            .setMessage("对方注册后会拥有完全独立的私人图库，无法看到你的照片。")
            .setView(box)
            .setNegativeButton("取消", null)
            .setPositiveButton("生成并复制") { _, _ ->
                val note = noteEt.text.toString().trim()
                ioExecutor.execute {
                    try {
                        val inv = ApiClient.createInviteCode(url, tok, note = note, maxUses = 1)
                        runOnUiThread {
                            WeChatSender.copyTextToClipboard(this, "InviteCode", inv.code)
                            AlertDialog.Builder(this)
                                .setTitle("✅ 邀请码已复制到剪贴板")
                                .setMessage("邀请码：${inv.code}\n可用次数：${inv.maxUses} 次\n\n直接发给朋友，让对方点「邀请码注册」绑定自己邮箱即可拥有独立图库。")
                                .setPositiveButton("知道了", null)
                                .show()
                        }
                    } catch (e: Exception) {
                        runOnUiThread {
                            Toast.makeText(this, "生成失败：${e.message}", Toast.LENGTH_LONG).show()
                        }
                    }
                }
            }
            .show()
    }

    private fun performLogout() {
        val url = Prefs.getServerUrl(this)
        val tok = Prefs.getApiToken(this)
        if (FloatingSearchService.isRunning) {
            stopService(Intent(this, FloatingSearchService::class.java))
        }
        if (url.isNotBlank() && tok.isNotBlank()) {
            ioExecutor.execute { ApiClient.logout(url, tok) }
        }
        Prefs.clearAccountSession(this)
        ApiClient.clearMemoryCache()
        currentProfile = null
        tokenInput.setText("")
        statusText.text = "已退出当前账号，可用其他邮箱登录或注册"
        statusText.setTextColor(Color.parseColor("#94A3B8"))
        renderAccountCardUi()
        refreshPermissionBadges()
    }

    private fun saveAndTest() {
        val url = urlInput.text.toString().trim().trimEnd('/')
        val tok = tokenInput.text.toString().trim()
        if (!url.startsWith("http://") && !url.startsWith("https://")) {
            statusText.text = "服务地址请以 http:// 或 https:// 开头"
            statusText.setTextColor(Color.parseColor("#F87171"))
            return
        }
        if (tok.length < 8) {
            Prefs.setServerUrl(this, url)
            statusText.text = "✅ 服务器地址已保存，现在可以点上方「邮箱登录」或「邀请码注册」"
            statusText.setTextColor(Color.parseColor("#10B981"))
            return
        }
        Prefs.setServerUrl(this, url)
        Prefs.setApiToken(this, tok)
        statusText.text = "正在连接测试..."
        statusText.setTextColor(Color.parseColor("#38BDF8"))

        ioExecutor.execute {
            try {
                val stats = ApiClient.fetchStats(url, tok)
                val prof = ApiClient.fetchMe(url, tok)
                Prefs.setUserEmail(this, prof.email)
                Prefs.setUserDisplayName(this, prof.displayName)
                Prefs.setIsOwner(this, prof.isOwner)
                runOnUiThread {
                    currentProfile = prof
                    serverConfigBox.visibility = View.GONE
                    toggleServerCfgBtn.text = "⚙ 服务器/口令 ▾"
                    renderAccountCardUi()
                    val privNote = if (stats.canAccessPrivate) "，私密相册 ${stats.privateActive} 张（默认隐藏）" else "（当前为客服只读模式）"
                    statusText.text = "✅ 连接成功！当前在线 ${stats.sampleActive} 张$privNote · ${stats.folderCount} 个目录"
                    statusText.setTextColor(Color.parseColor("#10B981"))
                    checkForUpdates(silent = true)
                }
            } catch (e: Exception) {
                runOnUiThread {
                    statusText.text = "❌ 连接失败：${e.message}"
                    statusText.setTextColor(Color.parseColor("#F87171"))
                }
            }
        }
    }

    private fun requestRuntimePermissions() {
        val list = mutableListOf(Manifest.permission.RECORD_AUDIO)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            list.add(Manifest.permission.POST_NOTIFICATIONS)
        }
        if (Build.VERSION.SDK_INT <= Build.VERSION_CODES.P) {
            list.add(Manifest.permission.WRITE_EXTERNAL_STORAGE)
        }
        ActivityCompat.requestPermissions(this, list.toTypedArray(), 1001)
    }

    private fun renderSyncButtonUi() {
        val prof = currentProfile
        val wl = Prefs.getSyncFolders(this)
        val autoOn = Prefs.isAutoSyncEnabled(this)
        localSyncBtn.text = if (wl.isEmpty()) {
            "📤 本地相册无损同步（图 / GIF / 视频）"
        } else {
            val tag = if (autoOn) "新增自动上传" else "手动同步"
            "📤 本地无损同步（已选 ${wl.size} 目录 · $tag）"
        }
        val tc = prof?.trashCount ?: 0
        trashBtn.text = if (tc > 0) "🗑️ 回收站（$tc 项 · 保留 30 天）" else "🗑️ 回收站（保留 30 天）"
        trashBtn.background = if (tc > 0) {
            clickableBg(Color.parseColor("#9A3412"), Color.parseColor("#7C2D12"), Color.parseColor("#FB923C"), 10)
        } else {
            clickableBg(Color.parseColor("#1E293B"), Color.parseColor("#334155"), Color.parseColor("#475569"), 10)
        }
        if (::galleryController.isInitialized) {
            galleryController.updateTrashBadge(tc)
        }
        val lp = LocalSyncManager.lastProgress
        if (lp.running || lp.message != "未同步") {
            renderSyncProgress(lp)
        }
    }

    private fun openLibraryManagerDialog() {
        if (!Prefs.isConfigured(this)) {
            Toast.makeText(this, "请先登录邮箱账号", Toast.LENGTH_SHORT).show()
            return
        }
        val url = Prefs.getServerUrl(this)
        val tok = Prefs.getApiToken(this)
        val loading = AlertDialog.Builder(this)
            .setTitle("🗂️ 正在加载图片仓库...")
            .setCancelable(false)
            .show()
        ioExecutor.execute {
            try {
                val libs = ApiClient.fetchLibraries(url, tok)
                runOnUiThread {
                    loading.dismiss()
                    showLibraryListDialog(libs)
                }
            } catch (e: Exception) {
                runOnUiThread {
                    loading.dismiss()
                    Toast.makeText(this, "加载仓库失败：${e.message}", Toast.LENGTH_LONG).show()
                }
            }
        }
    }

    private fun showLibraryListDialog(initialLibs: List<LibraryInfo>) {
        val url = Prefs.getServerUrl(this)
        val tok = Prefs.getApiToken(this)
        val rootBox = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(14), dp(10), dp(14), dp(8))
        }
        val listContainer = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        var renderLibsRef: ((List<LibraryInfo>) -> Unit)? = null

        fun refreshDialogWith(newLibs: List<LibraryInfo>) {
            Prefs.setSelectedFolders(this, emptySet())
            refreshAccountProfileAsync()
            renderLibsRef?.invoke(newLibs)
        }

        fun makeMiniBtn(label: String, bgHex: String, onClick: () -> Unit): TextView {
            return TextView(this).apply {
                text = label
                textSize = 11.5f
                setTextColor(Color.WHITE)
                setTypeface(typeface, android.graphics.Typeface.BOLD)
                background = clickableBg(Color.parseColor(bgHex), Color.parseColor("#1E293B"), 0, 7)
                setPadding(dp(9), dp(5), dp(9), dp(5))
                setOnClickListener { onClick() }
            }
        }

        fun showCreateLibPopup() {
            val box = LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL
                setPadding(dp(18), dp(10), dp(18), dp(4))
            }
            val nameEt = buildDialogInput("输入新仓库名称（如：2026新款样品）")
            nameEt.inputType = InputType.TYPE_CLASS_TEXT
            val useCb = CheckBox(this).apply {
                text = "勾选为「使用仓库」（参与悬浮球搜图）"
                isChecked = true
            }
            val upCb = CheckBox(this).apply {
                text = "勾选为「上传仓库」（接收手机同步原图）"
                isChecked = true
            }
            val shareCb = CheckBox(this).apply {
                text = "允许分享给其他账号"
                isChecked = true
            }
            val aiCb = CheckBox(this).apply {
                text = "新上传图片由 AI 自动分类打标"
                isChecked = true
            }
            box.addView(nameEt)
            box.addView(useCb)
            box.addView(upCb)
            box.addView(shareCb)
            box.addView(aiCb)
            AlertDialog.Builder(this)
                .setTitle("➕ 新建独立图片仓库")
                .setView(box)
                .setNegativeButton("取消", null)
                .setPositiveButton("创建") { _, _ ->
                    val n = nameEt.text.toString().trim()
                    if (n.isBlank()) {
                        Toast.makeText(this, "请输入仓库名称", Toast.LENGTH_SHORT).show()
                        return@setPositiveButton
                    }
                    ioExecutor.execute {
                        try {
                            val updated = ApiClient.createLibrary(
                                serverUrl = url,
                                token = tok,
                                name = n,
                                enabled = useCb.isChecked,
                                isUploadTarget = upCb.isChecked,
                                shareable = shareCb.isChecked,
                                aiAutoClassify = aiCb.isChecked,
                            )
                            runOnUiThread {
                                Toast.makeText(this, "✅ 已新建仓库「$n」", Toast.LENGTH_SHORT).show()
                                refreshDialogWith(updated)
                            }
                        } catch (e: Exception) {
                            runOnUiThread { Toast.makeText(this, "创建失败：${e.message}", Toast.LENGTH_LONG).show() }
                        }
                    }
                }
                .show()
        }

        fun showSharePopup(lib: LibraryInfo) {
            val box = LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL
                setPadding(dp(18), dp(10), dp(18), dp(4))
            }
            val emEt = buildDialogInput("输入对方已注册的邮箱地址")
            val writeCb = CheckBox(this).apply {
                text = "允许对方上传 / 删除该仓库中的图片（不勾则为只读）"
                isChecked = false
                visibility = if (lib.kind == "custom") View.VISIBLE else View.GONE
            }
            box.addView(emEt)
            box.addView(writeCb)

            if (lib.shares.isNotEmpty()) {
                box.addView(TextView(this).apply {
                    text = "当前已分享给（点击可撤销）："
                    textSize = 12f
                    setTextColor(Color.parseColor("#64748B"))
                    setPadding(0, dp(10), 0, dp(4))
                })
                for (sh in lib.shares) {
                    val permLabel = if (sh.permission == "write") "可上传删除" else "只读"
                    val row = LinearLayout(this).apply {
                        orientation = LinearLayout.HORIZONTAL
                        gravity = Gravity.CENTER_VERTICAL
                        setPadding(0, dp(4), 0, dp(4))
                    }
                    row.addView(TextView(this).apply {
                        text = "• ${sh.email} ($permLabel)"
                        textSize = 12.5f
                    }, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
                    row.addView(makeMiniBtn("撤销", "#DC2626") {
                        ioExecutor.execute {
                            try {
                                val updated = ApiClient.revokeLibraryShare(url, tok, lib.id, sh.userId)
                                runOnUiThread {
                                    Toast.makeText(this, "已取消对 ${sh.email} 的分享", Toast.LENGTH_SHORT).show()
                                    refreshDialogWith(updated)
                                }
                            } catch (e: Exception) {
                                runOnUiThread { Toast.makeText(this, "撤销失败：${e.message}", Toast.LENGTH_LONG).show() }
                            }
                        }
                    })
                    box.addView(row)
                }
            }

            AlertDialog.Builder(this)
                .setTitle("🔗 分享仓库「${lib.name}」")
                .setView(box)
                .setNegativeButton("关闭", null)
                .setPositiveButton("确认分享") { _, _ ->
                    val targetEmail = emEt.text.toString().trim()
                    if (targetEmail.isBlank()) return@setPositiveButton
                    val perm = if (writeCb.isChecked && lib.kind == "custom") "write" else "read"
                    ioExecutor.execute {
                        try {
                            val updated = ApiClient.shareLibrary(url, tok, lib.id, targetEmail, perm)
                            runOnUiThread {
                                Toast.makeText(this, "✅ 已分享给 $targetEmail", Toast.LENGTH_LONG).show()
                                refreshDialogWith(updated)
                            }
                        } catch (e: Exception) {
                            runOnUiThread { Toast.makeText(this, "分享失败：${e.message}", Toast.LENGTH_LONG).show() }
                        }
                    }
                }
                .show()
        }

        fun renderLibs(libs: List<LibraryInfo>) {
            listContainer.removeAllViews()
            listContainer.addView(TextView(this).apply {
                text = "提示：「使用(搜图)」与「上传目标」相互独立，均可同时勾选多个仓库。"
                textSize = 11.5f
                setTextColor(Color.parseColor("#94A3B8"))
                setPadding(dp(2), 0, dp(2), dp(8))
            })

            for (lib in libs) {
                val card = LinearLayout(this).apply {
                    orientation = LinearLayout.VERTICAL
                    background = roundedBg(
                        if (lib.enabled || lib.isUploadTarget) Color.parseColor("#131D2E") else Color.parseColor("#111622"),
                        if (lib.enabled) Color.parseColor("#38BDF8") else Color.parseColor("#334155"),
                        10
                    )
                    setPadding(dp(12), dp(10), dp(12), dp(10))
                }
                val sizeStr = if (lib.usedBytes > 0L) String.format(Locale.US, " · %.1fMB", lib.usedBytes / 1048576.0) else ""
                val titleTv = TextView(this).apply {
                    text = "${lib.name}（${lib.itemCount}项$sizeStr）"
                    textSize = 14f
                    setTextColor(Color.WHITE)
                    setTypeface(typeface, android.graphics.Typeface.BOLD)
                }
                card.addView(titleTv)

                val tags = mutableListOf<String>()
                if (!lib.isOwner) tags.add("🤝共享自 ${lib.ownerEmail} (${if (lib.permission == "write") "可编辑" else "只读"})")
                if (lib.isOwner && lib.shares.isNotEmpty()) tags.add("🔗已分享${lib.shares.size}人")
                if (lib.kind != "custom") tags.add("历史只读库")
                if (tags.isNotEmpty()) {
                    card.addView(TextView(this).apply {
                        text = tags.joinToString(" · ")
                        textSize = 11f
                        setTextColor(Color.parseColor("#94A3B8"))
                        setPadding(0, dp(2), 0, dp(4))
                    })
                }

                // Row 1: Two independent multi-select toggles (Use/Search vs Upload Target)
                val toggleRow = LinearLayout(this).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER_VERTICAL
                    setPadding(0, dp(6), 0, dp(6))
                }
                val lpChip = LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.WRAP_CONTENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT
                ).apply { rightMargin = dp(6) }

                toggleRow.addView(
                    makeMiniBtn(
                        if (lib.enabled) "☑ 使用(搜图)" else "☐ 使用(搜图)",
                        if (lib.enabled) "#059669" else "#334155"
                    ) {
                        ioExecutor.execute {
                            try {
                                val updated = ApiClient.updateLibrary(url, tok, lib.id, enabled = !lib.enabled)
                                runOnUiThread { refreshDialogWith(updated) }
                            } catch (e: Exception) {
                                runOnUiThread { Toast.makeText(this, "操作失败：${e.message}", Toast.LENGTH_LONG).show() }
                            }
                        }
                    },
                    lpChip
                )

                if (lib.canUpload) {
                    toggleRow.addView(
                        makeMiniBtn(
                            if (lib.isUploadTarget) "☑ 上传目标" else "☐ 上传目标",
                            if (lib.isUploadTarget) "#0284C7" else "#334155"
                        ) {
                            ioExecutor.execute {
                                try {
                                    val updated = ApiClient.updateLibrary(url, tok, lib.id, isUploadTarget = !lib.isUploadTarget)
                                    runOnUiThread { refreshDialogWith(updated) }
                                } catch (e: Exception) {
                                    runOnUiThread { Toast.makeText(this, "操作失败：${e.message}", Toast.LENGTH_LONG).show() }
                                }
                            }
                        },
                        lpChip
                    )
                }

                if (lib.kind == "custom" && (lib.isOwner || lib.permission == "write")) {
                    toggleRow.addView(
                        makeMiniBtn(
                            if (lib.aiAutoClassify) "🤖 AI分类:开" else "🤖 AI分类:关",
                            if (lib.aiAutoClassify) "#0D9488" else "#475569"
                        ) {
                            ioExecutor.execute {
                                try {
                                    val updated = ApiClient.updateLibrary(url, tok, lib.id, aiAutoClassify = !lib.aiAutoClassify)
                                    runOnUiThread {
                                        Toast.makeText(
                                            this,
                                            if (!lib.aiAutoClassify) "已开启「${lib.name}」AI 自动分类" else "已关闭「${lib.name}」AI 自动分类",
                                            Toast.LENGTH_SHORT
                                        ).show()
                                        refreshDialogWith(updated)
                                    }
                                } catch (e: Exception) {
                                    runOnUiThread { Toast.makeText(this, "设置失败：${e.message}", Toast.LENGTH_LONG).show() }
                                }
                            }
                        },
                        lpChip
                    )
                }
                card.addView(toggleRow)

                // Row 2: Share toggle + Share manager + Delete / Leave
                val actRow = LinearLayout(this).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER_VERTICAL
                }
                if (lib.isOwner) {
                    actRow.addView(
                        makeMiniBtn(
                            if (lib.shareable) "🔓 允许分享" else "🔒 禁止分享",
                            if (lib.shareable) "#1E40AF" else "#475569"
                        ) {
                            ioExecutor.execute {
                                try {
                                    val updated = ApiClient.updateLibrary(url, tok, lib.id, shareable = !lib.shareable)
                                    runOnUiThread {
                                        Toast.makeText(
                                            this,
                                            if (!lib.shareable) "已开启「${lib.name}」允许分享" else "已关闭「${lib.name}」分享权限",
                                            Toast.LENGTH_SHORT
                                        ).show()
                                        refreshDialogWith(updated)
                                    }
                                } catch (e: Exception) {
                                    runOnUiThread { Toast.makeText(this, "设置失败：${e.message}", Toast.LENGTH_LONG).show() }
                                }
                            }
                        },
                        lpChip
                    )
                    if (lib.shareable) {
                        actRow.addView(makeMiniBtn("🔗 分享给账号", "#7C3AED") { showSharePopup(lib) }, lpChip)
                    }
                }

                if (lib.kind == "custom" || !lib.isOwner) {
                    val delLabel = if (lib.isOwner) "🗑 删除" else "退出共享"
                    actRow.addView(makeMiniBtn(delLabel, "#DC2626") {
                        val msg = if (lib.isOwner) {
                            "确定永久删除仓库「${lib.name}」吗？\n其中 ${lib.itemCount} 个已上传的原文件将被彻底清除且不可恢复！"
                        } else {
                            "确定从列表中移除共享仓库「${lib.name}」吗？（不会删除对方的原图）"
                        }
                        AlertDialog.Builder(this)
                            .setTitle(if (lib.isOwner) "⚠️ 确认删除图片仓库" else "退出共享仓库")
                            .setMessage(msg)
                            .setNegativeButton("取消", null)
                            .setPositiveButton("确定") { _, _ ->
                                ioExecutor.execute {
                                    try {
                                        val updated = ApiClient.deleteOrLeaveLibrary(url, tok, lib.id)
                                        runOnUiThread {
                                            Toast.makeText(this, if (lib.isOwner) "已删除仓库「${lib.name}」" else "已退出共享", Toast.LENGTH_SHORT).show()
                                            refreshDialogWith(updated)
                                        }
                                    } catch (e: Exception) {
                                        runOnUiThread { Toast.makeText(this, "操作失败：${e.message}", Toast.LENGTH_LONG).show() }
                                    }
                                }
                            }
                            .show()
                    }, lpChip)
                }

                if (actRow.childCount > 0) {
                    card.addView(actRow)
                }
                listContainer.addView(card, LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT
                ).apply { bottomMargin = dp(8) })
            }
        }

        val addBtn = Button(this).apply {
            text = "➕ 新建独立图片仓库"
            textSize = 13.5f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            background = clickableBg(Color.parseColor("#0284C7"), Color.parseColor("#0369A1"), Color.parseColor("#38BDF8"), 10)
            setOnClickListener { showCreateLibPopup() }
        }
        rootBox.addView(addBtn, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            dp(42)
        ).apply { bottomMargin = dp(10) })

        val sv = ScrollView(this).apply { addView(listContainer) }
        rootBox.addView(sv, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            dp(340)
        ))

        renderLibsRef = ::renderLibs
        renderLibs(initialLibs)
        AlertDialog.Builder(this)
            .setTitle("🗂️ 图片仓库管理")
            .setView(rootBox)
            .setPositiveButton("完成", null)
            .show()
    }

    private fun openTrashDialog() {
        if (!Prefs.isConfigured(this)) {
            Toast.makeText(this, "请先登录邮箱账号", Toast.LENGTH_SHORT).show()
            return
        }
        val url = Prefs.getServerUrl(this)
        val tok = Prefs.getApiToken(this)
        val loading = AlertDialog.Builder(this)
            .setTitle("🗑️ 正在加载回收站...")
            .setCancelable(false)
            .show()
        ioExecutor.execute {
            try {
                val res = ApiClient.fetchTrash(url, tok)
                runOnUiThread {
                    loading.dismiss()
                    showTrashListDialog(url, tok, res)
                }
            } catch (e: Exception) {
                runOnUiThread {
                    loading.dismiss()
                    Toast.makeText(this, "加载回收站失败：${e.message}", Toast.LENGTH_LONG).show()
                }
            }
        }
    }

    private fun showTrashListDialog(url: String, tok: String, initialData: TrashListResponse) {
        val rootBox = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(14), dp(10), dp(14), dp(6))
        }

        val infoTv = TextView(this).apply {
            textSize = 12f
            setTextColor(Color.parseColor("#64748B"))
            setPadding(0, 0, 0, dp(8))
        }
        rootBox.addView(infoTv)

        val topActions = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            setPadding(0, 0, 0, dp(8))
        }
        rootBox.addView(topActions)

        val listBox = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        val scroll = ScrollView(this).apply { addView(listBox) }
        rootBox.addView(scroll, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            dp(360)
        ))

        var renderTrashRef: ((TrashListResponse) -> Unit)? = null

        fun reloadTrashFromServer() {
            ioExecutor.execute {
                try {
                    val fresh = ApiClient.fetchTrash(url, tok)
                    runOnUiThread {
                        renderTrashRef?.invoke(fresh)
                        refreshAccountProfileAsync()
                        galleryController.refreshLibraries(silent = true)
                    }
                } catch (e: Exception) {
                    runOnUiThread { Toast.makeText(this, "刷新失败：${e.message}", Toast.LENGTH_SHORT).show() }
                }
            }
        }

        fun makeTrashMiniBtn(label: String, bgHex: String, onClick: () -> Unit): TextView {
            return TextView(this).apply {
                text = label
                textSize = 11.5f
                setTextColor(Color.WHITE)
                setTypeface(typeface, android.graphics.Typeface.BOLD)
                setPadding(dp(10), dp(6), dp(10), dp(6))
                background = clickableBg(Color.parseColor(bgHex), Color.parseColor("#1E293B"), 0, 7)
                setOnClickListener { onClick() }
            }
        }

        fun formatTrashSize(bytes: Long): String {
            if (bytes <= 0L) return ""
            return when {
                bytes >= 1024L * 1024L -> String.format(Locale.US, "%.1fMB", bytes / 1048576.0)
                bytes >= 1024L -> "${bytes / 1024L}KB"
                else -> "${bytes}B"
            }
        }

        fun renderTrash(data: TrashListResponse) {
            val totalSizeStr = if (data.totalBytes > 0L) " · 占 ${formatTrashSize(data.totalBytes)}" else ""
            infoTv.text = "已删除的图片/动图/视频保留 ${data.retentionDays} 天，到期自动清理释放空间（当前 ${data.total} 项$totalSizeStr）。"
            topActions.removeAllViews()
            listBox.removeAllViews()

            if (data.items.isEmpty()) {
                listBox.addView(TextView(this).apply {
                    text = "✨ 回收站是空的\n\n在悬浮球大图预览或多选底部栏点击「🗑 删除」，文件会先进入这里保留 ${data.retentionDays} 天，随时可恢复。"
                    textSize = 13f
                    setTextColor(Color.parseColor("#64748B"))
                    setPadding(dp(8), dp(24), dp(8), dp(24))
                    gravity = Gravity.CENTER
                })
                return
            }

            val restoreAllBtn = makeTrashMiniBtn("↩️ 全部恢复 (${data.items.size})", "#059669") {
                ioExecutor.execute {
                    try {
                        val n = ApiClient.restoreAllTrash(url, tok)
                        ApiClient.clearMemoryCache()
                        runOnUiThread {
                            Toast.makeText(this, "✅ 已恢复 $n 项到原仓库", Toast.LENGTH_SHORT).show()
                            reloadTrashFromServer()
                        }
                    } catch (e: Exception) {
                        runOnUiThread { Toast.makeText(this, "恢复失败：${e.message}", Toast.LENGTH_LONG).show() }
                    }
                }
            }
            val emptyBtn = makeTrashMiniBtn("🧹 清空回收站", "#B91C1C") {
                AlertDialog.Builder(this)
                    .setTitle("⚠️ 确认清空回收站")
                    .setMessage("将立即彻底清理回收站内全部 ${data.items.size} 项文件并释放空间，彻底清理后无法再恢复。")
                    .setNegativeButton("取消", null)
                    .setPositiveButton("确认清空") { _, _ ->
                        ioExecutor.execute {
                            try {
                                val n = ApiClient.emptyTrash(url, tok)
                                runOnUiThread {
                                    Toast.makeText(this, "✅ 已彻底清理 $n 项", Toast.LENGTH_SHORT).show()
                                    reloadTrashFromServer()
                                }
                            } catch (e: Exception) {
                                runOnUiThread { Toast.makeText(this, "清空失败：${e.message}", Toast.LENGTH_LONG).show() }
                            }
                        }
                    }
                    .show()
            }
            topActions.addView(restoreAllBtn, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { rightMargin = dp(8) })
            topActions.addView(emptyBtn)

            for (item in data.items) {
                val card = LinearLayout(this).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER_VERTICAL
                    background = roundedBg(Color.parseColor("#1E293B"), Color.parseColor("#334155"), 10)
                    setPadding(dp(8), dp(8), dp(10), dp(8))
                }

                val thumbView = ImageView(this).apply {
                    scaleType = ImageView.ScaleType.CENTER_CROP
                    background = roundedBg(Color.parseColor("#0F172A"), Color.parseColor("#334155"), 8)
                }
                card.addView(thumbView, LinearLayout.LayoutParams(dp(58), dp(58)).apply { rightMargin = dp(10) })
                if (item.thumbUrl.isNotBlank()) {
                    val key = "tr_${item.trashId}"
                    val cached = ApiClient.getCachedBitmap(key)
                    if (cached != null) {
                        thumbView.setImageBitmap(cached)
                    } else {
                        thumbExecutor.execute {
                            val bmp = ApiClient.loadBitmap(this, url, tok, item.thumbUrl, key, "trash_thumbs")
                            if (bmp != null) {
                                runOnUiThread { thumbView.setImageBitmap(bmp) }
                            }
                        }
                    }
                }

                val rightCol = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
                val titleLabel = item.origName.ifBlank { item.summary.ifBlank { item.itemId } }
                val kindTag = when (item.mediaKind) {
                    "gif" -> "[GIF] "
                    "video" -> "[视频] "
                    else -> ""
                }
                rightCol.addView(TextView(this).apply {
                    text = "$kindTag$titleLabel"
                    textSize = 12.5f
                    setTextColor(Color.WHITE)
                    setTypeface(typeface, android.graphics.Typeface.BOLD)
                    maxLines = 1
                })
                val szStr = formatTrashSize(item.sizeBytes).let { if (it.isNotBlank()) " · $it" else "" }
                rightCol.addView(TextView(this).apply {
                    text = "原库：${item.libraryName}$szStr · ⏳ 剩余 ${item.daysLeft} 天"
                    textSize = 11f
                    setTextColor(Color.parseColor("#FCD34D"))
                    setPadding(0, dp(2), 0, dp(6))
                })

                val btnRow = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
                btnRow.addView(
                    makeTrashMiniBtn("↩️ 恢复", "#059669") {
                        ioExecutor.execute {
                            try {
                                val targetName = ApiClient.restoreTrashItem(url, tok, item.trashId)
                                ApiClient.clearMemoryCache()
                                runOnUiThread {
                                    Toast.makeText(this, "✅ 已恢复到「$targetName」", Toast.LENGTH_SHORT).show()
                                    reloadTrashFromServer()
                                }
                            } catch (e: Exception) {
                                runOnUiThread { Toast.makeText(this, "恢复失败：${e.message}", Toast.LENGTH_LONG).show() }
                            }
                        }
                    },
                    LinearLayout.LayoutParams(
                        LinearLayout.LayoutParams.WRAP_CONTENT,
                        LinearLayout.LayoutParams.WRAP_CONTENT
                    ).apply { rightMargin = dp(8) }
                )
                btnRow.addView(
                    makeTrashMiniBtn("✖ 彻底删除", "#991B1B") {
                        AlertDialog.Builder(this)
                            .setTitle("⚠️ 确认彻底删除")
                            .setMessage("立即彻底清理「$titleLabel」？清理后无法再恢复。")
                            .setNegativeButton("取消", null)
                            .setPositiveButton("彻底删除") { _, _ ->
                                ioExecutor.execute {
                                    try {
                                        ApiClient.permanentlyDeleteTrashItem(url, tok, item.trashId)
                                        runOnUiThread {
                                            Toast.makeText(this, "✅ 已彻底删除", Toast.LENGTH_SHORT).show()
                                            reloadTrashFromServer()
                                        }
                                    } catch (e: Exception) {
                                        runOnUiThread { Toast.makeText(this, "删除失败：${e.message}", Toast.LENGTH_LONG).show() }
                                    }
                                }
                            }
                            .show()
                    }
                )
                rightCol.addView(btnRow)

                card.addView(rightCol, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
                listBox.addView(card, LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT
                ).apply { bottomMargin = dp(8) })
            }
        }

        renderTrashRef = ::renderTrash
        renderTrash(initialData)

        AlertDialog.Builder(this)
            .setTitle("🗑️ 回收站（保留 30 天）")
            .setView(rootBox)
            .setPositiveButton("关闭", null)
            .show()
    }

    private fun renderSyncProgress(prog: SyncProgress) {
        syncStatusText.visibility = View.VISIBLE
        syncStatusText.text = prog.message
        syncStatusText.setTextColor(
            when {
                prog.running -> Color.parseColor("#38BDF8")
                prog.message.startsWith("❌") || prog.message.startsWith("⚠️") -> Color.parseColor("#FBBF24")
                else -> Color.parseColor("#6EE7B7")
            }
        )
    }

    private fun openLocalSyncDialog() {
        if (!Prefs.isConfigured(this)) {
            Toast.makeText(this, "请先登录你的邮箱图库账号", Toast.LENGTH_SHORT).show()
            return
        }
        if (!LocalSyncManager.hasMediaPermissions(this)) {
            Toast.makeText(this, "请允许读取手机照片和视频，以便勾选要同步的文件夹", Toast.LENGTH_LONG).show()
            ActivityCompat.requestPermissions(this, LocalSyncManager.requiredMediaPermissions(), 2002)
            return
        }

        val loadingDlg = AlertDialog.Builder(this)
            .setTitle("📤 正在扫描手机相册目录...")
            .setMessage("仅列出本地文件夹与张数，不会上传任何未勾选目录。")
            .setCancelable(false)
            .show()

        ioExecutor.execute {
            val folders = LocalSyncManager.scanLocalFolders(this)
            runOnUiThread {
                loadingDlg.dismiss()
                showFolderWhitelistDialog(folders)
            }
        }
    }

    private fun showFolderWhitelistDialog(folders: List<LocalFolderSummary>) {
        val draftFolders = LinkedHashSet(Prefs.getSyncFolders(this))
        val rootBox = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(18), dp(10), dp(18), dp(4))
        }

        val autoCb = CheckBox(this).apply {
            text = "新增本地图 / GIF / 视频自动无损上传"
            isChecked = Prefs.isAutoSyncEnabled(this@MainActivity)
            textSize = 13.5f
        }
        val wifiCb = CheckBox(this).apply {
            text = "仅在 Wi-Fi 下自动上传（推荐，省流量）"
            isChecked = Prefs.isWifiOnlySync(this@MainActivity)
            textSize = 13f
        }
        val uploadTargetName = currentProfile?.uploadLibraryName?.ifBlank { "未勾选（请在图库页勾选）" } ?: "当前上传目标"
        val noteTv = TextView(this).apply {
            text = "当前上传目标图库：「$uploadTargetName」（可在底部「图库」页任意图库的 ⚙ 设置中多选，历史库与新图库平权）。默认 100% 原文件无损上传（支持全格式图片、GIF、视频，单文件 ≤ 100MB）。勾选要同步的本地文件夹："
            textSize = 12f
            setTextColor(Color.parseColor("#64748B"))
            setPadding(0, dp(6), 0, dp(8))
        }
        rootBox.addView(autoCb)
        rootBox.addView(wifiCb)
        rootBox.addView(noteTv)

        val listBox = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        if (folders.isEmpty()) {
            listBox.addView(TextView(this).apply {
                text = "未扫描到可同步的本地相册文件夹（请确认已授予照片/视频全部访问权限）"
                textSize = 13f
                setPadding(dp(4), dp(10), dp(4), dp(10))
            })
        } else {
            for (f in folders) {
                val mb = String.format(Locale.US, "%.1fMB", f.totalBytes / 1048576.0)
                val cb = CheckBox(this).apply {
                    text = "${f.name}（${f.badgeText()} · $mb）"
                    isChecked = draftFolders.contains(f.name)
                    textSize = 13f
                    setOnCheckedChangeListener { _, checked ->
                        if (checked) draftFolders.add(f.name) else draftFolders.remove(f.name)
                    }
                }
                listBox.addView(cb)
            }
        }
        val sv = ScrollView(this).apply {
            addView(listBox)
        }
        rootBox.addView(sv, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            dp(260)
        ))

        AlertDialog.Builder(this)
            .setTitle("📤 本地相册无损同步设置")
            .setView(rootBox)
            .setNegativeButton("取消", null)
            .setNeutralButton("仅保存设置") { _, _ ->
                Prefs.setSyncFolders(this, draftFolders)
                Prefs.setAutoSyncEnabled(this, autoCb.isChecked)
                Prefs.setWifiOnlySync(this, wifiCb.isChecked)
                renderSyncButtonUi()
                Toast.makeText(this, "已保存同步设置（已选 ${draftFolders.size} 个目录）", Toast.LENGTH_SHORT).show()
            }
            .setPositiveButton("保存并立即无损同步") { _, _ ->
                Prefs.setSyncFolders(this, draftFolders)
                Prefs.setAutoSyncEnabled(this, autoCb.isChecked)
                Prefs.setWifiOnlySync(this, wifiCb.isChecked)
                renderSyncButtonUi()
                if (draftFolders.isEmpty()) {
                    Toast.makeText(this, "请至少勾选 1 个本地文件夹再同步", Toast.LENGTH_SHORT).show()
                } else {
                    LocalSyncManager.triggerSyncNow(this, ignoreWifiGuard = true)
                    Toast.makeText(this, "已开始后台 100% 原文件无损同步...", Toast.LENGTH_SHORT).show()
                }
            }
            .show()
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        refreshPermissionBadges()
        if (requestCode == 2002 && LocalSyncManager.hasMediaPermissions(this)) {
            openLocalSyncDialog()
        }
    }

    private fun hasMicPermission(): Boolean {
        return ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
    }

    private fun isXiaomiDevice(): Boolean {
        val m = "${Build.MANUFACTURER} ${Build.BRAND}".lowercase(Locale.US)
        return m.contains("xiaomi") || m.contains("redmi") || m.contains("poco")
    }

    private fun isMiuiOpAllowed(opCode: Int): Boolean {
        return try {
            val ops = getSystemService(Context.APP_OPS_SERVICE) as AppOpsManager
            val method = ops.javaClass.getMethod(
                "checkOpNoThrow",
                Int::class.javaPrimitiveType,
                Int::class.javaPrimitiveType,
                String::class.java
            )
            val result = method.invoke(ops, opCode, Process.myUid(), packageName) as Int
            result == AppOpsManager.MODE_ALLOWED
        } catch (_: Exception) {
            true
        }
    }

    private fun isMiuiBgStartAllowed(): Boolean = isMiuiOpAllowed(10021)

    private fun isMiuiAutostartAllowed(): Boolean = !isXiaomiDevice() || isMiuiOpAllowed(10008)

    private fun isIgnoringBatteryOptimizations(): Boolean {
        return try {
            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
            pm.isIgnoringBatteryOptimizations(packageName)
        } catch (_: Exception) {
            true
        }
    }

    private fun openKeepAliveSettings() {
        if (!isIgnoringBatteryOptimizations()) {
            Toast.makeText(this, "请点「允许」加入电池无限制白名单，防止息屏后无障碍掉线", Toast.LENGTH_LONG).show()
            try {
                startActivity(
                    Intent(
                        Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                        Uri.parse("package:$packageName")
                    )
                )
                return
            } catch (_: Exception) {
            }
        }
        if (isXiaomiDevice() && !isMiuiAutostartAllowed()) {
            Toast.makeText(this, "请打开「取宝宝找图助手」的自启动开关，防止小米省电策略杀掉无障碍", Toast.LENGTH_LONG).show()
            try {
                startActivity(
                    Intent().apply {
                        setClassName(
                            "com.miui.securitycenter",
                            "com.miui.permcenter.autostart.AutoStartManagementActivity"
                        )
                    }
                )
                return
            } catch (_: Exception) {
            }
        }
        startActivity(
            Intent(
                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.parse("package:$packageName")
            )
        )
    }

    private fun openMiuiPermissionSettings() {
        Toast.makeText(
            this,
            "请在权限列表中把「后台弹出界面」设为“始终允许”，开完后蓝色“转发微信”即可直跳微信选人页",
            Toast.LENGTH_LONG
        ).show()
        try {
            val miuiIntent = Intent("miui.intent.action.APP_PERM_EDITOR").apply {
                setClassName(
                    "com.miui.securitycenter",
                    "com.miui.permcenter.permissions.PermissionsEditorActivity"
                )
                putExtra("extra_pkgname", packageName)
            }
            startActivity(miuiIntent)
        } catch (_: Exception) {
            startActivity(
                Intent(
                    Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                    Uri.parse("package:$packageName")
                )
            )
        }
    }

    private fun refreshPermissionBadges() {
        val hasOverlay = Settings.canDrawOverlays(this)
        val hasMic = hasMicPermission()

        overlayBtn.text = if (hasOverlay) "✅ 1. 悬浮窗权限已开启" else "⚠️ 1. 点此开启「悬浮窗」权限（必需）"
        overlayBtn.background = clickableBg(
            if (hasOverlay) Color.parseColor("#064E3B") else Color.parseColor("#92400E"),
            if (hasOverlay) Color.parseColor("#047857") else Color.parseColor("#B45309"),
            if (hasOverlay) Color.parseColor("#10B981") else Color.parseColor("#F59E0B"),
            10
        )

        micBtn.text = if (hasMic) "✅ 2. 语音麦克风与通知权限已开启" else "🎤 2. 点此开启「语音说话」权限（推荐）"
        micBtn.background = clickableBg(
            if (hasMic) Color.parseColor("#064E3B") else Color.parseColor("#1E293B"),
            if (hasMic) Color.parseColor("#047857") else Color.parseColor("#334155"),
            if (hasMic) Color.parseColor("#10B981") else Color.parseColor("#64748B"),
            10
        )

        val watcherConnected = WeChatInputWatcherService.isConnected
        val watcherEnabled = WeChatInputWatcherService.isEnabledInSettings(this)
        watcherBtn.text = when {
            watcherConnected -> {
                val recentNote = if (WeChatInputWatcherService.lastInputTimeMs > 0L) {
                    val sec = ((System.currentTimeMillis() - WeChatInputWatcherService.lastInputTimeMs) / 1000L).coerceAtLeast(0L)
                    "（已连通 · ${sec}秒前感应）"
                } else "（已连通运行中）"
                "✅ 3. 微信边打字边出图$recentNote"
            }
            watcherEnabled -> "⚠️ 3. 微信感应已断开 · 点此重开即恢复"
            else -> "✨ 3. 点此开启「微信边打字边出图」（推荐）"
        }
        watcherBtn.background = clickableBg(
            when {
                watcherConnected -> Color.parseColor("#064E3B")
                watcherEnabled -> Color.parseColor("#92400E")
                else -> Color.parseColor("#1E3A5F")
            },
            when {
                watcherConnected -> Color.parseColor("#047857")
                watcherEnabled -> Color.parseColor("#B45309")
                else -> Color.parseColor("#1D4ED8")
            },
            when {
                watcherConnected -> Color.parseColor("#10B981")
                watcherEnabled -> Color.parseColor("#F59E0B")
                else -> Color.parseColor("#38BDF8")
            },
            10
        )

        if (isXiaomiDevice()) {
            bgPopupBtn.visibility = android.view.View.VISIBLE
            val hasBgPopup = isMiuiBgStartAllowed()
            bgPopupBtn.text = if (hasBgPopup) "✅ 4. 小米「后台弹出界面」已开启（转发直达）" else "⚠️ 4. 开启小米「后台弹出界面」（转发微信必需）"
            bgPopupBtn.background = clickableBg(
                if (hasBgPopup) Color.parseColor("#064E3B") else Color.parseColor("#92400E"),
                if (hasBgPopup) Color.parseColor("#047857") else Color.parseColor("#B45309"),
                if (hasBgPopup) Color.parseColor("#10B981") else Color.parseColor("#F59E0B"),
                10
            )
        } else {
            bgPopupBtn.visibility = android.view.View.GONE
        }

        val batteryOk = isIgnoringBatteryOptimizations()
        val autostartOk = isMiuiAutostartAllowed()
        val keepAliveOk = batteryOk && autostartOk
        keepAliveBtn.text = when {
            keepAliveOk -> "✅ 5. 防杀无障碍保活已开启（省电无限制）"
            !batteryOk -> "🛡️ 5. 开启「省电无限制」（防无障碍掉线 · 推荐）"
            else -> "🛡️ 5. 开启小米「允许自启动」（防无障碍掉线 · 推荐）"
        }
        keepAliveBtn.background = clickableBg(
            if (keepAliveOk) Color.parseColor("#064E3B") else Color.parseColor("#1E3A5F"),
            if (keepAliveOk) Color.parseColor("#047857") else Color.parseColor("#1D4ED8"),
            if (keepAliveOk) Color.parseColor("#10B981") else Color.parseColor("#38BDF8"),
            10
        )

        val running = FloatingSearchService.isRunning
        toggleServiceBtn.text = if (running) "🛑 关闭微信贴边悬浮搜图球" else "🚀 开启微信贴边悬浮搜图球"
        toggleServiceBtn.setTextColor(if (running) Color.WHITE else Color.parseColor("#052E16"))
        toggleServiceBtn.background = clickableBg(
            if (running) Color.parseColor("#DC2626") else Color.parseColor("#10B981"),
            if (running) Color.parseColor("#B91C1C") else Color.parseColor("#059669"),
            0,
            12
        )
    }

    private fun toggleFloatingService() {
        if (FloatingSearchService.isRunning) {
            stopService(Intent(this, FloatingSearchService::class.java))
            toggleServiceBtn.postDelayed({ refreshPermissionBadges() }, 250)
            return
        }
        val url = urlInput.text.toString().trim().trimEnd('/')
        val tok = tokenInput.text.toString().trim()
        if (url.startsWith("http") && tok.length >= 8) {
            Prefs.setServerUrl(this, url)
            Prefs.setApiToken(this, tok)
        }
        if (!Prefs.isConfigured(this)) {
            Toast.makeText(this, "请先填写图库服务地址和访问口令", Toast.LENGTH_SHORT).show()
            return
        }
        if (!Settings.canDrawOverlays(this)) {
            Toast.makeText(this, "请先开启“悬浮窗”权限", Toast.LENGTH_SHORT).show()
            startActivity(Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:$packageName")))
            return
        }
        val intent = Intent(this, FloatingSearchService::class.java)
        ContextCompat.startForegroundService(this, intent)
        Toast.makeText(this, "悬浮搜图球已启动！切到微信试试吧", Toast.LENGTH_SHORT).show()
        toggleServiceBtn.postDelayed({ refreshPermissionBadges() }, 300)
    }

    private fun checkForUpdates(silent: Boolean) {
        if (isUpdating) return
        val url = Prefs.getServerUrl(this)
        val tok = Prefs.getApiToken(this)
        if (!url.startsWith("http") || tok.length < 8) {
            if (!silent) Toast.makeText(this, "请先保存服务地址和访问口令", Toast.LENGTH_SHORT).show()
            return
        }
        if (!silent) {
            checkUpdateBtn.text = "正在检查更新..."
        }
        val curCode = AppUpdater.getCurrentVersionCode(this)
        val curName = AppUpdater.getCurrentVersionName(this)

        ioExecutor.execute {
            try {
                val info = AppUpdater.checkLatest(url, tok)
                runOnUiThread {
                    if (info.available && info.versionCode > curCode) {
                        pendingUpdateInfo = info
                        val sizeMb = if (info.sizeBytes > 0) String.format(Locale.US, "%.1fMB", info.sizeBytes / 1048576.0) else ""
                        val noteLine = if (info.notes.isNotBlank()) "\n${info.notes.take(48)}" else ""
                        updateBannerBtn.text = "🆕 发现新版本 v${info.versionName} $sizeMb · 点此一键极速更新$noteLine"
                        updateBannerBtn.visibility = android.view.View.VISIBLE
                        checkUpdateBtn.text = "⬇️ 立即更新到 v${info.versionName}（当前 v$curName）"
                        if (!silent) {
                            startDownloadAndInstall(info)
                        }
                    } else {
                        updateBannerBtn.visibility = android.view.View.GONE
                        checkUpdateBtn.text = "✅ 已是最新版本（v$curName）· 点此重新检查"
                        if (!silent) {
                            Toast.makeText(this, "当前 v$curName 已经是最新版本", Toast.LENGTH_SHORT).show()
                        }
                    }
                }
            } catch (e: Exception) {
                runOnUiThread {
                    checkUpdateBtn.text = "🔄 检查应用内自动更新（当前 v$curName）"
                    if (!silent) {
                        Toast.makeText(this, "检查更新失败：${e.message}", Toast.LENGTH_SHORT).show()
                    }
                }
            }
        }
    }

    private fun startDownloadAndInstall(info: AppUpdateInfo) {
        if (isUpdating) return
        if (!AppUpdater.canInstallApks(this)) {
            resumeUpdateAfterInstallPerm = true
            Toast.makeText(this, "请开启“允许来自此来源的应用”，开启后返回会自动开始更新", Toast.LENGTH_LONG).show()
            AppUpdater.openInstallPermissionSettings(this)
            return
        }
        val url = Prefs.getServerUrl(this)
        val tok = Prefs.getApiToken(this)
        isUpdating = true
        updateBannerBtn.isEnabled = false
        checkUpdateBtn.isEnabled = false
        updateBannerBtn.text = "⬇️ 正在高速下载 v${info.versionName} (0%)..."

        ioExecutor.execute {
            try {
                val apkFile = AppUpdater.downloadAndVerify(this, url, tok, info) { pct ->
                    runOnUiThread {
                        updateBannerBtn.text = "⬇️ 正在高速下载 v${info.versionName} ($pct%)..."
                        checkUpdateBtn.text = "⬇️ 下载进度 $pct%..."
                    }
                }
                runOnUiThread {
                    isUpdating = false
                    updateBannerBtn.isEnabled = true
                    checkUpdateBtn.isEnabled = true
                    updateBannerBtn.text = "✅ 下载并校验通过 · 点此安装 v${info.versionName}"
                    checkUpdateBtn.text = "🔄 检查应用内自动更新（当前 v${AppUpdater.getCurrentVersionName(this)}）"
                    AppUpdater.launchSystemInstaller(this, apkFile)
                }
            } catch (e: Exception) {
                runOnUiThread {
                    isUpdating = false
                    updateBannerBtn.isEnabled = true
                    checkUpdateBtn.isEnabled = true
                    updateBannerBtn.text = "❌ 更新失败，点此重试：${e.message?.take(30)}"
                    checkUpdateBtn.text = "🔄 重新检查更新"
                    Toast.makeText(this, "下载更新失败：${e.message}", Toast.LENGTH_LONG).show()
                }
            }
        }
    }

    override fun onDestroy() {
        super.onDestroy()
        if (::galleryController.isInitialized) {
            galleryController.destroy()
        }
        ioExecutor.shutdownNow()
        thumbExecutor.shutdownNow()
    }
}
