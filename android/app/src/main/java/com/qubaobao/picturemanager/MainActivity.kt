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
import android.widget.Button
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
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
    private lateinit var urlInput: EditText
    private lateinit var tokenInput: EditText
    private lateinit var statusText: TextView
    private lateinit var overlayBtn: Button
    private lateinit var micBtn: Button
    private lateinit var watcherBtn: Button
    private lateinit var bgPopupBtn: Button
    private lateinit var keepAliveBtn: Button
    private lateinit var toggleServiceBtn: Button
    private lateinit var updateBannerBtn: Button
    private lateinit var checkUpdateBtn: Button
    private var pendingUpdateInfo: AppUpdateInfo? = null
    private var isUpdating: Boolean = false
    private var resumeUpdateAfterInstallPerm: Boolean = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        buildUi()
        refreshPermissionBadges()
        val autoUpdateNow = intent?.getBooleanExtra(EXTRA_AUTO_UPDATE, false) == true
        if (Prefs.isConfigured(this)) {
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
            background = clickableBg(Color.parseColor("#38BDF8"), Color.parseColor("#0284C7"), 0, 10)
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
        bgPopupBtn = Button(this).apply {
            textSize = 14f
            setTextColor(Color.WHITE)
            visibility = android.view.View.GONE
            setOnClickListener { openMiuiPermissionSettings() }
        }
        keepAliveBtn = Button(this).apply {
            textSize = 14f
            setTextColor(Color.WHITE)
            setOnClickListener { openKeepAliveSettings() }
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
        permCard.addView(bgPopupBtn, lpBtn)
        permCard.addView(keepAliveBtn, lpBtn)
        permCard.addView(toggleServiceBtn, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            dp(54)
        ).apply { topMargin = dp(6) })

        val curVerName = AppUpdater.getCurrentVersionName(this)
        checkUpdateBtn = Button(this).apply {
            text = "🔄 检查应用内自动更新（当前 v$curVerName）"
            textSize = 13f
            setTextColor(Color.parseColor("#E2E8F0"))
            background = clickableBg(Color.parseColor("#1E293B"), Color.parseColor("#334155"), Color.parseColor("#475569"), 10)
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
1. 微信边聊边出图：开启「3. 微信边打字边出图（只读感应）」后，微信里正常打字、用输入法语音输入、按住说话上滑到「文」转文字、或长按语音条点转文字，上方会自动浮出一排匹配图，完全不用重打一遍！
2. 顺手收放面板：展开后在任意缩略图顶部往下拉即可直接跟手收起；按住顶部拖动条可上滑拉到全屏、下滑回半屏或关闭；点上方遮罩、侧滑返回手势或「收起 ✕」均零闪回收起。
3. 大图自由左右滑动：点开高清大图后，直接左右滑动即可 120Hz 跟手切换上一张/下一张，并自动预加载相邻高清图。
4. 万人联系人免翻找发图：单图或多选 1～9 张点「⚡ 存给当前聊天」会按序存为最新照片并留在当前对话，点微信「+」直接发、完全不用翻联系人列表；点「📤 转发」会跳过微信中间菜单，并自动复制当前聊天对象名称，点搜索粘贴即直达！
5. 自动更新：打开 App 或展开悬浮面板时会自动静默检测广州服务器新版，有新版本一键高速覆盖升级。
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

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        refreshPermissionBadges()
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
            watcherEnabled -> "⚠️ 3. 微信感应升级后被系统断开 · 点此关了重开即恢复"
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
        ioExecutor.shutdownNow()
    }
}
