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
        if (imageCount > 0) parts.add("${imageCount}图")
        if (gifCount > 0) parts.add("${gifCount}动图")
        if (videoCount > 0) parts.add("${videoCount}视频")
        return parts.joinToString(" / ").ifBlank { "0项" }
    }
}

data class SyncProgress(
    val running: Boolean,
    val message: String,
    val uploadedCount: Int = 0,
    val skippedCount: Int = 0,
    val failedCount: Int = 0,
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
    private const val MAX_FILE_BYTES = 100L * 1024L * 1024L // 100 MB per original file
    private const val TEMP_DIR_EXCLUDE = "QuBaoBaoSend"

    private val syncExecutor = Executors.newSingleThreadExecutor()
    private val isSyncing = AtomicBoolean(false)
    private val mainHandler = Handler(Looper.getMainLooper())

    @Volatile
    var lastProgress: SyncProgress = SyncProgress(false, "未同步")
        private set

    @Volatile
    var progressListener: ((SyncProgress) -> Unit)? = null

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

        return acc.entries.map { (name, counts) ->
            LocalFolderSummary(
                name = name,
                imageCount = counts[0],
                gifCount = counts[1],
                videoCount = counts[2],
                totalBytes = bytesMap[name] ?: 0L,
            )
        }.sortedByDescending { it.totalCount }
    }

    private fun queryWhitelistedEntries(ctx: Context, whitelist: Set<String>): List<LocalMediaEntry> {
        if (whitelist.isEmpty() || !hasMediaPermissions(ctx)) return emptyList()
        val out = mutableListOf<LocalMediaEntry>()

        fun queryOne(collection: Uri, isVideo: Boolean) {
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

        syncExecutor.execute {
            var uploaded = 0
            var skipped = 0
            var failed = 0
            try {
                val url = Prefs.getServerUrl(appCtx)
                val tok = Prefs.getApiToken(appCtx)
                emit(SyncProgress(true, "正在连接目标上传仓库..."))
                val targetCheck = ApiClient.checkSyncHashes(url, tok, emptyList())
                val targetLibIds = targetCheck.libraryIds
                val targetLibKey = targetLibIds.sorted().joinToString(",")
                val targetLibName = targetCheck.libraryName.ifBlank { "${targetLibIds.size}个仓库" }
                emit(SyncProgress(true, "正在扫描 ${whitelist.size} 个目录 →「$targetLibName」..."))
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
                    emit(SyncProgress(false, "✅「$targetLibName」已全部同步（跳过 $skipped 项已传原文件）", 0, skipped, 0))
                    return@execute
                }

                // Process in chunks of 40 so dedup & progress stay super responsive
                val chunkSize = 40
                var processed = 0
                for (chunkStart in candidates.indices step chunkSize) {
                    if (!ignoreWifiGuard && Prefs.isWifiOnlySync(appCtx) && !isOnWifi(appCtx)) {
                        emit(SyncProgress(false, "已切换移动网络，暂停上传（已传 $uploaded 项）", uploaded, skipped, failed))
                        return@execute
                    }
                    val chunk = candidates.subList(chunkStart, minOf(chunkStart + chunkSize, candidates.size))
                    val hashed = mutableListOf<Pair<LocalMediaEntry, String>>()
                    for (entry in chunk) {
                        val sha = computeSha256(appCtx, entry.contentUri)
                        if (sha != null) hashed.add(Pair(entry, sha)) else failed++
                    }
                    if (hashed.isEmpty()) continue

                    val serverExisting = try {
                        ApiClient.checkSyncHashes(url, tok, hashed.map { it.second }, targetLibIds).existing
                    } catch (_: Exception) {
                        emptySet()
                    }

                    for ((entry, sha) in hashed) {
                        processed++
                        val scopedKey = "$targetLibKey|${entry.cacheKey()}"
                        if (sha.lowercase() in serverExisting) {
                            Prefs.markLocalMediaSynced(appCtx, scopedKey, sha)
                            skipped++
                            continue
                        }
                        emit(SyncProgress(true, "无损上传至「$targetLibName」($processed/${candidates.size})：${entry.filename.take(14)}", uploaded, skipped, failed))
                        val res = ApiClient.uploadOriginalStream(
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
                        )
                        if (res.ok) {
                            Prefs.markLocalMediaSynced(appCtx, scopedKey, sha)
                            if (res.deduplicated) {
                                skipped++
                            } else {
                                uploaded++
                                val thumb = generateThumbnailJpeg(appCtx, entry)
                                if (thumb != null && res.assetId.isNotBlank()) {
                                    ApiClient.uploadThumbBytes(url, tok, res.assetId, thumb, res.libraryIds.ifEmpty { targetLibIds })
                                }
                            }
                        } else {
                            failed++
                            if (res.error.contains("空间") || res.error.contains("401") || res.error.contains("无权") || res.error.contains("尚未勾选")) {
                                emit(SyncProgress(false, "⚠️ 同步中止：${res.error}", uploaded, skipped, failed))
                                return@execute
                            }
                        }
                    }
                }

                val summary = if (failed == 0) {
                    "✅「$targetLibName」同步完成：新增 $uploaded 项，跳过重复 $skipped 项"
                } else {
                    "「$targetLibName」同步完成：新增 $uploaded 项，跳过 $skipped 项，失败 $failed 项"
                }
                emit(SyncProgress(false, summary, uploaded, skipped, failed))
            } catch (e: Exception) {
                emit(SyncProgress(false, "❌ 同步异常：${e.message?.take(40)}", uploaded, skipped, failed))
            } finally {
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
