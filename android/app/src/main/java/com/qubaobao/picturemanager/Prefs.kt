package com.qubaobao.picturemanager

import android.content.Context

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
    private const val SYNC_CACHE_PREFS = "qubaobao_sync_cache"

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

    fun markLocalMediaSynced(ctx: Context, fingerprintKey: String, sha256: String) {
        ctx.getSharedPreferences(SYNC_CACHE_PREFS, Context.MODE_PRIVATE)
            .edit()
            .putString(fingerprintKey, sha256)
            .apply()
    }

    fun clearLocalSyncCache(ctx: Context) {
        ctx.getSharedPreferences(SYNC_CACHE_PREFS, Context.MODE_PRIVATE).edit().clear().apply()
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
}
