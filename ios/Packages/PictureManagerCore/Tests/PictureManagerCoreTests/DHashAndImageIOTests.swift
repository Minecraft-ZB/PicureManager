import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
@testable import PictureManagerCore
import UniformTypeIdentifiers
import XCTest

// MARK: - Deterministic Mock URLProtocol

private final class MediaMockURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)

    private static let lock = NSLock()
    private static nonisolated(unsafe) var handlersByHost: [String: Handler] = [:]
    private static nonisolated(unsafe) var recordedRequestsByHost: [String: [URLRequest]] = [:]

    static func register(host: String, handler: @escaping Handler) {
        lock.lock()
        handlersByHost[host] = handler
        recordedRequestsByHost[host] = []
        lock.unlock()
    }

    static func unregister(host: String) {
        lock.lock()
        handlersByHost.removeValue(forKey: host)
        recordedRequestsByHost.removeValue(forKey: host)
        lock.unlock()
    }

    static func recordedRequests(forHost host: String) -> [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recordedRequestsByHost[host] ?? []
    }

    override static func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host else { return false }
        lock.lock()
        let supported = handlersByHost[host] != nil
        lock.unlock()
        return supported
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let host = request.url?.host else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        Self.lock.lock()
        let handler = Self.handlersByHost[host]
        Self.recordedRequestsByHost[host, default: []].append(request)
        Self.lock.unlock()

        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }

        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !data.isEmpty {
                // Deliver in multiple small chunks to exercise streaming accumulation & offset skipping.
                let chunkSize = 37
                var idx = data.startIndex
                while idx < data.endIndex {
                    let end = data.index(idx, offsetBy: chunkSize, limitedBy: data.endIndex) ?? data.endIndex
                    client?.urlProtocol(self, didLoad: data[idx..<end])
                    idx = end
                }
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

/// Deterministic slow mock URLProtocol that delivers HTTP 200 + first chunk and pauses until cancelled.
private final class SlowCancellableURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static nonisolated(unsafe) var activeHosts: Set<String> = []
    private static nonisolated(unsafe) var stopLoadingCount = 0

    static func register(host: String) {
        lock.withLock {
            _ = activeHosts.insert(host)
            stopLoadingCount = 0
        }
    }

    static func unregister(host: String) {
        lock.withLock {
            _ = activeHosts.remove(host)
        }
    }

    static func currentStopLoadingCount() -> Int {
        lock.withLock { stopLoadingCount }
    }

    override static func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host else { return false }
        return lock.withLock { activeHosts.contains(host) }
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    private let stateLock = NSLock()
    private var stopped = false
    private var delayedWorkItem: DispatchWorkItem?

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        guard let resp = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: [
                "Content-Type": "video/x-matroska",
                "Content-Length": "1048576",
            ]
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(repeating: 0xab, count: 4096))

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let isStopped = self.stateLock.withLock { self.stopped }
            guard !isStopped else { return }
            self.client?.urlProtocol(self, didLoad: Data(repeating: 0xcd, count: 4096))
            self.client?.urlProtocolDidFinishLoading(self)
        }
        stateLock.withLock {
            delayedWorkItem = work
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5.0, execute: work)
    }

    override func stopLoading() {
        let item: DispatchWorkItem? = stateLock.withLock {
            stopped = true
            let current = delayedWorkItem
            delayedWorkItem = nil
            return current
        }
        item?.cancel()
        Self.lock.withLock {
            Self.stopLoadingCount += 1
        }
    }
}

// MARK: - Mock Stream Loading Requests

private final class MockContentInfoRequest: StreamContentInfoHandling {
    var contentType: String?
    var contentLength: Int64 = 0
    var isByteRangeAccessSupported = false
}

private final class MockDataRequest: StreamDataRequestHandling {
    let requestedOffset: Int64
    var currentOffset: Int64
    let requestedLength: Int
    let requestsAllDataToEndOfResource: Bool
    private(set) var receivedData = Data()

    init(
        requestedOffset: Int64,
        requestedLength: Int,
        requestsAllDataToEndOfResource: Bool = false
    ) {
        self.requestedOffset = requestedOffset
        self.currentOffset = requestedOffset
        self.requestedLength = requestedLength
        self.requestsAllDataToEndOfResource = requestsAllDataToEndOfResource
    }

    func respond(with data: Data) {
        receivedData.append(data)
        currentOffset += Int64(data.count)
    }
}

private final class MockStreamLoadingRequest: StreamLoadingRequestHandling, @unchecked Sendable {
    let requestURL: URL?
    let mockContentInfo: MockContentInfoRequest?
    let mockDataRequest: MockDataRequest?
    private let onFinish: @Sendable ((any Error)?) -> Void

    private(set) var didFinish = false
    private(set) var finishError: (any Error)?

    var requestID: ObjectIdentifier { ObjectIdentifier(self) }
    var contentInfo: (any StreamContentInfoHandling)? { mockContentInfo }
    var dataRequest: (any StreamDataRequestHandling)? { mockDataRequest }

    init(
        url: URL,
        includeContentInfo: Bool,
        dataRequest: MockDataRequest?,
        onFinish: @escaping @Sendable ((any Error)?) -> Void
    ) {
        self.requestURL = url
        self.mockContentInfo = includeContentInfo ? MockContentInfoRequest() : nil
        self.mockDataRequest = dataRequest
        self.onFinish = onFinish
    }

    func finishLoading() {
        didFinish = true
        finishError = nil
        onFinish(nil)
    }

    func finishLoading(with error: (any Error)?) {
        didFinish = true
        finishError = error
        onFinish(error)
    }
}

// MARK: - Mock PhotoKit Saver & Engine Collaborators

private actor MockPhotoSaver: PhotoLibraryOriginalSaving {
    enum Behavior: Sendable {
        case succeed(assetId: String)
        case fail(any Error)
    }

    private var behavior: Behavior
    private(set) var callCount = 0

    init(behavior: Behavior) {
        self.behavior = behavior
    }

    func saveOriginalToPhotoLibrary(
        fileURL: URL,
        isVideo: Bool,
        originalFilename: String,
        target: LocalDownloadTarget
    ) async throws -> String {
        _ = (fileURL, isVideo, originalFilename, target)
        callCount += 1
        switch behavior {
        case .succeed(let assetId):
            return assetId
        case .fail(let error):
            throw error
        }
    }
}

private final class StubPhotoScanner: PhotoLibraryScannerProtocol, PhotoAssetFileProviding, PhotoAssetCleaning, @unchecked Sendable {
    let authState: PhotoLibraryAuthState
    let entries: [LocalMediaEntry]
    let fileURLsByAssetId: [String: URL]
    let inspectionsByAssetId: [String: LocalAssetInspection]
    private let lock = NSLock()
    private var deletedIdentifiers: [String] = []
    private var failDeleteWith: (any Error)?

    init(
        authState: PhotoLibraryAuthState = .authorized,
        entries: [LocalMediaEntry] = [],
        fileURLsByAssetId: [String: URL] = [:],
        inspectionsByAssetId: [String: LocalAssetInspection] = [:],
        failDeleteWith: (any Error)? = nil
    ) {
        self.authState = authState
        self.entries = entries
        self.fileURLsByAssetId = fileURLsByAssetId
        self.inspectionsByAssetId = inspectionsByAssetId
        self.failDeleteWith = failDeleteWith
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
        guard let url = fileURLsByAssetId[assetIdentifier] else {
            throw APIError.fileReadFailed("Missing mock asset \(assetIdentifier)")
        }
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        return StagedMediaFile(fileURL: url, actualSizeBytes: size, isTemporary: false)
    }

    func inspectLocalAsset(identifier: String) async -> LocalAssetInspection {
        inspectionsByAssetId[identifier] ?? .missing
    }

    func batchDeleteAssets(identifiers: [String]) async throws -> Int {
        if let err = failDeleteWith {
            throw err
        }
        recordDeleted(identifiers)
        return identifiers.count
    }

    private func recordDeleted(_ identifiers: [String]) {
        lock.withLock {
            deletedIdentifiers.append(contentsOf: identifiers)
        }
    }

    func recordedDeletedIdentifiers() -> [String] {
        lock.withLock {
            deletedIdentifiers
        }
    }
}

private actor InMemoryPreferencesMock: PreferencesStoreProtocol {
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

private actor InMemorySyncCacheMock: SyncCacheStoreProtocol {
    private var entries: [String: String] = [:]

    func isSynced(scopedKey: String) async -> Bool { entries[scopedKey] != nil }

    func syncedSha(forEntryCacheKey entryCacheKey: String) async -> String? {
        let suffix = "|\(entryCacheKey)"
        return entries.first(where: { $0.key.hasSuffix(suffix) })?.value
    }

    func markSynced(scopedKey: String, sha256: String) async {
        entries[scopedKey] = sha256.lowercased()
    }

    func clearAll() async { entries.removeAll() }
    func count() async -> Int { entries.count }
}

private actor InMemoryAutoCleanLedgerMock: AutoCleanLedgerProtocol {
    private var receipts: [String: PendingCleanupEntry] = [:]

    func allPendingReceipts() async -> [String: PendingCleanupEntry] { receipts }

    func upsertReceipt(_ entry: PendingCleanupEntry) async {
        receipts[entry.sha256.lowercased()] = entry
    }

    func removeReceipts(sha256s: [String]) async {
        for sha in sha256s {
            receipts.removeValue(forKey: sha.lowercased())
        }
    }

    func count() async -> Int { receipts.count }
    func clearAll() async { receipts.removeAll() }
}

private actor StubSyncAPIClient: APIClientProtocol {
    var existingHashes: Set<String> = []
    var uploadedThumbs: [(assetId: String, bytes: Int)] = []
    var uploadedPreviews: [(assetId: String, bytes: Int)] = []
    var cleanupBatchesRequested: [[String]] = []
    var eligibleResultBySha: [String: Bool] = [:]
    var pendingReasonsBySha: [String: String] = [:]

    func setCleanupExpectations(eligible: Set<String>, pendingReasons: [String: String]) {
        eligibleResultBySha = Dictionary(uniqueKeysWithValues: eligible.map { ($0.lowercased(), true) })
        pendingReasonsBySha = pendingReasons
    }

    func checkSyncHashes(
        serverUrl: String,
        token: String,
        hashes: [String],
        libraryIds: [String]
    ) async throws -> HashCheckResult {
        _ = (serverUrl, token, libraryIds)
        return HashCheckResult(
            libraryIds: ["lib_test_1"],
            libraryNames: ["测试图库"],
            libraryId: "lib_test_1",
            libraryName: "测试图库",
            existing: existingHashes.intersection(Set(hashes.map { $0.lowercased() }))
        )
    }

    func uploadThumbJPEG(serverUrl: String, token: String, assetId: String, jpegData: Data, libraryIds: [String]) async throws {
        _ = (serverUrl, token, libraryIds)
        uploadedThumbs.append((assetId, jpegData.count))
    }

    func uploadPreviewJPEG(serverUrl: String, token: String, assetId: String, jpegData: Data, libraryIds: [String]) async throws {
        _ = (serverUrl, token, libraryIds)
        uploadedPreviews.append((assetId, jpegData.count))
    }

    func checkCleanupEligible(
        serverUrl: String,
        token: String,
        sha256s: [String],
        requireColdArchived: Bool,
        includeManual: Bool
    ) async throws -> CleanupEligibleResult {
        _ = (serverUrl, token, requireColdArchived, includeManual)
        cleanupBatchesRequested.append(sha256s)
        var eligible: Set<String> = []
        var reasons: [String: String] = [:]
        for sha in sha256s {
            let lower = sha.lowercased()
            if eligibleResultBySha[lower] == true {
                eligible.insert(lower)
            } else if let reason = pendingReasonsBySha[lower] {
                reasons[lower] = reason
            }
        }
        return CleanupEligibleResult(eligibleShas: eligible, eligibleItems: [], pendingReasons: reasons)
    }

    // Unused protocol methods for media tests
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

private actor StubChunkUploader: ChunkUploaderProtocol {
    var directMetadata: [UploadMetadata] = []
    var chunkedMetadata: [UploadMetadata] = []
    var forcedError: (any Error)?

    func setForcedError(_ error: (any Error)?) {
        forcedError = error
    }

    func uploadOriginalDirect(
        serverUrl: String,
        token: String,
        fileURL: URL,
        metadata: UploadMetadata,
        onBytesWritten: (@Sendable (Int64) -> Void)?
    ) async throws -> UploadResponse {
        _ = (serverUrl, token, fileURL)
        if let forcedError { throw forcedError }
        directMetadata.append(metadata)
        onBytesWritten?(metadata.sizeBytes)
        return UploadResponse(
            ok: true,
            deduplicated: false,
            assetId: String(metadata.sha256.prefix(16)),
            sha256: metadata.sha256,
            libraryId: "lib_test_1",
            libraryIds: ["lib_test_1"]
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
        _ = (serverUrl, token, fileURL, chunkSize)
        if let forcedError { throw forcedError }
        chunkedMetadata.append(metadata)
        onBytesWritten?(metadata.sizeBytes)
        return UploadResponse(
            ok: true,
            deduplicated: false,
            assetId: String(metadata.sha256.prefix(16)),
            sha256: metadata.sha256,
            libraryId: "lib_test_1",
            libraryIds: ["lib_test_1"]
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

// MARK: - Test Suite

final class DHashAndImageIOTests: XCTestCase {
    private var tempDir: URL?

    override func setUpWithError() throws {
        try super.setUpWithError()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pm_media_tests_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDir = dir
    }

    override func tearDownWithError() throws {
        if let dir = tempDir {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDir = nil
        try super.tearDownWithError()
    }

    // MARK: - Synthetic Image Helpers

    private func makeCGImage(
        width: Int,
        height: Int,
        pixelGenerator: (_ x: Int, _ y: Int) -> (r: UInt8, g: UInt8, b: UInt8)
    ) throws -> CGImage {
        let bytesPerRow = width * 4
        var buffer = [UInt8](repeating: 255, count: height * bytesPerRow)
        for y in 0..<height {
            for x in 0..<width {
                let (r, g, b) = pixelGenerator(x, y)
                let idx = y * bytesPerRow + x * 4
                buffer[idx] = r
                buffer[idx + 1] = g
                buffer[idx + 2] = b
                buffer[idx + 3] = 255
            }
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let data = Data(buffer)
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: bytesPerRow,
                  space: colorSpace,
                  bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: true,
                  intent: .defaultIntent
              ) else {
            throw XCTSkip("Failed to synthesize CGImage")
        }
        return image
    }

    private func encodeImage(
        _ image: CGImage,
        utType: UTType,
        orientation: Int? = nil,
        quality: Double = 0.95
    ) throws -> Data {
        let output = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(output, utType.identifier as CFString, 1, nil) else {
            throw XCTSkip("Failed to create CGImageDestination")
        }
        var props: [CFString: Any] = [:]
        if utType == .jpeg {
            props[kCGImageDestinationLossyCompressionQuality] = quality
        }
        if let orientation {
            props[kCGImagePropertyOrientation] = orientation
        }
        CGImageDestinationAddImage(dest, image, props.isEmpty ? nil : props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return output as Data
    }

    private func makeMockSessionConfiguration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MediaMockURLProtocol.self]
        return config
    }

    // MARK: - 1. DHash Exact Bit-Value & Cross-Platform Formula Tests

    func testDHashExactBitPatternAndTopDownRowOrdering() throws {
        // Construct an exact 9x8 PNG where:
        // - Even rows (y = 0, 2, 4, 6) strictly decrease in luma left->right -> all 8 bits = 1 (0xff)
        // - Odd rows  (y = 1, 3, 5, 7) strictly increase in luma left->right -> all 8 bits = 0 (0x00)
        // Expected 64-bit hash: 0xff00ff00ff00ff00 (also verifies top row maps to MSB!).
        let image = try makeCGImage(width: 9, height: 8) { x, y in
            let level = (y % 2 == 0) ? UInt8(240 - x * 25) : UInt8(20 + x * 25)
            return (level, level, level)
        }
        let pngData = try encodeImage(image, utType: .png)
        let dir = try XCTUnwrap(tempDir)
        let pngURL = dir.appendingPathComponent("pattern_9x8.png")
        try pngData.write(to: pngURL)

        let hashFromURL = DHashCalculator.computeDHash(from: pngURL)
        let hashFromData = DHashCalculator.computeDHash(from: pngData)
        let hashFromCGImage = DHashCalculator.computeDHash(cgImage: image)

        XCTAssertEqual(hashFromURL, "ff00ff00ff00ff00")
        XCTAssertEqual(hashFromData, "ff00ff00ff00ff00")
        XCTAssertEqual(hashFromCGImage, "ff00ff00ff00ff00")
        XCTAssertEqual(DHashCalculator.hammingDistance(hashFromURL, "ff00ff00ff00ff00"), 0)
        XCTAssertEqual(DHashCalculator.hammingDistance(hashFromURL, "00ff00ff00ff00ff"), 64)
    }

    func testDHashExactRGBLumaFormula77_150_29() throws {
        // Verify exact Android integer weights: (R*77 + G*150 + B*29) >> 8
        // Pure Green (0,255,0) -> (255*150)>>8 = 149
        // Pure Red   (255,0,0) -> (255*77)>>8  = 76
        // Pure Blue  (0,0,255) -> (255*29)>>8  = 28
        // Row pixels across x=0..8: [G, R, B, G, R, B, G, R, B]
        // Adjacent comparisons (gL > gR):
        //   G>R (1), R>B (1), B>G (0), G>R (1), R>B (1), B>G (0), G>R (1), R>B (1) -> 0b11011011 = 0xdb
        // Repeated across all 8 rows -> "dbdbdbdbdbdbdbdb"
        let image = try makeCGImage(width: 9, height: 8) { x, _ in
            switch x % 3 {
            case 0: return (0, 255, 0)
            case 1: return (255, 0, 0)
            default: return (0, 0, 255)
            }
        }
        let pngData = try encodeImage(image, utType: .png)
        let hash = DHashCalculator.computeDHash(from: pngData)
        XCTAssertEqual(hash, "dbdbdbdbdbdbdbdb")
    }

    func testDHashDownsampledLargeJPEGConsistency() throws {
        // Large 360x320 horizontal bright->dark gradient should downsample cleanly <=128px and yield all 1s.
        let image = try makeCGImage(width: 360, height: 320) { x, _ in
            let v = UInt8(max(0, min(255, 255 - (x * 255) / 359)))
            return (v, v, v)
        }
        let jpegData = try encodeImage(image, utType: .jpeg, quality: 0.92)
        let pngData = try encodeImage(image, utType: .png)

        let jpegHash = DHashCalculator.computeDHash(from: jpegData)
        let pngHash = DHashCalculator.computeDHash(from: pngData)
        XCTAssertEqual(jpegHash.count, 16)
        XCTAssertEqual(jpegHash, "ffffffffffffffff")
        XCTAssertEqual(pngHash, "ffffffffffffffff")
    }

    // MARK: - 2. ImageIO 400px / 2048px Downsampling & EXIF Orientation Tests

    func testImageDownsampler400pxAnd2048pxCapsAndBounds() throws {
        // High-entropy patterned 3000x1500 image so 2048px Q84 JPEG comfortably exceeds 1 KiB.
        let largeImage = try makeCGImage(width: 3000, height: 1500) { x, y in
            let r = UInt8((x * 13 + y * 7) & 0xff)
            let g = UInt8(((x ^ y) * 5) & 0xff)
            let b = UInt8((x * 3 + y * 17) & 0xff)
            return (r, g, b)
        }
        let dir = try XCTUnwrap(tempDir)
        let srcURL = dir.appendingPathComponent("large_3000x1500.jpg")
        try encodeImage(largeImage, utType: .jpeg, quality: 0.9).write(to: srcURL)

        let thumbData = try XCTUnwrap(ImageDownsampler.generateThumbnailJPEG(fromImageURL: srcURL))
        let thumbDims = try XCTUnwrap(ImageDownsampler.imagePixelDimensions(from: thumbData))
        XCTAssertEqual(max(thumbDims.width, thumbDims.height), 400)
        XCTAssertEqual(thumbDims.width, 400)
        XCTAssertEqual(thumbDims.height, 200)

        let previewData = try XCTUnwrap(ImageDownsampler.generatePreviewJPEG(fromImageURL: srcURL))
        XCTAssertGreaterThanOrEqual(previewData.count, ImageDownsampler.previewMinBytes)
        XCTAssertLessThanOrEqual(previewData.count, ImageDownsampler.previewMaxBytes)
        let previewDims = try XCTUnwrap(ImageDownsampler.imagePixelDimensions(from: previewData))
        XCTAssertEqual(previewDims.width, 2048)
        XCTAssertEqual(previewDims.height, 1024)
    }

    func testImageDownsamplerEXIFOrientationCorrection() throws {
        // Stored pixels are landscape 800x400, tagged with EXIF Orientation 6 (90 deg CW -> portrait 400x800).
        let landscape = try makeCGImage(width: 800, height: 400) { x, y in
            let r: UInt8 = x < 400 ? 220 : 40
            let g: UInt8 = y < 200 ? 180 : 60
            return (r, g, 100)
        }
        let dir = try XCTUnwrap(tempDir)
        let exifURL = dir.appendingPathComponent("exif_rot6.jpg")
        try encodeImage(landscape, utType: .jpeg, orientation: 6, quality: 0.9).write(to: exifURL)

        let dims = try XCTUnwrap(ImageDownsampler.imagePixelDimensions(from: exifURL))
        XCTAssertEqual(dims.width, 400)
        XCTAssertEqual(dims.height, 800)

        let downsampled = try XCTUnwrap(ImageDownsampler.downsampleImage(from: exifURL, maxPixelSize: 400))
        // After CreateThumbnailWithTransform=true, portrait orientation must be baked into pixels (200x400).
        XCTAssertEqual(downsampled.width, 200)
        XCTAssertEqual(downsampled.height, 400)
    }

    func testStreaming64KiBFileSHA256() throws {
        let dir = try XCTUnwrap(tempDir)
        // 210 KiB payload spanning >3 full 64 KiB read chunks plus tail bytes.
        var payload = Data(count: 210 * 1024 + 137)
        for idx in payload.indices {
            payload[idx] = UInt8((idx * 31 + 17) & 0xff)
        }
        let fileURL = dir.appendingPathComponent("stream_sha.bin")
        try payload.write(to: fileURL)

        let expected = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        let actual = try ImageDownsampler.computeFileSHA256(at: fileURL)
        XCTAssertEqual(actual, expected)
        XCTAssertEqual(actual.count, 64)

        let emptyURL = dir.appendingPathComponent("empty.bin")
        try Data().write(to: emptyURL)
        let emptyHash = try ImageDownsampler.computeFileSHA256(at: emptyURL)
        XCTAssertEqual(emptyHash, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }

    // MARK: - 3. Album Name Normalization & 5-Tier Target Sorting

    func testAlbumNameNormalizationAndFriendlyNames() {
        XCTAssertEqual(MediaDownloader.normalizeAlbumName("  Pictures/QuBaoBao  "), "QuBaoBao")
        XCTAssertEqual(MediaDownloader.normalizeAlbumName("大G:前杠*?\"<>|"), "大G_前杠______")
        XCTAssertEqual(MediaDownloader.normalizeAlbumName("我的相册..."), "我的相册")
        XCTAssertEqual(MediaDownloader.normalizeAlbumName("QuBaoBaoSend"), "")
        XCTAssertEqual(MediaDownloader.normalizeAlbumName("Pictures/QuBaoBaoSend"), "")
        XCTAssertEqual(MediaDownloader.normalizeAlbumName(".QuBaoBaoHidden"), "")
        XCTAssertEqual(MediaDownloader.normalizeAlbumName(".secret"), "")
        XCTAssertEqual(MediaDownloader.normalizeAlbumName("DCIM/Camera"), MediaDownloadTargetPlanner.systemRootRelativePath)

        let longName = String(repeating: "A", count: 80)
        XCTAssertEqual(MediaDownloader.normalizeAlbumName(longName).count, 48)

        XCTAssertEqual(MediaDownloader.friendlyAlbumName("QuBaoBao"), "QuBaoBao（趣宝宝下载）")
        XCTAssertEqual(MediaDownloader.friendlyAlbumName("Camera"), "相机")
        XCTAssertEqual(MediaDownloader.friendlyAlbumName("WeiXin"), "微信")
        XCTAssertEqual(MediaDownloader.friendlyAlbumName("Screenshots"), "截屏")
        XCTAssertEqual(MediaDownloader.friendlyAlbumName("QQ_Images"), "QQ 图片")
        XCTAssertEqual(
            MediaDownloader.friendlyAlbumName(MediaDownloadTargetPlanner.systemRootRelativePath, isSystemRoot: true),
            "最近项目（系统相册根目录）"
        )
    }

    func testFiveTierDownloadTargetSorting() {
        let discovered: [DiscoveredWritableAlbum] = [
            DiscoveredWritableAlbum(name: "QuBaoBaoSend", albumIdentifier: "id_excluded", itemCount: 999),
            DiscoveredWritableAlbum(name: ".QuBaoBaoHidden", albumIdentifier: "id_hidden", itemCount: 500),
            DiscoveredWritableAlbum(name: "小相册", albumIdentifier: "id_small", itemCount: 12),
            DiscoveredWritableAlbum(name: "改装大合集", albumIdentifier: "id_big", itemCount: 420),
            DiscoveredWritableAlbum(name: "中相册", albumIdentifier: "id_mid", itemCount: 85),
            DiscoveredWritableAlbum(name: "QuBaoBao", albumIdentifier: "id_qbb", itemCount: 33),
        ]

        let targets = MediaDownloader.buildDownloadTargets(
            lastUsedAlbum: "上次相册",
            customAlbums: ["自定义A", "上次相册", "自定义B", "QuBaoBaoSend"],
            discoveredAlbums: discovered
        )

        // Strict 5-tier order:
        // 1. 上次相册 (isLastUsed = true, isCustom = true)
        // 2. QuBaoBao (isDefault = true, itemCount = 33)
        // 3. 自定义A, 自定义B (isCustom = true)
        // 4. 改装大合集 (420), 中相册 (85), 小相册 (12) (real writable albums DESC, QuBaoBaoSend excluded!)
        // 5. 最近项目（系统相册根目录） (isSystemRoot = true)
        XCTAssertEqual(
            targets.map(\.relativePath),
            [
                "上次相册",
                "QuBaoBao",
                "自定义A",
                "自定义B",
                "改装大合集",
                "中相册",
                "小相册",
                MediaDownloadTargetPlanner.systemRootRelativePath,
            ]
        )

        XCTAssertTrue(targets[0].isLastUsed)
        XCTAssertTrue(targets[0].isCustom)
        XCTAssertTrue(targets[1].isDefault)
        XCTAssertEqual(targets[1].itemCount, 33)
        XCTAssertEqual(targets[1].displayName, "QuBaoBao（趣宝宝下载）")
        XCTAssertTrue(targets[2].isCustom)
        XCTAssertTrue(targets[3].isCustom)
        XCTAssertEqual(targets[4].itemCount, 420)
        XCTAssertEqual(targets[5].itemCount, 85)
        XCTAssertEqual(targets[6].itemCount, 12)
        XCTAssertTrue(targets[7].isSystemRoot)
        XCTAssertFalse(targets.contains { $0.relativePath.caseInsensitiveCompare("QuBaoBaoSend") == .orderedSame })
    }

    // MARK: - 4. MediaDownloader MKV/WebM & 3302 Lossless Files Fallback Tests

    func testMediaDownloaderMKVAndWebMLosslessFilesFallback() async throws {
        let host = "dl-fallback-\(UUID().uuidString.lowercased()).test"
        let mkvPayload = Data((0..<70_000).map { UInt8(($0 * 11) & 0xff) })
        let webmPayload = Data((0..<45_000).map { UInt8(($0 * 7 + 3) & 0xff) })

        MediaMockURLProtocol.register(host: host) { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-API-Token"), "test-token-123456")
            guard let url = request.url else { throw URLError(.badURL) }
            if url.path.hasSuffix(".mkv") {
                let resp = try XCTUnwrap(HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Type": "video/x-matroska",
                        "Content-Length": "\(mkvPayload.count)",
                    ]
                ))
                return (resp, mkvPayload)
            }
            let resp = try XCTUnwrap(HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Type": "video/webm",
                    "Content-Length": "\(webmPayload.count)",
                ]
            ))
            return (resp, webmPayload)
        }
        defer { MediaMockURLProtocol.unregister(host: host) }

        let dir = try XCTUnwrap(tempDir)
        let docsDir = dir.appendingPathComponent("Documents", isDirectory: true)
        let mockSaver = MockPhotoSaver(behavior: .succeed(assetId: "should-not-be-called"))
        let downloader = MediaDownloader(
            scanner: StubPhotoScanner(),
            photoSaver: mockSaver,
            sessionConfiguration: makeMockSessionConfiguration(),
            documentsDirectoryURL: docsDir,
            tempDirectoryURL: dir.appendingPathComponent("tmp", isDirectory: true)
        )

        let target = LocalDownloadTarget(displayName: "大G视频", relativePath: "大G视频")
        let mkvItem = PictureItem(
            id: "mkv001",
            originalUrl: "/media/lib/lib_1/originals/mkv001.mkv",
            ext: "mkv",
            mime: "video/x-matroska",
            mediaKind: "video",
            sizeBytes: Int64(mkvPayload.count),
            origName: "exhaust_clip.mkv"
        )

        let mkvResult = await downloader.downloadOriginal(
            item: mkvItem,
            to: target,
            serverUrl: "http://\(host)",
            token: "test-token-123456",
            onProgress: nil
        )
        XCTAssertTrue(mkvResult.ok)
        XCTAssertEqual(mkvResult.destinationKind, .filesApp)
        XCTAssertEqual(mkvResult.bytesWritten, Int64(mkvPayload.count))
        XCTAssertEqual(mkvResult.displayName, "exhaust_clip.mkv")
        let mkvSavedURL = try XCTUnwrap(mkvResult.savedFileURL)
        XCTAssertTrue(mkvSavedURL.path.contains("/Downloads/大G视频/exhaust_clip.mkv"))
        XCTAssertEqual(try Data(contentsOf: mkvSavedURL), mkvPayload)
        let photoSaveCount = await mockSaver.callCount
        XCTAssertEqual(photoSaveCount, 0, "PhotoKit must be skipped upfront for .mkv")

        // Download .webm twice to also verify collision suffixing (_1.webm)
        let webmItem = PictureItem(
            id: "webm001",
            originalUrl: "/media/lib/lib_1/originals/webm001.webm",
            ext: "webm",
            mime: "video/webm",
            mediaKind: "video",
            sizeBytes: Int64(webmPayload.count),
            origName: "clip.webm"
        )
        let webmFirst = await downloader.downloadOriginal(
            item: webmItem,
            to: target,
            serverUrl: "http://\(host)",
            token: "test-token-123456",
            onProgress: nil
        )
        let webmSecond = await downloader.downloadOriginal(
            item: webmItem,
            to: target,
            serverUrl: "http://\(host)",
            token: "test-token-123456",
            onProgress: nil
        )
        XCTAssertTrue(webmFirst.ok)
        XCTAssertTrue(webmSecond.ok)
        XCTAssertEqual(webmFirst.destinationKind, .filesApp)
        XCTAssertEqual(webmSecond.destinationKind, .filesApp)
        XCTAssertEqual(webmFirst.displayName, "clip.webm")
        XCTAssertEqual(webmSecond.displayName, "clip_1.webm")
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(webmSecond.savedFileURL)), webmPayload)
    }

    func testMediaDownloaderFallbackOnPhotoKitError3302() async throws {
        let host = "dl-3302-\(UUID().uuidString.lowercased()).test"
        let mp4Payload = Data(repeating: 0x5a, count: 16_384)
        MediaMockURLProtocol.register(host: host) { request in
            guard let url = request.url else { throw URLError(.badURL) }
            let resp = try XCTUnwrap(HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "video/mp4", "Content-Length": "\(mp4Payload.count)"]
            ))
            return (resp, mp4Payload)
        }
        defer { MediaMockURLProtocol.unregister(host: host) }

        let dir = try XCTUnwrap(tempDir)
        let docsDir = dir.appendingPathComponent("Documents", isDirectory: true)
        let err3302 = NSError(domain: "PHPhotosErrorDomain", code: 3302, userInfo: nil)
        let mockSaver = MockPhotoSaver(behavior: .fail(err3302))
        let downloader = MediaDownloader(
            scanner: StubPhotoScanner(),
            photoSaver: mockSaver,
            sessionConfiguration: makeMockSessionConfiguration(),
            documentsDirectoryURL: docsDir,
            tempDirectoryURL: dir.appendingPathComponent("tmp", isDirectory: true)
        )

        let item = PictureItem(
            id: "vid3302",
            originalUrl: "/media/lib/lib_1/originals/vid3302.mp4",
            ext: "mp4",
            mime: "video/mp4",
            mediaKind: "video",
            sizeBytes: Int64(mp4Payload.count),
            origName: "odd_codec.mp4"
        )
        let target = LocalDownloadTarget(displayName: "QuBaoBao", relativePath: "QuBaoBao")
        let result = await downloader.downloadOriginal(
            item: item,
            to: target,
            serverUrl: "http://\(host)",
            token: "test-token-123456",
            onProgress: nil
        )
        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.destinationKind, .filesApp)
        let savedURL = try XCTUnwrap(result.savedFileURL)
        XCTAssertTrue(savedURL.path.contains("/Downloads/QuBaoBao/odd_codec.mp4"))
        XCTAssertEqual(try Data(contentsOf: savedURL), mp4Payload)
    }

    func testMediaDownloaderCooperativeCancellationMidStreamAndPreCancelled() async throws {
        let host = "dl-cancel-\(UUID().uuidString.lowercased()).test"
        SlowCancellableURLProtocol.register(host: host)
        defer { SlowCancellableURLProtocol.unregister(host: host) }

        let dir = try XCTUnwrap(tempDir)
        let docsDir = dir.appendingPathComponent("Documents", isDirectory: true)
        let tmpDownloadDir = dir.appendingPathComponent("tmp_cancel", isDirectory: true)

        let slowConfig = URLSessionConfiguration.ephemeral
        slowConfig.protocolClasses = [SlowCancellableURLProtocol.self]

        let downloader = MediaDownloader(
            scanner: StubPhotoScanner(),
            photoSaver: MockPhotoSaver(behavior: .succeed(assetId: "unused")),
            sessionConfiguration: slowConfig,
            documentsDirectoryURL: docsDir,
            tempDirectoryURL: tmpDownloadDir
        )

        let item = PictureItem(
            id: "cancel001",
            originalUrl: "/media/lib/lib_1/originals/cancel001.mkv",
            ext: "mkv",
            mime: "video/x-matroska",
            mediaKind: "video",
            sizeBytes: 1_048_576,
            origName: "large_stream.mkv"
        )
        let target = LocalDownloadTarget(displayName: "QuBaoBao", relativePath: "QuBaoBao")

        // 1) Mid-stream cancellation once first progress bytes arrive
        let firstChunkArrived = expectation(description: "First streaming chunk received")
        final class OnceFlag: @unchecked Sendable {
            private let lock = NSLock()
            private var fired = false
            func tryFire() -> Bool {
                lock.withLock {
                    guard !fired else { return false }
                    fired = true
                    return true
                }
            }
        }
        let flag = OnceFlag()

        let downloadTask = Task {
            await downloader.downloadOriginal(
                item: item,
                to: target,
                serverUrl: "http://\(host)",
                token: "test-token-123456",
                onProgress: { written, _, _ in
                    if written > 0 && flag.tryFire() {
                        firstChunkArrived.fulfill()
                    }
                }
            )
        }

        await fulfillment(of: [firstChunkArrived], timeout: 5.0)
        downloadTask.cancel()
        let midCancelResult = await downloadTask.value

        XCTAssertFalse(midCancelResult.ok)
        XCTAssertTrue(midCancelResult.cancelled, "Mid-stream cancelled download must report cancelled == true")
        XCTAssertNil(midCancelResult.savedFileURL)

        // Verify temporary download directory has zero leftover files
        let leftoverTmp = (try? FileManager.default.contentsOfDirectory(atPath: tmpDownloadDir.path)) ?? []
        XCTAssertTrue(leftoverTmp.isEmpty, "Cancelled download must clean up temp files immediately")

        // 2) Pre-cancelled Task must exit immediately with cancelled == true
        let preCancelledTask = Task<DownloadOneResult, Never> {
            withUnsafeCurrentTask { $0?.cancel() }
            return await downloader.downloadOriginal(
                item: item,
                to: target,
                serverUrl: "http://\(host)",
                token: "test-token-123456",
                onProgress: nil
            )
        }
        let preCancelResult = await preCancelledTask.value
        XCTAssertFalse(preCancelResult.ok)
        XCTAssertTrue(preCancelResult.cancelled)
    }

    // MARK: - 5. MediaStreamLoader Mock URLProtocol Tests

    func testMediaStreamLoaderSchemeRewritingAndContentRangeParsing() throws {
        let httpURL = try XCTUnwrap(URL(string: "http://example.local:8080/media/lib/lib_1/originals/abc.mp4"))
        let httpsURL = try XCTUnwrap(URL(string: "https://media.example.com/v/test.mov?foo=1"))

        let pmHttp = try XCTUnwrap(MediaStreamLoader.streamURL(from: httpURL))
        let pmHttps = try XCTUnwrap(MediaStreamLoader.streamURL(from: httpsURL))
        XCTAssertEqual(pmHttp.scheme, "pmstream")
        XCTAssertEqual(pmHttps.scheme, "pmstreams")
        XCTAssertEqual(MediaStreamLoader.originalHTTPURL(from: pmHttp), httpURL)
        XCTAssertEqual(MediaStreamLoader.originalHTTPURL(from: pmHttps), httpsURL)

        let cr1 = MediaStreamLoader.parseContentRange("bytes 0-1/1048576")
        XCTAssertEqual(cr1, ParsedContentRange(start: 0, end: 1, totalLength: 1_048_576))
        let cr2 = MediaStreamLoader.parseContentRange("bytes 100-199/*")
        XCTAssertEqual(cr2, ParsedContentRange(start: 100, end: 199, totalLength: nil))
        let cr3 = MediaStreamLoader.parseContentRange("bytes */512")
        XCTAssertEqual(cr3, ParsedContentRange(start: nil, end: nil, totalLength: 512))
    }

    func testMediaStreamLoaderCombinedRequestIssuesSingle206GET() throws {
        let host = "stream-206-\(UUID().uuidString.lowercased()).test"
        let fullPayload = Data((0..<512).map { UInt8($0 & 0xff) })

        MediaMockURLProtocol.register(host: host) { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-API-Token"), "stream-secret-token")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Range"), "bytes=0-1")
            guard let url = request.url else { throw URLError(.badURL) }
            let slice = Data(fullPayload[0..<2])
            let resp = try XCTUnwrap(HTTPURLResponse(
                url: url,
                statusCode: 206,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Type": "video/mp4",
                    "Content-Range": "bytes 0-1/\(fullPayload.count)",
                    "Content-Length": "\(slice.count)",
                    "Accept-Ranges": "bytes",
                ]
            ))
            return (resp, slice)
        }
        defer { MediaMockURLProtocol.unregister(host: host) }

        let loader = MediaStreamLoader(
            token: "stream-secret-token",
            sessionConfiguration: makeMockSessionConfiguration()
        )
        defer { loader.invalidate() }

        let doneExp = expectation(description: "Combined 206 request finished")
        let dataReq = MockDataRequest(requestedOffset: 0, requestedLength: 2)
        let streamURL = try XCTUnwrap(URL(string: "pmstream://\(host)/media/lib/lib_1/originals/clip.mp4"))
        let loadingReq = MockStreamLoadingRequest(
            url: streamURL,
            includeContentInfo: true,
            dataRequest: dataReq
        ) { error in
            XCTAssertNil(error)
            doneExp.fulfill()
        }

        loader.enqueueLoadingRequestForTesting(loadingReq)
        wait(for: [doneExp], timeout: 5.0)

        XCTAssertEqual(MediaMockURLProtocol.recordedRequests(forHost: host).count, 1, "Combined probe must send only ONE GET request")
        XCTAssertEqual(loadingReq.mockContentInfo?.contentLength, Int64(fullPayload.count))
        XCTAssertEqual(loadingReq.mockContentInfo?.isByteRangeAccessSupported, true)
        XCTAssertEqual(loadingReq.mockContentInfo?.contentType, UTType.mpeg4Movie.identifier)
        XCTAssertEqual(dataReq.receivedData, Data(fullPayload[0..<2]))
    }

    func testMediaStreamLoaderResumedCurrentOffsetComputesRemainingLength() throws {
        let host = "stream-resumed-\(UUID().uuidString.lowercased()).test"
        let fullPayload = Data((0..<512).map { UInt8($0 & 0xff) })

        MediaMockURLProtocol.register(host: host) { request in
            // requestedOffset = 100, requestedLength = 60, currentOffset = 140 -> remaining 20 bytes [140..159]
            XCTAssertEqual(request.value(forHTTPHeaderField: "Range"), "bytes=140-159")
            guard let url = request.url else { throw URLError(.badURL) }
            let slice = Data(fullPayload[140..<160])
            let resp = try XCTUnwrap(HTTPURLResponse(
                url: url,
                statusCode: 206,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Type": "video/mp4",
                    "Content-Range": "bytes 140-159/\(fullPayload.count)",
                    "Content-Length": "\(slice.count)",
                ]
            ))
            return (resp, slice)
        }
        defer { MediaMockURLProtocol.unregister(host: host) }

        let loader = MediaStreamLoader(token: "tok-resumed", sessionConfiguration: makeMockSessionConfiguration())
        defer { loader.invalidate() }

        let exp = expectation(description: "Resumed range request finished")
        let dataReq = MockDataRequest(requestedOffset: 100, requestedLength: 60)
        dataReq.currentOffset = 140
        let url = try XCTUnwrap(URL(string: "pmstream://\(host)/media/lib/lib_1/originals/resumed.mp4"))
        let loadingReq = MockStreamLoadingRequest(url: url, includeContentInfo: false, dataRequest: dataReq) { error in
            XCTAssertNil(error)
            exp.fulfill()
        }

        loader.enqueueLoadingRequestForTesting(loadingReq)
        wait(for: [exp], timeout: 5.0)

        XCTAssertEqual(dataReq.receivedData.count, 20)
        XCTAssertEqual(dataReq.receivedData, Data(fullPayload[140..<160]))
    }

    func testMediaStreamLoaderMetadataOnlyHEADAndFallbackToRange01() throws {
        // Case A: HEAD returns Content-Length directly
        let hostHead = "stream-head-\(UUID().uuidString.lowercased()).test"
        MediaMockURLProtocol.register(host: hostHead) { request in
            XCTAssertEqual(request.httpMethod, "HEAD")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-API-Token"), "tok-head")
            guard let url = request.url else { throw URLError(.badURL) }
            let resp = try XCTUnwrap(HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Type": "video/quicktime",
                    "Content-Length": "987654",
                    "Accept-Ranges": "bytes",
                ]
            ))
            return (resp, Data())
        }
        defer { MediaMockURLProtocol.unregister(host: hostHead) }

        let loaderHead = MediaStreamLoader(token: "tok-head", sessionConfiguration: makeMockSessionConfiguration())
        defer { loaderHead.invalidate() }

        let headExp = expectation(description: "HEAD metadata completed")
        let headURL = try XCTUnwrap(URL(string: "pmstreams://\(hostHead)/media/lib/lib_1/originals/a.mov"))
        let headReq = MockStreamLoadingRequest(url: headURL, includeContentInfo: true, dataRequest: nil) { error in
            XCTAssertNil(error)
            headExp.fulfill()
        }
        loaderHead.enqueueLoadingRequestForTesting(headReq)
        wait(for: [headExp], timeout: 5.0)

        XCTAssertEqual(MediaMockURLProtocol.recordedRequests(forHost: hostHead).count, 1)
        XCTAssertEqual(headReq.mockContentInfo?.contentLength, 987_654)
        XCTAssertEqual(headReq.mockContentInfo?.isByteRangeAccessSupported, true)
        XCTAssertEqual(headReq.mockContentInfo?.contentType, UTType.quickTimeMovie.identifier)

        // Case B: HEAD omits Content-Length -> automatic fallback to GET Range: bytes=0-1
        let hostFallback = "stream-head-fb-\(UUID().uuidString.lowercased()).test"
        MediaMockURLProtocol.register(host: hostFallback) { request in
            guard let url = request.url else { throw URLError(.badURL) }
            if request.httpMethod == "HEAD" {
                let resp = try XCTUnwrap(HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "video/mp4"]
                ))
                return (resp, Data())
            }
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Range"), "bytes=0-1")
            let resp = try XCTUnwrap(HTTPURLResponse(
                url: url,
                statusCode: 206,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Type": "video/mp4",
                    "Content-Range": "bytes 0-1/409600",
                    "Content-Length": "2",
                ]
            ))
            return (resp, Data([0x00, 0x01]))
        }
        defer { MediaMockURLProtocol.unregister(host: hostFallback) }

        let loaderFb = MediaStreamLoader(token: "tok-head", sessionConfiguration: makeMockSessionConfiguration())
        defer { loaderFb.invalidate() }

        let fbExp = expectation(description: "HEAD fallback completed")
        let fbURL = try XCTUnwrap(URL(string: "pmstream://\(hostFallback)/media/lib/lib_1/originals/b.mp4"))
        let fbReq = MockStreamLoadingRequest(url: fbURL, includeContentInfo: true, dataRequest: nil) { error in
            XCTAssertNil(error)
            fbExp.fulfill()
        }
        loaderFb.enqueueLoadingRequestForTesting(fbReq)
        wait(for: [fbExp], timeout: 5.0)

        let recorded = MediaMockURLProtocol.recordedRequests(forHost: hostFallback)
        XCTAssertEqual(recorded.map(\.httpMethod), ["HEAD", "GET"])
        XCTAssertEqual(fbReq.mockContentInfo?.contentLength, 409_600)
        XCTAssertEqual(fbReq.mockContentInfo?.isByteRangeAccessSupported, true)
    }

    func testMediaStreamLoaderRejects401And503WithoutFeedingErrorJSON() throws {
        for statusCode in [401, 503] {
            let host = "stream-err-\(statusCode)-\(UUID().uuidString.lowercased()).test"
            let errorBody = Data("{\"error\":\"cold bridge offline or unauthorized\"}".utf8)
            MediaMockURLProtocol.register(host: host) { request in
                guard let url = request.url else { throw URLError(.badURL) }
                let resp = try XCTUnwrap(HTTPURLResponse(
                    url: url,
                    statusCode: statusCode,
                    httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Type": "application/json; charset=utf-8",
                        "Content-Length": "\(errorBody.count)",
                    ]
                ))
                return (resp, errorBody)
            }
            defer { MediaMockURLProtocol.unregister(host: host) }

            let loader = MediaStreamLoader(token: "bad-token", sessionConfiguration: makeMockSessionConfiguration())
            defer { loader.invalidate() }

            let exp = expectation(description: "HTTP \(statusCode) aborted")
            let dataReq = MockDataRequest(requestedOffset: 0, requestedLength: 64)
            let url = try XCTUnwrap(URL(string: "pmstream://\(host)/media/lib/lib_1/originals/x.mp4"))
            let loadingReq = MockStreamLoadingRequest(url: url, includeContentInfo: true, dataRequest: dataReq) { error in
                XCTAssertNotNil(error)
                if let apiError = error as? APIError {
                    XCTAssertEqual(apiError.httpStatusCode, statusCode)
                } else {
                    XCTFail("Expected APIError for HTTP \(statusCode), got \(String(describing: error))")
                }
                exp.fulfill()
            }

            loader.enqueueLoadingRequestForTesting(loadingReq)
            wait(for: [exp], timeout: 5.0)

            XCTAssertTrue(
                dataReq.receivedData.isEmpty,
                "Must NEVER feed JSON error body to AVAssetResourceLoadingDataRequest on HTTP \(statusCode)"
            )
        }
    }

    func testMediaStreamLoaderUnexpected200OffsetAndLengthProtection() throws {
        let host = "stream-200-\(UUID().uuidString.lowercased()).test"
        let fullPayload = Data((0..<512).map { UInt8($0 & 0xff) })

        MediaMockURLProtocol.register(host: host) { request in
            guard let url = request.url else { throw URLError(.badURL) }
            // Server ignores Range and always returns 200 OK with full payload.
            let resp = try XCTUnwrap(HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Type": "video/mp4",
                    "Content-Length": "\(fullPayload.count)",
                ]
            ))
            return (resp, fullPayload)
        }
        defer { MediaMockURLProtocol.unregister(host: host) }

        // Configure small skip threshold (128 bytes) to test both skip and abort paths deterministically.
        let loader = MediaStreamLoader(
            token: "tok-200",
            sessionConfiguration: makeMockSessionConfiguration(),
            unexpected200SkipLimitBytes: 128
        )
        defer { loader.invalidate() }

        let streamURL = try XCTUnwrap(URL(string: "pmstream://\(host)/media/lib/lib_1/originals/full.mp4"))

        // 1) Offset 0, length 20 -> must deliver EXACTLY [0..<20] and stop early.
        let expZero = expectation(description: "200 offset 0 clamped")
        let reqZeroData = MockDataRequest(requestedOffset: 0, requestedLength: 20)
        let reqZero = MockStreamLoadingRequest(url: streamURL, includeContentInfo: true, dataRequest: reqZeroData) { error in
            XCTAssertNil(error)
            expZero.fulfill()
        }
        loader.enqueueLoadingRequestForTesting(reqZero)
        wait(for: [expZero], timeout: 5.0)
        XCTAssertEqual(reqZeroData.receivedData, Data(fullPayload[0..<20]))

        // 2) Small offset 64 (<= 128), length 24 -> must skip first 64 bytes and deliver exact [64..<88].
        let expSmall = expectation(description: "200 small offset skipped")
        let reqSmallData = MockDataRequest(requestedOffset: 64, requestedLength: 24)
        let reqSmall = MockStreamLoadingRequest(url: streamURL, includeContentInfo: false, dataRequest: reqSmallData) { error in
            XCTAssertNil(error)
            expSmall.fulfill()
        }
        loader.enqueueLoadingRequestForTesting(reqSmall)
        wait(for: [expSmall], timeout: 5.0)
        XCTAssertEqual(reqSmallData.receivedData, Data(fullPayload[64..<88]))

        // 3) Large offset 256 (> 128 threshold) -> must abort with error and deliver ZERO bytes!
        let expLarge = expectation(description: "200 large offset rejected")
        let reqLargeData = MockDataRequest(requestedOffset: 256, requestedLength: 24)
        let reqLarge = MockStreamLoadingRequest(url: streamURL, includeContentInfo: false, dataRequest: reqLargeData) { error in
            XCTAssertNotNil(error)
            expLarge.fulfill()
        }
        loader.enqueueLoadingRequestForTesting(reqLarge)
        wait(for: [expLarge], timeout: 5.0)
        XCTAssertTrue(reqLargeData.receivedData.isEmpty)
    }

    func testMediaStreamLoaderDidCancelAndColdStreamEvent() throws {
        let host = "stream-cold-\(UUID().uuidString.lowercased()).test"
        let payload = Data(repeating: 0x22, count: 64)
        MediaMockURLProtocol.register(host: host) { request in
            guard let url = request.url else { throw URLError(.badURL) }
            let resp = try XCTUnwrap(HTTPURLResponse(
                url: url,
                statusCode: 206,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Type": "video/mp4",
                    "Content-Range": "bytes 0-63/64",
                    "Content-Length": "64",
                    "X-Storage-Tier": "cold-stream",
                ]
            ))
            return (resp, payload)
        }
        defer { MediaMockURLProtocol.unregister(host: host) }

        final class EventCollector: @unchecked Sendable {
            private let lock = NSLock()
            private var events: [MediaStreamEvent] = []
            func append(_ event: MediaStreamEvent) {
                lock.withLock { events.append(event) }
            }
            func all() -> [MediaStreamEvent] {
                lock.withLock { events }
            }
        }
        let collector = EventCollector()
        let loader = MediaStreamLoader(
            token: "tok-cold",
            sessionConfiguration: makeMockSessionConfiguration(),
            onStreamEvent: { event in
                collector.append(event)
            }
        )
        defer { loader.invalidate() }

        let exp = expectation(description: "Cold stream 206 completed")
        let dataReq = MockDataRequest(requestedOffset: 0, requestedLength: 64)
        let url = try XCTUnwrap(URL(string: "pmstream://\(host)/media/lib/lib_1/originals/cold.mp4"))
        let loadingReq = MockStreamLoadingRequest(url: url, includeContentInfo: true, dataRequest: dataReq) { error in
            XCTAssertNil(error)
            exp.fulfill()
        }
        loader.enqueueLoadingRequestForTesting(loadingReq)
        wait(for: [exp], timeout: 5.0)
        XCTAssertTrue(collector.all().contains(.coldStreamDetected))
        XCTAssertEqual(dataReq.receivedData, payload)

        // Verify cancel cleans up without crashing
        let cancelReq = MockStreamLoadingRequest(
            url: url,
            includeContentInfo: false,
            dataRequest: MockDataRequest(requestedOffset: 0, requestedLength: 64),
            onFinish: { _ in }
        )
        loader.enqueueLoadingRequestForTesting(cancelReq)
        loader.cancelLoadingRequestForTesting(requestID: cancelReq.requestID)
        let drainExp = expectation(description: "Loader queue drained after cancel")
        loader.loaderQueue.async {
            drainExp.fulfill()
        }
        wait(for: [drainExp], timeout: 5.0)
    }

    // MARK: - 6. LocalSyncEngine & AutoCleanEngine Integration Tests

    func testLocalSyncEngineImageVsVideoRoutingAndBatchAbort() async throws {
        let dir = try XCTUnwrap(tempDir)
        let img = try makeCGImage(width: 1200, height: 800) { x, y in
            (UInt8((x * 9 + y * 5) & 0xff), UInt8((x ^ y) & 0xff), UInt8((x + y * 13) & 0xff))
        }
        let jpgURL = dir.appendingPathComponent("car.jpg")
        let jpgData = try encodeImage(img, utType: .jpeg, quality: 0.9)
        try jpgData.write(to: jpgURL)

        let vidURL = dir.appendingPathComponent("clip.mp4")
        let vidData = Data(repeating: 0x11, count: 4096)
        try vidData.write(to: vidURL)

        let imgEntry = LocalMediaEntry(
            assetIdentifier: "ASSET-IMG-1",
            folder: "Camera",
            filename: "car.jpg",
            mimeType: "image/jpeg",
            isVideo: false,
            isGif: false,
            sizeBytes: Int64(jpgData.count),
            dateModifiedSec: 1_700_000_100,
            dateTakenMs: 1_700_000_100_000,
            width: 1200,
            height: 800
        )
        let vidEntry = LocalMediaEntry(
            assetIdentifier: "ASSET-VID-1",
            folder: "Camera",
            filename: "clip.mp4",
            mimeType: "video/mp4",
            isVideo: true,
            isGif: false,
            sizeBytes: Int64(vidData.count),
            dateModifiedSec: 1_700_000_050,
            dateTakenMs: 1_700_000_050_000,
            width: 1920,
            height: 1080,
            durationMs: 5000
        )

        let prefs = InMemoryPreferencesMock(
            snapshot: AppPreferencesSnapshot(
                serverUrl: "http://example.local:8080",
                apiToken: "token-12345678",
                syncWhitelistFolders: ["Camera"],
                wifiOnlySync: true
            )
        )
        let cache = InMemorySyncCacheMock()
        let ledger = InMemoryAutoCleanLedgerMock()
        let api = StubSyncAPIClient()
        let uploader = StubChunkUploader()
        let scanner = StubPhotoScanner(
            entries: [imgEntry, vidEntry],
            fileURLsByAssetId: ["ASSET-IMG-1": jpgURL, "ASSET-VID-1": vidURL]
        )

        // First verify Wi-Fi guard blocks when not on Wi-Fi and ignoreWifiGuard == false.
        let blockedEngine = LocalSyncEngine(
            preferences: prefs,
            syncCache: cache,
            autoCleanLedger: ledger,
            apiClient: api,
            chunkUploader: uploader,
            scanner: scanner,
            fileProvider: scanner,
            wifiCheckProvider: { false }
        )
        await blockedEngine.startSync(ignoreWifiGuard: false)
        let blockedProgress = await blockedEngine.currentProgress()
        XCTAssertFalse(blockedProgress.running)
        XCTAssertTrue(blockedProgress.message.contains("Wi-Fi"))

        // Now run with Wi-Fi satisfied: static image gets dhash + thumb + preview; video gets NO dhash & NO preview.
        let engine = LocalSyncEngine(
            preferences: prefs,
            syncCache: cache,
            autoCleanLedger: ledger,
            apiClient: api,
            chunkUploader: uploader,
            scanner: scanner,
            fileProvider: scanner,
            wifiCheckProvider: { true }
        )
        await engine.startSync(ignoreWifiGuard: false)
        await engine.waitForCurrentSync()

        let finalProgress = await engine.currentProgress()
        XCTAssertEqual(finalProgress.phase, .done)
        XCTAssertEqual(finalProgress.uploadedCount, 2)
        XCTAssertEqual(finalProgress.failedCount, 0)

        let directMeta = await uploader.directMetadata
        XCTAssertEqual(directMeta.count, 2)
        let imgMeta = try XCTUnwrap(directMeta.first { $0.filename == "car.jpg" })
        let vidMeta = try XCTUnwrap(directMeta.first { $0.filename == "clip.mp4" })
        XCTAssertEqual(imgMeta.dhash.count, 16)
        XCTAssertTrue(vidMeta.dhash.isEmpty, "Videos must never compute image dhash")

        let thumbs = await api.uploadedThumbs
        let previews = await api.uploadedPreviews
        XCTAssertEqual(thumbs.count, 1, "Static image thumbnail uploaded (synthetic non-AV mp4 yields nil video frame)")
        XCTAssertEqual(previews.count, 1, "Only static image uploads 2048px preview; video must never upload preview")
        XCTAssertEqual(previews.first?.assetId, String(imgMeta.sha256.prefix(16)))

        let cachedCount = await cache.count()
        let ledgerCount = await ledger.count()
        XCTAssertEqual(cachedCount, 2)
        XCTAssertEqual(ledgerCount, 2)

        // Verify immediate batch abort on APIError.unauthorized (shouldAbortSyncBatch == true)
        await cache.clearAll()
        await uploader.setForcedError(APIError.unauthorized("登录失效"))
        await engine.startSync(ignoreWifiGuard: true)
        await engine.waitForCurrentSync()
        let abortedProgress = await engine.currentProgress()
        XCTAssertEqual(abortedProgress.phase, .error)
        XCTAssertTrue(abortedProgress.message.contains("同步中止"))
    }

    func testAutoCleanEngineGuardrailsAndBatchDeleteLedgerCleanup() async throws {
        let prefs = InMemoryPreferencesMock(
            snapshot: AppPreferencesSnapshot(
                serverUrl: "http://example.local:8080",
                apiToken: "token-12345678",
                syncWhitelistFolders: ["Camera"],
                autoCleanAfterTagEnabled: true,
                autoCleanRequireCloudArchive: true,
                autoCleanIncludeManual: false
            )
        )
        let cache = InMemorySyncCacheMock()
        let ledger = InMemoryAutoCleanLedgerMock()
        let api = StubSyncAPIClient()

        let shaReady = String(repeating: "a", count: 64)
        let shaModified = String(repeating: "b", count: 64)
        let shaRemovedFolder = String(repeating: "c", count: 64)
        let shaPendingTag = String(repeating: "d", count: 64)

        await ledger.upsertReceipt(PendingCleanupEntry(
            sha256: shaReady,
            assetIdentifier: "ID-READY",
            folder: "Camera",
            filename: "ok.jpg",
            mime: "image/jpeg",
            size: 500_000,
            mtime: 100,
            isVideo: false
        ))
        await ledger.upsertReceipt(PendingCleanupEntry(
            sha256: shaModified,
            assetIdentifier: "ID-MODIFIED",
            folder: "Camera",
            filename: "edited.jpg",
            mime: "image/jpeg",
            size: 500_000,
            mtime: 100,
            isVideo: false
        ))
        await ledger.upsertReceipt(PendingCleanupEntry(
            sha256: shaRemovedFolder,
            assetIdentifier: "ID-UNLISTED",
            folder: "RemovedAlbum",
            filename: "other.jpg",
            mime: "image/jpeg",
            size: 300_000,
            mtime: 100,
            isVideo: false
        ))
        await ledger.upsertReceipt(PendingCleanupEntry(
            sha256: shaPendingTag,
            assetIdentifier: "ID-PENDING",
            folder: "Camera",
            filename: "wait.jpg",
            mime: "image/jpeg",
            size: 400_000,
            mtime: 100,
            isVideo: false
        ))

        await api.setCleanupExpectations(
            eligible: [shaReady, shaModified, shaRemovedFolder],
            pendingReasons: [shaPendingTag: "tagging_pending"]
        )

        let scanner = StubPhotoScanner(
            inspectionsByAssetId: [
                "ID-READY": .present(stableSize: 500_000),
                "ID-MODIFIED": .present(stableSize: 654_321), // Size changed -> MUST NOT delete!
                "ID-UNLISTED": .present(stableSize: 300_000),
                "ID-PENDING": .present(stableSize: 400_000),
            ]
        )

        let cleanEngine = AutoCleanEngine(
            preferences: prefs,
            syncCache: cache,
            ledger: ledger,
            apiClient: api,
            scanner: scanner,
            assetCleaner: scanner
        )

        let outcome = await cleanEngine.checkEligibleNow(backfillSyncedWhitelist: false)
        XCTAssertEqual(outcome.readyAssetIdentifiers, ["ID-READY"])
        XCTAssertEqual(outcome.readyShas, [shaReady])
        XCTAssertEqual(outcome.readyTotalBytes, 500_000)
        XCTAssertEqual(outcome.pendingTagCount, 1)

        // Modified & removed-folder stale receipts should have been pruned; pending & ready remain.
        let countBeforeDelete = await cleanEngine.pendingReceiptCount()
        XCTAssertEqual(countBeforeDelete, 2)

        // Execute single-prompt batch delete and verify ledger cleans ready SHA while keeping pending SHA.
        let deleteOutcome = try await cleanEngine.executeBatchDeleteForReadyAssets(
            assetIdentifiers: outcome.readyAssetIdentifiers,
            shas: outcome.readyShas
        )
        XCTAssertEqual(deleteOutcome.deletedCount, 1)
        XCTAssertEqual(deleteOutcome.freedBytes, 500_000)
        XCTAssertEqual(scanner.recordedDeletedIdentifiers(), ["ID-READY"])
        let countAfterDelete = await cleanEngine.pendingReceiptCount()
        XCTAssertEqual(countAfterDelete, 1)
    }
}
