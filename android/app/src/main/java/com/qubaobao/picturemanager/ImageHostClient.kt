package com.qubaobao.picturemanager

import android.content.Context
import android.util.Base64
import android.webkit.MimeTypeMap
import org.json.JSONArray
import org.json.JSONObject
import org.json.JSONTokener
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.IOException
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URI
import java.net.URL
import java.security.MessageDigest
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.TreeMap
import java.util.concurrent.ThreadLocalRandom
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

/**
 * Pure-native Android multi-image-host engine (zero third-party dependencies).
 * Supports streaming multipart uploads, GitHub Contents API, AWS SigV4 (S3/R2/OSS/COS),
 * custom HTTP endpoints, remote deletion, and connectivity testing.
 */
object ImageHostClient {
    private const val CONNECT_TIMEOUT_MS = 15_000
    private const val UPLOAD_READ_TIMEOUT_MS = 90_000
    private const val API_READ_TIMEOUT_MS = 30_000
    private const val TEST_TIMEOUT_MS = 15_000
    private const val STREAM_BUFFER_BYTES = 64 * 1024
    private const val MAX_REPLY_CHARS = 512 * 1024
    private const val GITHUB_MAX_BYTES = 25L * 1024L * 1024L
    private const val USER_AGENT_DEFAULT = "QuBaoBao-Android/1.12"
    private const val USER_AGENT_BROWSER = "Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 QuBaoBao/1.12"
    private const val EMPTY_SHA256_HEX = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

    private val UNRESERVED_BYTES: BooleanArray = BooleanArray(256).apply {
        for (c in 'A'..'Z') this[c.code] = true
        for (c in 'a'..'z') this[c.code] = true
        for (c in '0'..'9') this[c.code] = true
        this['-'.code] = true
        this['_'.code] = true
        this['.'.code] = true
        this['~'.code] = true
    }

    private data class HttpReply(
        val code: Int,
        val body: String,
    )

    private data class S3Target(
        val endpointUri: URI,
        val scheme: String,
        val authority: String,
        val basePath: String,
        val bucket: String,
        val region: String,
        val accessKey: String,
        val secretKey: String,
        val pathStyle: Boolean,
    )

    fun uploadFile(
        profile: ImageHostProfile,
        file: File,
        fileName: String,
        mimeType: String,
        title: String = "",
        libraryId: String = "",
        itemId: String = "",
        isPrivate: Boolean = false,
        expiresDays: Int = 0,
    ): ImageHostUploadResult {
        if (!file.exists() || !file.isFile || file.length() <= 0L) {
            return ImageHostUploadResult(ok = false, error = "待上传文件不存在或为空")
        }
        val safeName = sanitizeUploadFileName(fileName.ifBlank { file.name }, mimeType)
        val safeMime = mimeType.trim().ifBlank { guessMimeType(safeName) }
        val safeTitle = title.trim().ifBlank { safeName }

        return try {
            when (profile.type) {
                ImageHostProviderType.SELF_HOSTED ->
                    ImageHostUploadResult(ok = false, error = "当前服务器图床请使用内置外链通道")
                ImageHostProviderType.LSKY_PRO ->
                    uploadLskyPro(profile, file, safeName, safeMime, safeTitle, libraryId, itemId, isPrivate)
                ImageHostProviderType.SMMS ->
                    uploadSmms(profile, file, safeName, safeMime, safeTitle, libraryId, itemId, isPrivate)
                ImageHostProviderType.IMGBB ->
                    uploadImgBb(profile, file, safeName, safeMime, safeTitle, libraryId, itemId, isPrivate, expiresDays)
                ImageHostProviderType.IMGUR ->
                    uploadImgur(profile, file, safeName, safeMime, safeTitle, libraryId, itemId, isPrivate)
                ImageHostProviderType.CHEVERETO ->
                    uploadChevereto(profile, file, safeName, safeMime, safeTitle, libraryId, itemId, isPrivate)
                ImageHostProviderType.GITHUB ->
                    uploadGitHub(profile, file, safeName, safeMime, safeTitle, libraryId, itemId, isPrivate)
                ImageHostProviderType.S3 ->
                    uploadS3(profile, file, safeName, safeMime, safeTitle, libraryId, itemId, isPrivate)
                ImageHostProviderType.CUSTOM_HTTP ->
                    uploadCustomHttp(profile, file, safeName, safeMime, safeTitle, libraryId, itemId, isPrivate)
            }
        } catch (e: Exception) {
            ImageHostUploadResult(ok = false, error = formatExceptionError(e, "上传失败"))
        }
    }

    fun deleteRemote(
        profile: ImageHostProfile?,
        record: ExternalImageShareRecord,
    ): Pair<Boolean, String> {
        val provider = profile?.type ?: ImageHostProviderType.fromId(record.providerType)
        return try {
            when (provider) {
                ImageHostProviderType.SELF_HOSTED ->
                    Pair(false, "自建图床请在服务器外链页撤销")
                ImageHostProviderType.LSKY_PRO ->
                    deleteLskyPro(profile, record)
                ImageHostProviderType.SMMS ->
                    deleteSmms(record)
                ImageHostProviderType.IMGBB ->
                    Pair(false, "ImgBB 需通过删除链接手动删除")
                ImageHostProviderType.IMGUR ->
                    deleteImgur(profile, record)
                ImageHostProviderType.CHEVERETO ->
                    Pair(false, "Chevereto 需通过删除链接手动删除")
                ImageHostProviderType.GITHUB ->
                    deleteGitHub(profile, record)
                ImageHostProviderType.S3 ->
                    deleteS3(profile, record)
                ImageHostProviderType.CUSTOM_HTTP ->
                    deleteCustomHttp(profile, record)
            }
        } catch (e: Exception) {
            Pair(false, formatExceptionError(e, "远端删除失败"))
        }
    }

    fun testConnection(
        ctx: Context,
        profile: ImageHostProfile,
        fallbackServerUrl: String,
        fallbackToken: String,
    ): ImageHostTestResult {
        // ctx retained in public contract for caller compatibility and future system checks.
        @Suppress("UNUSED_VARIABLE")
        val appCtx = ctx.applicationContext ?: ctx
        return try {
            when (profile.type) {
                ImageHostProviderType.SELF_HOSTED ->
                    testSelfHosted(profile, fallbackServerUrl, fallbackToken)
                ImageHostProviderType.LSKY_PRO ->
                    testLskyPro(profile)
                ImageHostProviderType.SMMS ->
                    testSmms(profile)
                ImageHostProviderType.IMGBB ->
                    testImgBb(profile)
                ImageHostProviderType.IMGUR ->
                    testImgur(profile)
                ImageHostProviderType.CHEVERETO ->
                    testChevereto(profile)
                ImageHostProviderType.GITHUB ->
                    testGitHub(profile)
                ImageHostProviderType.S3 ->
                    testS3(profile)
                ImageHostProviderType.CUSTOM_HTTP ->
                    testCustomHttp(profile)
            }
        } catch (e: Exception) {
            ImageHostTestResult(false, formatExceptionError(e, "连接测试失败"))
        }
    }

    fun extractJsonPath(rawBody: String, dotPath: String): String {
        val body = rawBody.trim()
        val path = dotPath.trim()
        if (body.isEmpty()) return ""
        if (path == "\$raw") {
            return unwrapRawText(body)
        }
        if (path.isEmpty()) return ""

        val root = try {
            JSONTokener(body).nextValue()
        } catch (_: Exception) {
            return ""
        }

        val normalizedPath = path
            .removePrefix("$.")
            .replace(Regex("\\[(\\d+)]"), ".$1")
        val segments = normalizedPath.split('.').map { it.trim() }.filter { it.isNotEmpty() }
        if (segments.isEmpty()) return ""

        var current: Any? = root
        for (seg in segments) {
            current = when (current) {
                is JSONObject -> current.opt(seg)
                is JSONArray -> {
                    val idx = seg.toIntOrNull() ?: return ""
                    if (idx in 0 until current.length()) current.opt(idx) else return ""
                }
                else -> return ""
            }
            if (current == null || current === JSONObject.NULL) return ""
        }

        return when (current) {
            is String -> current.trim()
            is Number, is Boolean -> current.toString()
            else -> ""
        }
    }

    fun resolveSafeFileExt(fileName: String, mimeType: String): String {
        val baseName = fileName.trim().substringAfterLast('/').substringAfterLast('\\')
        val rawExt = if ('.' in baseName) {
            baseName.substringAfterLast('.').lowercase(Locale.US)
        } else {
            ""
        }
        val cleanExt = rawExt.filter { it in 'a'..'z' || it in '0'..'9' }
        if (cleanExt.length in 2..6 &&
            cleanExt.any { it in 'a'..'z' } &&
            cleanExt !in setOf("tmp", "temp", "part", "bin")
        ) {
            return if (cleanExt == "jpeg") "jpg" else cleanExt
        }

        val cleanMime = mimeType.trim().substringBefore(';').lowercase(Locale.US)
        return when (cleanMime) {
            "image/jpeg", "image/jpg" -> "jpg"
            "image/png" -> "png"
            "image/gif" -> "gif"
            "image/webp" -> "webp"
            "image/bmp" -> "bmp"
            "image/avif" -> "avif"
            "image/heic" -> "heic"
            "image/heif" -> "heif"
            "image/svg+xml" -> "svg"
            "image/tiff" -> "tiff"
            "image/x-icon", "image/vnd.microsoft.icon" -> "ico"
            "video/mp4" -> "mp4"
            "video/quicktime" -> "mov"
            "video/webm" -> "webm"
            "video/x-matroska" -> "mkv"
            else -> {
                val mapped = MimeTypeMap.getSingleton().getExtensionFromMimeType(cleanMime)
                    ?.lowercase(Locale.US)
                    ?.filter { it in 'a'..'z' || it in '0'..'9' }
                    .orEmpty()
                if (mapped.isNotEmpty()) mapped else "jpg"
            }
        }
    }

    fun guessMimeType(fileName: String, fallback: String = "image/jpeg"): String {
        val baseName = fileName.trim().substringAfterLast('/').substringAfterLast('\\')
        val ext = if ('.' in baseName) {
            baseName.substringAfterLast('.').lowercase(Locale.US)
        } else {
            ""
        }
        if (ext.isEmpty()) return fallback.ifBlank { "image/jpeg" }
        return when (ext) {
            "jpg", "jpeg", "jpe" -> "image/jpeg"
            "png" -> "image/png"
            "gif" -> "image/gif"
            "webp" -> "image/webp"
            "bmp" -> "image/bmp"
            "avif" -> "image/avif"
            "heic" -> "image/heic"
            "heif" -> "image/heif"
            "svg" -> "image/svg+xml"
            "ico" -> "image/x-icon"
            "tif", "tiff" -> "image/tiff"
            "mp4" -> "video/mp4"
            "mov" -> "video/quicktime"
            "mkv" -> "video/x-matroska"
            "webm" -> "video/webm"
            "avi" -> "video/x-msvideo"
            else -> MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext)
                ?.takeIf { it.isNotBlank() }
                ?: fallback.ifBlank { "image/jpeg" }
        }
    }

    // ==================== Provider Implementations: Upload ====================

    private fun uploadLskyPro(
        profile: ImageHostProfile,
        file: File,
        fileName: String,
        mimeType: String,
        title: String,
        libraryId: String,
        itemId: String,
        isPrivate: Boolean,
    ): ImageHostUploadResult {
        val uploadUrl = normalizeApiEndpoint(profile.endpoint, "/api/v1/upload")
            ?: return ImageHostUploadResult(ok = false, error = "请填写有效的 Lsky Pro 地址")
        val headers = LinkedHashMap<String, String>().apply {
            put("Accept", "application/json")
            put("User-Agent", USER_AGENT_DEFAULT)
            val tok = profile.token.trim()
            if (tok.isNotEmpty()) put("Authorization", "Bearer $tok")
        }
        val fields = mutableListOf<Pair<String, String>>()
        val strategyId = profile.bucketOrRepo.trim()
        if (strategyId.isNotEmpty()) {
            fields.add("strategy_id" to strategyId)
        }

        val reply = postMultipart(uploadUrl, headers, fields, "file", file, fileName, mimeType)
        val json = parseJsonObjectSafe(reply.body)
        if (reply.code !in 200..299 || json == null || !json.optBoolean("status", false)) {
            return ImageHostUploadResult(ok = false, error = extractErrorMessage(reply.code, reply.body, "Lsky Pro 上传失败"))
        }

        val url = extractJsonPath(reply.body, "data.links.url")
            .ifBlank { extractJsonPath(reply.body, "data.url") }
        if (url.isBlank()) {
            return ImageHostUploadResult(ok = false, error = extractErrorMessage(reply.code, reply.body, "Lsky Pro 未返回图片链接"))
        }
        val deleteToken = extractJsonPath(reply.body, "data.key")
        val thumbUrl = extractJsonPath(reply.body, "data.links.thumbnail_url")
        return buildSuccessResult(profile, url, "", deleteToken, thumbUrl, title, libraryId, itemId, isPrivate)
    }

    private fun uploadSmms(
        profile: ImageHostProfile,
        file: File,
        fileName: String,
        mimeType: String,
        title: String,
        libraryId: String,
        itemId: String,
        isPrivate: Boolean,
    ): ImageHostUploadResult {
        val token = profile.token.trim()
        if (token.isEmpty()) {
            return ImageHostUploadResult(ok = false, error = "请填写 SM.MS API Token")
        }
        val uploadUrl = profile.endpoint.trim().ifBlank { "https://smms.app/api/v2/upload" }
        if (!isValidHttpUrl(uploadUrl)) {
            return ImageHostUploadResult(ok = false, error = "SM.MS 接口地址无效")
        }
        val headers = mapOf(
            "Authorization" to token,
            "Accept" to "application/json",
            "User-Agent" to USER_AGENT_BROWSER,
        )

        val reply = postMultipart(uploadUrl, headers, emptyList(), "smfile", file, fileName, mimeType)
        val json = parseJsonObjectSafe(reply.body)
        if (json == null) {
            return ImageHostUploadResult(ok = false, error = extractErrorMessage(reply.code, reply.body, "SM.MS 上传失败"))
        }

        val isRepeated = json.optString("code") == "image_repeated" && json.optString("images").isNotBlank()
        val ok = (reply.code in 200..299 && json.optBoolean("success", false)) || isRepeated
        if (!ok) {
            return ImageHostUploadResult(ok = false, error = extractErrorMessage(reply.code, reply.body, "SM.MS 上传失败"))
        }

        val url = if (isRepeated) {
            json.optString("images").trim()
        } else {
            extractJsonPath(reply.body, "data.url")
        }
        if (url.isBlank()) {
            return ImageHostUploadResult(ok = false, error = "SM.MS 未返回图片链接")
        }
        val deleteUrl = extractJsonPath(reply.body, "data.delete")
        return buildSuccessResult(profile, url, deleteUrl, "", "", title, libraryId, itemId, isPrivate)
    }

    private fun uploadImgBb(
        profile: ImageHostProfile,
        file: File,
        fileName: String,
        mimeType: String,
        title: String,
        libraryId: String,
        itemId: String,
        isPrivate: Boolean,
        expiresDays: Int,
    ): ImageHostUploadResult {
        val apiKey = profile.token.trim()
        if (apiKey.isEmpty()) {
            return ImageHostUploadResult(ok = false, error = "请填写 ImgBB API Key")
        }
        val base = profile.endpoint.trim().ifBlank { "https://api.imgbb.com/1/upload" }
        if (!isValidHttpUrl(base)) {
            return ImageHostUploadResult(ok = false, error = "ImgBB 接口地址无效")
        }
        val sep = if ('?' in base) "&" else "?"
        val urlBuilder = StringBuilder(base).append(sep).append("key=").append(rfc3986Encode(apiKey))
        if (expiresDays > 0) {
            val seconds = (expiresDays.toLong() * 86_400L).coerceIn(60L, 15_552_000L)
            urlBuilder.append("&expiration=").append(seconds)
        }

        val headers = mapOf(
            "Accept" to "application/json",
            "User-Agent" to USER_AGENT_DEFAULT,
        )
        val reply = postMultipart(urlBuilder.toString(), headers, emptyList(), "image", file, fileName, mimeType)
        val json = parseJsonObjectSafe(reply.body)
        if (reply.code !in 200..299 || json == null || !json.optBoolean("success", false)) {
            return ImageHostUploadResult(ok = false, error = extractErrorMessage(reply.code, reply.body, "ImgBB 上传失败"))
        }

        val url = extractJsonPath(reply.body, "data.url")
            .ifBlank { extractJsonPath(reply.body, "data.display_url") }
        if (url.isBlank()) {
            return ImageHostUploadResult(ok = false, error = "ImgBB 未返回图片链接")
        }
        val deleteUrl = extractJsonPath(reply.body, "data.delete_url")
        val thumbUrl = extractJsonPath(reply.body, "data.thumb.url")
            .ifBlank { extractJsonPath(reply.body, "data.medium.url") }
        return buildSuccessResult(profile, url, deleteUrl, "", thumbUrl, title, libraryId, itemId, isPrivate)
    }

    private fun uploadImgur(
        profile: ImageHostProfile,
        file: File,
        fileName: String,
        mimeType: String,
        title: String,
        libraryId: String,
        itemId: String,
        isPrivate: Boolean,
    ): ImageHostUploadResult {
        val authHeader = buildImgurAuthHeader(profile)
            ?: return ImageHostUploadResult(ok = false, error = "请填写 Imgur Token 或 Client-ID")
        val uploadUrl = profile.endpoint.trim().ifBlank { "https://api.imgur.com/3/image" }
        if (!isValidHttpUrl(uploadUrl)) {
            return ImageHostUploadResult(ok = false, error = "Imgur 接口地址无效")
        }
        val headers = mapOf(
            "Authorization" to authHeader,
            "Accept" to "application/json",
            "User-Agent" to USER_AGENT_DEFAULT,
        )
        val reply = postMultipart(uploadUrl, headers, emptyList(), "image", file, fileName, mimeType)
        val json = parseJsonObjectSafe(reply.body)
        if (reply.code !in 200..299 || json == null || !json.optBoolean("success", false)) {
            return ImageHostUploadResult(ok = false, error = extractErrorMessage(reply.code, reply.body, "Imgur 上传失败"))
        }

        val url = extractJsonPath(reply.body, "data.link")
        if (url.isBlank()) {
            return ImageHostUploadResult(ok = false, error = "Imgur 未返回图片链接")
        }
        val deleteHash = extractJsonPath(reply.body, "data.deletehash")
        return buildSuccessResult(profile, url, "", deleteHash, "", title, libraryId, itemId, isPrivate)
    }

    private fun uploadChevereto(
        profile: ImageHostProfile,
        file: File,
        fileName: String,
        mimeType: String,
        title: String,
        libraryId: String,
        itemId: String,
        isPrivate: Boolean,
    ): ImageHostUploadResult {
        val uploadUrl = normalizeApiEndpoint(profile.endpoint, "/api/1/upload")
            ?: return ImageHostUploadResult(ok = false, error = "请填写有效的 Chevereto 地址")
        val apiKey = profile.token.trim()
        if (apiKey.isEmpty()) {
            return ImageHostUploadResult(ok = false, error = "请填写 Chevereto API Key")
        }
        val headers = mapOf(
            "X-API-Key" to apiKey,
            "Accept" to "application/json",
            "User-Agent" to USER_AGENT_DEFAULT,
        )
        val fields = listOf(
            "format" to "json",
            "key" to apiKey,
        )
        val reply = postMultipart(uploadUrl, headers, fields, "source", file, fileName, mimeType)
        if (reply.code !in 200..299) {
            return ImageHostUploadResult(ok = false, error = extractErrorMessage(reply.code, reply.body, "Chevereto 上传失败"))
        }

        val url = extractJsonPath(reply.body, "image.url")
            .ifBlank { extractJsonPath(reply.body, "image.display_url") }
            .ifBlank { extractJsonPath(reply.body, "url") }
            .ifBlank { extractJsonPath(reply.body, "data.url") }
        if (url.isBlank()) {
            return ImageHostUploadResult(ok = false, error = extractErrorMessage(reply.code, reply.body, "Chevereto 未返回图片链接"))
        }
        val deleteUrl = extractJsonPath(reply.body, "image.delete_url")
            .ifBlank { extractJsonPath(reply.body, "delete_url") }
        val thumbUrl = extractJsonPath(reply.body, "image.thumb.url")
            .ifBlank { extractJsonPath(reply.body, "image.medium.url") }
        return buildSuccessResult(profile, url, deleteUrl, "", thumbUrl, title, libraryId, itemId, isPrivate)
    }

    private fun uploadGitHub(
        profile: ImageHostProfile,
        file: File,
        fileName: String,
        mimeType: String,
        title: String,
        libraryId: String,
        itemId: String,
        isPrivate: Boolean,
    ): ImageHostUploadResult {
        val repo = parseGitHubRepo(profile.bucketOrRepo)
            ?: return ImageHostUploadResult(ok = false, error = "请填写 GitHub 仓库（owner/repo）")
        val token = profile.token.trim()
        if (token.isEmpty()) {
            return ImageHostUploadResult(ok = false, error = "请填写 GitHub PAT Token")
        }
        if (file.length() > GITHUB_MAX_BYTES) {
            return ImageHostUploadResult(ok = false, error = "GitHub 单文件不能超过 25 MB")
        }

        val branch = profile.regionOrBranch.trim().ifBlank { "main" }
        val ext = resolveSafeFileExt(fileName, mimeType)
        val objectPath = buildUniqueObjectPath(profile.pathPrefix, ext)
        val encodedPath = encodeObjectPath(objectPath)
        val apiBase = resolveGitHubApiBase(profile.endpoint)
        val putUrl = "$apiBase/repos/$repo/contents/$encodedPath"

        val base64Content = Base64.encodeToString(file.readBytes(), Base64.NO_WRAP)
        val payload = JSONObject()
            .put("message", "Upload ${objectPath.substringAfterLast('/')}")
            .put("content", base64Content)
            .put("branch", branch)
        val bodyBytes = payload.toString().toByteArray(Charsets.UTF_8)

        val headers = mapOf(
            "Authorization" to "Bearer $token",
            "Accept" to "application/vnd.github+json",
            "X-GitHub-Api-Version" to "2022-11-28",
            "Content-Type" to "application/json; charset=utf-8",
            "User-Agent" to USER_AGENT_DEFAULT,
        )
        val reply = executeBodyRequest("PUT", putUrl, headers, bodyBytes, UPLOAD_READ_TIMEOUT_MS)
        if (reply.code !in 200..299) {
            return ImageHostUploadResult(ok = false, error = extractErrorMessage(reply.code, reply.body, "GitHub 上传失败"))
        }

        val sha = extractJsonPath(reply.body, "content.sha")
        val downloadUrl = extractJsonPath(reply.body, "content.download_url")
        val publicUrl = resolveGitHubPublicUrl(profile.customDomain, repo, branch, encodedPath, downloadUrl)
        val deleteToken = if (sha.isNotBlank()) "$objectPath|$sha" else ""
        return buildSuccessResult(profile, publicUrl, "", deleteToken, "", title, libraryId, itemId, isPrivate)
    }

    private fun uploadS3(
        profile: ImageHostProfile,
        file: File,
        fileName: String,
        mimeType: String,
        title: String,
        libraryId: String,
        itemId: String,
        isPrivate: Boolean,
    ): ImageHostUploadResult {
        val target = parseS3Target(profile)
            ?: return ImageHostUploadResult(ok = false, error = "请完整填写 S3 Endpoint、Bucket、AK 和 SK")

        val ext = resolveSafeFileExt(fileName, mimeType)
        val objectKey = buildUniqueObjectPath(profile.pathPrefix, ext)
        val encodedKey = encodeObjectPath(objectKey)
        val (requestUrl, hostHeader, canonicalUri) = buildS3ObjectRequest(target, encodedKey)
        val payloadHash = sha256HexStream(file)
        val (amzDate, dateStamp) = currentAmzTimestamps()
        val canonicalQuery = canonicalizeQuery(target.endpointUri.rawQuery)
        val authHeaders = signAwsSigV4(
            method = "PUT",
            canonicalUri = canonicalUri,
            canonicalQuery = canonicalQuery,
            hostHeader = hostHeader,
            payloadHashHex = payloadHash,
            amzDate = amzDate,
            dateStamp = dateStamp,
            target = target,
        )

        val conn = URL(requestUrl).openConnection() as HttpURLConnection
        conn.connectTimeout = CONNECT_TIMEOUT_MS
        conn.readTimeout = UPLOAD_READ_TIMEOUT_MS
        conn.requestMethod = "PUT"
        conn.doOutput = true
        conn.setRequestProperty("Content-Type", mimeType)
        conn.setRequestProperty("User-Agent", USER_AGENT_DEFAULT)
        for ((k, v) in authHeaders) {
            conn.setRequestProperty(k, v)
        }
        conn.setFixedLengthStreamingMode(file.length())

        val reply = try {
            writeStreamWithErrorFallback(conn) { out ->
                streamFile(file, out)
            }
        } finally {
            conn.disconnect()
        }

        if (reply.code !in 200..299) {
            return ImageHostUploadResult(ok = false, error = extractErrorMessage(reply.code, reply.body, "S3 上传失败"))
        }

        val custom = profile.customDomain.trim()
        val publicUrl = if (custom.isNotEmpty()) {
            "${ensureHttpScheme(custom).trimEnd('/')}/$encodedKey"
        } else {
            requestUrl
        }
        return buildSuccessResult(profile, publicUrl, "", objectKey, "", title, libraryId, itemId, isPrivate)
    }

    private fun uploadCustomHttp(
        profile: ImageHostProfile,
        file: File,
        fileName: String,
        mimeType: String,
        title: String,
        libraryId: String,
        itemId: String,
        isPrivate: Boolean,
    ): ImageHostUploadResult {
        val endpoint = profile.endpoint.trim()
        if (!isValidHttpUrl(endpoint)) {
            return ImageHostUploadResult(ok = false, error = "请填写有效的自定义上传 URL")
        }
        val (customHeaders, hdrErr) = parseKeyValueJson(profile.headersJson, "请求头 JSON")
        if (hdrErr != null) {
            return ImageHostUploadResult(ok = false, error = hdrErr)
        }
        val (extraFields, formErr) = parseKeyValueJson(profile.extraFormJson, "附加表单 JSON")
        if (formErr != null) {
            return ImageHostUploadResult(ok = false, error = formErr)
        }

        val headers = LinkedHashMap<String, String>().apply {
            put("Accept", "application/json, text/plain, */*")
            put("User-Agent", USER_AGENT_DEFAULT)
            for ((k, v) in customHeaders) {
                if (!k.equals("Content-Type", ignoreCase = true) &&
                    !k.equals("Content-Length", ignoreCase = true)
                ) {
                    put(k, v)
                }
            }
        }

        val fileField = profile.fileField.trim().ifBlank { "file" }
        val reply = postMultipart(endpoint, headers, extraFields, fileField, file, fileName, mimeType)
        if (reply.code !in 200..299) {
            return ImageHostUploadResult(ok = false, error = extractErrorMessage(reply.code, reply.body, "自定义接口上传失败"))
        }

        val urlPath = profile.urlJsonPath.trim().ifBlank { "data.url" }
        var extractedUrl = extractJsonPath(reply.body, urlPath)
        if (extractedUrl.startsWith("/")) {
            val base = profile.customDomain.trim().takeIf { it.isNotEmpty() }?.let { ensureHttpScheme(it).trimEnd('/') }
                ?: extractOrigin(endpoint)
            if (base.isNotEmpty()) extractedUrl = "$base$extractedUrl"
        }
        if (extractedUrl.isBlank()) {
            return ImageHostUploadResult(ok = false, error = extractErrorMessage(reply.code, reply.body, "未提取到外链（$urlPath）"))
        }

        val deletePath = profile.deleteUrlJsonPath.trim()
        val deleteUrl = if (deletePath.isNotEmpty()) extractJsonPath(reply.body, deletePath) else ""
        return buildSuccessResult(profile, extractedUrl, deleteUrl, "", "", title, libraryId, itemId, isPrivate)
    }

    // ==================== Provider Implementations: Delete ====================

    private fun deleteLskyPro(
        profile: ImageHostProfile?,
        record: ExternalImageShareRecord,
    ): Pair<Boolean, String> {
        val deleteToken = record.deleteToken.trim()
        if (deleteToken.isEmpty()) return Pair(false, "缺少 Lsky 删除凭证")
        val endpoint = profile?.endpoint?.trim().orEmpty()
        val base = resolveApiBasePrefix(endpoint)
            ?: return Pair(false, "缺少 Lsky 图床配置")
        val deleteUrl = "$base/api/v1/images/${rfc3986Encode(deleteToken)}"
        val headers = LinkedHashMap<String, String>().apply {
            put("Accept", "application/json")
            put("User-Agent", USER_AGENT_DEFAULT)
            val tok = profile?.token?.trim().orEmpty()
            if (tok.isNotEmpty()) put("Authorization", "Bearer $tok")
        }
        val reply = executeSimpleRequest("DELETE", deleteUrl, headers, API_READ_TIMEOUT_MS)
        val json = parseJsonObjectSafe(reply.body)
        val ok = reply.code in 200..299 && (json == null || json.optBoolean("status", true))
        return if (ok) Pair(true, "已从 Lsky Pro 删除")
        else Pair(false, extractErrorMessage(reply.code, reply.body, "Lsky Pro 删除失败"))
    }

    private fun deleteSmms(record: ExternalImageShareRecord): Pair<Boolean, String> {
        val deleteUrl = record.deleteUrl.trim()
        if (deleteUrl.isEmpty()) return Pair(false, "缺少 SM.MS 删除链接")
        if (!isValidHttpUrl(deleteUrl)) return Pair(false, "SM.MS 删除链接无效")
        val headers = mapOf(
            "User-Agent" to USER_AGENT_BROWSER,
            "Accept" to "application/json, text/html, */*",
        )
        val reply = executeSimpleRequest("GET", deleteUrl, headers, API_READ_TIMEOUT_MS)
        val json = parseJsonObjectSafe(reply.body)
        val ok = reply.code in 200..299 && (json == null || json.optBoolean("success", true))
        return if (ok) Pair(true, "已从 SM.MS 删除")
        else Pair(false, extractErrorMessage(reply.code, reply.body, "SM.MS 删除失败"))
    }

    private fun deleteImgur(
        profile: ImageHostProfile?,
        record: ExternalImageShareRecord,
    ): Pair<Boolean, String> {
        val deleteHash = record.deleteToken.trim()
        if (deleteHash.isEmpty()) return Pair(false, "缺少 Imgur deletehash")
        val prof = profile ?: return Pair(false, "缺少 Imgur 鉴权配置")
        val authHeader = buildImgurAuthHeader(prof)
            ?: return Pair(false, "缺少 Imgur 鉴权配置")
        val base = prof.endpoint.trim().trimEnd('/').ifBlank { "https://api.imgur.com/3/image" }
        if (!isValidHttpUrl(base)) return Pair(false, "Imgur 接口地址无效")
        val deleteUrl = "$base/${rfc3986Encode(deleteHash)}"
        val headers = mapOf(
            "Authorization" to authHeader,
            "Accept" to "application/json",
            "User-Agent" to USER_AGENT_DEFAULT,
        )
        val reply = executeSimpleRequest("DELETE", deleteUrl, headers, API_READ_TIMEOUT_MS)
        val json = parseJsonObjectSafe(reply.body)
        val ok = reply.code in 200..299 && (json == null || json.optBoolean("success", true))
        return if (ok) Pair(true, "已从 Imgur 删除")
        else Pair(false, extractErrorMessage(reply.code, reply.body, "Imgur 删除失败"))
    }

    private fun deleteGitHub(
        profile: ImageHostProfile?,
        record: ExternalImageShareRecord,
    ): Pair<Boolean, String> {
        val rawToken = record.deleteToken.trim()
        val sep = rawToken.lastIndexOf('|')
        if (sep <= 0 || sep >= rawToken.length - 1) {
            return Pair(false, "缺少 GitHub 文件路径或 SHA")
        }
        val objectPath = rawToken.substring(0, sep).trim('/')
        val sha = rawToken.substring(sep + 1).trim()
        if (objectPath.isEmpty() || sha.isEmpty()) {
            return Pair(false, "缺少 GitHub 删除凭证")
        }
        val prof = profile ?: return Pair(false, "缺少 GitHub 仓库配置")
        val repo = parseGitHubRepo(prof.bucketOrRepo)
            ?: return Pair(false, "GitHub 仓库配置无效")
        val token = prof.token.trim()
        if (token.isEmpty()) return Pair(false, "缺少 GitHub PAT Token")

        val branch = prof.regionOrBranch.trim().ifBlank { "main" }
        val apiBase = resolveGitHubApiBase(prof.endpoint)
        val deleteUrl = "$apiBase/repos/$repo/contents/${encodeObjectPath(objectPath)}"
        val payload = JSONObject()
            .put("message", "Delete ${objectPath.substringAfterLast('/')}")
            .put("sha", sha)
            .put("branch", branch)
        val headers = mapOf(
            "Authorization" to "Bearer $token",
            "Accept" to "application/vnd.github+json",
            "X-GitHub-Api-Version" to "2022-11-28",
            "Content-Type" to "application/json; charset=utf-8",
            "User-Agent" to USER_AGENT_DEFAULT,
        )
        val reply = executeBodyRequest(
            "DELETE",
            deleteUrl,
            headers,
            payload.toString().toByteArray(Charsets.UTF_8),
            API_READ_TIMEOUT_MS,
        )
        return if (reply.code in 200..299) Pair(true, "已从 GitHub 删除")
        else Pair(false, extractErrorMessage(reply.code, reply.body, "GitHub 删除失败"))
    }

    private fun deleteS3(
        profile: ImageHostProfile?,
        record: ExternalImageShareRecord,
    ): Pair<Boolean, String> {
        val objectKey = record.deleteToken.trim().trimStart('/')
        if (objectKey.isEmpty()) return Pair(false, "缺少 S3 对象路径")
        val prof = profile ?: return Pair(false, "缺少 S3 存储配置")
        val target = parseS3Target(prof)
            ?: return Pair(false, "S3 配置不完整")

        val encodedKey = encodeObjectPath(objectKey)
        val (requestUrl, hostHeader, canonicalUri) = buildS3ObjectRequest(target, encodedKey)
        val (amzDate, dateStamp) = currentAmzTimestamps()
        val canonicalQuery = canonicalizeQuery(target.endpointUri.rawQuery)
        val authHeaders = signAwsSigV4(
            method = "DELETE",
            canonicalUri = canonicalUri,
            canonicalQuery = canonicalQuery,
            hostHeader = hostHeader,
            payloadHashHex = EMPTY_SHA256_HEX,
            amzDate = amzDate,
            dateStamp = dateStamp,
            target = target,
        )
        val headers = LinkedHashMap(authHeaders).apply {
            put("User-Agent", USER_AGENT_DEFAULT)
        }
        val reply = executeSimpleRequest("DELETE", requestUrl, headers, API_READ_TIMEOUT_MS)
        return if (reply.code in 200..299) Pair(true, "已从 S3 删除")
        else Pair(false, extractErrorMessage(reply.code, reply.body, "S3 删除失败"))
    }

    private fun deleteCustomHttp(
        profile: ImageHostProfile?,
        record: ExternalImageShareRecord,
    ): Pair<Boolean, String> {
        val deleteUrl = record.deleteUrl.trim()
        if (deleteUrl.isEmpty()) return Pair(false, "该记录无删除链接")
        if (!isValidHttpUrl(deleteUrl)) return Pair(false, "删除链接格式无效")
        val headers = LinkedHashMap<String, String>().apply {
            put("Accept", "application/json, text/plain, */*")
            put("User-Agent", USER_AGENT_DEFAULT)
            if (profile != null) {
                val (customHeaders, _) = parseKeyValueJson(profile.headersJson, "请求头 JSON")
                for ((k, v) in customHeaders) {
                    put(k, v)
                }
            }
        }
        val reply = executeSimpleRequest("DELETE", deleteUrl, headers, API_READ_TIMEOUT_MS)
        return if (reply.code in 200..299) Pair(true, "已请求远端删除")
        else Pair(false, extractErrorMessage(reply.code, reply.body, "远端删除失败"))
    }

    // ==================== Provider Implementations: Test Connection ====================

    private fun testSelfHosted(
        profile: ImageHostProfile,
        fallbackServerUrl: String,
        fallbackToken: String,
    ): ImageHostTestResult {
        val baseUrl = profile.endpoint.trim().trimEnd('/')
            .ifBlank { fallbackServerUrl.trim().trimEnd('/') }
        val tok = profile.token.trim().ifBlank { fallbackToken.trim() }
        if (!isValidHttpUrl(baseUrl)) {
            return ImageHostTestResult(false, "请填写有效的服务器地址")
        }

        val commonHeaders = mapOf(
            "Accept" to "application/json",
            "User-Agent" to USER_AGENT_DEFAULT,
        )
        val health = executeSimpleRequest("GET", "$baseUrl/health", commonHeaders, TEST_TIMEOUT_MS)
        if (health.code !in 200..299) {
            return ImageHostTestResult(false, extractErrorMessage(health.code, health.body, "服务器不可达"))
        }

        val authHeaders = LinkedHashMap(commonHeaders).apply {
            if (tok.isNotEmpty()) put("X-API-Token", tok)
        }
        val shares = executeSimpleRequest("GET", "$baseUrl/api/shares?limit=1", authHeaders, TEST_TIMEOUT_MS)
        return when {
            shares.code in 200..299 -> ImageHostTestResult(true, "服务器连通且图床鉴权正常")
            shares.code == 401 -> ImageHostTestResult(false, "服务器可达，但 API 口令无效（HTTP 401）")
            else -> ImageHostTestResult(false, extractErrorMessage(shares.code, shares.body, "图床接口校验失败"))
        }
    }

    private fun testLskyPro(profile: ImageHostProfile): ImageHostTestResult {
        val base = resolveApiBasePrefix(profile.endpoint)
            ?: return ImageHostTestResult(false, "请填写有效的 Lsky Pro 地址")
        val token = profile.token.trim()
        val headers = LinkedHashMap<String, String>().apply {
            put("Accept", "application/json")
            put("User-Agent", USER_AGENT_DEFAULT)
            if (token.isNotEmpty()) put("Authorization", "Bearer $token")
        }

        if (token.isNotEmpty()) {
            val reply = executeSimpleRequest("GET", "$base/api/v1/profile", headers, TEST_TIMEOUT_MS)
            val json = parseJsonObjectSafe(reply.body)
            return if (reply.code in 200..299 && json != null && json.optBoolean("status", false)) {
                val user = extractJsonPath(reply.body, "data.name").ifBlank { extractJsonPath(reply.body, "data.email") }
                ImageHostTestResult(true, if (user.isNotBlank()) "Lsky Pro 连通正常（$user）" else "Lsky Pro 鉴权与连通正常")
            } else {
                ImageHostTestResult(false, extractErrorMessage(reply.code, reply.body, "Lsky Pro 鉴权失败"))
            }
        }

        val strategies = executeSimpleRequest("GET", "$base/api/v1/strategies", headers, TEST_TIMEOUT_MS)
        if (strategies.code in 200..299) {
            return ImageHostTestResult(true, "Lsky Pro 站点连通正常（游客模式）")
        }
        if (strategies.code == 401 || strategies.code == 403) {
            return ImageHostTestResult(false, "站点可达，但需要填写 Token（HTTP ${strategies.code}）")
        }
        val probe = probeReachable("$base/", headers)
        return if (probe.code in 200..399) {
            ImageHostTestResult(true, "Lsky Pro 站点连通正常（未填 Token）")
        } else {
            ImageHostTestResult(false, extractErrorMessage(probe.code, probe.body, "Lsky Pro 站点不可达"))
        }
    }

    private fun testSmms(profile: ImageHostProfile): ImageHostTestResult {
        val token = profile.token.trim()
        if (token.isEmpty()) {
            return ImageHostTestResult(false, "请填写 SM.MS API Token")
        }
        val endpoint = profile.endpoint.trim().ifBlank { "https://smms.app/api/v2/upload" }
        if (!isValidHttpUrl(endpoint)) {
            return ImageHostTestResult(false, "SM.MS 接口地址无效")
        }
        val profileUrl = if (endpoint.contains("/upload", ignoreCase = true)) {
            endpoint.replace(Regex("/upload/?$", RegexOption.IGNORE_CASE), "/profile")
        } else {
            "https://smms.app/api/v2/profile"
        }
        val headers = mapOf(
            "Authorization" to token,
            "Accept" to "application/json",
            "User-Agent" to USER_AGENT_BROWSER,
        )
        val reply = executeBodyRequest("POST", profileUrl, headers, ByteArray(0), TEST_TIMEOUT_MS)
        val json = parseJsonObjectSafe(reply.body)
        return if (reply.code in 200..299 && json != null && json.optBoolean("success", false)) {
            val user = extractJsonPath(reply.body, "data.username")
            ImageHostTestResult(true, if (user.isNotBlank()) "SM.MS 连通正常（$user）" else "SM.MS 鉴权与连通正常")
        } else {
            ImageHostTestResult(false, extractErrorMessage(reply.code, reply.body, "SM.MS 鉴权失败"))
        }
    }

    private fun testImgBb(profile: ImageHostProfile): ImageHostTestResult {
        if (profile.token.trim().isEmpty()) {
            return ImageHostTestResult(false, "请填写 ImgBB API Key")
        }
        val base = profile.endpoint.trim().ifBlank { "https://api.imgbb.com/" }
        val origin = extractOrigin(base).ifBlank { "https://api.imgbb.com" }
        val reply = probeReachable("$origin/", mapOf("User-Agent" to USER_AGENT_DEFAULT))
        return if (reply.code in 200..499) {
            ImageHostTestResult(true, "ImgBB 接口连通正常（Key 已填写）")
        } else {
            ImageHostTestResult(false, "ImgBB 站点不可达（HTTP ${reply.code}）")
        }
    }

    private fun testImgur(profile: ImageHostProfile): ImageHostTestResult {
        val authHeader = buildImgurAuthHeader(profile)
            ?: return ImageHostTestResult(false, "请填写 Imgur Token 或 Client-ID")
        val endpoint = profile.endpoint.trim().ifBlank { "https://api.imgur.com/3/image" }
        val origin = extractOrigin(endpoint).ifBlank { "https://api.imgur.com" }
        val headers = mapOf(
            "Authorization" to authHeader,
            "Accept" to "application/json",
            "User-Agent" to USER_AGENT_DEFAULT,
        )
        val reply = executeSimpleRequest("GET", "$origin/3/credits", headers, TEST_TIMEOUT_MS)
        val json = parseJsonObjectSafe(reply.body)
        return if (reply.code in 200..299 && json != null && json.optBoolean("success", false)) {
            val rem = extractJsonPath(reply.body, "data.ClientRemaining")
            ImageHostTestResult(true, if (rem.isNotBlank()) "Imgur 连通正常（剩余配额 $rem）" else "Imgur 鉴权与连通正常")
        } else {
            ImageHostTestResult(false, extractErrorMessage(reply.code, reply.body, "Imgur 鉴权失败"))
        }
    }

    private fun testChevereto(profile: ImageHostProfile): ImageHostTestResult {
        val uploadUrl = normalizeApiEndpoint(profile.endpoint, "/api/1/upload")
            ?: return ImageHostTestResult(false, "请填写有效的 Chevereto 地址")
        if (profile.token.trim().isEmpty()) {
            return ImageHostTestResult(false, "请填写 Chevereto API Key")
        }
        val origin = extractOrigin(uploadUrl)
        val reply = probeReachable("$origin/", mapOf("User-Agent" to USER_AGENT_DEFAULT))
        return if (reply.code in 200..399) {
            ImageHostTestResult(true, "Chevereto 主机连通正常（API Key 已填写）")
        } else {
            ImageHostTestResult(false, "Chevereto 主机不可达（HTTP ${reply.code}）")
        }
    }

    private fun testGitHub(profile: ImageHostProfile): ImageHostTestResult {
        val repo = parseGitHubRepo(profile.bucketOrRepo)
            ?: return ImageHostTestResult(false, "请填写 GitHub 仓库（owner/repo）")
        val token = profile.token.trim()
        if (token.isEmpty()) {
            return ImageHostTestResult(false, "请填写 GitHub PAT Token")
        }
        val apiBase = resolveGitHubApiBase(profile.endpoint)
        val headers = mapOf(
            "Authorization" to "Bearer $token",
            "Accept" to "application/vnd.github+json",
            "X-GitHub-Api-Version" to "2022-11-28",
            "User-Agent" to USER_AGENT_DEFAULT,
        )
        val reply = executeSimpleRequest("GET", "$apiBase/repos/$repo", headers, TEST_TIMEOUT_MS)
        val json = parseJsonObjectSafe(reply.body)
        if (reply.code in 200..299 && json != null) {
            val canPush = json.optJSONObject("permissions")?.optBoolean("push", true) ?: true
            return if (canPush) {
                ImageHostTestResult(true, "GitHub 仓库连通且具备写入权限")
            } else {
                ImageHostTestResult(false, "仓库可达，但当前 Token 无写入权限")
            }
        }
        return when (reply.code) {
            401 -> ImageHostTestResult(false, "GitHub Token 无效或已过期（HTTP 401）")
            404 -> ImageHostTestResult(false, "仓库不存在或无访问权限（HTTP 404）")
            else -> ImageHostTestResult(false, extractErrorMessage(reply.code, reply.body, "GitHub 校验失败"))
        }
    }

    private fun testS3(profile: ImageHostProfile): ImageHostTestResult {
        val target = parseS3Target(profile)
            ?: return ImageHostTestResult(false, "请完整填写 S3 Endpoint、Bucket、AK 和 SK")

        val (requestUrl, hostHeader, canonicalUri) = buildS3BucketHeadRequest(target)
        val (amzDate, dateStamp) = currentAmzTimestamps()
        val canonicalQuery = canonicalizeQuery(target.endpointUri.rawQuery)
        val authHeaders = signAwsSigV4(
            method = "HEAD",
            canonicalUri = canonicalUri,
            canonicalQuery = canonicalQuery,
            hostHeader = hostHeader,
            payloadHashHex = EMPTY_SHA256_HEX,
            amzDate = amzDate,
            dateStamp = dateStamp,
            target = target,
        )
        val headers = LinkedHashMap(authHeaders).apply {
            put("User-Agent", USER_AGENT_DEFAULT)
        }
        val reply = executeSimpleRequest("HEAD", requestUrl, headers, TEST_TIMEOUT_MS)
        return when (reply.code) {
            200 -> ImageHostTestResult(true, "S3 存储桶连通且鉴权成功")
            403 -> ImageHostTestResult(false, "S3 鉴权失败或无权访问存储桶（HTTP 403）")
            404 -> ImageHostTestResult(false, "节点可达，但存储桶 ${target.bucket} 不存在（HTTP 404）")
            301, 307 -> ImageHostTestResult(false, "Region 可能不匹配（HTTP ${reply.code}）")
            else -> ImageHostTestResult(false, extractErrorMessage(reply.code, reply.body, "S3 连接失败"))
        }
    }

    private fun testCustomHttp(profile: ImageHostProfile): ImageHostTestResult {
        val endpoint = profile.endpoint.trim()
        if (!isValidHttpUrl(endpoint)) {
            return ImageHostTestResult(false, "请填写有效的自定义上传 URL")
        }
        val (customHeaders, hdrErr) = parseKeyValueJson(profile.headersJson, "请求头 JSON")
        if (hdrErr != null) return ImageHostTestResult(false, hdrErr)
        val (_, formErr) = parseKeyValueJson(profile.extraFormJson, "附加表单 JSON")
        if (formErr != null) return ImageHostTestResult(false, formErr)

        val headers = LinkedHashMap<String, String>().apply {
            put("User-Agent", USER_AGENT_DEFAULT)
            for ((k, v) in customHeaders) {
                put(k, v)
            }
        }

        val headReply = executeSimpleRequest("HEAD", endpoint, headers, TEST_TIMEOUT_MS)
        if (headReply.code in 200..399) {
            return ImageHostTestResult(true, "配置合法，接口域名可达（HTTP ${headReply.code}）")
        }
        if (headReply.code == 404 || headReply.code == 405 || headReply.code == 501) {
            val optReply = executeSimpleRequest("OPTIONS", endpoint, headers, TEST_TIMEOUT_MS)
            if (optReply.code in 200..399 || optReply.code == 405) {
                return ImageHostTestResult(true, "配置合法，接口域名可达（HTTP ${optReply.code}）")
            }
            val origin = extractOrigin(endpoint)
            if (origin.isNotEmpty()) {
                val rootReply = probeReachable("$origin/", headers)
                if (rootReply.code in 200..499) {
                    return ImageHostTestResult(true, "配置合法，接口域名可达")
                }
            }
        }
        return if (headReply.code in 400..499) {
            ImageHostTestResult(false, "域名可达，但接口返回 HTTP ${headReply.code}")
        } else {
            ImageHostTestResult(false, extractErrorMessage(headReply.code, headReply.body, "接口域名不可达"))
        }
    }

    // ==================== HTTP & Streaming Multipart Helpers ====================

    private fun postMultipart(
        requestUrl: String,
        headers: Map<String, String>,
        textFields: List<Pair<String, String>>,
        fileField: String,
        file: File,
        fileName: String,
        mimeType: String,
    ): HttpReply {
        val boundary = "----QuBaoBaoBoundary${System.currentTimeMillis()}_${randomHex6()}"
        val textPartsBytes = textFields.map { (key, value) ->
            buildString {
                append("--").append(boundary).append("\r\n")
                append("Content-Disposition: form-data; name=\"").append(escapeDisposition(key)).append("\"\r\n")
                append("\r\n")
                append(value).append("\r\n")
            }.toByteArray(Charsets.UTF_8)
        }
        val fileHeaderBytes = buildString {
            append("--").append(boundary).append("\r\n")
            append("Content-Disposition: form-data; name=\"").append(escapeDisposition(fileField)).append("\"; ")
            append("filename=\"").append(escapeDisposition(fileName)).append("\"\r\n")
            append("Content-Type: ").append(mimeType.replace("\r", "").replace("\n", "")).append("\r\n")
            append("\r\n")
        }.toByteArray(Charsets.UTF_8)
        val closingBytes = "\r\n--$boundary--\r\n".toByteArray(Charsets.UTF_8)

        val totalLength = textPartsBytes.sumOf { it.size.toLong() } +
            fileHeaderBytes.size.toLong() +
            file.length() +
            closingBytes.size.toLong()

        val conn = URL(requestUrl).openConnection() as HttpURLConnection
        conn.connectTimeout = CONNECT_TIMEOUT_MS
        conn.readTimeout = UPLOAD_READ_TIMEOUT_MS
        conn.requestMethod = "POST"
        conn.doOutput = true
        for ((k, v) in headers) {
            conn.setRequestProperty(k, v)
        }
        conn.setRequestProperty("Content-Type", "multipart/form-data; boundary=$boundary")
        conn.setFixedLengthStreamingMode(totalLength)

        return try {
            writeStreamWithErrorFallback(conn) { out ->
                for (part in textPartsBytes) {
                    out.write(part)
                }
                out.write(fileHeaderBytes)
                streamFile(file, out)
                out.write(closingBytes)
                out.flush()
            }
        } finally {
            conn.disconnect()
        }
    }

    private fun executeSimpleRequest(
        method: String,
        requestUrl: String,
        headers: Map<String, String>,
        readTimeoutMs: Int,
    ): HttpReply {
        val conn = URL(requestUrl).openConnection() as HttpURLConnection
        conn.connectTimeout = CONNECT_TIMEOUT_MS
        conn.readTimeout = readTimeoutMs
        conn.requestMethod = method
        for ((k, v) in headers) {
            conn.setRequestProperty(k, v)
        }
        return try {
            readHttpReply(conn)
        } finally {
            conn.disconnect()
        }
    }

    private fun executeBodyRequest(
        method: String,
        requestUrl: String,
        headers: Map<String, String>,
        bodyBytes: ByteArray,
        readTimeoutMs: Int,
    ): HttpReply {
        val conn = URL(requestUrl).openConnection() as HttpURLConnection
        conn.connectTimeout = CONNECT_TIMEOUT_MS
        conn.readTimeout = readTimeoutMs
        conn.requestMethod = method
        conn.doOutput = true
        for ((k, v) in headers) {
            conn.setRequestProperty(k, v)
        }
        conn.setFixedLengthStreamingMode(bodyBytes.size)
        return try {
            writeStreamWithErrorFallback(conn) { out ->
                if (bodyBytes.isNotEmpty()) {
                    out.write(bodyBytes)
                }
                out.flush()
            }
        } finally {
            conn.disconnect()
        }
    }

    private fun probeReachable(url: String, headers: Map<String, String>): HttpReply {
        val head = executeSimpleRequest("HEAD", url, headers, TEST_TIMEOUT_MS)
        if (head.code != 405 && head.code != 501) return head
        return executeSimpleRequest("GET", url, headers, TEST_TIMEOUT_MS)
    }

    private inline fun writeStreamWithErrorFallback(
        conn: HttpURLConnection,
        writer: (BufferedOutputStream) -> Unit,
    ): HttpReply {
        var connected = false
        var writeFailure: IOException? = null
        try {
            val rawOut = conn.outputStream
            connected = true
            BufferedOutputStream(rawOut, STREAM_BUFFER_BYTES).use { out ->
                writer(out)
                out.flush()
            }
        } catch (io: IOException) {
            if (!connected) throw io
            writeFailure = io
        }

        return try {
            val reply = readHttpReply(conn)
            if (reply.code <= 0 && writeFailure != null) {
                throw writeFailure
            }
            reply
        } catch (readEx: Exception) {
            throw writeFailure ?: readEx
        }
    }

    private fun streamFile(file: File, out: BufferedOutputStream) {
        val buf = ByteArray(STREAM_BUFFER_BYTES)
        FileInputStream(file).use { fis ->
            while (true) {
                val n = fis.read(buf)
                if (n <= 0) break
                out.write(buf, 0, n)
            }
        }
    }

    private fun readHttpReply(conn: HttpURLConnection): HttpReply {
        val code = conn.responseCode
        val stream = try {
            if (code in 200..299) conn.inputStream else (conn.errorStream ?: conn.inputStream)
        } catch (_: Exception) {
            conn.errorStream
        }
        return HttpReply(code = code, body = readStreamBounded(stream))
    }

    private fun readStreamBounded(stream: InputStream?): String {
        if (stream == null) return ""
        val sb = StringBuilder()
        val buf = CharArray(8192)
        stream.bufferedReader(Charsets.UTF_8).use { reader ->
            while (sb.length < MAX_REPLY_CHARS) {
                val maxRead = minOf(buf.size, MAX_REPLY_CHARS - sb.length)
                val n = reader.read(buf, 0, maxRead)
                if (n <= 0) break
                sb.append(buf, 0, n)
            }
        }
        return sb.toString()
    }

    // ==================== AWS SigV4 & S3 Helpers ====================

    private fun parseS3Target(profile: ImageHostProfile): S3Target? {
        val rawEndpoint = profile.endpoint.trim().trimEnd('/')
        val bucket = profile.bucketOrRepo.trim().trim('/')
        val accessKey = profile.accessKey.trim()
        val secretKey = profile.token.trim()
        if (!isValidHttpUrl(rawEndpoint) || bucket.isEmpty() || accessKey.isEmpty() || secretKey.isEmpty()) {
            return null
        }
        val uri = try {
            URI(rawEndpoint)
        } catch (_: Exception) {
            return null
        }
        val scheme = uri.scheme?.lowercase(Locale.US).orEmpty()
        val hostOnly = uri.host?.lowercase(Locale.US).orEmpty()
        if (scheme.isEmpty() || hostOnly.isEmpty()) return null
        val isDefaultPort = (scheme == "http" && uri.port == 80) || (scheme == "https" && uri.port == 443)
        val authority = if (uri.port > 0 && !isDefaultPort) "$hostOnly:${uri.port}" else hostOnly

        return S3Target(
            endpointUri = uri,
            scheme = scheme,
            authority = authority,
            basePath = uri.path.orEmpty().trimEnd('/'),
            bucket = bucket,
            region = profile.regionOrBranch.trim().ifBlank { "auto" },
            accessKey = accessKey,
            secretKey = secretKey,
            pathStyle = profile.pathStyle,
        )
    }

    private fun resolveS3VirtualHost(target: S3Target): String {
        val bucketLower = target.bucket.lowercase(Locale.US)
        return if (target.authority.startsWith("$bucketLower.")) {
            target.authority
        } else {
            "$bucketLower.${target.authority}"
        }
    }

    private fun buildS3ObjectRequest(target: S3Target, encodedKey: String): Triple<String, String, String> {
        val encodedBase = encodeObjectPath(target.basePath)
        val basePrefix = if (encodedBase.isNotEmpty()) "/$encodedBase" else ""
        return if (target.pathStyle) {
            val uriPath = "$basePrefix/${rfc3986Encode(target.bucket)}/$encodedKey"
            val url = appendQuery("${target.scheme}://${target.authority}$uriPath", target.endpointUri.rawQuery)
            Triple(url, target.authority, uriPath)
        } else {
            val host = resolveS3VirtualHost(target)
            val uriPath = "$basePrefix/$encodedKey"
            val url = appendQuery("${target.scheme}://$host$uriPath", target.endpointUri.rawQuery)
            Triple(url, host, uriPath)
        }
    }

    private fun buildS3BucketHeadRequest(target: S3Target): Triple<String, String, String> {
        val encodedBase = encodeObjectPath(target.basePath)
        val basePrefix = if (encodedBase.isNotEmpty()) "/$encodedBase" else ""
        return if (target.pathStyle) {
            val uriPath = "$basePrefix/${rfc3986Encode(target.bucket)}"
            val url = appendQuery("${target.scheme}://${target.authority}$uriPath", target.endpointUri.rawQuery)
            Triple(url, target.authority, uriPath)
        } else {
            val host = resolveS3VirtualHost(target)
            val uriPath = if (basePrefix.isNotEmpty()) "$basePrefix/" else "/"
            val url = appendQuery("${target.scheme}://$host$uriPath", target.endpointUri.rawQuery)
            Triple(url, host, uriPath)
        }
    }

    private fun signAwsSigV4(
        method: String,
        canonicalUri: String,
        canonicalQuery: String,
        hostHeader: String,
        payloadHashHex: String,
        amzDate: String,
        dateStamp: String,
        target: S3Target,
    ): Map<String, String> {
        val sortedHeaders = TreeMap<String, String>().apply {
            put("host", hostHeader)
            put("x-amz-content-sha256", payloadHashHex)
            put("x-amz-date", amzDate)
        }
        val canonicalHeaders = sortedHeaders.entries.joinToString("") { "${it.key}:${it.value.trim()}\n" }
        val signedHeaders = sortedHeaders.keys.joinToString(";")
        val normalizedUri = if (canonicalUri.isEmpty()) "/" else canonicalUri

        val canonicalRequest = buildString {
            append(method).append('\n')
            append(normalizedUri).append('\n')
            append(canonicalQuery).append('\n')
            append(canonicalHeaders).append('\n')
            append(signedHeaders).append('\n')
            append(payloadHashHex)
        }
        val credentialScope = "$dateStamp/${target.region}/s3/aws4_request"
        val stringToSign = buildString {
            append("AWS4-HMAC-SHA256\n")
            append(amzDate).append('\n')
            append(credentialScope).append('\n')
            append(sha256HexBytes(canonicalRequest.toByteArray(Charsets.UTF_8)))
        }

        val kDate = hmacSha256(("AWS4" + target.secretKey).toByteArray(Charsets.UTF_8), dateStamp)
        val kRegion = hmacSha256(kDate, target.region)
        val kService = hmacSha256(kRegion, "s3")
        val kSigning = hmacSha256(kService, "aws4_request")
        val signature = hmacSha256(kSigning, stringToSign).toHexLower()

        val authorization =
            "AWS4-HMAC-SHA256 Credential=${target.accessKey}/$credentialScope, SignedHeaders=$signedHeaders, Signature=$signature"

        return linkedMapOf(
            "x-amz-content-sha256" to payloadHashHex,
            "x-amz-date" to amzDate,
            "Authorization" to authorization,
        )
    }

    private fun canonicalizeQuery(rawQuery: String?): String {
        val q = rawQuery?.trim().orEmpty()
        if (q.isEmpty()) return ""
        val pairs = q.split('&')
            .filter { it.isNotEmpty() }
            .map { part ->
                val idx = part.indexOf('=')
                if (idx >= 0) {
                    val k = part.substring(0, idx)
                    val v = part.substring(idx + 1)
                    rfc3986Encode(percentDecode(k)) to rfc3986Encode(percentDecode(v))
                } else {
                    rfc3986Encode(percentDecode(part)) to ""
                }
            }
            .sortedWith(compareBy<Pair<String, String>> { it.first }.thenBy { it.second })
        return pairs.joinToString("&") { "${it.first}=${it.second}" }
    }

    private fun currentAmzTimestamps(): Pair<String, String> {
        val now = Date()
        val utc = TimeZone.getTimeZone("UTC")
        val amzFmt = SimpleDateFormat("yyyyMMdd'T'HHmmss'Z'", Locale.US).apply { timeZone = utc }
        val dateFmt = SimpleDateFormat("yyyyMMdd", Locale.US).apply { timeZone = utc }
        return Pair(amzFmt.format(now), dateFmt.format(now))
    }

    private fun sha256HexStream(file: File): String {
        val md = MessageDigest.getInstance("SHA-256")
        val buf = ByteArray(STREAM_BUFFER_BYTES)
        FileInputStream(file).use { fis ->
            while (true) {
                val n = fis.read(buf)
                if (n <= 0) break
                md.update(buf, 0, n)
            }
        }
        return md.digest().toHexLower()
    }

    private fun sha256HexBytes(bytes: ByteArray): String {
        return MessageDigest.getInstance("SHA-256").digest(bytes).toHexLower()
    }

    private fun hmacSha256(key: ByteArray, data: String): ByteArray {
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(key, "HmacSHA256"))
        return mac.doFinal(data.toByteArray(Charsets.UTF_8))
    }

    private fun ByteArray.toHexLower(): String {
        val chars = "0123456789abcdef"
        val out = StringBuilder(size * 2)
        for (b in this) {
            val v = b.toInt() and 0xFF
            out.append(chars[v ushr 4])
            out.append(chars[v and 0x0F])
        }
        return out.toString()
    }

    // ==================== Shared Formatting, Path & Parsing Helpers ====================

    private fun buildSuccessResult(
        profile: ImageHostProfile,
        url: String,
        deleteUrl: String,
        deleteToken: String,
        thumbUrl: String,
        title: String,
        libraryId: String,
        itemId: String,
        isPrivate: Boolean,
    ): ImageHostUploadResult {
        val cleanUrl = url.trim()
        val (markdown, html, bbcode) = ImageHostStorage.formatShareLinks(cleanUrl, title)
        val record = ExternalImageShareRecord(
            id = "ex_${System.currentTimeMillis()}_${randomHex6()}",
            profileId = profile.id,
            profileName = profile.name.ifBlank { profile.type.label },
            providerType = profile.type.id,
            libraryId = libraryId,
            itemId = itemId,
            title = title,
            url = cleanUrl,
            markdown = markdown,
            html = html,
            bbcode = bbcode,
            deleteUrl = deleteUrl.trim(),
            deleteToken = deleteToken.trim(),
            thumbUrl = thumbUrl.trim().ifBlank { cleanUrl },
            isPrivate = isPrivate,
            createdAt = System.currentTimeMillis(),
        )
        return ImageHostUploadResult(
            ok = true,
            url = cleanUrl,
            deleteUrl = record.deleteUrl,
            deleteToken = record.deleteToken,
            markdown = markdown,
            html = html,
            bbcode = bbcode,
            record = record,
        )
    }

    private fun buildImgurAuthHeader(profile: ImageHostProfile): String? {
        val bearer = profile.token.trim()
        if (bearer.isNotEmpty()) return "Bearer $bearer"
        val clientId = profile.accessKey.trim()
        if (clientId.isNotEmpty()) return "Client-ID $clientId"
        return null
    }

    private fun parseGitHubRepo(raw: String): String? {
        val parts = raw.trim().trim('/').split('/').map { it.trim() }.filter { it.isNotEmpty() }
        if (parts.size != 2) return null
        val owner = parts[0]
        val repo = parts[1]
        val valid = Regex("^[A-Za-z0-9._-]+$")
        return if (valid.matches(owner) && valid.matches(repo)) "$owner/$repo" else null
    }

    private fun resolveGitHubApiBase(rawEndpoint: String): String {
        val trimmed = rawEndpoint.trim().trimEnd('/')
        return if (isValidHttpUrl(trimmed)) trimmed else "https://api.github.com"
    }

    private fun resolveGitHubPublicUrl(
        customDomain: String,
        repo: String,
        branch: String,
        encodedPath: String,
        downloadUrl: String,
    ): String {
        val encodedBranch = encodeObjectPath(branch).ifBlank { rfc3986Encode(branch) }
        val custom = customDomain.trim()
        if (custom.isNotEmpty()) {
            val base = ensureHttpScheme(custom)
            val hasTemplate = base.contains("{repo}") || base.contains("{branch}") || base.contains("{path}")
            return if (hasTemplate) {
                base.replace("{repo}", repo)
                    .replace("{branch}", encodedBranch)
                    .replace("{path}", encodedPath)
            } else {
                "${base.trimEnd('/')}/$encodedPath"
            }
        }
        return downloadUrl.ifBlank {
            "https://raw.githubusercontent.com/$repo/$encodedBranch/$encodedPath"
        }
    }

    private fun buildUniqueObjectPath(rawPrefix: String, ext: String): String {
        val now = Date()
        val utc = TimeZone.getTimeZone("UTC")
        val ym = SimpleDateFormat("yyyyMM", Locale.US).apply { timeZone = utc }.format(now)
        val ts = SimpleDateFormat("yyyyMMdd_HHmmss", Locale.US).apply { timeZone = utc }.format(now)
        val fileSlug = "${ts}_${randomHex6()}.$ext"
        val cleanPrefix = rawPrefix.trim()
            .replace('\\', '/')
            .split('/')
            .map { it.trim() }
            .filter { it.isNotEmpty() && it != "." && it != ".." }
            .joinToString("/")
        return if (cleanPrefix.isNotEmpty()) "$cleanPrefix/$ym/$fileSlug" else "$ym/$fileSlug"
    }

    private fun normalizeApiEndpoint(rawEndpoint: String, defaultSuffix: String): String? {
        val trimmed = rawEndpoint.trim().trimEnd('/')
        if (!isValidHttpUrl(trimmed)) return null
        val lower = trimmed.lowercase(Locale.US)
        return when {
            lower.contains("/api/") -> trimmed
            lower.endsWith("/api") -> trimmed + defaultSuffix.removePrefix("/api")
            else -> trimmed + defaultSuffix
        }
    }

    private fun resolveApiBasePrefix(rawEndpoint: String): String? {
        val trimmed = rawEndpoint.trim().trimEnd('/')
        if (!isValidHttpUrl(trimmed)) return null
        val apiIdx = trimmed.indexOf("/api/", ignoreCase = true)
        if (apiIdx > 0) return trimmed.substring(0, apiIdx)
        if (trimmed.endsWith("/api", ignoreCase = true)) {
            return trimmed.dropLast(4).trimEnd('/')
        }
        return trimmed
    }

    private fun extractOrigin(rawUrl: String): String {
        return try {
            val uri = URI(rawUrl.trim())
            val scheme = uri.scheme?.lowercase(Locale.US).orEmpty()
            val authority = uri.authority.orEmpty()
            if (scheme.isNotEmpty() && authority.isNotEmpty()) "$scheme://$authority" else ""
        } catch (_: Exception) {
            ""
        }
    }

    private fun isValidHttpUrl(raw: String): Boolean {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return false
        return try {
            val uri = URI(trimmed)
            val scheme = uri.scheme?.lowercase(Locale.US).orEmpty()
            (scheme == "http" || scheme == "https") && !uri.host.isNullOrBlank()
        } catch (_: Exception) {
            false
        }
    }

    private fun ensureHttpScheme(raw: String): String {
        val trimmed = raw.trim()
        return if (trimmed.startsWith("http://", ignoreCase = true) ||
            trimmed.startsWith("https://", ignoreCase = true)
        ) {
            trimmed
        } else {
            "https://$trimmed"
        }
    }

    private fun appendQuery(url: String, rawQuery: String?): String {
        val q = rawQuery?.trim().orEmpty()
        return if (q.isEmpty()) url else "$url?$q"
    }

    private fun encodeObjectPath(path: String): String {
        return path.trim('/')
            .split('/')
            .filter { it.isNotEmpty() }
            .joinToString("/") { rfc3986Encode(it) }
    }

    private fun rfc3986Encode(value: String): String {
        val bytes = value.toByteArray(Charsets.UTF_8)
        val hex = "0123456789ABCDEF"
        val out = StringBuilder(bytes.size)
        for (b in bytes) {
            val code = b.toInt() and 0xFF
            if (UNRESERVED_BYTES[code]) {
                out.append(code.toChar())
            } else {
                out.append('%')
                out.append(hex[code ushr 4])
                out.append(hex[code and 0x0F])
            }
        }
        return out.toString()
    }

    private fun percentDecode(value: String): String {
        if ('%' !in value && '+' !in value) return value
        val out = ArrayList<Byte>(value.length)
        var i = 0
        while (i < value.length) {
            val ch = value[i]
            if (ch == '%' && i + 2 < value.length) {
                val hi = value[i + 1].digitToIntOrNull(16)
                val lo = value[i + 2].digitToIntOrNull(16)
                if (hi != null && lo != null) {
                    out.add(((hi shl 4) or lo).toByte())
                    i += 3
                    continue
                }
            }
            val seg = if (ch == '+') " " else ch.toString()
            for (b in seg.toByteArray(Charsets.UTF_8)) out.add(b)
            i++
        }
        return String(out.toByteArray(), Charsets.UTF_8)
    }

    private fun parseKeyValueJson(raw: String, label: String): Pair<List<Pair<String, String>>, String?> {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return Pair(emptyList(), null)
        val obj = try {
            JSONObject(trimmed)
        } catch (_: Exception) {
            return Pair(emptyList(), "${label}格式无效")
        }
        val out = mutableListOf<Pair<String, String>>()
        val keys = obj.keys()
        while (keys.hasNext()) {
            val k = keys.next().trim()
            if (k.isEmpty()) continue
            val v = obj.opt(k)?.takeIf { it !== JSONObject.NULL }?.toString().orEmpty()
            out.add(k to v)
        }
        return Pair(out, null)
    }

    private fun parseJsonObjectSafe(raw: String): JSONObject? {
        val trimmed = raw.trim()
        if (!trimmed.startsWith("{")) return null
        return try {
            JSONObject(trimmed)
        } catch (_: Exception) {
            null
        }
    }

    private fun unwrapRawText(raw: String): String {
        val trimmed = raw.trim()
        if (trimmed.startsWith("\"") && trimmed.endsWith("\"")) {
            try {
                val v = JSONTokener(trimmed).nextValue()
                if (v is String) return v.trim()
            } catch (_: Exception) {
                // Fall through to plain-text handling
            }
        }
        return trimmed.lineSequence().firstOrNull()?.trim().orEmpty()
    }

    private fun extractErrorMessage(code: Int, rawBody: String, fallback: String): String {
        val trimmed = rawBody.trim()
        if (trimmed.isNotEmpty()) {
            if (trimmed.startsWith("{")) {
                val msg = extractJsonPath(trimmed, "message")
                    .ifBlank { extractJsonPath(trimmed, "error.message") }
                    .ifBlank { extractJsonPath(trimmed, "error") }
                    .ifBlank { extractJsonPath(trimmed, "data.error") }
                    .ifBlank { extractJsonPath(trimmed, "msg") }
                    .ifBlank { extractJsonPath(trimmed, "status_txt") }
                if (msg.isNotBlank()) return "${msg.take(120)}（HTTP $code）"
            } else if (trimmed.startsWith("<") &&
                !trimmed.startsWith("<!DOCTYPE", ignoreCase = true) &&
                !trimmed.startsWith("<html", ignoreCase = true)
            ) {
                val xmlMsg = Regex("<Message>(.*?)</Message>", RegexOption.DOT_MATCHES_ALL)
                    .find(trimmed)?.groupValues?.getOrNull(1)?.trim().orEmpty()
                val xmlCode = Regex("<Code>(.*?)</Code>", RegexOption.DOT_MATCHES_ALL)
                    .find(trimmed)?.groupValues?.getOrNull(1)?.trim().orEmpty()
                val combined = listOf(xmlCode, xmlMsg).filter { it.isNotEmpty() }.joinToString(": ")
                if (combined.isNotEmpty()) return "${combined.take(120)}（HTTP $code）"
            } else if (!trimmed.startsWith("<!DOCTYPE", ignoreCase = true) &&
                !trimmed.startsWith("<html", ignoreCase = true)
            ) {
                return "${trimmed.replace(Regex("\\s+"), " ").take(120)}（HTTP $code）"
            }
        }
        return if (code > 0) "$fallback（HTTP $code）" else fallback
    }

    private fun formatExceptionError(e: Exception, fallback: String): String {
        val msg = e.message?.replace(Regex("\\s+"), " ")?.trim().orEmpty()
        return if (msg.isNotEmpty()) "$fallback：${msg.take(120)}" else fallback
    }

    private fun sanitizeUploadFileName(fileName: String, mimeType: String): String {
        val leaf = fileName.trim()
            .substringAfterLast('/')
            .substringAfterLast('\\')
            .replace(Regex("[\\r\\n\"\\\\/]"), "_")
            .trim()
        val ext = resolveSafeFileExt(leaf, mimeType)
        return when {
            leaf.isBlank() -> "upload.$ext"
            '.' !in leaf -> "$leaf.$ext"
            else -> leaf
        }
    }

    private fun escapeDisposition(raw: String): String {
        return raw.replace("\r", "").replace("\n", "").replace("\"", "_")
    }

    private fun randomHex6(): String {
        val chars = "0123456789abcdef"
        val rnd = ThreadLocalRandom.current()
        return buildString(6) {
            repeat(6) { append(chars[rnd.nextInt(chars.length)]) }
        }
    }
}
