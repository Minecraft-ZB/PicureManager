package com.qubaobao.picturemanager

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.text.InputType
import android.view.Gravity
import android.widget.Button
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import androidx.appcompat.app.AppCompatActivity
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import java.util.concurrent.Executors

class MainActivity : AppCompatActivity() {

    private val ioExecutor = Executors.newSingleThreadExecutor()
    private lateinit var urlInput: EditText
    private lateinit var tokenInput: EditText
    private lateinit var statusText: TextView
    private lateinit var overlayBtn: Button
    private lateinit var micBtn: Button
    private lateinit var watcherBtn: Button
    private lateinit var toggleServiceBtn: Button
    private lateinit var updateBannerBtn: Button
    private lateinit var checkUpdateBtn: Button
    private var pendingUpdateInfo: AppUpdateInfo? = null
    private var isUpdating: Boolean = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        buildUi()
        refreshPermissionBadges()
        if (Prefs.isConfigured(this)) {
            checkForUpdates(silent = true)
        }
    }

    override fun onResume() {
        super.onResume()
        refreshPermissionBadges()
    }

    private fun dp(v: Int): Int = (v * resources.displayMetrics.density).toInt()

    private fun roundedBg(fillColor: Int, strokeColor: Int = 0, radiusDp: Int = 12): GradientDrawable {
        return GradientDrawable().apply {
            setColor(fillColor)
            cornerRadius = dp(radiusDp).toFloat()
            if (strokeColor != 0) setStroke(dp(1), strokeColor)
        }
    }

    private fun buildUi() {
        val scroll = ScrollView(this).apply {
            setBackgroundColor(Color.parseColor("#0B0F17"))
        }
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(20), dp(28), dp(20), dp(36))
        }

        val title = TextView(this).apply {
            text = "取宝宝找图助手"
            textSize = 24f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
        }
        val subtitle = TextView(this).apply {
            text = "微信贴边悬浮搜图 · 语音/谐音/混输秒找改装样品"
            textSize = 13f
            setTextColor(Color.parseColor("#94A3B8"))
            setPadding(0, dp(4), 0, dp(18))
        }
        root.addView(title)
        root.addView(subtitle)

        // Hidden-by-default Auto-Update Banner (appears automatically when server has newer APK)
        updateBannerBtn = Button(this).apply {
            visibility = android.view.View.GONE
            textSize = 14f
            setTextColor(Color.parseColor("#082F49"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            background = roundedBg(Color.parseColor("#10B981"), Color.parseColor("#6EE7B7"), 12)
            setPadding(dp(12), dp(10), dp(12), dp(10))
            setOnClickListener {
                val info = pendingUpdateInfo
                if (info != null) startDownloadAndInstall(info)
                else checkForUpdates(silent = false)
            }
        }
        root.addView(updateBannerBtn, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(12) })

        // Card 1: Server & Token Config
        val cfgCard = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = roundedBg(Color.parseColor("#131926"), Color.parseColor("#263147"), 14)
            setPadding(dp(16), dp(16), dp(16), dp(16))
        }
        cfgCard.addView(TextView(this).apply {
            text = "第一步：填写图库服务地址与访问口令（仅需配一次）"
            textSize = 14f
            setTextColor(Color.parseColor("#E6EDF7"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(0, 0, 0, dp(10))
        })

        urlInput = EditText(this).apply {
            hint = "服务地址，例如 http://你的服务器IP"
            setText(Prefs.getServerUrl(this@MainActivity))
            setTextColor(Color.WHITE)
            setHintTextColor(Color.parseColor("#64748B"))
            background = roundedBg(Color.parseColor("#0B0F17"), Color.parseColor("#334155"), 10)
            setPadding(dp(12), dp(10), dp(12), dp(10))
            textSize = 14f
            isSingleLine = true
        }
        tokenInput = EditText(this).apply {
            hint = "输入访问口令"
            setText(Prefs.getApiToken(this@MainActivity))
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD
            setTextColor(Color.WHITE)
            setHintTextColor(Color.parseColor("#64748B"))
            background = roundedBg(Color.parseColor("#0B0F17"), Color.parseColor("#334155"), 10)
            setPadding(dp(12), dp(10), dp(12), dp(10))
            textSize = 14f
            isSingleLine = true
        }

        val lpField = LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(10) }

        cfgCard.addView(urlInput, lpField)
        cfgCard.addView(tokenInput, lpField)

        val testBtn = Button(this).apply {
            text = "保存并测试连接"
            setTextColor(Color.parseColor("#082F49"))
            background = roundedBg(Color.parseColor("#38BDF8"), 0, 10)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setOnClickListener { saveAndTest() }
        }
        cfgCard.addView(testBtn, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            dp(46)
        ))

        statusText = TextView(this).apply {
            text = "填写后点“保存并测试连接”确认通畅"
            textSize = 12f
            setTextColor(Color.parseColor("#94A3B8"))
            setPadding(0, dp(10), 0, 0)
        }
        cfgCard.addView(statusText)

        root.addView(cfgCard, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(16) })

        // Card 2: Permissions & Launch
        val permCard = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = roundedBg(Color.parseColor("#131926"), Color.parseColor("#263147"), 14)
            setPadding(dp(16), dp(16), dp(16), dp(16))
        }
        permCard.addView(TextView(this).apply {
            text = "第二步：一键开启权限并启动微信贴边搜图球"
            textSize = 14f
            setTextColor(Color.parseColor("#E6EDF7"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(0, 0, 0, dp(12))
        })

        overlayBtn = Button(this).apply {
            textSize = 14f
            setTextColor(Color.WHITE)
            setOnClickListener {
                val intent = Intent(
                    Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                    Uri.parse("package:$packageName")
                )
                startActivity(intent)
            }
        }
        micBtn = Button(this).apply {
            textSize = 14f
            setTextColor(Color.WHITE)
            setOnClickListener { requestRuntimePermissions() }
        }
        watcherBtn = Button(this).apply {
            textSize = 14f
            setTextColor(Color.WHITE)
            setOnClickListener {
                Toast.makeText(
                    this@MainActivity,
                    "请在列表找到「取宝宝找图 · 微信输入框只读感应」并开启；若开关变灰，请到应用详情右上角点“允许受限设置”",
                    Toast.LENGTH_LONG
                ).show()
                startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
            }
        }
        toggleServiceBtn = Button(this).apply {
            textSize = 16f
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setOnClickListener { toggleFloatingService() }
        }

        val lpBtn = LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            dp(48)
        ).apply { bottomMargin = dp(10) }

        permCard.addView(overlayBtn, lpBtn)
        permCard.addView(micBtn, lpBtn)
        permCard.addView(watcherBtn, lpBtn)
        permCard.addView(toggleServiceBtn, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            dp(54)
        ).apply { topMargin = dp(6) })

        val curVerName = AppUpdater.getCurrentVersionName(this)
        checkUpdateBtn = Button(this).apply {
            text = "🔄 检查应用内自动更新（当前 v$curVerName）"
            textSize = 13f
            setTextColor(Color.parseColor("#CBD5E1"))
            background = roundedBg(Color.parseColor("#1E293B"), Color.parseColor("#334155"), 10)
            setOnClickListener { checkForUpdates(silent = false) }
        }
        permCard.addView(checkUpdateBtn, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            dp(44)
        ).apply { topMargin = dp(10) })

        root.addView(permCard, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(16) })

        // Quick usage guide
        val tipCard = TextView(this).apply {
            background = roundedBg(Color.parseColor("#111827"), Color.parseColor("#1F2937"), 12)
            setPadding(dp(14), dp(12), dp(14), dp(12))
            textSize = 12f
            setTextColor(Color.parseColor("#94A3B8"))
            setLineSpacing(dp(4).toFloat(), 1.0f)
            text = """
使用小贴士（零门槛）：
1. 开启「3. 微信边打字边出图（只读感应）」后：在微信里照常用习惯的输入法打字或语音输入（如“给你发库里南曼索里前杠”），屏幕上方会自动浮出一排匹配小图，完全不用重打一遍，点图即预览、确认即发！
2. 安卓 13/14/15 首次开无障碍如遇开关变灰（“受限设置”）：进手机【设置 → 应用管理 → 取宝宝找图助手 → 右上角三个点 ⋮ → 允许受限设置】，再回来一开即通。
3. 发完消息清空微信输入框也不丢图：自动保留 90 秒匹配结果，点右侧小球自动带词展开全部。
4. 双通道 0 风控发图：单图用「存最新(微信+气泡发)」免选人；多图勾选 1～9 张走「发给微信好友」。私密照默认隐藏且绝不自动弹出。
            """.trimIndent()
        }
        root.addView(tipCard)

        scroll.addView(root)
        setContentView(scroll)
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
            statusText.text = "访问口令长度不足"
            statusText.setTextColor(Color.parseColor("#F87171"))
            return
        }
        Prefs.setServerUrl(this, url)
        Prefs.setApiToken(this, tok)
        statusText.text = "正在连接测试..."
        statusText.setTextColor(Color.parseColor("#38BDF8"))

        ioExecutor.execute {
            try {
                val stats = ApiClient.fetchStats(url, tok)
                runOnUiThread {
                    val privNote = if (stats.canAccessPrivate) "，私密相册 ${stats.privateActive} 张（默认隐藏）" else "（当前为客服只读模式）"
                    statusText.text = "✅ 连接成功！当前在线改装样品 ${stats.sampleActive} 张$privNote"
                    statusText.setTextColor(Color.parseColor("#10B981"))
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

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        refreshPermissionBadges()
    }

    private fun hasMicPermission(): Boolean {
        return ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
    }

    private fun refreshPermissionBadges() {
        val hasOverlay = Settings.canDrawOverlays(this)
        val hasMic = hasMicPermission()

        overlayBtn.text = if (hasOverlay) "✅ 1. 悬浮窗权限已开启" else "⚠️ 1. 点此开启「悬浮窗」权限（必需）"
        overlayBtn.background = roundedBg(
            if (hasOverlay) Color.parseColor("#064E3B") else Color.parseColor("#78350F"),
            if (hasOverlay) Color.parseColor("#10B981") else Color.parseColor("#F59E0B"),
            10
        )

        micBtn.text = if (hasMic) "✅ 2. 语音麦克风与通知权限已开启" else "🎤 2. 点此开启「语音说话」权限（推荐）"
        micBtn.background = roundedBg(
            if (hasMic) Color.parseColor("#064E3B") else Color.parseColor("#1E293B"),
            if (hasMic) Color.parseColor("#10B981") else Color.parseColor("#475569"),
            10
        )

        val hasWatcher = WeChatInputWatcherService.isConnected || WeChatInputWatcherService.isEnabledInSettings(this)
        watcherBtn.text = if (hasWatcher) "✅ 3. 微信边打字边出图（只读感应）已开启" else "✨ 3. 点此开启「微信边打字边出图」（推荐）"
        watcherBtn.background = roundedBg(
            if (hasWatcher) Color.parseColor("#064E3B") else Color.parseColor("#1E3A5F"),
            if (hasWatcher) Color.parseColor("#10B981") else Color.parseColor("#38BDF8"),
            10
        )

        val running = FloatingSearchService.isRunning
        toggleServiceBtn.text = if (running) "🛑 关闭微信贴边悬浮搜图球" else "🚀 开启微信贴边悬浮搜图球"
        toggleServiceBtn.setTextColor(if (running) Color.WHITE else Color.parseColor("#082F49"))
        toggleServiceBtn.background = roundedBg(
            if (running) Color.parseColor("#DC2626") else Color.parseColor("#10B981"),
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
        // Save current inputs before launch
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
                        val sizeMb = if (info.sizeBytes > 0) String.format("%.1fMB", info.sizeBytes / 1048576.0) else ""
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
            Toast.makeText(this, "请开启“允许来自此来源的应用”，开启后返回再点一次即可自动更新", Toast.LENGTH_LONG).show()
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
        ioExecutor.shutdownNow()
    }
}
