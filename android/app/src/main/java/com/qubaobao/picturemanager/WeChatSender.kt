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
     * stays 100% spotless ("相册 0 残留"). Once WeChat sends a photo, WeChat keeps its own internal
     * copy, so removing our temp MediaStore copy never breaks sent chat messages.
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
     * Silently deletes all app-owned temporary photos in Pictures/QuBaoBaoSend older than [maxAgeMs].
     * Because our app inserted these MediaStore rows itself, Android 10–15 Scoped Storage allows
     * silent permanent deletion (zero confirmation popup, zero Trash Bin residue).
     *
     * Returns the remaining milliseconds until the next unexpired temp photo should be cleaned
     * (0L if nothing remains pending).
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

        // Pass 2: Sweep any app-owned orphan QBB_* rows inside Pictures/QuBaoBaoSend
        // (also cleans leftovers from older APK versions like v0.8.x / v0.9.0!)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            try {
                val resolver = appCtx.contentResolver
                val proj = arrayOf(
                    MediaStore.Images.Media._ID,
                    MediaStore.Images.Media.DISPLAY_NAME,
                    MediaStore.Images.Media.DATE_ADDED,
                    MediaStore.Images.Media.RELATIVE_PATH
                )
                val sel = "${MediaStore.Images.Media.DISPLAY_NAME} LIKE ?"
                val args = arrayOf("QBB_%")
                resolver.query(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, proj, sel, args, null)?.use { c ->
                    val idCol = c.getColumnIndex(MediaStore.Images.Media._ID)
                    val nameCol = c.getColumnIndex(MediaStore.Images.Media.DISPLAY_NAME)
                    val addedCol = c.getColumnIndex(MediaStore.Images.Media.DATE_ADDED)
                    val pathCol = c.getColumnIndex(MediaStore.Images.Media.RELATIVE_PATH)
                    while (c.moveToNext()) {
                        if (idCol < 0) continue
                        val rel = if (pathCol >= 0) c.getString(pathCol).orEmpty() else ""
                        if (!rel.contains(TEMP_DIR_NAME, ignoreCase = true)) continue
                        val name = if (nameCol >= 0) c.getString(nameCol).orEmpty() else ""
                        val addedMs = if (addedCol >= 0) c.getLong(addedCol) * 1000L else 0L
                        val nameTsMs = parseTimestampFromName(name)
                        // Batch sends can offset timestamps up to +9s; use the earlier of added/name or clamp safely
                        val refMs = when {
                            nameTsMs > 0L && addedMs > 0L -> minOf(nameTsMs, addedMs)
                            nameTsMs > 0L -> nameTsMs
                            else -> addedMs
                        }
                        val age = nowMs - refMs
                        if (maxAgeMs <= 0L || age >= maxAgeMs) {
                            val rowId = c.getLong(idCol)
                            val uri = ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, rowId)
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
        } else {
            try {
                val dir = File(
                    Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_PICTURES),
                    TEMP_DIR_NAME
                )
                if (dir.isDirectory) {
                    val files = dir.listFiles().orEmpty()
                    for (f in files) {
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
                    if (dir.listFiles().isNullOrEmpty()) {
                        dir.delete()
                    }
                }
            } catch (_: Exception) {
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
                    MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                    "${MediaStore.Images.Media.DATA} = ?",
                    arrayOf(ref)
                )
            }
        } catch (_: Exception) {
        }
    }

    /**
     * Channel A (Zero contact-list scrolling & zero WeChat ban risk):
     * Save HD image as the #1 newest photo in system gallery with explicit timestamps so
     * WeChat's '+' button immediately pops up "你可能要发送的照片" right inside the CURRENT chat.
     * Automatically tracked for silent permanent deletion after TEMP_GALLERY_TTL_MS ("相册 0 残留").
     */
    fun saveToLatestGallery(
        ctx: Context,
        sourceFile: File,
        displayName: String,
        timestampMs: Long = System.currentTimeMillis(),
    ): Boolean {
        val safeName = "QBB_${timestampMs}_${displayName.take(20)}.jpg"
        val tsSec = timestampMs / 1000L
        val createdAtRealMs = System.currentTimeMillis()
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val values = ContentValues().apply {
                put(MediaStore.Images.Media.DISPLAY_NAME, safeName)
                put(MediaStore.Images.Media.MIME_TYPE, "image/jpeg")
                put(MediaStore.Images.Media.RELATIVE_PATH, "${Environment.DIRECTORY_PICTURES}/$TEMP_DIR_NAME")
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
                val dir = File(
                    Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_PICTURES),
                    TEMP_DIR_NAME
                )
                dir.mkdirs()
                val dst = File(dir, safeName)
                FileInputStream(sourceFile).use { inp ->
                    FileOutputStream(dst).use { out -> inp.copyTo(out) }
                }
                dst.setLastModified(timestampMs)
                MediaScannerConnection.scanFile(ctx, arrayOf(dst.absolutePath), arrayOf("image/jpeg"), null)
                recordTempGalleryEntry(ctx, dst.absolutePath, createdAtRealMs)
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

    /**
     * Copies a FileProvider image URI onto the system clipboard (must be called on main thread
     * while focused for best OEM compatibility) and pre-grants read access to WeChat and major IMEs.
     */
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
