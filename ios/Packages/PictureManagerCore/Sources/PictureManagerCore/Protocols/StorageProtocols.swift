import Foundation

/// Deterministic Keychain account keys for all sensitive credentials.
/// Never store these secrets in UserDefaults or emit them in logs.
public enum KeychainAccountKey {
    public static let apiToken = "pm.api_token"

    public static func aiProfileAPIKey(profileId: String) -> String {
        "pm.ai_profile.\(profileId).api_key"
    }

    public static func imageHostToken(profileId: String) -> String {
        "pm.image_host.\(profileId).token"
    }

    public static func imageHostAccessKey(profileId: String) -> String {
        "pm.image_host.\(profileId).access_key"
    }

    public static func imageHostHeadersJSON(profileId: String) -> String {
        "pm.image_host.\(profileId).headers_json"
    }
}

/// Abstract Keychain store protocol supporting both Security.framework (App + Keyboard Extension)
/// and `InMemoryKeychainStore` (unit tests and macOS `swift test`, zero `-34018` entitlement errors).
public protocol KeychainStoreProtocol: Sendable {
    func readString(account: String) async throws -> String?
    func writeString(_ value: String, account: String) async throws
    func delete(account: String) async throws
    /// True if a shared Keychain access group returned `errSecMissingEntitlement (-34018)`
    /// and the store safely fell back to the default app-private Keychain group.
    func isUsingFallbackDefaultAccessGroup() async -> Bool
    /// True if even the app-private Keychain returned `errSecMissingEntitlement (-34018)`
    /// and credentials are being persisted in the encrypted sandbox protected file vault.
    func isUsingProtectedFileVaultFallback() async -> Bool
}

public extension KeychainStoreProtocol {
    func isUsingProtectedFileVaultFallback() async -> Bool {
        false
    }
}

/// Shared actor-backed in-memory Keychain implementation for deterministic unit tests and previews.
public actor InMemoryKeychainStore: KeychainStoreProtocol {
    private var storage: [String: String]
    private var fallbackActive: Bool

    public init(initialValues: [String: String] = [:], fallbackActive: Bool = false) {
        self.storage = initialValues
        self.fallbackActive = fallbackActive
    }

    public func readString(account: String) async throws -> String? {
        storage[account]
    }

    public func writeString(_ value: String, account: String) async throws {
        storage[account] = value
    }

    public func delete(account: String) async throws {
        storage.removeValue(forKey: account)
    }

    public func isUsingFallbackDefaultAccessGroup() async -> Bool {
        fallbackActive
    }

    public func removeAll() {
        storage.removeAll()
    }
}

/// Preferences persistence protocol covering all 27 keys (`UserDefaults` + Keychain secrets).
public protocol PreferencesStoreProtocol: Sendable {
    func loadSnapshot() async -> AppPreferencesSnapshot

    // MARK: Server & Account Session
    func getServerUrl() async -> String
    func setServerUrl(_ url: String) async
    func getAPIToken() async -> String
    func setAPIToken(_ token: String) async
    func isConfigured() async -> Bool

    /// Saves account session and MUST clear `selectedFolders` and `SyncCacheStore`.
    func saveAccountSession(token: String, email: String, displayName: String, isOwner: Bool) async
    /// Clears account session and MUST clear `selectedFolders` and `SyncCacheStore`.
    func clearAccountSession() async

    // MARK: Search & Gallery Grid
    func getSelectedFolders() async -> [String]
    func setSelectedFolders(_ folders: [String]) async
    func getGalleryGridColumns() async -> Int
    func setGalleryGridColumns(_ cols: Int) async

    // MARK: Local Sync Whitelist & Filters
    func getSyncWhitelistFolders() async -> [String]
    func setSyncWhitelistFolders(_ folders: [String]) async
    func isAutoSyncEnabled() async -> Bool
    func setAutoSyncEnabled(_ enabled: Bool) async
    func isWifiOnlySync() async -> Bool
    func setWifiOnlySync(_ wifiOnly: Bool) async
    func isSyncImagesEnabled() async -> Bool
    func setSyncImagesEnabled(_ enabled: Bool) async
    func isSyncGifEnabled() async -> Bool
    func setSyncGifEnabled(_ enabled: Bool) async
    func isSyncVideoEnabled() async -> Bool
    func setSyncVideoEnabled(_ enabled: Bool) async
    func getSyncImageFormats() async -> Set<String>
    func setSyncImageFormats(_ formats: Set<String>) async
    func getSyncVideoFormats() async -> Set<String>
    func setSyncVideoFormats(_ formats: Set<String>) async

    // MARK: Auto-Clear Search (D2-A)
    func isAutoClearSearchEnabled() async -> Bool
    func setAutoClearSearchEnabled(_ enabled: Bool) async
    func isAutoClearOnChatSwitchEnabled() async -> Bool
    func setAutoClearOnChatSwitchEnabled(_ enabled: Bool) async
    func isAutoClearOnTimeoutEnabled() async -> Bool
    func setAutoClearOnTimeoutEnabled(_ enabled: Bool) async
    func getAutoClearSearchSeconds() async -> Int
    func setAutoClearSearchSeconds(_ seconds: Int) async

    // MARK: Post-Tagging Auto-Clean (D3-A)
    func isAutoCleanAfterTagEnabled() async -> Bool
    func setAutoCleanAfterTagEnabled(_ enabled: Bool) async
    func getAutoCleanMode() async -> AutoCleanMode
    func setAutoCleanMode(_ mode: AutoCleanMode) async
    func isAutoCleanRequireCloudArchive() async -> Bool
    func setAutoCleanRequireCloudArchive(_ required: Bool) async
    func isAutoCleanIncludeManual() async -> Bool
    func setAutoCleanIncludeManual(_ include: Bool) async
    func isAutoCleanUseSystemTrash() async -> Bool
    func setAutoCleanUseSystemTrash(_ enabled: Bool) async
    func getLastAutoCleanSummary() async -> String
    func setLastAutoCleanSummary(_ summary: String) async

    // MARK: Multi-Profile AI Deep Search
    func getAISearchProfiles() async -> [AISearchProfile]
    func getActiveAIProfileId() async -> String
    func setActiveAIProfileId(_ id: String) async
    func getActiveAIProfile() async -> AISearchProfile
    func saveAISearchProfile(_ profile: AISearchProfile, setActive: Bool) async -> AISearchProfile
    /// Refuses deletion when only 1 profile remains (returns `false`).
    func deleteAISearchProfile(id: String) async -> Bool

    // MARK: Download Album Preferences
    func getLastDownloadAlbum() async -> String
    func setLastDownloadAlbum(_ albumName: String) async
    func getCustomDownloadAlbums() async -> [String]
    func addCustomDownloadAlbum(_ albumName: String) async
    func removeCustomDownloadAlbum(_ albumName: String) async
}

/// Persisted local sync deduplication cache (`sync_cache.json`).
/// Key format: `<sortedTargetLibIdsCsv>|<PHAsset.localIdentifier>|<stableSize>|<modificationDateSec>`.
public protocol SyncCacheStoreProtocol: Sendable {
    func isSynced(scopedKey: String) async -> Bool
    /// Looks up a previously synced 64-char SHA-256 matching suffix `|<entryCacheKey>`.
    func syncedSha(forEntryCacheKey entryCacheKey: String) async -> String?
    func markSynced(scopedKey: String, sha256: String) async
    func clearAll() async
    func count() async -> Int
}

/// Persisted post-tagging cleanup receipt ledger (`autoclean_ledger.json`) keyed by 64-char lowercase `sha256`.
public protocol AutoCleanLedgerProtocol: Sendable {
    func allPendingReceipts() async -> [String: PendingCleanupEntry]
    func upsertReceipt(_ entry: PendingCleanupEntry) async
    func removeReceipts(sha256s: [String]) async
    func count() async -> Int
    func clearAll() async
}

/// Persisted Channel A temporary send album ledger (`temp_send_ledger.json`, D4-A).
public protocol TempSendLedgerProtocol: Sendable {
    func allEntries() async -> [TempSendEntry]
    func addEntries(_ entries: [TempSendEntry]) async
    func removeEntries(assetIdentifiers: [String]) async
    func clearAll() async
    func count() async -> Int
}

/// Persisted multi-image-host profiles & external share history store (`image_hosts.json` + Keychain secrets).
public protocol ImageHostStoreProtocol: Sendable {
    func getProfiles() async -> [ImageHostProfile]
    func getProfile(id: String) async -> ImageHostProfile?
    func getActiveProfileId() async -> String
    func setActiveProfileId(_ id: String) async
    func getActiveProfile() async -> ImageHostProfile?
    func saveProfile(_ profile: ImageHostProfile, setActive: Bool) async -> ImageHostProfile
    func deleteProfile(id: String) async -> [ImageHostProfile]

    /// Returns up to `limit` most recent external image host share records (FIFO capped at 500).
    func getExternalShares(limit: Int) async -> [ExternalShareRecord]
    func addExternalShare(_ record: ExternalShareRecord) async
    func removeExternalShare(id: String) async
    func clearExternalShares() async
}
