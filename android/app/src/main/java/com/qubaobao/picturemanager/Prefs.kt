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

    fun saveAccountSession(ctx: Context, token: String, email: String, displayName: String, isOwner: Boolean) {
        ctx.getSharedPreferences(NAME, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_API_TOKEN, token.trim())
            .putString(KEY_USER_EMAIL, email.trim())
            .putString(KEY_USER_DISPLAY_NAME, displayName.trim())
            .putBoolean(KEY_USER_IS_OWNER, isOwner)
            .putStringSet(KEY_SELECTED_FOLDERS, emptySet())
            .apply()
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
