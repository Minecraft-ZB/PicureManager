package com.qubaobao.picturemanager

import android.Manifest
import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.database.ContentObserver
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.MediaMetadataRetriever
import android.media.MediaScannerConnection
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.provider.Settings
import android.util.Size
import androidx.core.content.ContextCompat
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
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

data class AutoCleanupOutcome(
    val processedCount: Int,
    val hiddenCount: Int,
    val deletedCount: Int,
    val freedBytes: Long,
    val pendingTagCount: Int,
    val pendingArchiveCount: Int,
    val needsTrashUris: List<Uri>,
    val needsAllFilesPermission: Boolean,
    val summary: String,
)

data class HiddenMediaStats(
    val count: Int,
    val totalBytes: Long,
)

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
    val filePath: String = "",
) {
    fun cacheKey(): String = "${contentUri}|$sizeBytes|$dateModifiedSec"
}

/**
 * Lossless Multi-Format Local Media Scanner & Auto-Upload Watcher:
 *  - Strictly whitelist-driven (0 folders synced until user explicitly selects folders)
 *  - Unconditionally excludes temporary WeChat-send directory "QuBaoBaoSend" and hidden vault ".QuBaoBaoHidden"
 *  - Uploads 100% lossless originals (JPG/PNG/WebP/HEIC/GIF/MP4/MOV) + lightweight ~25KB JPEG thumbs
 *  - Automatically detects newly added images/GIFs/videos via MediaStore ContentObserver
 *  - Optional post-tagging auto-clean/hide engine: verifies cloud storage + AI tagging completion before hiding/deleting
 */
object LocalSyncManager {
    private const val MAX_FILE_BYTES = 12L * 1024L * 1024L * 1024L // 12 GiB per original file (chunked resumable above 32 MiB)
    private const val CHUNKED_UPLOAD_THRESHOLD_BYTES = 32L * 1024L * 1024L // 32 MiB
    private const val TEMP_DIR_EXCLUDE = "QuBaoBaoSend"
    private const val HIDDEN_VAULT_NAME = ".QuBaoBaoHidden"

    private val syncExecutor = Executors.newSingleThreadExecutor()
    private val cleanupExecutor = Executors.newSingleThreadExecutor()
    private val isSyncing = AtomicBoolean(false)
    private val isCleaning = AtomicBoolean(false)
    private val cancelRequested = AtomicBoolean(false)
    private val mainHandler = Handler(Looper.getMainLooper())
    private var cleanupPollRunnable: Runnable? = null

    @Volatile
    var lastPendingTrashUris: List<Uri> = emptyList()
        private set

    @Volatile
    var cleanupOutcomeListener: ((AutoCleanupOutcome) -> Unit)? = null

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
        return when {
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU -> arrayOf(
                Manifest.permission.READ_MEDIA_IMAGES,
                Manifest.permission.READ_MEDIA_VIDEO,
                Manifest.permission.ACCESS_MEDIA_LOCATION,
            )
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q -> arrayOf(
                Manifest.permission.READ_EXTERNAL_STORAGE,
                Manifest.permission.ACCESS_MEDIA_LOCATION,
            )
            else -> arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)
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
        if (bucket.contains(HIDDEN_VAULT_NAME, ignoreCase = true)) return true
        if (relPath.contains(HIDDEN_VAULT_NAME, ignoreCase = true)) return true
        return false
    }

    fun hasAllFilesAccess(): Boolean {
        return Build.VERSION.SDK_INT < Build.VERSION_CODES.R || Environment.isExternalStorageManager()
    }

    fun openAllFilesAccessSettings(ctx: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return
        try {
            val intent = Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION).apply {
                data = Uri.parse("package:${ctx.packageName}")
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            ctx.startActivity(intent)
        } catch (_: Exception) {
            try {
                ctx.startActivity(Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION).apply {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                })
            } catch (_: Exception) {
            }
        }
    }

    private fun hiddenVaultDir(ctx: Context): File {
        val base = ctx.getExternalFilesDir(null) ?: ctx.filesDir
        return File(base, "hidden_vault")
    }

    fun getHiddenMediaStats(ctx: Context): HiddenMediaStats {
        val obj = Prefs.getHiddenLocalFiles(ctx)
        val keys = obj.keys()
        var cnt = 0
        var total = 0L
        val stale = mutableListOf<String>()
        while (keys.hasNext()) {
            val pathKey = keys.next()
            val f = File(pathKey)
            if (f.exists() && f.isFile) {
                cnt++
                total += f.length()
            } else {
                stale.add(pathKey)
            }
        }
        if (stale.isNotEmpty()) Prefs.removeHiddenLocalFiles(ctx, stale)
        return HiddenMediaStats(cnt, total)
    }

    fun getPendingCleanupCount(ctx: Context): Int = Prefs.getPendingCleanupReceipts(ctx).length()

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
            @Suppress("DEPRECATION")
            val dataColName = MediaStore.MediaColumns.DATA
            val proj = mutableListOf(
                MediaStore.MediaColumns._ID,
                MediaStore.MediaColumns.BUCKET_DISPLAY_NAME,
                MediaStore.MediaColumns.DISPLAY_NAME,
                MediaStore.MediaColumns.MIME_TYPE,
                MediaStore.MediaColumns.SIZE,
                MediaStore.MediaColumns.DATE_MODIFIED,
                MediaStore.MediaColumns.DATE_TAKEN,
                MediaStore.MediaColumns.WIDTH,
                MediaStore.MediaColumns.HEIGHT,
                dataColName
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
                    val dCol = c.getColumnIndex(dataColName)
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
                        val fpath = if (dCol >= 0) c.getString(dCol).orEmpty().trim() else ""
                        out.add(LocalMediaEntry(uri, bucket, name, mime, isVideo, size, dmSec, dtMs, w, h, dur, fpath))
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
                            recordPendingCleanupReceipt(appCtx, entry, sha)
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
                            recordPendingCleanupReceipt(appCtx, entry, sha)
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
                if (Prefs.isAutoCleanAfterTagEnabled(appCtx)) {
                    scheduleCleanupPoll(appCtx, delayMs = 20_000L)
                }
            }
        }
    }

    private fun recordPendingCleanupReceipt(ctx: Context, entry: LocalMediaEntry, sha256: String) {
        if (shouldExcludeFolder(entry.folder, entry.filePath)) return
        val rec = JSONObject()
            .put("uri", entry.contentUri.toString())
            .put("path", entry.filePath)
            .put("folder", entry.folder)
            .put("filename", entry.filename)
            .put("mime", entry.mimeType)
            .put("size", entry.sizeBytes)
            .put("mtime", entry.dateModifiedSec)
            .put("is_video", entry.isVideo)
            .put("added_ms", System.currentTimeMillis())
        Prefs.upsertPendingCleanupReceipt(ctx, sha256, rec)
    }

    private fun safeFolderSegment(raw: String): String {
        val cleaned = raw.replace(Regex("[\\\\/:*?\"<>|]"), "_").trim().trim('.')
        return cleaned.ifBlank { "Album" }.take(60)
    }

    private fun moveFileSafely(src: File, dst: File): Boolean {
        dst.parentFile?.mkdirs()
        if (src.renameTo(dst)) return true
        val tmp = File(dst.parentFile, "${dst.name}.tmp_${System.nanoTime()}")
        try {
            FileInputStream(src).use { inp ->
                FileOutputStream(tmp).use { out ->
                    val buf = ByteArray(64 * 1024)
                    while (true) {
                        val n = inp.read(buf)
                        if (n <= 0) break
                        out.write(buf, 0, n)
                    }
                    out.fd.sync()
                }
            }
            if (tmp.length() != src.length()) {
                tmp.delete()
                return false
            }
            if (!tmp.renameTo(dst)) {
                tmp.delete()
                return false
            }
            src.delete()
            return true
        } catch (_: Exception) {
            tmp.delete()
            return false
        }
    }

    private fun uniqueFileInDir(dir: File, filename: String): File {
        val cleanName = filename.replace(Regex("[\\\\/:*?\"<>|]"), "_").ifBlank { "media.bin" }
        var cand = File(dir, cleanName)
        if (!cand.exists()) return cand
        val dot = cleanName.lastIndexOf('.')
        val stem = if (dot > 0) cleanName.substring(0, dot) else cleanName
        val ext = if (dot > 0) cleanName.substring(dot) else ""
        for (i in 1..999) {
            cand = File(dir, "${stem}_$i$ext")
            if (!cand.exists()) return cand
        }
        return File(dir, "${stem}_${System.currentTimeMillis()}$ext")
    }

    private fun removeFromMediaStore(ctx: Context, uri: Uri?, oldPath: String) {
        if (uri != null) {
            try {
                ctx.contentResolver.delete(uri, null, null)
            } catch (_: Exception) {
            }
        }
        if (oldPath.isNotBlank()) {
            val scanTargets = LinkedHashSet<String>()
            scanTargets.add(oldPath)
            File(oldPath).parentFile?.absolutePath?.takeIf { it.isNotBlank() }?.let { scanTargets.add(it) }
            try {
                MediaScannerConnection.scanFile(ctx, scanTargets.toTypedArray(), null, null)
            } catch (_: Exception) {
            }
        }
    }

    private fun ensureNomediaFile(dir: File) {
        dir.mkdirs()
        val nomedia = File(dir, ".nomedia")
        if (!nomedia.exists()) {
            try { nomedia.createNewFile() } catch (_: Exception) {}
        }
    }

    fun scheduleCleanupPoll(ctx: Context, delayMs: Long = 30_000L) {
        val appCtx = ctx.applicationContext
        cleanupPollRunnable?.let { mainHandler.removeCallbacks(it) }
        if (!Prefs.isAutoCleanAfterTagEnabled(appCtx)) {
            cleanupPollRunnable = null
            return
        }
        if (Prefs.getPendingCleanupReceipts(appCtx).length() == 0) {
            cleanupPollRunnable = null
            return
        }
        val r = Runnable {
            runAutoCleanupCheck(appCtx, scanExistingSynced = false) { out ->
                if (Prefs.isAutoCleanAfterTagEnabled(appCtx) &&
                    (out.pendingTagCount > 0 || out.pendingArchiveCount > 0) &&
                    Prefs.getPendingCleanupReceipts(appCtx).length() > 0
                ) {
                    scheduleCleanupPoll(appCtx, delayMs = 60_000L)
                }
            }
        }
        cleanupPollRunnable = r
        mainHandler.postDelayed(r, delayMs)
    }

    fun runAutoCleanupCheck(
        ctx: Context,
        scanExistingSynced: Boolean = false,
        onDone: ((AutoCleanupOutcome) -> Unit)? = null,
    ) {
        val appCtx = ctx.applicationContext
        if (!Prefs.isConfigured(appCtx) || !hasMediaPermissions(appCtx)) {
            val empty = AutoCleanupOutcome(0, 0, 0, 0L, 0, 0, emptyList(), false, "未配置或未授权相册权限")
            mainHandler.post { onDone?.invoke(empty) }
            return
        }
        if (!isCleaning.compareAndSet(false, true)) return

        cleanupExecutor.execute {
            try {
                val whitelist = Prefs.getSyncFolders(appCtx)
                if (scanExistingSynced && whitelist.isNotEmpty()) {
                    // Hydrate pending ledger with already-synced files inside current whitelisted albums
                    val entries = queryWhitelistedEntries(appCtx, whitelist)
                    val existingLedger = Prefs.getPendingCleanupReceipts(appCtx)
                    for (e in entries) {
                        val sha = Prefs.getSyncedShaForSuffix(appCtx, e.cacheKey()) ?: continue
                        if (!existingLedger.has(sha)) {
                            recordPendingCleanupReceipt(appCtx, e, sha)
                        }
                    }
                }

                val receiptsObj = Prefs.getPendingCleanupReceipts(appCtx)
                val allShas = mutableListOf<String>()
                val keysIt = receiptsObj.keys()
                while (keysIt.hasNext()) {
                    allShas.add(keysIt.next())
                }

                if (allShas.isEmpty()) {
                    lastPendingTrashUris = emptyList()
                    val out = AutoCleanupOutcome(0, 0, 0, 0L, 0, 0, emptyList(), false, "当前没有待处理的已同步本地图片")
                    mainHandler.post {
                        cleanupOutcomeListener?.invoke(out)
                        onDone?.invoke(out)
                    }
                    return@execute
                }

                val url = Prefs.getServerUrl(appCtx)
                val tok = Prefs.getApiToken(appCtx)
                val mode = Prefs.getAutoCleanMode(appCtx)
                val requireCloud = Prefs.isAutoCleanRequireCloudArchive(appCtx)
                val includeManual = Prefs.isAutoCleanIncludeManual(appCtx)
                val useSystemTrash = Prefs.isAutoCleanUseSystemTrash(appCtx)
                val hasAllFiles = hasAllFilesAccess()

                val eligibleSet = LinkedHashSet<String>()
                val pendingReasons = LinkedHashMap<String, String>()
                for (i in allShas.indices step 200) {
                    val sub = allShas.subList(i, minOf(i + 200, allShas.size))
                    val res = ApiClient.checkCleanupEligible(url, tok, sub, requireCloud, includeManual)
                    eligibleSet.addAll(res.eligibleShas)
                    pendingReasons.putAll(res.pendingReasons)
                }

                var hiddenCount = 0
                var deletedCount = 0
                var freedBytes = 0L
                var needsAllFilesPerm = false
                val needsTrashUris = mutableListOf<Uri>()
                val completedShas = mutableListOf<String>()
                val staleShas = mutableListOf<String>()

                for (sha in eligibleSet) {
                    val rec = receiptsObj.optJSONObject(sha) ?: continue
                    val rawPath = rec.optString("path").trim()
                    val rawUri = rec.optString("uri").trim()
                    val folder = rec.optString("folder").trim()
                    val filename = rec.optString("filename").trim()
                    val mime = rec.optString("mime").trim()
                    val expectedSize = rec.optLong("size", 0L)
                    val contentUri = if (rawUri.isNotBlank()) try { Uri.parse(rawUri) } catch (_: Exception) { null } else null

                    if (folder.isNotBlank() && whitelist.isNotEmpty() && folder !in whitelist) {
                        // Never touch a folder removed from whitelist!
                        staleShas.add(sha)
                        continue
                    }

                    val origFile = if (rawPath.isNotBlank()) File(rawPath) else null
                    if (origFile != null && !origFile.exists()) {
                        // Already removed or moved by user
                        staleShas.add(sha)
                        continue
                    }
                    if (origFile != null && expectedSize > 0L && origFile.length() != expectedSize) {
                        // Local file was modified since upload -> never touch!
                        staleShas.add(sha)
                        continue
                    }

                    if (mode == Prefs.AUTO_CLEAN_MODE_HIDE) {
                        if (!hasAllFiles || origFile == null) {
                            needsAllFilesPerm = true
                            continue
                        }
                        val vaultRoot = hiddenVaultDir(appCtx)
                        ensureNomediaFile(vaultRoot)
                        val subDir = File(vaultRoot, safeFolderSegment(folder))
                        subDir.mkdirs()
                        val dst = uniqueFileInDir(subDir, filename.ifBlank { origFile.name })
                        if (moveFileSafely(origFile, dst)) {
                            removeFromMediaStore(appCtx, contentUri, origFile.absolutePath)
                            Prefs.recordHiddenLocalFile(
                                appCtx,
                                dst.absolutePath,
                                JSONObject()
                                    .put("orig_path", origFile.absolutePath)
                                    .put("folder", folder)
                                    .put("filename", origFile.name)
                                    .put("mime", mime)
                                    .put("size", dst.length())
                                    .put("hidden_ms", System.currentTimeMillis())
                            )
                            hiddenCount++
                            completedShas.add(sha)
                        }
                    } else {
                        // Delete mode (reclaim phone storage)
                        if (useSystemTrash && Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && contentUri != null) {
                            needsTrashUris.add(contentUri)
                        } else if (hasAllFiles && origFile != null) {
                            val sz = origFile.length()
                            if (origFile.delete() || !origFile.exists()) {
                                removeFromMediaStore(appCtx, contentUri, origFile.absolutePath)
                                deletedCount++
                                freedBytes += sz
                                completedShas.add(sha)
                            }
                        } else if (contentUri != null) {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                                needsTrashUris.add(contentUri)
                            } else {
                                needsAllFilesPerm = true
                            }
                        }
                    }
                }

                // Prune stale receipts for files no longer on disk or excluded
                for ((sha, reason) in pendingReasons) {
                    if (reason == "not_uploaded" || reason == "manual_tag_excluded") {
                        val rec = receiptsObj.optJSONObject(sha)
                        val p = rec?.optString("path").orEmpty()
                        if (p.isNotBlank() && !File(p).exists()) staleShas.add(sha)
                    }
                }
                if (completedShas.isNotEmpty()) Prefs.removePendingCleanupReceipts(appCtx, completedShas)
                if (staleShas.isNotEmpty()) Prefs.removePendingCleanupReceipts(appCtx, staleShas)

                var pendingTag = 0
                var pendingArchive = 0
                for ((_, reason) in pendingReasons) {
                    if (reason == "tagging_pending") pendingTag++
                    else if (reason == "awaiting_cloud_archive") pendingArchive++
                }

                lastPendingTrashUris = needsTrashUris.take(100)
                val processed = hiddenCount + deletedCount
                val summary = when {
                    hiddenCount > 0 -> "🙈 已自动隐藏 $hiddenCount 张（从相册隐身，随时可恢复）"
                    deletedCount > 0 -> "🧹 已自动清除 $deletedCount 张，释放 ${formatBytes(freedBytes)}"
                    needsTrashUris.isNotEmpty() -> if (useSystemTrash) {
                        "🗑️ 有 ${needsTrashUris.size} 张已达标，点下方「移入回收站」可联动小米相册即时清理"
                    } else {
                        "🗑️ 有 ${needsTrashUris.size} 张已达标，可一键移入系统回收站（或开启所有文件权限静默清除）"
                    }
                    needsAllFilesPerm -> "🛡️ 需开启「所有文件访问」权限才能在后台静默隐藏本地图片"
                    pendingTag > 0 || pendingArchive > 0 -> "⏳ 等待中：${pendingTag} 张待打标 · ${pendingArchive} 张待云盘归档"
                    else -> "✅ 已检查完毕，暂无新的可清理图片"
                }
                if (processed > 0) {
                    Prefs.setLastAutoCleanSummary(appCtx, summary)
                }
                val out = AutoCleanupOutcome(
                    processedCount = processed,
                    hiddenCount = hiddenCount,
                    deletedCount = deletedCount,
                    freedBytes = freedBytes,
                    pendingTagCount = pendingTag,
                    pendingArchiveCount = pendingArchive,
                    needsTrashUris = lastPendingTrashUris,
                    needsAllFilesPermission = needsAllFilesPerm,
                    summary = summary,
                )
                mainHandler.post {
                    cleanupOutcomeListener?.invoke(out)
                    onDone?.invoke(out)
                }
            } catch (e: Exception) {
                val out = AutoCleanupOutcome(0, 0, 0, 0L, 0, 0, emptyList(), false, "检查失败：${e.message?.take(48)}")
                mainHandler.post {
                    cleanupOutcomeListener?.invoke(out)
                    onDone?.invoke(out)
                }
            } finally {
                isCleaning.set(false)
            }
        }
    }

    fun markTrashRequestCompleted(ctx: Context) {
        val appCtx = ctx.applicationContext
        cleanupExecutor.execute {
            val receipts = Prefs.getPendingCleanupReceipts(appCtx)
            val gone = mutableListOf<String>()
            val it = receipts.keys()
            while (it.hasNext()) {
                val sha = it.next()
                val p = receipts.optJSONObject(sha)?.optString("path").orEmpty()
                if (p.isNotBlank() && !File(p).exists()) gone.add(sha)
            }
            if (gone.isNotEmpty()) Prefs.removePendingCleanupReceipts(appCtx, gone)
            lastPendingTrashUris = emptyList()
        }
    }

    fun restoreAllHiddenMedia(ctx: Context, onDone: (restored: Int, failed: Int) -> Unit) {
        val appCtx = ctx.applicationContext
        cleanupExecutor.execute {
            val hiddenObj = Prefs.getHiddenLocalFiles(appCtx)
            val keys = mutableListOf<String>()
            val it = hiddenObj.keys()
            while (it.hasNext()) keys.add(it.next())

            var restored = 0
            var failed = 0
            val doneKeys = mutableListOf<String>()
            val scanPaths = mutableListOf<String>()

            for (hiddenPath in keys) {
                val rec = hiddenObj.optJSONObject(hiddenPath) ?: continue
                val src = File(hiddenPath)
                if (!src.exists()) {
                    doneKeys.add(hiddenPath)
                    continue
                }
                val origPath = rec.optString("orig_path").trim()
                val targetDir = if (origPath.isNotBlank()) {
                    File(origPath).parentFile ?: Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_PICTURES)
                } else {
                    Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_PICTURES)
                }
                val origName = if (origPath.isNotBlank()) File(origPath).name else src.name
                val dst = uniqueFileInDir(targetDir, origName)
                if (moveFileSafely(src, dst)) {
                    restored++
                    doneKeys.add(hiddenPath)
                    scanPaths.add(dst.absolutePath)
                } else {
                    failed++
                }
            }

            if (doneKeys.isNotEmpty()) Prefs.removeHiddenLocalFiles(appCtx, doneKeys)
            if (scanPaths.isNotEmpty()) {
                try {
                    MediaScannerConnection.scanFile(appCtx, scanPaths.toTypedArray(), null, null)
                } catch (_: Exception) {
                }
            }
            mainHandler.post { onDone(restored, failed) }
        }
    }

    fun purgeAllHiddenMedia(ctx: Context, onDone: (deleted: Int, freedBytes: Long) -> Unit) {
        val appCtx = ctx.applicationContext
        cleanupExecutor.execute {
            val hiddenObj = Prefs.getHiddenLocalFiles(appCtx)
            val keys = mutableListOf<String>()
            val it = hiddenObj.keys()
            while (it.hasNext()) keys.add(it.next())

            var deleted = 0
            var freed = 0L
            val doneKeys = mutableListOf<String>()
            for (hiddenPath in keys) {
                val f = File(hiddenPath)
                if (!f.exists()) {
                    doneKeys.add(hiddenPath)
                    continue
                }
                val sz = f.length()
                if (f.delete() || !f.exists()) {
                    deleted++
                    freed += sz
                    doneKeys.add(hiddenPath)
                }
            }
            if (doneKeys.isNotEmpty()) Prefs.removeHiddenLocalFiles(appCtx, doneKeys)
            mainHandler.post { onDone(deleted, freed) }
        }
    }

    /**
     * Watches MediaStore Images + Video for newly saved/captured media in whitelisted folders
     * and auto-uploads them losslessly after a 3-second flush debounce.
     */
    fun registerObserver(ctx: Context) {
        val appCtx = ctx.applicationContext
        if (Prefs.isAutoCleanAfterTagEnabled(appCtx)) {
            scheduleCleanupPoll(appCtx, delayMs = 25_000L)
        }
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
        cleanupPollRunnable?.let { mainHandler.removeCallbacks(it) }
        cleanupPollRunnable = null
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
