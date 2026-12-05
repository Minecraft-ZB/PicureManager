package com.qubaobao.picturemanager

import android.content.Context

object Prefs {
    private const val NAME = "qubaobao_prefs"
    private const val KEY_SERVER_URL = "server_url"
    private const val KEY_API_TOKEN = "api_token"
    private const val KEY_BUBBLE_Y = "bubble_y"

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
