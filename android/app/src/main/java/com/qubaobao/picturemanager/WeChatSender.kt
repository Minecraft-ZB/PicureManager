package com.qubaobao.picturemanager

import android.content.ClipData
import android.content.ClipboardManager
import android.content.ComponentName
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
    private const val WECHAT_SHARE_IMG_UI = "com.tencent.mm.ui.tools.ShareImgUI"

    /**
     * Channel A (Zero contact-list scrolling & zero WeChat ban risk):
     * Save HD image as the #1 newest photo in system gallery with explicit timestamps so
     * WeChat's '+' button immediately pops up "你可能要发送的照片" right inside the CURRENT chat.
     */
    fun saveToLatestGallery(
        ctx: Context,
        sourceFile: File,
        displayName: String,
        timestampMs: Long = System.currentTimeMillis(),
    ): Boolean {
        val safeName = "QBB_${timestampMs}_${displayName.take(20)}.jpg"
        val tsSec = timestampMs / 1000L
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val values = ContentValues().apply {
                put(MediaStore.Images.Media.DISPLAY_NAME, safeName)
                put(MediaStore.Images.Media.MIME_TYPE, "image/jpeg")
                put(MediaStore.Images.Media.RELATIVE_PATH, "${Environment.DIRECTORY_PICTURES}/QuBaoBaoSend")
                put(MediaStore.Images.Media.DATE_ADDED, tsSec)
                put(MediaStore.Images.Media.DATE_MODIFIED, tsSec)
                put(MediaStore.Images.Media.DATE_TAKEN, timestampMs)
                put(MediaStore.Images.Media.IS_PENDING, 1)
            }
            val resolver = ctx.contentResolver
            val uri = resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values) ?: return false
            try {
                resolver.openOutputStream(uri)?.use { out ->
                    FileInputStream(sourceFile).use { inp -> inp.copyTo(out) }
                } ?: return false
                val done = ContentValues().apply {
                    put(MediaStore.Images.Media.IS_PENDING, 0)
                    put(MediaStore.Images.Media.DATE_MODIFIED, tsSec)
                }
                resolver.update(uri, done, null, null)
                true
            } catch (_: Exception) {
                try {
                    resolver.delete(uri, null, null)
                } catch (_: Exception) {
                }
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
                dst.setLastModified(timestampMs)
                MediaScannerConnection.scanFile(ctx, arrayOf(dst.absolutePath), arrayOf("image/jpeg"), null)
                true
            } catch (_: Exception) {
                false
            }
        }
    }

    /**
     * Save 1..9 selected HD images in order as the newest #1..#N photos so the user
     * stays right inside the CURRENT WeChat chat (+ -> 相册 -> top N photos) with zero
     * scrolling through 10,000+ WeChat contacts!
     */
    fun saveBatchToLatestGallery(ctx: Context, files: List<File>, ids: List<String>): Int {
        if (files.isEmpty()) return 0
        val baseMs = System.currentTimeMillis()
        var okCount = 0
        // Reverse timestamp increment so the first selected image appears at the very top-left (#1)
        val n = files.size.coerceAtMost(9)
        for (i in 0 until n) {
            val f = files[i]
            val id = ids.getOrElse(i) { "img$i" }
            val ts = baseMs + (n - i) * 1000L
            if (saveToLatestGallery(ctx, f, id, ts)) {
                okCount++
            }
        }
        return okCount
    }

    /**
     * Channel B (1 to 9 images, 100% official WeChat native Share Intent, zero ban risk):
     * Targets ShareImgUI directly (skips WeChat's intermediate Friends/Moments/Favorites sheet),
     * falling back safely to WeChat package or system chooser.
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
            // 1. Direct explicit ShareImgUI (goes straight to Friend picker, skips Moments/Favorites chooser)
            val directWxIntent = Intent(baseIntent).apply {
                component = ComponentName(WECHAT_PKG, WECHAT_SHARE_IMG_UI)
            }
            try {
                ctx.startActivity(directWxIntent)
                return true
            } catch (_: Exception) {
            }

            // 2. Package-level fallback
            val pkgWxIntent = Intent(baseIntent).apply { setPackage(WECHAT_PKG) }
            try {
                ctx.startActivity(pkgWxIntent)
                return true
            } catch (_: Exception) {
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

    fun copyTextToClipboard(ctx: Context, label: String, text: String): Boolean {
        if (text.isBlank()) return false
        return try {
            val cm = ctx.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            cm.setPrimaryClip(ClipData.newPlainText(label, text))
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
