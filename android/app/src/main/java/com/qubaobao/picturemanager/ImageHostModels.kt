package com.qubaobao.picturemanager

import org.json.JSONObject
import java.net.URI

private fun JSONObject.resolveNonNullKey(key: String, altKey: String?): String? {
    val chosen = when {
        has(key) -> key
        altKey != null && has(altKey) -> altKey
        else -> return null
    }
    return if (isNull(chosen)) null else chosen
}

internal fun JSONObject.optCleanString(
    key: String,
    altKey: String? = null,
    default: String = "",
): String {
    val chosenKey = resolveNonNullKey(key, altKey) ?: return default
    return optString(chosenKey, default).trim()
}

internal fun JSONObject.optCleanBoolean(
    key: String,
    altKey: String? = null,
    default: Boolean = false,
): Boolean {
    val chosenKey = resolveNonNullKey(key, altKey) ?: return default
    return optBoolean(chosenKey, default)
}

internal fun JSONObject.optCleanLong(
    key: String,
    altKey: String? = null,
    default: Long = 0L,
): Long {
    val chosenKey = resolveNonNullKey(key, altKey) ?: return default
    return optLong(chosenKey, default)
}

enum class ImageHostProviderType(
    val id: String,
    val label: String,
    val shortLabel: String,
) {
    SELF_HOSTED("self_hosted", "当前服务器图床", "当前服务器"),
    LSKY_PRO("lsky_pro", "Lsky Pro (兰空)", "兰空"),
    SMMS("smms", "SM.MS", "SM.MS"),
    IMGBB("imgbb", "ImgBB", "ImgBB"),
    IMGUR("imgur", "Imgur", "Imgur"),
    CHEVERETO("chevereto", "Chevereto", "Chevereto"),
    GITHUB("github", "GitHub 仓库", "GitHub"),
    S3("s3", "S3 兼容存储", "S3/R2"),
    CUSTOM_HTTP("custom_http", "自定义 HTTP", "自定义");

    companion object {
        fun fromId(id: String?): ImageHostProviderType {
            val clean = id?.trim()?.lowercase().orEmpty()
            if (clean.isEmpty()) return CUSTOM_HTTP
            return values().firstOrNull {
                it.id.equals(clean, ignoreCase = true) || it.name.equals(clean, ignoreCase = true)
            } ?: CUSTOM_HTTP
        }
    }
}

data class ImageHostProfile(
    val id: String = "",
    val name: String = "",
    val type: ImageHostProviderType = ImageHostProviderType.CUSTOM_HTTP,
    val endpoint: String = "",
    val token: String = "",
    val accessKey: String = "",
    val bucketOrRepo: String = "",
    val regionOrBranch: String = "",
    val pathPrefix: String = "",
    val customDomain: String = "",
    val fileField: String = "file",
    val headersJson: String = "",
    val extraFormJson: String = "",
    val urlJsonPath: String = "data.url",
    val deleteUrlJsonPath: String = "",
    val pathStyle: Boolean = true,
) {
    fun subtitle(): String {
        return when (type) {
            ImageHostProviderType.SELF_HOSTED -> {
                val host = extractHost(endpoint)
                val maskedToken = maskSecret(token)
                when {
                    host.isNotEmpty() && maskedToken.isNotEmpty() -> "$host · $maskedToken"
                    host.isNotEmpty() -> "$host · 默认口令"
                    maskedToken.isNotEmpty() -> "当前服务器 · $maskedToken"
                    else -> "跟随当前已登录服务器"
                }
            }
            ImageHostProviderType.LSKY_PRO -> {
                val host = extractHost(endpoint).ifBlank { "未填地址" }
                val strategy = bucketOrRepo.trim().takeIf { it.isNotEmpty() }?.let { "策略 $it" }
                val sec = maskSecret(token).ifBlank { "免Token" }
                listOfNotNull(host, strategy, sec).joinToString(" · ")
            }
            ImageHostProviderType.SMMS -> {
                val host = extractHost(endpoint).ifBlank { "smms.app" }
                val sec = maskSecret(token).ifBlank { "未填Token" }
                "$host · $sec"
            }
            ImageHostProviderType.IMGBB -> {
                val host = extractHost(endpoint).ifBlank { "api.imgbb.com" }
                val sec = maskSecret(token).ifBlank { "未填Key" }
                "$host · $sec"
            }
            ImageHostProviderType.IMGUR -> {
                val host = extractHost(endpoint).ifBlank { "api.imgur.com" }
                val sec = maskSecret(token).ifBlank { maskSecret(accessKey) }.ifBlank { "未填凭证" }
                "$host · $sec"
            }
            ImageHostProviderType.CHEVERETO -> {
                val host = extractHost(endpoint).ifBlank { "未填地址" }
                val sec = maskSecret(token).ifBlank { "未填Key" }
                "$host · $sec"
            }
            ImageHostProviderType.GITHUB -> {
                val repo = bucketOrRepo.trim().ifBlank { "未填仓库" }
                val branch = regionOrBranch.trim().ifBlank { "main" }
                val sec = maskSecret(token).ifBlank { "未填Token" }
                "$repo@$branch · $sec"
            }
            ImageHostProviderType.S3 -> {
                val bucket = bucketOrRepo.trim().ifBlank { "未填Bucket" }
                val host = extractHost(customDomain).ifBlank { extractHost(endpoint) }.ifBlank { "未填Endpoint" }
                val sec = maskSecret(accessKey).ifBlank { maskSecret(token) }.ifBlank { "未填密钥" }
                "$bucket · $host · $sec"
            }
            ImageHostProviderType.CUSTOM_HTTP -> {
                val host = extractHost(endpoint).ifBlank { "未填地址" }
                val field = fileField.trim().ifBlank { "file" }
                val path = urlJsonPath.trim().ifBlank { "data.url" }
                "$host · $field → $path"
            }
        }
    }

    fun toJson(): JSONObject {
        return JSONObject()
            .put("id", id)
            .put("name", name)
            .put("type", type.id)
            .put("endpoint", endpoint)
            .put("token", token)
            .put("access_key", accessKey)
            .put("bucket_or_repo", bucketOrRepo)
            .put("region_or_branch", regionOrBranch)
            .put("path_prefix", pathPrefix)
            .put("custom_domain", customDomain)
            .put("file_field", fileField)
            .put("headers_json", headersJson)
            .put("extra_form_json", extraFormJson)
            .put("url_json_path", urlJsonPath)
            .put("delete_url_json_path", deleteUrlJsonPath)
            .put("path_style", pathStyle)
    }

    companion object {
        fun maskSecret(raw: String): String {
            val s = raw.trim()
            if (s.isEmpty()) return ""
            if (s.length <= 8) return "****"
            if (s.length <= 12) return "${s.take(2)}****${s.takeLast(2)}"
            return "${s.take(3)}****${s.takeLast(4)}"
        }

        fun fromJson(o: JSONObject): ImageHostProfile {
            return ImageHostProfile(
                id = o.optCleanString("id"),
                name = o.optCleanString("name"),
                type = ImageHostProviderType.fromId(o.optCleanString("type")),
                endpoint = o.optCleanString("endpoint"),
                token = o.optCleanString("token"),
                accessKey = o.optCleanString("access_key", "accessKey"),
                bucketOrRepo = o.optCleanString("bucket_or_repo", "bucketOrRepo"),
                regionOrBranch = o.optCleanString("region_or_branch", "regionOrBranch"),
                pathPrefix = o.optCleanString("path_prefix", "pathPrefix"),
                customDomain = o.optCleanString("custom_domain", "customDomain"),
                fileField = o.optCleanString("file_field", "fileField", "file"),
                headersJson = o.optCleanString("headers_json", "headersJson"),
                extraFormJson = o.optCleanString("extra_form_json", "extraFormJson"),
                urlJsonPath = o.optCleanString("url_json_path", "urlJsonPath", "data.url"),
                deleteUrlJsonPath = o.optCleanString("delete_url_json_path", "deleteUrlJsonPath"),
                pathStyle = o.optCleanBoolean("path_style", "pathStyle", true),
            )
        }

        private fun extractHost(rawUrl: String): String {
            val clean = rawUrl.trim()
            if (clean.isEmpty()) return ""
            return try {
                val uri = URI(clean)
                val host = uri.host.orEmpty()
                if (host.isNotBlank()) {
                    if (uri.port > 0) "$host:${uri.port}" else host
                } else {
                    clean.removePrefix("https://").removePrefix("http://").substringBefore("/").take(32)
                }
            } catch (_: Exception) {
                clean.removePrefix("https://").removePrefix("http://").substringBefore("/").take(32)
            }
        }
    }
}

data class ExternalImageShareRecord(
    val id: String,
    val profileId: String,
    val profileName: String,
    val providerType: String,
    val libraryId: String = "",
    val itemId: String = "",
    val title: String = "",
    val url: String,
    val markdown: String,
    val html: String,
    val bbcode: String,
    val deleteUrl: String = "",
    val deleteToken: String = "",
    val thumbUrl: String = "",
    val isPrivate: Boolean = false,
    val createdAt: Long = System.currentTimeMillis(),
) {
    fun toJson(): JSONObject {
        return JSONObject()
            .put("id", id)
            .put("profile_id", profileId)
            .put("profile_name", profileName)
            .put("provider_type", providerType)
            .put("library_id", libraryId)
            .put("item_id", itemId)
            .put("title", title)
            .put("url", url)
            .put("markdown", markdown)
            .put("html", html)
            .put("bbcode", bbcode)
            .put("delete_url", deleteUrl)
            .put("delete_token", deleteToken)
            .put("thumb_url", thumbUrl)
            .put("is_private", isPrivate)
            .put("created_at", createdAt)
    }

    companion object {
        fun fromJson(o: JSONObject): ExternalImageShareRecord {
            return ExternalImageShareRecord(
                id = o.optCleanString("id"),
                profileId = o.optCleanString("profile_id", "profileId"),
                profileName = o.optCleanString("profile_name", "profileName"),
                providerType = o.optCleanString("provider_type", "providerType"),
                libraryId = o.optCleanString("library_id", "libraryId"),
                itemId = o.optCleanString("item_id", "itemId"),
                title = o.optCleanString("title"),
                url = o.optCleanString("url"),
                markdown = o.optCleanString("markdown"),
                html = o.optCleanString("html"),
                bbcode = o.optCleanString("bbcode"),
                deleteUrl = o.optCleanString("delete_url", "deleteUrl"),
                deleteToken = o.optCleanString("delete_token", "deleteToken"),
                thumbUrl = o.optCleanString("thumb_url", "thumbUrl"),
                isPrivate = o.optCleanBoolean("is_private", "isPrivate", false),
                createdAt = o.optCleanLong("created_at", "createdAt", System.currentTimeMillis()),
            )
        }
    }
}

data class ImageHostUploadResult(
    val ok: Boolean,
    val url: String = "",
    val deleteUrl: String = "",
    val deleteToken: String = "",
    val markdown: String = "",
    val html: String = "",
    val bbcode: String = "",
    val record: ExternalImageShareRecord? = null,
    val error: String = "",
)

data class ImageHostTestResult(
    val ok: Boolean,
    val message: String,
)
