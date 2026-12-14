import Foundation

/// Core REST API contract covering every endpoint in `services/picture-api/server.mjs`.
public protocol APIClientProtocol: Sendable {
    // MARK: Health, Authentication & Invites
    func checkHealth(serverUrl: String) async throws -> HealthStatus
    func loginWithEmail(
        serverUrl: String,
        email: String,
        password: String,
        deviceLabel: String
    ) async throws -> AuthResult
    func registerWithEmail(
        serverUrl: String,
        email: String,
        password: String,
        inviteCode: String,
        displayName: String?,
        deviceLabel: String
    ) async throws -> AuthResult
    func bindEmail(
        serverUrl: String,
        token: String,
        email: String,
        password: String?,
        currentPassword: String?,
        displayName: String?
    ) async throws -> AuthResult
    func logout(serverUrl: String, token: String) async
    func fetchMe(serverUrl: String, token: String) async throws -> UserProfile
    func fetchStats(serverUrl: String, token: String) async throws -> StatsResponse
    func createInviteCode(
        serverUrl: String,
        token: String,
        note: String,
        maxUses: Int
    ) async throws -> InviteInfo

    // MARK: Folders, Search & AI Deep Search
    func fetchFolders(
        serverUrl: String,
        token: String,
        scope: SearchScope,
        libraryId: String?
    ) async throws -> [FolderItem]
    func search(
        serverUrl: String,
        token: String,
        query: String,
        scope: SearchScope,
        limit: Int,
        offset: Int,
        mode: SearchMode,
        folders: [String],
        libraryId: String?,
        sort: SortMode,
        filter: FilterMode
    ) async throws -> SearchResponse
    func testAISearchProfile(
        serverUrl: String,
        token: String,
        profile: AISearchProfile
    ) async throws -> AIProviderTestResult
    func aiSearch(
        serverUrl: String,
        token: String,
        query: String,
        profile: AISearchProfile,
        scope: SearchScope,
        folders: [String],
        libraryId: String?,
        limit: Int
    ) async throws -> AISearchResponse

    // MARK: Libraries & Collaborator Shares
    func fetchLibraries(serverUrl: String, token: String) async throws -> [LibraryInfo]
    func createLibrary(
        serverUrl: String,
        token: String,
        request: CreateLibraryRequest
    ) async throws -> [LibraryInfo]
    func updateLibrary(
        serverUrl: String,
        token: String,
        libraryId: String,
        request: UpdateLibraryRequest
    ) async throws -> [LibraryInfo]
    func deleteOrLeaveLibrary(
        serverUrl: String,
        token: String,
        libraryId: String
    ) async throws -> [LibraryInfo]
    func shareLibrary(
        serverUrl: String,
        token: String,
        libraryId: String,
        targetEmail: String,
        permission: String
    ) async throws -> [LibraryInfo]
    func revokeLibraryShare(
        serverUrl: String,
        token: String,
        libraryId: String,
        targetUserId: String
    ) async throws -> [LibraryInfo]

    // MARK: Item Mutations (Strict `item_id` vs `id` Isolation)
    func deleteSingleItem(
        serverUrl: String,
        token: String,
        libraryId: String,
        itemId: String
    ) async throws
    func deleteItemsBatch(
        serverUrl: String,
        token: String,
        items: [ItemRefByItemId]
    ) async throws -> BatchDeleteResult
    func transferItems(
        serverUrl: String,
        token: String,
        action: TransferAction,
        items: [ItemRefByItemId],
        targetLibraryIds: [String]
    ) async throws -> TransferResult
    func updateItemTags(
        serverUrl: String,
        token: String,
        libraryId: String,
        itemId: String,
        userTags: [String]?,
        blockedTags: [String]?,
        summary: String?
    ) async throws -> TagUpdateResult
    func batchUpdateTags(
        serverUrl: String,
        token: String,
        items: [ItemRefById],
        addUserTags: [String],
        removeUserTags: [String],
        addBlockedTags: [String],
        removeBlockedTags: [String]
    ) async throws -> BatchTagResult
    func listQuickTags(serverUrl: String, token: String) async throws -> [QuickTagItem]
    func addQuickTag(
        serverUrl: String,
        token: String,
        tag: String,
        groupName: String
    ) async throws -> [QuickTagItem]
    func deleteQuickTag(
        serverUrl: String,
        token: String,
        tag: String
    ) async throws -> [QuickTagItem]
    func setItemStarred(
        serverUrl: String,
        token: String,
        item: ItemRefById,
        starred: Bool
    ) async throws -> StarUpdateResult
    func recordItemsSent(
        serverUrl: String,
        token: String,
        items: [ItemRefById]
    ) async
    func resetSendStats(
        serverUrl: String,
        token: String,
        item: ItemRefById?
    ) async throws -> Int

    // MARK: 30-Day Trash
    func fetchTrash(serverUrl: String, token: String) async throws -> TrashListResponse
    func restoreTrashItem(
        serverUrl: String,
        token: String,
        trashId: String
    ) async throws -> TrashRestoreResult
    func restoreAllTrash(serverUrl: String, token: String) async throws -> Int
    func permanentlyDeleteTrashItem(
        serverUrl: String,
        token: String,
        trashId: String
    ) async throws -> Int64
    func emptyTrash(serverUrl: String, token: String) async throws -> Int

    // MARK: Self-Hosted Public Image Shares
    func createPublicShares(
        serverUrl: String,
        token: String,
        items: [ItemRefByItemId],
        variant: SelfHostedShareVariant,
        expiresDays: Int,
        confirmPrivate: Bool
    ) async throws -> SelfHostedSharesResponse
    func listPublicShares(
        serverUrl: String,
        token: String,
        limit: Int
    ) async throws -> SelfHostedSharesResponse
    func revokePublicShare(
        serverUrl: String,
        token: String,
        shareCode: String
    ) async throws

    // MARK: Sync Helpers & Authenticated Media Streaming
    func checkSyncHashes(
        serverUrl: String,
        token: String,
        hashes: [String],
        libraryIds: [String]
    ) async throws -> HashCheckResult
    func uploadThumbJPEG(
        serverUrl: String,
        token: String,
        assetId: String,
        jpegData: Data,
        libraryIds: [String]
    ) async throws
    func uploadPreviewJPEG(
        serverUrl: String,
        token: String,
        assetId: String,
        jpegData: Data,
        libraryIds: [String]
    ) async throws
    func checkCleanupEligible(
        serverUrl: String,
        token: String,
        sha256s: [String],
        requireColdArchived: Bool,
        includeManual: Bool
    ) async throws -> CleanupEligibleResult
    func fetchMediaData(
        serverUrl: String,
        token: String,
        relativeOrAbsoluteUrl: String,
        timeoutSeconds: TimeInterval
    ) async throws -> Data
    func downloadMediaToFile(
        serverUrl: String,
        token: String,
        relativeOrAbsoluteUrl: String,
        destinationURL: URL,
        onProgress: (@Sendable (Int64, Int64) -> Void)?
    ) async throws -> (bytesWritten: Int64, contentType: String?)
}

/// Lossless direct (`<= 32 MiB`) and resumable 16 MiB chunked (`> 32 MiB`, up to `12 GiB`) uploader protocol.
public protocol ChunkUploaderProtocol: Sendable {
    func uploadOriginalDirect(
        serverUrl: String,
        token: String,
        fileURL: URL,
        metadata: UploadMetadata,
        onBytesWritten: (@Sendable (Int64) -> Void)?
    ) async throws -> UploadResponse

    func uploadChunked(
        serverUrl: String,
        token: String,
        fileURL: URL,
        metadata: UploadMetadata,
        chunkSize: Int,
        onBytesWritten: (@Sendable (Int64) -> Void)?
    ) async throws -> UploadResponse

    func initChunkSession(
        serverUrl: String,
        token: String,
        request: ChunkInitRequest
    ) async throws -> ChunkInitResponse

    func queryChunkSessionStatus(
        serverUrl: String,
        token: String,
        sessionId: String
    ) async throws -> ChunkStatusResponse

    func abortChunkSession(
        serverUrl: String,
        token: String,
        sessionId: String
    ) async
}

/// Multi-provider image host engine covering all 9 `ImageHostProviderType` implementations.
public protocol ImageHostClientProtocol: Sendable {
    func uploadFile(
        profile: ImageHostProfile,
        fileURL: URL,
        fileName: String,
        mimeType: String,
        title: String,
        libraryId: String,
        itemId: String,
        isPrivate: Bool,
        expiresDays: Int
    ) async -> ImageHostUploadResult

    func deleteRemote(
        profile: ImageHostProfile?,
        record: ExternalShareRecord
    ) async -> ImageHostDeleteResult

    func testConnection(
        profile: ImageHostProfile,
        fallbackServerUrl: String,
        fallbackToken: String
    ) async -> ImageHostTestResult
}
