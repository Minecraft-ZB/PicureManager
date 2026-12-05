package com.qubaobao.picturemanager

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.LruCache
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
) {
    fun displayTitle(): String {
        if (isPrivate) {
            return "[私密] ${folder.ifBlank { "家庭" }} $cap".trim()
        }
        val pieces = listOf(brand, model, kit).filter { it.isNotBlank() && it != "未知" }
        return if (pieces.isNotEmpty()) pieces.joinToString(" · ") else "改装样品"
    }
}

data class SearchResponse(
    val total: Int,
    val latencyMs: Int,
    val triggered: Boolean,
    val suggestedQuery: String,
    val parsedNotes: List<String>,
    val residuals: List<String>,
    val items: List<PictureItem>,
)

data class StatsResponse(
    val sampleActive: Int,
    val privateActive: Int,
    val canAccessPrivate: Boolean,
)

object ApiClient {
    private val memCache = object : LruCache<String, Bitmap>(24 * 1024) {
        override fun sizeOf(key: String, value: Bitmap): Int = value.byteCount / 1024
    }

    private fun openAuthed(fullUrl: String, token: String, connectMs: Int = 8000, readMs: Int = 15000): HttpURLConnection {
        val conn = URL(fullUrl).openConnection() as HttpURLConnection
        conn.connectTimeout = connectMs
        conn.readTimeout = readMs
        conn.requestMethod = "GET"
        conn.setRequestProperty("X-API-Token", token)
        conn.setRequestProperty("Accept", "*/*")
        return conn
    }

    fun fetchStats(serverUrl: String, token: String): StatsResponse {
        val conn = openAuthed("$serverUrl/api/stats", token)
        try {
            val code = conn.responseCode
            if (code == 401) throw IllegalStateException("访问口令不正确（401）")
            if (code != 200) throw IllegalStateException("服务器返回错误码 $code")
            val body = conn.inputStream.bufferedReader(Charsets.UTF_8).readText()
            val j = JSONObject(body)
            return StatsResponse(
                sampleActive = j.optInt("sample_active", 0),
                privateActive = j.optInt("private_active", 0),
                canAccessPrivate = j.optBoolean("can_access_private", true),
            )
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
    ): SearchResponse {
        val qEnc = URLEncoder.encode(query, "UTF-8")
        val url = "$serverUrl/api/search?q=$qEnc&scope=$scope&mode=$mode&limit=$limit&offset=$offset"
        val conn = openAuthed(url, token)
        try {
            val code = conn.responseCode
            if (code == 401) throw IllegalStateException("口令无效，请返回主页面重新检查")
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
                            previewUrl = o.optString("preview_url"),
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
        val bmp = BitmapFactory.decodeFile(file.absolutePath)
        if (bmp == null) {
            // Remove corrupt/truncated cache file so next load retries cleanly
            file.delete()
            return null
        }
        memCache.put(cacheKey, bmp)
        return bmp
    }

    fun ensureDiskFile(ctx: Context, serverUrl: String, token: String, relUrl: String, relCachePath: String): File? {
        val target = File(ctx.cacheDir, relCachePath)
        if (target.exists() && target.length() > 128) return target
        target.parentFile?.mkdirs()

        val conn = openAuthed("$serverUrl$relUrl", token, connectMs = 8000, readMs = 25000)
        try {
            if (conn.responseCode != 200) return null
            // Thread-unique temp file prevents 4-thread pool races from corrupting shared JPEGs
            val tmp = File(target.parentFile, "${target.name}.${Thread.currentThread().id}.${System.nanoTime()}.tmp")
            BufferedInputStream(conn.inputStream).use { inp ->
                FileOutputStream(tmp).use { out ->
                    inp.copyTo(out, 16 * 1024)
                }
            }
            if (tmp.length() > 128) {
                if (tmp.renameTo(target)) {
                    return target
                }
                // Another thread already wrote target concurrently
                tmp.delete()
                if (target.exists() && target.length() > 128) return target
            }
            tmp.delete()
            return null
        } catch (_: Exception) {
            return if (target.exists() && target.length() > 128) target else null
        } finally {
            conn.disconnect()
        }
    }
}
