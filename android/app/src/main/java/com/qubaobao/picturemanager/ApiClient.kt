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
    val mediaKind: String = "image",
    val sizeBytes: Long = 0L,
    val durationMs: Long = 0L,
    val origName: String = "",
    val tagStatus: String = "done",
    val libraryId: String = "",
    val libraryName: String = "",
    val canDelete: Boolean = false,
    val hasPreview: Boolean = false,
    val hotPresent: Boolean = true,
    val coldStatus: String = "hot_only",
    val starred: Boolean = false,
    val sendCount: Int = 0,
    val lastSentAtMs: Long = 0L,
    val takenAtMs: Long = 0L,
    val dhash: String = "",
    val userTags: List<String> = emptyList(),
    val blockedTags: List<String> = emptyList(),
    val aliases: List<String> = emptyList(),
    val ocrText: String = "",
    val tagProfile: String = "",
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

data class AiSearchResponse(
    val ok: Boolean,
    val provider: String,
    val profileName: String,
    val model: String,
    val explanation: String,
    val intentSummary: String,
    val expandedQueries: List<String>,
    val candidateCount: Int,
    val fallbackUsed: Boolean,
    val total: Int,
    val latencyMs: Int,
    val items: List<PictureItem>,
    val error: String = "",
)

data class AiTestResult(
    val ok: Boolean,
    val provider: String,
    val model: String,
    val latencyMs: Int,
    val message: String,
    val error: String = "",
)

data class PublicShareInfo(
    val code: String,
    val libraryId: String,
    val itemId: String,
    val variant: String,
    val ext: String,
    val mime: String,
    val isPrivate: Boolean,
    val title: String,
    val expiresAt: Long,
    val hitCount: Int,
    val lastHitAt: Long,
    val createdAt: Long,
    val path: String,
    val url: String,
    val cnUrl: String,
    val markdown: String,
    val html: String,
    val bbcode: String,
    val cnMarkdown: String,
    val thumbUrl: String,
    val exists: Boolean,
    val reused: Boolean = false,
)

data class PublicSharesResponse(
    val ok: Boolean,
    val publicBaseUrl: String,
    val cnBaseUrl: String,
    val globalCdnConfigured: Boolean,
    val shares: List<PublicShareInfo>,
    val requirePrivateConfirm: Boolean = false,
    val error: String = "",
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
    val enabledLibraryCount: Int = 0,
    val totalLibraryCount: Int = 0,
    val uploadLibraryCount: Int = 0,
    val uploadLibraryId: String = "",
    val uploadLibraryName: String = "",
    val trashCount: Int = 0,
    val trashRetentionDays: Int = 30,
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
    val enabledLibraryCount: Int = 0,
    val totalLibraryCount: Int = 0,
    val uploadLibraryCount: Int = 0,
    val uploadLibraryId: String = "",
    val uploadLibraryName: String = "",
    val trashCount: Int = 0,
    val trashRetentionDays: Int = 30,
    val usedBytes: Long = 0L,
    val quotaMaxBytes: Long = 0L,
)

data class TrashItem(
    val trashId: String,
    val itemId: String,
    val libraryId: String,
    val libraryName: String,
    val origName: String,
    val folder: String,
    val summary: String,
    val mediaKind: String,
    val ext: String,
    val sizeBytes: Long,
    val isLegacy: Boolean,
    val deletedAt: String,
    val expiresAt: String,
    val daysLeft: Int,
    val thumbUrl: String,
    val origUrl: String,
)

data class TrashListResponse(
    val retentionDays: Int,
    val total: Int,
    val totalBytes: Long,
    val items: List<TrashItem>,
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

data class LibraryShareInfo(
    val userId: String,
    val email: String,
    val displayName: String,
    val permission: String,
)

data class LibraryInfo(
    val id: String,
    val name: String,
    val kind: String, // custom | legacy_sample | legacy_private
    val ownerId: String,
    val ownerEmail: String,
    val isOwner: Boolean,
    val permission: String, // owner | write | read
    val enabled: Boolean,
    val isUploadTarget: Boolean,
    val canUpload: Boolean,
    val aiAutoClassify: Boolean,
    val itemCount: Int,
    val usedBytes: Long,
    val shareable: Boolean,
    val deletable: Boolean,
    val shares: List<LibraryShareInfo>,
    val coverUrls: List<String> = emptyList(),
    val tagProfile: String = "universal",
    val autoSuggestEnabled: Boolean = true,
)

data class QuickTagItem(
    val tag: String,
    val groupName: String = "常用",
    val useCount: Int = 0,
)

data class TagEditResult(
    val ok: Boolean,
    val userTags: List<String> = emptyList(),
    val blockedTags: List<String> = emptyList(),
    val parts: List<String> = emptyList(),
    val aliases: List<String> = emptyList(),
    val summary: String = "",
    val error: String = "",
)

data class TransferResult(
    val ok: Boolean,
    val action: String,
    val transferred: Int,
    val skipped: Int,
    val failed: Int,
    val targetNames: List<String>,
    val error: String = "",
)

data class HashCheckResult(
    val libraryIds: List<String>,
    val libraryName: String,
    val existing: Set<String>,
)

data class UploadResult(
    val ok: Boolean,
    val deduplicated: Boolean,
    val assetId: String,
    val libraryIds: List<String> = emptyList(),
    val error: String = "",
    val previewUploadUrl: String = "",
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

    private fun jsonRequest(
        method: String,
        fullUrl: String,
        token: String,
        payload: JSONObject? = null,
        readTimeoutMs: Int = 20000,
    ): Pair<Int, JSONObject> {
        val conn = URL(fullUrl).openConnection() as HttpURLConnection
        conn.connectTimeout = 10000
        conn.readTimeout = readTimeoutMs
        conn.requestMethod = method
        conn.setRequestProperty("Accept", "application/json")
        if (token.isNotBlank()) {
            conn.setRequestProperty("X-API-Token", token)
        }
        try {
            if (payload != null) {
                conn.doOutput = true
                conn.setRequestProperty("Content-Type", "application/json; charset=utf-8")
                val bytes = payload.toString().toByteArray(Charsets.UTF_8)
                conn.outputStream.use { it.write(bytes) }
            }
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

    private fun postJson(
        fullUrl: String,
        token: String,
        payload: JSONObject,
        readTimeoutMs: Int = 20000,
    ): Pair<Int, JSONObject> = jsonRequest("POST", fullUrl, token, payload, readTimeoutMs = readTimeoutMs)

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
            enabledLibraryCount = u.optInt("enabled_library_count", 0),
            totalLibraryCount = u.optInt("total_library_count", 0),
            uploadLibraryCount = u.optInt("upload_library_count", 0),
            uploadLibraryId = u.optString("upload_library_id", ""),
            uploadLibraryName = u.optString("upload_library_name", ""),
            trashCount = u.optInt("trash_count", 0),
            trashRetentionDays = u.optInt("trash_retention_days", 30),
            usedBytes = u.optLong("used_bytes", 0L),
            quotaMaxBytes = u.optLong("quota_max_bytes", 0L),
        )
    }

    private fun parseLibraryList(arr: JSONArray?): List<LibraryInfo> {
        if (arr == null) return emptyList()
        val out = ArrayList<LibraryInfo>(arr.length())
        for (i in 0 until arr.length()) {
            val o = arr.getJSONObject(i)
            val sArr = o.optJSONArray("shares")
            val shares = mutableListOf<LibraryShareInfo>()
            if (sArr != null) {
                for (k in 0 until sArr.length()) {
                    val s = sArr.getJSONObject(k)
                    shares.add(
                        LibraryShareInfo(
                            userId = s.optString("user_id"),
                            email = s.optString("email"),
                            displayName = s.optString("display_name"),
                            permission = s.optString("permission", "read"),
                        )
                    )
                }
            }
            val cArr = o.optJSONArray("cover_urls")
            val covers = mutableListOf<String>()
            if (cArr != null) {
                for (k in 0 until cArr.length()) {
                    val u = cArr.optString(k)
                    if (u.isNotBlank()) covers.add(u)
                }
            }
            out.add(
                LibraryInfo(
                    id = o.optString("id"),
                    name = o.optString("name"),
                    kind = o.optString("kind", "custom"),
                    ownerId = o.optString("owner_id"),
                    ownerEmail = o.optString("owner_email"),
                    isOwner = o.optBoolean("is_owner", false),
                    permission = o.optString("permission", "read"),
                    enabled = o.optBoolean("enabled", false),
                    isUploadTarget = o.optBoolean("is_upload_target", false),
                    canUpload = o.optBoolean("can_upload", o.optBoolean("is_owner", false) || o.optString("permission") == "write"),
                    aiAutoClassify = o.optBoolean("ai_auto_classify", true),
                    itemCount = o.optInt("item_count", 0),
                    usedBytes = o.optLong("used_bytes", 0L),
                    shareable = o.optBoolean("shareable", true),
                    deletable = o.optBoolean("deletable", false),
                    shares = shares,
                    coverUrls = covers,
                    tagProfile = o.optString("tag_profile", if (o.optBoolean("ai_auto_classify", true)) "universal" else "manual_only"),
                    autoSuggestEnabled = o.optBoolean("auto_suggest_enabled", o.optString("kind", "custom") != "legacy_private"),
                )
            )
        }
        return out
    }

    fun fetchLibraries(serverUrl: String, token: String): List<LibraryInfo> {
        val (code, j) = jsonRequest("GET", "$serverUrl/api/libraries", token)
        if (code !in 200..299 || !j.optBoolean("ok", false)) {
            throw IllegalStateException(j.optString("error").ifBlank { "获取仓库列表失败（HTTP $code）" })
        }
        return parseLibraryList(j.optJSONArray("libraries"))
    }

    fun createLibrary(
        serverUrl: String,
        token: String,
        name: String,
        enabled: Boolean = true,
        isUploadTarget: Boolean = false,
        shareable: Boolean = true,
        aiAutoClassify: Boolean = true,
        tagProfile: String? = null,
        autoSuggestEnabled: Boolean? = null,
    ): List<LibraryInfo> {
        val payload = JSONObject()
            .put("name", name.trim())
            .put("enabled", enabled)
            .put("is_upload_target", isUploadTarget)
            .put("shareable", shareable)
            .put("ai_auto_classify", aiAutoClassify)
        if (tagProfile != null) payload.put("tag_profile", tagProfile)
        if (autoSuggestEnabled != null) payload.put("auto_suggest_enabled", autoSuggestEnabled)
        val (code, j) = postJson("$serverUrl/api/libraries", token, payload)
        if (code !in 200..299 || !j.optBoolean("ok", false)) {
            throw IllegalStateException(j.optString("error").ifBlank { "新建仓库失败（HTTP $code）" })
        }
        return parseLibraryList(j.optJSONArray("libraries"))
    }

    fun updateLibrary(
        serverUrl: String,
        token: String,
        libId: String,
        name: String? = null,
        enabled: Boolean? = null,
        isUploadTarget: Boolean? = null,
        shareable: Boolean? = null,
        aiAutoClassify: Boolean? = null,
        tagProfile: String? = null,
        autoSuggestEnabled: Boolean? = null,
    ): List<LibraryInfo> {
        val payload = JSONObject()
        if (name != null) payload.put("name", name.trim())
        if (enabled != null) payload.put("enabled", enabled)
        if (isUploadTarget != null) payload.put("is_upload_target", isUploadTarget)
        if (shareable != null) payload.put("shareable", shareable)
        if (aiAutoClassify != null) payload.put("ai_auto_classify", aiAutoClassify)
        if (tagProfile != null) payload.put("tag_profile", tagProfile)
        if (autoSuggestEnabled != null) payload.put("auto_suggest_enabled", autoSuggestEnabled)
        val (code, j) = jsonRequest("PATCH", "$serverUrl/api/libraries/$libId", token, payload)
        if (code !in 200..299 || !j.optBoolean("ok", false)) {
            throw IllegalStateException(j.optString("error").ifBlank { "更新仓库失败（HTTP $code）" })
        }
        return parseLibraryList(j.optJSONArray("libraries"))
    }

    fun deleteOrLeaveLibrary(serverUrl: String, token: String, libId: String): List<LibraryInfo> {
        val (code, j) = jsonRequest("DELETE", "$serverUrl/api/libraries/$libId", token)
        if (code !in 200..299 || !j.optBoolean("ok", false)) {
            throw IllegalStateException(j.optString("error").ifBlank { "删除仓库失败（HTTP $code）" })
        }
        return parseLibraryList(j.optJSONArray("libraries"))
    }

    fun shareLibrary(serverUrl: String, token: String, libId: String, targetEmail: String, permission: String = "read"): List<LibraryInfo> {
        val payload = JSONObject()
            .put("email", targetEmail.trim())
            .put("permission", permission)
        val (code, j) = postJson("$serverUrl/api/libraries/$libId/shares", token, payload)
        if (code !in 200..299 || !j.optBoolean("ok", false)) {
            throw IllegalStateException(j.optString("error").ifBlank { "分享失败（HTTP $code）" })
        }
        return parseLibraryList(j.optJSONArray("libraries"))
    }

    fun revokeLibraryShare(serverUrl: String, token: String, libId: String, targetUserId: String): List<LibraryInfo> {
        val (code, j) = jsonRequest("DELETE", "$serverUrl/api/libraries/$libId/shares/$targetUserId", token)
        if (code !in 200..299 || !j.optBoolean("ok", false)) {
            throw IllegalStateException(j.optString("error").ifBlank { "取消分享失败（HTTP $code）" })
        }
        return parseLibraryList(j.optJSONArray("libraries"))
    }

    fun deleteSingleItem(serverUrl: String, token: String, libId: String, itemId: String): Boolean {
        val (code, j) = jsonRequest("DELETE", "$serverUrl/api/libraries/$libId/items/$itemId", token)
        if (code !in 200..299 || !j.optBoolean("ok", false)) {
            throw IllegalStateException(j.optString("error").ifBlank { "删除失败（HTTP $code）" })
        }
        return true
    }

    fun deleteItemsBatch(serverUrl: String, token: String, targets: List<Pair<String, String>>): Pair<Int, String> {
        val arr = JSONArray()
        for ((libId, itemId) in targets) {
            arr.put(JSONObject().put("library_id", libId).put("item_id", itemId))
        }
        val (code, j) = postJson("$serverUrl/api/items/delete", token, JSONObject().put("items", arr))
        val deleted = j.optInt("deleted", 0)
        val err = j.optString("error", "")
        if (code !in 200..299 && deleted == 0) {
            throw IllegalStateException(err.ifBlank { "批量删除失败（HTTP $code）" })
        }
        return Pair(deleted, err)
    }

    fun transferItems(
        serverUrl: String,
        token: String,
        action: String,
        targets: List<Pair<String, String>>,
        targetLibraryIds: List<String>,
    ): TransferResult {
        val itemArr = JSONArray()
        for ((libId, itemId) in targets) {
            itemArr.put(JSONObject().put("library_id", libId).put("item_id", itemId))
        }
        val libArr = JSONArray()
        for (id in targetLibraryIds) libArr.put(id)
        val payload = JSONObject()
            .put("action", action)
            .put("items", itemArr)
            .put("target_library_ids", libArr)
        val (code, j) = postJson("$serverUrl/api/items/transfer", token, payload)
        val names = mutableListOf<String>()
        val nArr = j.optJSONArray("target_library_names")
        if (nArr != null) {
            for (i in 0 until nArr.length()) names.add(nArr.optString(i))
        }
        val err = j.optString("error", "")
        val transferred = j.optInt("transferred", 0)
        val skipped = j.optInt("skipped", 0)
        val failed = j.optInt("failed", 0)
        if (code !in 200..299 && transferred == 0) {
            throw IllegalStateException(err.ifBlank { "操作失败（HTTP $code）" })
        }
        return TransferResult(
            ok = j.optBoolean("ok", transferred > 0),
            action = j.optString("action", action),
            transferred = transferred,
            skipped = skipped,
            failed = failed,
            targetNames = names,
            error = err,
        )
    }

    private fun jsonArrayToStringList(arr: JSONArray?): List<String> {
        if (arr == null) return emptyList()
        val out = mutableListOf<String>()
        for (i in 0 until arr.length()) {
            val s = arr.optString(i).trim()
            if (s.isNotEmpty()) out.add(s)
        }
        return out
    }

    private fun stringListToJsonArray(list: List<String>): JSONArray {
        val arr = JSONArray()
        for (s in list) {
            val t = s.trim()
            if (t.isNotEmpty()) arr.put(t)
        }
        return arr
    }

    fun updateItemTags(
        serverUrl: String,
        token: String,
        libraryId: String,
        itemId: String,
        userTags: List<String>? = null,
        blockedTags: List<String>? = null,
        summary: String? = null,
    ): TagEditResult {
        val payload = JSONObject()
        if (userTags != null) payload.put("user_tags", stringListToJsonArray(userTags))
        if (blockedTags != null) payload.put("blocked_tags", stringListToJsonArray(blockedTags))
        if (summary != null) payload.put("summary", summary.trim())
        val (code, j) = jsonRequest("PATCH", "$serverUrl/api/libraries/$libraryId/items/$itemId/tags", token, payload)
        if (code !in 200..299 || !j.optBoolean("ok", false)) {
            return TagEditResult(ok = false, error = j.optString("error").ifBlank { "保存标签失败（HTTP $code）" })
        }
        val itemObj = j.optJSONObject("item")
        return TagEditResult(
            ok = true,
            userTags = jsonArrayToStringList(itemObj?.optJSONArray("user_tags")),
            blockedTags = jsonArrayToStringList(itemObj?.optJSONArray("blocked_tags")),
            parts = jsonArrayToStringList(itemObj?.optJSONArray("parts")),
            aliases = jsonArrayToStringList(itemObj?.optJSONArray("aliases")),
            summary = itemObj?.optString("summary", summary.orEmpty()) ?: summary.orEmpty(),
        )
    }

    fun batchUpdateTags(
        serverUrl: String,
        token: String,
        items: List<Pair<String, String>>,
        addUserTags: List<String> = emptyList(),
        removeUserTags: List<String> = emptyList(),
        addBlockedTags: List<String> = emptyList(),
        removeBlockedTags: List<String> = emptyList(),
    ): Pair<Int, String> {
        val itemArr = JSONArray()
        for ((libId, itemId) in items) {
            itemArr.put(JSONObject().put("library_id", libId).put("id", itemId))
        }
        val payload = JSONObject().put("items", itemArr)
        if (addUserTags.isNotEmpty()) payload.put("add_user_tags", stringListToJsonArray(addUserTags))
        if (removeUserTags.isNotEmpty()) payload.put("remove_user_tags", stringListToJsonArray(removeUserTags))
        if (addBlockedTags.isNotEmpty()) payload.put("add_blocked_tags", stringListToJsonArray(addBlockedTags))
        if (removeBlockedTags.isNotEmpty()) payload.put("remove_blocked_tags", stringListToJsonArray(removeBlockedTags))
        val (code, j) = postJson("$serverUrl/api/items/batch-tags", token, payload)
        val updated = j.optInt("updated", 0)
        val err = j.optString("error", "")
        if (code !in 200..299 && updated == 0) {
            throw IllegalStateException(err.ifBlank { "批量打标失败（HTTP $code）" })
        }
        return Pair(updated, err)
    }

    private fun parseQuickTags(arr: JSONArray?): List<QuickTagItem> {
        if (arr == null) return emptyList()
        val out = mutableListOf<QuickTagItem>()
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            val t = o.optString("tag").trim()
            if (t.isNotEmpty()) {
                out.add(
                    QuickTagItem(
                        tag = t,
                        groupName = o.optString("group_name", "常用"),
                        useCount = o.optInt("use_count", 0),
                    )
                )
            }
        }
        return out
    }

    fun listQuickTags(serverUrl: String, token: String): List<QuickTagItem> {
        val (code, j) = jsonRequest("GET", "$serverUrl/api/quick-tags", token)
        if (code !in 200..299 || !j.optBoolean("ok", false)) return emptyList()
        return parseQuickTags(j.optJSONArray("tags"))
    }

    fun addQuickTag(serverUrl: String, token: String, tag: String, groupName: String = "常用"): List<QuickTagItem>? {
        val payload = JSONObject().put("tag", tag.trim()).put("group_name", groupName)
        val (code, j) = postJson("$serverUrl/api/quick-tags", token, payload)
        if (code !in 200..299 || !j.optBoolean("ok", false)) return null
        return parseQuickTags(j.optJSONArray("tags"))
    }

    fun deleteQuickTag(serverUrl: String, token: String, tag: String): List<QuickTagItem>? {
        val encoded = URLEncoder.encode(tag.trim(), "UTF-8").replace("+", "%20")
        val (code, j) = jsonRequest("DELETE", "$serverUrl/api/quick-tags/$encoded", token)
        if (code !in 200..299 || !j.optBoolean("ok", false)) return null
        return parseQuickTags(j.optJSONArray("tags"))
    }

    fun fetchTrash(serverUrl: String, token: String): TrashListResponse {
        val (code, j) = jsonRequest("GET", "$serverUrl/api/trash", token)
        if (code !in 200..299 || !j.optBoolean("ok", false)) {
            throw IllegalStateException(j.optString("error").ifBlank { "获取回收站失败（HTTP $code）" })
        }
        val out = mutableListOf<TrashItem>()
        val arr = j.optJSONArray("items")
        if (arr != null) {
            for (i in 0 until arr.length()) {
                val o = arr.getJSONObject(i)
                out.add(
                    TrashItem(
                        trashId = o.optString("trash_id"),
                        itemId = o.optString("item_id"),
                        libraryId = o.optString("library_id"),
                        libraryName = o.optString("library_name", "图库"),
                        origName = o.optString("orig_name", ""),
                        folder = o.optString("folder", ""),
                        summary = o.optString("summary", ""),
                        mediaKind = o.optString("media_kind", "image"),
                        ext = o.optString("ext", "jpg"),
                        sizeBytes = o.optLong("size_bytes", 0L),
                        isLegacy = o.optBoolean("is_legacy", false),
                        deletedAt = o.optString("deleted_at", ""),
                        expiresAt = o.optString("expires_at", ""),
                        daysLeft = o.optInt("days_left", 30),
                        thumbUrl = o.optString("thumb_url", ""),
                        origUrl = o.optString("orig_url", ""),
                    )
                )
            }
        }
        return TrashListResponse(
            retentionDays = j.optInt("retention_days", 30),
            total = j.optInt("total", out.size),
            totalBytes = j.optLong("total_bytes", 0L),
            items = out,
        )
    }

    fun restoreTrashItem(serverUrl: String, token: String, trashId: String): String {
        val (code, j) = postJson("$serverUrl/api/trash/$trashId/restore", token, JSONObject())
        if (code !in 200..299 || !j.optBoolean("ok", false)) {
            throw IllegalStateException(j.optString("error").ifBlank { "恢复失败（HTTP $code）" })
        }
        return j.optString("restored_library_name", "原仓库")
    }

    fun restoreAllTrash(serverUrl: String, token: String): Int {
        val (code, j) = postJson("$serverUrl/api/trash/restore-batch", token, JSONObject().put("all", true))
        if (code !in 200..299 || !j.optBoolean("ok", false)) {
            throw IllegalStateException(j.optString("error").ifBlank { "全部恢复失败（HTTP $code）" })
        }
        return j.optInt("restored", 0)
    }

    fun permanentlyDeleteTrashItem(serverUrl: String, token: String, trashId: String): Boolean {
        val (code, j) = jsonRequest("DELETE", "$serverUrl/api/trash/$trashId", token)
        if (code !in 200..299 || !j.optBoolean("ok", false)) {
            throw IllegalStateException(j.optString("error").ifBlank { "彻底删除失败（HTTP $code）" })
        }
        return true
    }

    fun emptyTrash(serverUrl: String, token: String): Int {
        val (code, j) = postJson("$serverUrl/api/trash/empty", token, JSONObject())
        if (code !in 200..299 || !j.optBoolean("ok", false)) {
            throw IllegalStateException(j.optString("error").ifBlank { "清空回收站失败（HTTP $code）" })
        }
        return j.optInt("purged", 0)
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
                enabledLibraryCount = j.optInt("enabled_library_count", 0),
                totalLibraryCount = j.optInt("total_library_count", 0),
                uploadLibraryCount = j.optInt("upload_library_count", 0),
                uploadLibraryId = j.optString("upload_library_id", ""),
                uploadLibraryName = j.optString("upload_library_name", ""),
                trashCount = j.optInt("trash_count", 0),
                trashRetentionDays = j.optInt("trash_retention_days", 30),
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

    fun checkSyncHashes(serverUrl: String, token: String, hashes: List<String>, libraryIds: List<String> = emptyList()): HashCheckResult {
        val arr = JSONArray()
        for (h in hashes) arr.put(h)
        val body = JSONObject().put("hashes", arr)
        if (libraryIds.isNotEmpty()) {
            val lArr = JSONArray()
            for (id in libraryIds) lArr.put(id)
            body.put("library_ids", lArr)
        }
        val (code, j) = postJson("$serverUrl/api/sync/check-hashes", token, body)
        if (code !in 200..299 || !j.optBoolean("ok", false)) {
            throw IllegalStateException(j.optString("error").ifBlank { "查重失败（HTTP $code）" })
        }
        val out = HashSet<String>()
        val ex = j.optJSONArray("existing")
        if (ex != null) {
            for (i in 0 until ex.length()) out.add(ex.optString(i).lowercase())
        }
        val resIds = mutableListOf<String>()
        val idArr = j.optJSONArray("library_ids")
        if (idArr != null) {
            for (i in 0 until idArr.length()) resIds.add(idArr.optString(i))
        } else if (j.optString("library_id").isNotBlank()) {
            resIds.add(j.optString("library_id"))
        }
        return HashCheckResult(
            libraryIds = if (resIds.isNotEmpty()) resIds else libraryIds,
            libraryName = j.optString("library_name", ""),
            existing = out,
        )
    }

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
        libraryIds: List<String> = emptyList(),
        dhash: String = "",
        onBytesWritten: ((Long) -> Unit)? = null,
        isCancelled: (() -> Boolean)? = null,
    ): UploadResult {
        val conn = URL("$serverUrl/api/sync/upload").openConnection() as HttpURLConnection
        conn.connectTimeout = 12000
        conn.readTimeout = 180000
        conn.requestMethod = "POST"
        conn.doOutput = true
        conn.setRequestProperty("X-API-Token", token)
        if (libraryIds.isNotEmpty()) conn.setRequestProperty("X-Library-Ids", libraryIds.joinToString(","))
        conn.setRequestProperty("Content-Type", mimeType.ifBlank { "application/octet-stream" })
        conn.setRequestProperty("X-Mime-Type", mimeType.ifBlank { "application/octet-stream" })
        conn.setRequestProperty("X-File-Sha256", sha256)
        if (dhash.length == 16) conn.setRequestProperty("X-File-Dhash", dhash)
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
                        if (isCancelled?.invoke() == true) {
                            return UploadResult(false, false, "", libraryIds, "已手动取消同步")
                        }
                        val n = inp.read(buf)
                        if (n <= 0) break
                        out.write(buf, 0, n)
                        onBytesWritten?.invoke(n.toLong())
                    }
                    out.flush()
                }
            } ?: return UploadResult(false, false, "", emptyList(), "无法读取本地文件")

            val code = conn.responseCode
            val stream = if (code in 200..299) conn.inputStream else (conn.errorStream ?: conn.inputStream)
            val text = stream?.bufferedReader(Charsets.UTF_8)?.readText().orEmpty()
            val j = try {
                if (text.isNotBlank()) JSONObject(text) else JSONObject()
            } catch (_: Exception) {
                JSONObject().put("error", text.take(120))
            }
            if (code in 200..299 && j.optBoolean("ok", false)) {
                val rIds = mutableListOf<String>()
                val rArr = j.optJSONArray("library_ids")
                if (rArr != null) {
                    for (i in 0 until rArr.length()) rIds.add(rArr.optString(i))
                }
                return UploadResult(
                    ok = true,
                    deduplicated = j.optBoolean("deduplicated", false),
                    assetId = j.optString("id"),
                    libraryIds = if (rIds.isNotEmpty()) rIds else libraryIds,
                    previewUploadUrl = j.optString("preview_upload_url", ""),
                )
            }
            return UploadResult(
                ok = false,
                deduplicated = false,
                assetId = "",
                libraryIds = libraryIds,
                error = j.optString("error").ifBlank { "上传失败（HTTP $code）" },
            )
        } finally {
            conn.disconnect()
        }
    }

    /**
     * Resumable 16 MiB chunked upload for large files (>32 MiB, up to 12 GiB).
     * Supports instant CAS deduplication (0 bytes uploaded if SHA-256 already exists on server),
     * automatic resume across network drops/restarts, per-chunk SHA-256 verification, and 2x retry.
     */
    fun uploadChunkedStream(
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
        libraryIds: List<String> = emptyList(),
        dhash: String = "",
        onBytesWritten: ((Long) -> Unit)? = null,
        isCancelled: (() -> Boolean)? = null,
    ): UploadResult {
        val libArr = JSONArray()
        for (id in libraryIds) libArr.put(id)
        val initPayload = JSONObject()
            .put("library_ids", libArr)
            .put("filename", filename)
            .put("folder", folder)
            .put("mime_type", mimeType.ifBlank { "application/octet-stream" })
            .put("total_bytes", sizeBytes)
            .put("chunk_size", 16 * 1024 * 1024)
            .put("expected_sha256", sha256)
            .put("width", width)
            .put("height", height)
            .put("duration_ms", durationMs)
            .put("taken_at_ms", takenAtMs)
        if (dhash.length == 16) initPayload.put("dhash", dhash)

        val (initCode, initJ) = postJson("$serverUrl/api/sync/chunk/init", token, initPayload)
        if (initCode !in 200..299 || !initJ.optBoolean("ok", false)) {
            return UploadResult(false, false, "", libraryIds, initJ.optString("error").ifBlank { "初始化分片上传失败（HTTP $initCode）" })
        }

        // Instant global CAS dedup -> 0 bytes transferred!
        if (initJ.optBoolean("instant_dedup", false)) {
            val rIds = mutableListOf<String>()
            val rArr = initJ.optJSONArray("library_ids")
            if (rArr != null) {
                for (i in 0 until rArr.length()) rIds.add(rArr.optString(i))
            }
            onBytesWritten?.invoke(sizeBytes)
            return UploadResult(
                ok = true,
                deduplicated = true,
                assetId = initJ.optString("id"),
                libraryIds = if (rIds.isNotEmpty()) rIds else libraryIds,
                previewUploadUrl = initJ.optString("preview_upload_url", ""),
            )
        }

        val sessionId = initJ.optString("session_id")
        val chunkSize = initJ.optInt("chunk_size", 16 * 1024 * 1024).coerceAtLeast(64 * 1024)
        val totalChunks = initJ.optInt("total_chunks", 0)
        if (sessionId.isBlank() || totalChunks <= 0) {
            return UploadResult(false, false, "", libraryIds, "服务器返回无效上传会话")
        }

        val receivedSet = HashSet<Int>()
        val recArr = initJ.optJSONArray("received_chunks")
        if (recArr != null) {
            for (i in 0 until recArr.length()) receivedSet.add(recArr.optInt(i))
        }

        // Stream file sequentially via ParcelFileDescriptor (supports exact seek for 12 GiB files without OOM!)
        val pfd = ctx.contentResolver.openFileDescriptor(contentUri, "r")
            ?: return UploadResult(false, false, "", libraryIds, "无法打开本地大文件")
        try {
            java.io.FileInputStream(pfd.fileDescriptor).use { fis ->
                val ch = fis.channel
                for (chunkIdx in 0 until totalChunks) {
                    if (isCancelled?.invoke() == true) {
                        return UploadResult(false, false, "", libraryIds, "已手动取消同步")
                    }
                    val offset = chunkIdx.toLong() * chunkSize.toLong()
                    val expectedLen = minOf(chunkSize.toLong(), sizeBytes - offset).toInt()
                    if (chunkIdx in receivedSet) {
                        onBytesWritten?.invoke(expectedLen.toLong())
                        continue
                    }

                    // Compute chunk SHA-256 first from file channel (streaming 64KB slices -> 0 large heap array!)
                    val md = java.security.MessageDigest.getInstance("SHA-256")
                    val scratch = ByteArray(64 * 1024)
                    ch.position(offset)
                    var remHash = expectedLen
                    while (remHash > 0) {
                        val toRead = minOf(scratch.size, remHash)
                        val n = fis.read(scratch, 0, toRead)
                        if (n <= 0) break
                        md.update(scratch, 0, n)
                        remHash -= n
                    }
                    if (remHash != 0) {
                        return UploadResult(false, false, "", libraryIds, "读取本地分片 #$chunkIdx 失败")
                    }
                    val chunkSha = md.digest().joinToString("") { "%02x".format(it) }

                    var chunkOk = false
                    var lastErr = "分片 #$chunkIdx 上传失败"
                    for (attempt in 1..3) {
                        if (isCancelled?.invoke() == true) {
                            return UploadResult(false, false, "", libraryIds, "已手动取消同步")
                        }
                        val putConn = URL("$serverUrl/api/sync/chunk/$sessionId/$chunkIdx").openConnection() as HttpURLConnection
                        putConn.connectTimeout = 15000
                        putConn.readTimeout = 180000
                        putConn.requestMethod = "PUT"
                        putConn.doOutput = true
                        putConn.setRequestProperty("X-API-Token", token)
                        putConn.setRequestProperty("Content-Type", "application/octet-stream")
                        putConn.setRequestProperty("X-Chunk-Sha256", chunkSha)
                        putConn.setFixedLengthStreamingMode(expectedLen)
                        var sentThisAttempt = 0L
                        try {
                            ch.position(offset)
                            putConn.outputStream.use { out ->
                                var remSend = expectedLen
                                while (remSend > 0) {
                                    if (isCancelled?.invoke() == true) {
                                        return UploadResult(false, false, "", libraryIds, "已手动取消同步")
                                    }
                                    val toRead = minOf(scratch.size, remSend)
                                    val n = fis.read(scratch, 0, toRead)
                                    if (n <= 0) break
                                    out.write(scratch, 0, n)
                                    remSend -= n
                                    sentThisAttempt += n.toLong()
                                    if (attempt == 1) onBytesWritten?.invoke(n.toLong())
                                }
                                out.flush()
                            }
                            val pCode = putConn.responseCode
                            if (pCode in 200..299) {
                                if (attempt > 1) onBytesWritten?.invoke(expectedLen.toLong() - sentThisAttempt.coerceAtMost(expectedLen.toLong()))
                                chunkOk = true
                                break
                            }
                            val errText = (putConn.errorStream ?: putConn.inputStream)?.bufferedReader(Charsets.UTF_8)?.readText().orEmpty()
                            lastErr = try { JSONObject(errText).optString("error").ifBlank { "HTTP $pCode" } } catch (_: Exception) { "HTTP $pCode" }
                        } catch (e: Exception) {
                            lastErr = e.message ?: "网络波动"
                        } finally {
                            putConn.disconnect()
                        }
                        if (attempt < 3) {
                            try { Thread.sleep(1000L * attempt) } catch (_: Exception) {}
                        }
                    }
                    if (!chunkOk) {
                        return UploadResult(false, false, "", libraryIds, lastErr)
                    }
                }
            }
        } finally {
            try { pfd.close() } catch (_: Exception) {}
        }

        // Complete chunked upload (server hashes & registers in CAS + SQLite)
        val compConn = URL("$serverUrl/api/sync/chunk/$sessionId/complete").openConnection() as HttpURLConnection
        compConn.connectTimeout = 15000
        compConn.readTimeout = 300000 // Allow server time to hash huge multi-GB videos!
        compConn.requestMethod = "POST"
        compConn.doOutput = true
        compConn.setRequestProperty("X-API-Token", token)
        compConn.setRequestProperty("Content-Type", "application/json")
        return try {
            compConn.outputStream.use { it.write("{}".toByteArray(Charsets.UTF_8)) }
            val cCode = compConn.responseCode
            val cText = (if (cCode in 200..299) compConn.inputStream else (compConn.errorStream ?: compConn.inputStream))
                ?.bufferedReader(Charsets.UTF_8)?.readText().orEmpty()
            val cj = try { JSONObject(cText) } catch (_: Exception) { JSONObject() }
            if (cCode in 200..299 && cj.optBoolean("ok", false)) {
                val rIds = mutableListOf<String>()
                val rArr = cj.optJSONArray("library_ids")
                if (rArr != null) {
                    for (i in 0 until rArr.length()) rIds.add(rArr.optString(i))
                }
                UploadResult(
                    ok = true,
                    deduplicated = cj.optBoolean("deduplicated", false),
                    assetId = cj.optString("id"),
                    libraryIds = if (rIds.isNotEmpty()) rIds else libraryIds,
                    previewUploadUrl = cj.optString("preview_upload_url", ""),
                )
            } else {
                UploadResult(false, false, "", libraryIds, cj.optString("error").ifBlank { "合并分片失败（HTTP $cCode）" })
            }
        } finally {
            compConn.disconnect()
        }
    }

    fun uploadPreviewBytes(serverUrl: String, token: String, assetId: String, jpegBytes: ByteArray, libraryIds: List<String> = emptyList()): Boolean {
        if (assetId.isBlank() || jpegBytes.size < 64) return false
        val libQuery = if (libraryIds.isNotEmpty()) "&library_ids=${URLEncoder.encode(libraryIds.joinToString(","), "UTF-8")}" else ""
        val conn = URL("$serverUrl/api/sync/preview?id=$assetId$libQuery").openConnection() as HttpURLConnection
        conn.connectTimeout = 10000
        conn.readTimeout = 30000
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

    fun uploadThumbBytes(serverUrl: String, token: String, assetId: String, jpegBytes: ByteArray, libraryIds: List<String> = emptyList()): Boolean {
        if (assetId.isBlank() || jpegBytes.size < 64) return false
        val libQuery = if (libraryIds.isNotEmpty()) "&library_ids=${URLEncoder.encode(libraryIds.joinToString(","), "UTF-8")}" else ""
        val conn = URL("$serverUrl/api/sync/thumb?id=$assetId$libQuery").openConnection() as HttpURLConnection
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

    fun fetchFolders(serverUrl: String, token: String, scope: String = "sample", libraryId: String = ""): List<FolderItem> {
        val libParam = if (libraryId.isNotBlank()) "&library_id=${URLEncoder.encode(libraryId, "UTF-8")}" else ""
        val url = "$serverUrl/api/folders?scope=${URLEncoder.encode(scope, "UTF-8")}$libParam"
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
        libraryId: String = "",
        sort: String = "",
        filter: String = "",
    ): SearchResponse {
        val qEnc = URLEncoder.encode(query, "UTF-8")
        val folderParam = if (folders.isNotEmpty()) {
            "&folders=${URLEncoder.encode(folders.joinToString(","), "UTF-8")}"
        } else {
            ""
        }
        val libParam = if (libraryId.isNotBlank()) {
            "&library_id=${URLEncoder.encode(libraryId, "UTF-8")}"
        } else {
            ""
        }
        val sortParam = if (sort.isNotBlank()) "&sort=${URLEncoder.encode(sort, "UTF-8")}" else ""
        val filterParam = if (filter.isNotBlank() && filter != "all") "&filter=${URLEncoder.encode(filter, "UTF-8")}" else ""
        val url = "$serverUrl/api/search?q=$qEnc&scope=$scope&mode=$mode&limit=$limit&offset=$offset$folderParam$libParam$sortParam$filterParam"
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

            val items = parsePictureItems(j.optJSONArray("items"))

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

    private fun parsePictureItems(arr: JSONArray?): List<PictureItem> {
        val items = mutableListOf<PictureItem>()
        if (arr == null) return items
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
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
                    libraryId = o.optString("library_id", ""),
                    libraryName = o.optString("library_name", ""),
                    canDelete = o.optBoolean("can_delete", false),
                    hasPreview = o.optBoolean("has_preview", false),
                    hotPresent = o.optBoolean("hot_present", true),
                    coldStatus = o.optString("cold_status", "hot_only"),
                    starred = o.optBoolean("starred", false),
                    sendCount = o.optInt("send_count", 0),
                    lastSentAtMs = o.optLong("last_sent_at_ms", 0L),
                    takenAtMs = o.optLong("taken_at_ms", 0L),
                    dhash = o.optString("dhash", ""),
                    userTags = jsonArrayToStringList(o.optJSONArray("user_tags")),
                    blockedTags = jsonArrayToStringList(o.optJSONArray("blocked_tags")),
                    aliases = jsonArrayToStringList(o.optJSONArray("aliases")),
                    ocrText = o.optString("ocr_text", ""),
                    tagProfile = o.optString("tag_profile", ""),
                )
            )
        }
        return items
    }

    // ==================== AI Deep Search (Scheme 1 Custom API & Scheme 2 Free Gemini Web) ====================

    fun testAiSearchProfile(serverUrl: String, token: String, profile: AiSearchProfile): AiTestResult {
        val payload = JSONObject()
            .put("provider", profile.provider)
            .put("api_url", profile.apiUrl.trim())
            .put("api_key", profile.apiKey.trim())
            .put("model", profile.model.trim())
        val (code, j) = postJson("$serverUrl/api/search/ai/test", token, payload, readTimeoutMs = 30000)
        val ok = code in 200..299 && j.optBoolean("ok", false)
        return AiTestResult(
            ok = ok,
            provider = j.optString("provider", profile.provider),
            model = j.optString("model", profile.model),
            latencyMs = j.optInt("latency_ms", 0),
            message = j.optString("message", if (ok) "连接测试成功" else ""),
            error = j.optString("error", if (ok) "" else "测试失败（HTTP $code）"),
        )
    }

    fun aiSearch(
        serverUrl: String,
        token: String,
        query: String,
        profile: AiSearchProfile,
        scope: String = "sample",
        folders: Collection<String> = emptyList(),
        libraryId: String = "",
        limit: Int = 24,
    ): AiSearchResponse {
        val fArr = JSONArray()
        for (f in folders) {
            val clean = f.trim()
            if (clean.isNotEmpty()) fArr.put(clean)
        }
        val payload = JSONObject()
            .put("query", query.trim())
            .put("provider", profile.provider)
            .put("profile_name", profile.name)
            .put("api_url", profile.apiUrl.trim())
            .put("api_key", profile.apiKey.trim())
            .put("model", profile.model.trim())
            .put("scope", scope)
            .put("folders", fArr)
            .put("library_id", libraryId.trim())
            .put("limit", limit.coerceIn(1, 40))

        val (code, j) = postJson("$serverUrl/api/search/ai", token, payload, readTimeoutMs = 110000)
        if (code == 401) {
            throw IllegalStateException("登录已失效，请返回主页面重新登录")
        }
        if (code !in 200..299 || !j.optBoolean("ok", false)) {
            throw IllegalStateException(j.optString("error").ifBlank { "AI 搜图失败（HTTP $code）" })
        }
        val items = parsePictureItems(j.optJSONArray("items"))
        return AiSearchResponse(
            ok = true,
            provider = j.optString("provider", profile.provider),
            profileName = j.optString("profile_name", profile.name),
            model = j.optString("model", ""),
            explanation = j.optString("explanation", ""),
            intentSummary = j.optString("intent_summary", ""),
            expandedQueries = jsonArrayToStringList(j.optJSONArray("expanded_queries")),
            candidateCount = j.optInt("candidate_count", 0),
            fallbackUsed = j.optBoolean("fallback_used", false),
            total = j.optInt("total", items.size),
            latencyMs = j.optInt("latency_ms", 0),
            items = items,
        )
    }

    // ==================== V3 Stage 3: Star, Silent Send Stats & Reset (S4/S5) ====================

    fun setItemStarred(serverUrl: String, token: String, libraryId: String, itemId: String, starred: Boolean): Pair<Boolean, String> {
        val payload = JSONObject()
            .put("library_id", libraryId)
            .put("id", itemId)
            .put("starred", starred)
        val (code, j) = postJson("$serverUrl/api/items/star", token, payload)
        return if (code in 200..299 && j.optBoolean("ok", false)) {
            Pair(true, "")
        } else {
            Pair(false, j.optString("error").ifBlank { "操作失败（HTTP $code）" })
        }
    }

    fun recordItemsSent(serverUrl: String, token: String, items: List<Pair<String, String>>) {
        if (serverUrl.isBlank() || token.isBlank() || items.isEmpty()) return
        try {
            val arr = JSONArray()
            for ((libId, itemId) in items) {
                if (libId.isNotBlank() && itemId.isNotBlank()) {
                    arr.put(JSONObject().put("library_id", libId).put("id", itemId))
                }
            }
            if (arr.length() == 0) return
            postJson("$serverUrl/api/items/record-send", token, JSONObject().put("items", arr))
        } catch (_: Exception) {
            // Best-effort silent telemetry; never disrupts WeChat sending!
        }
    }

    data class CleanupEligibleResult(
        val eligibleShas: Set<String>,
        val pendingReasons: Map<String, String>,
    )

    fun checkCleanupEligible(
        serverUrl: String,
        token: String,
        sha256s: List<String>,
        requireColdArchived: Boolean,
        includeManual: Boolean,
    ): CleanupEligibleResult {
        if (sha256s.isEmpty()) return CleanupEligibleResult(emptySet(), emptyMap())
        val arr = JSONArray()
        for (s in sha256s) arr.put(s.trim().lowercase())
        val payload = JSONObject()
            .put("sha256s", arr)
            .put("require_cold_archived", requireColdArchived)
            .put("include_manual", includeManual)
        val (code, j) = postJson("$serverUrl/api/sync/cleanup-eligible", token, payload)
        if (code !in 200..299 || !j.optBoolean("ok", false)) {
            throw IllegalStateException(j.optString("error").ifBlank { "清理校验失败（HTTP $code）" })
        }
        val eligible = LinkedHashSet<String>()
        val eArr = j.optJSONArray("eligible")
        if (eArr != null) {
            for (i in 0 until eArr.length()) {
                val sha = eArr.optJSONObject(i)?.optString("sha256").orEmpty().trim().lowercase()
                if (sha.length == 64) eligible.add(sha)
            }
        }
        val pending = LinkedHashMap<String, String>()
        val pArr = j.optJSONArray("pending")
        if (pArr != null) {
            for (i in 0 until pArr.length()) {
                val obj = pArr.optJSONObject(i) ?: continue
                val sha = obj.optString("sha256").trim().lowercase()
                val reason = obj.optString("reason").trim()
                if (sha.length == 64) pending[sha] = reason
            }
        }
        return CleanupEligibleResult(eligible, pending)
    }

    fun resetSendStats(serverUrl: String, token: String, libraryId: String = "", itemId: String = ""): Int {
        val payload = JSONObject()
        if (libraryId.isNotBlank()) payload.put("library_id", libraryId)
        if (itemId.isNotBlank()) payload.put("id", itemId)
        val (code, j) = postJson("$serverUrl/api/items/reset-stats", token, payload)
        if (code !in 200..299 || !j.optBoolean("ok", false)) {
            throw IllegalStateException(j.optString("error").ifBlank { "重置失败（HTTP $code）" })
        }
        return j.optInt("reset_count", 0)
    }

    // ==================== V3 Stage 3.6: Global + CN Public Image Host (图床外链) ====================

    private fun parsePublicShare(o: JSONObject): PublicShareInfo {
        return PublicShareInfo(
            code = o.optString("code"),
            libraryId = o.optString("library_id"),
            itemId = o.optString("item_id"),
            variant = o.optString("variant", "preview"),
            ext = o.optString("ext", "jpg"),
            mime = o.optString("mime", "image/jpeg"),
            isPrivate = o.optBoolean("is_private", false),
            title = o.optString("title", ""),
            expiresAt = o.optLong("expires_at", 0L),
            hitCount = o.optInt("hit_count", 0),
            lastHitAt = o.optLong("last_hit_at", 0L),
            createdAt = o.optLong("created_at", 0L),
            path = o.optString("path", ""),
            url = o.optString("url", ""),
            cnUrl = o.optString("cn_url", ""),
            markdown = o.optString("markdown", ""),
            html = o.optString("html", ""),
            bbcode = o.optString("bbcode", ""),
            cnMarkdown = o.optString("cn_markdown", ""),
            thumbUrl = o.optString("thumb_url", ""),
            exists = o.optBoolean("exists", true),
            reused = o.optBoolean("reused", false),
        )
    }

    fun createPublicShares(
        serverUrl: String,
        token: String,
        items: List<Pair<String, String>>,
        variant: String = "preview",
        expiresDays: Int = 0,
        confirmPrivate: Boolean = false,
    ): PublicSharesResponse {
        val arr = JSONArray()
        for ((libId, itemId) in items) {
            if (libId.isNotBlank() && itemId.isNotBlank()) {
                arr.put(JSONObject().put("library_id", libId).put("item_id", itemId))
            }
        }
        val payload = JSONObject()
            .put("items", arr)
            .put("variant", variant)
            .put("expires_days", expiresDays)
            .put("confirm_private", confirmPrivate)
        val (code, j) = postJson("$serverUrl/api/shares", token, payload)
        if (code !in 200..299 || !j.optBoolean("ok", false)) {
            return PublicSharesResponse(
                ok = false,
                publicBaseUrl = "",
                cnBaseUrl = "",
                globalCdnConfigured = false,
                shares = emptyList(),
                requirePrivateConfirm = j.optBoolean("require_private_confirm", false),
                error = j.optString("error").ifBlank { "生成外链失败（HTTP $code）" },
            )
        }
        val out = mutableListOf<PublicShareInfo>()
        val sArr = j.optJSONArray("shares")
        if (sArr != null) {
            for (i in 0 until sArr.length()) {
                val obj = sArr.optJSONObject(i) ?: continue
                out.add(parsePublicShare(obj))
            }
        }
        return PublicSharesResponse(
            ok = true,
            publicBaseUrl = j.optString("public_base_url", ""),
            cnBaseUrl = j.optString("cn_base_url", ""),
            globalCdnConfigured = j.optBoolean("global_cdn_configured", false),
            shares = out,
        )
    }

    fun listPublicShares(serverUrl: String, token: String, limit: Int = 200): PublicSharesResponse {
        val (code, j) = jsonRequest("GET", "$serverUrl/api/shares?limit=$limit", token)
        if (code !in 200..299 || !j.optBoolean("ok", false)) {
            throw IllegalStateException(j.optString("error").ifBlank { "获取图床外链列表失败（HTTP $code）" })
        }
        val out = mutableListOf<PublicShareInfo>()
        val sArr = j.optJSONArray("shares")
        if (sArr != null) {
            for (i in 0 until sArr.length()) {
                val obj = sArr.optJSONObject(i) ?: continue
                out.add(parsePublicShare(obj))
            }
        }
        return PublicSharesResponse(
            ok = true,
            publicBaseUrl = j.optString("public_base_url", ""),
            cnBaseUrl = j.optString("cn_base_url", ""),
            globalCdnConfigured = j.optBoolean("global_cdn_configured", false),
            shares = out,
        )
    }

    fun revokePublicShare(serverUrl: String, token: String, shareCode: String): Pair<Boolean, String> {
        val (code, j) = jsonRequest("DELETE", "$serverUrl/api/shares/$shareCode", token)
        return if (code in 200..299 && j.optBoolean("ok", false)) {
            Pair(true, "")
        } else {
            Pair(false, j.optString("error").ifBlank { "撤销外链失败（HTTP $code）" })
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
