import Foundation
@testable import PictureManagerCore
import XCTest

// MARK: - Deterministic Test Doubles

private final class FailingKeychainStore: KeychainStoreProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var shouldFailWrites: Bool
    private var storage: [String: String] = [:]

    init(shouldFailWrites: Bool = true) {
        self.shouldFailWrites = shouldFailWrites
    }

    func setShouldFailWrites(_ fail: Bool) {
        lock.withLock {
            shouldFailWrites = fail
        }
    }

    func readString(account: String) async throws -> String? {
        lock.withLock { storage[account] }
    }

    func writeString(_ value: String, account: String) async throws {
        let fail = lock.withLock { shouldFailWrites }
        if fail {
            throw APIError.fileReadFailed("Simulated Keychain write failure")
        }
        lock.withLock {
            storage[account] = value
        }
    }

    func delete(account: String) async throws {
        lock.withLock {
            _ = storage.removeValue(forKey: account)
        }
    }

    func isUsingFallbackDefaultAccessGroup() async -> Bool {
        false
    }
}

private final class AuditCountingPhotoProvider: PhotoLibraryScannerProtocol, PhotoAssetFileProviding, PhotoAssetCleaning, @unchecked Sendable {
    private let lock = NSLock()
    let authState: PhotoLibraryAuthState
    let entries: [LocalMediaEntry]
    let sourceFilesByAssetId: [String: URL]
    let stageAsTemporaryCopy: Bool
    private let stagingDir: URL
    private var acquireCounts: [String: Int] = [:]
    private var createdTempFiles: [String: [URL]] = [:]

    init(
        authState: PhotoLibraryAuthState = .authorized,
        entries: [LocalMediaEntry],
        sourceFilesByAssetId: [String: URL],
        stagingDir: URL,
        stageAsTemporaryCopy: Bool = true
    ) {
        self.authState = authState
        self.entries = entries
        self.sourceFilesByAssetId = sourceFilesByAssetId
        self.stagingDir = stagingDir
        self.stageAsTemporaryCopy = stageAsTemporaryCopy
    }

    func authorizationStatus() -> PhotoLibraryAuthState { authState }
    func requestReadWriteAuthorization() async -> PhotoLibraryAuthState { authState }
    func scanLocalFolders() async throws -> [LocalFolderSummary] { [] }

    func queryWhitelistedEntries(
        whitelistFolders: Set<String>,
        allowImages: Bool,
        allowGif: Bool,
        allowVideo: Bool,
        allowedImageExts: Set<String>,
        allowedVideoExts: Set<String>
    ) async throws -> [LocalMediaEntry] {
        _ = (allowImages, allowGif, allowVideo, allowedImageExts, allowedVideoExts)
        return entries.filter { whitelistFolders.contains($0.folder) }
    }

    func discoverWritableDownloadAlbums(
        lastUsedAlbum: String,
        customAlbums: [String]
    ) async -> [LocalDownloadTarget] {
        MediaDownloadTargetPlanner.buildTargets(
            lastUsedAlbum: lastUsedAlbum,
            customAlbums: customAlbums,
            discoveredAlbums: []
        )
    }

    func acquireReadableOriginalFile(
        assetIdentifier: String,
        isVideo: Bool,
        expectedSizeBytes: Int64
    ) async throws -> StagedMediaFile {
        _ = (isVideo, expectedSizeBytes)
        guard let sourceURL = sourceFilesByAssetId[assetIdentifier] else {
            throw APIError.fileReadFailed("Missing fixture for \(assetIdentifier)")
        }
        let attrs = try FileManager.default.attributesOfItem(atPath: sourceURL.path)
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0

        if stageAsTemporaryCopy {
            try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            let copyURL = stagingDir.appendingPathComponent("stage_\(UUID().uuidString)_\(sourceURL.lastPathComponent)")
            try FileManager.default.copyItem(at: sourceURL, to: copyURL)
            lock.withLock {
                acquireCounts[assetIdentifier, default: 0] += 1
                createdTempFiles[assetIdentifier, default: []].append(copyURL)
            }
            return StagedMediaFile(fileURL: copyURL, actualSizeBytes: size, isTemporary: true)
        }

        lock.withLock {
            acquireCounts[assetIdentifier, default: 0] += 1
        }
        return StagedMediaFile(fileURL: sourceURL, actualSizeBytes: size, isTemporary: false)
    }

    func acquireCount(for assetIdentifier: String) -> Int {
        lock.withLock { acquireCounts[assetIdentifier, default: 0] }
    }

    func tempFiles(for assetIdentifier: String) -> [URL] {
        lock.withLock { createdTempFiles[assetIdentifier] ?? [] }
    }

    func inspectLocalAsset(identifier: String) async -> LocalAssetInspection {
        guard let url = sourceFilesByAssetId[identifier],
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (attrs[.size] as? NSNumber)?.int64Value else {
            return .missing
        }
        return .present(stableSize: size)
    }

    func batchDeleteAssets(identifiers: [String]) async throws -> Int {
        identifiers.count
    }
}

private actor AuditPreferencesMock: PreferencesStoreProtocol {
    var snapshot: AppPreferencesSnapshot

    init(snapshot: AppPreferencesSnapshot) {
        self.snapshot = snapshot
    }

    func loadSnapshot() async -> AppPreferencesSnapshot { snapshot }
    func getServerUrl() async -> String { snapshot.serverUrl }
    func setServerUrl(_ url: String) async { snapshot.serverUrl = AppPreferencesSnapshot.normalizeServerURL(url) }
    func getAPIToken() async -> String { snapshot.apiToken }
    func setAPIToken(_ token: String) async { snapshot.apiToken = token }
    func isConfigured() async -> Bool { snapshot.isConfigured }
    func saveAccountSession(token: String, email: String, displayName: String, isOwner: Bool) async {
        snapshot.apiToken = token
        snapshot.userEmail = email
        snapshot.userDisplayName = displayName
        snapshot.userIsOwner = isOwner
        snapshot.selectedFolders = []
    }
    func clearAccountSession() async {
        snapshot.apiToken = ""
        snapshot.selectedFolders = []
    }
    func getSelectedFolders() async -> [String] { snapshot.selectedFolders }
    func setSelectedFolders(_ folders: [String]) async { snapshot.selectedFolders = folders }
    func getGalleryGridColumns() async -> Int { snapshot.galleryGridCols }
    func setGalleryGridColumns(_ cols: Int) async { snapshot.galleryGridCols = cols }
    func getSyncWhitelistFolders() async -> [String] { snapshot.syncWhitelistFolders }
    func setSyncWhitelistFolders(_ folders: [String]) async { snapshot.syncWhitelistFolders = folders }
    func isAutoSyncEnabled() async -> Bool { snapshot.autoSyncEnabled }
    func setAutoSyncEnabled(_ enabled: Bool) async { snapshot.autoSyncEnabled = enabled }
    func isWifiOnlySync() async -> Bool { snapshot.wifiOnlySync }
    func setWifiOnlySync(_ wifiOnly: Bool) async { snapshot.wifiOnlySync = wifiOnly }
    func isSyncImagesEnabled() async -> Bool { snapshot.syncImagesEnabled }
    func setSyncImagesEnabled(_ enabled: Bool) async { snapshot.syncImagesEnabled = enabled }
    func isSyncGifEnabled() async -> Bool { snapshot.syncGifEnabled }
    func setSyncGifEnabled(_ enabled: Bool) async { snapshot.syncGifEnabled = enabled }
    func isSyncVideoEnabled() async -> Bool { snapshot.syncVideoEnabled }
    func setSyncVideoEnabled(_ enabled: Bool) async { snapshot.syncVideoEnabled = enabled }
    func getSyncImageFormats() async -> Set<String> { snapshot.syncImageFormats }
    func setSyncImageFormats(_ formats: Set<String>) async { snapshot.syncImageFormats = formats }
    func getSyncVideoFormats() async -> Set<String> { snapshot.syncVideoFormats }
    func setSyncVideoFormats(_ formats: Set<String>) async { snapshot.syncVideoFormats = formats }
    func isAutoClearSearchEnabled() async -> Bool { snapshot.autoClearSearchEnabled }
    func setAutoClearSearchEnabled(_ enabled: Bool) async { snapshot.autoClearSearchEnabled = enabled }
    func isAutoClearOnChatSwitchEnabled() async -> Bool { snapshot.autoClearOnChatSwitch }
    func setAutoClearOnChatSwitchEnabled(_ enabled: Bool) async { snapshot.autoClearOnChatSwitch = enabled }
    func isAutoClearOnTimeoutEnabled() async -> Bool { snapshot.autoClearOnTimeout }
    func setAutoClearOnTimeoutEnabled(_ enabled: Bool) async { snapshot.autoClearOnTimeout = enabled }
    func getAutoClearSearchSeconds() async -> Int { snapshot.autoClearSearchSeconds }
    func setAutoClearSearchSeconds(_ seconds: Int) async { snapshot.autoClearSearchSeconds = seconds }
    func isAutoCleanAfterTagEnabled() async -> Bool { snapshot.autoCleanAfterTagEnabled }
    func setAutoCleanAfterTagEnabled(_ enabled: Bool) async { snapshot.autoCleanAfterTagEnabled = enabled }
    func getAutoCleanMode() async -> AutoCleanMode { snapshot.autoCleanMode }
    func setAutoCleanMode(_ mode: AutoCleanMode) async { snapshot.autoCleanMode = mode }
    func isAutoCleanRequireCloudArchive() async -> Bool { snapshot.autoCleanRequireCloudArchive }
    func setAutoCleanRequireCloudArchive(_ required: Bool) async { snapshot.autoCleanRequireCloudArchive = required }
    func isAutoCleanIncludeManual() async -> Bool { snapshot.autoCleanIncludeManual }
    func setAutoCleanIncludeManual(_ include: Bool) async { snapshot.autoCleanIncludeManual = include }
    func isAutoCleanUseSystemTrash() async -> Bool { snapshot.autoCleanUseSystemTrash }
    func setAutoCleanUseSystemTrash(_ enabled: Bool) async { snapshot.autoCleanUseSystemTrash = enabled }
    func getLastAutoCleanSummary() async -> String { snapshot.lastAutoCleanSummary }
    func setLastAutoCleanSummary(_ summary: String) async { snapshot.lastAutoCleanSummary = summary }
    func getAISearchProfiles() async -> [AISearchProfile] { snapshot.aiSearchProfiles }
    func getActiveAIProfileId() async -> String { snapshot.activeAIProfileId }
    func setActiveAIProfileId(_ id: String) async { snapshot.activeAIProfileId = id }
    func getActiveAIProfile() async -> AISearchProfile { snapshot.activeAIProfile }
    func saveAISearchProfile(_ profile: AISearchProfile, setActive: Bool) async -> AISearchProfile {
        _ = setActive
        return profile
    }
    func deleteAISearchProfile(id: String) async -> Bool {
        _ = id
        return false
    }
    func getLastDownloadAlbum() async -> String { snapshot.lastDownloadAlbum }
    func setLastDownloadAlbum(_ albumName: String) async { snapshot.lastDownloadAlbum = albumName }
    func getCustomDownloadAlbums() async -> [String] { snapshot.customDownloadAlbums }
    func addCustomDownloadAlbum(_ albumName: String) async { snapshot.customDownloadAlbums.append(albumName) }
    func removeCustomDownloadAlbum(_ albumName: String) async {
        snapshot.customDownloadAlbums.removeAll { $0 == albumName }
    }
}

private actor AuditSyncCacheMock: SyncCacheStoreProtocol {
    private var map: [String: String] = [:]

    func isSynced(scopedKey: String) async -> Bool { map[scopedKey] != nil }
    func syncedSha(forEntryCacheKey entryCacheKey: String) async -> String? {
        map.first { $0.key.hasSuffix("|\(entryCacheKey)") }?.value
    }
    func markSynced(scopedKey: String, sha256: String) async { map[scopedKey] = sha256.lowercased() }
    func clearAll() async { map.removeAll() }
    func count() async -> Int { map.count }
}

private actor AuditLedgerMock: AutoCleanLedgerProtocol {
    private var map: [String: PendingCleanupEntry] = [:]

    func allPendingReceipts() async -> [String: PendingCleanupEntry] { map }
    func upsertReceipt(_ entry: PendingCleanupEntry) async { map[entry.sha256.lowercased()] = entry }
    func removeReceipts(sha256s: [String]) async {
        for sha in sha256s {
            map.removeValue(forKey: sha.lowercased())
        }
    }
    func count() async -> Int { map.count }
    func clearAll() async { map.removeAll() }
}

private actor AuditAPIClientMock: APIClientProtocol {
    var existingHashes: Set<String> = []
    private var cleanupCallCount = 0
    private var cleanupResponder: (@Sendable (Int, [String]) -> CleanupEligibleResult)?

    func setExistingHashes(_ hashes: Set<String>) {
        existingHashes = Set(hashes.map { $0.lowercased() })
    }

    func setCleanupResponder(_ responder: @escaping @Sendable (Int, [String]) -> CleanupEligibleResult) {
        cleanupResponder = responder
    }

    func recordedCleanupCallCount() -> Int {
        cleanupCallCount
    }

    func checkSyncHashes(
        serverUrl: String,
        token: String,
        hashes: [String],
        libraryIds: [String]
    ) async throws -> HashCheckResult {
        _ = (serverUrl, token, libraryIds)
        return HashCheckResult(
            libraryIds: ["lib_audit_1"],
            libraryNames: ["审计测试库"],
            libraryId: "lib_audit_1",
            libraryName: "审计测试库",
            existing: existingHashes.intersection(Set(hashes.map { $0.lowercased() }))
        )
    }

    func checkCleanupEligible(
        serverUrl: String,
        token: String,
        sha256s: [String],
        requireColdArchived: Bool,
        includeManual: Bool
    ) async throws -> CleanupEligibleResult {
        _ = (serverUrl, token, requireColdArchived, includeManual)
        cleanupCallCount += 1
        if let cleanupResponder {
            return cleanupResponder(cleanupCallCount, sha256s)
        }
        return CleanupEligibleResult()
    }

    func uploadThumbJPEG(serverUrl: String, token: String, assetId: String, jpegData: Data, libraryIds: [String]) async throws {
        _ = (serverUrl, token, assetId, jpegData, libraryIds)
    }
    func uploadPreviewJPEG(serverUrl: String, token: String, assetId: String, jpegData: Data, libraryIds: [String]) async throws {
        _ = (serverUrl, token, assetId, jpegData, libraryIds)
    }

    func checkHealth(serverUrl: String) async throws -> HealthStatus { HealthStatus() }
    func loginWithEmail(serverUrl: String, email: String, password: String, deviceLabel: String) async throws -> AuthResult { throw APIError.notConfigured }
    func registerWithEmail(serverUrl: String, email: String, password: String, inviteCode: String, displayName: String?, deviceLabel: String) async throws -> AuthResult { throw APIError.notConfigured }
    func bindEmail(serverUrl: String, token: String, email: String, password: String?, currentPassword: String?, displayName: String?) async throws -> AuthResult { throw APIError.notConfigured }
    func logout(serverUrl: String, token: String) async {}
    func fetchMe(serverUrl: String, token: String) async throws -> UserProfile { UserProfile() }
    func fetchStats(serverUrl: String, token: String) async throws -> StatsResponse { StatsResponse() }
    func createInviteCode(serverUrl: String, token: String, note: String, maxUses: Int) async throws -> InviteInfo { throw APIError.notConfigured }
    func fetchFolders(serverUrl: String, token: String, scope: SearchScope, libraryId: String?) async throws -> [FolderItem] { [] }
    func search(serverUrl: String, token: String, query: String, scope: SearchScope, limit: Int, offset: Int, mode: SearchMode, folders: [String], libraryId: String?, sort: SortMode, filter: FilterMode) async throws -> SearchResponse { SearchResponse() }
    func testAISearchProfile(serverUrl: String, token: String, profile: AISearchProfile) async throws -> AIProviderTestResult { throw APIError.notConfigured }
    func aiSearch(serverUrl: String, token: String, query: String, profile: AISearchProfile, scope: SearchScope, folders: [String], libraryId: String?, limit: Int) async throws -> AISearchResponse { throw APIError.notConfigured }
    func fetchLibraries(serverUrl: String, token: String) async throws -> [LibraryInfo] { [] }
    func createLibrary(serverUrl: String, token: String, request: CreateLibraryRequest) async throws -> [LibraryInfo] { [] }
    func updateLibrary(serverUrl: String, token: String, libraryId: String, request: UpdateLibraryRequest) async throws -> [LibraryInfo] { [] }
    func deleteOrLeaveLibrary(serverUrl: String, token: String, libraryId: String) async throws -> [LibraryInfo] { [] }
    func shareLibrary(serverUrl: String, token: String, libraryId: String, targetEmail: String, permission: String) async throws -> [LibraryInfo] { [] }
    func revokeLibraryShare(serverUrl: String, token: String, libraryId: String, targetUserId: String) async throws -> [LibraryInfo] { [] }
    func deleteSingleItem(serverUrl: String, token: String, libraryId: String, itemId: String) async throws {}
    func deleteItemsBatch(serverUrl: String, token: String, items: [ItemRefByItemId]) async throws -> BatchDeleteResult { throw APIError.notConfigured }
    func transferItems(serverUrl: String, token: String, action: TransferAction, items: [ItemRefByItemId], targetLibraryIds: [String]) async throws -> TransferResult { throw APIError.notConfigured }
    func updateItemTags(serverUrl: String, token: String, libraryId: String, itemId: String, userTags: [String]?, blockedTags: [String]?, summary: String?) async throws -> TagUpdateResult { throw APIError.notConfigured }
    func batchUpdateTags(serverUrl: String, token: String, items: [ItemRefById], addUserTags: [String], removeUserTags: [String], addBlockedTags: [String], removeBlockedTags: [String]) async throws -> BatchTagResult { throw APIError.notConfigured }
    func listQuickTags(serverUrl: String, token: String) async throws -> [QuickTagItem] { [] }
    func addQuickTag(serverUrl: String, token: String, tag: String, groupName: String) async throws -> [QuickTagItem] { [] }
    func deleteQuickTag(serverUrl: String, token: String, tag: String) async throws -> [QuickTagItem] { [] }
    func setItemStarred(serverUrl: String, token: String, item: ItemRefById, starred: Bool) async throws -> StarUpdateResult { throw APIError.notConfigured }
    func recordItemsSent(serverUrl: String, token: String, items: [ItemRefById]) async {}
    func resetSendStats(serverUrl: String, token: String, item: ItemRefById?) async throws -> Int { 0 }
    func fetchTrash(serverUrl: String, token: String) async throws -> TrashListResponse { TrashListResponse() }
    func restoreTrashItem(serverUrl: String, token: String, trashId: String) async throws -> TrashRestoreResult { throw APIError.notConfigured }
    func restoreAllTrash(serverUrl: String, token: String) async throws -> Int { 0 }
    func permanentlyDeleteTrashItem(serverUrl: String, token: String, trashId: String) async throws -> Int64 { 0 }
    func emptyTrash(serverUrl: String, token: String) async throws -> Int { 0 }
    func createPublicShares(serverUrl: String, token: String, items: [ItemRefByItemId], variant: SelfHostedShareVariant, expiresDays: Int, confirmPrivate: Bool) async throws -> SelfHostedSharesResponse { throw APIError.notConfigured }
    func listPublicShares(serverUrl: String, token: String, limit: Int) async throws -> SelfHostedSharesResponse { throw APIError.notConfigured }
    func revokePublicShare(serverUrl: String, token: String, shareCode: String) async throws {}
    func fetchMediaData(serverUrl: String, token: String, relativeOrAbsoluteUrl: String, timeoutSeconds: TimeInterval) async throws -> Data { Data() }
    func downloadMediaToFile(serverUrl: String, token: String, relativeOrAbsoluteUrl: String, destinationURL: URL, onProgress: (@Sendable (Int64, Int64) -> Void)?) async throws -> (bytesWritten: Int64, contentType: String?) { (0, nil) }
}

private actor AuditChunkUploaderMock: ChunkUploaderProtocol {
    var uploadedFiles: [UploadMetadata] = []
    var failAfterUploads: Int?
    var lateCallbacksToFireAfterSecondFile: (@Sendable () -> Void)?

    func setFailAfterUploads(_ count: Int?) {
        failAfterUploads = count
    }

    func uploadOriginalDirect(
        serverUrl: String,
        token: String,
        fileURL: URL,
        metadata: UploadMetadata,
        onBytesWritten: (@Sendable (Int64) -> Void)?
    ) async throws -> UploadResponse {
        _ = (serverUrl, token)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path), "Staged file must still exist during upload")

        if let limit = failAfterUploads, uploadedFiles.count >= limit {
            throw APIError.unauthorized("模拟中途登录失效")
        }

        // Emit throttled progress chunks + capture a stale callback closure from file 1
        // to invoke late during file 2 and prove activeFileGeneration blocks progress regression.
        let half = max(1, metadata.sizeBytes / 2)
        onBytesWritten?(half)
        if uploadedFiles.isEmpty, let onBytesWritten {
            lateCallbacksToFireAfterSecondFile = {
                onBytesWritten(1)
            }
        } else if let staleCallback = lateCallbacksToFireAfterSecondFile {
            lateCallbacksToFireAfterSecondFile = nil
            staleCallback()
        }
        onBytesWritten?(metadata.sizeBytes - half)

        uploadedFiles.append(metadata)
        return UploadResponse(
            ok: true,
            deduplicated: false,
            assetId: String(metadata.sha256.prefix(16)),
            sha256: metadata.sha256,
            libraryId: "lib_audit_1",
            libraryIds: ["lib_audit_1"]
        )
    }

    func uploadChunked(
        serverUrl: String,
        token: String,
        fileURL: URL,
        metadata: UploadMetadata,
        chunkSize: Int,
        onBytesWritten: (@Sendable (Int64) -> Void)?
    ) async throws -> UploadResponse {
        _ = chunkSize
        return try await uploadOriginalDirect(
            serverUrl: serverUrl,
            token: token,
            fileURL: fileURL,
            metadata: metadata,
            onBytesWritten: onBytesWritten
        )
    }

    func initChunkSession(serverUrl: String, token: String, request: ChunkInitRequest) async throws -> ChunkInitResponse {
        _ = (serverUrl, token, request)
        return ChunkInitResponse(ok: true)
    }

    func queryChunkSessionStatus(serverUrl: String, token: String, sessionId: String) async throws -> ChunkStatusResponse {
        _ = (serverUrl, token, sessionId)
        return ChunkStatusResponse(ok: true)
    }

    func abortChunkSession(serverUrl: String, token: String, sessionId: String) async {}
}

private final class AuditRejectNetworkURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static nonisolated(unsafe) var registeredHosts: Set<String> = []
    private static nonisolated(unsafe) var requestCountByHost: [String: Int] = [:]

    static func register(host: String) {
        lock.withLock {
            _ = registeredHosts.insert(host)
            requestCountByHost[host] = 0
        }
    }

    static func unregister(host: String) {
        lock.withLock {
            _ = registeredHosts.remove(host)
            requestCountByHost.removeValue(forKey: host)
        }
    }

    static func requestCount(for host: String) -> Int {
        lock.withLock { requestCountByHost[host, default: 0] }
    }

    override static func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host else { return false }
        return lock.withLock { registeredHosts.contains(host) }
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        if let host = request.url?.host {
            Self.lock.withLock {
                Self.requestCountByHost[host, default: 0] += 1
            }
        }
        let body = Data(repeating: 0xAB, count: 64)
        if let url = request.url,
           let response = HTTPURLResponse(
               url: url,
               statusCode: 200,
               httpVersion: "HTTP/1.1",
               headerFields: [
                   "Content-Type": "video/x-matroska",
                   "Content-Length": "\(body.count)",
               ]
           ) {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        } else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
        }
    }

    override func stopLoading() {}
}

private actor AuditMockPhotoSaver: PhotoLibraryOriginalSaving {
    private let authState: PhotoLibraryAuthState

    init(authState: PhotoLibraryAuthState = .authorized) {
        self.authState = authState
    }

    func ensureWriteAuthorization(for target: LocalDownloadTarget) async -> PhotoLibraryAuthState {
        _ = target
        return authState
    }

    func saveOriginalToPhotoLibrary(
        fileURL: URL,
        isVideo: Bool,
        originalFilename: String,
        target: LocalDownloadTarget
    ) async throws -> String {
        _ = (fileURL, isVideo, originalFilename, target)
        return "SAVED-ASSET-1"
    }
}

private final class LockedOutcomeArray: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [AutoCleanupOutcome] = []

    func append(_ value: AutoCleanupOutcome) {
        lock.withLock { values.append(value) }
    }

    func all() -> [AutoCleanupOutcome] {
        lock.withLock { values }
    }
}

// MARK: - Core Audit Fixes Test Suite

final class CoreAuditFixTests: XCTestCase {
    private var tempDirs: [URL] = []
    private var suiteNames: [String] = []

    override func tearDown() {
        for suite in suiteNames {
            UserDefaults().removePersistentDomain(forName: suite)
        }
        suiteNames.removeAll()

        for dir in tempDirs {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDirs.removeAll()
        super.tearDown()
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pm-audit-fix-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirs.append(dir)
        return dir
    }

    private func makeSuiteName() -> String {
        let suite = "com.qubaobao.picturemanager.audit.\(UUID().uuidString)"
        UserDefaults().removePersistentDomain(forName: suite)
        suiteNames.append(suite)
        return suite
    }

    // MARK: - 1. DiskMediaCache >diskLimitBytes Self-Eviction Protection

    func testDiskMediaCacheImportLargerThanLimitDoesNotSelfEvictAndEvictsOlderFiles() async throws {
        let dir = try makeTempDir()
        let cache = DiskMediaCache(
            directoryURL: dir.appendingPathComponent("cache", isDirectory: true),
            memoryLimitBytes: 128,
            diskLimitBytes: 200
        )

        // Seed two older files (80 bytes each = 160 <= 200).
        _ = try await cache.store(
            Data(repeating: 0x11, count: 80),
            forKey: "old_1",
            category: .original,
            fileExtension: "mp4",
            cacheInMemory: false
        )
        _ = try await cache.store(
            Data(repeating: 0x22, count: 80),
            forKey: "old_2",
            category: .original,
            fileExtension: "mp4",
            cacheInMemory: false
        )

        // Import an oversized 350-byte file (> 200-byte diskLimitBytes).
        let sourceURL = dir.appendingPathComponent("oversized.mp4")
        let hugePayload = Data(repeating: 0x99, count: 350)
        try hugePayload.write(to: sourceURL)

        let importedURL = try await cache.importFile(
            from: sourceURL,
            forKey: "huge_video",
            category: .original,
            fileExtension: "mp4",
            moveSource: true
        )

        // Newly imported oversized file MUST still exist on disk with exact contents,
        // while older cached files were evicted to reclaim space.
        XCTAssertTrue(FileManager.default.fileExists(atPath: importedURL.path))
        XCTAssertEqual(try Data(contentsOf: importedURL), hugePayload)

        let existingHuge = await cache.existingFileURL(
            forKey: "huge_video",
            category: .original,
            fileExtension: "mp4"
        )
        let existingOld1 = await cache.existingFileURL(forKey: "old_1", category: .original, fileExtension: "mp4")
        let existingOld2 = await cache.existingFileURL(forKey: "old_2", category: .original, fileExtension: "mp4")

        XCTAssertEqual(existingHuge, importedURL)
        XCTAssertNil(existingOld1, "Older file old_1 should be evicted")
        XCTAssertNil(existingOld2, "Older file old_2 should be evicted")
    }

    // MARK: - 2. QuickChips.toggleChip Boundary Protection

    func testToggleChipRespectsASCIIAndSlashBoundariesWithoutCorruptingSubstrings() {
        // Must NOT match or corrupt substring inside W463A
        XCTAssertFalse(QuickChips.containsChip("W463", in: "W463A"))
        XCTAssertEqual(QuickChips.toggleChip("W463", in: "W463A"), "W463A W463")

        // Must NOT match or corrupt slash-delimited W463/W464
        XCTAssertFalse(QuickChips.containsChip("W463", in: "W463/W464"))
        XCTAssertEqual(QuickChips.toggleChip("W463", in: "W463/W464"), "W463/W464 W463")

        // When both W463A and standalone W463 exist, toggling removes ONLY standalone W463
        XCTAssertTrue(QuickChips.containsChip("W463", in: "W463A W463"))
        XCTAssertEqual(QuickChips.toggleChip("W463", in: "W463A W463"), "W463A")

        // Punctuation-separated occurrence leaves W463A intact and removes only the bounded token
        XCTAssertTrue(QuickChips.containsChip("W463", in: "W463A,W463"))
        XCTAssertEqual(QuickChips.toggleChip("W463", in: "W463A,W463"), "W463A,")

        // Removes only the first occurrence when repeated
        XCTAssertEqual(QuickChips.toggleChip("W463", in: "W463 碳纤维 W463"), "碳纤维 W463")

        // Alphanumeric suffix boundary protects 坦克7000 when toggling 坦克700
        XCTAssertFalse(QuickChips.containsChip("坦克700", in: "坦克7000"))
        XCTAssertEqual(QuickChips.toggleChip("坦克700", in: "坦克7000"), "坦克7000 坦克700")

        // Pure CJK chip still toggles cleanly even when adjacent to other text
        XCTAssertTrue(QuickChips.containsChip("前杠", in: "大G前杠"))
        XCTAssertEqual(QuickChips.toggleChip("前杠", in: "大G前杠"), "大G")
    }

    // MARK: - 3. Keychain Migration Preserves Plaintext When Keychain Write Fails

    func testKeychainMigrationDoesNotWipePlaintextSecretsWhenKeychainWriteFails() async throws {
        let dir = try makeTempDir()
        let suiteName = makeSuiteName()
        let inspector = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let failingKeychain = FailingKeychainStore(shouldFailWrites: true)

        // Part A: AppPreferencesStore legacy inline AI API key + legacy api_token
        let legacyAIKey = "sk-legacy-must-survive-keychain-failure-123"
        let legacyToken = "pmu_legacy_token_must_survive_failure_999"
        let legacyAIJSON = """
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
            "api_key": "\(legacyAIKey)",
            "model": "gpt-4o-mini"
          }
        ]
        """
        inspector.set(legacyAIJSON, forKey: AppPreferencesKey.aiSearchProfilesJson.rawValue)
        inspector.set(legacyToken, forKey: AppPreferencesKey.apiToken.rawValue)

        let prefsStore = AppPreferencesStore(suiteName: suiteName, keychain: failingKeychain)
        let loadedProfiles = await prefsStore.getAISearchProfiles()
        let loadedToken = await prefsStore.getAPIToken()

        XCTAssertEqual(loadedProfiles.first(where: { $0.id == "legacy_openai" })?.apiKey, legacyAIKey)
        XCTAssertEqual(loadedToken, legacyToken)

        // Plaintext MUST NOT have been wiped from UserDefaults because Keychain writes failed!
        let persistedAIJSON = inspector.string(forKey: AppPreferencesKey.aiSearchProfilesJson.rawValue) ?? ""
        let persistedToken = inspector.string(forKey: AppPreferencesKey.apiToken.rawValue) ?? ""
        XCTAssertTrue(persistedAIJSON.contains(legacyAIKey), "Inline AI key must survive failed Keychain write")
        XCTAssertEqual(persistedToken, legacyToken, "Legacy api_token must survive failed Keychain write")

        // Once Keychain recovers, subsequent load migrates cleanly and scrubs UserDefaults.
        failingKeychain.setShouldFailWrites(false)
        _ = await prefsStore.getAISearchProfiles()
        _ = await prefsStore.getAPIToken()
        let scrubbedAIJSON = inspector.string(forKey: AppPreferencesKey.aiSearchProfilesJson.rawValue) ?? ""
        XCTAssertFalse(scrubbedAIJSON.contains(legacyAIKey))
        XCTAssertNil(inspector.string(forKey: AppPreferencesKey.apiToken.rawValue))
        let migratedAIKey = try await failingKeychain.readString(
            account: KeychainAccountKey.aiProfileAPIKey(profileId: "legacy_openai")
        )
        let migratedToken = try await failingKeychain.readString(account: KeychainAccountKey.apiToken)
        XCTAssertEqual(migratedAIKey, legacyAIKey)
        XCTAssertEqual(migratedToken, legacyToken)

        // Part B: ImageHostStore legacy plaintext secrets on disk
        let hostFileURL = dir.appendingPathComponent("image_hosts.json")
        let legacyHostToken = "ih_token_must_survive_failure"
        let legacyHostAK = "AKIA_MUST_SURVIVE_FAILURE"
        let legacyHostJSON = """
        {
          "initialized": true,
          "active_profile_id": "custom_s3",
          "profiles": [
            {
              "id": "self_hosted_default",
              "name": "自建服务器图床（默认）",
              "type": "self_hosted"
            },
            {
              "id": "custom_s3",
              "name": "Legacy S3",
              "type": "s3",
              "endpoint": "https://s3.example.invalid",
              "token": "\(legacyHostToken)",
              "access_key": "\(legacyHostAK)",
              "bucket_or_repo": "pics"
            }
          ],
          "external_shares": []
        }
        """
        try Data(legacyHostJSON.utf8).write(to: hostFileURL)

        failingKeychain.setShouldFailWrites(true)
        let hostStore = ImageHostStore(fileURL: hostFileURL, keychain: failingKeychain)
        let loadedHost = await hostStore.getProfile(id: "custom_s3")
        XCTAssertEqual(loadedHost?.token, legacyHostToken)
        XCTAssertEqual(loadedHost?.accessKey, legacyHostAK)

        let diskAfterFail = try String(contentsOf: hostFileURL, encoding: .utf8)
        XCTAssertTrue(diskAfterFail.contains(legacyHostToken), "Disk token must survive failed Keychain migration")
        XCTAssertTrue(diskAfterFail.contains(legacyHostAK), "Disk access_key must survive failed Keychain migration")
    }

    // MARK: - 4. LocalSyncEngine Single-Staging, actualSize Fallback & Monotonic Progress

    func testLocalSyncEngineStagesEachFileOncePropagatesActualSizeAndNeverRegressesProgress() async throws {
        let dir = try makeTempDir()
        let stageDir = dir.appendingPathComponent("staging", isDirectory: true)

        let file1URL = dir.appendingPathComponent("new_one.mp4")
        let file2URL = dir.appendingPathComponent("new_two.mp4")
        let file3URL = dir.appendingPathComponent("already_synced.mp4")
        let data1 = Data(repeating: 0x31, count: 4096)
        let data2 = Data(repeating: 0x32, count: 8192)
        let data3 = Data(repeating: 0x33, count: 2048)
        try data1.write(to: file1URL)
        try data2.write(to: file2URL)
        try data3.write(to: file3URL)
        let sha3 = try ImageDownsampler.computeFileSHA256(at: file3URL)

        // Intentionally set sizeBytes == 0 on entry 1 to verify actualSize fallback!
        let entry1 = LocalMediaEntry(
            assetIdentifier: "ASSET-SINGLE-1",
            folder: "Camera",
            filename: "new_one.mp4",
            mimeType: "video/mp4",
            isVideo: true,
            sizeBytes: 0,
            dateModifiedSec: 1_700_000_001
        )
        let entry2 = LocalMediaEntry(
            assetIdentifier: "ASSET-SINGLE-2",
            folder: "Camera",
            filename: "new_two.mp4",
            mimeType: "video/mp4",
            isVideo: true,
            sizeBytes: Int64(data2.count),
            dateModifiedSec: 1_700_000_002
        )
        let entry3 = LocalMediaEntry(
            assetIdentifier: "ASSET-SKIP-3",
            folder: "Camera",
            filename: "already_synced.mp4",
            mimeType: "video/mp4",
            isVideo: true,
            sizeBytes: Int64(data3.count),
            dateModifiedSec: 1_700_000_003
        )

        let provider = AuditCountingPhotoProvider(
            entries: [entry1, entry2, entry3],
            sourceFilesByAssetId: [
                "ASSET-SINGLE-1": file1URL,
                "ASSET-SINGLE-2": file2URL,
                "ASSET-SKIP-3": file3URL,
            ],
            stagingDir: stageDir,
            stageAsTemporaryCopy: true
        )
        let prefs = AuditPreferencesMock(
            snapshot: AppPreferencesSnapshot(
                serverUrl: "http://example.local:8080",
                apiToken: "token-audit-123456",
                syncWhitelistFolders: ["Camera"],
                wifiOnlySync: false
            )
        )
        let cache = AuditSyncCacheMock()
        let ledger = AuditLedgerMock()
        let api = AuditAPIClientMock()
        await api.setExistingHashes([sha3])
        let uploader = AuditChunkUploaderMock()

        let engine = LocalSyncEngine(
            preferences: prefs,
            syncCache: cache,
            autoCleanLedger: ledger,
            apiClient: api,
            chunkUploader: uploader,
            scanner: provider,
            fileProvider: provider,
            wifiCheckProvider: { true }
        )

        // Observe full progress stream to assert uploadedBytes is strictly non-decreasing.
        let stream = await engine.progressStream()
        let observerTask = Task<[SyncProgress], Never> {
            var observed: [SyncProgress] = []
            for await snapshot in stream {
                observed.append(snapshot)
                if !snapshot.running && snapshot.phase == .done {
                    break
                }
            }
            return observed
        }

        await engine.startSync(ignoreWifiGuard: true)
        await engine.waitForCurrentSync()
        let snapshots = await observerTask.value

        // 1. ZERO double-staging: every entry was acquired EXACTLY ONCE!
        XCTAssertEqual(provider.acquireCount(for: "ASSET-SINGLE-1"), 1)
        XCTAssertEqual(provider.acquireCount(for: "ASSET-SINGLE-2"), 1)
        XCTAssertEqual(provider.acquireCount(for: "ASSET-SKIP-3"), 1)

        // 2. All temporary staged copies were cleaned up cleanly (zero disk leak).
        for assetId in ["ASSET-SINGLE-1", "ASSET-SINGLE-2", "ASSET-SKIP-3"] {
            for tempURL in provider.tempFiles(for: assetId) {
                XCTAssertFalse(
                    FileManager.default.fileExists(atPath: tempURL.path),
                    "Temporary staged file \(tempURL.lastPathComponent) must be cleaned up"
                )
            }
        }

        // 3. Monotonic uploadedBytes across entire sync run.
        var maxBytesSeen: Int64 = 0
        for snap in snapshots where snap.totalBytes > 0 {
            XCTAssertGreaterThanOrEqual(
                snap.uploadedBytes,
                maxBytesSeen,
                "uploadedBytes regressed from \(maxBytesSeen) to \(snap.uploadedBytes)"
            )
            maxBytesSeen = max(maxBytesSeen, snap.uploadedBytes)
        }
        let finalSnap = try XCTUnwrap(snapshots.last)
        XCTAssertEqual(finalSnap.phase, .done)
        XCTAssertEqual(finalSnap.uploadedCount, 2)
        XCTAssertEqual(finalSnap.skippedCount, 1)
        XCTAssertEqual(finalSnap.totalBytes, Int64(data1.count + data2.count + data3.count))
        XCTAssertEqual(finalSnap.uploadedBytes, finalSnap.totalBytes)

        // 4. actualSize fallback propagated into PendingCleanupEntry.size when entry.sizeBytes == 0.
        let receipts = await ledger.allPendingReceipts()
        let entry1Receipt = try XCTUnwrap(receipts.values.first { $0.assetIdentifier == "ASSET-SINGLE-1" })
        XCTAssertEqual(entry1Receipt.size, Int64(data1.count))
    }

    // MARK: - 5. AutoCleanEngine Outcome Callback, Stream & Recursive Poll

    func testAutoCleanEngineOutcomeCallbackAndRecursivePolling() async throws {
        let dir = try makeTempDir()
        let fileURL = dir.appendingPathComponent("poll_item.jpg")
        try Data(repeating: 0x55, count: 1024).write(to: fileURL)

        let sha = String(repeating: "e", count: 64)
        let prefs = AuditPreferencesMock(
            snapshot: AppPreferencesSnapshot(
                serverUrl: "http://example.local:8080",
                apiToken: "token-audit-123456",
                syncWhitelistFolders: ["Camera"],
                autoCleanAfterTagEnabled: true
            )
        )
        let cache = AuditSyncCacheMock()
        let ledger = AuditLedgerMock()
        await ledger.upsertReceipt(
            PendingCleanupEntry(
                sha256: sha,
                assetIdentifier: "POLL-ASSET-1",
                folder: "Camera",
                filename: "poll_item.jpg",
                mime: "image/jpeg",
                size: 1024,
                mtime: 100,
                isVideo: false
            )
        )
        let provider = AuditCountingPhotoProvider(
            entries: [],
            sourceFilesByAssetId: ["POLL-ASSET-1": fileURL],
            stagingDir: dir
        )

        // Pass 1 & 2 return pending tagging; Pass 3 returns eligible -> recursive poll must stop!
        let api = AuditAPIClientMock()
        await api.setCleanupResponder { callNumber, _ in
            if callNumber < 3 {
                return CleanupEligibleResult(
                    eligibleShas: [],
                    eligibleItems: [],
                    pendingReasons: [sha: "tagging_pending"]
                )
            }
            return CleanupEligibleResult(
                eligibleShas: [sha],
                eligibleItems: [],
                pendingReasons: [:]
            )
        }

        let callbackOutcomes = LockedOutcomeArray()
        let readyExpectation = expectation(description: "Recursive poll reached eligible outcome")
        let engine = AutoCleanEngine(
            preferences: prefs,
            syncCache: cache,
            ledger: ledger,
            apiClient: api,
            scanner: provider,
            assetCleaner: provider,
            recursivePollIntervalSeconds: 0.05,
            maxRecursivePollRetries: 5,
            onOutcomeUpdated: { outcome in
                callbackOutcomes.append(outcome)
                if outcome.readyAssetIdentifiers == ["POLL-ASSET-1"] {
                    readyExpectation.fulfill()
                }
            }
        )

        // Subscribe to outcomeStream as well to verify stream parity.
        let stream = await engine.outcomeStream()
        let streamTask = Task<[AutoCleanupOutcome], Never> {
            var collected: [AutoCleanupOutcome] = []
            for await out in stream {
                collected.append(out)
                if !out.readyAssetIdentifiers.isEmpty {
                    break
                }
            }
            return collected
        }

        let first = await engine.checkEligibleNow(backfillSyncedWhitelist: false)
        XCTAssertEqual(first.pendingTagCount, 1)
        XCTAssertTrue(first.readyAssetIdentifiers.isEmpty)

        await fulfillment(of: [readyExpectation], timeout: 3.0)
        // Sleep briefly to ensure recursive polling stopped once pendingTagCount == 0.
        try await Task.sleep(nanoseconds: 150_000_000)

        let totalCalls = await api.recordedCleanupCallCount()
        let recorded = callbackOutcomes.all()
        let streamed = await streamTask.value

        XCTAssertEqual(totalCalls, 3, "Should stop polling as soon as pending counts drop to 0")
        XCTAssertEqual(recorded.count, 3)
        XCTAssertEqual(recorded.last?.readyAssetIdentifiers, ["POLL-ASSET-1"])
        XCTAssertEqual(streamed.last?.readyAssetIdentifiers, ["POLL-ASSET-1"])
    }

    func testLocalSyncEngineSchedulesAutoCleanAfterMidBatchAbortWithUploadedItems() async throws {
        let dir = try makeTempDir()
        let file1 = dir.appendingPathComponent("ok_before_abort.mp4")
        let file2 = dir.appendingPathComponent("triggers_abort.mp4")
        try Data(repeating: 0x41, count: 1024).write(to: file1)
        try Data(repeating: 0x42, count: 1024).write(to: file2)

        let entries = [
            LocalMediaEntry(
                assetIdentifier: "ABORT-1",
                folder: "Camera",
                filename: "ok_before_abort.mp4",
                mimeType: "video/mp4",
                isVideo: true,
                sizeBytes: 1024,
                dateModifiedSec: 100
            ),
            LocalMediaEntry(
                assetIdentifier: "ABORT-2",
                folder: "Camera",
                filename: "triggers_abort.mp4",
                mimeType: "video/mp4",
                isVideo: true,
                sizeBytes: 1024,
                dateModifiedSec: 101
            ),
        ]
        let provider = AuditCountingPhotoProvider(
            entries: entries,
            sourceFilesByAssetId: ["ABORT-1": file1, "ABORT-2": file2],
            stagingDir: dir
        )
        let prefs = AuditPreferencesMock(
            snapshot: AppPreferencesSnapshot(
                serverUrl: "http://example.local:8080",
                apiToken: "token-audit-123456",
                syncWhitelistFolders: ["Camera"],
                wifiOnlySync: false,
                autoCleanAfterTagEnabled: true
            )
        )
        let cache = AuditSyncCacheMock()
        let ledger = AuditLedgerMock()
        let api = AuditAPIClientMock()
        let uploader = AuditChunkUploaderMock()
        await uploader.setFailAfterUploads(1) // Upload #1 succeeds, Upload #2 aborts batch (401)

        let autoCleanFired = expectation(description: "Delayed AutoClean triggered despite mid-batch abort")
        let autoClean = AutoCleanEngine(
            preferences: prefs,
            syncCache: cache,
            ledger: ledger,
            apiClient: api,
            scanner: provider,
            assetCleaner: provider,
            onOutcomeUpdated: { _ in
                autoCleanFired.fulfill()
            }
        )

        let engine = LocalSyncEngine(
            preferences: prefs,
            syncCache: cache,
            autoCleanLedger: ledger,
            apiClient: api,
            chunkUploader: uploader,
            scanner: provider,
            fileProvider: provider,
            autoCleanEngine: autoClean,
            wifiCheckProvider: { true },
            autoCleanDelaySeconds: 0.05
        )

        await engine.startSync(ignoreWifiGuard: true)
        await engine.waitForCurrentSync()

        let progress = await engine.currentProgress()
        XCTAssertEqual(progress.phase, .error)
        XCTAssertEqual(progress.uploadedCount, 1)

        await fulfillment(of: [autoCleanFired], timeout: 2.0)
    }

    // MARK: - 6. MediaDownloader Disk Space Guard, Auth Guard, Cookies & MediaStreamLoader Cookies

    func testMediaDownloaderRejectsInsufficientDiskSpaceAndDisablesCookies() async throws {
        let dir = try makeTempDir()
        let host = "dl-preflight-\(UUID().uuidString.lowercased()).test"
        AuditRejectNetworkURLProtocol.register(host: host)
        defer { AuditRejectNetworkURLProtocol.unregister(host: host) }

        let mockConfig = URLSessionConfiguration.default
        mockConfig.protocolClasses = [AuditRejectNetworkURLProtocol.self]
        // Deliberately enable cookies on incoming config to verify MediaDownloader & MediaStreamLoader force them OFF.
        mockConfig.httpShouldSetCookies = true
        mockConfig.httpCookieAcceptPolicy = .always

        let downloader = MediaDownloader(
            scanner: AuditCountingPhotoProvider(entries: [], sourceFilesByAssetId: [:], stagingDir: dir),
            photoSaver: AuditMockPhotoSaver(authState: .authorized),
            sessionConfiguration: mockConfig,
            documentsDirectoryURL: dir.appendingPathComponent("docs", isDirectory: true),
            tempDirectoryURL: dir.appendingPathComponent("tmp", isDirectory: true),
            availableDiskSpaceProvider: { _ in 100 * 1024 * 1024 } // 100 MiB available
        )

        // Verify cookies strictly disabled on MediaDownloader's internal URLSessionConfiguration.
        let dlConfig = await downloader.sessionConfigurationForTesting
        XCTAssertFalse(dlConfig.httpShouldSetCookies)
        XCTAssertEqual(dlConfig.httpCookieAcceptPolicy, .never)
        XCTAssertNil(dlConfig.httpCookieStorage)

        // Verify cookies strictly disabled on MediaStreamLoader's internal URLSessionConfiguration.
        let streamLoader = MediaStreamLoader(token: "tok", sessionConfiguration: mockConfig)
        defer { streamLoader.invalidate() }
        XCTAssertFalse(streamLoader.sessionConfigurationForTesting.httpShouldSetCookies)
        XCTAssertEqual(streamLoader.sessionConfigurationForTesting.httpCookieAcceptPolicy, .never)
        XCTAssertNil(streamLoader.sessionConfigurationForTesting.httpCookieStorage)

        // 50 MiB file needs 50 + 128 = 178 MiB > 100 MiB available -> MUST fail fast before hitting network!
        let largeItem = PictureItem(
            id: "big_vid",
            originalUrl: "/media/lib/lib_1/originals/测试 视频.mp4",
            ext: "mp4",
            mime: "video/mp4",
            mediaKind: "video",
            sizeBytes: 50 * 1024 * 1024
        )
        let target = LocalDownloadTarget(displayName: "QuBaoBao", relativePath: "QuBaoBao")
        let diskResult = await downloader.downloadOriginal(
            item: largeItem,
            to: target,
            serverUrl: "http://\(host)",
            token: "tok-12345678",
            onProgress: nil
        )
        XCTAssertFalse(diskResult.ok)
        XCTAssertTrue(diskResult.error.contains("存储空间不足"))
        XCTAssertEqual(
            AuditRejectNetworkURLProtocol.requestCount(for: host),
            0,
            "Insufficient disk space must reject BEFORE making any network request"
        )

        // PhotoKit denied pre-check fails fast for JPG (0 network requests), while MKV bypasses Photos check & succeeds!
        let deniedDownloader = MediaDownloader(
            scanner: AuditCountingPhotoProvider(
                authState: .denied,
                entries: [],
                sourceFilesByAssetId: [:],
                stagingDir: dir
            ),
            photoSaver: AuditMockPhotoSaver(authState: .denied),
            sessionConfiguration: mockConfig,
            documentsDirectoryURL: dir.appendingPathComponent("docs_denied", isDirectory: true),
            tempDirectoryURL: dir.appendingPathComponent("tmp_denied", isDirectory: true),
            availableDiskSpaceProvider: { _ in 10 * 1024 * 1024 * 1024 }
        )

        let jpgItem = PictureItem(
            id: "jpg_denied",
            originalUrl: "/media/lib/lib_1/originals/photo.jpg",
            ext: "jpg",
            mime: "image/jpeg",
            mediaKind: "image",
            sizeBytes: 1024
        )
        let deniedResult = await deniedDownloader.downloadOriginal(
            item: jpgItem,
            to: target,
            serverUrl: "http://\(host)",
            token: "tok-12345678",
            onProgress: nil
        )
        XCTAssertFalse(deniedResult.ok)
        XCTAssertTrue(deniedResult.error.contains("权限"))
        XCTAssertEqual(AuditRejectNetworkURLProtocol.requestCount(for: host), 0)

        // MKV with non-ASCII path routes directly to Files App without needing PhotoKit authorization!
        let mkvItem = PictureItem(
            id: "mkv_non_ascii",
            originalUrl: "/media/lib/lib_1/originals/中文 视频.mkv",
            ext: "mkv",
            mime: "video/x-matroska",
            mediaKind: "video",
            sizeBytes: 64,
            origName: "中文视频.mkv"
        )
        let mkvResult = await deniedDownloader.downloadOriginal(
            item: mkvItem,
            to: target,
            serverUrl: "http://\(host)",
            token: "tok-12345678",
            onProgress: nil
        )
        XCTAssertTrue(mkvResult.ok, "MKV should bypass PhotoKit auth check and save to Files App: \(mkvResult.error)")
        XCTAssertEqual(mkvResult.destinationKind, .filesApp)
        XCTAssertEqual(AuditRejectNetworkURLProtocol.requestCount(for: host), 1)
    }

    // MARK: - 7. Smart Album Whitelist Matching Across iOS Language Changes

    func testSmartAlbumWhitelistMatchingByIdentifierAndLocaleAliases() {
        // Stable localIdentifier match survives arbitrary localized title changes
        XCTAssertTrue(
            PhotoLibraryScanner.matchesWhitelist(
                collectionIdentifier: "SMART-SCREENSHOTS-UUID/L0/040",
                collectionName: "Screenshots",
                isSmartAlbum: true,
                whitelist: ["SMART-SCREENSHOTS-UUID/L0/040"]
            )
        )

        // Legacy localized title saved in Chinese still matches after switching iOS to English
        XCTAssertTrue(
            PhotoLibraryScanner.matchesWhitelist(
                collectionIdentifier: "SMART-SCREENSHOTS-UUID/L0/040",
                collectionName: "Screenshots",
                isSmartAlbum: true,
                whitelist: ["截屏"]
            )
        )
        XCTAssertTrue(
            PhotoLibraryScanner.matchesWhitelist(
                collectionIdentifier: "SMART-RECENTS-UUID/L0/040",
                collectionName: "最近项目",
                isSmartAlbum: true,
                whitelist: ["Recents"]
            )
        )

        // Unrelated user album must NOT cross-match
        XCTAssertFalse(
            PhotoLibraryScanner.matchesWhitelist(
                collectionIdentifier: "USER-ALBUM-1",
                collectionName: "客户案例",
                isSmartAlbum: false,
                whitelist: ["截屏"]
            )
        )
    }
}
