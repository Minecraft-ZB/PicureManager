import Foundation

/// App-wide constants shared between Main App, Keyboard Extension, and Core package.
public enum AppGroupConstants {
    public static let defaultBundleIdentifier = "com.qubaobao.picturemanager"
    public static let marketingVersion = "1.13.0"
    public static let displayVersion = "v1.13.0-multihost"
    public static let buildNumber = 44
    public static let backgroundSyncTaskSuffix = ".sync"

    /// Derives the shared App Group identifier (`group.<mainBundleId>`) from either
    /// the main app bundle ID or the `.keyboard` extension bundle ID.
    public static func appGroupIdentifier(bundleIdentifier: String = defaultBundleIdentifier) -> String {
        let base: String
        if bundleIdentifier.hasSuffix(".keyboard") {
            base = String(bundleIdentifier.dropLast(".keyboard".count))
        } else {
            base = bundleIdentifier
        }
        return "group.\(base)"
    }

    public static func backgroundSyncTaskIdentifier(bundleIdentifier: String = defaultBundleIdentifier) -> String {
        "\(bundleIdentifier)\(backgroundSyncTaskSuffix)"
    }
}

/// Canonical 27 preference keys aligned 1:1 with Android `Prefs.kt`.
public enum AppPreferencesKey: String, Sendable, CaseIterable {
    case serverUrl = "server_url"
    case apiToken = "api_token"
    case userEmail = "user_email"
    case userDisplayName = "user_display_name"
    case userIsOwner = "user_is_owner"
    case selectedFolders = "selected_folders"
    case galleryGridCols = "gallery_grid_cols"
    case syncWhitelistFolders = "sync_whitelist_folders"
    case autoSyncEnabled = "auto_sync_enabled"
    case wifiOnlySync = "wifi_only_sync"
    case syncImagesEnabled = "sync_images_enabled"
    case syncGifEnabled = "sync_gif_enabled"
    case syncVideoEnabled = "sync_video_enabled"
    case syncImageFormats = "sync_image_formats"
    case syncVideoFormats = "sync_video_formats"
    case bubbleY = "bubble_y"
    case autoClearSearchEnabled = "auto_clear_search_enabled"
    case autoClearOnChatSwitch = "auto_clear_on_chat_switch"
    case autoClearOnTimeout = "auto_clear_on_timeout"
    case autoClearSearchSeconds = "auto_clear_search_seconds"
    case autoCleanAfterTagEnabled = "auto_clean_after_tag_enabled"
    case autoCleanMode = "auto_clean_mode"
    case autoCleanRequireCloudArchive = "auto_clean_require_cloud_archive"
    case autoCleanIncludeManual = "auto_clean_include_manual"
    case autoCleanUseSystemTrash = "auto_clean_use_system_trash"
    case lastAutoCleanSummary = "last_auto_clean_summary"
    case aiSearchProfilesJson = "ai_search_profiles_json"
    case activeAIProfileId = "active_ai_profile_id"
    case lastDownloadRelPath = "last_download_rel_path"
    case customDownloadDirs = "custom_download_dirs"
}

/// Auto-clean mode (`hide` vs `delete`; iOS D3-A performs single-prompt PhotoKit batch deletion into Recently Deleted).
public enum AutoCleanMode: String, Sendable, Codable, Hashable, CaseIterable {
    case hide = "hide"
    case delete = "delete"
}

/// Six auto-clear timeout presets matching `SettingsView` (`5s / 10s / 30s / 60s / 3min / Custom`).
public enum AutoClearTimeoutPreset: Int, Sendable, Codable, Hashable, CaseIterable, Identifiable {
    case fiveSeconds = 5
    case tenSeconds = 10
    case thirtySeconds = 30
    case sixtySeconds = 60
    case threeMinutes = 180
    case custom = -1

    public static let minSeconds = 1
    public static let maxSeconds = 3600
    public static let defaultSeconds = 10

    public var id: Int { rawValue }

    public var label: String {
        switch self {
        case .fiveSeconds:
            return "5秒"
        case .tenSeconds:
            return "10秒"
        case .thirtySeconds:
            return "30秒"
        case .sixtySeconds:
            return "60秒"
        case .threeMinutes:
            return "3分钟"
        case .custom:
            return "自定义"
        }
    }

    public static func clampSeconds(_ raw: Int) -> Int {
        min(maxSeconds, max(minSeconds, raw))
    }

    public static func matchingPreset(for seconds: Int) -> AutoClearTimeoutPreset {
        AutoClearTimeoutPreset(rawValue: seconds) ?? .custom
    }

    public static func formatSeconds(_ seconds: Int) -> String {
        let clamped = clampSeconds(seconds)
        if clamped >= 60 && clamped % 60 == 0 {
            return "\(clamped / 60) 分钟"
        }
        return "\(clamped) 秒"
    }
}

/// Media format sets, sync limits, and normalization helpers strictly matching `LocalSyncManager.kt` and `Prefs.kt`.
public enum MediaFormatSets {
    /// 6 supported static image format buckets.
    public static let allImageFormats: [String] = ["jpg", "png", "webp", "heic", "bmp", "avif"]
    /// "仅常用" quick preset in SyncCenter.
    public static let commonImageFormats: [String] = ["jpg", "png", "heic"]
    /// 4 supported video format buckets.
    public static let allVideoFormats: [String] = ["mp4", "mov", "mkv", "webm"]
    /// Video containers rejected by PhotoKit (`PHPhotosErrorDomain Code=3302`), exported losslessly to Files app.
    public static let photoKitUnsupportedVideoFormats: Set<String> = ["mkv", "webm"]

    public static let maxUploadBytes: Int64 = 12 * 1024 * 1024 * 1024 // 12 GiB
    public static let chunkedUploadThresholdBytes: Int64 = 32 * 1024 * 1024 // 32 MiB
    public static let defaultChunkSizeBytes: Int = 16 * 1024 * 1024 // 16 MiB
    public static let tempSendAlbumName = "QuBaoBaoSend"
    public static let hiddenVaultName = ".QuBaoBaoHidden"
    public static let defaultDownloadAlbumName = "QuBaoBao"
    public static let excludedFolderNames: Set<String> = [tempSendAlbumName, hiddenVaultName]

    /// Normalizes a raw filename/MIME into one of the 6 static image buckets or `"gif"`.
    public static func resolveNormalizedImageExt(filename: String, mimeType: String) -> String {
        let lowerName = filename.lowercased()
        let rawExt: String
        if let dot = lowerName.lastIndex(of: ".") {
            rawExt = String(lowerName[lowerName.index(after: dot)...])
        } else {
            rawExt = ""
        }
        let mime = mimeType.lowercased().split(separator: ";").first.map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if rawExt == "jpg" || rawExt == "jpeg" || mime == "image/jpeg" || mime == "image/jpg" { return "jpg" }
        if rawExt == "png" || mime == "image/png" { return "png" }
        if rawExt == "webp" || mime == "image/webp" { return "webp" }
        if rawExt == "heic" || rawExt == "heif" || mime == "image/heic" || mime == "image/heif" { return "heic" }
        if rawExt == "bmp" || mime == "image/bmp" { return "bmp" }
        if rawExt == "avif" || mime == "image/avif" { return "avif" }
        if rawExt == "gif" || mime == "image/gif" { return "gif" }
        return rawExt
    }

    /// Normalizes a raw filename/MIME into one of the 4 video buckets (`mp4`, `mov`, `mkv`, `webm`).
    public static func resolveNormalizedVideoExt(filename: String, mimeType: String) -> String {
        let lowerName = filename.lowercased()
        let rawExt: String
        if let dot = lowerName.lastIndex(of: ".") {
            rawExt = String(lowerName[lowerName.index(after: dot)...])
        } else {
            rawExt = ""
        }
        let mime = mimeType.lowercased().split(separator: ";").first.map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if rawExt == "mp4" || rawExt == "m4v" || rawExt == "3gp"
            || mime == "video/mp4" || mime == "video/x-m4v" || mime == "video/3gpp" {
            return "mp4"
        }
        if rawExt == "mov" || mime == "video/quicktime" { return "mov" }
        if rawExt == "mkv" || mime == "video/x-matroska" { return "mkv" }
        if rawExt == "webm" || mime == "video/webm" { return "webm" }
        return rawExt
    }

    /// Evaluates whether a local file passes the user's 3-type + format whitelist filter.
    public static func matchesUserFormatFilter(
        allowImages: Bool,
        allowGif: Bool,
        allowVideo: Bool,
        allowedImageExts: Set<String>,
        allowedVideoExts: Set<String>,
        filename: String,
        mimeType: String,
        isVideo: Bool
    ) -> Bool {
        if isVideo {
            guard allowVideo && !allowedVideoExts.isEmpty else { return false }
            let ext = resolveNormalizedVideoExt(filename: filename, mimeType: mimeType)
            return allowedVideoExts.contains(ext)
        }
        let ext = resolveNormalizedImageExt(filename: filename, mimeType: mimeType)
        if ext == "gif" {
            return allowGif
        }
        guard allowImages && !allowedImageExts.isEmpty else { return false }
        return allowedImageExts.contains(ext)
    }

    /// Returns true if a local folder name must be unconditionally excluded from sync & download selection.
    public static func isExcludedFolderName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.hasPrefix(".") {
            return true
        }
        return excludedFolderNames.contains { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
    }
}

/// Complete immutable snapshot covering all 27 preferences keys and exact defaults (`audit_api_data.md §4.1`).
public struct AppPreferencesSnapshot: Sendable, Codable, Hashable {
    public var serverUrl: String
    public var apiToken: String
    public var userEmail: String
    public var userDisplayName: String
    public var userIsOwner: Bool
    public var selectedFolders: [String]
    public var galleryGridCols: Int
    public var syncWhitelistFolders: [String]
    public var autoSyncEnabled: Bool
    public var wifiOnlySync: Bool
    public var syncImagesEnabled: Bool
    public var syncGifEnabled: Bool
    public var syncVideoEnabled: Bool
    public var syncImageFormats: Set<String>
    public var syncVideoFormats: Set<String>
    public var bubbleY: Int
    public var autoClearSearchEnabled: Bool
    public var autoClearOnChatSwitch: Bool
    public var autoClearOnTimeout: Bool
    public var autoClearSearchSeconds: Int
    public var autoCleanAfterTagEnabled: Bool
    public var autoCleanMode: AutoCleanMode
    public var autoCleanRequireCloudArchive: Bool
    public var autoCleanIncludeManual: Bool
    public var autoCleanUseSystemTrash: Bool
    public var lastAutoCleanSummary: String
    public var aiSearchProfiles: [AISearchProfile]
    public var activeAIProfileId: String
    public var lastDownloadAlbum: String
    public var customDownloadAlbums: [String]

    public init(
        serverUrl: String = "",
        apiToken: String = "",
        userEmail: String = "",
        userDisplayName: String = "",
        userIsOwner: Bool = false,
        selectedFolders: [String] = [],
        galleryGridCols: Int = 3,
        syncWhitelistFolders: [String] = [],
        autoSyncEnabled: Bool = false,
        wifiOnlySync: Bool = true,
        syncImagesEnabled: Bool = true,
        syncGifEnabled: Bool = true,
        syncVideoEnabled: Bool = true,
        syncImageFormats: Set<String> = Set(MediaFormatSets.allImageFormats),
        syncVideoFormats: Set<String> = Set(MediaFormatSets.allVideoFormats),
        bubbleY: Int = 0,
        autoClearSearchEnabled: Bool = true,
        autoClearOnChatSwitch: Bool = false,
        autoClearOnTimeout: Bool = true,
        autoClearSearchSeconds: Int = AutoClearTimeoutPreset.defaultSeconds,
        autoCleanAfterTagEnabled: Bool = false,
        autoCleanMode: AutoCleanMode = .delete,
        autoCleanRequireCloudArchive: Bool = true,
        autoCleanIncludeManual: Bool = false,
        autoCleanUseSystemTrash: Bool = true,
        lastAutoCleanSummary: String = "",
        aiSearchProfiles: [AISearchProfile] = [.defaultBuiltin],
        activeAIProfileId: String = AISearchProfile.builtinGeminiWebId,
        lastDownloadAlbum: String = MediaFormatSets.defaultDownloadAlbumName,
        customDownloadAlbums: [String] = []
    ) {
        self.serverUrl = Self.normalizeServerURL(serverUrl)
        self.apiToken = apiToken.trimmingCharacters(in: .whitespacesAndNewlines)
        self.userEmail = userEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        self.userDisplayName = userDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.userIsOwner = userIsOwner
        self.selectedFolders = selectedFolders
        self.galleryGridCols = min(5, max(2, galleryGridCols))
        self.syncWhitelistFolders = syncWhitelistFolders
        self.autoSyncEnabled = autoSyncEnabled
        self.wifiOnlySync = wifiOnlySync
        self.syncImagesEnabled = syncImagesEnabled
        self.syncGifEnabled = syncGifEnabled
        self.syncVideoEnabled = syncVideoEnabled
        self.syncImageFormats = syncImageFormats
        self.syncVideoFormats = syncVideoFormats
        self.bubbleY = bubbleY
        self.autoClearSearchEnabled = autoClearSearchEnabled
        self.autoClearOnChatSwitch = autoClearOnChatSwitch
        self.autoClearOnTimeout = autoClearOnTimeout
        self.autoClearSearchSeconds = AutoClearTimeoutPreset.clampSeconds(autoClearSearchSeconds)
        self.autoCleanAfterTagEnabled = autoCleanAfterTagEnabled
        self.autoCleanMode = autoCleanMode
        self.autoCleanRequireCloudArchive = autoCleanRequireCloudArchive
        self.autoCleanIncludeManual = autoCleanIncludeManual
        self.autoCleanUseSystemTrash = autoCleanUseSystemTrash
        self.lastAutoCleanSummary = lastAutoCleanSummary
        self.aiSearchProfiles = aiSearchProfiles.isEmpty ? [.defaultBuiltin] : aiSearchProfiles
        self.activeAIProfileId = activeAIProfileId
        self.lastDownloadAlbum = lastDownloadAlbum.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? MediaFormatSets.defaultDownloadAlbumName
            : lastDownloadAlbum.trimmingCharacters(in: .whitespacesAndNewlines)
        self.customDownloadAlbums = customDownloadAlbums
    }

    public static let `default` = AppPreferencesSnapshot()

    public var normalizedServerUrl: String {
        Self.normalizeServerURL(serverUrl)
    }

    /// Mirrors Android `Prefs.isConfigured()`: `serverUrl.startsWith("http") && apiToken.length >= 8`.
    public var isConfigured: Bool {
        normalizedServerUrl.hasPrefix("http") && apiToken.trimmingCharacters(in: .whitespacesAndNewlines).count >= 8
    }

    public var activeAIProfile: AISearchProfile {
        aiSearchProfiles.first { $0.id == activeAIProfileId }
            ?? aiSearchProfiles.first
            ?? .defaultBuiltin
    }

    public static func normalizeServerURL(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed
    }
}

/// iOS Release update metadata parsed from GitHub Releases API (D5-A).
public struct AppUpdateInfo: Sendable, Codable, Hashable {
    public let available: Bool
    public let latestVersion: String
    public let tagName: String
    public let releaseNotes: String
    public let downloadUrl: String
    public let releasePageUrl: String
    public let assetName: String
    public let assetSizeBytes: Int64
    public let publishedAt: String

    public init(
        available: Bool = false,
        latestVersion: String = "",
        tagName: String = "",
        releaseNotes: String = "",
        downloadUrl: String = "",
        releasePageUrl: String = "",
        assetName: String = "",
        assetSizeBytes: Int64 = 0,
        publishedAt: String = ""
    ) {
        self.available = available
        self.latestVersion = latestVersion
        self.tagName = tagName
        self.releaseNotes = releaseNotes
        self.downloadUrl = downloadUrl
        self.releasePageUrl = releasePageUrl
        self.assetName = assetName
        self.assetSizeBytes = assetSizeBytes
        self.publishedAt = publishedAt
    }

    public static let none = AppUpdateInfo(available: false)
}
