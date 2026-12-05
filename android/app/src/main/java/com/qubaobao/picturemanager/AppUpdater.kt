package com.qubaobao.picturemanager

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.File
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest

data class AppUpdateInfo(
    val available: Boolean,
    val versionCode: Int,
    val versionName: String,
    val notes: String,
    val apkUrl: String,
    val sizeBytes: Long,
    val sha256: String,
)

object AppUpdater {

    fun getCurrentVersionCode(ctx: Context): Int {
        val pi = ctx.packageManager.getPackageInfo(ctx.packageName, 0)
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            pi.longVersionCode.toInt()
        } else {
            @Suppress("DEPRECATION")
            pi.versionCode
        }
    }

    fun getCurrentVersionName(ctx: Context): String {
        val pi = ctx.packageManager.getPackageInfo(ctx.packageName, 0)
        return pi.versionName ?: "unknown"
    }

    fun checkLatest(serverUrl: String, token: String): AppUpdateInfo {
        val conn = (URL("$serverUrl/api/app/latest").openConnection() as HttpURLConnection).apply {
            connectTimeout = 8000
            readTimeout = 10000
            requestMethod = "GET"
            setRequestProperty("X-API-Token", token)
        }
        try {
            val code = conn.responseCode
            if (code == 401) throw IllegalStateException("访问口令无效（401）")
            if (code != 200) throw IllegalStateException("检查更新失败（HTTP $code）")
            val j = JSONObject(conn.inputStream.bufferedReader(Charsets.UTF_8).readText())
            return AppUpdateInfo(
                available = j.optBoolean("available", false),
                versionCode = j.optInt("version_code", 0),
                versionName = j.optString("version_name", ""),
                notes = j.optString("notes", ""),
                apkUrl = j.optString("apk_url", "/api/app/download.apk"),
                sizeBytes = j.optLong("size_bytes", 0L),
                sha256 = j.optString("sha256", "").lowercase(),
            )
        } finally {
            conn.disconnect()
        }
    }

    fun downloadAndVerify(
        ctx: Context,
        serverUrl: String,
        token: String,
        info: AppUpdateInfo,
        onProgress: (Int) -> Unit,
    ): File {
        val apkDir = File(ctx.cacheDir, "apk").apply { mkdirs() }
        // Clean old cached APKs
        apkDir.listFiles()?.forEach { it.delete() }

        val target = File(apkDir, "update-v${info.versionCode}.apk")
        val fullUrl = if (info.apkUrl.startsWith("http")) info.apkUrl else "$serverUrl${info.apkUrl}"
        val conn = (URL(fullUrl).openConnection() as HttpURLConnection).apply {
            connectTimeout = 10000
            readTimeout = 60000
            requestMethod = "GET"
            setRequestProperty("X-API-Token", token)
        }
        try {
            if (conn.responseCode != 200) {
                throw IllegalStateException("下载安装包失败（HTTP ${conn.responseCode}）")
            }
            val total = if (conn.contentLengthLong > 0) conn.contentLengthLong else info.sizeBytes
            val md = MessageDigest.getInstance("SHA-256")
            var downloaded = 0L
            var lastPct = -1

            BufferedInputStream(conn.inputStream).use { inp ->
                FileOutputStream(target).use { out ->
                    val buf = ByteArray(16 * 1024)
                    while (true) {
                        val n = inp.read(buf)
                        if (n <= 0) break
                        out.write(buf, 0, n)
                        md.update(buf, 0, n)
                        downloaded += n
                        if (total > 0) {
                            val pct = ((downloaded * 100) / total).toInt().coerceIn(0, 100)
                            if (pct != lastPct) {
                                lastPct = pct
                                onProgress(pct)
                            }
                        }
                    }
                }
            }

            if (info.sha256.isNotBlank()) {
                val actual = md.digest().joinToString("") { "%02x".format(it) }
                if (!actual.equals(info.sha256, ignoreCase = true)) {
                    target.delete()
                    throw IllegalStateException("安装包完整性校验失败（SHA-256 不一致），请重试")
                }
            }
            return target
        } finally {
            conn.disconnect()
        }
    }

    fun canInstallApks(ctx: Context): Boolean {
        return Build.VERSION.SDK_INT < Build.VERSION_CODES.O || ctx.packageManager.canRequestPackageInstalls()
    }

    fun openInstallPermissionSettings(ctx: Context) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val intent = Intent(
                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                Uri.parse("package:${ctx.packageName}")
            ).apply { addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) }
            ctx.startActivity(intent)
        }
    }

    fun launchSystemInstaller(ctx: Context, apkFile: File) {
        val uri = FileProvider.getUriForFile(ctx, "${ctx.packageName}.fileprovider", apkFile)
        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, "application/vnd.android.package-archive")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        ctx.startActivity(intent)
    }
}
