package com.qubaobao.picturemanager

import android.Manifest
import android.app.AppOpsManager
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.StateListDrawable
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.os.Process
import android.provider.MediaStore
import android.provider.Settings
import android.text.InputType
import android.text.TextUtils
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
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
import androidx.activity.OnBackPressedCallback
import androidx.activity.result.IntentSenderRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.appcompat.app.AlertDialog
import androidx.appcompat.app.AppCompatActivity
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import org.json.JSONObject
import java.net.URI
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
    private lateinit var aiProfilesListBox: LinearLayout
    private lateinit var aiActiveBadgeTv: TextView
    private lateinit var imageHostProfilesListBox: LinearLayout
    private lateinit var localSyncBtn: TextView
    private lateinit var trashBtn: TextView
    private lateinit var settingsSyncProgressCard: SyncProgressCardView
    private lateinit var homeSyncProgressCard: SyncProgressCardView
    private data class PermRowHolder(
        val row: LinearLayout,
        val badge: TextView,
        val title: TextView,
        val sub: TextView,
        val divider: View? = null,
    )

    private lateinit var rootShell: FrameLayout
    private lateinit var serverConfigBox: LinearLayout
    private lateinit var toggleServerCfgBtn: TextView
    private lateinit var overlayRow: PermRowHolder
    private lateinit var micRow: PermRowHolder
    private lateinit var watcherRow: PermRowHolder
    private lateinit var bgPopupRow: PermRowHolder
    private lateinit var keepAliveRow: PermRowHolder
    private lateinit var toggleServiceBtn: TextView
    private lateinit var updateBannerBtn: TextView
    private lateinit var checkUpdateBtn: TextView
    private lateinit var homeTabView: ScrollView
    private lateinit var galleryController: GalleryTabController
    private lateinit var settingsTabView: ScrollView
    private lateinit var bottomDockWrap: LinearLayout
    private lateinit var bottomNavBar: LinearLayout
    private var bottomDockHidden: Boolean = false
    private var bottomDockMeasuredH: Int = 0
    private val navTabViews = mutableListOf<Triple<LinearLayout, View, Pair<TextView, TextView>>>()
    private var currentTabIndex: Int = 0
    private var currentProfile: UserProfile? = null
    private var pendingUpdateInfo: AppUpdateInfo? = null
    private var isUpdating: Boolean = false
    private var resumeUpdateAfterInstallPerm: Boolean = false
    private var activeSyncDialogHandle: SyncCenterDialog.Handle? = null
    private var pendingTrashDoneCallback: (() -> Unit)? = null

    private val trashRequestLauncher = registerForActivityResult(
        ActivityResultContracts.StartIntentSenderForResult()
    ) { res ->
        val cb = pendingTrashDoneCallback
        pendingTrashDoneCallback = null
        if (res.resultCode == RESULT_OK) {
            Toast.makeText(this, "✅ 已将选中照片移入系统相册回收站", Toast.LENGTH_SHORT).show()
            cb?.invoke()
            activeSyncDialogHandle?.refreshCleanupUi?.invoke()
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.statusBarColor = UiKit.Colors.BG_CANVAS
        window.navigationBarColor = Color.parseColor("#14161D")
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
        if (::aiProfilesListBox.isInitialized) {
            renderAiProfilesUi()
        }
        if (::imageHostProfilesListBox.isInitialized) {
            renderImageHostProfilesUi()
        }
        activeSyncDialogHandle?.refreshCleanupUi?.invoke()
        if (Prefs.isConfigured(this)) {
            refreshAccountProfileAsync()
        }
        LocalSyncManager.progressListener = { prog ->
            renderSyncProgress(prog)
            if (!prog.running && prog.uploadedCount > 0) {
                refreshAccountProfileAsync()
            }
        }
        suppressUnexpectedKeyboard()
        window.decorView.postDelayed({
            if (::galleryController.isInitialized && galleryController.isViewerVisible()) {
                suppressUnexpectedKeyboard()
            }
        }, 80L)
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

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus && ::galleryController.isInitialized && galleryController.isViewerVisible()) {
            suppressUnexpectedKeyboard()
        }
    }

    override fun onPause() {
        LocalSyncManager.progressListener = null
        if (::galleryController.isInitialized) {
            galleryController.pauseActiveVideo()
        }
        super.onPause()
    }

    private fun suppressUnexpectedKeyboard() {
        val inViewer = ::galleryController.isInitialized && galleryController.isViewerVisible()
        val cur = currentFocus
        if (inViewer || cur !is EditText) {
            if (::galleryController.isInitialized) {
                galleryController.clearSearchFocusAndHideKeyboard()
            }
            if (cur is EditText) cur.clearFocus()
            if (::rootShell.isInitialized && !inViewer) {
                rootShell.requestFocus()
            }
            val imm = getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager
            imm?.hideSoftInputFromWindow(window.decorView.windowToken, 0)
        }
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

    private fun createPermRow(onClick: () -> Unit): PermRowHolder {
        val row = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(2), dp(11), dp(2), dp(11))
            UiKit.attachSpringPress(this, 0.985f, 0.92f)
            setOnClickListener {
                UiKit.hapticTick(this)
                onClick()
            }
        }
        val badge = TextView(this).apply {
            textSize = 13f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            gravity = Gravity.CENTER
        }
        val textCol = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        val titleTv = TextView(this).apply {
            textSize = 14.5f
            setTextColor(UiKit.Colors.TEXT_PRIMARY)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        val subTv = TextView(this).apply {
            textSize = 12f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
            setPadding(0, dp(2), 0, 0)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        textCol.addView(titleTv)
        textCol.addView(subTv)
        val chevron = TextView(this).apply {
            text = "›"
            textSize = 20f
            setTextColor(UiKit.Colors.TEXT_TERTIARY)
            setPadding(dp(8), 0, dp(2), 0)
        }
        row.addView(badge, LinearLayout.LayoutParams(dp(28), dp(28)).apply { rightMargin = dp(12) })
        row.addView(textCol, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        row.addView(chevron)
        return PermRowHolder(row, badge, titleTv, subTv)
    }

    private fun bindPermRow(
        holder: PermRowHolder,
        status: Int, // 1 = ok (green), 0 = warn (orange), -1 = optional/info (blue)
        title: String,
        subtitle: String,
    ) {
        holder.title.text = title
        holder.sub.text = subtitle
        val (symbol, bgColor, subColor) = when (status) {
            1 -> Triple("✓", UiKit.Colors.GREEN, UiKit.Colors.TEXT_SECONDARY)
            0 -> Triple("!", UiKit.Colors.ORANGE, UiKit.Colors.ORANGE)
            else -> Triple("•", UiKit.Colors.BLUE, UiKit.Colors.TEAL)
        }
        holder.badge.text = symbol
        holder.badge.background = UiKit.roundedBg(this, bgColor, 0, 14)
        holder.sub.setTextColor(subColor)
    }

    private fun buildUi() {
        val shell = FrameLayout(this).apply {
            setBackgroundColor(UiKit.Colors.BG_CANVAS)
            isFocusable = true
            isFocusableInTouchMode = true
            descendantFocusability = ViewGroup.FOCUS_BEFORE_DESCENDANTS
        }
        rootShell = shell

        val tabContainer = FrameLayout(this)

        // ==================== TAB 0: 🏠 首页（Apple Cupertino 极简风） ====================
        homeTabView = ScrollView(this).apply {
            setBackgroundColor(UiKit.Colors.BG_CANVAS)
            isVerticalScrollBarEnabled = false
        }
        val homeRoot = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(18), dp(22), dp(18), dp(88))
        }

        homeRoot.addView(TextView(this).apply {
            text = "取宝宝找图"
            textSize = 28f
            letterSpacing = -0.02f
            setTextColor(UiKit.Colors.TEXT_PRIMARY)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
        })
        homeRoot.addView(TextView(this).apply {
            text = "微信贴边悬浮搜图 · 手机相册图库 · 原图无损同步"
            textSize = 13f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
            setPadding(0, dp(4), 0, dp(18))
        })

        // Auto-Update Banner (hidden unless server has newer APK)
        updateBannerBtn = TextView(this).apply {
            visibility = View.GONE
            textSize = 13.5f
            gravity = Gravity.CENTER
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            background = UiKit.clickableBg(this@MainActivity, UiKit.Colors.GREEN, UiKit.Colors.GREEN_PRESSED, 0, 14)
            setPadding(dp(14), dp(12), dp(14), dp(12))
            UiKit.attachSpringPress(this, 0.97f)
            setOnClickListener {
                UiKit.hapticTick(this)
                val info = pendingUpdateInfo
                if (info != null) startDownloadAndInstall(info)
                else checkForUpdates(silent = false)
            }
        }
        homeRoot.addView(updateBannerBtn, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(12) })

        // Quick Gallery Summary Card (1-tap jump to 🖼️ 图库)
        val homeGalleryCard = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            background = UiKit.clickableBg(
                this@MainActivity,
                UiKit.Colors.SURFACE_CARD,
                UiKit.Colors.SURFACE_CARD_PRESSED,
                UiKit.Colors.STROKE_SUBTLE,
                16
            )
            setPadding(dp(16), dp(15), dp(14), dp(15))
            UiKit.attachSpringPress(this, 0.98f, 0.93f)
            setOnClickListener {
                UiKit.hapticTick(this)
                selectTab(1)
            }
        }
        val hgCol = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        homeGalleryCardTitle = TextView(this).apply {
            text = "🖼️ 我的云端图库"
            textSize = 15.5f
            setTextColor(UiKit.Colors.TEXT_PRIMARY)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
        }
        homeGalleryCardSub = TextView(this).apply {
            text = if (Prefs.isConfigured(this@MainActivity)) "正在同步图库与上传配置..." else "请先在底部「设置」登录邮箱账号"
            textSize = 12.5f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
            setPadding(0, dp(3), 0, 0)
        }
        hgCol.addView(homeGalleryCardTitle)
        hgCol.addView(homeGalleryCardSub)
        homeGalleryCard.addView(hgCol, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        homeGalleryCard.addView(TextView(this).apply {
            text = "进入 ›"
            textSize = 13.5f
            setTextColor(UiKit.Colors.BLUE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(8), dp(4), dp(2), dp(4))
        })
        homeRoot.addView(homeGalleryCard, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(14) })

        // Live Sync Progress Dashboard (auto-appears on Home when syncing!)
        homeSyncProgressCard = SyncProgressCardView(this)
        homeRoot.addView(homeSyncProgressCard, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(12) })

        // Cupertino Inset Grouped Permissions Card
        homeRoot.addView(UiKit.createSectionHeader(this, "微信悬浮搜图与权限状态"))
        val permCard = UiKit.createGroupedCard(this, padH = 14, padV = 4)

        overlayRow = createPermRow {
            startActivity(Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:$packageName")))
        }
        micRow = createPermRow { requestRuntimePermissions() }
        watcherRow = createPermRow {
            Toast.makeText(
                this@MainActivity,
                "请在列表找到「取宝宝找图 · 微信输入框只读感应」并开启；若开关变灰，请到应用详情右上角点“允许受限设置”",
                Toast.LENGTH_LONG
            ).show()
            startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
        }
        val bgDiv = UiKit.createHairlineDivider(this, insetStartDp = 42)
        bgPopupRow = createPermRow { openMiuiPermissionSettings() }.copy(divider = bgDiv)
        keepAliveRow = createPermRow { openKeepAliveSettings() }

        permCard.addView(overlayRow.row)
        permCard.addView(UiKit.createHairlineDivider(this, insetStartDp = 42))
        permCard.addView(micRow.row)
        permCard.addView(UiKit.createHairlineDivider(this, insetStartDp = 42))
        permCard.addView(watcherRow.row)
        permCard.addView(bgDiv)
        permCard.addView(bgPopupRow.row)
        permCard.addView(UiKit.createHairlineDivider(this, insetStartDp = 42))
        permCard.addView(keepAliveRow.row)
        homeRoot.addView(permCard, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(16) })

        toggleServiceBtn = TextView(this).apply {
            textSize = 15.5f
            gravity = Gravity.CENTER
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            UiKit.attachSpringPress(this, 0.97f, 0.90f)
            setOnClickListener {
                UiKit.hapticTick(this)
                toggleFloatingService()
            }
        }
        homeRoot.addView(toggleServiceBtn, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, dp(52)
        ))

        homeTabView.addView(homeRoot)

        // ==================== TAB 1: 🖼️ 图库（独立手机相册式图库页面） ====================
        galleryController = GalleryTabController(
            activity = this,
            onOpenTrash = { openTrashDialog() },
            onDataMutated = { refreshAccountProfileAsync() },
            onImmersiveChanged = { immersive ->
                setBottomDockHidden(immersive, animate = true)
            },
        )
        galleryController.rootView.visibility = View.GONE

        // ==================== TAB 2: ⚙️ 设置（Cupertino Inset Grouped Settings） ====================
        settingsTabView = ScrollView(this).apply {
            setBackgroundColor(UiKit.Colors.BG_CANVAS)
            isVerticalScrollBarEnabled = false
            visibility = View.GONE
        }
        val settingsRoot = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(18), dp(22), dp(18), dp(90))
        }
        settingsRoot.addView(TextView(this).apply {
            text = "设置"
            textSize = 28f
            letterSpacing = -0.02f
            setTextColor(UiKit.Colors.TEXT_PRIMARY)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(0, 0, 0, dp(14))
        })

        // Section 1: Account & Cloud Connection
        settingsRoot.addView(UiKit.createSectionHeader(this, "账号与云端连接"))
        val cfgCard = UiKit.createGroupedCard(this, padH = 16, padV = 14)
        val cfgHdr = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, 0, 0, dp(8))
        }
        cfgHdr.addView(TextView(this).apply {
            text = "独立图库账号"
            textSize = 15f
            setTextColor(UiKit.Colors.TEXT_PRIMARY)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
        }, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))

        toggleServerCfgBtn = TextView(this).apply {
            text = if (Prefs.isConfigured(this@MainActivity)) "服务器/口令 ▾" else "收起配置 ▴"
            textSize = 12f
            setTextColor(UiKit.Colors.BLUE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(10), dp(5), dp(10), dp(5))
            background = UiKit.clickableBg(this@MainActivity, UiKit.Colors.SURFACE_INSET, UiKit.Colors.SURFACE_CARD_PRESSED, UiKit.Colors.SEPARATOR, 10)
            UiKit.attachSpringPress(this, 0.95f)
            setOnClickListener {
                UiKit.hapticTick(this)
                val show = serverConfigBox.visibility != View.VISIBLE
                UiKit.setSectionExpanded(serverConfigBox, show, animate = true)
                text = if (show) "收起配置 ▴" else "服务器/口令 ▾"
            }
        }
        cfgHdr.addView(toggleServerCfgBtn)
        cfgCard.addView(cfgHdr)

        accountSummaryText = TextView(this).apply {
            textSize = 13.5f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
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
        urlInput = UiKit.createDarkInput(this, "服务地址，例如 http://你的服务器IP", Prefs.getServerUrl(this))
        tokenInput = UiKit.createDarkInput(
            this,
            "（可选）旧版访问口令，或直接点上方邮箱登录",
            Prefs.getApiToken(this),
            InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD
        )
        val lpField = LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(8) }
        serverConfigBox.addView(urlInput, lpField)
        serverConfigBox.addView(tokenInput, lpField)

        val testBtn = UiKit.createButton(this, "保存服务地址并连接测试", "#0A84FF", "#0070E0", null, "#FFFFFF", 12) {
            saveAndTest()
        }
        serverConfigBox.addView(testBtn, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, dp(44)))
        cfgCard.addView(serverConfigBox)

        statusText = TextView(this).apply {
            text = if (Prefs.isConfigured(this@MainActivity)) "正在同步图库账号状态..." else "先填写服务器地址，再用邮箱登录或输入邀请码注册"
            textSize = 12f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
            setPadding(0, dp(8), 0, 0)
        }
        cfgCard.addView(statusText)
        settingsRoot.addView(cfgCard, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(16) })

        // Section 2: Floating Search Auto-Clear (Master Switch + 2 Independent Child Switches + 3x2 Timeout Grid)
        settingsRoot.addView(UiKit.createSectionHeader(this, "悬浮搜图与自动清空"))
        val autoClearCard = UiKit.createGroupedCard(this, padH = 14, padV = 6)

        val autoClearSubGroup = UiKit.createNestedSubGroup(this, UiKit.Colors.BLUE)
        val autoClearSubCol = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }

        val timeoutGridContainer = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(2), dp(2), dp(2), dp(6))
        }
        val autoClearValueBadge = TextView(this).apply {
            textSize = 12f
            setTextColor(UiKit.Colors.BLUE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
        }
        val presetGridBox = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
        }

        fun formatAutoClearSec(sec: Int): String {
            return if (sec >= 60 && sec % 60 == 0) "${sec / 60} 分钟（${sec} 秒）" else "$sec 秒"
        }

        val presets = listOf(
            Pair(5, "5秒"),
            Pair(10, "10秒"),
            Pair(30, "30秒"),
            Pair(60, "60秒"),
            Pair(180, "3分钟"),
        )
        val presetValues = presets.map { it.first }.toSet()

        var masterClearSwitch: AppleSwitchView? = null
        var chatChildSwitch: AppleSwitchView? = null
        var timeoutChildSwitch: AppleSwitchView? = null
        var renderAutoClearUi: (Boolean) -> Unit = {}

        fun openCustomAutoClearDialog() {
            val curSec = Prefs.getAutoClearSearchSeconds(this@MainActivity)
            UiKit.showInputDialog(
                ctx = this@MainActivity,
                title = "自定义自动清空时长",
                subtitle = "收起悬浮搜图面板（含发图后）超过该时长，再次点开时自动清空搜索框（支持 ${Prefs.MIN_AUTO_CLEAR_SEARCH_SECONDS}~${Prefs.MAX_AUTO_CLEAR_SEARCH_SECONDS} 秒）",
                hint = "输入秒数，如 10",
                preset = curSec.toString(),
                inputType = InputType.TYPE_CLASS_NUMBER,
                unitSuffix = "秒",
                confirmLabel = "保存",
            ) { raw, dlg ->
                val parsed = raw.toIntOrNull()
                if (parsed == null || parsed < Prefs.MIN_AUTO_CLEAR_SEARCH_SECONDS || parsed > Prefs.MAX_AUTO_CLEAR_SEARCH_SECONDS) {
                    Toast.makeText(
                        this@MainActivity,
                        "请输入 ${Prefs.MIN_AUTO_CLEAR_SEARCH_SECONDS} 到 ${Prefs.MAX_AUTO_CLEAR_SEARCH_SECONDS} 之间的整数秒数",
                        Toast.LENGTH_SHORT
                    ).show()
                    return@showInputDialog
                }
                Prefs.setAutoClearSearchSeconds(this@MainActivity, parsed)
                renderAutoClearUi(true)
                Toast.makeText(this@MainActivity, "已设置收起 ${formatAutoClearSec(parsed)} 后自动清空", Toast.LENGTH_SHORT).show()
                dlg.dismiss()
            }
        }

        renderAutoClearUi = { animate ->
            val masterOn = Prefs.isAutoClearSearchEnabled(this@MainActivity)
            val chatOn = Prefs.isAutoClearOnChatSwitchEnabled(this@MainActivity)
            val timeoutOn = Prefs.isAutoClearOnTimeoutEnabled(this@MainActivity)
            val curSec = Prefs.getAutoClearSearchSeconds(this@MainActivity)

            masterClearSwitch?.let { if (it.isChecked != masterOn) it.setChecked(masterOn, animate = animate, notifyListener = false) }
            chatChildSwitch?.let { if (it.isChecked != chatOn) it.setChecked(chatOn, animate = animate, notifyListener = false) }
            timeoutChildSwitch?.let { if (it.isChecked != timeoutOn) it.setChecked(timeoutOn, animate = animate, notifyListener = false) }

            UiKit.setSectionExpanded(autoClearSubGroup, masterOn, animate = animate)
            UiKit.setSectionExpanded(timeoutGridContainer, masterOn && timeoutOn, animate = animate)

            autoClearValueBadge.text = "当前：${formatAutoClearSec(curSec)}"
            presetGridBox.removeAllViews()

            val chipViews = mutableListOf<TextView>()
            for ((sec, label) in presets) {
                val active = curSec == sec
                chipViews.add(TextView(this@MainActivity).apply {
                    text = label
                    textSize = 12.5f
                    gravity = Gravity.CENTER
                    maxLines = 1
                    setTextColor(if (active) Color.WHITE else Color.parseColor("#D1D1D6"))
                    setTypeface(typeface, if (active) android.graphics.Typeface.BOLD else android.graphics.Typeface.NORMAL)
                    setPadding(dp(8), dp(8), dp(8), dp(8))
                    background = UiKit.clickableBg(
                        this@MainActivity,
                        if (active) UiKit.Colors.BLUE else Color.parseColor("#1B1E28"),
                        UiKit.Colors.BLUE_PRESSED,
                        if (active) Color.parseColor("#5AC8FA") else UiKit.Colors.SEPARATOR,
                        12
                    )
                    UiKit.attachSpringPress(this, 0.94f)
                    setOnClickListener {
                        UiKit.hapticTick(this)
                        Prefs.setAutoClearSearchSeconds(this@MainActivity, sec)
                        renderAutoClearUi(false)
                        Toast.makeText(this@MainActivity, "已设置收起 $label 后自动清空", Toast.LENGTH_SHORT).show()
                    }
                })
            }

            val isCustomActive = curSec !in presetValues
            chipViews.add(TextView(this@MainActivity).apply {
                text = if (isCustomActive) "自定义 ${curSec}s" else "自定义"
                textSize = 12.5f
                gravity = Gravity.CENTER
                maxLines = 1
                setTextColor(if (isCustomActive) Color.WHITE else UiKit.Colors.BLUE)
                setTypeface(typeface, android.graphics.Typeface.BOLD)
                setPadding(dp(8), dp(8), dp(8), dp(8))
                background = UiKit.clickableBg(
                    this@MainActivity,
                    if (isCustomActive) Color.parseColor("#1D8F4E") else Color.parseColor("#142238"),
                    UiKit.Colors.BLUE_PRESSED,
                    if (isCustomActive) UiKit.Colors.GREEN else UiKit.Colors.BLUE,
                    12
                )
                UiKit.attachSpringPress(this, 0.94f)
                setOnClickListener {
                    UiKit.hapticTick(this)
                    openCustomAutoClearDialog()
                }
            })

            for (rowIdx in 0 until 2) {
                val row = LinearLayout(this@MainActivity).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER_VERTICAL
                }
                for (colIdx in 0 until 3) {
                    val v = chipViews[rowIdx * 3 + colIdx]
                    row.addView(v, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply {
                        if (colIdx < 2) rightMargin = dp(8)
                    })
                }
                presetGridBox.addView(row, LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
                ).apply {
                    if (rowIdx == 0) bottomMargin = dp(8)
                })
            }
        }

        // Master Switch: 自动清空悬浮搜索框
        val (masterClearRow, masterSw) = UiKit.createSwitchRow(
            ctx = this,
            title = "自动清空悬浮搜索框",
            subtitle = "开启后可在下方按「切换聊天」与「收起超时」独立控制",
            checked = Prefs.isAutoClearSearchEnabled(this),
            accentColor = UiKit.Colors.GREEN,
        ) { enabled ->
            Prefs.setAutoClearSearchEnabled(this@MainActivity, enabled)
            if (enabled && !Prefs.isAutoClearOnChatSwitchEnabled(this@MainActivity) && !Prefs.isAutoClearOnTimeoutEnabled(this@MainActivity)) {
                Prefs.setAutoClearOnChatSwitchEnabled(this@MainActivity, true)
                Prefs.setAutoClearOnTimeoutEnabled(this@MainActivity, true)
            }
            renderAutoClearUi(true)
        }
        masterClearSwitch = masterSw
        autoClearCard.addView(masterClearRow)

        // Child Switch 1: 切换微信聊天时清空
        val (chatChildRow, chatSw) = UiKit.createSwitchRow(
            ctx = this,
            title = "切换微信聊天时清空",
            subtitle = "检测到切换为其他微信好友或群聊时自动清框",
            checked = Prefs.isAutoClearOnChatSwitchEnabled(this),
            accentColor = UiKit.Colors.BLUE,
            isChild = true,
        ) { enabled ->
            Prefs.setAutoClearOnChatSwitchEnabled(this@MainActivity, enabled)
            if (!enabled && !Prefs.isAutoClearOnTimeoutEnabled(this@MainActivity)) {
                Prefs.setAutoClearSearchEnabled(this@MainActivity, false)
            }
            renderAutoClearUi(true)
        }
        chatChildSwitch = chatSw
        autoClearSubCol.addView(chatChildRow)
        autoClearSubCol.addView(UiKit.createHairlineDivider(this))

        // Child Switch 2: 收起超时自动清空
        val (timeoutChildRow, timeoutSw) = UiKit.createSwitchRow(
            ctx = this,
            title = "收起超时自动清空",
            subtitle = "收起面板（含发完图后）超过保留时长后自动清框",
            checked = Prefs.isAutoClearOnTimeoutEnabled(this),
            accentColor = UiKit.Colors.BLUE,
            isChild = true,
        ) { enabled ->
            Prefs.setAutoClearOnTimeoutEnabled(this@MainActivity, enabled)
            if (!enabled && !Prefs.isAutoClearOnChatSwitchEnabled(this@MainActivity)) {
                Prefs.setAutoClearSearchEnabled(this@MainActivity, false)
            }
            renderAutoClearUi(true)
        }
        timeoutChildSwitch = timeoutSw
        autoClearSubCol.addView(timeoutChildRow)

        val durHdr = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(2), dp(2), dp(2), dp(8))
        }
        durHdr.addView(TextView(this).apply {
            text = "收起后保留时长"
            textSize = 12.5f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
        }, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        durHdr.addView(autoClearValueBadge)
        timeoutGridContainer.addView(durHdr)
        timeoutGridContainer.addView(presetGridBox)
        autoClearSubCol.addView(timeoutGridContainer)

        autoClearSubGroup.addView(autoClearSubCol, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        autoClearCard.addView(autoClearSubGroup, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { topMargin = dp(2); bottomMargin = dp(6) })

        autoClearCard.addView(TextView(this).apply {
            text = "提示：微信边打字带进的联想词不会永久粘住；不会因微信发消息或清输入框而误清搜索框。"
            textSize = 11.5f
            setTextColor(UiKit.Colors.TEXT_TERTIARY)
            setPadding(dp(2), dp(4), dp(2), dp(6))
        })
        renderAutoClearUi(false)

        settingsRoot.addView(autoClearCard, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(16) })

        // Section 2B: ✨ AI Deep Search Named Profiles (Scheme 1 Custom API + Scheme 2 Free Gemini Web)
        settingsRoot.addView(UiKit.createSectionHeader(this, "✨ AI 深度搜图方案"))
        val aiCard = UiKit.createGroupedCard(this, padH = 14, padV = 14)

        val aiHdr = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, 0, 0, dp(6))
        }
        val aiHdrCol = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        aiHdrCol.addView(TextView(this).apply {
            text = "自然语言兜底搜图"
            textSize = 15f
            setTextColor(UiKit.Colors.TEXT_PRIMARY)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            maxLines = 1
        })
        aiActiveBadgeTv = TextView(this).apply {
            textSize = 12f
            setTextColor(Color.parseColor("#A5B4FC"))
            setPadding(0, dp(2), 0, 0)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        aiHdrCol.addView(aiActiveBadgeTv)

        val addAiProfileBtn = TextView(this).apply {
            text = "＋ 新增方案"
            textSize = 12.5f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(11), dp(6), dp(11), dp(6))
            background = UiKit.clickableBg(
                this@MainActivity,
                Color.parseColor("#4F46E5"),
                Color.parseColor("#4338CA"),
                Color.parseColor("#818CF8"),
                11
            )
            UiKit.attachSpringPress(this, 0.94f)
            setOnClickListener {
                UiKit.hapticTick(this)
                openAiProfileEditorDialog(editing = null)
            }
        }
        aiHdr.addView(aiHdrCol, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(8) })
        aiHdr.addView(addAiProfileBtn)
        aiCard.addView(aiHdr)

        aiCard.addView(TextView(this).apply {
            text = "支持方案一（自定义 OpenAI 兼容 API：填 API 地址与密钥）与方案二（新加坡免费 Gemini Web），每种方案均可命名保存多条，点击即可切换默认方案。"
            textSize = 11.5f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
            setLineSpacing(dp(2).toFloat(), 1.0f)
            setPadding(0, 0, 0, dp(10))
        })

        aiProfilesListBox = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        aiCard.addView(aiProfilesListBox, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ))
        renderAiProfilesUi()

        settingsRoot.addView(aiCard, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(16) })

        // Section 3: Local Lossless Sync & 30-Day Trash & OTA
        settingsRoot.addView(UiKit.createSectionHeader(this, "本地同步与数据安全"))
        val toolsCard = UiKit.createGroupedCard(this, padH = 14, padV = 14)

        localSyncBtn = UiKit.createButton(
            this, "📤 本地相册无损同步", "#0D7A5F", "#0A614B", "#30D158", "#FFFFFF", 13
        ) { openLocalSyncDialog() }.apply {
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        toolsCard.addView(localSyncBtn, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, dp(48)
        ).apply { bottomMargin = dp(10) })

        settingsSyncProgressCard = SyncProgressCardView(this)
        toolsCard.addView(settingsSyncProgressCard, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(10) })

        trashBtn = UiKit.createButton(
            this, "🗑️ 回收站（保留 30 天）", "#222531", "#2D3140", "#35394A", "#F2F2F7", 13
        ) { openTrashDialog() }.apply {
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        toolsCard.addView(trashBtn, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, dp(46)
        ).apply { bottomMargin = dp(10) })

        toolsCard.addView(UiKit.createHairlineDivider(this), LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, 1
        ).apply { topMargin = dp(2); bottomMargin = dp(12) })

        val imageHostHdr = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, 0, 0, dp(10))
        }
        imageHostHdr.addView(TextView(this).apply {
            text = "🌐 图床管理"
            textSize = 15f
            setTextColor(UiKit.Colors.TEXT_PRIMARY)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            maxLines = 1
        }, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(8) })

        val addImageHostBtn = TextView(this).apply {
            text = "+ 添加"
            textSize = 12.5f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(11), dp(6), dp(11), dp(6))
            background = UiKit.clickableBg(
                this@MainActivity,
                Color.parseColor("#4F46E5"),
                Color.parseColor("#4338CA"),
                Color.parseColor("#818CF8"),
                11
            )
            UiKit.attachSpringPress(this, 0.94f)
            setOnClickListener {
                UiKit.hapticTick(this)
                openImageHostProfileEditorDialog(existing = null)
            }
        }
        imageHostHdr.addView(addImageHostBtn)
        toolsCard.addView(imageHostHdr)

        imageHostProfilesListBox = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        toolsCard.addView(imageHostProfilesListBox, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(10) })
        renderImageHostProfilesUi()

        val imageHostMgrBtn = UiKit.createButton(
            this, "🔗 图床外链管理", "#1D1B38", "#28254D", "#6366F1", "#E0E7FF", 13
        ) { galleryController.openPublicSharesManager() }.apply {
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        toolsCard.addView(imageHostMgrBtn, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, dp(46)
        ).apply { bottomMargin = dp(12) })

        toolsCard.addView(UiKit.createHairlineDivider(this), LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, 1
        ).apply { bottomMargin = dp(12) })

        val resetStatsBtn = UiKit.createButton(
            this, "📊 重置发图频次统计", "#222531", "#2D3140", "#35394A", "#F2F2F7", 13
        ) { confirmResetSendStats() }.apply {
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        toolsCard.addView(resetStatsBtn, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, dp(45)
        ).apply { bottomMargin = dp(10) })

        val curVerName = AppUpdater.getCurrentVersionName(this)
        checkUpdateBtn = UiKit.createButton(
            this, "🔄 检查更新（v$curVerName）", "#222531", "#2D3140", "#35394A", "#D1D1D6", 13
        ) { checkForUpdates(silent = false) }.apply {
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        toolsCard.addView(checkUpdateBtn, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, dp(45)))
        settingsRoot.addView(toolsCard, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(16) })

        // Section 4: Usage Tips Card
        settingsRoot.addView(UiKit.createSectionHeader(this, "使用贴士"))
        val tipCard = TextView(this).apply {
            background = UiKit.roundedBg(this@MainActivity, UiKit.Colors.SURFACE_CARD, UiKit.Colors.STROKE_SUBTLE, 16)
            setPadding(dp(16), dp(14), dp(16), dp(14))
            textSize = 12.5f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
            setLineSpacing(dp(4).toFloat(), 1.0f)
            text = """
1. 手机相册体验：底部「图库」支持封面预览、双指缩放列数（2~5 列）、长按多选、跨图库无损复制/移动与 30 天回收站。
2. 全图库平权管理：历史库与新建图库功能一致，点封面 ⚙ 可独立开关搜图、上传目标、AI 分类与账号分享。
3. 微信极速找图：开启悬浮搜图球，边打字/说话边出图，单图或多选发给当前聊天，90 秒自动零残留清理。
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
        shell.addView(tabContainer, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT
        ))

        // ==================== Cupertino Translucent Bottom Dock (Overlay for smooth scroll-hide) ====================
        bottomDockWrap = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            elevation = dp(10).toFloat()
            addOnLayoutChangeListener { v, _, _, _, _, _, _, _, _ ->
                if (v.height > 0) bottomDockMeasuredH = v.height
            }
        }
        val dividerLine = View(this).apply { setBackgroundColor(UiKit.Colors.SEPARATOR) }
        bottomDockWrap.addView(dividerLine, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 1))

        bottomNavBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            setBackgroundColor(Color.parseColor("#F214161D"))
        }

        val tabSpecs = listOf(
            Pair("🏠", "首页"),
            Pair("🖼️", "图库"),
            Pair("⚙️", "设置"),
        )
        navTabViews.clear()
        tabSpecs.forEachIndexed { idx, (icon, label) ->
            val item = LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL
                gravity = Gravity.CENTER_HORIZONTAL
                setPadding(0, dp(2), 0, dp(6))
                setOnClickListener {
                    if (currentTabIndex != idx) {
                        UiKit.hapticTick(this)
                    }
                    selectTab(idx, animate = true)
                }
            }
            val indicator = View(this).apply {
                background = UiKit.roundedBg(this@MainActivity, UiKit.Colors.BLUE, 0, 2)
                visibility = if (idx == 0) View.VISIBLE else View.INVISIBLE
            }
            item.addView(indicator, LinearLayout.LayoutParams(dp(24), dp(3)).apply { bottomMargin = dp(4) })

            val iconTv = TextView(this).apply {
                text = icon
                textSize = 18.5f
                gravity = Gravity.CENTER
            }
            val labelTv = TextView(this).apply {
                text = label
                textSize = 11f
                gravity = Gravity.CENTER
                setPadding(0, dp(2), 0, 0)
            }
            item.addView(iconTv)
            item.addView(labelTv)
            navTabViews.add(Triple(item, indicator, Pair(iconTv, labelTv)))
            bottomNavBar.addView(item, LinearLayout.LayoutParams(0, dp(60), 1f))
        }
        bottomDockWrap.addView(bottomNavBar, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, dp(60)))
        shell.addView(bottomDockWrap, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.WRAP_CONTENT,
            Gravity.BOTTOM
        ))

        renderSyncButtonUi()
        selectTab(0, animate = false)
        setContentView(shell)
    }

    private fun setBottomDockHidden(hidden: Boolean, animate: Boolean = true) {
        if (!::bottomDockWrap.isInitialized) return
        if (bottomDockHidden == hidden && (
            (hidden && bottomDockWrap.visibility == View.GONE) ||
            (!hidden && bottomDockWrap.visibility == View.VISIBLE && bottomDockWrap.translationY == 0f)
        )) return
        bottomDockHidden = hidden
        bottomDockWrap.animate().cancel()
        val slideDist = (bottomDockWrap.height.takeIf { it > 0 } ?: bottomDockMeasuredH.takeIf { it > 0 } ?: dp(64)).toFloat()
        if (hidden) {
            if (!animate) {
                bottomDockWrap.translationY = slideDist
                bottomDockWrap.alpha = 0f
                bottomDockWrap.visibility = View.GONE
            } else {
                bottomDockWrap.animate()
                    .translationY(slideDist)
                    .alpha(0f)
                    .setDuration(190L)
                    .setInterpolator(UiKit.APPLE_EASE_OUT)
                    .withEndAction {
                        if (bottomDockHidden) bottomDockWrap.visibility = View.GONE
                    }
                    .start()
            }
        } else {
            val wasGone = bottomDockWrap.visibility != View.VISIBLE
            bottomDockWrap.visibility = View.VISIBLE
            if (!animate) {
                bottomDockWrap.translationY = 0f
                bottomDockWrap.alpha = 1f
            } else {
                if (wasGone) {
                    bottomDockWrap.translationY = slideDist
                    bottomDockWrap.alpha = 0f
                }
                bottomDockWrap.animate()
                    .translationY(0f)
                    .alpha(1f)
                    .setDuration(200L)
                    .setInterpolator(UiKit.APPLE_EASE_OUT)
                    .start()
            }
        }
    }

    private fun selectTab(idx: Int, animate: Boolean = true) {
        val changed = currentTabIndex != idx
        currentTabIndex = idx
        val targetView: View = when (idx) {
            0 -> homeTabView
            1 -> galleryController.rootView
            else -> settingsTabView
        }
        homeTabView.visibility = if (idx == 0) View.VISIBLE else View.GONE
        galleryController.rootView.visibility = if (idx == 1) View.VISIBLE else View.GONE
        settingsTabView.visibility = if (idx == 2) View.VISIBLE else View.GONE

        if (animate && changed) {
            targetView.animate().cancel()
            targetView.alpha = 0.72f
            targetView.translationY = dp(6).toFloat()
            targetView.animate()
                .alpha(1f)
                .translationY(0f)
                .setDuration(180L)
                .setInterpolator(UiKit.APPLE_EASE_OUT)
                .start()
        } else {
            targetView.alpha = 1f
            targetView.translationY = 0f
        }

        navTabViews.forEachIndexed { i, (_, indicator, texts) ->
            val active = i == idx
            indicator.visibility = if (active) View.VISIBLE else View.INVISIBLE
            texts.second.setTextColor(if (active) UiKit.Colors.BLUE else UiKit.Colors.TEXT_SECONDARY)
            texts.second.setTypeface(null, if (active) android.graphics.Typeface.BOLD else android.graphics.Typeface.NORMAL)
            texts.first.alpha = if (active) 1f else 0.58f
            if (active && animate && changed) {
                texts.first.scaleX = 0.84f
                texts.first.scaleY = 0.84f
                texts.first.animate()
                    .scaleX(1f)
                    .scaleY(1f)
                    .setDuration(240L)
                    .setInterpolator(UiKit.APPLE_SPRING)
                    .start()
            }
        }
        if (idx == 1) {
            if (Prefs.isConfigured(this)) {
                galleryController.refreshLibraries(silent = true)
            }
            setBottomDockHidden(galleryController.isImmersiveNow(), animate = animate)
        } else {
            galleryController.resetBrowserChrome(animate = false)
            setBottomDockHidden(false, animate = animate)
            if (idx == 2 && ::imageHostProfilesListBox.isInitialized) {
                renderImageHostProfilesUi()
            }
        }
        suppressUnexpectedKeyboard()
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

        fun makeActionBtn(label: String, bg: String, pressed: String, stroke: String, onClick: () -> Unit): TextView {
            return UiKit.createButton(this, label, bg, pressed, stroke, "#FFFFFF", 12, onClick)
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
        val flags = if (isPassword) {
            InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
        } else {
            InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_EMAIL_ADDRESS
        }
        return UiKit.createDarkInput(this, hintText, preset, flags)
    }

    private fun showEmailLoginDialog() {
        val url = ensureServerUrlReady() ?: return
        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = UiKit.roundedBg(this@MainActivity, UiKit.Colors.SURFACE_MODAL, UiKit.Colors.STROKE_SUBTLE, 20)
            setPadding(dp(20), dp(20), dp(20), dp(18))
        }
        card.addView(TextView(this).apply {
            text = "邮箱账号登录"
            textSize = 17.5f
            setTextColor(UiKit.Colors.TEXT_PRIMARY)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(0, 0, 0, dp(14))
        })
        val emailEt = buildDialogInput("输入已绑定的邮箱", preset = Prefs.getUserEmail(this))
        val pwdEt = buildDialogInput("输入登录密码", isPassword = true)
        card.addView(emailEt, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(10) })
        card.addView(pwdEt, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(16) })

        var dlgRef: AlertDialog? = null
        val btnRow = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        val cancelBtn = UiKit.createButton(this, "取消", "#232632", "#2F3342", "#35394A", "#E5E5EA", 12) { dlgRef?.dismiss() }
        val okBtn = UiKit.createButton(this, "登录", "#0A84FF", "#0070E0", null, "#FFFFFF", 12) {
            val em = emailEt.text.toString().trim()
            val pw = pwdEt.text.toString()
            dlgRef?.dismiss()
            statusText.text = "正在登录 $em ..."
            statusText.setTextColor(UiKit.Colors.BLUE)
            ioExecutor.execute {
                try {
                    val res = ApiClient.loginWithEmail(url, em, pw)
                    Prefs.saveAccountSession(this, res.token, res.user.email, res.user.displayName, res.user.isOwner)
                    ApiClient.clearMemoryCache()
                    runOnUiThread {
                        currentProfile = res.user
                        tokenInput.setText(res.token)
                        serverConfigBox.visibility = View.GONE
                        toggleServerCfgBtn.text = "服务器/口令 ▾"
                        renderAccountCardUi()
                        refreshAccountProfileAsync()
                        Toast.makeText(this, "✅ 欢迎回来：${res.user.email}", Toast.LENGTH_SHORT).show()
                    }
                } catch (e: Exception) {
                    runOnUiThread {
                        statusText.text = "❌ 登录失败：${e.message}"
                        statusText.setTextColor(UiKit.Colors.RED)
                        Toast.makeText(this, "登录失败：${e.message}", Toast.LENGTH_LONG).show()
                    }
                }
            }
        }
        btnRow.addView(cancelBtn, LinearLayout.LayoutParams(0, dp(44), 0.9f).apply { rightMargin = dp(10) })
        btnRow.addView(okBtn, LinearLayout.LayoutParams(0, dp(44), 1.3f))
        card.addView(btnRow)
        dlgRef = UiKit.showDarkCardDialog(this, card, widthRatio = 0.90f)
    }

    private fun showEmailRegisterDialog() {
        val url = ensureServerUrlReady() ?: return
        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = UiKit.roundedBg(this@MainActivity, UiKit.Colors.SURFACE_MODAL, UiKit.Colors.STROKE_SUBTLE, 20)
            setPadding(dp(20), dp(20), dp(20), dp(18))
        }
        card.addView(TextView(this).apply {
            text = "邀请码注册独立图库"
            textSize = 17.5f
            setTextColor(UiKit.Colors.TEXT_PRIMARY)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(0, 0, 0, dp(14))
        })
        val emailEt = buildDialogInput("输入你的邮箱（每个邮箱独立图库）")
        val pwdEt = buildDialogInput("设置登录密码（至少 6 位）", isPassword = true)
        val invEt = buildDialogInput("输入管理员邀请码（如 QBB-XXXX-YYYY）")
        card.addView(emailEt, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(10) })
        card.addView(pwdEt, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(10) })
        card.addView(invEt, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(16) })

        var dlgRef: AlertDialog? = null
        val btnRow = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        val cancelBtn = UiKit.createButton(this, "取消", "#232632", "#2F3342", "#35394A", "#E5E5EA", 12) { dlgRef?.dismiss() }
        val okBtn = UiKit.createButton(this, "注册并登录", "#30D158", "#24B44B", null, "#FFFFFF", 12) {
            val em = emailEt.text.toString().trim()
            val pw = pwdEt.text.toString()
            val code = invEt.text.toString().trim()
            dlgRef?.dismiss()
            statusText.text = "正在注册独立图库..."
            statusText.setTextColor(UiKit.Colors.BLUE)
            ioExecutor.execute {
                try {
                    val res = ApiClient.registerWithEmail(url, em, pw, code)
                    Prefs.saveAccountSession(this, res.token, res.user.email, res.user.displayName, res.user.isOwner)
                    ApiClient.clearMemoryCache()
                    runOnUiThread {
                        currentProfile = res.user
                        tokenInput.setText(res.token)
                        serverConfigBox.visibility = View.GONE
                        toggleServerCfgBtn.text = "服务器/口令 ▾"
                        renderAccountCardUi()
                        refreshAccountProfileAsync()
                        Toast.makeText(this, "✅ 注册成功！已进入你的独立图库", Toast.LENGTH_LONG).show()
                    }
                } catch (e: Exception) {
                    runOnUiThread {
                        statusText.text = "❌ 注册失败：${e.message}"
                        statusText.setTextColor(UiKit.Colors.RED)
                        Toast.makeText(this, "注册失败：${e.message}", Toast.LENGTH_LONG).show()
                    }
                }
            }
        }
        btnRow.addView(cancelBtn, LinearLayout.LayoutParams(0, dp(44), 0.9f).apply { rightMargin = dp(10) })
        btnRow.addView(okBtn, LinearLayout.LayoutParams(0, dp(44), 1.3f))
        card.addView(btnRow)
        dlgRef = UiKit.showDarkCardDialog(this, card, widthRatio = 0.90f)
    }

    private fun showBindEmailDialog() {
        val url = ensureServerUrlReady() ?: return
        val tok = Prefs.getApiToken(this)
        if (tok.isBlank()) return
        val alreadyBound = currentProfile?.emailBound == true
        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = UiKit.roundedBg(this@MainActivity, UiKit.Colors.SURFACE_MODAL, UiKit.Colors.STROKE_SUBTLE, 20)
            setPadding(dp(20), dp(20), dp(20), dp(18))
        }
        card.addView(TextView(this).apply {
            text = if (alreadyBound) "修改绑定邮箱" else "绑定主管理员邮箱"
            textSize = 17.5f
            setTextColor(UiKit.Colors.TEXT_PRIMARY)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
        })
        card.addView(TextView(this).apply {
            text = "绑定后可在任意设备直接用「邮箱 + 密码」登录你的完整图库，无需再记长口令。"
            textSize = 12.5f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
            setLineSpacing(dp(3).toFloat(), 1.0f)
            setPadding(0, dp(6), 0, dp(14))
        })
        val emailEt = buildDialogInput("输入要绑定的邮箱", preset = Prefs.getUserEmail(this))
        val curPwdEt = if (alreadyBound) buildDialogInput("输入当前密码", isPassword = true) else null
        val newPwdEt = buildDialogInput(if (alreadyBound) "新密码（不改可留空）" else "设置至少 6 位登录密码", isPassword = true)
        card.addView(emailEt, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(10) })
        if (curPwdEt != null) {
            card.addView(curPwdEt, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(10) })
        }
        card.addView(newPwdEt, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply { bottomMargin = dp(16) })

        var dlgRef: AlertDialog? = null
        val btnRow = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        val cancelBtn = UiKit.createButton(this, "取消", "#232632", "#2F3342", "#35394A", "#E5E5EA", 12) { dlgRef?.dismiss() }
        val okBtn = UiKit.createButton(this, "确定绑定", "#0A84FF", "#0070E0", null, "#FFFFFF", 12) {
            val em = emailEt.text.toString().trim()
            val curPw = curPwdEt?.text?.toString().orEmpty()
            val newPw = newPwdEt.text.toString()
            dlgRef?.dismiss()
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
        btnRow.addView(cancelBtn, LinearLayout.LayoutParams(0, dp(44), 0.9f).apply { rightMargin = dp(10) })
        btnRow.addView(okBtn, LinearLayout.LayoutParams(0, dp(44), 1.3f))
        card.addView(btnRow)
        dlgRef = UiKit.showDarkCardDialog(this, card, widthRatio = 0.90f)
    }

    private fun showCreateInviteDialog() {
        val url = ensureServerUrlReady() ?: return
        val tok = Prefs.getApiToken(this)
        if (tok.isBlank()) return
        UiKit.showInputDialog(
            ctx = this,
            title = "生成独立图库邀请码",
            subtitle = "对方注册后会拥有完全独立的私人图库，无法看到你的照片。",
            hint = "备注（例如：同事老张，可留空）",
            confirmLabel = "生成并复制",
        ) { note, dlg ->
            dlg.dismiss()
            ioExecutor.execute {
                try {
                    val inv = ApiClient.createInviteCode(url, tok, note = note, maxUses = 1)
                    runOnUiThread {
                        WeChatSender.copyTextToClipboard(this, "InviteCode", inv.code)
                        UiKit.showInfoDialog(
                            ctx = this,
                            title = "✅ 邀请码已复制到剪贴板",
                            rows = listOf(
                                "邀请码" to inv.code,
                                "可用次数" to "${inv.maxUses} 次",
                                "使用方法" to "发给朋友，让对方点「邀请码注册」绑定邮箱即可拥有独立图库。",
                            ),
                            buttonLabel = "知道了",
                        )
                    }
                } catch (e: Exception) {
                    runOnUiThread {
                        Toast.makeText(this, "生成失败：${e.message}", Toast.LENGTH_LONG).show()
                    }
                }
            }
        }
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
        val types = mutableListOf<String>()
        if (Prefs.isSyncImagesEnabled(this) && Prefs.getSyncImageFormats(this).isNotEmpty()) types.add("图")
        if (Prefs.isSyncGifEnabled(this)) types.add("GIF")
        if (Prefs.isSyncVideoEnabled(this) && Prefs.getSyncVideoFormats(this).isNotEmpty()) types.add("视频")
        val typeTag = if (types.isEmpty()) "未选格式" else types.joinToString("/")
        localSyncBtn.text = if (wl.isEmpty()) {
            "📤 本地相册无损同步（$typeTag）"
        } else {
            val tag = if (autoOn) "自动" else "手动"
            "📤 本地无损同步（${wl.size}相册 · $typeTag · $tag）"
        }
        val tc = prof?.trashCount ?: 0
        trashBtn.text = if (tc > 0) "🗑️ 回收站（$tc 项 · 保留 30 天）" else "🗑️ 回收站（保留 30 天）"
        trashBtn.background = if (tc > 0) {
            UiKit.clickableBg(this, Color.parseColor("#8A3412"), Color.parseColor("#6E280E"), UiKit.Colors.ORANGE, 13)
        } else {
            UiKit.clickableBg(this, Color.parseColor("#222531"), Color.parseColor("#2D3140"), Color.parseColor("#35394A"), 13)
        }
        if (::galleryController.isInitialized) {
            galleryController.updateTrashBadge(tc)
        }
        val lp = LocalSyncManager.lastProgress
        if (lp.running || lp.message != "未同步") {
            renderSyncProgress(lp)
        }
    }

    private fun renderAiProfilesUi() {
        if (!::aiProfilesListBox.isInitialized) return
        val profiles = Prefs.getAiSearchProfiles(this)
        val active = Prefs.getActiveAiSearchProfile(this)
        aiActiveBadgeTv.text = "当前默认：${active.name}"

        aiProfilesListBox.removeAllViews()
        profiles.forEachIndexed { idx, prof ->
            val isSelected = prof.id == active.id
            val row = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                setPadding(dp(11), dp(10), dp(10), dp(10))
                background = UiKit.clickableBg(
                    this@MainActivity,
                    if (isSelected) Color.parseColor("#1D1B3A") else UiKit.Colors.SURFACE_INSET,
                    UiKit.Colors.SURFACE_CARD_PRESSED,
                    if (isSelected) Color.parseColor("#818CF8") else UiKit.Colors.SEPARATOR,
                    12
                )
                UiKit.attachSpringPress(this, 0.98f)
                setOnClickListener {
                    UiKit.hapticTick(this)
                    if (!isSelected) {
                        Prefs.setActiveAiSearchProfileId(this@MainActivity, prof.id)
                        renderAiProfilesUi()
                        Toast.makeText(this@MainActivity, "✅ 已切换默认 AI 搜图方案：${prof.name}", Toast.LENGTH_SHORT).show()
                    }
                }
            }

            val radioTv = TextView(this).apply {
                text = if (isSelected) "✓" else ""
                textSize = 12f
                gravity = Gravity.CENTER
                setTextColor(Color.WHITE)
                setTypeface(typeface, android.graphics.Typeface.BOLD)
                background = UiKit.roundedBg(
                    this@MainActivity,
                    if (isSelected) Color.parseColor("#6366F1") else Color.TRANSPARENT,
                    if (isSelected) Color.parseColor("#A5B4FC") else UiKit.Colors.TEXT_TERTIARY,
                    11
                )
            }
            row.addView(radioTv, LinearLayout.LayoutParams(dp(22), dp(22)).apply { rightMargin = dp(10) })

            val infoCol = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
            val titleRow = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
            }
            titleRow.addView(TextView(this).apply {
                text = prof.name
                textSize = 13.5f
                setTextColor(if (isSelected) Color.WHITE else UiKit.Colors.TEXT_PRIMARY)
                setTypeface(typeface, android.graphics.Typeface.BOLD)
                maxLines = 1
                ellipsize = TextUtils.TruncateAt.END
            }, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(6) })

            titleRow.addView(TextView(this).apply {
                text = if (prof.isCustomApi()) "方案一 API" else "方案二 免费"
                textSize = 10.5f
                setTextColor(if (prof.isCustomApi()) Color.parseColor("#93C5FD") else Color.parseColor("#6EE7B7"))
                setTypeface(typeface, android.graphics.Typeface.BOLD)
                setPadding(dp(6), dp(2), dp(6), dp(2))
                background = UiKit.roundedBg(
                    this@MainActivity,
                    if (prof.isCustomApi()) Color.parseColor("#172554") else Color.parseColor("#064E3B"),
                    if (prof.isCustomApi()) Color.parseColor("#3B82F6") else Color.parseColor("#10B981"),
                    7
                )
            })
            infoCol.addView(titleRow)

            infoCol.addView(TextView(this).apply {
                text = prof.subtitle()
                textSize = 11.5f
                setTextColor(if (isSelected) Color.parseColor("#C7D2FE") else UiKit.Colors.TEXT_SECONDARY)
                maxLines = 1
                ellipsize = TextUtils.TruncateAt.END
                setPadding(0, dp(3), 0, 0)
            })
            row.addView(infoCol, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(8) })

            val editBtn = TextView(this).apply {
                text = "编辑"
                textSize = 12f
                setTextColor(Color.parseColor("#E0E7FF"))
                setTypeface(typeface, android.graphics.Typeface.BOLD)
                setPadding(dp(10), dp(6), dp(10), dp(6))
                background = UiKit.clickableBg(
                    this@MainActivity,
                    Color.parseColor("#252836"),
                    Color.parseColor("#373B4E"),
                    Color.parseColor("#3E445B"),
                    9
                )
                UiKit.attachSpringPress(this, 0.94f)
                setOnClickListener {
                    UiKit.hapticTick(this)
                    openAiProfileEditorDialog(editing = prof)
                }
            }
            row.addView(editBtn)

            aiProfilesListBox.addView(row, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply {
                if (idx < profiles.lastIndex) bottomMargin = dp(8)
            })
        }
    }

    private fun openAiProfileEditorDialog(editing: AiSearchProfile?) {
        val isNew = editing == null
        var selectedProvider = editing?.provider ?: Prefs.AI_PROVIDER_OPENAI
        val canDelete = !isNew && Prefs.getAiSearchProfiles(this).size > 1

        val scroll = ScrollView(this).apply { isVerticalScrollBarEnabled = false }
        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = UiKit.roundedBg(this@MainActivity, UiKit.Colors.SURFACE_MODAL, UiKit.Colors.STROKE_SUBTLE, 20)
            setPadding(dp(18), dp(18), dp(18), dp(16))
        }
        scroll.addView(card)

        card.addView(TextView(this).apply {
            text = if (isNew) "✨ 新增 AI 深度搜图方案" else "✨ 编辑 AI 搜图方案"
            textSize = 17.5f
            setTextColor(UiKit.Colors.TEXT_PRIMARY)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(0, 0, 0, dp(4))
        })
        card.addView(TextView(this).apply {
            text = "可为不同大模型接口或免费通道分别命名保存，搜图时自由切换。"
            textSize = 12f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
            setPadding(0, 0, 0, dp(12))
        })

        // Segmented Provider Switch: Scheme 1 (Custom API) vs Scheme 2 (Free Gemini Web)
        val segWrap = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            background = UiKit.roundedBg(this@MainActivity, UiKit.Colors.SURFACE_INSET, UiKit.Colors.SEPARATOR, 12)
            setPadding(dp(4), dp(4), dp(4), dp(4))
        }
        val tabApi = TextView(this).apply {
            text = "方案一：自定义 API"
            textSize = 12.5f
            gravity = Gravity.CENTER
            setPadding(dp(8), dp(8), dp(8), dp(8))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
        }
        val tabWeb = TextView(this).apply {
            text = "方案二：免费 Gemini Web"
            textSize = 12.5f
            gravity = Gravity.CENTER
            setPadding(dp(8), dp(8), dp(8), dp(8))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
        }
        segWrap.addView(tabApi, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(4) })
        segWrap.addView(tabWeb, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        card.addView(segWrap, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(12) })

        fun makeFieldLabel(title: String): TextView = TextView(this).apply {
            text = title
            textSize = 12f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(2), 0, 0, dp(4))
        }

        card.addView(makeFieldLabel("方案名称（用于保存和切换）"))
        val nameEt = UiKit.createDarkInput(
            this,
            "例如：DeepSeek-V3 / 通义千问 / 免费 Gemini",
            editing?.name.orEmpty(),
        )
        card.addView(nameEt, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(10) })

        // Scheme 1 Fields: One-Tap Presets + API URL + API Key (with 1-tap Paste) + Optional Model
        val apiFieldsBox = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }

        data class ApiPreset(val label: String, val name: String, val url: String, val model: String)
        val apiPresets = listOf(
            ApiPreset("DeepSeek", "DeepSeek-V3", "https://api.deepseek.com/v1", "deepseek-chat"),
            ApiPreset("通义千问", "通义千问 Plus", "https://dashscope.aliyuncs.com/compatible-mode/v1", "qwen-plus"),
            ApiPreset("硅基流动", "硅基流动 Qwen", "https://api.siliconflow.cn/v1", "Qwen/Qwen2.5-72B-Instruct"),
            ApiPreset("OpenAI", "GPT-4o mini", "https://api.openai.com/v1", "gpt-4o-mini"),
            ApiPreset("OpenRouter", "OpenRouter Flash", "https://openrouter.ai/api/v1", "google/gemini-2.5-flash"),
        )
        val presetNames = apiPresets.mapTo(HashSet()) { it.name }
        apiFieldsBox.addView(makeFieldLabel("一键填入常用接口（选填，只需再粘贴密钥）"))
        val presetScroll = HorizontalScrollView(this).apply {
            isHorizontalScrollBarEnabled = false
            overScrollMode = View.OVER_SCROLL_NEVER
        }
        val presetRow = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }

        val apiUrlEt = UiKit.createDarkInput(
            this,
            "如 https://api.deepseek.com/v1",
            editing?.apiUrl.orEmpty(),
            InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI,
        )
        val apiKeyEt = UiKit.createDarkInput(
            this,
            "例如 sk-xxxxxxxxxxxxxxxx",
            editing?.apiKey.orEmpty(),
            InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD
        )
        val modelEt = UiKit.createDarkInput(
            this,
            "如 deepseek-chat / qwen-plus / gpt-4o-mini",
            editing?.model.orEmpty(),
        )

        val presetChipViews = mutableListOf<Pair<ApiPreset, TextView>>()
        fun refreshPresetHighlight() {
            val curUrl = apiUrlEt.text.toString().trim().trimEnd('/')
            for ((preset, tv) in presetChipViews) {
                val active = curUrl.equals(preset.url.trimEnd('/'), ignoreCase = true)
                tv.setTextColor(if (active) Color.WHITE else Color.parseColor("#CBD5E1"))
                tv.background = UiKit.clickableBg(
                    this@MainActivity,
                    if (active) Color.parseColor("#4F46E5") else UiKit.Colors.SURFACE_INSET,
                    Color.parseColor("#4338CA"),
                    if (active) Color.parseColor("#818CF8") else UiKit.Colors.SEPARATOR,
                    14
                )
            }
        }
        for (preset in apiPresets) {
            val chip = TextView(this).apply {
                text = preset.label
                textSize = 11.5f
                setTypeface(typeface, android.graphics.Typeface.BOLD)
                setPadding(dp(11), dp(6), dp(11), dp(6))
                UiKit.attachSpringPress(this, 0.94f)
                setOnClickListener {
                    UiKit.hapticTick(this)
                    val curNm = nameEt.text.toString().trim()
                    if (curNm.isEmpty() || curNm in presetNames) {
                        nameEt.setText(preset.name)
                    }
                    apiUrlEt.setText(preset.url)
                    modelEt.setText(preset.model)
                    refreshPresetHighlight()
                    Toast.makeText(this@MainActivity, "已填入 ${preset.label}，再粘贴 API 密钥即可", Toast.LENGTH_SHORT).show()
                }
            }
            presetChipViews.add(Pair(preset, chip))
            presetRow.addView(chip, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { rightMargin = dp(6) })
        }
        refreshPresetHighlight()
        presetScroll.addView(presetRow)
        apiFieldsBox.addView(presetScroll, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(10) })

        apiFieldsBox.addView(makeFieldLabel("API 地址（OpenAI 兼容接口）"))
        apiFieldsBox.addView(apiUrlEt, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(10) })

        val keyLabelRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, 0, 0, dp(4))
        }
        keyLabelRow.addView(TextView(this).apply {
            text = "API 密钥（仅保存在本机）"
            textSize = 12f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(2), 0, 0, 0)
        }, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        keyLabelRow.addView(TextView(this).apply {
            text = "📋 粘贴密钥"
            textSize = 11.5f
            setTextColor(Color.parseColor("#93C5FD"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(9), dp(3), dp(9), dp(3))
            background = UiKit.clickableBg(
                this@MainActivity,
                Color.parseColor("#172554"),
                Color.parseColor("#1E3A8A"),
                Color.parseColor("#3B82F6"),
                9
            )
            UiKit.attachSpringPress(this, 0.94f)
            setOnClickListener {
                UiKit.hapticTick(this)
                val cm = getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
                val clip = cm?.primaryClip?.getItemAt(0)?.coerceToText(this@MainActivity)?.toString()?.trim().orEmpty()
                if (clip.isBlank()) {
                    Toast.makeText(this@MainActivity, "剪贴板为空，请先复制你的 API 密钥", Toast.LENGTH_SHORT).show()
                } else {
                    apiKeyEt.setText(clip)
                    apiKeyEt.setSelection(clip.length)
                    Toast.makeText(this@MainActivity, "✅ 已粘贴密钥（${Prefs.maskApiKey(clip)}）", Toast.LENGTH_SHORT).show()
                }
            }
        })
        apiFieldsBox.addView(keyLabelRow, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ))
        apiFieldsBox.addView(apiKeyEt, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(10) })

        apiFieldsBox.addView(makeFieldLabel("模型名称（选填，留空自动识别）"))
        apiFieldsBox.addView(modelEt, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(10) })
        card.addView(apiFieldsBox)

        // Scheme 2 Info Box: Free Singapore Gemini Web
        val webInfoBox = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = UiKit.roundedBg(this@MainActivity, Color.parseColor("#0B2622"), Color.parseColor("#10B981"), 12)
            setPadding(dp(12), dp(11), dp(12), dp(11))
        }
        webInfoBox.addView(TextView(this).apply {
            text = "🌐 新加坡免费 Gemini Web 通道（0费用）"
            textSize = 13f
            setTextColor(Color.parseColor("#6EE7B7"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(0, 0, 0, dp(4))
        })
        webInfoBox.addView(TextView(this).apply {
            text = "通过新加坡服务器已登录的免费 Gemini 网页执行深度搜图，无需 API 地址与密钥；与后台识图自动排队互斥不打架。单次深搜约 15~40 秒，同样支持自定义命名保存。"
            textSize = 11.5f
            setTextColor(Color.parseColor("#D1FAE5"))
            setLineSpacing(dp(2).toFloat(), 1.0f)
        })
        card.addView(webInfoBox, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(10) })

        val testStatusTv = TextView(this).apply {
            textSize = 12f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
            visibility = View.GONE
            setPadding(dp(2), dp(2), dp(2), dp(10))
        }
        card.addView(testStatusTv)

        fun renderProviderTabs() {
            val isApi = selectedProvider == Prefs.AI_PROVIDER_OPENAI
            tabApi.setTextColor(if (isApi) Color.WHITE else UiKit.Colors.TEXT_SECONDARY)
            tabApi.background = if (isApi) UiKit.roundedBg(this@MainActivity, Color.parseColor("#4F46E5"), Color.parseColor("#818CF8"), 9) else null
            tabWeb.setTextColor(if (!isApi) Color.WHITE else UiKit.Colors.TEXT_SECONDARY)
            tabWeb.background = if (!isApi) UiKit.roundedBg(this@MainActivity, Color.parseColor("#059669"), Color.parseColor("#34D399"), 9) else null
            apiFieldsBox.visibility = if (isApi) View.VISIBLE else View.GONE
            webInfoBox.visibility = if (!isApi) View.VISIBLE else View.GONE
        }
        tabApi.setOnClickListener {
            UiKit.hapticTick(it)
            selectedProvider = Prefs.AI_PROVIDER_OPENAI
            renderProviderTabs()
        }
        tabWeb.setOnClickListener {
            UiKit.hapticTick(it)
            selectedProvider = Prefs.AI_PROVIDER_GEMINI_WEB
            if (nameEt.text.toString().trim().isEmpty()) {
                nameEt.setText("免费 Gemini Web")
            }
            renderProviderTabs()
        }
        renderProviderTabs()

        fun buildDraftProfile(requireName: Boolean): AiSearchProfile? {
            val nm = nameEt.text.toString().trim()
            if (requireName && nm.isEmpty()) {
                Toast.makeText(this@MainActivity, "请先填写方案名称", Toast.LENGTH_SHORT).show()
                return null
            }
            val u = apiUrlEt.text.toString().trim()
            val k = apiKeyEt.text.toString().trim()
            val m = modelEt.text.toString().trim()
            if (selectedProvider == Prefs.AI_PROVIDER_OPENAI) {
                if (!u.startsWith("http://") && !u.startsWith("https://")) {
                    Toast.makeText(this@MainActivity, "请填写以 http:// 或 https:// 开头的 API 地址", Toast.LENGTH_SHORT).show()
                    return null
                }
                if (k.length < 4) {
                    Toast.makeText(this@MainActivity, "请填写有效的 API 密钥", Toast.LENGTH_SHORT).show()
                    return null
                }
            }
            return AiSearchProfile(
                id = editing?.id.orEmpty(),
                name = nm.ifBlank { if (selectedProvider == Prefs.AI_PROVIDER_GEMINI_WEB) "免费 Gemini Web" else "自定义 API" },
                provider = selectedProvider,
                apiUrl = u,
                apiKey = k,
                model = m,
            )
        }

        // Row 1: Test Connectivity Button
        val testConnBtn = UiKit.createButton(this, "⚡ 测试连通性", "#1E293B", "#2B3A52", "#475569", "#7DD3FC", 12) {
            val serverUrl = Prefs.getServerUrl(this@MainActivity)
            val tok = Prefs.getApiToken(this@MainActivity)
            if (serverUrl.isBlank() || tok.isBlank()) {
                Toast.makeText(this@MainActivity, "请先配置并登录图库服务器", Toast.LENGTH_SHORT).show()
                return@createButton
            }
            val draft = buildDraftProfile(requireName = false) ?: return@createButton
            testStatusTv.visibility = View.VISIBLE
            testStatusTv.text = "⏳ 正在测试连通性..."
            testStatusTv.setTextColor(UiKit.Colors.BLUE)
            Thread {
                try {
                    val res = ApiClient.testAiSearchProfile(serverUrl, tok, draft)
                    runOnUiThread {
                        if (res.ok) {
                            testStatusTv.text = "✅ ${res.message.ifBlank { "连通成功（${res.model} · ${res.latencyMs}ms）" }}"
                            testStatusTv.setTextColor(UiKit.Colors.GREEN)
                        } else {
                            testStatusTv.text = "❌ ${res.error.ifBlank { "连通失败" }}"
                            testStatusTv.setTextColor(UiKit.Colors.RED)
                        }
                    }
                } catch (e: Exception) {
                    runOnUiThread {
                        testStatusTv.text = "❌ 测试异常：${e.message?.take(80)}"
                        testStatusTv.setTextColor(UiKit.Colors.RED)
                    }
                }
            }.start()
        }
        card.addView(testConnBtn, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, dp(42)
        ).apply { bottomMargin = dp(10) })

        // Row 2: Cancel / (Optional Delete) / Save Profile
        var dlgRef: AlertDialog? = null
        val btnRow = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        val cancelBtn = UiKit.createButton(this, "取消", "#232632", "#2F3342", "#35394A", "#E5E5EA", 12) {
            dlgRef?.dismiss()
        }
        btnRow.addView(cancelBtn, LinearLayout.LayoutParams(0, dp(44), 0.9f).apply { rightMargin = dp(8) })

        if (canDelete && editing != null) {
            val delBtn = UiKit.createButton(this, "删除", "#5C1B1B", "#7F1D1D", "#F87171", "#FCA5A5", 12) {
                UiKit.showConfirmDialog(
                    ctx = this@MainActivity,
                    title = "删除 AI 搜图方案",
                    message = "确定删除「${editing.name}」吗？",
                    confirmLabel = "删除",
                    destructive = true,
                ) {
                    Prefs.deleteAiSearchProfile(this@MainActivity, editing.id)
                    renderAiProfilesUi()
                    dlgRef?.dismiss()
                    Toast.makeText(this@MainActivity, "已删除方案「${editing.name}」", Toast.LENGTH_SHORT).show()
                }
            }
            btnRow.addView(delBtn, LinearLayout.LayoutParams(0, dp(44), 0.75f).apply { rightMargin = dp(8) })
        }

        val saveBtn = UiKit.createButton(this, "💾 保存方案", "#4F46E5", "#4338CA", "#818CF8", "#FFFFFF", 12) {
            val draft = buildDraftProfile(requireName = true) ?: return@createButton
            val saved = Prefs.saveAiSearchProfile(this@MainActivity, draft, setActive = isNew)
            renderAiProfilesUi()
            dlgRef?.dismiss()
            Toast.makeText(this@MainActivity, "✅ 已保存方案「${saved.name}」", Toast.LENGTH_SHORT).show()
        }
        btnRow.addView(saveBtn, LinearLayout.LayoutParams(0, dp(44), 1.35f))
        card.addView(btnRow)

        dlgRef = UiKit.showDarkCardDialog(this, scroll, widthRatio = 0.92f)
    }

    private enum class HostFieldKey {
        ENDPOINT,
        TOKEN,
        ACCESS_KEY,
        BUCKET_OR_REPO,
        REGION_OR_BRANCH,
        PATH_PREFIX,
        CUSTOM_DOMAIN,
        FILE_FIELD,
        URL_JSON_PATH,
        DELETE_URL_JSON_PATH,
        HEADERS_JSON,
        EXTRA_FORM_JSON,
    }

    private data class HostFieldSpec(
        val key: HostFieldKey,
        val label: String,
        val hint: String,
        val inputType: Int = InputType.TYPE_CLASS_TEXT,
        val withPaste: Boolean = false,
    )

    /**
     * Public entry point for [GalleryTabController] to open the image host editor when no host is configured.
     */
    fun openImageHostEditorFromExternal(onSaved: (() -> Unit)? = null) {
        openImageHostProfileEditorDialog(existing = null, onSaved = onSaved)
    }

    private fun renderImageHostProfilesUi() {
        if (!::imageHostProfilesListBox.isInitialized) return
        val profiles = ImageHostStorage.getProfiles(this)
        val activeId = ImageHostStorage.getActiveProfileId(this)

        imageHostProfilesListBox.removeAllViews()
        if (profiles.isEmpty()) {
            imageHostProfilesListBox.addView(TextView(this).apply {
                text = "未配置图床"
                textSize = 12.5f
                setTextColor(UiKit.Colors.TEXT_TERTIARY)
                setPadding(dp(12), dp(11), dp(12), dp(11))
                background = UiKit.roundedBg(this@MainActivity, UiKit.Colors.SURFACE_INSET, UiKit.Colors.SEPARATOR, 12)
            }, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
            ))
            return
        }

        profiles.forEachIndexed { idx, prof ->
            val isSelected = prof.id == activeId
            val row = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                setPadding(dp(11), dp(10), dp(10), dp(10))
                background = UiKit.clickableBg(
                    this@MainActivity,
                    if (isSelected) Color.parseColor("#1D1B3A") else UiKit.Colors.SURFACE_INSET,
                    UiKit.Colors.SURFACE_CARD_PRESSED,
                    if (isSelected) Color.parseColor("#818CF8") else UiKit.Colors.SEPARATOR,
                    12
                )
                UiKit.attachSpringPress(this, 0.98f)
                setOnClickListener {
                    UiKit.hapticTick(this)
                    if (!isSelected) {
                        ImageHostStorage.setActiveProfileId(this@MainActivity, prof.id)
                        renderImageHostProfilesUi()
                        Toast.makeText(
                            this@MainActivity,
                            "已切换默认图床：${prof.name.ifBlank { prof.type.label }}",
                            Toast.LENGTH_SHORT
                        ).show()
                    }
                }
            }

            val radioTv = TextView(this).apply {
                text = if (isSelected) "✓" else ""
                textSize = 12f
                gravity = Gravity.CENTER
                setTextColor(Color.WHITE)
                setTypeface(typeface, android.graphics.Typeface.BOLD)
                background = UiKit.roundedBg(
                    this@MainActivity,
                    if (isSelected) Color.parseColor("#6366F1") else Color.TRANSPARENT,
                    if (isSelected) Color.parseColor("#A5B4FC") else UiKit.Colors.TEXT_TERTIARY,
                    11
                )
            }
            row.addView(radioTv, LinearLayout.LayoutParams(dp(22), dp(22)).apply { rightMargin = dp(10) })

            val infoCol = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
            val titleRow = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
            }
            titleRow.addView(TextView(this).apply {
                text = prof.name.ifBlank { prof.type.label }
                textSize = 13.5f
                setTextColor(if (isSelected) Color.WHITE else UiKit.Colors.TEXT_PRIMARY)
                setTypeface(typeface, android.graphics.Typeface.BOLD)
                maxLines = 1
                ellipsize = TextUtils.TruncateAt.END
            }, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(6) })

            titleRow.addView(TextView(this).apply {
                text = prof.type.shortLabel
                textSize = 10f
                setTextColor(Color.parseColor("#93C5FD"))
                setTypeface(typeface, android.graphics.Typeface.BOLD)
                setPadding(dp(6), dp(2), dp(6), dp(2))
                background = UiKit.roundedBg(
                    this@MainActivity,
                    Color.parseColor("#172554"),
                    Color.parseColor("#3B82F6"),
                    7
                )
            })

            if (isSelected) {
                titleRow.addView(TextView(this).apply {
                    text = "默认"
                    textSize = 10f
                    setTextColor(Color.parseColor("#6EE7B7"))
                    setTypeface(typeface, android.graphics.Typeface.BOLD)
                    setPadding(dp(6), dp(2), dp(6), dp(2))
                    background = UiKit.roundedBg(
                        this@MainActivity,
                        Color.parseColor("#064E3B"),
                        Color.parseColor("#10B981"),
                        7
                    )
                }, LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT
                ).apply { leftMargin = dp(4) })
            }
            infoCol.addView(titleRow)

            infoCol.addView(TextView(this).apply {
                text = prof.subtitle().ifBlank { prof.type.label }
                textSize = 11.5f
                setTextColor(if (isSelected) Color.parseColor("#C7D2FE") else UiKit.Colors.TEXT_SECONDARY)
                maxLines = 1
                ellipsize = TextUtils.TruncateAt.END
                setPadding(0, dp(3), 0, 0)
            })
            row.addView(infoCol, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(8) })

            val editBtn = TextView(this).apply {
                text = "编辑"
                textSize = 12f
                setTextColor(Color.parseColor("#E0E7FF"))
                setTypeface(typeface, android.graphics.Typeface.BOLD)
                setPadding(dp(10), dp(6), dp(10), dp(6))
                background = UiKit.clickableBg(
                    this@MainActivity,
                    Color.parseColor("#252836"),
                    Color.parseColor("#373B4E"),
                    Color.parseColor("#3E445B"),
                    9
                )
                UiKit.attachSpringPress(this, 0.94f)
                setOnClickListener {
                    UiKit.hapticTick(this)
                    openImageHostProfileEditorDialog(existing = prof)
                }
            }
            row.addView(editBtn)

            imageHostProfilesListBox.addView(row, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply {
                if (idx < profiles.lastIndex) bottomMargin = dp(8)
            })
        }
    }

    private fun hostFieldSpecsFor(type: ImageHostProviderType): List<HostFieldSpec> {
        val uriType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI
        val secretType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD
        val plainType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
        return when (type) {
            ImageHostProviderType.SELF_HOSTED -> listOf(
                HostFieldSpec(HostFieldKey.ENDPOINT, "服务器地址（可选）", "https://img.example.com", uriType),
                HostFieldSpec(HostFieldKey.TOKEN, "API 口令（可选）", "留空沿用当前登录口令", secretType, withPaste = true),
            )
            ImageHostProviderType.LSKY_PRO -> listOf(
                HostFieldSpec(HostFieldKey.ENDPOINT, "接口地址", "https://host/api/v1/upload", uriType),
                HostFieldSpec(HostFieldKey.TOKEN, "Token（可选）", "Bearer Token", secretType, withPaste = true),
                HostFieldSpec(HostFieldKey.BUCKET_OR_REPO, "策略 ID（可选）", "strategy_id", plainType),
            )
            ImageHostProviderType.SMMS -> listOf(
                HostFieldSpec(HostFieldKey.TOKEN, "API Token", "SM.MS API Token", secretType, withPaste = true),
                HostFieldSpec(HostFieldKey.ENDPOINT, "接口地址（可选）", "https://smms.app/api/v2/upload", uriType),
            )
            ImageHostProviderType.IMGBB -> listOf(
                HostFieldSpec(HostFieldKey.TOKEN, "API Key", "ImgBB API Key", secretType, withPaste = true),
            )
            ImageHostProviderType.IMGUR -> listOf(
                HostFieldSpec(HostFieldKey.TOKEN, "Access Token（可选）", "Bearer Access Token", secretType, withPaste = true),
                HostFieldSpec(HostFieldKey.ACCESS_KEY, "Client-ID（可选）", "Client-ID", secretType, withPaste = true),
            )
            ImageHostProviderType.CHEVERETO -> listOf(
                HostFieldSpec(HostFieldKey.ENDPOINT, "接口地址", "https://host/api/1/upload", uriType),
                HostFieldSpec(HostFieldKey.TOKEN, "API Key", "Chevereto API Key", secretType, withPaste = true),
            )
            ImageHostProviderType.GITHUB -> listOf(
                HostFieldSpec(HostFieldKey.BUCKET_OR_REPO, "仓库（owner/repo）", "owner/repo", plainType),
                HostFieldSpec(HostFieldKey.REGION_OR_BRANCH, "分支", "main", plainType),
                HostFieldSpec(HostFieldKey.PATH_PREFIX, "目录前缀（可选）", "images", plainType),
                HostFieldSpec(HostFieldKey.TOKEN, "PAT Token", "GitHub PAT Token", secretType, withPaste = true),
                HostFieldSpec(HostFieldKey.CUSTOM_DOMAIN, "自定义域名（可选）", "https://img.example.com", uriType),
            )
            ImageHostProviderType.S3 -> listOf(
                HostFieldSpec(HostFieldKey.ENDPOINT, "Endpoint", "https://<id>.r2.cloudflarestorage.com", uriType),
                HostFieldSpec(HostFieldKey.BUCKET_OR_REPO, "Bucket", "bucket-name", plainType),
                HostFieldSpec(HostFieldKey.REGION_OR_BRANCH, "Region", "auto", plainType),
                HostFieldSpec(HostFieldKey.ACCESS_KEY, "Access Key", "Access Key ID", secretType, withPaste = true),
                HostFieldSpec(HostFieldKey.TOKEN, "Secret Key", "Secret Access Key", secretType, withPaste = true),
                HostFieldSpec(HostFieldKey.CUSTOM_DOMAIN, "公开访问域名", "https://img.example.com", uriType),
                HostFieldSpec(HostFieldKey.PATH_PREFIX, "目录前缀（可选）", "uploads", plainType),
            )
            ImageHostProviderType.CUSTOM_HTTP -> listOf(
                HostFieldSpec(HostFieldKey.ENDPOINT, "上传接口 URL", "https://img.example.com/api/v1/upload", uriType),
                HostFieldSpec(HostFieldKey.FILE_FIELD, "文件字段名", "file", plainType),
                HostFieldSpec(HostFieldKey.URL_JSON_PATH, "URL 提取路径", "data.url", plainType),
                HostFieldSpec(HostFieldKey.DELETE_URL_JSON_PATH, "删除链接路径（可选）", "data.delete_url", plainType),
                HostFieldSpec(HostFieldKey.HEADERS_JSON, "请求头 JSON（可选）", "{\"Authorization\":\"Bearer ...\"}", plainType),
                HostFieldSpec(HostFieldKey.EXTRA_FORM_JSON, "附加表单 JSON（可选）", "{\"album\":\"default\"}", plainType),
            )
        }
    }

    private fun isValidHttpUrl(raw: String): Boolean {
        if (raw.isBlank()) return false
        return try {
            val uri = URI(raw.trim())
            val scheme = uri.scheme?.lowercase(Locale.ROOT).orEmpty()
            (scheme == "http" || scheme == "https") && !uri.host.isNullOrBlank()
        } catch (_: Exception) {
            false
        }
    }

    private fun isValidJsonObject(raw: String): Boolean {
        return try {
            JSONObject(raw.trim())
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun buildValidatedImageHostDraft(
        existing: ImageHostProfile?,
        type: ImageHostProviderType,
        rawName: String,
        values: Map<HostFieldKey, String>,
        pathStyle: Boolean,
    ): Pair<ImageHostProfile?, String?> {
        fun v(key: HostFieldKey): String = values[key]?.trim().orEmpty()
        val endpoint = v(HostFieldKey.ENDPOINT)
        val token = v(HostFieldKey.TOKEN)
        val accessKey = v(HostFieldKey.ACCESS_KEY)
        val bucketOrRepo = v(HostFieldKey.BUCKET_OR_REPO)
        val regionOrBranch = v(HostFieldKey.REGION_OR_BRANCH)
        val pathPrefix = v(HostFieldKey.PATH_PREFIX)
        val customDomain = v(HostFieldKey.CUSTOM_DOMAIN)
        val fileField = v(HostFieldKey.FILE_FIELD)
        val urlJsonPath = v(HostFieldKey.URL_JSON_PATH)
        val deleteUrlJsonPath = v(HostFieldKey.DELETE_URL_JSON_PATH)
        val headersJson = v(HostFieldKey.HEADERS_JSON)
        val extraFormJson = v(HostFieldKey.EXTRA_FORM_JSON)

        when (type) {
            ImageHostProviderType.SELF_HOSTED -> {
                if (endpoint.isNotEmpty() && !isValidHttpUrl(endpoint)) {
                    return Pair(null, "服务器地址需以 http:// 或 https:// 开头")
                }
            }
            ImageHostProviderType.LSKY_PRO -> {
                if (!isValidHttpUrl(endpoint)) return Pair(null, "请填写有效的接口地址")
            }
            ImageHostProviderType.SMMS -> {
                if (token.isEmpty()) return Pair(null, "请填写 API Token")
                if (endpoint.isNotEmpty() && !isValidHttpUrl(endpoint)) {
                    return Pair(null, "接口地址需以 http:// 或 https:// 开头")
                }
            }
            ImageHostProviderType.IMGBB -> {
                if (token.isEmpty()) return Pair(null, "请填写 API Key")
            }
            ImageHostProviderType.IMGUR -> {
                if (token.isEmpty() && accessKey.isEmpty()) {
                    return Pair(null, "请填写 Access Token 或 Client-ID")
                }
            }
            ImageHostProviderType.CHEVERETO -> {
                if (!isValidHttpUrl(endpoint)) return Pair(null, "请填写有效的接口地址")
                if (token.isEmpty()) return Pair(null, "请填写 API Key")
            }
            ImageHostProviderType.GITHUB -> {
                val parts = bucketOrRepo.split("/")
                if (parts.size != 2 || parts[0].isBlank() || parts[1].isBlank()) {
                    return Pair(null, "请按 owner/repo 格式填写仓库")
                }
                if (token.isEmpty()) return Pair(null, "请填写 PAT Token")
                if (customDomain.isNotEmpty()) {
                    val sanitizedTemplateUrl = customDomain
                        .replace("{repo}", "x")
                        .replace("{branch}", "x")
                        .replace("{path}", "x")
                    if (!isValidHttpUrl(sanitizedTemplateUrl)) {
                        return Pair(null, "自定义域名需以 http:// 或 https:// 开头")
                    }
                }
            }
            ImageHostProviderType.S3 -> {
                if (!isValidHttpUrl(endpoint)) return Pair(null, "请填写有效的 Endpoint")
                if (bucketOrRepo.isEmpty()) return Pair(null, "请填写 Bucket")
                if (accessKey.isEmpty()) return Pair(null, "请填写 Access Key")
                if (token.isEmpty()) return Pair(null, "请填写 Secret Key")
                if (customDomain.isNotEmpty() && !isValidHttpUrl(customDomain)) {
                    return Pair(null, "公开访问域名需以 http:// 或 https:// 开头")
                }
            }
            ImageHostProviderType.CUSTOM_HTTP -> {
                if (!isValidHttpUrl(endpoint)) return Pair(null, "请填写有效的上传接口 URL")
                if (headersJson.isNotEmpty() && !isValidJsonObject(headersJson)) {
                    return Pair(null, "请求头 JSON 格式无效")
                }
                if (extraFormJson.isNotEmpty() && !isValidJsonObject(extraFormJson)) {
                    return Pair(null, "附加表单 JSON 格式无效")
                }
            }
        }

        val finalName = rawName.trim().ifBlank { type.label }
        val baseId = existing?.id.orEmpty()
        val draft = when (type) {
            ImageHostProviderType.SELF_HOSTED -> ImageHostProfile(
                id = baseId, name = finalName, type = type,
                endpoint = endpoint, token = token,
            )
            ImageHostProviderType.LSKY_PRO -> ImageHostProfile(
                id = baseId, name = finalName, type = type,
                endpoint = endpoint, token = token, bucketOrRepo = bucketOrRepo,
            )
            ImageHostProviderType.SMMS -> ImageHostProfile(
                id = baseId, name = finalName, type = type,
                endpoint = endpoint, token = token,
            )
            ImageHostProviderType.IMGBB -> ImageHostProfile(
                id = baseId, name = finalName, type = type,
                token = token,
            )
            ImageHostProviderType.IMGUR -> ImageHostProfile(
                id = baseId, name = finalName, type = type,
                token = token, accessKey = accessKey,
            )
            ImageHostProviderType.CHEVERETO -> ImageHostProfile(
                id = baseId, name = finalName, type = type,
                endpoint = endpoint, token = token,
            )
            ImageHostProviderType.GITHUB -> ImageHostProfile(
                id = baseId, name = finalName, type = type,
                token = token,
                bucketOrRepo = bucketOrRepo,
                regionOrBranch = regionOrBranch.ifBlank { "main" },
                pathPrefix = pathPrefix,
                customDomain = customDomain,
            )
            ImageHostProviderType.S3 -> ImageHostProfile(
                id = baseId, name = finalName, type = type,
                endpoint = endpoint,
                token = token,
                accessKey = accessKey,
                bucketOrRepo = bucketOrRepo,
                regionOrBranch = regionOrBranch.ifBlank { "auto" },
                pathPrefix = pathPrefix,
                customDomain = customDomain,
                pathStyle = pathStyle,
            )
            ImageHostProviderType.CUSTOM_HTTP -> ImageHostProfile(
                id = baseId, name = finalName, type = type,
                endpoint = endpoint,
                fileField = fileField.ifBlank { "file" },
                headersJson = headersJson,
                extraFormJson = extraFormJson,
                urlJsonPath = urlJsonPath.ifBlank { "data.url" },
                deleteUrlJsonPath = deleteUrlJsonPath,
            )
        }
        return Pair(draft, null)
    }

    private fun openImageHostProfileEditorDialog(
        existing: ImageHostProfile?,
        onSaved: (() -> Unit)? = null,
    ) {
        var selectedType = existing?.type ?: ImageHostProviderType.SELF_HOSTED
        var pathStyleVal = existing?.pathStyle ?: true
        var testSeq = 0

        val scroll = ScrollView(this).apply { isVerticalScrollBarEnabled = false }
        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = UiKit.roundedBg(this@MainActivity, UiKit.Colors.SURFACE_MODAL, UiKit.Colors.STROKE_SUBTLE, 20)
            setPadding(dp(18), dp(18), dp(18), dp(16))
        }
        scroll.addView(card)

        card.addView(TextView(this).apply {
            text = if (existing == null) "🌐 添加图床" else "🌐 编辑图床"
            textSize = 17.5f
            setTextColor(UiKit.Colors.TEXT_PRIMARY)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(0, 0, 0, dp(12))
        })

        // Horizontal type chip selector
        val chipScroll = HorizontalScrollView(this).apply {
            isHorizontalScrollBarEnabled = false
            overScrollMode = View.OVER_SCROLL_NEVER
        }
        val chipRow = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        chipScroll.addView(chipRow)
        card.addView(chipScroll, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(12) })

        fun makeLabelTv(title: String): TextView = TextView(this).apply {
            text = title
            textSize = 12f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(2), 0, 0, dp(4))
        }

        // Common Name field
        card.addView(makeLabelTv("名称"))
        val nameEt = UiKit.createDarkInput(this, selectedType.label, existing?.name.orEmpty())
        card.addView(nameEt, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(10) })

        // Pre-allocate inputs per underlying property so switching chips preserves typed values
        val initialValues = mapOf(
            HostFieldKey.ENDPOINT to existing?.endpoint.orEmpty(),
            HostFieldKey.TOKEN to existing?.token.orEmpty(),
            HostFieldKey.ACCESS_KEY to existing?.accessKey.orEmpty(),
            HostFieldKey.BUCKET_OR_REPO to existing?.bucketOrRepo.orEmpty(),
            HostFieldKey.REGION_OR_BRANCH to if (existing != null && (existing.type == ImageHostProviderType.GITHUB || existing.type == ImageHostProviderType.S3)) {
                existing.regionOrBranch
            } else {
                ""
            },
            HostFieldKey.PATH_PREFIX to existing?.pathPrefix.orEmpty(),
            HostFieldKey.CUSTOM_DOMAIN to existing?.customDomain.orEmpty(),
            HostFieldKey.FILE_FIELD to if (existing != null && existing.type == ImageHostProviderType.CUSTOM_HTTP) existing.fileField else "",
            HostFieldKey.URL_JSON_PATH to if (existing != null && existing.type == ImageHostProviderType.CUSTOM_HTTP) existing.urlJsonPath else "",
            HostFieldKey.DELETE_URL_JSON_PATH to existing?.deleteUrlJsonPath.orEmpty(),
            HostFieldKey.HEADERS_JSON to existing?.headersJson.orEmpty(),
            HostFieldKey.EXTRA_FORM_JSON to existing?.extraFormJson.orEmpty(),
        )
        val inputs = HostFieldKey.values().associateWith { key ->
            UiKit.createDarkInput(this, "", initialValues[key].orEmpty())
        }

        val (pathStyleRow, _) = UiKit.createSwitchRow(
            ctx = this,
            title = "Path-Style 路径",
            checked = pathStyleVal,
            accentColor = UiKit.Colors.INDIGO,
        ) { enabled ->
            pathStyleVal = enabled
        }
        val pathStyleBox = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = UiKit.roundedBg(this@MainActivity, UiKit.Colors.SURFACE_INSET, UiKit.Colors.STROKE_SUBTLE, 12)
            setPadding(dp(12), dp(2), dp(12), dp(2))
            addView(pathStyleRow)
        }

        val fieldsBox = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        card.addView(fieldsBox)

        val testStatusTv = TextView(this).apply {
            textSize = 12f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            visibility = View.GONE
            setPadding(dp(2), dp(2), dp(2), dp(10))
        }
        card.addView(testStatusTv)

        fun buildLabelRowWithPaste(label: String, targetEt: EditText): View {
            val row = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                setPadding(0, 0, 0, dp(4))
            }
            row.addView(TextView(this).apply {
                text = label
                textSize = 12f
                setTextColor(UiKit.Colors.TEXT_SECONDARY)
                setTypeface(typeface, android.graphics.Typeface.BOLD)
                setPadding(dp(2), 0, 0, 0)
            }, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
            row.addView(TextView(this).apply {
                text = "📋 粘贴"
                textSize = 11f
                setTextColor(Color.parseColor("#93C5FD"))
                setTypeface(typeface, android.graphics.Typeface.BOLD)
                setPadding(dp(8), dp(2), dp(8), dp(2))
                background = UiKit.clickableBg(
                    this@MainActivity,
                    Color.parseColor("#172554"),
                    Color.parseColor("#1E3A8A"),
                    Color.parseColor("#3B82F6"),
                    8
                )
                UiKit.attachSpringPress(this, 0.94f)
                setOnClickListener {
                    UiKit.hapticTick(this)
                    val cm = getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
                    val clip = cm?.primaryClip?.takeIf { it.itemCount > 0 }
                        ?.getItemAt(0)?.coerceToText(this@MainActivity)?.toString()?.trim().orEmpty()
                    if (clip.isBlank()) {
                        Toast.makeText(this@MainActivity, "剪贴板为空", Toast.LENGTH_SHORT).show()
                    } else {
                        targetEt.setText(clip)
                        targetEt.setSelection(clip.length)
                        Toast.makeText(this@MainActivity, "已粘贴", Toast.LENGTH_SHORT).show()
                    }
                }
            })
            return row
        }

        fun renderTypeFields() {
            nameEt.hint = selectedType.label
            fieldsBox.removeAllViews()
            for (spec in hostFieldSpecsFor(selectedType)) {
                val et = inputs[spec.key] ?: continue
                et.hint = spec.hint
                et.inputType = spec.inputType
                et.typeface = android.graphics.Typeface.DEFAULT
                et.isSingleLine = true
                if (spec.withPaste) {
                    fieldsBox.addView(buildLabelRowWithPaste(spec.label, et), LinearLayout.LayoutParams(
                        LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
                    ))
                } else {
                    fieldsBox.addView(makeLabelTv(spec.label))
                }
                fieldsBox.addView(et, LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
                ).apply { bottomMargin = dp(10) })
            }
            if (selectedType == ImageHostProviderType.S3) {
                fieldsBox.addView(pathStyleBox, LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
                ).apply { bottomMargin = dp(10) })
            }
        }

        var dlgRef: AlertDialog? = null
        lateinit var testConnBtn: TextView

        val typeChips = mutableListOf<Pair<ImageHostProviderType, TextView>>()
        fun refreshTypeChips() {
            for ((t, tv) in typeChips) {
                val active = t == selectedType
                tv.setTextColor(if (active) Color.WHITE else Color.parseColor("#CBD5E1"))
                tv.background = UiKit.clickableBg(
                    this@MainActivity,
                    if (active) Color.parseColor("#4F46E5") else UiKit.Colors.SURFACE_INSET,
                    Color.parseColor("#4338CA"),
                    if (active) Color.parseColor("#818CF8") else UiKit.Colors.SEPARATOR,
                    14
                )
            }
        }

        val allTypes = ImageHostProviderType.values()
        allTypes.forEachIndexed { idx, providerType ->
            val chip = TextView(this).apply {
                text = providerType.shortLabel
                textSize = 12f
                setTypeface(typeface, android.graphics.Typeface.BOLD)
                setPadding(dp(11), dp(6), dp(11), dp(6))
                UiKit.attachSpringPress(this, 0.94f)
                setOnClickListener {
                    UiKit.hapticTick(this)
                    if (selectedType != providerType) {
                        selectedType = providerType
                        testSeq++
                        testStatusTv.visibility = View.GONE
                        testConnBtn.isEnabled = true
                        testConnBtn.alpha = 1f
                        refreshTypeChips()
                        renderTypeFields()
                    }
                }
            }
            typeChips.add(Pair(providerType, chip))
            chipRow.addView(chip, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply {
                if (idx < allTypes.lastIndex) rightMargin = dp(6)
            })
        }
        refreshTypeChips()
        renderTypeFields()
        chipScroll.post {
            val activeChip = typeChips.firstOrNull { it.first == selectedType }?.second ?: return@post
            val targetX = (activeChip.left - dp(24)).coerceAtLeast(0)
            chipScroll.smoothScrollTo(targetX, 0)
        }

        fun collectValues(): Map<HostFieldKey, String> =
            inputs.mapValues { (_, et) -> et.text.toString() }

        testConnBtn = UiKit.createButton(this, "⚡ 测试连接", "#1E293B", "#2B3A52", "#475569", "#7DD3FC", 12) {
            val (draft, err) = buildValidatedImageHostDraft(
                existing = existing,
                type = selectedType,
                rawName = nameEt.text.toString(),
                values = collectValues(),
                pathStyle = pathStyleVal,
            )
            if (draft == null) {
                Toast.makeText(this@MainActivity, err ?: "请检查配置", Toast.LENGTH_SHORT).show()
                return@createButton
            }
            val fallbackUrl = Prefs.getServerUrl(this@MainActivity)
            val fallbackTok = Prefs.getApiToken(this@MainActivity)
            if (draft.type == ImageHostProviderType.SELF_HOSTED && draft.endpoint.isBlank() && fallbackUrl.isBlank()) {
                Toast.makeText(this@MainActivity, "请先配置图库服务器或填写服务器地址", Toast.LENGTH_SHORT).show()
                return@createButton
            }
            val seq = ++testSeq
            testConnBtn.isEnabled = false
            testConnBtn.alpha = 0.6f
            testStatusTv.visibility = View.VISIBLE
            testStatusTv.text = "⏳ 正在测试连接..."
            testStatusTv.setTextColor(UiKit.Colors.BLUE)
            Thread {
                val res = try {
                    ImageHostClient.testConnection(this@MainActivity, draft, fallbackUrl, fallbackTok)
                } catch (e: Exception) {
                    ImageHostTestResult(false, e.message?.take(60) ?: "测试异常")
                }
                runOnUiThread {
                    if (isFinishing || isDestroyed || dlgRef?.isShowing != true) return@runOnUiThread
                    if (seq != testSeq) return@runOnUiThread
                    testConnBtn.isEnabled = true
                    testConnBtn.alpha = 1f
                    val msg = res.message.ifBlank { if (res.ok) "连接成功" else "连接失败" }
                    testStatusTv.text = if (res.ok) "✅ $msg" else "❌ $msg"
                    testStatusTv.setTextColor(if (res.ok) UiKit.Colors.GREEN else UiKit.Colors.RED)
                    Toast.makeText(this@MainActivity, if (res.ok) "✅ $msg" else "❌ $msg", Toast.LENGTH_SHORT).show()
                }
            }.start()
        }
        card.addView(testConnBtn, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, dp(42)
        ).apply { bottomMargin = dp(10) })

        val btnRow = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        val cancelBtn = UiKit.createButton(this, "取消", "#232632", "#2F3342", "#35394A", "#E5E5EA", 12) {
            dlgRef?.dismiss()
        }
        btnRow.addView(cancelBtn, LinearLayout.LayoutParams(0, dp(44), 0.9f).apply { rightMargin = dp(8) })

        if (existing != null) {
            val delBtn = UiKit.createButton(this, "删除", "#5C1B1B", "#7F1D1D", "#F87171", "#FCA5A5", 12) {
                UiKit.showConfirmDialog(
                    ctx = this@MainActivity,
                    title = "删除图床",
                    message = "确定删除「${existing.name.ifBlank { existing.type.label }}」吗？",
                    confirmLabel = "删除",
                    destructive = true,
                ) {
                    ImageHostStorage.deleteProfile(this@MainActivity, existing.id)
                    renderImageHostProfilesUi()
                    dlgRef?.dismiss()
                    Toast.makeText(this@MainActivity, "已删除", Toast.LENGTH_SHORT).show()
                }
            }
            btnRow.addView(delBtn, LinearLayout.LayoutParams(0, dp(44), 0.75f).apply { rightMargin = dp(8) })
        }

        val saveBtn = UiKit.createButton(this, "保存", "#4F46E5", "#4338CA", "#818CF8", "#FFFFFF", 12) {
            val (draft, err) = buildValidatedImageHostDraft(
                existing = existing,
                type = selectedType,
                rawName = nameEt.text.toString(),
                values = collectValues(),
                pathStyle = pathStyleVal,
            )
            if (draft == null) {
                Toast.makeText(this@MainActivity, err ?: "请检查配置", Toast.LENGTH_SHORT).show()
                return@createButton
            }
            val isActive = existing != null && existing.id == ImageHostStorage.getActiveProfileId(this@MainActivity)
            val saved = ImageHostStorage.saveProfile(
                this@MainActivity,
                draft,
                setActive = existing == null || isActive,
            )
            renderImageHostProfilesUi()
            dlgRef?.dismiss()
            Toast.makeText(this@MainActivity, "已保存「${saved.name}」", Toast.LENGTH_SHORT).show()
            onSaved?.invoke()
        }
        btnRow.addView(saveBtn, LinearLayout.LayoutParams(0, dp(44), 1.35f))
        card.addView(btnRow)

        dlgRef = UiKit.showDarkCardDialog(this, scroll, widthRatio = 0.92f)
    }

    private fun confirmResetSendStats() {
        val url = Prefs.getServerUrl(this)
        val tok = Prefs.getApiToken(this)
        if (url.isBlank() || tok.isBlank()) {
            Toast.makeText(this, "请先配置并登录服务器", Toast.LENGTH_SHORT).show()
            return
        }
        UiKit.showConfirmDialog(
            ctx = this,
            title = "重置发图频次统计",
            message = "将清空全部图片的发送次数与近期常用加权（不影响原图、标签和 ⭐ 收藏置顶），确定重置吗？",
            confirmLabel = "确认重置",
            destructive = true,
        ) {
            ioExecutor.execute {
                try {
                    val count = ApiClient.resetSendStats(url, tok)
                    runOnUiThread {
                        val msg = if (count > 0) "✅ 已重置 $count 项发图频次统计" else "当前暂无需要重置的发图统计"
                        Toast.makeText(this@MainActivity, msg, Toast.LENGTH_SHORT).show()
                    }
                } catch (e: Exception) {
                    runOnUiThread {
                        Toast.makeText(this@MainActivity, "重置失败：${e.message}", Toast.LENGTH_LONG).show()
                    }
                }
            }
        }
    }

    private fun openTrashDialog() {
        if (!Prefs.isConfigured(this)) {
            Toast.makeText(this, "请先登录邮箱账号", Toast.LENGTH_SHORT).show()
            return
        }
        val url = Prefs.getServerUrl(this)
        val tok = Prefs.getApiToken(this)
        // Zero-flash Cupertino Dark Recycle Bin Modal: opens IMMEDIATELY with inline dark spinner!
        showTrashListDialog(url, tok)
    }

    private fun showTrashListDialog(url: String, tok: String) {
        val modalRoot = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = UiKit.roundedBg(this@MainActivity, UiKit.Colors.SURFACE_MODAL, UiKit.Colors.STROKE_SUBTLE, 22)
        }

        val hdr = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(18), dp(16), dp(14), dp(12))
        }
        val hdrCol = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        hdrCol.addView(TextView(this).apply {
            text = "回收站（保留 30 天）"
            textSize = 18f
            setTextColor(UiKit.Colors.TEXT_PRIMARY)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
        })
        val infoTv = TextView(this).apply {
            text = "正在加载回收站..."
            textSize = 12f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
            setPadding(0, dp(3), 0, 0)
        }
        hdrCol.addView(infoTv)
        val closeX = TextView(this).apply {
            text = "✕"
            textSize = 14f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
            gravity = Gravity.CENTER
            background = UiKit.clickableBg(this@MainActivity, Color.parseColor("#252834"), Color.parseColor("#35394A"), 0, 16)
            UiKit.attachSpringPress(this, 0.90f)
        }
        hdr.addView(hdrCol, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(8) })
        hdr.addView(closeX, LinearLayout.LayoutParams(dp(30), dp(30)))
        modalRoot.addView(hdr)
        modalRoot.addView(UiKit.createHairlineDivider(this))

        val bodyBox = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(14), dp(10), dp(14), dp(10))
        }
        val topActions = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            setPadding(0, 0, 0, dp(8))
        }
        bodyBox.addView(topActions)

        val listBox = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        val scroll = ScrollView(this).apply {
            isVerticalScrollBarEnabled = false
            addView(listBox)
        }
        bodyBox.addView(scroll, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, dp(370)))
        modalRoot.addView(bodyBox)

        modalRoot.addView(UiKit.createHairlineDivider(this))
        var dlgRef: AlertDialog? = null
        val doneBtn = UiKit.createButton(this, "完成", "#232632", "#2F3342", "#35394A", "#F2F2F7", 12) {
            dlgRef?.dismiss()
        }
        modalRoot.addView(doneBtn, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, dp(44)
        ).apply { setMargins(dp(14), dp(10), dp(14), dp(14)) })

        var renderTrashRef: ((TrashListResponse) -> Unit)? = null

        fun reloadTrashFromServer() {
            ioExecutor.execute {
                try {
                    val fresh = ApiClient.fetchTrash(url, tok)
                    runOnUiThread {
                        if (dlgRef?.isShowing == true) {
                            renderTrashRef?.invoke(fresh)
                        }
                        refreshAccountProfileAsync()
                        galleryController.refreshLibraries(silent = true)
                    }
                } catch (e: Exception) {
                    runOnUiThread {
                        infoTv.text = "加载失败：${e.message}"
                        Toast.makeText(this, "刷新回收站失败：${e.message}", Toast.LENGTH_SHORT).show()
                    }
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
                background = UiKit.clickableBg(this@MainActivity, Color.parseColor(bgHex), Color.parseColor("#2D3140"), 0, 9)
                UiKit.attachSpringPress(this, 0.94f)
                setOnClickListener {
                    UiKit.hapticTick(this)
                    onClick()
                }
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
            infoTv.text = "保留 ${data.retentionDays} 天自动清理（当前 ${data.total} 项$totalSizeStr）"
            topActions.removeAllViews()
            listBox.removeAllViews()

            if (data.items.isEmpty()) {
                topActions.visibility = View.GONE
                listBox.addView(TextView(this).apply {
                    text = "✨ 回收站是空的\n\n删除的图片、GIF 或视频会先保留 ${data.retentionDays} 天，\n期间随时可一键原样恢复"
                    textSize = 13.5f
                    setTextColor(UiKit.Colors.TEXT_SECONDARY)
                    setLineSpacing(dp(4).toFloat(), 1.0f)
                    setPadding(dp(12), dp(52), dp(12), dp(24))
                    gravity = Gravity.CENTER
                })
                return
            }

            topActions.visibility = View.VISIBLE
            val restoreAllBtn = makeTrashMiniBtn("↩️ 全部恢复 (${data.items.size})", "#30D158") {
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
            val emptyBtn = makeTrashMiniBtn("🧹 清空回收站", "#FF453A") {
                UiKit.showConfirmDialog(
                    ctx = this,
                    title = "确认清空回收站",
                    message = "将立即彻底清理回收站内全部 ${data.items.size} 项文件并释放空间，彻底清理后无法再恢复。",
                    confirmLabel = "确认清空",
                    destructive = true,
                ) {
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
            }
            topActions.addView(restoreAllBtn, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { rightMargin = dp(8) })
            topActions.addView(emptyBtn)

            for (item in data.items) {
                val card = LinearLayout(this).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER_VERTICAL
                    background = UiKit.roundedBg(this@MainActivity, UiKit.Colors.SURFACE_CARD, UiKit.Colors.STROKE_SUBTLE, 14)
                    setPadding(dp(10), dp(10), dp(10), dp(10))
                }

                val thumbView = ImageView(this).apply {
                    scaleType = ImageView.ScaleType.CENTER_CROP
                    background = UiKit.roundedBg(this@MainActivity, UiKit.Colors.SURFACE_INSET, UiKit.Colors.SEPARATOR, 10)
                    clipToOutline = true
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
                    textSize = 13f
                    setTextColor(UiKit.Colors.TEXT_PRIMARY)
                    setTypeface(typeface, android.graphics.Typeface.BOLD)
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.END
                })
                val szStr = formatTrashSize(item.sizeBytes).let { if (it.isNotBlank()) " · $it" else "" }
                rightCol.addView(TextView(this).apply {
                    text = "原库：${item.libraryName}$szStr · 剩余 ${item.daysLeft} 天"
                    textSize = 11.5f
                    setTextColor(UiKit.Colors.ORANGE)
                    setPadding(0, dp(2), 0, dp(7))
                })

                val btnRow = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
                btnRow.addView(
                    makeTrashMiniBtn("↩️ 恢复", "#30D158") {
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
                    LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply {
                        rightMargin = dp(8)
                    }
                )
                btnRow.addView(
                    makeTrashMiniBtn("彻底删除", "#FF453A") {
                        UiKit.showConfirmDialog(
                            ctx = this,
                            title = "确认彻底删除",
                            message = "立即彻底清理「$titleLabel」？清理后无法再恢复。",
                            confirmLabel = "彻底删除",
                            destructive = true,
                        ) {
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
                    }
                )
                rightCol.addView(btnRow)

                card.addView(rightCol, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
                listBox.addView(card, LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
                ).apply { bottomMargin = dp(8) })
            }
        }

        // Inline dark loading state while fetching (zero gray system popup!)
        topActions.visibility = View.GONE
        val loadRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER
            setPadding(dp(8), dp(64), dp(8), dp(24))
        }
        loadRow.addView(ProgressBar(this).apply {
            isIndeterminate = true
            indeterminateTintList = ColorStateList.valueOf(UiKit.Colors.BLUE)
        }, LinearLayout.LayoutParams(dp(22), dp(22)).apply { rightMargin = dp(10) })
        loadRow.addView(TextView(this).apply {
            text = "正在加载回收站..."
            textSize = 13.5f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
        })
        listBox.addView(loadRow)

        renderTrashRef = ::renderTrash
        val dlg = UiKit.showDarkCardDialog(this, modalRoot, widthRatio = 0.94f)
        dlgRef = dlg
        closeX.setOnClickListener {
            UiKit.hapticTick(it)
            dlg.dismiss()
        }
        reloadTrashFromServer()
    }

    private fun renderSyncProgress(prog: SyncProgress) {
        if (::settingsSyncProgressCard.isInitialized) {
            settingsSyncProgressCard.render(prog)
        }
        if (::homeSyncProgressCard.isInitialized) {
            if (prog.running || prog.phase == "done" || prog.phase == "error") {
                homeSyncProgressCard.render(prog)
            } else {
                homeSyncProgressCard.visibility = View.GONE
            }
        }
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

        // Open Sync Center IMMEDIATELY (zero flashing gray AlertDialog!), using cached albums if available and refreshing live in background!
        val uploadTargetName = currentProfile?.uploadLibraryName?.ifBlank { "未勾选（请在图库页勾选）" } ?: ""
        val handle = SyncCenterDialog.show(
            ctx = this,
            initialFolders = LocalSyncManager.cachedFolders,
            uploadTargetName = uploadTargetName,
            onRequestTrashUris = { uris, onDone ->
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && uris.isNotEmpty()) {
                    try {
                        pendingTrashDoneCallback = onDone
                        val pi = MediaStore.createTrashRequest(contentResolver, uris, true)
                        trashRequestLauncher.launch(IntentSenderRequest.Builder(pi.intentSender).build())
                    } catch (e: Exception) {
                        pendingTrashDoneCallback = null
                        Toast.makeText(this, "调起系统回收站失败：${e.message}", Toast.LENGTH_LONG).show()
                    }
                }
            },
        ) { startSyncNow ->
            renderSyncButtonUi()
            if (startSyncNow) {
                LocalSyncManager.triggerSyncNow(this, ignoreWifiGuard = true)
                Toast.makeText(this, "🚀 已开始 100% 原文件无损同步...", Toast.LENGTH_SHORT).show()
            } else {
                Toast.makeText(this, "✅ 已保存同步设置（已选 ${Prefs.getSyncFolders(this).size} 个相册）", Toast.LENGTH_SHORT).show()
            }
        }
        activeSyncDialogHandle = handle

        ioExecutor.execute {
            val folders = LocalSyncManager.scanLocalFolders(this)
            runOnUiThread {
                handle.updateFolders(folders)
            }
        }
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

        bindPermRow(
            overlayRow,
            status = if (hasOverlay) 1 else 0,
            title = "悬浮窗权限",
            subtitle = if (hasOverlay) "已开启 · 支持贴边悬浮搜图" else "必需权限 · 点此前往开启",
        )

        bindPermRow(
            micRow,
            status = if (hasMic) 1 else -1,
            title = "语音麦克风与通知",
            subtitle = if (hasMic) "已开启 · 支持按住语音找图" else "推荐开启 · 用于语音找图与后台保活",
        )

        val watcherConnected = WeChatInputWatcherService.isConnected
        val watcherEnabled = WeChatInputWatcherService.isEnabledInSettings(this)
        val watcherSub = when {
            watcherConnected -> {
                if (WeChatInputWatcherService.lastInputTimeMs > 0L) {
                    val sec = ((System.currentTimeMillis() - WeChatInputWatcherService.lastInputTimeMs) / 1000L).coerceAtLeast(0L)
                    "已连通运行中 · ${sec}秒前感应"
                } else "已连通运行中 · 边打字边出图"
            }
            watcherEnabled -> "感应已断开 · 点此重开即恢复"
            else -> "推荐开启 · 微信边打字自动联想出图"
        }
        bindPermRow(
            watcherRow,
            status = when {
                watcherConnected -> 1
                watcherEnabled -> 0
                else -> -1
            },
            title = "微信边打字边出图",
            subtitle = watcherSub,
        )

        if (isXiaomiDevice()) {
            bgPopupRow.row.visibility = View.VISIBLE
            bgPopupRow.divider?.visibility = View.VISIBLE
            val hasBgPopup = isMiuiBgStartAllowed()
            bindPermRow(
                bgPopupRow,
                status = if (hasBgPopup) 1 else 0,
                title = "小米「后台弹出界面」",
                subtitle = if (hasBgPopup) "已开启 · 转发微信一键直达" else "转发微信必需 · 点此设为始终允许",
            )
        } else {
            bgPopupRow.row.visibility = View.GONE
            bgPopupRow.divider?.visibility = View.GONE
        }

        val batteryOk = isIgnoringBatteryOptimizations()
        val autostartOk = isMiuiAutostartAllowed()
        val keepAliveOk = batteryOk && autostartOk
        bindPermRow(
            keepAliveRow,
            status = if (keepAliveOk) 1 else -1,
            title = "防杀无障碍保活",
            subtitle = when {
                keepAliveOk -> "已开启 · 省电无限制"
                !batteryOk -> "建议开启「省电无限制」防息屏掉线"
                else -> "建议开启小米「允许自启动」防后台被杀"
            },
        )

        val running = FloatingSearchService.isRunning
        toggleServiceBtn.text = if (running) "停止微信悬浮搜图球" else "开启微信悬浮搜图球"
        toggleServiceBtn.setTextColor(Color.WHITE)
        toggleServiceBtn.background = UiKit.clickableBg(
            this,
            if (running) UiKit.Colors.RED else UiKit.Colors.BLUE,
            if (running) UiKit.Colors.RED_PRESSED else UiKit.Colors.BLUE_PRESSED,
            0,
            14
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
                        checkUpdateBtn.text = "✅ 已是最新（v$curName）· 重新检查"
                        if (!silent) {
                            Toast.makeText(this, "当前 v$curName 已经是最新版本", Toast.LENGTH_SHORT).show()
                        }
                    }
                }
            } catch (e: Exception) {
                runOnUiThread {
                    checkUpdateBtn.text = "🔄 检查更新（v$curName）"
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
