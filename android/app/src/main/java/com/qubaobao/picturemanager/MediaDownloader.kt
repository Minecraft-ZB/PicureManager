package com.qubaobao.picturemanager

import android.content.ContentValues
import android.content.Context
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import java.io.BufferedInputStream
import java.io.File
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.Locale

data class LocalDownloadTarget(
    val displayName: String,
    val relativePath: String, // e.g. "Pictures/QuBaoBao", "DCIM/Camera", "Pictures/WeiXin"
    val itemCount: Int = 0,
    val isLastUsed: Boolean = false,
    val isDefault: Boolean = false,
    val isCustom: Boolean = false,
)

data class DownloadOneResult(
    val ok: Boolean,
    val savedUri: Uri? = null,
    val savedRelPath: String = "",
    val displayName: String = "",
    val bytesWritten: Long = 0L,
    val error: String = "",
    val cancelled: Boolean = false,
)

/**
 * Lossless original media downloader with custom local Album / Folder selection.
 *
 * - Downloads 100% lossless original bytes from `item.originalUrl` (auto-hydrating cold Drive originals on server)
 * - Streams in 64 KiB chunks directly into Android MediaStore with atomic `IS_PENDING` visibility
 * - Works on Android 10–15 / HyperOS 3.0 with ZERO extra runtime permissions (zero AndroidManifest changes!)
 */
object MediaDownloader {
    private val ALLOWED_ROOTS = setOf("Pictures", "DCIM", "Movies")
    private val EXCLUDED_SEGMENTS = setOf("QuBaoBaoSend", ".QuBaoBaoHidden")

    fun formatBytes(bytes: Long): String {
        if (bytes <= 0L) return ""
        return when {
            bytes >= 1024L * 1024L * 1024L -> String.format(Locale.US, "%.2fGB", bytes / 1073741824.0)
            bytes >= 1024L * 1024L -> String.format(Locale.US, "%.1fMB", bytes / 1048576.0)
            bytes >= 1024L -> "${bytes / 1024L}KB"
            else -> "${bytes}B"
        }
    }

    /**
     * Normalizes user-entered album name or relative path into a safe Android MediaStore path
     * rooted under `Pictures/`, `DCIM/`, or `Movies/` (e.g. "大G参考" -> "Pictures/大G参考").
     * Returns empty string if input has no valid folder characters.
     */
    fun normalizeTargetRelPath(raw: String, defaultRoot: String = "Pictures"): String {
        val safeRoot = if (defaultRoot in ALLOWED_ROOTS) defaultRoot else "Pictures"
        val unified = raw.trim().replace('\\', '/')
        if (unified.isBlank()) return ""
        val cleanSegments = unified.split('/')
            .map { seg ->
                seg.trim()
                    .replace(Regex("[\\\\/:*?\"<>|\\p{Cntrl}]"), "_")
                    .trim('.')
                    .take(48)
                    .trim()
            }
            .filter { it.isNotEmpty() && it != "." && it != ".." }
        if (cleanSegments.isEmpty()) return ""

        val first = cleanSegments.first()
        val matchedRoot = ALLOWED_ROOTS.firstOrNull { it.equals(first, ignoreCase = true) }
        return if (matchedRoot != null) {
            if (cleanSegments.size == 1) matchedRoot
            else (listOf(matchedRoot) + cleanSegments.drop(1)).joinToString("/")
        } else {
            (listOf(safeRoot) + cleanSegments).joinToString("/")
        }
    }

    fun friendlyAlbumName(relativePath: String): String {
        val norm = relativePath.trim().trim('/')
        if (norm.equals(Prefs.DEFAULT_DOWNLOAD_REL_PATH, ignoreCase = true)) {
            return "QuBaoBao（趣宝宝下载）"
        }
        val leaf = norm.substringAfterLast('/').ifBlank { norm }
        return when (leaf.lowercase(Locale.US)) {
            "camera" -> "相机"
            "weixin", "wechat" -> "微信"
            "screenshots" -> "截屏"
            "qq_images" -> "QQ 图片"
            "pictures" -> "Pictures 主目录"
            "dcim" -> "DCIM 相册主目录"
            "movies" -> "Movies 视频目录"
            else -> leaf
        }
    }

    private fun isExcludedPath(relPath: String): Boolean {
        val segs = relPath.trim().trim('/').split('/')
        for (s in segs) {
            if (s.startsWith(".")) return true
            if (EXCLUDED_SEGMENTS.any { it.equals(s, ignoreCase = true) }) return true
        }
        return false
    }

    /**
     * Scans existing local phone albums via MediaStore + merges Last-Used, Default (`Pictures/QuBaoBao`),
     * and user-created custom download folders so the user can choose ANY album or create a new one.
     */
    fun discoverLocalAlbumTargets(ctx: Context): List<LocalDownloadTarget> {
        val lastPath = normalizeTargetRelPath(Prefs.getLastDownloadRelPath(ctx))
            .ifBlank { Prefs.DEFAULT_DOWNLOAD_REL_PATH }
        val customPaths = Prefs.getCustomDownloadDirs(ctx)
            .mapNotNull { normalizeTargetRelPath(it).takeIf { p -> p.isNotBlank() } }
            .toCollection(LinkedHashSet())

        // Map lowercased relPath -> (canonicalRelPath, count)
        val discovered = LinkedHashMap<String, Pair<String, Int>>()

        fun scan(collection: Uri) {
            val proj = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                arrayOf(
                    MediaStore.MediaColumns.RELATIVE_PATH,
                    MediaStore.MediaColumns.BUCKET_DISPLAY_NAME,
                    MediaStore.MediaColumns.IS_PENDING,
                )
            } else {
                @Suppress("DEPRECATION")
                arrayOf(
                    MediaStore.MediaColumns.DATA,
                    MediaStore.MediaColumns.BUCKET_DISPLAY_NAME,
                )
            }
            try {
                ctx.contentResolver.query(collection, proj, null, null, null)?.use { c ->
                    val relCol = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        c.getColumnIndex(MediaStore.MediaColumns.RELATIVE_PATH)
                    } else -1
                    val pendCol = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        c.getColumnIndex(MediaStore.MediaColumns.IS_PENDING)
                    } else -1
                    @Suppress("DEPRECATION")
                    val dataCol = if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
                        c.getColumnIndex(MediaStore.MediaColumns.DATA)
                    } else -1
                    val bucketCol = c.getColumnIndex(MediaStore.MediaColumns.BUCKET_DISPLAY_NAME)

                    while (c.moveToNext()) {
                        if (pendCol >= 0 && c.getInt(pendCol) != 0) continue
                        val rawRel = if (relCol >= 0) {
                            c.getString(relCol).orEmpty().trim().trim('/')
                        } else if (dataCol >= 0) {
                            val full = c.getString(dataCol).orEmpty()
                            val extRoot = Environment.getExternalStorageDirectory().absolutePath.trimEnd('/') + "/"
                            if (full.startsWith(extRoot)) {
                                File(full.removePrefix(extRoot)).parent?.replace('\\', '/')?.trim('/').orEmpty()
                            } else ""
                        } else ""

                        val bucket = if (bucketCol >= 0) c.getString(bucketCol).orEmpty().trim() else ""
                        val candidate = if (rawRel.isNotBlank()) rawRel else if (bucket.isNotBlank()) "Pictures/$bucket" else ""
                        if (candidate.isBlank() || isExcludedPath(candidate)) continue

                        // Only keep writable MediaStore public roots (Pictures / DCIM / Movies)
                        val firstSeg = candidate.substringBefore('/')
                        val matchedRoot = ALLOWED_ROOTS.firstOrNull { it.equals(firstSeg, ignoreCase = true) } ?: continue
                        val canonical = if (candidate.contains('/')) {
                            matchedRoot + "/" + candidate.substringAfter('/')
                        } else {
                            matchedRoot
                        }
                        val key = canonical.lowercase(Locale.US)
                        val prev = discovered[key]
                        discovered[key] = Pair(prev?.first ?: canonical, (prev?.second ?: 0) + 1)
                    }
                }
            } catch (_: Exception) {
            }
        }

        if (LocalSyncManager.hasMediaPermissions(ctx)) {
            scan(MediaStore.Images.Media.EXTERNAL_CONTENT_URI)
            scan(MediaStore.Video.Media.EXTERNAL_CONTENT_URI)
        }

        val out = mutableListOf<LocalDownloadTarget>()
        val seenKeys = HashSet<String>()

        fun addEntry(relPath: String, isLast: Boolean, isDef: Boolean, isCust: Boolean) {
            val key = relPath.lowercase(Locale.US)
            if (!seenKeys.add(key)) return
            val disc = discovered[key]
            out.add(
                LocalDownloadTarget(
                    displayName = friendlyAlbumName(relPath),
                    relativePath = disc?.first ?: relPath,
                    itemCount = disc?.second ?: 0,
                    isLastUsed = isLast,
                    isDefault = isDef,
                    isCustom = isCust,
                )
            )
        }

        // 1. Last-used target pinned first
        addEntry(
            relPath = lastPath,
            isLast = true,
            isDef = lastPath.equals(Prefs.DEFAULT_DOWNLOAD_REL_PATH, ignoreCase = true),
            isCust = customPaths.any { it.equals(lastPath, ignoreCase = true) },
        )

        // 2. Default QuBaoBao download album + Built-in Camera quick target
        addEntry(
            relPath = Prefs.DEFAULT_DOWNLOAD_REL_PATH,
            isLast = false,
            isDef = true,
            isCust = false,
        )

        // 3. User-created custom download folders
        for (cp in customPaths) {
            addEntry(relPath = cp, isLast = false, isDef = false, isCust = true)
        }

        // 4. All discovered real phone albums sorted by count descending (plus DCIM/Camera fallback if unread)
        val sortedDisc = discovered.values.sortedByDescending { it.second }
        for ((canon, _) in sortedDisc) {
            addEntry(relPath = canon, isLast = false, isDef = false, isCust = false)
        }
        addEntry(relPath = "DCIM/Camera", isLast = false, isDef = false, isCust = false)

        return out
    }

    private fun buildCleanFilename(item: PictureItem, resolvedExt: String): String {
        val ext = resolvedExt.trim().trimStart('.').lowercase(Locale.US).ifBlank {
            if (item.mediaKind == "video") "mp4" else "jpg"
        }
        val orig = item.origName.trim()
        if (orig.isNotBlank()) {
            val clean = orig
                .replace(Regex("[\\\\/:*?\"<>|\\p{Cntrl}]"), "_")
                .trim()
                .take(80)
            if (clean.isNotBlank()) {
                val hasExt = clean.contains('.') && clean.substringAfterLast('.').length in 2..5
                if (!hasExt) return "$clean.$ext"
                val curExt = clean.substringAfterLast('.').lowercase(Locale.US)
                val sameFamily = curExt == ext ||
                    (curExt == "jpeg" && ext == "jpg") ||
                    (curExt == "jpg" && ext == "jpeg") ||
                    (curExt == "heif" && ext == "heic")
                return if (sameFamily) clean else "${clean.substringBeforeLast('.')}.$ext"
            }
        }
        val titleSeg = listOf(item.brand, item.model, item.kit)
            .filter { it.isNotBlank() && it != "未知" }
            .joinToString("_")
            .replace(Regex("[\\\\/:*?\"<>|\\s\\p{Cntrl}]"), "_")
            .take(32)
            .trim('_')
        val shortId = item.id.take(8).ifBlank { (System.currentTimeMillis() % 100000).toString() }
        return if (titleSeg.isNotBlank()) "QBB_${titleSeg}_${shortId}.$ext" else "QBB_${shortId}.$ext"
    }

    private fun resolveMimeType(item: PictureItem, ext: String): String {
        val m = item.mime.trim().lowercase(Locale.US)
        if (m.startsWith("image/") || m.startsWith("video/")) return m
        return when (ext.lowercase(Locale.US)) {
            "png" -> "image/png"
            "webp" -> "image/webp"
            "gif" -> "image/gif"
            "heic", "heif" -> "image/heic"
            "bmp" -> "image/bmp"
            "avif" -> "image/avif"
            "mp4", "m4v" -> "video/mp4"
            "mov" -> "video/quicktime"
            "mkv" -> "video/x-matroska"
            "webm" -> "video/webm"
            else -> if (item.mediaKind == "video") "video/mp4" else "image/jpeg"
        }
    }

    /**
     * Streams the 100% lossless original file directly from `item.originalUrl` into the chosen
     * local album/folder via Android MediaStore.
     */
    fun downloadOriginalToAlbum(
        ctx: Context,
        serverUrl: String,
        token: String,
        item: PictureItem,
        targetRelPath: String,
        onBytesProgress: ((downloaded: Long, total: Long) -> Unit)? = null,
        isCancelled: (() -> Boolean)? = null,
    ): DownloadOneResult {
        if (isCancelled?.invoke() == true) {
            return DownloadOneResult(ok = false, cancelled = true, error = "已取消")
        }
        val relUrl = item.originalUrl.ifBlank { item.previewUrl }
        if (relUrl.isBlank()) {
            return DownloadOneResult(ok = false, error = "该文件暂无可用下载地址")
        }
        val fullUrl = if (relUrl.startsWith("http://") || relUrl.startsWith("https://")) {
            relUrl
        } else {
            "${serverUrl.trimEnd('/')}/${relUrl.trimStart('/')}"
        }

        val isVideo = item.mediaKind == "video"
        val cleanTarget = normalizeTargetRelPath(targetRelPath).ifBlank { Prefs.DEFAULT_DOWNLOAD_REL_PATH }

        val conn = (URL(fullUrl).openConnection() as HttpURLConnection).apply {
            connectTimeout = 15000
            readTimeout = 180000
            instanceFollowRedirects = true
            requestMethod = "GET"
            if (token.isNotBlank()) setRequestProperty("X-API-Token", token)
            setRequestProperty("Accept", "*/*")
        }

        var insertedUri: Uri? = null
        var legacyTmp: File? = null
        try {
            val code = conn.responseCode
            if (code == 401) return DownloadOneResult(ok = false, error = "登录已失效（401）")
            if (code == 403) return DownloadOneResult(ok = false, error = "无权下载该文件（403）")
            if (code !in 200..299) {
                return DownloadOneResult(ok = false, error = "服务器返回异常（HTTP $code）")
            }

            val contentType = conn.contentType.orEmpty().substringBefore(';').trim().lowercase(Locale.US)
            val extFromMime = when (contentType) {
                "image/png" -> "png"
                "image/webp" -> "webp"
                "image/gif" -> "gif"
                "image/heic", "image/heif" -> "heic"
                "image/bmp" -> "bmp"
                "image/avif" -> "avif"
                "video/mp4" -> "mp4"
                "video/quicktime" -> "mov"
                "video/x-matroska" -> "mkv"
                "video/webm" -> "webm"
                else -> ""
            }
            val finalExt = extFromMime.ifBlank { item.ext.ifBlank { if (isVideo) "mp4" else "jpg" } }
            val finalMime = if (contentType.startsWith("image/") || contentType.startsWith("video/")) {
                contentType
            } else {
                resolveMimeType(item, finalExt)
            }
            val fileName = buildCleanFilename(item, finalExt)
            val expectedTotal = conn.contentLengthLong.takeIf { it > 0L } ?: item.sizeBytes

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val resolver = ctx.contentResolver
                val collection = if (isVideo) {
                    MediaStore.Video.Media.EXTERNAL_CONTENT_URI
                } else {
                    MediaStore.Images.Media.EXTERNAL_CONTENT_URI
                }

                // Enforce MediaStore root rules cleanly (Images -> Pictures/DCIM; Videos -> DCIM/Movies/Pictures)
                var effectiveRel = if (!isVideo && cleanTarget.startsWith("Movies", ignoreCase = true)) {
                    val sub = cleanTarget.substringAfter('/', "").trim('/')
                    if (sub.isNotBlank()) "Pictures/$sub" else "Pictures"
                } else {
                    cleanTarget
                }

                fun tryInsert(rel: String): Uri? {
                    val values = ContentValues().apply {
                        put(MediaStore.MediaColumns.DISPLAY_NAME, fileName)
                        put(MediaStore.MediaColumns.MIME_TYPE, finalMime)
                        put(MediaStore.MediaColumns.RELATIVE_PATH, "${rel.trimEnd('/')}/")
                        put(MediaStore.MediaColumns.IS_PENDING, 1)
                    }
                    return resolver.insert(collection, values)
                }

                insertedUri = try {
                    tryInsert(effectiveRel)
                } catch (e: IllegalArgumentException) {
                    // Android 10 (API 29) MediaStore.Video may reject Pictures/* -> fallback gracefully to Movies/*
                    if (isVideo && effectiveRel.startsWith("Pictures", ignoreCase = true)) {
                        val sub = effectiveRel.substringAfter('/', "").trim('/')
                        effectiveRel = if (sub.isNotBlank()) "Movies/$sub" else "Movies"
                        tryInsert(effectiveRel)
                    } else {
                        throw e
                    }
                }

                val outUri = insertedUri ?: return DownloadOneResult(ok = false, error = "无法在系统相册中创建文件")
                var written = 0L
                val outStream = resolver.openOutputStream(outUri)
                    ?: return DownloadOneResult(ok = false, error = "无法打开相册输出流")

                BufferedInputStream(conn.inputStream, 64 * 1024).use { inp ->
                    outStream.use { out ->
                        val buf = ByteArray(64 * 1024)
                        while (true) {
                            if (isCancelled?.invoke() == true) {
                                try { resolver.delete(outUri, null, null) } catch (_: Exception) {}
                                insertedUri = null
                                return DownloadOneResult(ok = false, cancelled = true, error = "已取消下载")
                            }
                            val n = inp.read(buf)
                            if (n <= 0) break
                            out.write(buf, 0, n)
                            written += n.toLong()
                            onBytesProgress?.invoke(written, expectedTotal)
                        }
                        out.flush()
                    }
                }

                if (written <= 0L) {
                    try { resolver.delete(outUri, null, null) } catch (_: Exception) {}
                    insertedUri = null
                    return DownloadOneResult(ok = false, error = "下载内容为空")
                }

                val doneValues = ContentValues().apply {
                    put(MediaStore.MediaColumns.IS_PENDING, 0)
                }
                resolver.update(outUri, doneValues, null, null)
                insertedUri = null // Committed successfully; do not delete in catch/finally

                return DownloadOneResult(
                    ok = true,
                    savedUri = outUri,
                    savedRelPath = effectiveRel,
                    displayName = fileName,
                    bytesWritten = written,
                )
            } else {
                // Android 8–9 legacy external storage write + MediaScanner scan
                val rootSegment = cleanTarget.substringBefore('/')
                val subPath = cleanTarget.substringAfter('/', "").trim('/')
                val baseDir = when {
                    rootSegment.equals("DCIM", ignoreCase = true) ->
                        Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DCIM)
                    rootSegment.equals("Movies", ignoreCase = true) || isVideo ->
                        Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_MOVIES)
                    else ->
                        Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_PICTURES)
                }
                val targetDir = if (subPath.isNotBlank()) File(baseDir, subPath) else baseDir
                targetDir.mkdirs()

                var destFile = File(targetDir, fileName)
                if (destFile.exists()) {
                    val stem = fileName.substringBeforeLast('.')
                    val suffix = fileName.substringAfterLast('.', finalExt)
                    var idx = 1
                    while (destFile.exists() && idx < 999) {
                        destFile = File(targetDir, "${stem}_$idx.$suffix")
                        idx++
                    }
                }
                val tmp = File(targetDir, ".${destFile.name}.${System.nanoTime()}.tmp")
                legacyTmp = tmp
                var written = 0L
                BufferedInputStream(conn.inputStream, 64 * 1024).use { inp ->
                    FileOutputStream(tmp).use { out ->
                        val buf = ByteArray(64 * 1024)
                        while (true) {
                            if (isCancelled?.invoke() == true) {
                                tmp.delete()
                                legacyTmp = null
                                return DownloadOneResult(ok = false, cancelled = true, error = "已取消下载")
                            }
                            val n = inp.read(buf)
                            if (n <= 0) break
                            out.write(buf, 0, n)
                            written += n.toLong()
                            onBytesProgress?.invoke(written, expectedTotal)
                        }
                        out.flush()
                    }
                }
                if (written <= 0L || !tmp.renameTo(destFile)) {
                    tmp.delete()
                    legacyTmp = null
                    return DownloadOneResult(ok = false, error = "保存到本地文件失败")
                }
                legacyTmp = null
                MediaScannerConnection.scanFile(ctx, arrayOf(destFile.absolutePath), arrayOf(finalMime), null)
                return DownloadOneResult(
                    ok = true,
                    savedUri = Uri.fromFile(destFile),
                    savedRelPath = cleanTarget,
                    displayName = destFile.name,
                    bytesWritten = written,
                )
            }
        } catch (e: Exception) {
            insertedUri?.let { u ->
                try { ctx.contentResolver.delete(u, null, null) } catch (_: Exception) {}
            }
            legacyTmp?.let { f ->
                try { f.delete() } catch (_: Exception) {}
            }
            return DownloadOneResult(
                ok = false,
                error = e.message?.take(80)?.ifBlank { "网络或写入异常" } ?: "下载失败",
            )
        } finally {
            conn.disconnect()
        }
    }
}
