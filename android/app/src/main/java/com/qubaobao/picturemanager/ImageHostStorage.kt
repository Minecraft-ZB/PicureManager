package com.qubaobao.picturemanager

import android.content.Context
import android.content.SharedPreferences
import org.json.JSONArray

object ImageHostStorage {
    private const val PREFS_NAME = "qubaobao_image_hosts"
    private const val KEY_INITIALIZED = "initialized"
    private const val KEY_PROFILES_JSON = "profiles_json"
    private const val KEY_ACTIVE_PROFILE_ID = "active_profile_id"
    private const val KEY_EXTERNAL_SHARES_JSON = "external_shares_json"
    private const val DEFAULT_SELF_HOSTED_ID = "self_hosted_default"
    private const val MAX_PROFILE_NAME_LEN = 48
    private const val MAX_EXTERNAL_SHARES = 500
    private const val MAX_ALT_LEN = 80

    private val lock = Any()
    private val wsRegex = Regex("\\s+")
    private val lineBreakRegex = Regex("[\\r\\n]+")

    private fun prefs(ctx: Context): SharedPreferences {
        return ctx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    }

    private fun parseProfilesJson(raw: String): MutableList<ImageHostProfile> {
        val out = mutableListOf<ImageHostProfile>()
        if (raw.isBlank()) return out
        try {
            val arr = JSONArray(raw)
            val seenIds = HashSet<String>()
            for (i in 0 until arr.length()) {
                val obj = arr.optJSONObject(i) ?: continue
                val parsed = ImageHostProfile.fromJson(obj)
                if (parsed.id.isNotBlank() && seenIds.add(parsed.id)) {
                    val safeName = parsed.name.take(MAX_PROFILE_NAME_LEN).ifBlank { parsed.type.label }
                    out.add(if (safeName == parsed.name) parsed else parsed.copy(name = safeName))
                }
            }
        } catch (_: Exception) {
        }
        return out
    }

    private fun persistProfilesLocked(
        sp: SharedPreferences,
        profiles: List<ImageHostProfile>,
        activeId: String,
    ) {
        val arr = JSONArray()
        for (p in profiles) {
            arr.put(p.toJson())
        }
        sp.edit()
            .putBoolean(KEY_INITIALIZED, true)
            .putString(KEY_PROFILES_JSON, arr.toString())
            .putString(KEY_ACTIVE_PROFILE_ID, activeId)
            .apply()
    }

    private fun ensureInitializedLocked(ctx: Context): MutableList<ImageHostProfile> {
        val sp = prefs(ctx)
        val initialized = sp.getBoolean(KEY_INITIALIZED, false)
        val raw = sp.getString(KEY_PROFILES_JSON, "").orEmpty()
        val list = parseProfilesJson(raw)
        if (!initialized) {
            if (list.isEmpty()) {
                val seed = ImageHostProfile(
                    id = DEFAULT_SELF_HOSTED_ID,
                    name = ImageHostProviderType.SELF_HOSTED.label,
                    type = ImageHostProviderType.SELF_HOSTED,
                )
                list.add(seed)
                persistProfilesLocked(sp, list, seed.id)
            } else {
                val activeId = sp.getString(KEY_ACTIVE_PROFILE_ID, "")?.trim().orEmpty()
                val validActive = if (activeId.isNotBlank() && list.any { it.id == activeId }) {
                    activeId
                } else {
                    list.first().id
                }
                sp.edit()
                    .putBoolean(KEY_INITIALIZED, true)
                    .putString(KEY_ACTIVE_PROFILE_ID, validActive)
                    .apply()
            }
        }
        return list
    }

    fun getProfiles(ctx: Context): List<ImageHostProfile> = synchronized(lock) {
        ensureInitializedLocked(ctx).toList()
    }

    fun getProfileById(ctx: Context, id: String): ImageHostProfile? {
        val cleanId = id.trim()
        if (cleanId.isEmpty()) return null
        return synchronized(lock) {
            ensureInitializedLocked(ctx).firstOrNull { it.id == cleanId }
        }
    }

    fun getActiveProfileId(ctx: Context): String = synchronized(lock) {
        val list = ensureInitializedLocked(ctx)
        if (list.isEmpty()) {
            ""
        } else {
            val sp = prefs(ctx)
            val stored = sp.getString(KEY_ACTIVE_PROFILE_ID, "")?.trim().orEmpty()
            if (stored.isNotBlank() && list.any { it.id == stored }) {
                stored
            } else {
                val fallback = list.first().id
                sp.edit().putString(KEY_ACTIVE_PROFILE_ID, fallback).apply()
                fallback
            }
        }
    }

    fun setActiveProfileId(ctx: Context, id: String) {
        val cleanId = id.trim()
        synchronized(lock) {
            val list = ensureInitializedLocked(ctx)
            val sp = prefs(ctx)
            if (list.isEmpty()) {
                sp.edit().putString(KEY_ACTIVE_PROFILE_ID, "").apply()
                return@synchronized
            }
            if (cleanId.isEmpty() || list.any { it.id == cleanId }) {
                sp.edit().putString(KEY_ACTIVE_PROFILE_ID, cleanId).apply()
            }
        }
    }

    fun getActiveProfile(ctx: Context): ImageHostProfile? = synchronized(lock) {
        val list = ensureInitializedLocked(ctx)
        if (list.isEmpty()) return@synchronized null
        val sp = prefs(ctx)
        val stored = sp.getString(KEY_ACTIVE_PROFILE_ID, "")?.trim().orEmpty()
        list.firstOrNull { it.id == stored } ?: list.first()
    }

    fun saveProfile(
        ctx: Context,
        profile: ImageHostProfile,
        setActive: Boolean = false,
    ): ImageHostProfile = synchronized(lock) {
        val sp = prefs(ctx)
        val current = parseProfilesJson(sp.getString(KEY_PROFILES_JSON, "").orEmpty())
        var cleanId = profile.id.trim()
        if (cleanId.isEmpty()) {
            do {
                cleanId = "ihp_${System.currentTimeMillis()}_${(100..999).random()}"
            } while (current.any { it.id == cleanId })
        }
        val cleanName = profile.name.trim().take(MAX_PROFILE_NAME_LEN)
            .ifBlank { profile.type.label.take(MAX_PROFILE_NAME_LEN) }
        val clean = ImageHostProfile(
            id = cleanId,
            name = cleanName,
            type = profile.type,
            endpoint = profile.endpoint.trim(),
            token = profile.token.trim(),
            accessKey = profile.accessKey.trim(),
            bucketOrRepo = profile.bucketOrRepo.trim(),
            regionOrBranch = profile.regionOrBranch.trim(),
            pathPrefix = profile.pathPrefix.trim(),
            customDomain = profile.customDomain.trim(),
            fileField = profile.fileField.trim(),
            headersJson = profile.headersJson.trim(),
            extraFormJson = profile.extraFormJson.trim(),
            urlJsonPath = profile.urlJsonPath.trim(),
            deleteUrlJsonPath = profile.deleteUrlJsonPath.trim(),
            pathStyle = profile.pathStyle,
        )

        val prevActiveId = sp.getString(KEY_ACTIVE_PROFILE_ID, "")?.trim().orEmpty()
        val hadValidActive = prevActiveId.isNotBlank() && current.any { it.id == prevActiveId }

        val idx = current.indexOfFirst { it.id == clean.id }
        if (idx >= 0) {
            current[idx] = clean
        } else {
            current.add(clean)
        }

        val nextActiveId = if (setActive || !hadValidActive) clean.id else prevActiveId
        persistProfilesLocked(sp, current, nextActiveId)
        clean
    }

    fun deleteProfile(ctx: Context, id: String): List<ImageHostProfile> = synchronized(lock) {
        val cleanId = id.trim()
        val current = ensureInitializedLocked(ctx)
        if (cleanId.isEmpty()) return@synchronized current.toList()

        val removed = current.removeAll { it.id == cleanId }
        val sp = prefs(ctx)
        val prevActiveId = sp.getString(KEY_ACTIVE_PROFILE_ID, "")?.trim().orEmpty()
        val nextActiveId = when {
            current.isEmpty() -> ""
            prevActiveId == cleanId || prevActiveId.isBlank() || current.none { it.id == prevActiveId } -> current.first().id
            else -> prevActiveId
        }
        if (removed || prevActiveId != nextActiveId) {
            persistProfilesLocked(sp, current, nextActiveId)
        }
        current.toList()
    }

    private fun parseExternalSharesLocked(sp: SharedPreferences): MutableList<ExternalImageShareRecord> {
        val raw = sp.getString(KEY_EXTERNAL_SHARES_JSON, "").orEmpty()
        val out = mutableListOf<ExternalImageShareRecord>()
        if (raw.isBlank()) return out
        try {
            val arr = JSONArray(raw)
            for (i in 0 until arr.length()) {
                val obj = arr.optJSONObject(i) ?: continue
                val rec = ExternalImageShareRecord.fromJson(obj)
                if (rec.id.isNotBlank() && rec.url.isNotBlank()) {
                    out.add(rec)
                }
            }
        } catch (_: Exception) {
        }
        return out
    }

    private fun persistExternalSharesLocked(
        sp: SharedPreferences,
        records: List<ExternalImageShareRecord>,
    ) {
        val arr = JSONArray()
        for (rec in records) {
            arr.put(rec.toJson())
        }
        sp.edit()
            .putString(KEY_EXTERNAL_SHARES_JSON, arr.toString())
            .apply()
    }

    fun getExternalShares(ctx: Context, limit: Int = 200): List<ExternalImageShareRecord> {
        if (limit <= 0) return emptyList()
        return synchronized(lock) {
            parseExternalSharesLocked(prefs(ctx)).take(limit)
        }
    }

    fun addExternalShare(ctx: Context, record: ExternalImageShareRecord) {
        val cleanUrl = record.url.trim()
        if (cleanUrl.isEmpty()) return
        synchronized(lock) {
            val sp = prefs(ctx)
            val current = parseExternalSharesLocked(sp)
            var cleanId = record.id.trim()
            if (cleanId.isEmpty()) {
                do {
                    cleanId = "ext_${System.currentTimeMillis()}_${(100..999).random()}"
                } while (current.any { it.id == cleanId })
            }
            val cleanTitle = record.title.trim()
            val (md, html, bbcode) = formatShareLinks(cleanUrl, cleanTitle)
            val clean = record.copy(
                id = cleanId,
                profileId = record.profileId.trim(),
                profileName = record.profileName.trim(),
                providerType = record.providerType.trim(),
                libraryId = record.libraryId.trim(),
                itemId = record.itemId.trim(),
                title = cleanTitle,
                url = cleanUrl,
                markdown = record.markdown.trim().ifBlank { md },
                html = record.html.trim().ifBlank { html },
                bbcode = record.bbcode.trim().ifBlank { bbcode },
                deleteUrl = record.deleteUrl.trim(),
                deleteToken = record.deleteToken.trim(),
                thumbUrl = record.thumbUrl.trim(),
            )
            current.removeAll { it.url == cleanUrl || it.id == cleanId }
            current.add(0, clean)
            val trimmed = if (current.size > MAX_EXTERNAL_SHARES) {
                current.subList(0, MAX_EXTERNAL_SHARES)
            } else {
                current
            }
            persistExternalSharesLocked(sp, trimmed)
        }
    }

    fun removeExternalShare(ctx: Context, recordId: String) {
        val cleanId = recordId.trim()
        if (cleanId.isEmpty()) return
        synchronized(lock) {
            val sp = prefs(ctx)
            val current = parseExternalSharesLocked(sp)
            if (current.removeAll { it.id == cleanId }) {
                persistExternalSharesLocked(sp, current)
            }
        }
    }

    fun clearExternalShares(ctx: Context) {
        synchronized(lock) {
            prefs(ctx).edit().remove(KEY_EXTERNAL_SHARES_JSON).apply()
        }
    }

    fun formatShareLinks(url: String, title: String = ""): Triple<String, String, String> {
        val cleanUrl = url.replace(lineBreakRegex, "").trim()
        if (cleanUrl.isEmpty()) return Triple("", "", "")

        val baseTitle = title
            .replace(lineBreakRegex, " ")
            .replace(wsRegex, " ")
            .trim()
            .take(MAX_ALT_LEN)
            .ifBlank { "image" }

        val mdAlt = baseTitle
            .replace("[", "")
            .replace("]", "")
            .replace(wsRegex, " ")
            .trim()
            .ifBlank { "image" }

        val htmlAlt = escapeHtmlAttr(baseTitle)
        val htmlUrl = escapeHtmlAttr(cleanUrl)

        return Triple(
            "![$mdAlt]($cleanUrl)",
            "<img src=\"$htmlUrl\" alt=\"$htmlAlt\" />",
            "[img]$cleanUrl[/img]",
        )
    }

    private fun escapeHtmlAttr(raw: String): String {
        if (raw.isEmpty()) return ""
        val sb = StringBuilder(raw.length + 8)
        for (ch in raw) {
            when (ch) {
                '&' -> sb.append("&amp;")
                '"' -> sb.append("&quot;")
                '<' -> sb.append("&lt;")
                '>' -> sb.append("&gt;")
                '\r', '\n' -> sb.append(' ')
                else -> sb.append(ch)
            }
        }
        return sb.toString()
    }
}
