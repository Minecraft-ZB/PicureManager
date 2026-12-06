package com.qubaobao.picturemanager

import android.content.ClipData
import android.content.ClipboardManager
import android.content.ComponentName
import android.content.ContentUris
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
    private const val TEMP_PREFS = "qbb_temp_gallery_v1"
    private const val KEY_ENTRIES = "entries"
    private const val TEMP_DIR_NAME = "QuBaoBaoSend"

    /**
     * Auto-delete temporary gallery copies 90 seconds after creation so Xiaomi/Android Gallery
     * stays 100% spotless ("相册 0 残留") for images, GIFs, and videos alike.
     */
    const val TEMP_GALLERY_TTL_MS = 90_000L

    private val tempTrackLock = Any()

    private fun recordTempGalleryEntry(ctx: Context, ref: String, savedAtMs: Long) {
        synchronized(tempTrackLock) {
            val prefs = ctx.applicationContext.getSharedPreferences(TEMP_PREFS, Context.MODE_PRIVATE)
            val existing = prefs.getStringSet(KEY_ENTRIES, emptySet()).orEmpty().toMutableSet()
            existing.add("$savedAtMs|$ref")
            prefs.edit().putStringSet(KEY_ENTRIES, existing).apply()
        }
    }

    /**
     * Silently deletes all app-owned temporary photos/GIFs/videos in QuBaoBaoSend older than [maxAgeMs].
     * Returns remaining milliseconds until the next unexpired temp file should be cleaned (0L if none).
     */
    fun cleanupExpiredTempGallery(ctx: Context, maxAgeMs: Long = TEMP_GALLERY_TTL_MS): Long {
        val appCtx = ctx.applicationContext
        val nowMs = System.currentTimeMillis()
        var nextRemainingMs = 0L

        // Pass 1: Delete tracked URIs / paths persisted across process restarts
        synchronized(tempTrackLock) {
            val prefs = appCtx.getSharedPreferences(TEMP_PREFS, Context.MODE_PRIVATE)
            val entries = prefs.getStringSet(KEY_ENTRIES, emptySet()).orEmpty()
            if (entries.isNotEmpty()) {
                val keep = mutableSetOf<String>()
                for (raw in entries) {
                    val sep = raw.indexOf('|')
                    if (sep <= 0 || sep >= raw.length - 1) continue
                    val savedAt = raw.substring(0, sep).toLongOrNull() ?: 0L
                    val ref = raw.substring(sep + 1)
                    val age = nowMs - savedAt
                    if (maxAgeMs <= 0L || age >= maxAgeMs) {
                        deleteSingleTempRef(appCtx, ref)
                    } else {
                        keep.add(raw)
                        val remain = maxAgeMs - age
                        if (nextRemainingMs == 0L || remain < nextRemainingMs) {
                            nextRemainingMs = remain
                        }
                    }
                }
                if (keep.size != entries.size) {
                    prefs.edit().putStringSet(KEY_ENTRIES, keep).apply()
                }
            }
        }

        // Pass 2: Sweep any app-owned orphan QBB_* rows in BOTH Images (Pictures/QuBaoBaoSend) & Video (Movies/QuBaoBaoSend)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val collections = listOf(
                MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                MediaStore.Video.Media.EXTERNAL_CONTENT_URI
            )
            for (collection in collections) {
                try {
                    val resolver = appCtx.contentResolver
                    val proj = arrayOf(
                        MediaStore.MediaColumns._ID,
                        MediaStore.MediaColumns.DISPLAY_NAME,
                        MediaStore.MediaColumns.DATE_ADDED,
                        MediaStore.MediaColumns.RELATIVE_PATH
                    )
                    val sel = "${MediaStore.MediaColumns.DISPLAY_NAME} LIKE ?"
                    val args = arrayOf("QBB_%")
                    resolver.query(collection, proj, sel, args, null)?.use { c ->
                        val idCol = c.getColumnIndex(MediaStore.MediaColumns._ID)
                        val nameCol = c.getColumnIndex(MediaStore.MediaColumns.DISPLAY_NAME)
                        val addedCol = c.getColumnIndex(MediaStore.MediaColumns.DATE_ADDED)
                        val pathCol = c.getColumnIndex(MediaStore.MediaColumns.RELATIVE_PATH)
                        while (c.moveToNext()) {
                            if (idCol < 0) continue
                            val rel = if (pathCol >= 0) c.getString(pathCol).orEmpty() else ""
                            if (!rel.contains(TEMP_DIR_NAME, ignoreCase = true)) continue
                            val name = if (nameCol >= 0) c.getString(nameCol).orEmpty() else ""
                            val addedMs = if (addedCol >= 0) c.getLong(addedCol) * 1000L else 0L
                            val nameTsMs = parseTimestampFromName(name)
                            val refMs = when {
                                nameTsMs > 0L && addedMs > 0L -> minOf(nameTsMs, addedMs)
                                nameTsMs > 0L -> nameTsMs
                                else -> addedMs
                            }
                            val age = nowMs - refMs
                            if (maxAgeMs <= 0L || age >= maxAgeMs) {
                                val rowId = c.getLong(idCol)
                                val uri = ContentUris.withAppendedId(collection, rowId)
                                try {
                                    resolver.delete(uri, null, null)
                                } catch (_: Exception) {
                                }
                            } else {
                                val remain = maxAgeMs - age
                                if (nextRemainingMs == 0L || remain < nextRemainingMs) {
                                    nextRemainingMs = remain
                                }
                            }
                        }
                    }
                } catch (_: Exception) {
                }
            }
        } else {
            val dirs = listOf(
                File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_PICTURES), TEMP_DIR_NAME),
                File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_MOVIES), TEMP_DIR_NAME)
            )
            for (dir in dirs) {
                try {
                    if (dir.isDirectory) {
                        for (f in dir.listFiles().orEmpty()) {
                            if (!f.name.startsWith("QBB_")) continue
                            val age = nowMs - f.lastModified()
                            if (maxAgeMs <= 0L || age >= maxAgeMs) {
                                deleteSingleTempRef(appCtx, f.absolutePath)
                            } else {
                                val remain = maxAgeMs - age
                                if (nextRemainingMs == 0L || remain < nextRemainingMs) {
                                    nextRemainingMs = remain
                                }
                            }
                        }
                        if (dir.listFiles().isNullOrEmpty()) dir.delete()
                    }
                } catch (_: Exception) {
                }
            }
        }

        return nextRemainingMs
    }

    private fun parseTimestampFromName(displayName: String): Long {
        if (!displayName.startsWith("QBB_")) return 0L
        val secondUnderscore = displayName.indexOf('_', startIndex = 4)
        if (secondUnderscore <= 4) return 0L
        return displayName.substring(4, secondUnderscore).toLongOrNull() ?: 0L
    }

    private fun deleteSingleTempRef(ctx: Context, ref: String) {
        try {
            if (ref.startsWith("content://")) {
                ctx.contentResolver.delete(Uri.parse(ref), null, null)
            } else {
                val f = File(ref)
                if (f.exists()) f.delete()
                @Suppress("DEPRECATION")
                ctx.contentResolver.delete(
                    MediaStore.Files.getContentUri("external"),
                    "${MediaStore.MediaColumns.DATA} = ?",
                    arrayOf(ref)
                )
            }
        } catch (_: Exception) {
        }
    }

    /**
     * Channel A (Zero contact-list scrolling & zero WeChat ban risk):
     * Saves the 100% lossless original file (JPG/PNG/WebP/HEIC/GIF/MP4/MOV) as the #1 newest item
     * in system gallery and tracks it for silent permanent deletion after 90s ("相册 0 残留").
     */
    fun saveToLatestGallery(
        ctx: Context,
        sourceFile: File,
        displayName: String,
        timestampMs: Long = System.currentTimeMillis(),
        mimeType: String = "image/jpeg",
        ext: String = "jpg",
        mediaKind: String = "image",
    ): Boolean {
        val cleanExt = ext.trim().trimStart('.').lowercase().ifBlank { "jpg" }
        val cleanMime = mimeType.trim().ifBlank { if (mediaKind == "video") "video/mp4" else "image/jpeg" }
        val safeName = "QBB_${timestampMs}_${displayName.take(20)}.$cleanExt"
        val tsSec = timestampMs / 1000L
        val createdAtRealMs = System.currentTimeMillis()
        val isVideo = mediaKind == "video" || cleanMime.startsWith("video/")

        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val collection = if (isVideo) {
                MediaStore.Video.Media.EXTERNAL_CONTENT_URI
            } else {
                MediaStore.Images.Media.EXTERNAL_CONTENT_URI
            }
            val relDir = if (isVideo) {
                "${Environment.DIRECTORY_MOVIES}/$TEMP_DIR_NAME"
            } else {
                "${Environment.DIRECTORY_PICTURES}/$TEMP_DIR_NAME"
            }
            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, safeName)
                put(MediaStore.MediaColumns.MIME_TYPE, cleanMime)
                put(MediaStore.MediaColumns.RELATIVE_PATH, relDir)
                put(MediaStore.MediaColumns.DATE_ADDED, tsSec)
                put(MediaStore.MediaColumns.DATE_MODIFIED, tsSec)
                put(MediaStore.MediaColumns.DATE_TAKEN, timestampMs)
                put(MediaStore.MediaColumns.IS_PENDING, 1)
            }
            val resolver = ctx.contentResolver
            val uri = resolver.insert(collection, values) ?: return false
            try {
                resolver.openOutputStream(uri)?.use { out ->
                    FileInputStream(sourceFile).use { inp -> inp.copyTo(out, 32 * 1024) }
                } ?: return false
                val done = ContentValues().apply {
                    put(MediaStore.MediaColumns.IS_PENDING, 0)
                    put(MediaStore.MediaColumns.DATE_MODIFIED, tsSec)
                }
                resolver.update(uri, done, null, null)
                recordTempGalleryEntry(ctx, uri.toString(), createdAtRealMs)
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
                val baseDir = if (isVideo) {
                    Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_MOVIES)
                } else {
                    Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_PICTURES)
                }
                val dir = File(baseDir, TEMP_DIR_NAME)
                dir.mkdirs()
                val dst = File(dir, safeName)
                FileInputStream(sourceFile).use { inp ->
                    FileOutputStream(dst).use { out -> inp.copyTo(out, 32 * 1024) }
                }
                dst.setLastModified(timestampMs)
                MediaScannerConnection.scanFile(ctx, arrayOf(dst.absolutePath), arrayOf(cleanMime), null)
                recordTempGalleryEntry(ctx, dst.absolutePath, createdAtRealMs)
                true
            } catch (_: Exception) {
                false
            }
        }
    }

    fun saveBatchToLatestGallery(ctx: Context, itemsAndFiles: List<Pair<PictureItem, File>>): Int {
        if (itemsAndFiles.isEmpty()) return 0
        val baseMs = System.currentTimeMillis()
        var okCount = 0
        val n = itemsAndFiles.size.coerceAtMost(9)
        for (i in 0 until n) {
            val (item, f) = itemsAndFiles[i]
            val ts = baseMs + (n - i) * 1000L
            if (saveToLatestGallery(ctx, f, item.id, ts, item.mime, item.ext, item.mediaKind)) {
                okCount++
            }
        }
        return okCount
    }

    /**
     * Channel B (1 to 9 lossless original images / GIFs / videos, 100% official WeChat native Share Intent):
     * Targets ShareImgUI directly for image batches, falling back cleanly to WeChat package or system chooser.
     */
    fun shareMediaToWeChat(
        ctx: Context,
        files: List<File>,
        mimes: List<String> = emptyList(),
        preferWeChat: Boolean = true,
    ): Boolean {
        if (files.isEmpty()) return false
        val authority = "${ctx.packageName}.fileprovider"
        val uris = ArrayList<Uri>(files.size)
        for (f in files.take(9)) {
            uris.add(FileProvider.getUriForFile(ctx, authority, f))
        }

        val cleanMimes = mimes.take(9).map { it.trim().lowercase() }
        val hasVideo = cleanMimes.any { it.startsWith("video/") }
        val hasImage = cleanMimes.any { it.startsWith("image/") } || cleanMimes.isEmpty()
        val intentMime = when {
            uris.size == 1 && cleanMimes.size == 1 && cleanMimes[0].isNotBlank() -> cleanMimes[0]
            hasVideo && !hasImage -> "video/*"
            !hasVideo -> "image/*"
            else -> "*/*"
        }

        val baseIntent = if (uris.size == 1) {
            Intent(Intent.ACTION_SEND).apply {
                type = intentMime
                putExtra(Intent.EXTRA_STREAM, uris[0])
                clipData = ClipData.newRawUri("media", uris[0])
            }
        } else {
            Intent(Intent.ACTION_SEND_MULTIPLE).apply {
                type = intentMime
                putParcelableArrayListExtra(Intent.EXTRA_STREAM, uris)
                val cd = ClipData.newRawUri("media", uris[0])
                for (i in 1 until uris.size) cd.addItem(ClipData.Item(uris[i]))
                clipData = cd
            }
        }
        baseIntent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)

        if (preferWeChat && isPackageInstalled(ctx, WECHAT_PKG)) {
            val directWxIntent = Intent(baseIntent).apply {
                component = ComponentName(WECHAT_PKG, WECHAT_SHARE_IMG_UI)
            }
            try {
                ctx.startActivity(directWxIntent)
                return true
            } catch (_: Exception) {
            }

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

    fun shareImagesToWeChat(ctx: Context, files: List<File>, preferWeChat: Boolean = true): Boolean {
        return shareMediaToWeChat(ctx, files, List(files.size) { "image/jpeg" }, preferWeChat)
    }

    /**
     * Channel C (100% Zero-Compression Original File Forward via WeChat ShareImgUI application/octet-stream):
     * WeChat's external ShareImgUI compresses image MIME types unconditionally, but forwards
     * application/octet-stream byte-for-byte intact as a lossless file attachment (no quality loss, no resize!).
     */
    fun shareMediaAsFileToWeChat(
        ctx: Context,
        file: File,
        preferWeChat: Boolean = true,
    ): Boolean {
        if (!file.exists() || file.length() <= 0L) return false
        val authority = "${ctx.packageName}.fileprovider"
        val uri = FileProvider.getUriForFile(ctx, authority, file)
        val baseIntent = Intent(Intent.ACTION_SEND).apply {
            type = "application/octet-stream"
            putExtra(Intent.EXTRA_STREAM, uri)
            clipData = ClipData.newRawUri("file", uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        if (preferWeChat && isPackageInstalled(ctx, WECHAT_PKG)) {
            val directWxIntent = Intent(baseIntent).apply {
                component = ComponentName(WECHAT_PKG, WECHAT_SHARE_IMG_UI)
            }
            try {
                ctx.startActivity(directWxIntent)
                return true
            } catch (_: Exception) {
            }
            val pkgWxIntent = Intent(baseIntent).apply { setPackage(WECHAT_PKG) }
            try {
                ctx.startActivity(pkgWxIntent)
                return true
            } catch (_: Exception) {
            }
        }
        val chooser = Intent.createChooser(baseIntent, "以无损原文件发送").apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        ctx.startActivity(chooser)
        return true
    }

    fun copyImageUriToClipboard(ctx: Context, file: File): Boolean {
        return try {
            val uri = FileProvider.getUriForFile(ctx, "${ctx.packageName}.fileprovider", file)
            val grantTargets = listOf(
                WECHAT_PKG,
                "com.baidu.input_mi",
                "com.sohu.inputmethod.sogou.xiaomi",
                "com.sohu.inputmethod.sogou",
                "com.iflytek.inputmethod.miui",
                "com.iflytek.inputmethod",
                "com.tencent.wetype",
                "com.google.android.inputmethod.latin"
            )
            for (pkg in grantTargets) {
                try {
                    ctx.grantUriPermission(pkg, uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
                } catch (_: Exception) {
                }
            }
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
