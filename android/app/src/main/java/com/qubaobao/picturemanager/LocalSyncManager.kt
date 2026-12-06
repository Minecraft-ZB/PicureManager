package com.qubaobao.picturemanager

import android.Manifest
import android.content.ContentUris
import android.content.Context
import android.content.pm.PackageManager
import android.database.ContentObserver
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.MediaMetadataRetriever
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.util.Size
import androidx.core.content.ContextCompat
import java.io.ByteArrayOutputStream
import java.security.MessageDigest
import java.util.Locale
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

data class LocalFolderSummary(
    val name: String,
    val imageCount: Int,
    val gifCount: Int,
    val videoCount: Int,
    val totalBytes: Long,
) {
    val totalCount: Int get() = imageCount + gifCount + videoCount

    fun badgeText(): String {
        val parts = mutableListOf<String>()
        if (imageCount > 0) parts.add("🖼️ ${imageCount}图")
        if (gifCount > 0) parts.add("🎞️ ${gifCount}GIF")
        if (videoCount > 0) parts.add("🎬 ${videoCount}视频")
        return parts.joinToString(" · ").ifBlank { "0项" }
    }

    fun formatSize(): String = LocalSyncManager.formatBytes(totalBytes)
}

data class SyncProgress(
    val running: Boolean,
    val message: String,
    val uploadedCount: Int = 0,
    val skippedCount: Int = 0,
    val failedCount: Int = 0,
    val phase: String = "idle", // idle | scanning | checking | uploading | done | cancelled | error
    val targetLibName: String = "",
    val currentFileName: String = "",
    val totalFiles: Int = 0,
    val completedFiles: Int = 0,
    val totalBytes: Long = 0L,
    val uploadedBytes: Long = 0L,
    val speedBytesPerSec: Long = 0L,
    val etaSeconds: Long = 0L,
) {
    val pendingFiles: Int get() = (totalFiles - completedFiles).coerceAtLeast(0)
    val remainingBytes: Long get() = (totalBytes - uploadedBytes).coerceAtLeast(0L)
    val percent: Int
        get() = when {
            !running && phase == "done" -> 100
            totalBytes > 0L -> ((uploadedBytes * 100L) / totalBytes).toInt().coerceIn(0, 100)
            totalFiles > 0 -> ((completedFiles * 100) / totalFiles).coerceIn(0, 100)
            else -> 0
        }
}

private data class LocalMediaEntry(
    val contentUri: Uri,
    val folder: String,
    val filename: String,
    val mimeType: String,
    val isVideo: Boolean,
    val sizeBytes: Long,
    val dateModifiedSec: Long,
    val dateTakenMs: Long,
    val width: Int,
    val height: Int,
    val durationMs: Long,
) {
    fun cacheKey(): String = "${contentUri}|$sizeBytes|$dateModifiedSec"
}

/**
 * Lossless Multi-Format Local Media Scanner & Auto-Upload Watcher:
 *  - Strictly whitelist-driven (0 folders synced until user explicitly selects folders)
 *  - Unconditionally excludes temporary WeChat-send directory "QuBaoBaoSend"
 *  - Uploads 100% lossless originals (JPG/PNG/WebP/HEIC/GIF/MP4/MOV) + lightweight ~25KB JPEG thumbs
 *  - Automatically detects newly added images/GIFs/videos via MediaStore ContentObserver
 */
object LocalSyncManager {
    private const val MAX_FILE_BYTES = 12L * 1024L * 1024L * 1024L // 12 GiB per original file (chunked resumable above 32 MiB)
    private const val CHUNKED_UPLOAD_THRESHOLD_BYTES = 32L * 1024L * 1024L // 32 MiB
    private const val TEMP_DIR_EXCLUDE = "QuBaoBaoSend"

    private val syncExecutor = Executors.newSingleThreadExecutor()
    private val isSyncing = AtomicBoolean(false)
    private val cancelRequested = AtomicBoolean(false)
    private val mainHandler = Handler(Looper.getMainLooper())

    @Volatile
    var lastProgress: SyncProgress = SyncProgress(false, "未同步")
        private set

    @Volatile
    var cachedFolders: List<LocalFolderSummary>? = null
        private set

    @Volatile
    var progressListener: ((SyncProgress) -> Unit)? = null

    fun formatBytes(bytes: Long): String {
        if (bytes <= 0L) return "0B"
        return when {
            bytes >= 1024L * 1024L * 1024L -> String.format(Locale.US, "%.2fGB", bytes / 1073741824.0)
            bytes >= 1024L * 1024L -> String.format(Locale.US, "%.1fMB", bytes / 1048576.0)
            bytes >= 1024L -> "${bytes / 1024L}KB"
            else -> "${bytes}B"
        }
    }

    fun formatSpeed(bytesPerSec: Long): String {
        if (bytesPerSec <= 0L) return "计算中..."
        return when {
            bytesPerSec >= 1024L * 1024L -> String.format(Locale.US, "%.1f MB/s", bytesPerSec / 1048576.0)
            bytesPerSec >= 1024L -> "${bytesPerSec / 1024L} KB/s"
            else -> "${bytesPerSec} B/s"
        }
    }

    fun cancelSync() {
        if (isSyncing.get()) {
            cancelRequested.set(true)
        }
    }

    private fun resolveNormalizedImageExt(filename: String, mimeType: String): String {
        val lowerName = filename.lowercase(Locale.US)
        val rawExt = lowerName.substringAfterLast('.', "")
        val mime = mimeType.lowercase(Locale.US).substringBefore(';').trim()
        return when {
            rawExt == "jpg" || rawExt == "jpeg" || mime == "image/jpeg" || mime == "image/jpg" -> "jpg"
            rawExt == "png" || mime == "image/png" -> "png"
            rawExt == "webp" || mime == "image/webp" -> "webp"
            rawExt == "heic" || rawExt == "heif" || mime == "image/heic" || mime == "image/heif" -> "heic"
            rawExt == "bmp" || mime == "image/bmp" -> "bmp"
            rawExt == "avif" || mime == "image/avif" -> "avif"
            rawExt == "gif" || mime == "image/gif" -> "gif"
            else -> rawExt
        }
    }

    private fun isGifEntry(filename: String, mimeType: String): Boolean {
        return resolveNormalizedImageExt(filename, mimeType) == "gif"
    }

    private fun resolveNormalizedVideoExt(filename: String, mimeType: String): String {
        val lowerName = filename.lowercase(Locale.US)
        val rawExt = lowerName.substringAfterLast('.', "")
        val mime = mimeType.lowercase(Locale.US).substringBefore(';').trim()
        return when {
            rawExt == "mp4" || rawExt == "m4v" || rawExt == "3gp" || mime == "video/mp4" || mime == "video/x-m4v" || mime == "video/3gpp" -> "mp4"
            rawExt == "mov" || mime == "video/quicktime" -> "mov"
            rawExt == "mkv" || mime == "video/x-matroska" -> "mkv"
            rawExt == "webm" || mime == "video/webm" -> "webm"
            else -> rawExt
        }
    }

    private fun matchesUserFormatFilter(
        allowImages: Boolean,
        allowGif: Boolean,
        allowVideo: Boolean,
        allowedImgExts: Set<String>,
        allowedVideoExts: Set<String>,
        filename: String,
        mimeType: String,
        isVideo: Boolean,
    ): Boolean {
        if (isVideo) {
            if (!allowVideo || allowedVideoExts.isEmpty()) return false
            val vExt = resolveNormalizedVideoExt(filename, mimeType)
            return vExt in allowedVideoExts
        }
        val ext = resolveNormalizedImageExt(filename, mimeType)
        if (ext == "gif") return allowGif
        if (!allowImages) return false
        if (allowedImgExts.isEmpty()) return false
        return ext in allowedImgExts
    }

    private var imgObserver: ContentObserver? = null
    private var vidObserver: ContentObserver? = null
    private var debounceRunnable: Runnable? = null

    fun requiredMediaPermissions(): Array<String> {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            arrayOf(Manifest.permission.READ_MEDIA_IMAGES, Manifest.permission.READ_MEDIA_VIDEO)
        } else {
            arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)
        }
    }

    fun hasMediaPermissions(ctx: Context): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            ContextCompat.checkSelfPermission(ctx, Manifest.permission.READ_MEDIA_IMAGES) == PackageManager.PERMISSION_GRANTED ||
                ContextCompat.checkSelfPermission(ctx, Manifest.permission.READ_MEDIA_VIDEO) == PackageManager.PERMISSION_GRANTED
        } else {
            ContextCompat.checkSelfPermission(ctx, Manifest.permission.READ_EXTERNAL_STORAGE) == PackageManager.PERMISSION_GRANTED
        }
    }

    private fun isOnWifi(ctx: Context): Boolean {
        return try {
            val cm = ctx.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
            val net = cm.activeNetwork ?: return false
            val caps = cm.getNetworkCapabilities(net) ?: return false
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
                caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
        } catch (_: Exception) {
            true
        }
    }

    private fun shouldExcludeFolder(bucket: String, relPath: String): Boolean {
        if (bucket.isBlank() || bucket.startsWith(".")) return true
        if (bucket.contains(TEMP_DIR_EXCLUDE, ignoreCase = true)) return true
        if (relPath.contains(TEMP_DIR_EXCLUDE, ignoreCase = true)) return true
        return false
    }

    fun scanLocalFolders(ctx: Context): List<LocalFolderSummary> {
        if (!hasMediaPermissions(ctx)) return emptyList()
        val acc = LinkedHashMap<String, IntArray>() // [img, gif, vid]
        val bytesMap = HashMap<String, Long>()

        fun scanCollection(uri: Uri, isVideo: Boolean) {
            val proj = mutableListOf(
                MediaStore.MediaColumns.BUCKET_DISPLAY_NAME,
                MediaStore.MediaColumns.MIME_TYPE,
                MediaStore.MediaColumns.SIZE,
                MediaStore.MediaColumns.DISPLAY_NAME
            )
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                proj.add(MediaStore.MediaColumns.RELATIVE_PATH)
                proj.add(MediaStore.MediaColumns.IS_PENDING)
            }
            try {
                ctx.contentResolver.query(uri, proj.toTypedArray(), null, null, null)?.use { c ->
                    val bCol = c.getColumnIndex(MediaStore.MediaColumns.BUCKET_DISPLAY_NAME)
                    val mCol = c.getColumnIndex(MediaStore.MediaColumns.MIME_TYPE)
                    val sCol = c.getColumnIndex(MediaStore.MediaColumns.SIZE)
                    val nCol = c.getColumnIndex(MediaStore.MediaColumns.DISPLAY_NAME)
                    val rCol = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) c.getColumnIndex(MediaStore.MediaColumns.RELATIVE_PATH) else -1
                    val pCol = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) c.getColumnIndex(MediaStore.MediaColumns.IS_PENDING) else -1
                    while (c.moveToNext()) {
                        if (pCol >= 0 && c.getInt(pCol) != 0) continue
                        val bucket = if (bCol >= 0) c.getString(bCol).orEmpty().trim() else ""
                        val rel = if (rCol >= 0) c.getString(rCol).orEmpty() else ""
                        if (shouldExcludeFolder(bucket, rel)) continue
                        val sz = if (sCol >= 0) c.getLong(sCol) else 0L
                        if (sz <= 0L) continue
                        val mime = if (mCol >= 0) c.getString(mCol).orEmpty().lowercase() else ""
                        val name = if (nCol >= 0) c.getString(nCol).orEmpty().lowercase() else ""
                        val counts = acc.getOrPut(bucket) { IntArray(3) }
                        when {
                            isVideo -> counts[2]++
                            mime == "image/gif" || name.endsWith(".gif") -> counts[1]++
                            else -> counts[0]++
                        }
                        bytesMap[bucket] = (bytesMap[bucket] ?: 0L) + sz
                    }
                }
            } catch (_: Exception) {
            }
        }

        scanCollection(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, isVideo = false)
        scanCollection(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, isVideo = true)

        val result = acc.entries.map { (name, counts) ->
            LocalFolderSummary(
                name = name,
                imageCount = counts[0],
                gifCount = counts[1],
                videoCount = counts[2],
                totalBytes = bytesMap[name] ?: 0L,
            )
        }.sortedByDescending { it.totalCount }
        cachedFolders = result
        return result
    }

    private fun queryWhitelistedEntries(ctx: Context, whitelist: Set<String>): List<LocalMediaEntry> {
        if (whitelist.isEmpty() || !hasMediaPermissions(ctx)) return emptyList()
        val allowImages = Prefs.isSyncImagesEnabled(ctx)
        val allowGif = Prefs.isSyncGifEnabled(ctx)
        val allowVideo = Prefs.isSyncVideoEnabled(ctx)
        val allowedImgExts = Prefs.getSyncImageFormats(ctx)
        val allowedVideoExts = Prefs.getSyncVideoFormats(ctx)
        val out = mutableListOf<LocalMediaEntry>()

        fun queryOne(collection: Uri, isVideo: Boolean) {
            if (isVideo && (!allowVideo || allowedVideoExts.isEmpty())) return
            if (!isVideo && !allowImages && !allowGif) return
            val proj = mutableListOf(
                MediaStore.MediaColumns._ID,
                MediaStore.MediaColumns.BUCKET_DISPLAY_NAME,
                MediaStore.MediaColumns.DISPLAY_NAME,
                MediaStore.MediaColumns.MIME_TYPE,
                MediaStore.MediaColumns.SIZE,
                MediaStore.MediaColumns.DATE_MODIFIED,
                MediaStore.MediaColumns.DATE_TAKEN,
                MediaStore.MediaColumns.WIDTH,
                MediaStore.MediaColumns.HEIGHT
            )
            if (isVideo) proj.add(MediaStore.Video.VideoColumns.DURATION)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                proj.add(MediaStore.MediaColumns.RELATIVE_PATH)
                proj.add(MediaStore.MediaColumns.IS_PENDING)
            }
            val sort = "${MediaStore.MediaColumns.DATE_MODIFIED} DESC"
            try {
                ctx.contentResolver.query(collection, proj.toTypedArray(), null, null, sort)?.use { c ->
                    val idCol = c.getColumnIndex(MediaStore.MediaColumns._ID)
                    val bCol = c.getColumnIndex(MediaStore.MediaColumns.BUCKET_DISPLAY_NAME)
                    val nCol = c.getColumnIndex(MediaStore.MediaColumns.DISPLAY_NAME)
                    val mCol = c.getColumnIndex(MediaStore.MediaColumns.MIME_TYPE)
                    val sCol = c.getColumnIndex(MediaStore.MediaColumns.SIZE)
                    val dmCol = c.getColumnIndex(MediaStore.MediaColumns.DATE_MODIFIED)
                    val dtCol = c.getColumnIndex(MediaStore.MediaColumns.DATE_TAKEN)
                    val wCol = c.getColumnIndex(MediaStore.MediaColumns.WIDTH)
                    val hCol = c.getColumnIndex(MediaStore.MediaColumns.HEIGHT)
                    val durCol = if (isVideo) c.getColumnIndex(MediaStore.Video.VideoColumns.DURATION) else -1
                    val rCol = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) c.getColumnIndex(MediaStore.MediaColumns.RELATIVE_PATH) else -1
                    val pCol = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) c.getColumnIndex(MediaStore.MediaColumns.IS_PENDING) else -1

                    while (c.moveToNext()) {
                        if (idCol < 0) continue
                        if (pCol >= 0 && c.getInt(pCol) != 0) continue
                        val bucket = if (bCol >= 0) c.getString(bCol).orEmpty().trim() else ""
                        if (bucket !in whitelist) continue
                        val rel = if (rCol >= 0) c.getString(rCol).orEmpty() else ""
                        if (shouldExcludeFolder(bucket, rel)) continue
                        val size = if (sCol >= 0) c.getLong(sCol) else 0L
                        if (size <= 0L || size > MAX_FILE_BYTES) continue
                        val rowId = c.getLong(idCol)
                        val uri = ContentUris.withAppendedId(collection, rowId)
                        val name = if (nCol >= 0) c.getString(nCol).orEmpty().ifBlank { "media_$rowId" } else "media_$rowId"
                        val mime = if (mCol >= 0) c.getString(mCol).orEmpty() else ""
                        if (!matchesUserFormatFilter(allowImages, allowGif, allowVideo, allowedImgExts, allowedVideoExts, name, mime, isVideo)) {
                            continue
                        }
                        val dmSec = if (dmCol >= 0) c.getLong(dmCol) else 0L
                        val dtMs = if (dtCol >= 0) c.getLong(dtCol) else dmSec * 1000L
                        val w = if (wCol >= 0) c.getInt(wCol) else 0
                        val h = if (hCol >= 0) c.getInt(hCol) else 0
                        val dur = if (durCol >= 0) c.getLong(durCol) else 0L
                        out.add(LocalMediaEntry(uri, bucket, name, mime, isVideo, size, dmSec, dtMs, w, h, dur))
                    }
                }
            } catch (_: Exception) {
            }
        }

        queryOne(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, isVideo = false)
        queryOne(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, isVideo = true)
        return out.sortedByDescending { it.dateModifiedSec }
    }

    private fun computeSha256(ctx: Context, uri: Uri): String? {
        return try {
            val md = MessageDigest.getInstance("SHA-256")
            ctx.contentResolver.openInputStream(uri)?.use { inp ->
                val buf = ByteArray(64 * 1024)
                while (true) {
                    val n = inp.read(buf)
                    if (n <= 0) break
                    md.update(buf, 0, n)
                }
            } ?: return null
            md.digest().joinToString("") { "%02x".format(it) }
        } catch (_: Exception) {
            null
        }
    }

    private fun generateThumbnailJpeg(ctx: Context, entry: LocalMediaEntry): ByteArray? {
        var bmp: Bitmap? = null
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                try {
                    bmp = ctx.contentResolver.loadThumbnail(entry.contentUri, Size(420, 420), null)
                } catch (_: Exception) {
                }
            }
            if (bmp == null && entry.isVideo) {
                val mmr = MediaMetadataRetriever()
                try {
                    mmr.setDataSource(ctx, entry.contentUri)
                    bmp = mmr.getFrameAtTime(0L, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                } catch (_: Exception) {
                } finally {
                    try { mmr.release() } catch (_: Exception) {}
                }
            }
            if (bmp == null && !entry.isVideo) {
                val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                ctx.contentResolver.openInputStream(entry.contentUri)?.use { BitmapFactory.decodeStream(it, null, bounds) }
                val w = bounds.outWidth
                val h = bounds.outHeight
                if (w > 0 && h > 0) {
                    var sample = 1
                    while (w / sample > 480 || h / sample > 480) sample *= 2
                    val opts = BitmapFactory.Options().apply { inSampleSize = sample }
                    ctx.contentResolver.openInputStream(entry.contentUri)?.use { bmp = BitmapFactory.decodeStream(it, null, opts) }
                }
            }
            val src = bmp ?: return null
            val maxSide = 400
            val scaled = if (src.width > maxSide || src.height > maxSide) {
                val ratio = maxSide.toFloat() / maxOf(src.width, src.height).toFloat()
                Bitmap.createScaledBitmap(
                    src,
                    (src.width * ratio).toInt().coerceAtLeast(1),
                    (src.height * ratio).toInt().coerceAtLeast(1),
                    true
                )
            } else {
                src
            }
            val bos = ByteArrayOutputStream()
            scaled.compress(Bitmap.CompressFormat.JPEG, 82, bos)
            if (scaled !== src) scaled.recycle()
            src.recycle()
            return bos.toByteArray()
        } catch (_: Exception) {
            try { bmp?.recycle() } catch (_: Exception) {}
            return null
        }
    }

    /**
     * Generates a crisp 2048px compressed HD display preview JPEG (~250-350KB) for static images.
     * Kept permanently hot on Guangzhou SSD for instant 120Hz full-screen preview even after the
     * 100% lossless original is archived to cold Google Drive storage.
     */
    private fun generateHdPreviewJpeg(ctx: Context, entry: LocalMediaEntry): ByteArray? {
        if (entry.isVideo || isGifEntry(entry.filename, entry.mimeType)) return null
        var bmp: Bitmap? = null
        try {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            ctx.contentResolver.openInputStream(entry.contentUri)?.use { BitmapFactory.decodeStream(it, null, bounds) }
            val w = bounds.outWidth
            val h = bounds.outHeight
            if (w <= 0 || h <= 0) return null
            val maxSide = 2048
            var sample = 1
            while (w / (sample * 2) >= maxSide || h / (sample * 2) >= maxSide) {
                sample *= 2
            }
            val opts = BitmapFactory.Options().apply { inSampleSize = sample }
            ctx.contentResolver.openInputStream(entry.contentUri)?.use { bmp = BitmapFactory.decodeStream(it, null, opts) }
            val src = bmp ?: return null
            val scaled = if (src.width > maxSide || src.height > maxSide) {
                val ratio = maxSide.toFloat() / maxOf(src.width, src.height).toFloat()
                Bitmap.createScaledBitmap(
                    src,
                    (src.width * ratio).toInt().coerceAtLeast(1),
                    (src.height * ratio).toInt().coerceAtLeast(1),
                    true
                )
            } else {
                src
            }
            val bos = ByteArrayOutputStream()
            scaled.compress(Bitmap.CompressFormat.JPEG, 84, bos)
            if (scaled !== src) scaled.recycle()
            src.recycle()
            val bytes = bos.toByteArray()
            return if (bytes.size in 1024..(4 * 1024 * 1024)) bytes else null
        } catch (_: Exception) {
            try { bmp?.recycle() } catch (_: Exception) {}
            return null
        }
    }

    /**
     * Computes 64-bit horizontal perceptual difference hash (9x8 grayscale -> 16 lowercase hex chars)
     * for static images so Stage 3 search can spread burst near-duplicate angles off the first screen.
     */
    private fun computeImageDhash(ctx: Context, entry: LocalMediaEntry): String {
        if (entry.isVideo || isGifEntry(entry.filename, entry.mimeType)) return ""
        var rawBmp: Bitmap? = null
        var tiny: Bitmap? = null
        return try {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            ctx.contentResolver.openInputStream(entry.contentUri)?.use {
                BitmapFactory.decodeStream(it, null, bounds)
            }
            if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return ""
            var sample = 1
            while (bounds.outWidth / sample > 128 || bounds.outHeight / sample > 128) sample *= 2
            val opts = BitmapFactory.Options().apply { inSampleSize = sample }
            rawBmp = ctx.contentResolver.openInputStream(entry.contentUri)?.use {
                BitmapFactory.decodeStream(it, null, opts)
            } ?: return ""
            tiny = Bitmap.createScaledBitmap(rawBmp, 9, 8, true)
            var bits = 0L
            for (y in 0 until 8) {
                for (x in 0 until 8) {
                    val pL = tiny.getPixel(x, y)
                    val pR = tiny.getPixel(x + 1, y)
                    val gL = (((pL shr 16) and 0xff) * 77 + ((pL shr 8) and 0xff) * 150 + (pL and 0xff) * 29) shr 8
                    val gR = (((pR shr 16) and 0xff) * 77 + ((pR shr 8) and 0xff) * 150 + (pR and 0xff) * 29) shr 8
                    bits = (bits shl 1) or (if (gL > gR) 1L else 0L)
                }
            }
            String.format("%016x", bits)
        } catch (_: Exception) {
            ""
        } finally {
            try { if (tiny != null && tiny !== rawBmp) tiny.recycle() } catch (_: Exception) {}
            try { rawBmp?.recycle() } catch (_: Exception) {}
        }
    }

    private fun emit(progress: SyncProgress) {
        lastProgress = progress
        mainHandler.post { progressListener?.invoke(progress) }
    }

    fun triggerSyncNow(ctx: Context, ignoreWifiGuard: Boolean = false) {
        val appCtx = ctx.applicationContext
        if (!Prefs.isConfigured(appCtx)) return
        val whitelist = Prefs.getSyncFolders(appCtx)
        if (whitelist.isEmpty()) {
            emit(SyncProgress(false, "尚未勾选需要同步的本地文件夹"))
            return
        }
        if (!hasMediaPermissions(appCtx)) {
            emit(SyncProgress(false, "未授予相册/视频读取权限"))
            return
        }
        if (!ignoreWifiGuard && Prefs.isWifiOnlySync(appCtx) && !isOnWifi(appCtx)) {
            emit(SyncProgress(false, "等待 Wi-Fi 连接后自动无损上传"))
            return
        }
        if (!isSyncing.compareAndSet(false, true)) return
        cancelRequested.set(false)

        syncExecutor.execute {
            var uploaded = 0
            var skipped = 0
            var failed = 0
            var totalBytes = 0L
            var uploadedBytes = 0L
            var targetLibName = ""
            try {
                val url = Prefs.getServerUrl(appCtx)
                val tok = Prefs.getApiToken(appCtx)
                emit(SyncProgress(true, "正在连接目标上传图库...", phase = "scanning"))
                val targetCheck = ApiClient.checkSyncHashes(url, tok, emptyList())
                val targetLibIds = targetCheck.libraryIds
                val targetLibKey = targetLibIds.sorted().joinToString(",")
                targetLibName = targetCheck.libraryName.ifBlank { "${targetLibIds.size}个图库" }
                emit(SyncProgress(true, "正在扫描 ${whitelist.size} 个目录 →「$targetLibName」...", phase = "scanning", targetLibName = targetLibName))

                val entries = queryWhitelistedEntries(appCtx, whitelist)
                val candidates = mutableListOf<LocalMediaEntry>()
                for (e in entries) {
                    val scopedKey = "$targetLibKey|${e.cacheKey()}"
                    if (Prefs.isLocalMediaSynced(appCtx, scopedKey)) {
                        skipped++
                    } else {
                        candidates.add(e)
                    }
                }
                if (candidates.isEmpty()) {
                    emit(
                        SyncProgress(
                            running = false,
                            message = "✅「$targetLibName」已全部同步（跳过 $skipped 项已传原文件）",
                            uploadedCount = 0,
                            skippedCount = skipped,
                            failedCount = 0,
                            phase = "done",
                            targetLibName = targetLibName,
                        )
                    )
                    return@execute
                }

                totalBytes = candidates.sumOf { it.sizeBytes }
                val totalCount = candidates.size
                var completed = 0
                val batchStartMs = System.currentTimeMillis()
                var netBytesSent = 0L
                var smoothSpeed = 0L
                var lastEmitMs = 0L

                fun emitLive(phase: String, curFile: String, force: Boolean = false) {
                    val now = System.currentTimeMillis()
                    if (!force && now - lastEmitMs < 250L) return
                    lastEmitMs = now
                    val elapsedSec = ((now - batchStartMs) / 1000.0).coerceAtLeast(0.2)
                    val avgSpeed = if (netBytesSent > 0L) (netBytesSent / elapsedSec).toLong() else 0L
                    smoothSpeed = if (smoothSpeed == 0L) avgSpeed else ((smoothSpeed * 6 + avgSpeed * 4) / 10)
                    val remBytes = (totalBytes - uploadedBytes).coerceAtLeast(0L)
                    val eta = if (smoothSpeed > 1024L && remBytes > 0L) (remBytes / smoothSpeed) else 0L
                    val msg = when (phase) {
                        "checking" -> "正在比对去重（剩余 ${totalCount - completed} 个 · ${formatBytes(remBytes)}）..."
                        else -> "正在无损上传至「$targetLibName」($completed/$totalCount)"
                    }
                    emit(
                        SyncProgress(
                            running = true,
                            message = msg,
                            uploadedCount = uploaded,
                            skippedCount = skipped,
                            failedCount = failed,
                            phase = phase,
                            targetLibName = targetLibName,
                            currentFileName = curFile,
                            totalFiles = totalCount,
                            completedFiles = completed,
                            totalBytes = totalBytes,
                            uploadedBytes = uploadedBytes.coerceAtMost(totalBytes),
                            speedBytesPerSec = smoothSpeed,
                            etaSeconds = eta,
                        )
                    )
                }

                // Process in chunks of 40 so dedup & progress stay super responsive
                val chunkSize = 40
                for (chunkStart in candidates.indices step chunkSize) {
                    if (cancelRequested.get()) {
                        emit(
                            SyncProgress(
                                running = false,
                                message = "⏹ 已手动停止同步（本次已上传 $uploaded 项，跳过 $skipped 项）",
                                uploadedCount = uploaded,
                                skippedCount = skipped,
                                failedCount = failed,
                                phase = "cancelled",
                                targetLibName = targetLibName,
                                totalFiles = totalCount,
                                completedFiles = completed,
                                totalBytes = totalBytes,
                                uploadedBytes = uploadedBytes,
                            )
                        )
                        return@execute
                    }
                    if (!ignoreWifiGuard && Prefs.isWifiOnlySync(appCtx) && !isOnWifi(appCtx)) {
                        emit(
                            SyncProgress(
                                running = false,
                                message = "已切换移动网络，暂停上传（已传 $uploaded 项）",
                                uploadedCount = uploaded,
                                skippedCount = skipped,
                                failedCount = failed,
                                phase = "cancelled",
                                targetLibName = targetLibName,
                                totalFiles = totalCount,
                                completedFiles = completed,
                                totalBytes = totalBytes,
                                uploadedBytes = uploadedBytes,
                            )
                        )
                        return@execute
                    }
                    val chunk = candidates.subList(chunkStart, minOf(chunkStart + chunkSize, candidates.size))
                    emitLive("checking", chunk.firstOrNull()?.filename.orEmpty(), force = true)
                    val hashed = mutableListOf<Pair<LocalMediaEntry, String>>()
                    for (entry in chunk) {
                        if (cancelRequested.get()) break
                        val sha = computeSha256(appCtx, entry.contentUri)
                        if (sha != null) hashed.add(Pair(entry, sha)) else {
                            failed++
                            completed++
                            uploadedBytes += entry.sizeBytes
                        }
                    }
                    if (hashed.isEmpty()) continue

                    val serverExisting = try {
                        ApiClient.checkSyncHashes(url, tok, hashed.map { it.second }, targetLibIds).existing
                    } catch (_: Exception) {
                        emptySet()
                    }

                    for ((entry, sha) in hashed) {
                        if (cancelRequested.get()) break
                        val scopedKey = "$targetLibKey|${entry.cacheKey()}"
                        if (sha.lowercase() in serverExisting) {
                            Prefs.markLocalMediaSynced(appCtx, scopedKey, sha)
                            skipped++
                            completed++
                            uploadedBytes += entry.sizeBytes
                            emitLive("checking", entry.filename, force = false)
                            continue
                        }
                        val bytesBeforeFile = uploadedBytes
                        var writtenForThisFile = 0L
                        emitLive("uploading", entry.filename, force = true)
                        val onBytes: (Long) -> Unit = { delta ->
                            writtenForThisFile += delta
                            netBytesSent += delta
                            uploadedBytes = bytesBeforeFile + writtenForThisFile.coerceAtMost(entry.sizeBytes)
                            emitLive("uploading", entry.filename, force = false)
                        }
                        val fileDhash = computeImageDhash(appCtx, entry)
                        val res = if (entry.sizeBytes > CHUNKED_UPLOAD_THRESHOLD_BYTES) {
                            ApiClient.uploadChunkedStream(
                                ctx = appCtx,
                                serverUrl = url,
                                token = tok,
                                contentUri = entry.contentUri,
                                sha256 = sha,
                                folder = entry.folder,
                                filename = entry.filename,
                                mimeType = entry.mimeType,
                                width = entry.width,
                                height = entry.height,
                                durationMs = entry.durationMs,
                                takenAtMs = entry.dateTakenMs,
                                sizeBytes = entry.sizeBytes,
                                libraryIds = targetLibIds,
                                dhash = fileDhash,
                                onBytesWritten = onBytes,
                                isCancelled = { cancelRequested.get() },
                            )
                        } else {
                            ApiClient.uploadOriginalStream(
                                ctx = appCtx,
                                serverUrl = url,
                                token = tok,
                                contentUri = entry.contentUri,
                                sha256 = sha,
                                folder = entry.folder,
                                filename = entry.filename,
                                mimeType = entry.mimeType,
                                width = entry.width,
                                height = entry.height,
                                durationMs = entry.durationMs,
                                takenAtMs = entry.dateTakenMs,
                                sizeBytes = entry.sizeBytes,
                                libraryIds = targetLibIds,
                                dhash = fileDhash,
                                onBytesWritten = onBytes,
                                isCancelled = { cancelRequested.get() },
                            )
                        }
                        completed++
                        uploadedBytes = bytesBeforeFile + entry.sizeBytes
                        if (res.ok) {
                            Prefs.markLocalMediaSynced(appCtx, scopedKey, sha)
                            if (res.deduplicated) {
                                skipped++
                            } else {
                                uploaded++
                                val outLibIds = res.libraryIds.ifEmpty { targetLibIds }
                                val thumb = generateThumbnailJpeg(appCtx, entry)
                                if (thumb != null && res.assetId.isNotBlank()) {
                                    ApiClient.uploadThumbBytes(url, tok, res.assetId, thumb, outLibIds)
                                }
                                if (!entry.isVideo && !isGifEntry(entry.filename, entry.mimeType) && res.assetId.isNotBlank()) {
                                    val hdPreview = generateHdPreviewJpeg(appCtx, entry)
                                    if (hdPreview != null) {
                                        ApiClient.uploadPreviewBytes(url, tok, res.assetId, hdPreview, outLibIds)
                                    }
                                }
                            }
                            emitLive("uploading", entry.filename, force = true)
                        } else if (cancelRequested.get()) {
                            break
                        } else {
                            failed++
                            if (res.error.contains("空间") || res.error.contains("401") || res.error.contains("无权") || res.error.contains("尚未勾选")) {
                                emit(
                                    SyncProgress(
                                        running = false,
                                        message = "⚠️ 同步中止：${res.error}",
                                        uploadedCount = uploaded,
                                        skippedCount = skipped,
                                        failedCount = failed,
                                        phase = "error",
                                        targetLibName = targetLibName,
                                        totalFiles = totalCount,
                                        completedFiles = completed,
                                        totalBytes = totalBytes,
                                        uploadedBytes = uploadedBytes,
                                    )
                                )
                                return@execute
                            }
                        }
                    }
                }

                val summary = when {
                    cancelRequested.get() -> "⏹ 已停止同步（已传 $uploaded 项，跳过 $skipped 项）"
                    failed == 0 -> "✅「$targetLibName」无损同步完成：新增 $uploaded 项（${formatBytes(netBytesSent)}），跳过 $skipped 项"
                    else -> "「$targetLibName」同步完成：新增 $uploaded 项，跳过 $skipped 项，失败 $failed 项"
                }
                emit(
                    SyncProgress(
                        running = false,
                        message = summary,
                        uploadedCount = uploaded,
                        skippedCount = skipped,
                        failedCount = failed,
                        phase = if (cancelRequested.get()) "cancelled" else "done",
                        targetLibName = targetLibName,
                        totalFiles = totalCount,
                        completedFiles = completed,
                        totalBytes = totalBytes,
                        uploadedBytes = uploadedBytes.coerceAtMost(totalBytes),
                        speedBytesPerSec = smoothSpeed,
                    )
                )
            } catch (e: Exception) {
                emit(
                    SyncProgress(
                        running = false,
                        message = "❌ 同步异常：${e.message?.take(48)}",
                        uploadedCount = uploaded,
                        skippedCount = skipped,
                        failedCount = failed,
                        phase = "error",
                        targetLibName = targetLibName,
                    )
                )
            } finally {
                cancelRequested.set(false)
                isSyncing.set(false)
            }
        }
    }

    /**
     * Watches MediaStore Images + Video for newly saved/captured media in whitelisted folders
     * and auto-uploads them losslessly after a 3-second flush debounce.
     */
    fun registerObserver(ctx: Context) {
        val appCtx = ctx.applicationContext
        if (imgObserver != null || vidObserver != null) return
        val onChange = {
            if (Prefs.isAutoSyncEnabled(appCtx) && Prefs.getSyncFolders(appCtx).isNotEmpty()) {
                debounceRunnable?.let { mainHandler.removeCallbacks(it) }
                val r = Runnable { triggerSyncNow(appCtx, ignoreWifiGuard = false) }
                debounceRunnable = r
                mainHandler.postDelayed(r, 3000L)
            }
        }
        val io = object : ContentObserver(mainHandler) {
            override fun onChange(selfChange: Boolean) = onChange()
        }
        val vo = object : ContentObserver(mainHandler) {
            override fun onChange(selfChange: Boolean) = onChange()
        }
        try {
            appCtx.contentResolver.registerContentObserver(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, true, io)
            appCtx.contentResolver.registerContentObserver(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, true, vo)
            imgObserver = io
            vidObserver = vo
        } catch (_: Exception) {
        }
    }

    fun unregisterObserver(ctx: Context) {
        val appCtx = ctx.applicationContext
        debounceRunnable?.let { mainHandler.removeCallbacks(it) }
        debounceRunnable = null
        imgObserver?.let {
            try { appCtx.contentResolver.unregisterContentObserver(it) } catch (_: Exception) {}
        }
        vidObserver?.let {
            try { appCtx.contentResolver.unregisterContentObserver(it) } catch (_: Exception) {}
        }
        imgObserver = null
        vidObserver = null
    }
}
