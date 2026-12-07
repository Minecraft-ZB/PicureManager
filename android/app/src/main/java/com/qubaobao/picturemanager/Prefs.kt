package com.qubaobao.picturemanager

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import java.net.URI

data class AiSearchProfile(
    val id: String,
    val name: String,
    val provider: String, // openai_api | gemini_web
    val apiUrl: String = "",
    val apiKey: String = "",
    val model: String = "",
) {
    fun isCustomApi(): Boolean = provider == Prefs.AI_PROVIDER_OPENAI

    fun shortHost(): String {
        if (!isCustomApi()) return "新加坡免费通道"
        return try {
            val h = URI(apiUrl.trim()).host.orEmpty()
            if (h.isNotBlank()) h else apiUrl.trim().take(28)
        } catch (_: Exception) {
            apiUrl.trim().take(28)
        }
    }

    fun subtitle(): String {
        return if (isCustomApi()) {
            val host = shortHost().ifBlank { "未填地址" }
            val masked = Prefs.maskApiKey(apiKey)
            val m = model.trim()
            if (m.isNotBlank()) "$host · $m · $masked" else "$host · 自动模型 · $masked"
        } else {
            "新加坡内置通道 · 0 费用 · 免密钥"
        }
    }
}

object Prefs {
    private const val NAME = "qubaobao_prefs"
    private const val KEY_SERVER_URL = "server_url"
    private const val KEY_API_TOKEN = "api_token"
    private const val KEY_BUBBLE_Y = "bubble_y"
    private const val KEY_USER_EMAIL = "user_email"
    private const val KEY_USER_DISPLAY_NAME = "user_display_name"
    private const val KEY_USER_IS_OWNER = "user_is_owner"
    private const val KEY_SELECTED_FOLDERS = "selected_folders"
    private const val KEY_SYNC_FOLDERS = "sync_whitelist_folders"
    private const val KEY_AUTO_SYNC_ENABLED = "auto_sync_enabled"
    private const val KEY_WIFI_ONLY_SYNC = "wifi_only_sync"
    private const val KEY_SYNC_IMAGES = "sync_images_enabled"
    private const val KEY_SYNC_GIF = "sync_gif_enabled"
    private const val KEY_SYNC_VIDEO = "sync_video_enabled"
    private const val KEY_SYNC_IMAGE_FORMATS = "sync_image_formats"
    private const val KEY_SYNC_VIDEO_FORMATS = "sync_video_formats"
    private const val KEY_GALLERY_GRID_COLS = "gallery_grid_cols"
    private const val KEY_AUTO_CLEAR_SEARCH_ENABLED = "auto_clear_search_enabled"
    private const val KEY_AUTO_CLEAR_ON_CHAT_SWITCH = "auto_clear_on_chat_switch"
    private const val KEY_AUTO_CLEAR_ON_TIMEOUT = "auto_clear_on_timeout"
    private const val KEY_AUTO_CLEAR_SEARCH_SECONDS = "auto_clear_search_seconds"
    private const val KEY_AUTO_CLEAN_AFTER_TAG = "auto_clean_after_tag_enabled"
    private const val KEY_AUTO_CLEAN_MODE = "auto_clean_mode"
    private const val KEY_AUTO_CLEAN_REQUIRE_CLOUD = "auto_clean_require_cloud_archive"
    private const val KEY_AUTO_CLEAN_INCLUDE_MANUAL = "auto_clean_include_manual"
    private const val KEY_AUTO_CLEAN_USE_SYSTEM_TRASH = "auto_clean_use_system_trash"
    private const val KEY_LAST_AUTO_CLEAN_SUMMARY = "last_auto_clean_summary"
    private const val SYNC_CACHE_PREFS = "qubaobao_sync_cache"
    private const val AUTOCLEAN_LEDGER_PREFS = "qubaobao_autoclean_ledger"
    private const val KEY_PENDING_CLEANUP_JSON = "pending_cleanup_json"
    private const val KEY_HIDDEN_FILES_JSON = "hidden_files_json"
    private const val KEY_AI_SEARCH_PROFILES = "ai_search_profiles_json"
    private const val KEY_ACTIVE_AI_PROFILE_ID = "active_ai_profile_id"
    private const val KEY_LAST_DOWNLOAD_REL_PATH = "last_download_rel_path"
    private const val KEY_CUSTOM_DOWNLOAD_DIRS = "custom_download_dirs"

    const val DEFAULT_DOWNLOAD_REL_PATH = "Pictures/QuBaoBao"

    const val AI_PROVIDER_OPENAI = "openai_api"
    const val AI_PROVIDER_GEMINI_WEB = "gemini_web"
    const val DEFAULT_AI_PROFILE_ID = "builtin_gemini_web"

    const val AUTO_CLEAN_MODE_HIDE = "hide"
    const val AUTO_CLEAN_MODE_DELETE = "delete"
    private val ledgerLock = Any()

    const val DEFAULT_AUTO_CLEAR_SEARCH_SECONDS = 10
    const val MIN_AUTO_CLEAR_SEARCH_SECONDS = 1
    const val MAX_AUTO_CLEAR_SEARCH_SECONDS = 3600

    val ALL_IMAGE_FORMATS: List<String> = listOf("jpg", "png", "webp", "heic", "bmp", "avif")
    val ALL_VIDEO_FORMATS: List<String> = listOf("mp4", "mov", "mkv", "webm")

    fun getServerUrl(ctx: Context): String {
        val raw = ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
            .getString(KEY_SERVER_URL, "")
            ?.trim()
            .orEmpty()
        return raw.trimEnd('/')
    }

    fun setServerUrl(ctx: Context, url: String) {
        ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_SERVER_URL, url.trim().trimEnd('/'))
            .apply()
    }

    fun getApiToken(ctx: Context): String {
        return ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
            .getString(KEY_API_TOKEN, "")
            ?.trim()
            .orEmpty()
    }

    fun setApiToken(ctx: Context, token: String) {
        ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_API_TOKEN, token.trim())
            .apply()
    }

    fun getUserEmail(ctx: Context): String {
        return ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
            .getString(KEY_USER_EMAIL, "")
            ?.trim()
            .orEmpty()
    }

    fun setUserEmail(ctx: Context, email: String) {
        ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_USER_EMAIL, email.trim())
            .apply()
    }

    fun getUserDisplayName(ctx: Context): String {
        return ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
            .getString(KEY_USER_DISPLAY_NAME, "")
            ?.trim()
            .orEmpty()
    }

    fun setUserDisplayName(ctx: Context, name: String) {
        ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_USER_DISPLAY_NAME, name.trim())
            .apply()
    }

    fun isOwner(ctx: Context): Boolean {
        return ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
            .getBoolean(KEY_USER_IS_OWNER, false)
    }

    fun setIsOwner(ctx: Context, owner: Boolean) {
        ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
            .edit()
            .putBoolean(KEY_USER_IS_OWNER, owner)
            .apply()
    }

    fun getSelectedFolders(ctx: Context): LinkedHashSet<String> {
        val raw = ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
            .getStringSet(KEY_SELECTED_FOLDERS, emptySet())
            .orEmpty()
        return LinkedHashSet(raw.filter { it.isNotBlank() })
    }

    fun setSelectedFolders(ctx: Context, folders: Collection<String>) {
        val clean = folders.map { it.trim() }.filter { it.isNotEmpty() }.toSet()
        ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
            .edit()
            .putStringSet(KEY_SELECTED_FOLDERS, clean)
            .apply()
    }

    fun getSyncFolders(ctx: Context): LinkedHashSet<String> {
        val raw = ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
            .getStringSet(KEY_SYNC_FOLDERS, emptySet())
            .orEmpty()
        return LinkedHashSet(raw.filter { it.isNotBlank() })
    }

    fun setSyncFolders(ctx: Context, folders: Collection<String>) {
        val clean = folders.map { it.trim() }.filter { it.isNotEmpty() }.toSet()
        ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
            .edit()
            .putStringSet(KEY_SYNC_FOLDERS, clean)
            .apply()
    }

    fun isAutoSyncEnabled(ctx: Context): Boolean {
        return ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
            .getBoolean(KEY_AUTO_SYNC_ENABLED, false)
    }

    fun setAutoSyncEnabled(ctx: Context, enabled: Boolean) {
        ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
            .edit()
            .putBoolean(KEY_AUTO_SYNC_ENABLED, enabled)
            .apply()
    }

    fun isWifiOnlySync(ctx: Context): Boolean {
        return ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
            .getBoolean(KEY_WIFI_ONLY_SYNC, true)
    }

    fun setWifiOnlySync(ctx: Context, wifiOnly: Boolean) {
        ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
            .edit()
            .putBoolean(KEY_WIFI_ONLY_SYNC, wifiOnly)
            .apply()
    }

    fun isSyncImagesEnabled(ctx: Context): Boolean =
        ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE).getBoolean(KEY_SYNC_IMAGES, true)

    fun setSyncImagesEnabled(ctx: Context, enabled: Boolean) {
        ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE).edit().putBoolean(KEY_SYNC_IMAGES, enabled).apply()
    }

    fun isSyncGifEnabled(ctx: Context): Boolean =
        ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE).getBoolean(KEY_SYNC_GIF, true)

    fun setSyncGifEnabled(ctx: Context, enabled: Boolean) {
        ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE).edit().putBoolean(KEY_SYNC_GIF, enabled).apply()
    }

    fun isSyncVideoEnabled(ctx: Context): Boolean =
        ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE).getBoolean(KEY_SYNC_VIDEO, true)

    fun setSyncVideoEnabled(ctx: Context, enabled: Boolean) {
        ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE).edit().putBoolean(KEY_SYNC_VIDEO, enabled).apply()
    }

    fun getSyncImageFormats(ctx: Context): LinkedHashSet<String> {
        val sp = ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
        if (!sp.contains(KEY_SYNC_IMAGE_FORMATS)) {
            return LinkedHashSet(ALL_IMAGE_FORMATS)
        }
        val raw = sp.getStringSet(KEY_SYNC_IMAGE_FORMATS, emptySet()).orEmpty()
        return LinkedHashSet(raw.map { it.lowercase() }.filter { it in ALL_IMAGE_FORMATS })
    }

    fun setSyncImageFormats(ctx: Context, formats: Collection<String>) {
        val clean = formats.map { it.lowercase() }.filter { it in ALL_IMAGE_FORMATS }.toSet()
        ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE).edit().putStringSet(KEY_SYNC_IMAGE_FORMATS, clean).apply()
    }

    fun getSyncVideoFormats(ctx: Context): LinkedHashSet<String> {
        val sp = ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
        if (!sp.contains(KEY_SYNC_VIDEO_FORMATS)) {
            return LinkedHashSet(ALL_VIDEO_FORMATS)
        }
        val raw = sp.getStringSet(KEY_SYNC_VIDEO_FORMATS, emptySet()).orEmpty()
        return LinkedHashSet(raw.map { it.lowercase() }.filter { it in ALL_VIDEO_FORMATS })
    }

    fun setSyncVideoFormats(ctx: Context, formats: Collection<String>) {
        val clean = formats.map { it.lowercase() }.filter { it in ALL_VIDEO_FORMATS }.toSet()
        ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE).edit().putStringSet(KEY_SYNC_VIDEO_FORMATS, clean).apply()
    }

    fun getGalleryGridColumns(ctx: Context): Int {
        return ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
            .getInt(KEY_GALLERY_GRID_COLS, 3)
            .coerceIn(2, 5)
    }

    fun setGalleryGridColumns(ctx: Context, cols: Int) {
        ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
            .edit()
            .putInt(KEY_GALLERY_GRID_COLS, cols.coerceIn(2, 5))
            .apply()
    }

    fun isAutoClearSearchEnabled(ctx: Context): Boolean {
        return ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
            .getBoolean(KEY_AUTO_CLEAR_SEARCH_ENABLED, true)
    }

    fun setAutoClearSearchEnabled(ctx: Context, enabled: Boolean) {
        ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
            .edit()
            .putBoolean(KEY_AUTO_CLEAR_SEARCH_ENABLED, enabled)
            .apply()
    }

    fun isAutoClearOnChatSwitchEnabled(ctx: Context): Boolean {
        return ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
            .getBoolean(KEY_AUTO_CLEAR_ON_CHAT_SWITCH, true)
    }

    fun setAutoClearOnChatSwitchEnabled(ctx: Context, enabled: Boolean) {
        ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
            .edit()
            .putBoolean(KEY_AUTO_CLEAR_ON_CHAT_SWITCH, enabled)
            .apply()
    }

    fun isAutoClearOnTimeoutEnabled(ctx: Context): Boolean {
        return ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
            .getBoolean(KEY_AUTO_CLEAR_ON_TIMEOUT, true)
    }

    fun setAutoClearOnTimeoutEnabled(ctx: Context, enabled: Boolean) {
        ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
            .edit()
            .putBoolean(KEY_AUTO_CLEAR_ON_TIMEOUT, enabled)
            .apply()
    }

    fun getAutoClearSearchSeconds(ctx: Context): Int {
        return ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
            .getInt(KEY_AUTO_CLEAR_SEARCH_SECONDS, DEFAULT_AUTO_CLEAR_SEARCH_SECONDS)
            .coerceIn(MIN_AUTO_CLEAR_SEARCH_SECONDS, MAX_AUTO_CLEAR_SEARCH_SECONDS)
    }

    fun setAutoClearSearchSeconds(ctx: Context, seconds: Int) {
        ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
            .edit()
            .putInt(
                KEY_AUTO_CLEAR_SEARCH_SECONDS,
                seconds.coerceIn(MIN_AUTO_CLEAR_SEARCH_SECONDS, MAX_AUTO_CLEAR_SEARCH_SECONDS)
            )
            .apply()
    }

    fun isLocalMediaSynced(ctx: Context, fingerprintKey: String): Boolean {
        return ctx.getSharedPreferences(SYNC_CACHE_PREFS, Context.MODE_PRIVATE)
            .contains(fingerprintKey)
    }

    fun getSyncedShaForSuffix(ctx: Context, entryCacheKey: String): String? {
        val all = ctx.getSharedPreferences(SYNC_CACHE_PREFS, Context.MODE_PRIVATE).all
        val suffix = "|$entryCacheKey"
        for ((k, v) in all) {
            if (k.endsWith(suffix)) {
                val sha = (v as? String)?.trim()?.lowercase().orEmpty()
                if (sha.length == 64) return sha
            }
        }
        return null
    }

    fun markLocalMediaSynced(ctx: Context, fingerprintKey: String, sha256: String) {
        ctx.getSharedPreferences(SYNC_CACHE_PREFS, Context.MODE_PRIVATE)
            .edit()
            .putString(fingerprintKey, sha256)
            .apply()
    }

    fun clearLocalSyncCache(ctx: Context) {
        ctx.getSharedPreferences(SYNC_CACHE_PREFS, Context.MODE_PRIVATE).edit().clear().apply()
    }

    fun isAutoCleanAfterTagEnabled(ctx: Context): Boolean =
        ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE).getBoolean(KEY_AUTO_CLEAN_AFTER_TAG, false)

    fun setAutoCleanAfterTagEnabled(ctx: Context, enabled: Boolean) {
        ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE).edit().putBoolean(KEY_AUTO_CLEAN_AFTER_TAG, enabled).apply()
    }

    fun getAutoCleanMode(ctx: Context): String {
        val raw = ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
            .getString(KEY_AUTO_CLEAN_MODE, AUTO_CLEAN_MODE_HIDE)
            ?.trim()
            .orEmpty()
        return if (raw == AUTO_CLEAN_MODE_DELETE) AUTO_CLEAN_MODE_DELETE else AUTO_CLEAN_MODE_HIDE
    }

    fun setAutoCleanMode(ctx: Context, mode: String) {
        val clean = if (mode == AUTO_CLEAN_MODE_DELETE) AUTO_CLEAN_MODE_DELETE else AUTO_CLEAN_MODE_HIDE
        ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE).edit().putString(KEY_AUTO_CLEAN_MODE, clean).apply()
    }

    fun isAutoCleanRequireCloudArchive(ctx: Context): Boolean =
        ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE).getBoolean(KEY_AUTO_CLEAN_REQUIRE_CLOUD, true)

    fun setAutoCleanRequireCloudArchive(ctx: Context, required: Boolean) {
        ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE).edit().putBoolean(KEY_AUTO_CLEAN_REQUIRE_CLOUD, required).apply()
    }

    fun isAutoCleanIncludeManual(ctx: Context): Boolean =
        ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE).getBoolean(KEY_AUTO_CLEAN_INCLUDE_MANUAL, false)

    fun setAutoCleanIncludeManual(ctx: Context, include: Boolean) {
        ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE).edit().putBoolean(KEY_AUTO_CLEAN_INCLUDE_MANUAL, include).apply()
    }

    fun isAutoCleanUseSystemTrash(ctx: Context): Boolean =
        ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE).getBoolean(KEY_AUTO_CLEAN_USE_SYSTEM_TRASH, false)

    fun setAutoCleanUseSystemTrash(ctx: Context, enabled: Boolean) {
        ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE).edit().putBoolean(KEY_AUTO_CLEAN_USE_SYSTEM_TRASH, enabled).apply()
    }

    fun getLastAutoCleanSummary(ctx: Context): String =
        ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE).getString(KEY_LAST_AUTO_CLEAN_SUMMARY, "").orEmpty()

    fun setLastAutoCleanSummary(ctx: Context, summary: String) {
        ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE).edit().putString(KEY_LAST_AUTO_CLEAN_SUMMARY, summary).apply()
    }

    fun getPendingCleanupReceipts(ctx: Context): JSONObject = synchronized(ledgerLock) {
        val raw = ctx.getSharedPreferences(AUTOCLEAN_LEDGER_PREFS, Context.MODE_PRIVATE)
            .getString(KEY_PENDING_CLEANUP_JSON, "{}")
            .orEmpty()
        try { JSONObject(raw) } catch (_: Exception) { JSONObject() }
    }

    fun upsertPendingCleanupReceipt(ctx: Context, sha256: String, record: JSONObject) = synchronized(ledgerLock) {
        val cleanSha = sha256.trim().lowercase()
        if (cleanSha.length != 64) return@synchronized
        val sp = ctx.getSharedPreferences(AUTOCLEAN_LEDGER_PREFS, Context.MODE_PRIVATE)
        val obj = try { JSONObject(sp.getString(KEY_PENDING_CLEANUP_JSON, "{}").orEmpty()) } catch (_: Exception) { JSONObject() }
        obj.put(cleanSha, record)
        sp.edit().putString(KEY_PENDING_CLEANUP_JSON, obj.toString()).apply()
    }

    fun removePendingCleanupReceipts(ctx: Context, sha256s: Collection<String>) = synchronized(ledgerLock) {
        if (sha256s.isEmpty()) return@synchronized
        val sp = ctx.getSharedPreferences(AUTOCLEAN_LEDGER_PREFS, Context.MODE_PRIVATE)
        val obj = try { JSONObject(sp.getString(KEY_PENDING_CLEANUP_JSON, "{}").orEmpty()) } catch (_: Exception) { JSONObject() }
        for (s in sha256s) obj.remove(s.trim().lowercase())
        sp.edit().putString(KEY_PENDING_CLEANUP_JSON, obj.toString()).apply()
    }

    fun getHiddenLocalFiles(ctx: Context): JSONObject = synchronized(ledgerLock) {
        val raw = ctx.getSharedPreferences(AUTOCLEAN_LEDGER_PREFS, Context.MODE_PRIVATE)
            .getString(KEY_HIDDEN_FILES_JSON, "{}")
            .orEmpty()
        try { JSONObject(raw) } catch (_: Exception) { JSONObject() }
    }

    fun recordHiddenLocalFile(ctx: Context, hiddenPath: String, record: JSONObject) = synchronized(ledgerLock) {
        if (hiddenPath.isBlank()) return@synchronized
        val sp = ctx.getSharedPreferences(AUTOCLEAN_LEDGER_PREFS, Context.MODE_PRIVATE)
        val obj = try { JSONObject(sp.getString(KEY_HIDDEN_FILES_JSON, "{}").orEmpty()) } catch (_: Exception) { JSONObject() }
        obj.put(hiddenPath, record)
        sp.edit().putString(KEY_HIDDEN_FILES_JSON, obj.toString()).apply()
    }

    fun removeHiddenLocalFiles(ctx: Context, hiddenPaths: Collection<String>) = synchronized(ledgerLock) {
        if (hiddenPaths.isEmpty()) return@synchronized
        val sp = ctx.getSharedPreferences(AUTOCLEAN_LEDGER_PREFS, Context.MODE_PRIVATE)
        val obj = try { JSONObject(sp.getString(KEY_HIDDEN_FILES_JSON, "{}").orEmpty()) } catch (_: Exception) { JSONObject() }
        for (p in hiddenPaths) obj.remove(p)
        sp.edit().putString(KEY_HIDDEN_FILES_JSON, obj.toString()).apply()
    }

    fun saveAccountSession(ctx: Context, token: String, email: String, displayName: String, isOwner: Boolean) {
        ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_API_TOKEN, token.trim())
            .putString(KEY_USER_EMAIL, email.trim())
            .putString(KEY_USER_DISPLAY_NAME, displayName.trim())
            .putBoolean(KEY_USER_IS_OWNER, isOwner)
            .putStringSet(KEY_SELECTED_FOLDERS, emptySet())
            .apply()
        clearLocalSyncCache(ctx)
    }

    fun clearAccountSession(ctx: Context) {
        ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
            .edit()
            .remove(KEY_API_TOKEN)
            .remove(KEY_USER_EMAIL)
            .remove(KEY_USER_DISPLAY_NAME)
            .remove(KEY_USER_IS_OWNER)
            .putStringSet(KEY_SELECTED_FOLDERS, emptySet())
            .apply()
        clearLocalSyncCache(ctx)
    }

    fun getBubbleY(ctx: Context, defaultY: Int): Int {
        return ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
            .getInt(KEY_BUBBLE_Y, defaultY)
    }

    fun setBubbleY(ctx: Context, y: Int) {
        ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
            .edit()
            .putInt(KEY_BUBBLE_Y, y)
            .apply()
    }

    fun isConfigured(ctx: Context): Boolean {
        return getServerUrl(ctx).startsWith("http") && getApiToken(ctx).length >= 8
    }

    // ==================== AI Deep Search Named Profiles (Scheme 1 & Scheme 2) ====================

    fun maskApiKey(raw: String): String {
        val s = raw.trim()
        if (s.isEmpty()) return "未填密钥"
        if (s.length <= 8) return "****"
        return "${s.take(3)}****${s.takeLast(4)}"
    }

    private fun defaultBuiltinAiProfile(): AiSearchProfile {
        return AiSearchProfile(
            id = DEFAULT_AI_PROFILE_ID,
            name = "免费 Gemini Web",
            provider = AI_PROVIDER_GEMINI_WEB,
        )
    }

    private fun persistAiSearchProfilesLocked(ctx: Context, list: List<AiSearchProfile>) {
        val arr = JSONArray()
        for (p in list) {
            arr.put(
                JSONObject()
                    .put("id", p.id)
                    .put("name", p.name)
                    .put("provider", if (p.provider == AI_PROVIDER_GEMINI_WEB) AI_PROVIDER_GEMINI_WEB else AI_PROVIDER_OPENAI)
                    .put("api_url", p.apiUrl.trim())
                    .put("api_key", p.apiKey.trim())
                    .put("model", p.model.trim())
            )
        }
        ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_AI_SEARCH_PROFILES, arr.toString())
            .apply()
    }

    fun getAiSearchProfiles(ctx: Context): List<AiSearchProfile> = synchronized(ledgerLock) {
        val sp = ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
        val raw = sp.getString(KEY_AI_SEARCH_PROFILES, "").orEmpty()
        val out = mutableListOf<AiSearchProfile>()
        if (raw.isNotBlank()) {
            try {
                val arr = JSONArray(raw)
                for (i in 0 until arr.length()) {
                    val o = arr.optJSONObject(i) ?: continue
                    val id = o.optString("id").trim()
                    val name = o.optString("name").trim()
                    val provider = if (o.optString("provider").trim() == AI_PROVIDER_GEMINI_WEB) {
                        AI_PROVIDER_GEMINI_WEB
                    } else {
                        AI_PROVIDER_OPENAI
                    }
                    if (id.isNotBlank() && name.isNotBlank()) {
                        val migratedName = if (id == DEFAULT_AI_PROFILE_ID && name == "新加坡免费 Gemini Web（0费用）") {
                            "免费 Gemini Web"
                        } else {
                            name
                        }
                        out.add(
                            AiSearchProfile(
                                id = id,
                                name = migratedName,
                                provider = provider,
                                apiUrl = o.optString("api_url").trim(),
                                apiKey = o.optString("api_key").trim(),
                                model = o.optString("model").trim(),
                            )
                        )
                    }
                }
            } catch (_: Exception) {
            }
        }
        if (out.isEmpty()) {
            val seed = defaultBuiltinAiProfile()
            out.add(seed)
            persistAiSearchProfilesLocked(ctx, out)
            sp.edit().putString(KEY_ACTIVE_AI_PROFILE_ID, seed.id).apply()
        }
        out
    }

    fun getActiveAiSearchProfileId(ctx: Context): String {
        return ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
            .getString(KEY_ACTIVE_AI_PROFILE_ID, DEFAULT_AI_PROFILE_ID)
            ?.trim()
            .orEmpty()
    }

    fun setActiveAiSearchProfileId(ctx: Context, id: String) {
        ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_ACTIVE_AI_PROFILE_ID, id.trim())
            .apply()
    }

    fun getActiveAiSearchProfile(ctx: Context): AiSearchProfile {
        val list = getAiSearchProfiles(ctx)
        val activeId = getActiveAiSearchProfileId(ctx)
        return list.firstOrNull { it.id == activeId } ?: list.first()
    }

    fun saveAiSearchProfile(
        ctx: Context,
        profile: AiSearchProfile,
        setActive: Boolean = false,
    ): AiSearchProfile = synchronized(ledgerLock) {
        val current = getAiSearchProfiles(ctx).toMutableList()
        val finalId = profile.id.trim().ifBlank {
            "aip_${System.currentTimeMillis()}_${(100..999).random()}"
        }
        val clean = AiSearchProfile(
            id = finalId,
            name = profile.name.trim().take(48),
            provider = if (profile.provider == AI_PROVIDER_GEMINI_WEB) AI_PROVIDER_GEMINI_WEB else AI_PROVIDER_OPENAI,
            apiUrl = if (profile.provider == AI_PROVIDER_GEMINI_WEB) "" else profile.apiUrl.trim(),
            apiKey = if (profile.provider == AI_PROVIDER_GEMINI_WEB) "" else profile.apiKey.trim(),
            model = if (profile.provider == AI_PROVIDER_GEMINI_WEB) "" else profile.model.trim(),
        )
        val idx = current.indexOfFirst { it.id == finalId }
        if (idx >= 0) {
            current[idx] = clean
        } else {
            current.add(clean)
        }
        persistAiSearchProfilesLocked(ctx, current)
        if (setActive || getActiveAiSearchProfileId(ctx).isBlank()) {
            setActiveAiSearchProfileId(ctx, clean.id)
        }
        clean
    }

    fun deleteAiSearchProfile(ctx: Context, id: String): Boolean = synchronized(ledgerLock) {
        val current = getAiSearchProfiles(ctx).toMutableList()
        if (current.size <= 1) return@synchronized false
        val removed = current.removeAll { it.id == id }
        if (!removed) return@synchronized false
        if (current.isEmpty()) current.add(defaultBuiltinAiProfile())
        persistAiSearchProfilesLocked(ctx, current)
        if (getActiveAiSearchProfileId(ctx) == id) {
            setActiveAiSearchProfileId(ctx, current.first().id)
        }
        true
    }

    // ==================== Original Download Target Album / Folder Preferences ====================

    fun getLastDownloadRelPath(ctx: Context): String {
        val raw = ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
            .getString(KEY_LAST_DOWNLOAD_REL_PATH, DEFAULT_DOWNLOAD_REL_PATH)
            ?.trim()
            ?.trim('/')
            .orEmpty()
        return if (raw.isBlank()) DEFAULT_DOWNLOAD_REL_PATH else raw
    }

    fun setLastDownloadRelPath(ctx: Context, relPath: String) {
        val clean = relPath.trim().trim('/').ifBlank { DEFAULT_DOWNLOAD_REL_PATH }
        ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_LAST_DOWNLOAD_REL_PATH, clean)
            .apply()
    }

    fun getCustomDownloadDirs(ctx: Context): LinkedHashSet<String> {
        val raw = ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
            .getStringSet(KEY_CUSTOM_DOWNLOAD_DIRS, emptySet())
            .orEmpty()
        return LinkedHashSet(raw.map { it.trim().trim('/') }.filter { it.isNotBlank() }.sorted())
    }

    fun addCustomDownloadDir(ctx: Context, relPath: String) {
        val clean = relPath.trim().trim('/')
        if (clean.isBlank()) return
        val cur = getCustomDownloadDirs(ctx)
        cur.add(clean)
        ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
            .edit()
            .putStringSet(KEY_CUSTOM_DOWNLOAD_DIRS, cur)
            .apply()
    }

    fun removeCustomDownloadDir(ctx: Context, relPath: String) {
        val clean = relPath.trim().trim('/')
        if (clean.isBlank()) return
        val cur = getCustomDownloadDirs(ctx)
        val removed = cur.removeAll { it.equals(clean, ignoreCase = true) }
        if (removed) {
            ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
                .edit()
                .putStringSet(KEY_CUSTOM_DOWNLOAD_DIRS, cur)
                .apply()
        }
        if (getLastDownloadRelPath(ctx).equals(clean, ignoreCase = true)) {
            setLastDownloadRelPath(ctx, DEFAULT_DOWNLOAD_REL_PATH)
        }
    }
}
