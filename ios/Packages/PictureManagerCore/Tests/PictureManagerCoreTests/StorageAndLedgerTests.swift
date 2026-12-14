import Foundation
@testable import PictureManagerCore
import Security
import XCTest

// MARK: - Test Double for KeychainStore `-34018` Protection

private final class MockKeychainBackend: KeychainBackendProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private let failWithMissingEntitlementWhenAccessGroupPresent: Bool
    private let failAllWithMissingEntitlement: Bool
    private var privateStorage: [String: Data] = [:]
    private var sharedStorage: [String: Data] = [:]
    private(set) var recordedQueries: [KeychainOperationQuery] = []

    init(
        failWithMissingEntitlementWhenAccessGroupPresent: Bool,
        failAllWithMissingEntitlement: Bool = false
    ) {
        self.failWithMissingEntitlementWhenAccessGroupPresent = failWithMissingEntitlementWhenAccessGroupPresent
        self.failAllWithMissingEntitlement = failAllWithMissingEntitlement
    }

    func snapshotRecordedQueries() -> [KeychainOperationQuery] {
        lock.lock()
        defer { lock.unlock() }
        return recordedQueries
    }

    func copyMatching(_ query: KeychainOperationQuery) -> (status: OSStatus, data: Data?) {
        lock.lock()
        defer { lock.unlock() }
        recordedQueries.append(query)
        if failAllWithMissingEntitlement || (query.accessGroup != nil && failWithMissingEntitlementWhenAccessGroupPresent) {
            return (errSecMissingEntitlement, nil)
        }
        let key = storageKey(query)
        let store = query.accessGroup == nil ? privateStorage : sharedStorage
        guard let value = store[key] else {
            return (errSecItemNotFound, nil)
        }
        return (errSecSuccess, value)
    }

    func add(_ query: KeychainOperationQuery, data: Data) -> OSStatus {
        lock.lock()
        defer { lock.unlock() }
        recordedQueries.append(query)
        if failAllWithMissingEntitlement || (query.accessGroup != nil && failWithMissingEntitlementWhenAccessGroupPresent) {
            return errSecMissingEntitlement
        }
        let key = storageKey(query)
        if query.accessGroup == nil {
            if privateStorage[key] != nil { return errSecDuplicateItem }
            privateStorage[key] = data
        } else {
            if sharedStorage[key] != nil { return errSecDuplicateItem }
            sharedStorage[key] = data
        }
        return errSecSuccess
    }

    func update(_ query: KeychainOperationQuery, data: Data) -> OSStatus {
        lock.lock()
        defer { lock.unlock() }
        recordedQueries.append(query)
        if failAllWithMissingEntitlement || (query.accessGroup != nil && failWithMissingEntitlementWhenAccessGroupPresent) {
            return errSecMissingEntitlement
        }
        let key = storageKey(query)
        if query.accessGroup == nil {
            guard privateStorage[key] != nil else { return errSecItemNotFound }
            privateStorage[key] = data
        } else {
            guard sharedStorage[key] != nil else { return errSecItemNotFound }
            sharedStorage[key] = data
        }
        return errSecSuccess
    }

    func delete(_ query: KeychainOperationQuery) -> OSStatus {
        lock.lock()
        defer { lock.unlock() }
        recordedQueries.append(query)
        if failAllWithMissingEntitlement || (query.accessGroup != nil && failWithMissingEntitlementWhenAccessGroupPresent) {
            return errSecMissingEntitlement
        }
        let key = storageKey(query)
        let existed: Bool = if query.accessGroup == nil {
            privateStorage.removeValue(forKey: key) != nil
        } else {
            sharedStorage.removeValue(forKey: key) != nil
        }
        return existed ? errSecSuccess : errSecItemNotFound
    }

    private func storageKey(_ query: KeychainOperationQuery) -> String {
        "\(query.service)|\(query.account)|\(query.accessGroup ?? "<private>")"
    }
}

private actor AsyncCounter {
    private(set) var value: Int = 0

    func increment() {
        value += 1
    }
}

// MARK: - Storage & Ledger Test Suite

final class StorageAndLedgerTests: XCTestCase {
    private var tempDirectories: [URL] = []
    private var suiteNames: [String] = []

    override func tearDown() {
        for suite in suiteNames {
            UserDefaults().removePersistentDomain(forName: suite)
        }
        suiteNames.removeAll()

        let fm = FileManager.default
        for dir in tempDirectories {
            try? fm.removeItem(at: dir)
        }
        tempDirectories.removeAll()
        super.tearDown()
    }

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pm-storage-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirectories.append(dir)
        return dir
    }

    private func makeIsolatedSuiteName() -> String {
        let suiteName = "com.qubaobao.picturemanager.tests.\(UUID().uuidString)"
        UserDefaults().removePersistentDomain(forName: suiteName)
        suiteNames.append(suiteName)
        return suiteName
    }

    private func makeSha256(seed: Int) -> String {
        let hex = String(format: "%08x", seed)
        return String(repeating: hex, count: 8)
    }

    // MARK: - 1. KeychainStore & `-34018` Fallback

    func testKeychainStoreOmitsAccessGroupWhenNilOrBlank() async throws {
        let backend = MockKeychainBackend(failWithMissingEntitlementWhenAccessGroupPresent: true)
        let store = KeychainStore(service: "com.test.pm", accessGroup: "   ", backend: backend)

        try await store.writeString("token-alpha", account: KeychainAccountKey.apiToken)
        let read1 = try await store.readString(account: KeychainAccountKey.apiToken)
        XCTAssertEqual(read1, "token-alpha")

        try await store.writeString("token-beta", account: KeychainAccountKey.apiToken)
        let read2 = try await store.readString(account: KeychainAccountKey.apiToken)
        XCTAssertEqual(read2, "token-beta")

        try await store.delete(account: KeychainAccountKey.apiToken)
        let read3 = try await store.readString(account: KeychainAccountKey.apiToken)
        XCTAssertNil(read3)

        let didFallback = await store.didFallbackToPrivateKeychain
        let protocolFallback = await store.isUsingFallbackDefaultAccessGroup()
        XCTAssertFalse(didFallback)
        XCTAssertFalse(protocolFallback)

        let queries = backend.snapshotRecordedQueries()
        XCTAssertFalse(queries.isEmpty)
        XCTAssertTrue(queries.allSatisfy { $0.accessGroup == nil })
    }

    func testKeychainStoreSafelyFallsBackOnErrSecMissingEntitlement() async throws {
        let backend = MockKeychainBackend(failWithMissingEntitlementWhenAccessGroupPresent: true)
        let store = KeychainStore(
            service: "com.test.pm",
            accessGroup: "ABCDE12345.group.com.test.pm",
            backend: backend
        )

        // First write hits -34018 with accessGroup, automatically falls back to private Keychain and succeeds.
        try await store.writeString("recovered-token-value", account: KeychainAccountKey.apiToken)

        let didFallback = await store.didFallbackToPrivateKeychain
        let protocolFallback = await store.isUsingFallbackDefaultAccessGroup()
        XCTAssertTrue(didFallback)
        XCTAssertTrue(protocolFallback)

        let readBack = try await store.readString(account: KeychainAccountKey.apiToken)
        XCTAssertEqual(readBack, "recovered-token-value")

        // Subsequent update and delete must go directly to private Keychain without retrying failing group.
        try await store.writeString("updated-token-value", account: KeychainAccountKey.apiToken)
        let updated = try await store.readString(account: KeychainAccountKey.apiToken)
        XCTAssertEqual(updated, "updated-token-value")

        try await store.delete(account: KeychainAccountKey.apiToken)
        let deleted = try await store.readString(account: KeychainAccountKey.apiToken)
        XCTAssertNil(deleted)

        let queries = backend.snapshotRecordedQueries()
        XCTAssertEqual(queries.first?.accessGroup, "ABCDE12345.group.com.test.pm")
        XCTAssertTrue(queries.dropFirst().allSatisfy { $0.accessGroup == nil })
    }

    func testKeychainStoreFallsBackWhenFirstCallIsReadOrDelete() async throws {
        let readBackend = MockKeychainBackend(failWithMissingEntitlementWhenAccessGroupPresent: true)
        let readStore = KeychainStore(
            service: "com.test.pm",
            accessGroup: "TEAM.group.pm",
            backend: readBackend
        )
        let missing = try await readStore.readString(account: KeychainAccountKey.apiToken)
        XCTAssertNil(missing)
        let readDidFallback = await readStore.didFallbackToPrivateKeychain
        XCTAssertTrue(readDidFallback)

        let deleteBackend = MockKeychainBackend(failWithMissingEntitlementWhenAccessGroupPresent: true)
        let deleteStore = KeychainStore(
            service: "com.test.pm",
            accessGroup: "TEAM.group.pm",
            backend: deleteBackend
        )
        try await deleteStore.delete(account: KeychainAccountKey.apiToken)
        let deleteDidFallback = await deleteStore.didFallbackToPrivateKeychain
        XCTAssertTrue(deleteDidFallback)
    }

    func testKeychainStoreFallsBackToEncryptedFileVaultWhenPrivateKeychainAlsoReturns34018() async throws {
        let dir = try makeTempDirectory()
        let vaultURL = dir.appendingPathComponent(KeychainStore.protectedVaultFileName)
        let suiteName = makeIsolatedSuiteName()

        let unsignedBackend = MockKeychainBackend(
            failWithMissingEntitlementWhenAccessGroupPresent: true,
            failAllWithMissingEntitlement: true
        )
        let store1 = KeychainStore(
            service: "com.test.pm.unsigned",
            accessGroup: "group.com.test.pm.unsigned",
            backend: unsignedBackend,
            fallbackVaultURL: vaultURL
        )
        let prefs1 = AppPreferencesStore(suiteName: suiteName, keychain: store1)

        let secretToken = "pmu_unsigned_simulator_token_secret_9876543210"
        await prefs1.setServerUrl("https://demo.invalid")
        await prefs1.saveAccountSession(
            token: secretToken,
            email: "tester@example.invalid",
            displayName: "测试管理员",
            isOwner: true
        )

        let configured1 = await prefs1.isConfigured()
        let readToken1 = await prefs1.getAPIToken()
        let usedVault1 = await store1.isUsingProtectedFileVaultFallback()
        let usedFallback1 = await store1.isUsingFallbackDefaultAccessGroup()
        XCTAssertTrue(configured1)
        XCTAssertEqual(readToken1, secretToken)
        XCTAssertTrue(usedVault1)
        XCTAssertTrue(usedFallback1)

        // Vault file must exist, be encrypted (zero plaintext token on disk), and UserDefaults must stay clean.
        let vaultRaw = try Data(contentsOf: vaultURL)
        XCTAssertFalse(vaultRaw.isEmpty)
        XCTAssertNil(
            vaultRaw.range(of: Data(secretToken.utf8)),
            "Encrypted vault must NEVER store plaintext secrets"
        )

        let inspector = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let defaultsDump = (inspector.persistentDomain(forName: suiteName) ?? [:])
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: "\n")
        XCTAssertFalse(defaultsDump.contains(secretToken), "API token must NEVER leak into UserDefaults")

        // Simulate app kill + cold relaunch with brand-new instances on the same unsigned environment.
        let store2 = KeychainStore(
            service: "com.test.pm.unsigned",
            accessGroup: "group.com.test.pm.unsigned",
            backend: MockKeychainBackend(
                failWithMissingEntitlementWhenAccessGroupPresent: true,
                failAllWithMissingEntitlement: true
            ),
            fallbackVaultURL: vaultURL
        )
        let prefs2 = AppPreferencesStore(suiteName: suiteName, keychain: store2)
        let configuredAfterRelaunch = await prefs2.isConfigured()
        let tokenAfterRelaunch = await prefs2.getAPIToken()
        let emailAfterRelaunch = await prefs2.getUserEmail()
        XCTAssertTrue(configuredAfterRelaunch)
        XCTAssertEqual(tokenAfterRelaunch, secretToken)
        XCTAssertEqual(emailAfterRelaunch, "tester@example.invalid")

        // Logout clears the encrypted vault entry and stays cleared across restart.
        await prefs2.clearAccountSession()
        let configuredAfterLogout = await prefs2.isConfigured()
        let tokenAfterLogout = await prefs2.getAPIToken()
        XCTAssertFalse(configuredAfterLogout)
        XCTAssertTrue(tokenAfterLogout.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: vaultURL.path))
    }

    func testKeychainStoreMigratesVaultSecretBackToKeychainWhenEntitlementRestored() async throws {
        let dir = try makeTempDirectory()
        let vaultURL = dir.appendingPathComponent(KeychainStore.protectedVaultFileName)

        // Step 1: Write under unsigned environment -> stored in encrypted vault.
        let unsignedStore = KeychainStore(
            service: "com.test.pm.migrate",
            accessGroup: "group.com.test.pm.migrate",
            backend: MockKeychainBackend(
                failWithMissingEntitlementWhenAccessGroupPresent: true,
                failAllWithMissingEntitlement: true
            ),
            fallbackVaultURL: vaultURL
        )
        let secret = "pmu_migrated_token_abcdef123456"
        try await unsignedStore.writeString(secret, account: KeychainAccountKey.apiToken)
        XCTAssertTrue(FileManager.default.fileExists(atPath: vaultURL.path))

        // Step 2: Re-open after re-signing with working private Keychain -> migrates automatically.
        let signedBackend = MockKeychainBackend(failWithMissingEntitlementWhenAccessGroupPresent: true)
        let signedStore = KeychainStore(
            service: "com.test.pm.migrate",
            accessGroup: "group.com.test.pm.migrate",
            backend: signedBackend,
            fallbackVaultURL: vaultURL
        )
        let migrated = try await signedStore.readString(account: KeychainAccountKey.apiToken)
        let usingVaultNow = await signedStore.isUsingProtectedFileVaultFallback()
        XCTAssertEqual(migrated, secret)
        XCTAssertFalse(usingVaultNow)
        XCTAssertFalse(FileManager.default.fileExists(atPath: vaultURL.path))

        // Subsequent read comes directly from native private Keychain.
        let readFromKeychain = try await signedStore.readString(account: KeychainAccountKey.apiToken)
        XCTAssertEqual(readFromKeychain, secret)
    }

    func testKeychainStoreSharesCredentialsAcrossProcessesViaAppGroupVaultWhenTier1Returns34018() async throws {
        let sharedGroupDir = try makeTempDirectory()
        let sharedVaultURL = sharedGroupDir.appendingPathComponent(KeychainStore.protectedVaultFileName)

        // Simulate Main App & Keyboard Extension having separate process-private Keychains where
        // Tier 1 shared accessGroup returns -34018, Tier 2 private Keychain succeeds, and App Group container is shared.
        let mainAppBackend = MockKeychainBackend(failWithMissingEntitlementWhenAccessGroupPresent: true)
        let keyboardBackend = MockKeychainBackend(failWithMissingEntitlementWhenAccessGroupPresent: true)

        let mainAppStore = KeychainStore(
            service: "com.test.pm.shared",
            accessGroup: "group.com.test.pm.shared",
            backend: mainAppBackend,
            fallbackVaultURL: sharedVaultURL,
            shareVaultOnPrivateFallback: true
        )
        let keyboardStore = KeychainStore(
            service: "com.test.pm.shared",
            accessGroup: "group.com.test.pm.shared",
            backend: keyboardBackend,
            fallbackVaultURL: sharedVaultURL,
            shareVaultOnPrivateFallback: true
        )

        // 1. Main App logs in -> Tier 1 fails (-34018) -> writes to private Keychain + mirrors encrypted to App Group vault.
        try await mainAppStore.writeString("pmu_token_account_one", account: KeychainAccountKey.apiToken)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sharedVaultURL.path))

        // 2. Keyboard Extension reads token from shared App Group vault seamlessly!
        let kbdToken1 = try await keyboardStore.readString(account: KeychainAccountKey.apiToken)
        XCTAssertEqual(kbdToken1, "pmu_token_account_one")

        // 3. Main App switches accounts -> Keyboard Extension immediately observes the new token (no stale cache).
        try await mainAppStore.writeString("pmu_token_account_two", account: KeychainAccountKey.apiToken)
        let kbdToken2 = try await keyboardStore.readString(account: KeychainAccountKey.apiToken)
        XCTAssertEqual(kbdToken2, "pmu_token_account_two")

        // 4. Main App logs out -> clears both private Keychain and shared App Group vault -> Keyboard sees nil!
        try await mainAppStore.delete(account: KeychainAccountKey.apiToken)
        let kbdTokenAfterLogout = try await keyboardStore.readString(account: KeychainAccountKey.apiToken)
        XCTAssertNil(kbdTokenAfterLogout)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sharedVaultURL.path))
    }

    // MARK: - 2. AppPreferencesStore (All 27 Keys Defaults & Read/Write)

    func testPreferencesAll27KeysDefaultsAndReadWrite() async throws {
        let suiteName = makeIsolatedSuiteName()
        let injectedDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let keychain = InMemoryKeychainStore()
        let store = AppPreferencesStore(userDefaults: injectedDefaults, keychain: keychain)

        // Verify initial snapshot matches exact defaults.
        let initial = await store.loadSnapshot()
        XCTAssertEqual(initial, AppPreferencesSnapshot.default)
        XCTAssertEqual(initial.serverUrl, "")
        XCTAssertEqual(initial.apiToken, "")
        XCTAssertEqual(initial.userEmail, "")
        XCTAssertEqual(initial.userDisplayName, "")
        XCTAssertFalse(initial.userIsOwner)
        XCTAssertTrue(initial.selectedFolders.isEmpty)
        XCTAssertEqual(initial.galleryGridCols, 3)
        XCTAssertTrue(initial.syncWhitelistFolders.isEmpty)
        XCTAssertFalse(initial.autoSyncEnabled)
        XCTAssertTrue(initial.wifiOnlySync)
        XCTAssertTrue(initial.syncImagesEnabled)
        XCTAssertTrue(initial.syncGifEnabled)
        XCTAssertTrue(initial.syncVideoEnabled)
        XCTAssertEqual(initial.syncImageFormats, Set(["jpg", "png", "webp", "heic", "bmp", "avif"]))
        XCTAssertEqual(initial.syncVideoFormats, Set(["mp4", "mov", "mkv", "webm"]))
        XCTAssertEqual(initial.bubbleY, 0)
        XCTAssertTrue(initial.autoClearSearchEnabled)
        XCTAssertFalse(initial.autoClearOnChatSwitch)
        XCTAssertTrue(initial.autoClearOnTimeout)
        XCTAssertEqual(initial.autoClearSearchSeconds, 10)
        XCTAssertFalse(initial.autoCleanAfterTagEnabled)
        XCTAssertEqual(initial.autoCleanMode, .delete)
        XCTAssertTrue(initial.autoCleanRequireCloudArchive)
        XCTAssertFalse(initial.autoCleanIncludeManual)
        XCTAssertTrue(initial.autoCleanUseSystemTrash)
        XCTAssertEqual(initial.lastAutoCleanSummary, "")
        XCTAssertEqual(initial.aiSearchProfiles.count, 1)
        XCTAssertEqual(initial.aiSearchProfiles.first?.id, AISearchProfile.builtinGeminiWebId)
        XCTAssertEqual(initial.activeAIProfileId, AISearchProfile.builtinGeminiWebId)
        XCTAssertEqual(initial.lastDownloadAlbum, "QuBaoBao")
        XCTAssertTrue(initial.customDownloadAlbums.isEmpty)
        let configuredInitially = await store.isConfigured()
        XCTAssertFalse(configuredInitially)

        // Write and verify normalization + clamping across all keys.
        await store.setServerUrl("  https://demo.invalid:8443///  ")
        let savedUrl = await store.getServerUrl()
        XCTAssertEqual(savedUrl, "https://demo.invalid:8443")

        await store.setAPIToken("1234567") // < 8 chars
        let configuredShort = await store.isConfigured()
        XCTAssertFalse(configuredShort)

        await store.setAPIToken("  12345678  ")
        let configuredValid = await store.isConfigured()
        XCTAssertTrue(configuredValid)
        let savedToken = await store.getAPIToken()
        XCTAssertEqual(savedToken, "12345678")

        await store.setUserEmail("  user@example.invalid ")
        await store.setUserDisplayName(" 演示用户 ")
        await store.setIsOwner(true)

        await store.setSelectedFolders([" 改装案例 ", "", "奔驰", "奔驰"])
        let selectedFolders = await store.getSelectedFolders()
        XCTAssertEqual(selectedFolders, ["改装案例", "奔驰"])

        await store.setGalleryGridColumns(1)
        let clampedMinCols = await store.getGalleryGridColumns()
        XCTAssertEqual(clampedMinCols, 2)
        await store.setGalleryGridColumns(9)
        let clampedMaxCols = await store.getGalleryGridColumns()
        XCTAssertEqual(clampedMaxCols, 5)
        await store.setGalleryGridColumns(4)

        await store.setSyncWhitelistFolders(["相机", "截屏", "  "])
        await store.setAutoSyncEnabled(true)
        await store.setWifiOnlySync(false)
        await store.setSyncImagesEnabled(false)
        await store.setSyncGifEnabled(false)
        await store.setSyncVideoEnabled(false)

        // Explicitly empty format sets must stay empty (distinguished from unset default all).
        await store.setSyncImageFormats([])
        let emptyImgFormats = await store.getSyncImageFormats()
        XCTAssertTrue(emptyImgFormats.isEmpty)
        await store.setSyncImageFormats(["JPG", "heic", "unsupported_raw"])
        let subsetImgFormats = await store.getSyncImageFormats()
        XCTAssertEqual(subsetImgFormats, Set(["jpg", "heic"]))

        await store.setSyncVideoFormats([])
        let emptyVidFormats = await store.getSyncVideoFormats()
        XCTAssertTrue(emptyVidFormats.isEmpty)
        await store.setSyncVideoFormats(["MP4", "WEBM", "avi"])
        let subsetVidFormats = await store.getSyncVideoFormats()
        XCTAssertEqual(subsetVidFormats, Set(["mp4", "webm"]))

        await store.setBubbleY(240)
        await store.setAutoClearSearchEnabled(false)
        await store.setAutoClearOnChatSwitchEnabled(true)
        await store.setAutoClearOnTimeoutEnabled(false)

        await store.setAutoClearSearchSeconds(0)
        let clampedMinSec = await store.getAutoClearSearchSeconds()
        XCTAssertEqual(clampedMinSec, 1)
        await store.setAutoClearSearchSeconds(99999)
        let clampedMaxSec = await store.getAutoClearSearchSeconds()
        XCTAssertEqual(clampedMaxSec, 3600)
        await store.setAutoClearSearchSeconds(180)

        await store.setAutoCleanAfterTagEnabled(true)
        await store.setAutoCleanMode(.hide)
        await store.setAutoCleanRequireCloudArchive(false)
        await store.setAutoCleanIncludeManual(true)
        await store.setAutoCleanUseSystemTrash(false)
        await store.setLastAutoCleanSummary("已清理 12 张 · 释放 48.5MB")

        await store.addCustomDownloadAlbum("/客户交付/")
        await store.addCustomDownloadAlbum("奔驰案例")
        await store.setLastDownloadAlbum("/客户交付/")
        let customAlbums = await store.getCustomDownloadAlbums()
        XCTAssertEqual(customAlbums, ["奔驰案例", "客户交付"])
        let lastAlbum = await store.getLastDownloadAlbum()
        XCTAssertEqual(lastAlbum, "客户交付")

        // Removing the currently selected last download album resets lastDownloadAlbum to default.
        await store.removeCustomDownloadAlbum("客户交付")
        let remainingAlbums = await store.getCustomDownloadAlbums()
        XCTAssertEqual(remainingAlbums, ["奔驰案例"])
        let resetLastAlbum = await store.getLastDownloadAlbum()
        XCTAssertEqual(resetLastAlbum, "QuBaoBao")

        let finalSnap = await store.loadSnapshot()
        XCTAssertEqual(finalSnap.serverUrl, "https://demo.invalid:8443")
        XCTAssertEqual(finalSnap.apiToken, "12345678")
        XCTAssertEqual(finalSnap.userEmail, "user@example.invalid")
        XCTAssertEqual(finalSnap.userDisplayName, "演示用户")
        XCTAssertTrue(finalSnap.userIsOwner)
        XCTAssertEqual(finalSnap.galleryGridCols, 4)
        XCTAssertEqual(finalSnap.syncWhitelistFolders, ["相机", "截屏"])
        XCTAssertTrue(finalSnap.autoSyncEnabled)
        XCTAssertFalse(finalSnap.wifiOnlySync)
        XCTAssertEqual(finalSnap.bubbleY, 240)
        XCTAssertEqual(finalSnap.autoClearSearchSeconds, 180)
        XCTAssertEqual(finalSnap.autoCleanMode, .hide)
        XCTAssertEqual(finalSnap.lastAutoCleanSummary, "已清理 12 张 · 释放 48.5MB")
    }

    // MARK: - 3. Secret Isolation (Never in UserDefaults) & AI Profile CRUD

    func testSecretsNeverAppearInUserDefaultsAndLegacyMigrationWorks() async throws {
        let suiteName = makeIsolatedSuiteName()
        let keychain = InMemoryKeychainStore()
        let store = AppPreferencesStore(suiteName: suiteName, keychain: keychain)

        let secretToken = "pmu_test_secret_token_never_in_defaults_001"
        let secretAIKey = "sk-test-ai-secret-key-never-in-defaults-999"

        await store.setAPIToken(secretToken)
        let savedAI = await store.saveAISearchProfile(
            AISearchProfile(
                id: "",
                name: "DeepSeek 测试方案",
                provider: .openAIAPI,
                apiUrl: "https://api.deepseek.com/v1",
                apiKey: secretAIKey,
                model: "deepseek-chat"
            ),
            setActive: true
        )

        // Inspect raw UserDefaults persistent domain for this suite.
        let inspector = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let domainDict = inspector.persistentDomain(forName: suiteName) ?? [:]
        XCTAssertNil(domainDict[AppPreferencesKey.apiToken.rawValue])

        let serializedDefaults = domainDict.map { "\($0.key)=\($0.value)" }.joined(separator: "\n")
        XCTAssertFalse(serializedDefaults.contains(secretToken), "API token must NEVER appear in UserDefaults")
        XCTAssertFalse(serializedDefaults.contains(secretAIKey), "AI API key must NEVER appear in UserDefaults")

        // Verify secrets are stored in Keychain and hydrated back on read.
        let kcToken = try await keychain.readString(account: KeychainAccountKey.apiToken)
        let kcAIKey = try await keychain.readString(account: KeychainAccountKey.aiProfileAPIKey(profileId: savedAI.id))
        XCTAssertEqual(kcToken, secretToken)
        XCTAssertEqual(kcAIKey, secretAIKey)

        let activeAI = await store.getActiveAIProfile()
        XCTAssertEqual(activeAI.id, savedAI.id)
        XCTAssertEqual(activeAI.apiKey, secretAIKey)

        // Verify legacy built-in name migration + inline secret scrubbing.
        let legacyJSON = """
        [
          {
            "id": "builtin_gemini_web",
            "name": "新加坡免费 Gemini Web（0费用）",
            "provider": "gemini_web",
            "api_url": "",
            "api_key": "",
            "model": ""
          },
          {
            "id": "legacy_openai",
            "name": "Legacy OpenAI",
            "provider": "openai_api",
            "api_url": "https://api.openai.com/v1",
            "api_key": "sk-legacy-inline-secret-777",
            "model": "gpt-4o-mini"
          }
        ]
        """
        inspector.set(legacyJSON, forKey: AppPreferencesKey.aiSearchProfilesJson.rawValue)

        let migratedProfiles = await store.getAISearchProfiles()
        XCTAssertEqual(migratedProfiles.count, 2)
        XCTAssertEqual(migratedProfiles[0].name, AISearchProfile.defaultBuiltinGeminiName)
        XCTAssertEqual(migratedProfiles[1].apiKey, "sk-legacy-inline-secret-777")

        let migratedKcKey = try await keychain.readString(
            account: KeychainAccountKey.aiProfileAPIKey(profileId: "legacy_openai")
        )
        XCTAssertEqual(migratedKcKey, "sk-legacy-inline-secret-777")

        let scrubbedJson = inspector.string(forKey: AppPreferencesKey.aiSearchProfilesJson.rawValue) ?? ""
        XCTAssertFalse(scrubbedJson.contains("sk-legacy-inline-secret-777"))
        XCTAssertTrue(scrubbedJson.contains(AISearchProfile.defaultBuiltinGeminiName))
    }

    func testAISearchProfilesAlwaysKeepAtLeastOneProfile() async throws {
        let suiteName = makeIsolatedSuiteName()
        let keychain = InMemoryKeychainStore()
        let store = AppPreferencesStore(suiteName: suiteName, keychain: keychain)

        let seeded = await store.getAISearchProfiles()
        XCTAssertEqual(seeded.count, 1)
        XCTAssertEqual(seeded[0].id, AISearchProfile.builtinGeminiWebId)

        // Refuses deleting the sole remaining profile.
        let refused = await store.deleteAISearchProfile(id: AISearchProfile.builtinGeminiWebId)
        XCTAssertFalse(refused)

        let afterRefuse = await store.getAISearchProfiles()
        XCTAssertEqual(afterRefuse.count, 1)

        // Add a second profile and set it active.
        let longName = String(repeating: "超长方案名", count: 20)
        let custom = await store.saveAISearchProfile(
            AISearchProfile(
                id: "",
                name: longName,
                provider: .openAIAPI,
                apiUrl: "https://openrouter.ai/api/v1",
                apiKey: "sk-or-test-key-123456",
                model: "google/gemini-2.5-flash"
            ),
            setActive: true
        )
        XCTAssertEqual(custom.name.count, 48)
        let activeBeforeDelete = await store.getActiveAIProfileId()
        XCTAssertEqual(activeBeforeDelete, custom.id)

        // Deleting custom profile succeeds, clears its Keychain key, and falls back active ID to builtin.
        let deleted = await store.deleteAISearchProfile(id: custom.id)
        XCTAssertTrue(deleted)

        let deletedKey = try await keychain
            .readString(account: KeychainAccountKey.aiProfileAPIKey(profileId: custom.id))
        XCTAssertNil(deletedKey)

        let remaining = await store.getAISearchProfiles()
        XCTAssertEqual(remaining.count, 1)
        XCTAssertEqual(remaining[0].id, AISearchProfile.builtinGeminiWebId)
        let activeAfterDelete = await store.getActiveAIProfileId()
        XCTAssertEqual(activeAfterDelete, AISearchProfile.builtinGeminiWebId)

        // Still cannot delete the last remaining profile.
        let refusedAgain = await store.deleteAISearchProfile(id: AISearchProfile.builtinGeminiWebId)
        XCTAssertFalse(refusedAgain)
    }

    // MARK: - 4. Account Switch / Logout Clears `selected_folders`, `SyncCacheStore` & Hook

    func testAccountSwitchAndLogoutClearSelectedFoldersAndSyncCache() async throws {
        let dir = try makeTempDirectory()
        let suiteName = makeIsolatedSuiteName()
        let keychain = InMemoryKeychainStore()
        let syncCache = SyncCacheStore(directoryURL: dir)
        let hookCounter = AsyncCounter()

        let store = AppPreferencesStore(
            suiteName: suiteName,
            keychain: keychain,
            syncCacheStore: syncCache,
            onAccountSessionChanged: {
                await hookCounter.increment()
            }
        )

        let sha = makeSha256(seed: 1)
        await store.setSelectedFolders(["相册A", "相册B"])
        await syncCache.markSynced(scopedKey: "lib_1|ASSET-1|2048|1700000000", sha256: sha)
        let countBeforeSwitch = await syncCache.count()
        XCTAssertEqual(countBeforeSwitch, 1)

        // Switch account -> must clear selectedFolders, SyncCacheStore, and trigger hook.
        await store.saveAccountSession(
            token: "pmu_account_two_token_abcdef",
            email: "two@example.invalid",
            displayName: "账号二",
            isOwner: false
        )

        let foldersAfterSwitch = await store.getSelectedFolders()
        let syncCountAfterSwitch = await syncCache.count()
        let hooksAfterSwitch = await hookCounter.value
        let tokenAfterSwitch = await store.getAPIToken()
        let emailAfterSwitch = await store.getUserEmail()
        XCTAssertTrue(foldersAfterSwitch.isEmpty)
        XCTAssertEqual(syncCountAfterSwitch, 0)
        XCTAssertEqual(hooksAfterSwitch, 1)
        XCTAssertEqual(tokenAfterSwitch, "pmu_account_two_token_abcdef")
        XCTAssertEqual(emailAfterSwitch, "two@example.invalid")

        // Re-populate and logout -> must clear selectedFolders, SyncCacheStore, Keychain token, and trigger hook.
        await store.setSelectedFolders(["新目录"])
        await syncCache.markSynced(scopedKey: "lib_2|ASSET-2|4096|1700000010", sha256: makeSha256(seed: 2))
        await store.clearAccountSession()

        let foldersAfterLogout = await store.getSelectedFolders()
        let syncCountAfterLogout = await syncCache.count()
        let hooksAfterLogout = await hookCounter.value
        let tokenAfterLogout = await store.getAPIToken()
        let emailAfterLogout = await store.getUserEmail()
        let displayNameAfterLogout = await store.getUserDisplayName()
        let ownerAfterLogout = await store.isOwner()

        XCTAssertTrue(foldersAfterLogout.isEmpty)
        XCTAssertEqual(syncCountAfterLogout, 0)
        XCTAssertEqual(hooksAfterLogout, 2)
        XCTAssertEqual(tokenAfterLogout, "")
        XCTAssertEqual(emailAfterLogout, "")
        XCTAssertEqual(displayNameAfterLogout, "")
        XCTAssertFalse(ownerAfterLogout)
    }

    // MARK: - 5. SyncCacheStore Atomic Persistence & Restart Recovery

    func testSyncCacheStoreAtomicPersistenceSuffixLookupAndRestartRecovery() async throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(StoragePaths.syncCacheFileName)

        let entry = LocalMediaEntry(
            assetIdentifier: "PHASSET-UUID/L0/001",
            folder: "相机",
            filename: "IMG_1001.HEIC",
            mimeType: "image/heic",
            sizeBytes: 3_145_728,
            dateModifiedSec: 1_730_000_123
        )
        let scopedKey = entry.scopedCacheKey(targetLibraryIds: ["lib_b", "lib_a"])
        let sha = makeSha256(seed: 42)

        let store1 = SyncCacheStore(fileURL: fileURL)
        let syncedBefore = await store1.isSynced(scopedKey: scopedKey)
        XCTAssertFalse(syncedBefore)

        await store1.markSynced(scopedKey: scopedKey, sha256: sha.uppercased())
        let syncedAfter = await store1.isSynced(scopedKey: scopedKey)
        XCTAssertTrue(syncedAfter)

        let lookedUpSha = await store1.syncedSha(forEntryCacheKey: entry.cacheKey())
        XCTAssertEqual(lookedUpSha, sha)

        // Simulate app restart with a fresh actor instance reading the same atomic JSON file.
        let store2 = SyncCacheStore(fileURL: fileURL)
        let recoveredSync = await store2.isSynced(scopedKey: scopedKey)
        let recoveredSha = await store2.syncedSha(forEntryCacheKey: entry.cacheKey())
        let recoveredCount = await store2.count()
        XCTAssertTrue(recoveredSync)
        XCTAssertEqual(recoveredSha, sha)
        XCTAssertEqual(recoveredCount, 1)

        // Clear persists empty state across restart.
        await store2.clearAll()
        let store3 = SyncCacheStore(fileURL: fileURL)
        let countAfterClear = await store3.count()
        XCTAssertEqual(countAfterClear, 0)
    }

    // MARK: - 6. AutoCleanLedgerStore Concurrency, Summary & Restart Recovery

    func testAutoCleanLedgerStoreConcurrentWritesSummaryAndRestartRecovery() async throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(StoragePaths.autoCleanLedgerFileName)
        let store = AutoCleanLedgerStore(fileURL: fileURL)

        // Invalid (<64-char) SHA-256 must be ignored (matching Android Prefs.kt:416).
        await store.upsertReceipt(
            PendingCleanupEntry(
                sha256: "short_invalid_sha",
                assetIdentifier: "ASSET-BAD",
                folder: "Camera",
                filename: "bad.jpg",
                mime: "image/jpeg",
                size: 100,
                mtime: 100,
                isVideo: false
            )
        )
        let countAfterInvalid = await store.count()
        XCTAssertEqual(countAfterInvalid, 0)

        // Concurrent writes across 20 tasks (15 images + 5 videos).
        await withTaskGroup(of: Void.self) { group in
            for idx in 0 ..< 20 {
                let sha = makeSha256(seed: idx + 1)
                let isVideo = idx >= 15
                let entry = PendingCleanupEntry(
                    sha256: sha,
                    assetIdentifier: "ASSET-\(idx)",
                    folder: "Camera",
                    filename: isVideo ? "VID_\(idx).mp4" : "IMG_\(idx).jpg",
                    mime: isVideo ? "video/mp4" : "image/jpeg",
                    size: Int64((idx + 1) * 1000),
                    mtime: 1_700_000_000 + Int64(idx),
                    isVideo: isVideo,
                    addedMs: Int64(10000 + idx)
                )
                group.addTask {
                    await store.upsertReceipt(entry)
                }
            }
        }

        let totalCount = await store.count()
        XCTAssertEqual(totalCount, 20)

        let summary = await store.summary()
        XCTAssertEqual(summary.totalCount, 20)
        XCTAssertEqual(summary.imageCount, 15)
        XCTAssertEqual(summary.videoCount, 5)
        // Sum of (1..20) * 1000 = 210 * 1000 = 210_000
        XCTAssertEqual(summary.totalBytes, 210_000)

        let queue = await store.pendingQueue()
        XCTAssertEqual(queue.first?.assetIdentifier, "ASSET-0")
        XCTAssertEqual(queue.last?.assetIdentifier, "ASSET-19")

        // Remove 3 items and verify atomic recovery after restart.
        await store.removeReceipts(sha256s: [
            makeSha256(seed: 1).uppercased(),
            makeSha256(seed: 2),
            makeSha256(seed: 20),
        ])

        let restarted = AutoCleanLedgerStore(fileURL: fileURL)
        let recoveredCount = await restarted.count()
        let recoveredSummary = await restarted.summary()
        let removedReceipt = await restarted.receipt(forSha256: makeSha256(seed: 1))
        XCTAssertEqual(recoveredCount, 17)
        XCTAssertEqual(recoveredSummary.imageCount, 13)
        XCTAssertEqual(recoveredSummary.videoCount, 4)
        XCTAssertNil(removedReceipt)
    }

    // MARK: - 7. TempSendLedgerStore Atomic Persistence & One-Tap Cleanup

    func testTempSendLedgerStorePersistenceDeduplicationAndRemoval() async throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(StoragePaths.tempSendLedgerFileName)
        let store = TempSendLedgerStore(fileURL: fileURL)

        await store.addEntries([
            TempSendEntry(
                assetIdentifier: "SEND-1",
                filename: "a.jpg",
                isVideo: false,
                sizeBytes: 1024,
                createdAtMs: 100
            ),
            TempSendEntry(
                assetIdentifier: "SEND-2",
                filename: "b.mp4",
                isVideo: true,
                sizeBytes: 4096,
                createdAtMs: 200
            ),
            TempSendEntry(
                assetIdentifier: "SEND-1",
                filename: "a_updated.jpg",
                isVideo: false,
                sizeBytes: 2048,
                createdAtMs: 300
            ),
        ])

        let count = await store.count()
        let totalBytes = await store.totalBytes()
        let ids = await store.allAssetIdentifiers()
        XCTAssertEqual(count, 2)
        XCTAssertEqual(totalBytes, 6144)
        XCTAssertEqual(ids, ["SEND-1", "SEND-2"])

        // Simulate restart.
        let restarted = TempSendLedgerStore(fileURL: fileURL)
        let recovered = await restarted.allEntries()
        XCTAssertEqual(recovered.count, 2)
        XCTAssertEqual(recovered.first?.filename, "a_updated.jpg")

        await restarted.removeEntries(assetIdentifiers: ["SEND-1"])
        let remainingIds = await restarted.allAssetIdentifiers()
        XCTAssertEqual(remainingIds, ["SEND-2"])

        await restarted.clearAll()
        let afterClear = TempSendLedgerStore(fileURL: fileURL)
        let finalCount = await afterClear.count()
        XCTAssertEqual(finalCount, 0)
    }

    // MARK: - 8. ImageHostStore (Self-Hosted Protection, Keychain Secrets & 500 FIFO)

    func testImageHostStoreBuiltinProtectionKeychainSecretsAndRestartRecovery() async throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(StoragePaths.imageHostsFileName)
        let keychain = InMemoryKeychainStore()
        let store = ImageHostStore(fileURL: fileURL, keychain: keychain)

        // Initial load seeds built-in self_hosted_default.
        let initialProfiles = await store.getProfiles()
        XCTAssertEqual(initialProfiles.count, 1)
        XCTAssertEqual(initialProfiles[0].id, ImageHostProfile.defaultSelfHostedId)
        XCTAssertEqual(initialProfiles[0].type, .selfHosted)

        // Built-in self_hosted_default cannot be deleted.
        let afterProtectedDelete = await store.deleteProfile(id: ImageHostProfile.defaultSelfHostedId)
        XCTAssertEqual(afterProtectedDelete.count, 1)
        XCTAssertEqual(afterProtectedDelete[0].id, ImageHostProfile.defaultSelfHostedId)

        // Save an external S3 profile + custom HTTP profile with secrets.
        let secretToken = "s3_secret_key_never_on_disk_98765"
        let secretAK = "AKIA_TEST_ACCESS_KEY_NEVER_ON_DISK"
        let secretHeaders = "{\"Authorization\":\"Bearer custom_secret_header_xyz\"}"

        let savedS3 = await store.saveProfile(
            ImageHostProfile(
                id: "",
                name: "R2 图床",
                type: .s3,
                endpoint: "https://r2.example.invalid",
                token: secretToken,
                accessKey: secretAK,
                bucketOrRepo: "pictures",
                regionOrBranch: "auto",
                headersJson: secretHeaders,
                pathStyle: true
            ),
            setActive: true
        )

        // Inspect raw image_hosts.json on disk: zero secret leakage allowed!
        let diskText = try String(contentsOf: fileURL, encoding: .utf8)
        XCTAssertFalse(diskText.contains(secretToken), "S3 secret token must NEVER be written to image_hosts.json")
        XCTAssertFalse(diskText.contains(secretAK), "S3 access_key must NEVER be written to image_hosts.json")
        XCTAssertFalse(
            diskText.contains("custom_secret_header_xyz"),
            "headers_json must NEVER be written to image_hosts.json"
        )

        // Verify secrets live in Keychain.
        let kcToken = try await keychain.readString(account: KeychainAccountKey.imageHostToken(profileId: savedS3.id))
        let kcAK = try await keychain.readString(account: KeychainAccountKey.imageHostAccessKey(profileId: savedS3.id))
        let kcHeaders = try await keychain
            .readString(account: KeychainAccountKey.imageHostHeadersJSON(profileId: savedS3.id))
        XCTAssertEqual(kcToken, secretToken)
        XCTAssertEqual(kcAK, secretAK)
        XCTAssertEqual(kcHeaders, secretHeaders)

        // Restart store from disk + Keychain -> secrets rehydrate accurately.
        let restarted = ImageHostStore(fileURL: fileURL, keychain: keychain)
        let activeAfterRestart = await restarted.getActiveProfile()
        XCTAssertEqual(activeAfterRestart?.id, savedS3.id)
        XCTAssertEqual(activeAfterRestart?.token, secretToken)
        XCTAssertEqual(activeAfterRestart?.accessKey, secretAK)
        XCTAssertEqual(activeAfterRestart?.headersJson, secretHeaders)

        // Deleting custom profile removes its Keychain secrets and falls back active ID to self_hosted_default.
        let remaining = await restarted.deleteProfile(id: savedS3.id)
        XCTAssertEqual(remaining.count, 1)
        XCTAssertEqual(remaining[0].id, ImageHostProfile.defaultSelfHostedId)
        let fallbackActiveId = await restarted.getActiveProfileId()
        XCTAssertEqual(fallbackActiveId, ImageHostProfile.defaultSelfHostedId)

        let deletedKcToken = try await keychain
            .readString(account: KeychainAccountKey.imageHostToken(profileId: savedS3.id))
        let deletedKcAK = try await keychain
            .readString(account: KeychainAccountKey.imageHostAccessKey(profileId: savedS3.id))
        let deletedKcHeaders = try await keychain
            .readString(account: KeychainAccountKey.imageHostHeadersJSON(profileId: savedS3.id))
        XCTAssertNil(deletedKcToken)
        XCTAssertNil(deletedKcAK)
        XCTAssertNil(deletedKcHeaders)
    }

    func testImageHostStoreExternalSharesStrict500FIFOCapAndDeduplication() async throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appendingPathComponent(StoragePaths.imageHostsFileName)
        let keychain = InMemoryKeychainStore()
        let store = ImageHostStore(fileURL: fileURL, keychain: keychain)

        // Insert 520 records sequentially; newest (519) sits at index 0, oldest 0..19 evicted FIFO.
        for idx in 0 ..< 520 {
            let record = ExternalShareRecord(
                id: "ext_\(idx)",
                profileId: "ihp_smms",
                profileName: "SM.MS",
                providerType: ImageHostProviderType.smms.rawValue,
                title: "Image \(idx)",
                url: "https://cdn.example.invalid/img_\(idx).jpg",
                createdAt: Int64(1_700_000_000_000 + idx)
            )
            await store.addExternalShare(record)
        }

        let allShares = await store.getExternalShares(limit: 600)
        XCTAssertEqual(allShares.count, 500)
        XCTAssertEqual(allShares.first?.id, "ext_519")
        XCTAssertEqual(allShares.last?.id, "ext_20")
        XCTAssertFalse(allShares.contains { $0.id == "ext_0" || $0.id == "ext_19" })

        // Re-adding an existing URL deduplicates and promotes it to index 0 while staying at 500.
        await store.addExternalShare(
            ExternalShareRecord(
                id: "ext_readded",
                profileId: "ihp_smms",
                profileName: "SM.MS",
                providerType: ImageHostProviderType.smms.rawValue,
                title: "Promoted 20",
                url: "https://cdn.example.invalid/img_20.jpg"
            )
        )
        let afterDedup = await store.getExternalShares(limit: 600)
        XCTAssertEqual(afterDedup.count, 500)
        XCTAssertEqual(afterDedup.first?.id, "ext_readded")
        XCTAssertEqual(afterDedup.last?.id, "ext_21")

        // Verify persistence across restart.
        let restarted = ImageHostStore(fileURL: fileURL, keychain: keychain)
        let recovered = await restarted.getExternalShares(limit: 600)
        XCTAssertEqual(recovered.count, 500)
        XCTAssertEqual(recovered.first?.id, "ext_readded")

        // Remove single and clear all.
        await restarted.removeExternalShare(id: "ext_readded")
        let afterRemove = await restarted.getExternalShares(limit: 600)
        XCTAssertEqual(afterRemove.count, 499)

        await restarted.clearExternalShares()
        let afterClear = await restarted.getExternalShares(limit: 100)
        XCTAssertTrue(afterClear.isEmpty)
    }

    // MARK: - 9. DiskMediaCache (Memory 24 MiB / 8 MiB Budgets & Disk LRU Eviction)

    func testDiskMediaCacheBudgetsMemoryLRUAndDiskLRUEviction() async throws {
        let dir = try makeTempDirectory()

        // Verify standard Main App (24 MiB) & Keyboard Extension (8 MiB) memory budget factories.
        let mainCache = DiskMediaCache.mainApp(directoryURL: dir.appendingPathComponent("main"))
        let keyboardCache = DiskMediaCache.keyboardExtension(directoryURL: dir.appendingPathComponent("kbd"))
        let mainLimit = await mainCache.memoryLimitBytes
        let kbdLimit = await keyboardCache.memoryLimitBytes
        XCTAssertEqual(mainLimit, 24 * 1024 * 1024)
        XCTAssertEqual(kbdLimit, 8 * 1024 * 1024)

        // Deterministic memory LRU eviction test (budget = 100 bytes).
        let cache = DiskMediaCache(
            directoryURL: dir.appendingPathComponent("lru"),
            memoryLimitBytes: 100,
            diskLimitBytes: 250
        )

        let bytes40A = Data(repeating: 0xAA, count: 40)
        let bytes40B = Data(repeating: 0xBB, count: 40)
        let bytes40C = Data(repeating: 0xCC, count: 40)

        await cache.storeInMemoryOnly(bytes40A, forKey: "mem_a", category: .thumbnail)
        await cache.storeInMemoryOnly(bytes40B, forKey: "mem_b", category: .thumbnail)
        // Touch mem_a so mem_b becomes least-recently-used.
        let hitA = await cache.memoryData(forKey: "mem_a", category: .thumbnail)
        XCTAssertEqual(hitA, bytes40A)

        // Adding 40 bytes pushes total to 120 > 100 -> mem_b must be evicted.
        await cache.storeInMemoryOnly(bytes40C, forKey: "mem_c", category: .thumbnail)
        let memAfterEvict = await cache.totalMemoryBytes()
        let memB = await cache.memoryData(forKey: "mem_b", category: .thumbnail)
        let memAStill = await cache.memoryData(forKey: "mem_a", category: .thumbnail)
        let memCStill = await cache.memoryData(forKey: "mem_c", category: .thumbnail)
        XCTAssertEqual(memAfterEvict, 80)
        XCTAssertNil(memB)
        XCTAssertEqual(memAStill, bytes40A)
        XCTAssertEqual(memCStill, bytes40C)

        // Clear memory before testing disk LRU eviction (diskLimitBytes = 250).
        await cache.clearMemoryCache()
        let memCleared = await cache.totalMemoryBytes()
        XCTAssertEqual(memCleared, 0)

        let disk100A = Data(repeating: 0x11, count: 100)
        let disk100B = Data(repeating: 0x22, count: 100)
        let disk100C = Data(repeating: 0x33, count: 100)

        let urlA = try await cache.store(
            disk100A,
            forKey: "disk_a",
            category: .preview,
            fileExtension: "jpg",
            cacheInMemory: false
        )
        _ = try await cache.store(
            disk100B,
            forKey: "disk_b",
            category: .preview,
            fileExtension: "jpg",
            cacheInMemory: false
        )
        XCTAssertEqual(urlA.pathExtension, "jpg")

        // Touch disk_a via existingFileURL so disk_b becomes least-recently-used.
        let existingA = await cache.existingFileURL(forKey: "disk_a", category: .preview, fileExtension: "jpg")
        XCTAssertEqual(existingA, urlA)

        // Storing 100 more bytes (total 300 > 250) evicts disk_b while keeping disk_a and disk_c.
        _ = try await cache.store(
            disk100C,
            forKey: "disk_c",
            category: .original,
            fileExtension: "mp4",
            cacheInMemory: false
        )

        let existingB = await cache.existingFileURL(forKey: "disk_b", category: .preview, fileExtension: "jpg")
        let existingAAfter = await cache.existingFileURL(forKey: "disk_a", category: .preview, fileExtension: "jpg")
        let existingCAfter = await cache.existingFileURL(forKey: "disk_c", category: .original, fileExtension: "mp4")
        let stats = await cache.stats()

        XCTAssertNil(existingB)
        XCTAssertNotNil(existingAAfter)
        XCTAssertNotNil(existingCAfter)
        XCTAssertEqual(stats.diskBytes, 200)
        XCTAssertEqual(stats.diskFileCount, 2)
        XCTAssertEqual(stats.bytesByCategory[.preview], 100)
        XCTAssertEqual(stats.bytesByCategory[.original], 100)

        // Verify importFile + category clear + clearAll.
        let stagingFile = dir.appendingPathComponent("external_sample.jpg")
        try Data(repeating: 0x77, count: 40).write(to: stagingFile)
        let importedURL = try await cache.importFile(
            from: stagingFile,
            forKey: "imported_thumb",
            category: .thumbnail,
            fileExtension: "jpg",
            moveSource: false
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: importedURL.path))
        let readImported = await cache.data(forKey: "imported_thumb", category: .thumbnail, fileExtension: "jpg")
        XCTAssertEqual(readImported?.count, 40)

        await cache.clearDiskCache(category: .thumbnail)
        let thumbBytesAfterClear = await cache.totalDiskBytes(category: .thumbnail)
        XCTAssertEqual(thumbBytesAfterClear, 0)

        await cache.clearAll()
        let finalStats = await cache.stats()
        XCTAssertEqual(finalStats.diskBytes, 0)
        XCTAssertEqual(finalStats.diskFileCount, 0)
        XCTAssertEqual(finalStats.memoryBytes, 0)
        XCTAssertEqual(finalStats.memoryItemCount, 0)
    }
}
