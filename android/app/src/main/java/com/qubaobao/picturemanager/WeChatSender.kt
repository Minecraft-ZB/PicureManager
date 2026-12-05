package com.qubaobao.picturemanager

import android.content.ClipData
import android.content.ClipboardManager
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import androidx.core.content.FileProvider
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream

object WeChatSender {
    private const val WECHAT_PKG = "com.tencent.mm"

    /**
     * Channel A (Single image fastest, zero WeChat ban risk):
     * Save HD image as the newest photo in system gallery so WeChat's '+' button
     * immediately pops up the "你可能要发送的照片" quick bubble in current chat.
     */
    fun saveToLatestGallery(ctx: Context, sourceFile: File, displayName: String): Boolean {
        val safeName = "QBB_${System.currentTimeMillis()}_${displayName.take(20)}.jpg"
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val values = ContentValues().apply {
                put(MediaStore.Images.Media.DISPLAY_NAME, safeName)
                put(MediaStore.Images.Media.MIME_TYPE, "image/jpeg")
                put(MediaStore.Images.Media.RELATIVE_PATH, "${Environment.DIRECTORY_PICTURES}/QuBaoBaoSend")
                put(MediaStore.Images.Media.IS_PENDING, 1)
            }
            val resolver = ctx.contentResolver
            val uri = resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values) ?: return false
            try {
                resolver.openOutputStream(uri)?.use { out ->
                    FileInputStream(sourceFile).use { inp -> inp.copyTo(out) }
                } ?: return false
                val done = ContentValues().apply { put(MediaStore.Images.Media.IS_PENDING, 0) }
                resolver.update(uri, done, null, null)
                true
            } catch (e: Exception) {
                resolver.delete(uri, null, null)
                false
            }
        } else {
            try {
                val dir = File(
                    Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_PICTURES),
                    "QuBaoBaoSend"
                )
                dir.mkdirs()
                val dst = File(dir, safeName)
                FileInputStream(sourceFile).use { inp ->
                    FileOutputStream(dst).use { out -> inp.copyTo(out) }
                }
                MediaScannerConnection.scanFile(ctx, arrayOf(dst.absolutePath), arrayOf("image/jpeg"), null)
                true
            } catch (_: Exception) {
                false
            }
        }
    }

    /**
     * Channel B (1 to 9 images, 100% official WeChat native Share Intent, zero ban risk):
     * Shares files via FileProvider to WeChat (falls back to system chooser if WeChat unavailable).
     */
    fun shareImagesToWeChat(ctx: Context, files: List<File>, preferWeChat: Boolean = true): Boolean {
        if (files.isEmpty()) return false
        val authority = "${ctx.packageName}.fileprovider"
        val uris = ArrayList<Uri>(files.size)
        for (f in files.take(9)) {
            uris.add(FileProvider.getUriForFile(ctx, authority, f))
        }

        val baseIntent = if (uris.size == 1) {
            Intent(Intent.ACTION_SEND).apply {
                type = "image/jpeg"
                putExtra(Intent.EXTRA_STREAM, uris[0])
                clipData = ClipData.newRawUri("image", uris[0])
            }
        } else {
            Intent(Intent.ACTION_SEND_MULTIPLE).apply {
                type = "image/jpeg"
                putParcelableArrayListExtra(Intent.EXTRA_STREAM, uris)
                val cd = ClipData.newRawUri("images", uris[0])
                for (i in 1 until uris.size) cd.addItem(ClipData.Item(uris[i]))
                clipData = cd
            }
        }
        baseIntent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)

        if (preferWeChat && isPackageInstalled(ctx, WECHAT_PKG)) {
            val wxIntent = Intent(baseIntent).apply { setPackage(WECHAT_PKG) }
            try {
                ctx.startActivity(wxIntent)
                return true
            } catch (_: Exception) {
                // Fall back to system chooser below
            }
        }

        val chooser = Intent.createChooser(baseIntent, "选择发送到微信 / 企微 / 闲鱼").apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        ctx.startActivity(chooser)
        return true
    }

    fun copyImageUriToClipboard(ctx: Context, file: File): Boolean {
        return try {
            val uri = FileProvider.getUriForFile(ctx, "${ctx.packageName}.fileprovider", file)
            val cm = ctx.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            cm.setPrimaryClip(ClipData.newUri(ctx.contentResolver, "PictureManager", uri))
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun isPackageInstalled(ctx: Context, pkg: String): Boolean {
        return try {
            ctx.packageManager.getPackageInfo(pkg, 0)
            true
        } catch (_: Exception) {
            false
        }
    }
}
