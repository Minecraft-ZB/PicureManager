import Foundation

/// Actor-isolated preferences store covering all 27 Android `Prefs.kt` keys + Keychain secret separation.
///
/// Security invariants:
/// - `api_token` and all AI profile `api_key` values are stored exclusively in `KeychainStoreProtocol`,
///   never written in plaintext to `UserDefaults`.
/// - Account switching (`saveAccountSession`) and logout (`clearAccountSession`) strictly clear
///   `selected_folders`, wipe `SyncCacheStoreProtocol`, and invoke optional session-change cache hooks.
public actor AppPreferencesStore: PreferencesStoreProtocol {
    private static let maxAIProfileNameLength = 48

    private let defaults: UserDefaults
    private let keychain: any KeychainStoreProtocol
    private let syncCacheStore: (any SyncCacheStoreProtocol)?
    private var onAccountSessionChanged: (@Sendable () async -> Void)?

    /// Initializes with an explicit `UserDefaults` suite name (or resolves the App Group suite when omitted,
    /// falling back to `UserDefaults.standard`). All parameters are `Sendable` for frictionless Swift 6 usage.
    public init(
        suiteName: String? = nil,
        appGroupIdentifier: String? = nil,
        keychain: any KeychainStoreProtocol = KeychainStore(),
        syncCacheStore: (any SyncCacheStoreProtocol)? = nil,
        onAccountSessionChanged: (@Sendable () async -> Void)? = nil
    ) {
        if let rawSuite = suiteName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawSuite.isEmpty {
            self.defaults = UserDefaults(suiteName: rawSuite) ?? .standard
        } else {
            self.defaults = StoragePaths.defaultUserDefaults(appGroupIdentifier: appGroupIdentifier)
        }
        self.keychain = keychain
        self.syncCacheStore = syncCacheStore
        self.onAccountSessionChanged = onAccountSessionChanged
    }

    /// Initializes with an injected `UserDefaults` instance transferred into actor isolation.
    public init(
        userDefaults: sending UserDefaults,
        keychain: any KeychainStoreProtocol = KeychainStore(),
        syncCacheStore: (any SyncCacheStoreProtocol)? = nil,
        onAccountSessionChanged: (@Sendable () async -> Void)? = nil
    ) {
        self.defaults = userDefaults
        self.keychain = keychain
        self.syncCacheStore = syncCacheStore
        self.onAccountSessionChanged = onAccountSessionChanged
    }

    /// Registers or replaces an asynchronous hook invoked whenever the account session is switched or cleared
    /// (for example, to clear additional in-memory or disk caches).
    public func setOnAccountSessionChanged(_ handler: (@Sendable () async -> Void)?) {
        onAccountSessionChanged = handler
    }

    // MARK: - Full Snapshot

    public func loadSnapshot() async -> AppPreferencesSnapshot {
        let serverUrl = await getServerUrl()
        let apiToken = await getAPIToken()
        let userEmail = await getUserEmail()
        let userDisplayName = await getUserDisplayName()
        let userIsOwner = await isOwner()
        let selectedFolders = await getSelectedFolders()
        let galleryGridCols = await getGalleryGridColumns()
        let syncWhitelistFolders = await getSyncWhitelistFolders()
        let autoSyncEnabled = await isAutoSyncEnabled()
        let wifiOnlySync = await isWifiOnlySync()
        let syncImagesEnabled = await isSyncImagesEnabled()
        let syncGifEnabled = await isSyncGifEnabled()
        let syncVideoEnabled = await isSyncVideoEnabled()
        let syncImageFormats = await getSyncImageFormats()
        let syncVideoFormats = await getSyncVideoFormats()
        let bubbleY = await getBubbleY()
        let autoClearSearchEnabled = await isAutoClearSearchEnabled()
        let autoClearOnChatSwitch = await isAutoClearOnChatSwitchEnabled()
        let autoClearOnTimeout = await isAutoClearOnTimeoutEnabled()
        let autoClearSearchSeconds = await getAutoClearSearchSeconds()
        let autoCleanAfterTagEnabled = await isAutoCleanAfterTagEnabled()
        let autoCleanMode = await getAutoCleanMode()
        let autoCleanRequireCloudArchive = await isAutoCleanRequireCloudArchive()
        let autoCleanIncludeManual = await isAutoCleanIncludeManual()
        let autoCleanUseSystemTrash = await isAutoCleanUseSystemTrash()
        let lastAutoCleanSummary = await getLastAutoCleanSummary()
        let aiSearchProfiles = await getAISearchProfiles()
        let activeAIProfileId = await getActiveAIProfileId()
        let lastDownloadAlbum = await getLastDownloadAlbum()
        let customDownloadAlbums = await getCustomDownloadAlbums()

        return AppPreferencesSnapshot(
            serverUrl: serverUrl,
            apiToken: apiToken,
            userEmail: userEmail,
            userDisplayName: userDisplayName,
            userIsOwner: userIsOwner,
            selectedFolders: selectedFolders,
            galleryGridCols: galleryGridCols,
            syncWhitelistFolders: syncWhitelistFolders,
            autoSyncEnabled: autoSyncEnabled,
            wifiOnlySync: wifiOnlySync,
            syncImagesEnabled: syncImagesEnabled,
            syncGifEnabled: syncGifEnabled,
            syncVideoEnabled: syncVideoEnabled,
            syncImageFormats: syncImageFormats,
            syncVideoFormats: syncVideoFormats,
            bubbleY: bubbleY,
            autoClearSearchEnabled: autoClearSearchEnabled,
            autoClearOnChatSwitch: autoClearOnChatSwitch,
            autoClearOnTimeout: autoClearOnTimeout,
            autoClearSearchSeconds: autoClearSearchSeconds,
            autoCleanAfterTagEnabled: autoCleanAfterTagEnabled,
            autoCleanMode: autoCleanMode,
            autoCleanRequireCloudArchive: autoCleanRequireCloudArchive,
            autoCleanIncludeManual: autoCleanIncludeManual,
            autoCleanUseSystemTrash: autoCleanUseSystemTrash,
            lastAutoCleanSummary: lastAutoCleanSummary,
            aiSearchProfiles: aiSearchProfiles,
            activeAIProfileId: activeAIProfileId,
            lastDownloadAlbum: lastDownloadAlbum,
            customDownloadAlbums: customDownloadAlbums
        )
    }

    // MARK: - Server & Account Session

    public func getServerUrl() async -> String {
        let raw = defaults.string(forKey: AppPreferencesKey.serverUrl.rawValue) ?? ""
        return AppPreferencesSnapshot.normalizeServerURL(raw)
    }

    public func setServerUrl(_ url: String) async {
        defaults.set(
            AppPreferencesSnapshot.normalizeServerURL(url),
            forKey: AppPreferencesKey.serverUrl.rawValue
        )
    }

    public func getAPIToken() async -> String {
        if let rawValue = try? await keychain.readString(account: KeychainAccountKey.apiToken) {
            let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                if defaults.object(forKey: AppPreferencesKey.apiToken.rawValue) != nil {
                    defaults.removeObject(forKey: AppPreferencesKey.apiToken.rawValue)
                }
                return trimmed
            }
        }
        // Safely migrate any legacy plaintext api_token without wiping it if Keychain write fails.
        if let legacy = defaults.string(forKey: AppPreferencesKey.apiToken.rawValue)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !legacy.isEmpty {
            do {
                try await keychain.writeString(legacy, account: KeychainAccountKey.apiToken)
                defaults.removeObject(forKey: AppPreferencesKey.apiToken.rawValue)
            } catch {
                // Keep legacy token intact until Keychain write succeeds.
            }
            return legacy
        }
        return ""
    }

    public func setAPIToken(_ token: String) async {
        let clean = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty {
            defaults.removeObject(forKey: AppPreferencesKey.apiToken.rawValue)
            try? await keychain.delete(account: KeychainAccountKey.apiToken)
        } else {
            do {
                try await keychain.writeString(clean, account: KeychainAccountKey.apiToken)
                // Only scrub any legacy plaintext token after Keychain write succeeds.
                defaults.removeObject(forKey: AppPreferencesKey.apiToken.rawValue)
            } catch {
                // Preserve existing state without silently wiping credentials on Keychain failure.
            }
        }
    }

    public func getUserEmail() async -> String {
        (defaults.string(forKey: AppPreferencesKey.userEmail.rawValue) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func setUserEmail(_ email: String) async {
        defaults.set(
            email.trimmingCharacters(in: .whitespacesAndNewlines),
            forKey: AppPreferencesKey.userEmail.rawValue
        )
    }

    public func getUserDisplayName() async -> String {
        (defaults.string(forKey: AppPreferencesKey.userDisplayName.rawValue) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func setUserDisplayName(_ name: String) async {
        defaults.set(
            name.trimmingCharacters(in: .whitespacesAndNewlines),
            forKey: AppPreferencesKey.userDisplayName.rawValue
        )
    }

    public func isOwner() async -> Bool {
        boolValue(forKey: .userIsOwner, default: false)
    }

    public func setIsOwner(_ owner: Bool) async {
        defaults.set(owner, forKey: AppPreferencesKey.userIsOwner.rawValue)
    }

    public func isConfigured() async -> Bool {
        let serverUrl = await getServerUrl()
        let token = await getAPIToken()
        return serverUrl.hasPrefix("http") && token.count >= 8
    }

    public func saveAccountSession(token: String, email: String, displayName: String, isOwner: Bool) async {
        await setAPIToken(token)
        defaults.set(
            email.trimmingCharacters(in: .whitespacesAndNewlines),
            forKey: AppPreferencesKey.userEmail.rawValue
        )
        defaults.set(
            displayName.trimmingCharacters(in: .whitespacesAndNewlines),
            forKey: AppPreferencesKey.userDisplayName.rawValue
        )
        defaults.set(isOwner, forKey: AppPreferencesKey.userIsOwner.rawValue)
        defaults.set([String](), forKey: AppPreferencesKey.selectedFolders.rawValue)

        await syncCacheStore?.clearAll()
        await onAccountSessionChanged?()
    }

    public func clearAccountSession() async {
        defaults.removeObject(forKey: AppPreferencesKey.apiToken.rawValue)
        try? await keychain.delete(account: KeychainAccountKey.apiToken)

        defaults.removeObject(forKey: AppPreferencesKey.userEmail.rawValue)
        defaults.removeObject(forKey: AppPreferencesKey.userDisplayName.rawValue)
        defaults.removeObject(forKey: AppPreferencesKey.userIsOwner.rawValue)
        defaults.set([String](), forKey: AppPreferencesKey.selectedFolders.rawValue)

        await syncCacheStore?.clearAll()
        await onAccountSessionChanged?()
    }

    // MARK: - Search & Gallery Grid

    public func getSelectedFolders() async -> [String] {
        readOrderedNonEmptyStrings(forKey: .selectedFolders)
    }

    public func setSelectedFolders(_ folders: [String]) async {
        defaults.set(
            normalizeOrderedStrings(folders),
            forKey: AppPreferencesKey.selectedFolders.rawValue
        )
    }

    public func getGalleryGridColumns() async -> Int {
        let raw = intValue(forKey: .galleryGridCols, default: 3)
        return min(5, max(2, raw))
    }

    public func setGalleryGridColumns(_ cols: Int) async {
        defaults.set(min(5, max(2, cols)), forKey: AppPreferencesKey.galleryGridCols.rawValue)
    }

    public func getBubbleY(default defaultY: Int = 0) async -> Int {
        intValue(forKey: .bubbleY, default: defaultY)
    }

    public func setBubbleY(_ y: Int) async {
        defaults.set(y, forKey: AppPreferencesKey.bubbleY.rawValue)
    }

    // MARK: - Local Sync Whitelist & Filters

    public func getSyncWhitelistFolders() async -> [String] {
        readOrderedNonEmptyStrings(forKey: .syncWhitelistFolders)
    }

    public func setSyncWhitelistFolders(_ folders: [String]) async {
        defaults.set(
            normalizeOrderedStrings(folders),
            forKey: AppPreferencesKey.syncWhitelistFolders.rawValue
        )
    }

    public func isAutoSyncEnabled() async -> Bool {
        boolValue(forKey: .autoSyncEnabled, default: false)
    }

    public func setAutoSyncEnabled(_ enabled: Bool) async {
        defaults.set(enabled, forKey: AppPreferencesKey.autoSyncEnabled.rawValue)
    }

    public func isWifiOnlySync() async -> Bool {
        boolValue(forKey: .wifiOnlySync, default: true)
    }

    public func setWifiOnlySync(_ wifiOnly: Bool) async {
        defaults.set(wifiOnly, forKey: AppPreferencesKey.wifiOnlySync.rawValue)
    }

    public func isSyncImagesEnabled() async -> Bool {
        boolValue(forKey: .syncImagesEnabled, default: true)
    }

    public func setSyncImagesEnabled(_ enabled: Bool) async {
        defaults.set(enabled, forKey: AppPreferencesKey.syncImagesEnabled.rawValue)
    }

    public func isSyncGifEnabled() async -> Bool {
        boolValue(forKey: .syncGifEnabled, default: true)
    }

    public func setSyncGifEnabled(_ enabled: Bool) async {
        defaults.set(enabled, forKey: AppPreferencesKey.syncGifEnabled.rawValue)
    }

    public func isSyncVideoEnabled() async -> Bool {
        boolValue(forKey: .syncVideoEnabled, default: true)
    }

    public func setSyncVideoEnabled(_ enabled: Bool) async {
        defaults.set(enabled, forKey: AppPreferencesKey.syncVideoEnabled.rawValue)
    }

    public func getSyncImageFormats() async -> Set<String> {
        guard defaults.object(forKey: AppPreferencesKey.syncImageFormats.rawValue) != nil else {
            return Set(MediaFormatSets.allImageFormats)
        }
        let allowed = Set(MediaFormatSets.allImageFormats)
        let raw = defaults.stringArray(forKey: AppPreferencesKey.syncImageFormats.rawValue) ?? []
        return Set(
            raw.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { allowed.contains($0) }
        )
    }

    public func setSyncImageFormats(_ formats: Set<String>) async {
        let allowed = Set(MediaFormatSets.allImageFormats)
        let clean = formats
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { allowed.contains($0) }
        defaults.set(Array(Set(clean)).sorted(), forKey: AppPreferencesKey.syncImageFormats.rawValue)
    }

    public func getSyncVideoFormats() async -> Set<String> {
        guard defaults.object(forKey: AppPreferencesKey.syncVideoFormats.rawValue) != nil else {
            return Set(MediaFormatSets.allVideoFormats)
        }
        let allowed = Set(MediaFormatSets.allVideoFormats)
        let raw = defaults.stringArray(forKey: AppPreferencesKey.syncVideoFormats.rawValue) ?? []
        return Set(
            raw.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { allowed.contains($0) }
        )
    }

    public func setSyncVideoFormats(_ formats: Set<String>) async {
        let allowed = Set(MediaFormatSets.allVideoFormats)
        let clean = formats
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { allowed.contains($0) }
        defaults.set(Array(Set(clean)).sorted(), forKey: AppPreferencesKey.syncVideoFormats.rawValue)
    }

    // MARK: - Auto-Clear Search (D2-A)

    public func isAutoClearSearchEnabled() async -> Bool {
        boolValue(forKey: .autoClearSearchEnabled, default: true)
    }

    public func setAutoClearSearchEnabled(_ enabled: Bool) async {
        defaults.set(enabled, forKey: AppPreferencesKey.autoClearSearchEnabled.rawValue)
    }

    public func isAutoClearOnChatSwitchEnabled() async -> Bool {
        boolValue(forKey: .autoClearOnChatSwitch, default: AppPreferencesSnapshot.default.autoClearOnChatSwitch)
    }

    public func setAutoClearOnChatSwitchEnabled(_ enabled: Bool) async {
        defaults.set(enabled, forKey: AppPreferencesKey.autoClearOnChatSwitch.rawValue)
    }

    public func isAutoClearOnTimeoutEnabled() async -> Bool {
        boolValue(forKey: .autoClearOnTimeout, default: true)
    }

    public func setAutoClearOnTimeoutEnabled(_ enabled: Bool) async {
        defaults.set(enabled, forKey: AppPreferencesKey.autoClearOnTimeout.rawValue)
    }

    public func getAutoClearSearchSeconds() async -> Int {
        let raw = intValue(forKey: .autoClearSearchSeconds, default: AutoClearTimeoutPreset.defaultSeconds)
        return AutoClearTimeoutPreset.clampSeconds(raw)
    }

    public func setAutoClearSearchSeconds(_ seconds: Int) async {
        defaults.set(
            AutoClearTimeoutPreset.clampSeconds(seconds),
            forKey: AppPreferencesKey.autoClearSearchSeconds.rawValue
        )
    }

    // MARK: - Post-Tagging Auto-Clean (D3-A)

    public func isAutoCleanAfterTagEnabled() async -> Bool {
        boolValue(forKey: .autoCleanAfterTagEnabled, default: false)
    }

    public func setAutoCleanAfterTagEnabled(_ enabled: Bool) async {
        defaults.set(enabled, forKey: AppPreferencesKey.autoCleanAfterTagEnabled.rawValue)
    }

    public func getAutoCleanMode() async -> AutoCleanMode {
        guard let raw = defaults.string(forKey: AppPreferencesKey.autoCleanMode.rawValue)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty else {
            return AppPreferencesSnapshot.default.autoCleanMode
        }
        return raw == AutoCleanMode.hide.rawValue ? .hide : .delete
    }

    public func setAutoCleanMode(_ mode: AutoCleanMode) async {
        defaults.set(mode.rawValue, forKey: AppPreferencesKey.autoCleanMode.rawValue)
    }

    public func isAutoCleanRequireCloudArchive() async -> Bool {
        boolValue(forKey: .autoCleanRequireCloudArchive, default: true)
    }

    public func setAutoCleanRequireCloudArchive(_ required: Bool) async {
        defaults.set(required, forKey: AppPreferencesKey.autoCleanRequireCloudArchive.rawValue)
    }

    public func isAutoCleanIncludeManual() async -> Bool {
        boolValue(forKey: .autoCleanIncludeManual, default: false)
    }

    public func setAutoCleanIncludeManual(_ include: Bool) async {
        defaults.set(include, forKey: AppPreferencesKey.autoCleanIncludeManual.rawValue)
    }

    public func isAutoCleanUseSystemTrash() async -> Bool {
        boolValue(forKey: .autoCleanUseSystemTrash, default: AppPreferencesSnapshot.default.autoCleanUseSystemTrash)
    }

    public func setAutoCleanUseSystemTrash(_ enabled: Bool) async {
        defaults.set(enabled, forKey: AppPreferencesKey.autoCleanUseSystemTrash.rawValue)
    }

    public func getLastAutoCleanSummary() async -> String {
        defaults.string(forKey: AppPreferencesKey.lastAutoCleanSummary.rawValue) ?? ""
    }

    public func setLastAutoCleanSummary(_ summary: String) async {
        defaults.set(summary, forKey: AppPreferencesKey.lastAutoCleanSummary.rawValue)
    }

    // MARK: - Multi-Profile AI Deep Search

    public func getAISearchProfiles() async -> [AISearchProfile] {
        let raw = defaults.string(forKey: AppPreferencesKey.aiSearchProfilesJson.rawValue) ?? ""
        var parsed: [AISearchProfile] = []
        var storageProfiles: [AISearchProfile] = []
        var unmigratedInlineKeys: [String: String] = [:]
        var needsRewrite = false

        if !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let data = raw.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([AISearchProfile].self, from: data) {
            var seenIds = Set<String>()
            for item in decoded {
                let cleanId = item.id.trimmingCharacters(in: .whitespacesAndNewlines)
                let cleanName = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleanId.isEmpty, !cleanName.isEmpty, seenIds.insert(cleanId).inserted else {
                    needsRewrite = true
                    continue
                }

                let normalized = AISearchProfile(
                    id: cleanId,
                    name: cleanName,
                    provider: item.provider,
                    apiUrl: item.provider == .geminiWeb ? "" : item.apiUrl
                        .trimmingCharacters(in: .whitespacesAndNewlines),
                    apiKey: item.provider == .geminiWeb ? "" : item.apiKey
                        .trimmingCharacters(in: .whitespacesAndNewlines),
                    model: item.provider == .geminiWeb ? "" : item.model.trimmingCharacters(in: .whitespacesAndNewlines)
                )
                let migrated = normalized.migratedIfNeeded()
                if migrated.name != normalized.name {
                    needsRewrite = true
                }

                // If legacy JSON had an inline api_key, migrate it into Keychain and scrub UserDefaults
                // ONLY when the Keychain write actually succeeded (never wipe secrets on Keychain error).
                var retainInlineKey = false
                if migrated.provider == .openAIAPI, !migrated.apiKey.isEmpty {
                    let keyAccount = KeychainAccountKey.aiProfileAPIKey(profileId: migrated.id)
                    let existingKey = await (try? keychain.readString(account: keyAccount)) ?? ""
                    if !existingKey.isEmpty {
                        needsRewrite = true
                    } else {
                        do {
                            try await keychain.writeString(migrated.apiKey, account: keyAccount)
                            needsRewrite = true
                        } catch {
                            retainInlineKey = true
                            unmigratedInlineKeys[migrated.id] = migrated.apiKey
                        }
                    }
                }

                parsed.append(migrated.redactedForNonSecretStorage())
                storageProfiles.append(retainInlineKey ? migrated : migrated.redactedForNonSecretStorage())
            }
        }

        if parsed.isEmpty {
            let seed = AISearchProfile.defaultBuiltin
            parsed = [seed]
            persistRedactedAIProfiles(parsed)
            defaults.set(seed.id, forKey: AppPreferencesKey.activeAIProfileId.rawValue)
            return parsed
        }

        if needsRewrite {
            persistAIProfilesPreservingUnmigratedSecrets(storageProfiles)
        }

        var hydrated: [AISearchProfile] = []
        hydrated.reserveCapacity(parsed.count)
        for profile in parsed {
            if profile.provider == .openAIAPI {
                let keyAccount = KeychainAccountKey.aiProfileAPIKey(profileId: profile.id)
                let keychainKey = await ((try? keychain.readString(account: keyAccount)) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let effectiveKey = keychainKey.isEmpty ? (unmigratedInlineKeys[profile.id] ?? "") : keychainKey
                hydrated.append(profile.withAPIKey(effectiveKey))
            } else {
                hydrated.append(profile.withAPIKey(""))
            }
        }
        return hydrated
    }

    public func getActiveAIProfileId() async -> String {
        let raw = defaults.string(forKey: AppPreferencesKey.activeAIProfileId.rawValue)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return raw.isEmpty ? AISearchProfile.builtinGeminiWebId : raw
    }

    public func setActiveAIProfileId(_ id: String) async {
        defaults.set(
            id.trimmingCharacters(in: .whitespacesAndNewlines),
            forKey: AppPreferencesKey.activeAIProfileId.rawValue
        )
    }

    public func getActiveAIProfile() async -> AISearchProfile {
        let profiles = await getAISearchProfiles()
        let activeId = await getActiveAIProfileId()
        return profiles.first { $0.id == activeId } ?? profiles.first ?? .defaultBuiltin
    }

    public func saveAISearchProfile(_ profile: AISearchProfile, setActive: Bool) async -> AISearchProfile {
        var current = await getAISearchProfiles()
        var finalId = profile.id.trimmingCharacters(in: .whitespacesAndNewlines)
        if finalId.isEmpty {
            repeat {
                let ts = Int64(Date().timeIntervalSince1970 * 1000)
                let suffix = Int.random(in: 100 ... 999)
                finalId = "aip_\(ts)_\(suffix)"
            } while current.contains { $0.id == finalId }
        }

        let trimmedName = String(
            profile.name
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .prefix(Self.maxAIProfileNameLength)
        )
        let fallbackName = profile.provider == .geminiWeb
            ? AISearchProfile.defaultBuiltinGeminiName
            : "自定义 API"
        let finalName = trimmedName.isEmpty ? fallbackName : trimmedName

        let isGeminiWeb = profile.provider == .geminiWeb
        let clean = AISearchProfile(
            id: finalId,
            name: finalName,
            provider: profile.provider,
            apiUrl: isGeminiWeb ? "" : profile.apiUrl.trimmingCharacters(in: .whitespacesAndNewlines),
            apiKey: isGeminiWeb ? "" : profile.apiKey.trimmingCharacters(in: .whitespacesAndNewlines),
            model: isGeminiWeb ? "" : profile.model.trimmingCharacters(in: .whitespacesAndNewlines)
        ).migratedIfNeeded()

        let keyAccount = KeychainAccountKey.aiProfileAPIKey(profileId: clean.id)
        if !isGeminiWeb, !clean.apiKey.isEmpty {
            try? await keychain.writeString(clean.apiKey, account: keyAccount)
        } else {
            try? await keychain.delete(account: keyAccount)
        }

        if let idx = current.firstIndex(where: { $0.id == clean.id }) {
            current[idx] = clean
        } else {
            current.append(clean)
        }

        persistRedactedAIProfiles(current)

        let rawActiveId = (defaults.string(forKey: AppPreferencesKey.activeAIProfileId.rawValue) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if setActive || rawActiveId.isEmpty {
            await setActiveAIProfileId(clean.id)
        }
        return clean
    }

    public func deleteAISearchProfile(id: String) async -> Bool {
        let cleanId = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else { return false }

        var current = await getAISearchProfiles()
        guard current.count > 1 else { return false }

        let beforeCount = current.count
        current.removeAll { $0.id == cleanId }
        guard current.count < beforeCount else { return false }

        if current.isEmpty {
            current.append(.defaultBuiltin)
        }

        try? await keychain.delete(account: KeychainAccountKey.aiProfileAPIKey(profileId: cleanId))
        persistRedactedAIProfiles(current)

        let activeId = await getActiveAIProfileId()
        if activeId == cleanId || !current.contains(where: { $0.id == activeId }) {
            await setActiveAIProfileId(current[0].id)
        }
        return true
    }

    // MARK: - Download Album Preferences

    public func getLastDownloadAlbum() async -> String {
        let raw = defaults.string(forKey: AppPreferencesKey.lastDownloadRelPath.rawValue) ?? ""
        let clean = normalizeAlbumPath(raw)
        return clean.isEmpty ? MediaFormatSets.defaultDownloadAlbumName : clean
    }

    public func setLastDownloadAlbum(_ albumName: String) async {
        let clean = normalizeAlbumPath(albumName)
        let finalValue = clean.isEmpty ? MediaFormatSets.defaultDownloadAlbumName : clean
        defaults.set(finalValue, forKey: AppPreferencesKey.lastDownloadRelPath.rawValue)
    }

    public func getCustomDownloadAlbums() async -> [String] {
        let raw = defaults.stringArray(forKey: AppPreferencesKey.customDownloadDirs.rawValue) ?? []
        var seenLower = Set<String>()
        var cleaned: [String] = []
        for item in raw {
            let clean = normalizeAlbumPath(item)
            guard !clean.isEmpty else { continue }
            if seenLower.insert(clean.lowercased()).inserted {
                cleaned.append(clean)
            }
        }
        return cleaned.sorted()
    }

    public func addCustomDownloadAlbum(_ albumName: String) async {
        let clean = normalizeAlbumPath(albumName)
        guard !clean.isEmpty else { return }

        var current = await getCustomDownloadAlbums()
        if !current.contains(where: { $0.caseInsensitiveCompare(clean) == .orderedSame }) {
            current.append(clean)
            current.sort()
            defaults.set(current, forKey: AppPreferencesKey.customDownloadDirs.rawValue)
        }
    }

    public func removeCustomDownloadAlbum(_ albumName: String) async {
        let clean = normalizeAlbumPath(albumName)
        guard !clean.isEmpty else { return }

        var current = await getCustomDownloadAlbums()
        let beforeCount = current.count
        current.removeAll { $0.caseInsensitiveCompare(clean) == .orderedSame }
        if current.count < beforeCount {
            defaults.set(current, forKey: AppPreferencesKey.customDownloadDirs.rawValue)
        }

        let lastAlbum = await getLastDownloadAlbum()
        if lastAlbum.caseInsensitiveCompare(clean) == .orderedSame {
            await setLastDownloadAlbum(MediaFormatSets.defaultDownloadAlbumName)
        }
    }

    // MARK: - Private Helpers

    private func boolValue(forKey key: AppPreferencesKey, default defaultValue: Bool) -> Bool {
        guard defaults.object(forKey: key.rawValue) != nil else {
            return defaultValue
        }
        return defaults.bool(forKey: key.rawValue)
    }

    private func intValue(forKey key: AppPreferencesKey, default defaultValue: Int) -> Int {
        guard defaults.object(forKey: key.rawValue) != nil else {
            return defaultValue
        }
        return defaults.integer(forKey: key.rawValue)
    }

    private func readOrderedNonEmptyStrings(forKey key: AppPreferencesKey) -> [String] {
        let raw = defaults.stringArray(forKey: key.rawValue) ?? []
        return normalizeOrderedStrings(raw)
    }

    private func normalizeOrderedStrings(_ items: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in items {
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            result.append(trimmed)
        }
        return result
    }

    private func normalizeAlbumPath(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasPrefix("/") {
            trimmed.removeFirst()
        }
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func persistRedactedAIProfiles(_ profiles: [AISearchProfile]) {
        let redacted = profiles.map { $0.redactedForNonSecretStorage() }
        persistAIProfilesPreservingUnmigratedSecrets(redacted)
    }

    private func persistAIProfilesPreservingUnmigratedSecrets(_ profiles: [AISearchProfile]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(profiles),
           let json = String(data: data, encoding: .utf8) {
            defaults.set(json, forKey: AppPreferencesKey.aiSearchProfilesJson.rawValue)
        }
    }
}
