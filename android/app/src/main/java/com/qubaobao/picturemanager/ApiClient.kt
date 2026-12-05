package com.qubaobao.picturemanager

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.util.LruCache
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.File
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder

data class PictureItem(
    val id: String,
    val isPrivate: Boolean,
    val folder: String,
    val brand: String,
    val model: String,
    val year: String,
    val kit: String,
    val parts: List<String>,
    val color: String,
    val standalone: Boolean,
    val summary: String,
    val width: Int,
    val height: Int,
    val cap: String,
    val thumbUrl: String,
    val previewUrl: String,
    val originalUrl: String = previewUrl,
    val ext: String = "jpg",
    val mime: String = "image/jpeg",
    val mediaKind: String = "image", // image | gif | video
    val sizeBytes: Long = 0L,
    val durationMs: Long = 0L,
    val origName: String = "",
    val tagStatus: String = "done",
) {
    fun displayTitle(): String {
        if (isPrivate) {
            return "[私密] ${folder.ifBlank { "家庭" }} $cap".trim()
        }
        val pieces = listOf(brand, model, kit).filter { it.isNotBlank() && it != "未知" }
        if (pieces.isNotEmpty()) return pieces.joinToString(" · ")
        if (origName.isNotBlank()) return origName
        return folder.ifBlank { "图库文件" }
    }

    fun formatDuration(): String {
        if (durationMs <= 0L) return ""
        val totalSec = (durationMs / 1000L).toInt().coerceAtLeast(1)
        val m = totalSec / 60
        val s = totalSec % 60
        return String.format("%d:%02d", m, s)
    }

    fun formatSize(): String {
        if (sizeBytes <= 0L) return ""
        return when {
            sizeBytes >= 1024L * 1024L -> String.format("%.1fMB", sizeBytes / (1024.0 * 1024.0))
            sizeBytes >= 1024L -> "${sizeBytes / 1024L}KB"
            else -> "${sizeBytes}B"
        }
    }
}

data class SearchResponse(
    val total: Int,
    val latencyMs: Int,
    val triggered: Boolean,
    val suggestedQuery: String,
    val parsedNotes: List<String>,
    val residuals: List<String>,
    val activeFolders: List<String>,
    val items: List<PictureItem>,
)

data class StatsResponse(
    val sampleActive: Int,
    val privateActive: Int,
    val canAccessPrivate: Boolean,
    val folderCount: Int = 0,
    val userId: String = "owner",
    val email: String = "",
    val emailBound: Boolean = false,
    val displayName: String = "",
    val isOwner: Boolean = false,
    val usedBytes: Long = 0L,
    val quotaMaxBytes: Long = 0L,
    val uploadedItems: Int = 0,
)

data class UserProfile(
    val userId: String,
    val email: String,
    val emailBound: Boolean,
    val displayName: String,
    val role: String,
    val isOwner: Boolean,
    val canAccessPrivate: Boolean,
    val totalItems: Int,
    val quotaMaxItems: Int,
    val uploadedItems: Int = 0,
    val pendingTagCount: Int = 0,
    val usedBytes: Long = 0L,
    val quotaMaxBytes: Long = 0L,
)

data class AuthResult(
    val token: String,
    val user: UserProfile,
)

data class FolderItem(
    val name: String,
    val count: Int,
    val hasPrivate: Boolean,
)

data class InviteCodeInfo(
    val code: String,
    val note: String,
    val maxUses: Int,
    val usedCount: Int,
)

data class UploadResult(
    val ok: Boolean,
    val deduplicated: Boolean,
    val assetId: String,
    val error: String = "",
)

object ApiClient {
    private val memCache = object : LruCache<String, Bitmap>(24 * 1024) {
        override fun sizeOf(key: String, value: Bitmap): Int = value.byteCount / 1024
    }

    fun clearMemoryCache() {
        memCache.evictAll()
    }

    private fun openAuthed(fullUrl: String, token: String, connectMs: Int = 8000, readMs: Int = 15000): HttpURLConnection {
        val conn = URL(fullUrl).openConnection() as HttpURLConnection
        conn.connectTimeout = connectMs
        conn.readTimeout = readMs
        conn.requestMethod = "GET"
        if (token.isNotBlank()) {
            conn.setRequestProperty("X-API-Token", token)
        }
        conn.setRequestProperty("Accept", "*/*")
        return conn
    }

    private fun postJson(fullUrl: String, token: String, payload: JSONObject): Pair<Int, JSONObject> {
        val conn = URL(fullUrl).openConnection() as HttpURLConnection
        conn.connectTimeout = 8000
        conn.readTimeout = 20000
        conn.requestMethod = "POST"
        conn.doOutput = true
        conn.setRequestProperty("Content-Type", "application/json; charset=utf-8")
        conn.setRequestProperty("Accept", "application/json")
        if (token.isNotBlank()) {
            conn.setRequestProperty("X-API-Token", token)
        }
        try {
            val bytes = payload.toString().toByteArray(Charsets.UTF_8)
            conn.outputStream.use { it.write(bytes) }
            val code = conn.responseCode
            val stream = if (code in 200..299) conn.inputStream else (conn.errorStream ?: conn.inputStream)
            val text = stream?.bufferedReader(Charsets.UTF_8)?.readText().orEmpty()
            val json = try {
                if (text.isNotBlank()) JSONObject(text) else JSONObject()
            } catch (_: Exception) {
                JSONObject().put("error", text.take(120))
            }
            return Pair(code, json)
        } finally {
            conn.disconnect()
        }
    }

    private fun parseUserProfile(u: JSONObject): UserProfile {
        return UserProfile(
            userId = u.optString("user_id", "owner"),
            email = u.optString("email", ""),
            emailBound = u.optBoolean("email_bound", u.optString("email", "").isNotBlank()),
            displayName = u.optString("display_name", ""),
            role = u.optString("role", "user"),
            isOwner = u.optBoolean("is_owner", false),
            canAccessPrivate = u.optBoolean("can_access_private", true),
            totalItems = u.optInt("total_items", 0),
            quotaMaxItems = u.optInt("quota_max_items", 10000),
            uploadedItems = u.optInt("uploaded_items", 0),
            pendingTagCount = u.optInt("pending_tag_count", 0),
            usedBytes = u.optLong("used_bytes", 0L),
            quotaMaxBytes = u.optLong("quota_max_bytes", 0L),
        )
    }

    fun fetchStats(serverUrl: String, token: String): StatsResponse {
        val conn = openAuthed("$serverUrl/api/stats", token)
        try {
            val code = conn.responseCode
            if (code == 401) throw IllegalStateException("登录已失效或口令不正确（401）")
            if (code != 200) throw IllegalStateException("服务器返回错误码 $code")
            val body = conn.inputStream.bufferedReader(Charsets.UTF_8).readText()
            val j = JSONObject(body)
            return StatsResponse(
                sampleActive = j.optInt("sample_active", 0),
                privateActive = j.optInt("private_active", 0),
                canAccessPrivate = j.optBoolean("can_access_private", true),
                folderCount = j.optInt("folder_count", 0),
                userId = j.optString("user_id", "owner"),
                email = j.optString("email", ""),
                emailBound = j.optBoolean("email_bound", false),
                displayName = j.optString("display_name", ""),
                isOwner = j.optBoolean("is_owner", false),
                usedBytes = j.optLong("used_bytes", 0L),
                quotaMaxBytes = j.optLong("quota_max_bytes", 0L),
                uploadedItems = j.optInt("uploaded_items", 0),
            )
        } finally {
            conn.disconnect()
        }
    }

    fun fetchMe(serverUrl: String, token: String): UserProfile {
        val conn = openAuthed("$serverUrl/api/auth/me", token)
        try {
            val code = conn.responseCode
            if (code == 401) throw IllegalStateException("登录已失效（401）")
            if (code != 200) throw IllegalStateException("获取账号信息失败（HTTP $code）")
            val j = JSONObject(conn.inputStream.bufferedReader(Charsets.UTF_8).readText())
            return parseUserProfile(j)
        } finally {
            conn.disconnect()
        }
    }

    fun loginWithEmail(serverUrl: String, email: String, password: String): AuthResult {
        val payload = JSONObject()
            .put("email", email.trim())
            .put("password", password)
            .put("device_label", "Android")
        val (code, j) = postJson("$serverUrl/api/auth/login", "", payload)
        if (code !in 200..299 || !j.optBoolean("ok", false)) {
            throw IllegalStateException(j.optString("error").ifBlank { "登录失败（HTTP $code）" })
        }
        return AuthResult(
            token = j.optString("token"),
            user = parseUserProfile(j.getJSONObject("user")),
        )
    }

    fun registerWithEmail(
        serverUrl: String,
        email: String,
        password: String,
        inviteCode: String,
        displayName: String = "",
    ): AuthResult {
        val payload = JSONObject()
            .put("email", email.trim())
            .put("password", password)
            .put("invite_code", inviteCode.trim())
            .put("display_name", displayName.trim())
            .put("device_label", "Android")
        val (code, j) = postJson("$serverUrl/api/auth/register", "", payload)
        if (code !in 200..299 || !j.optBoolean("ok", false)) {
            throw IllegalStateException(j.optString("error").ifBlank { "注册失败（HTTP $code）" })
        }
        return AuthResult(
            token = j.optString("token"),
            user = parseUserProfile(j.getJSONObject("user")),
        )
    }

    fun bindEmail(
        serverUrl: String,
        token: String,
        email: String,
        password: String,
        currentPassword: String = "",
        displayName: String = "",
    ): AuthResult {
        val payload = JSONObject()
            .put("email", email.trim())
            .put("password", password)
            .put("current_password", currentPassword)
            .put("display_name", displayName.trim())
        val (code, j) = postJson("$serverUrl/api/auth/bind-email", token, payload)
        if (code !in 200..299 || !j.optBoolean("ok", false)) {
            throw IllegalStateException(j.optString("error").ifBlank { "绑定失败（HTTP $code）" })
        }
        return AuthResult(
            token = j.optString("token"),
            user = parseUserProfile(j.getJSONObject("user")),
        )
    }

    fun logout(serverUrl: String, token: String) {
        try {
            postJson("$serverUrl/api/auth/logout", token, JSONObject())
        } catch (_: Exception) {
        }
    }

    fun createInviteCode(serverUrl: String, token: String, note: String = "", maxUses: Int = 1): InviteCodeInfo {
        val payload = JSONObject()
            .put("note", note.trim())
            .put("max_uses", maxUses.coerceIn(1, 50))
        val (code, j) = postJson("$serverUrl/api/admin/invites", token, payload)
        if (code !in 200..299 || !j.optBoolean("ok", false)) {
            throw IllegalStateException(j.optString("error").ifBlank { "生成邀请码失败（HTTP $code）" })
        }
        val inv = j.getJSONObject("invite")
        return InviteCodeInfo(
            code = inv.optString("code"),
            note = inv.optString("note"),
            maxUses = inv.optInt("max_uses", 1),
            usedCount = inv.optInt("used_count", 0),
        )
    }

    fun checkSyncHashes(serverUrl: String, token: String, hashes: List<String>): Set<String> {
        if (hashes.isEmpty()) return emptySet()
        val arr = JSONArray()
        for (h in hashes) arr.put(h)
        val (code, j) = postJson("$serverUrl/api/sync/check-hashes", token, JSONObject().put("hashes", arr))
        if (code !in 200..299 || !j.optBoolean("ok", false)) {
            throw IllegalStateException(j.optString("error").ifBlank { "查重失败（HTTP $code）" })
        }
        val out = HashSet<String>()
        val ex = j.optJSONArray("existing")
        if (ex != null) {
            for (i in 0 until ex.length()) out.add(ex.optString(i).lowercase())
        }
        return out
    }

    /**
     * Streams a 100% lossless original file (image / GIF / video) directly from Android MediaStore
     * ContentResolver to the server with fixed-length/chunked streaming (zero OOM even on 100MB videos).
     */
    fun uploadOriginalStream(
        ctx: Context,
        serverUrl: String,
        token: String,
        contentUri: Uri,
        sha256: String,
        folder: String,
        filename: String,
        mimeType: String,
        width: Int,
        height: Int,
        durationMs: Long,
        takenAtMs: Long,
        sizeBytes: Long,
    ): UploadResult {
        val conn = URL("$serverUrl/api/sync/upload").openConnection() as HttpURLConnection
        conn.connectTimeout = 12000
        conn.readTimeout = 180000
        conn.requestMethod = "POST"
        conn.doOutput = true
        conn.setRequestProperty("X-API-Token", token)
        conn.setRequestProperty("Content-Type", mimeType.ifBlank { "application/octet-stream" })
        conn.setRequestProperty("X-Mime-Type", mimeType.ifBlank { "application/octet-stream" })
        conn.setRequestProperty("X-File-Sha256", sha256)
        conn.setRequestProperty("X-Folder", URLEncoder.encode(folder, "UTF-8").replace("+", "%20"))
        conn.setRequestProperty("X-Filename", URLEncoder.encode(filename, "UTF-8").replace("+", "%20"))
        if (width > 0) conn.setRequestProperty("X-Width", width.toString())
        if (height > 0) conn.setRequestProperty("X-Height", height.toString())
        if (durationMs > 0L) conn.setRequestProperty("X-Duration-Ms", durationMs.toString())
        if (takenAtMs > 0L) conn.setRequestProperty("X-Taken-At", takenAtMs.toString())

        if (sizeBytes > 0L) {
            conn.setFixedLengthStreamingMode(sizeBytes)
        } else {
            conn.setChunkedStreamingMode(64 * 1024)
        }

        try {
            ctx.contentResolver.openInputStream(contentUri)?.use { inp ->
                conn.outputStream.use { out ->
                    val buf = ByteArray(64 * 1024)
                    while (true) {
                        val n = inp.read(buf)
                        if (n <= 0) break
                        out.write(buf, 0, n)
                    }
                    out.flush()
                }
            } ?: return UploadResult(false, false, "", "无法读取本地文件")

            val code = conn.responseCode
            val stream = if (code in 200..299) conn.inputStream else (conn.errorStream ?: conn.inputStream)
            val text = stream?.bufferedReader(Charsets.UTF_8)?.readText().orEmpty()
            val j = try {
                if (text.isNotBlank()) JSONObject(text) else JSONObject()
            } catch (_: Exception) {
                JSONObject().put("error", text.take(120))
            }
            if (code in 200..299 && j.optBoolean("ok", false)) {
                return UploadResult(
                    ok = true,
                    deduplicated = j.optBoolean("deduplicated", false),
                    assetId = j.optString("id"),
                )
            }
            return UploadResult(
                ok = false,
                deduplicated = false,
                assetId = "",
                error = j.optString("error").ifBlank { "上传失败（HTTP $code）" },
            )
        } finally {
            conn.disconnect()
        }
    }

    fun uploadThumbBytes(serverUrl: String, token: String, assetId: String, jpegBytes: ByteArray): Boolean {
        if (assetId.isBlank() || jpegBytes.size < 64) return false
        val conn = URL("$serverUrl/api/sync/thumb?id=$assetId").openConnection() as HttpURLConnection
        conn.connectTimeout = 8000
        conn.readTimeout = 20000
        conn.requestMethod = "POST"
        conn.doOutput = true
        conn.setRequestProperty("X-API-Token", token)
        conn.setRequestProperty("Content-Type", "image/jpeg")
        conn.setFixedLengthStreamingMode(jpegBytes.size)
        return try {
            conn.outputStream.use { it.write(jpegBytes) }
            conn.responseCode in 200..299
        } catch (_: Exception) {
            false
        } finally {
            conn.disconnect()
        }
    }

    fun fetchFolders(serverUrl: String, token: String, scope: String = "sample"): List<FolderItem> {
        val url = "$serverUrl/api/folders?scope=${URLEncoder.encode(scope, "UTF-8")}"
        val conn = openAuthed(url, token)
        try {
            val code = conn.responseCode
            if (code == 401) throw IllegalStateException("登录已失效（401）")
            if (code != 200) throw IllegalStateException("获取目录失败（HTTP $code）")
            val j = JSONObject(conn.inputStream.bufferedReader(Charsets.UTF_8).readText())
            val arr = j.optJSONArray("folders") ?: return emptyList()
            val out = ArrayList<FolderItem>(arr.length())
            for (i in 0 until arr.length()) {
                val o = arr.getJSONObject(i)
                out.add(
                    FolderItem(
                        name = o.optString("name"),
                        count = o.optInt("count", 0),
                        hasPrivate = o.optBoolean("has_private", false),
                    )
                )
            }
            return out
        } finally {
            conn.disconnect()
        }
    }

    fun search(
        serverUrl: String,
        token: String,
        query: String,
        scope: String,
        limit: Int = 60,
        offset: Int = 0,
        mode: String = "query",
        folders: Collection<String> = emptyList(),
    ): SearchResponse {
        val qEnc = URLEncoder.encode(query, "UTF-8")
        val folderParam = if (folders.isNotEmpty()) {
            "&folders=${URLEncoder.encode(folders.joinToString(","), "UTF-8")}"
        } else {
            ""
        }
        val url = "$serverUrl/api/search?q=$qEnc&scope=$scope&mode=$mode&limit=$limit&offset=$offset$folderParam"
        val conn = openAuthed(url, token)
        try {
            val code = conn.responseCode
            if (code == 401) throw IllegalStateException("登录已失效，请返回主页面重新登录")
            if (code != 200) throw IllegalStateException("搜索失败（HTTP $code）")
            val body = conn.inputStream.bufferedReader(Charsets.UTF_8).readText()
            val j = JSONObject(body)

            val notes = mutableListOf<String>()
            val notesArr = j.optJSONArray("parsed_notes")
            if (notesArr != null) {
                for (i in 0 until notesArr.length()) notes.add(notesArr.optString(i))
            }
            val residuals = mutableListOf<String>()
            val resArr = j.optJSONArray("residuals")
            if (resArr != null) {
                for (i in 0 until resArr.length()) residuals.add(resArr.optString(i))
            }
            val activeFolders = mutableListOf<String>()
            val afArr = j.optJSONArray("active_folders")
            if (afArr != null) {
                for (i in 0 until afArr.length()) activeFolders.add(afArr.optString(i))
            }

            val items = mutableListOf<PictureItem>()
            val arr = j.optJSONArray("items")
            if (arr != null) {
                for (i in 0 until arr.length()) {
                    val o = arr.getJSONObject(i)
                    val parts = mutableListOf<String>()
                    val pa = o.optJSONArray("parts")
                    if (pa != null) {
                        for (k in 0 until pa.length()) parts.add(pa.optString(k))
                    }
                    val prev = o.optString("preview_url")
                    items.add(
                        PictureItem(
                            id = o.optString("id"),
                            isPrivate = o.optBoolean("is_private", false),
                            folder = o.optString("folder"),
                            brand = o.optString("brand"),
                            model = o.optString("model"),
                            year = o.optString("year"),
                            kit = o.optString("kit"),
                            parts = parts,
                            color = o.optString("color"),
                            standalone = o.optBoolean("standalone", false),
                            summary = o.optString("summary"),
                            width = o.optInt("w", 0),
                            height = o.optInt("h", 0),
                            cap = o.optString("cap"),
                            thumbUrl = o.optString("thumb_url"),
                            previewUrl = prev,
                            originalUrl = o.optString("original_url", prev).ifBlank { prev },
                            ext = o.optString("ext", "jpg").ifBlank { "jpg" },
                            mime = o.optString("mime", "image/jpeg").ifBlank { "image/jpeg" },
                            mediaKind = o.optString("media_kind", "image").ifBlank { "image" },
                            sizeBytes = o.optLong("size_bytes", 0L),
                            durationMs = o.optLong("duration_ms", 0L),
                            origName = o.optString("orig_name", ""),
                            tagStatus = o.optString("tag_status", "done"),
                        )
                    )
                }
            }

            return SearchResponse(
                total = j.optInt("total", items.size),
                latencyMs = j.optInt("latency_ms", 0),
                triggered = j.optBoolean("triggered", true),
                suggestedQuery = j.optString("suggested_query", ""),
                parsedNotes = notes,
                residuals = residuals,
                activeFolders = activeFolders,
                items = items,
            )
        } finally {
            conn.disconnect()
        }
    }

    fun getCachedBitmap(cacheKey: String): Bitmap? = memCache.get(cacheKey)

    fun loadBitmap(ctx: Context, serverUrl: String, token: String, relUrl: String, cacheKey: String, diskSubdir: String): Bitmap? {
        memCache.get(cacheKey)?.let { return it }
        val file = ensureDiskFile(ctx, serverUrl, token, relUrl, "$diskSubdir/$cacheKey.jpg") ?: return null
        val bmp = decodeBoundedBitmap(file, maxSidePx = if (diskSubdir == "thumbs") 512 else 2048)
        if (bmp == null) {
            file.delete()
            return null
        }
        memCache.put(cacheKey, bmp)
        return bmp
    }

    fun decodeBoundedBitmap(file: File, maxSidePx: Int = 2048): Bitmap? {
        return try {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(file.absolutePath, bounds)
            val w = bounds.outWidth
            val h = bounds.outHeight
            if (w <= 0 || h <= 0) return null
            var sample = 1
            while (w / sample > maxSidePx || h / sample > maxSidePx) {
                sample *= 2
            }
            val opts = BitmapFactory.Options().apply { inSampleSize = sample }
            BitmapFactory.decodeFile(file.absolutePath, opts)
        } catch (_: Exception) {
            null
        }
    }

    fun ensureDiskFile(ctx: Context, serverUrl: String, token: String, relUrl: String, relCachePath: String): File? {
        val target = File(ctx.cacheDir, relCachePath)
        if (target.exists() && target.length() > 64) return target
        target.parentFile?.mkdirs()

        val conn = openAuthed("$serverUrl$relUrl", token, connectMs = 10000, readMs = 120000)
        try {
            if (conn.responseCode != 200) return null
            val tmp = File(target.parentFile, "${target.name}.${Thread.currentThread().id}.${System.nanoTime()}.tmp")
            BufferedInputStream(conn.inputStream).use { inp ->
                FileOutputStream(tmp).use { out ->
                    inp.copyTo(out, 32 * 1024)
                }
            }
            if (tmp.length() > 64) {
                if (tmp.renameTo(target)) {
                    return target
                }
                tmp.delete()
                if (target.exists() && target.length() > 64) return target
            }
            tmp.delete()
            return null
        } catch (_: Exception) {
            return if (target.exists() && target.length() > 64) target else null
        } finally {
            conn.disconnect()
        }
    }
}
