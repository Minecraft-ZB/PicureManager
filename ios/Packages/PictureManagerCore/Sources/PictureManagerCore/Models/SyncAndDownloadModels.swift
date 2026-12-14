import Foundation

/// Shared byte/speed/ETA formatting utilities matching `LocalSyncManager.kt`.
public enum ByteFormatters {
    public static func formatBytes(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "0B" }
        if bytes >= 1_073_741_824 {
            return String(format: "%.2fGB", Double(bytes) / 1_073_741_824.0)
        }
        if bytes >= 1_048_576 {
            return String(format: "%.1fMB", Double(bytes) / 1_048_576.0)
        }
        if bytes >= 1024 {
            return "\(bytes / 1024)KB"
        }
        return "\(bytes)B"
    }

    public static func formatSpeed(_ bytesPerSec: Int64) -> String {
        guard bytesPerSec > 0 else { return "计算中..." }
        if bytesPerSec >= 1_048_576 {
            return String(format: "%.1f MB/s", Double(bytesPerSec) / 1_048_576.0)
        }
        if bytesPerSec >= 1024 {
            return "\(bytesPerSec / 1024) KB/s"
        }
        return "\(bytesPerSec) B/s"
    }

    public static func formatETA(_ seconds: Int64) -> String {
        guard seconds > 0 else { return "" }
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        let secs = seconds % 60
        if hours > 0 {
            return "约\(hours)时\(minutes)分"
        }
        if minutes > 0 {
            return "约\(minutes)分\(secs)秒"
        }
        return "约\(secs)秒"
    }
}

/// Summary of a local PhotoKit album scanned for whitelist selection.
public struct LocalFolderSummary: Sendable, Codable, Hashable, Identifiable {
    public var id: String { name }
    public let identifier: String
    public let name: String
    public let imageCount: Int
    public let gifCount: Int
    public let videoCount: Int
    public let totalBytes: Int64

    public init(
        identifier: String = "",
        name: String,
        imageCount: Int = 0,
        gifCount: Int = 0,
        videoCount: Int = 0,
        totalBytes: Int64 = 0
    ) {
        self.identifier = identifier
        self.name = name
        self.imageCount = imageCount
        self.gifCount = gifCount
        self.videoCount = videoCount
        self.totalBytes = totalBytes
    }

    public var totalCount: Int {
        imageCount + gifCount + videoCount
    }

    public func badgeText() -> String {
        var parts: [String] = []
        if imageCount > 0 { parts.append("🖼️ \(imageCount)图") }
        if gifCount > 0 { parts.append("🎞️ \(gifCount)GIF") }
        if videoCount > 0 { parts.append("🎬 \(videoCount)视频") }
        return parts.isEmpty ? "0项" : parts.joined(separator: " · ")
    }

    public func formatSize() -> String {
        ByteFormatters.formatBytes(totalBytes)
    }
}

/// Normalized local PhotoKit asset entry eligible for lossless sync.
public struct LocalMediaEntry: Sendable, Codable, Hashable, Identifiable {
    public var id: String { assetIdentifier }
    public let assetIdentifier: String
    public let folder: String
    public let filename: String
    public let mimeType: String
    public let isVideo: Bool
    public let isGif: Bool
    public let sizeBytes: Int64
    public let dateModifiedSec: Int64
    public let dateTakenMs: Int64
    public let width: Int
    public let height: Int
    public let durationMs: Int64

    public init(
        assetIdentifier: String,
        folder: String,
        filename: String,
        mimeType: String,
        isVideo: Bool = false,
        isGif: Bool = false,
        sizeBytes: Int64 = 0,
        dateModifiedSec: Int64 = 0,
        dateTakenMs: Int64 = 0,
        width: Int = 0,
        height: Int = 0,
        durationMs: Int64 = 0
    ) {
        self.assetIdentifier = assetIdentifier
        self.folder = folder
        self.filename = filename
        self.mimeType = mimeType
        self.isVideo = isVideo
        self.isGif = isGif
        self.sizeBytes = sizeBytes
        self.dateModifiedSec = dateModifiedSec
        self.dateTakenMs = dateTakenMs
        self.width = width
        self.height = height
        self.durationMs = durationMs
    }

    /// Entry-level fingerprint suffix (`<assetIdentifier>|<stableSize>|<modificationDateSec>`).
    public func cacheKey() -> String {
        "\(assetIdentifier)|\(sizeBytes)|\(dateModifiedSec)"
    }

    /// Library-scoped sync deduplication key (`<sortedTargetLibIdsCsv>|<assetIdentifier>|<stableSize>|<modificationDateSec>`).
    public func scopedCacheKey(targetLibraryIds: [String]) -> String {
        let prefix = targetLibraryIds.sorted().joined(separator: ",")
        return "\(prefix)|\(cacheKey())"
    }
}

/// Phase enumeration for `SyncProgress`.
public enum SyncPhase: String, Sendable, Codable, Hashable {
    case idle
    case scanning
    case checking
    case uploading
    case done
    case cancelled
    case error
}

/// Live telemetry snapshot for `SyncProgressCardView` (throttled at 250ms).
public struct SyncProgress: Sendable, Codable, Hashable {
    public let running: Bool
    public let message: String
    public let uploadedCount: Int
    public let skippedCount: Int
    public let failedCount: Int
    public let phase: SyncPhase
    public let targetLibName: String
    public let currentFileName: String
    public let totalFiles: Int
    public let completedFiles: Int
    public let totalBytes: Int64
    public let uploadedBytes: Int64
    public let speedBytesPerSec: Int64
    public let etaSeconds: Int64

    public init(
        running: Bool = false,
        message: String = "未同步",
        uploadedCount: Int = 0,
        skippedCount: Int = 0,
        failedCount: Int = 0,
        phase: SyncPhase = .idle,
        targetLibName: String = "",
        currentFileName: String = "",
        totalFiles: Int = 0,
        completedFiles: Int = 0,
        totalBytes: Int64 = 0,
        uploadedBytes: Int64 = 0,
        speedBytesPerSec: Int64 = 0,
        etaSeconds: Int64 = 0
    ) {
        self.running = running
        self.message = message
        self.uploadedCount = uploadedCount
        self.skippedCount = skippedCount
        self.failedCount = failedCount
        self.phase = phase
        self.targetLibName = targetLibName
        self.currentFileName = currentFileName
        self.totalFiles = totalFiles
        self.completedFiles = completedFiles
        self.totalBytes = totalBytes
        self.uploadedBytes = uploadedBytes
        self.speedBytesPerSec = speedBytesPerSec
        self.etaSeconds = etaSeconds
    }

    public static let idle = SyncProgress()

    public var pendingFiles: Int {
        max(0, totalFiles - completedFiles)
    }

    public var remainingBytes: Int64 {
        max(0, totalBytes - uploadedBytes)
    }

    public var percent: Int {
        if !running && phase == .done {
            return 100
        }
        if totalBytes > 0 {
            let pct = Int((uploadedBytes * 100) / totalBytes)
            return min(100, max(0, pct))
        }
        if totalFiles > 0 {
            let pct = (completedFiles * 100) / totalFiles
            return min(100, max(0, pct))
        }
        return 0
    }
}

/// Response from `POST /api/sync/check-hashes`.
public struct HashCheckResult: Sendable, Codable, Hashable {
    public let libraryIds: [String]
    public let libraryNames: [String]
    public let libraryId: String
    public let libraryName: String
    public let existing: Set<String>
    public let usedBytes: Int64
    public let quotaMaxBytes: Int64
    public let maxUploadBytes: Int64

    public init(
        libraryIds: [String] = [],
        libraryNames: [String] = [],
        libraryId: String = "",
        libraryName: String = "",
        existing: Set<String> = [],
        usedBytes: Int64 = 0,
        quotaMaxBytes: Int64 = 0,
        maxUploadBytes: Int64 = MediaFormatSets.maxUploadBytes
    ) {
        self.libraryIds = libraryIds
        self.libraryNames = libraryNames
        self.libraryId = libraryId
        self.libraryName = libraryName
        self.existing = existing
        self.usedBytes = usedBytes
        self.quotaMaxBytes = quotaMaxBytes
        self.maxUploadBytes = maxUploadBytes
    }

    public enum CodingKeys: String, CodingKey {
        case libraryIds = "library_ids"
        case libraryNames = "library_names"
        case libraryId = "library_id"
        case libraryName = "library_name"
        case existing
        case usedBytes = "used_bytes"
        case quotaMaxBytes = "quota_max_bytes"
        case maxUploadBytes = "max_upload_bytes"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedIds = try c.decodeIfPresent([String].self, forKey: .libraryIds) ?? []
        let singleId = try c.decodeIfPresent(String.self, forKey: .libraryId) ?? ""
        libraryIds = decodedIds.isEmpty && !singleId.isEmpty ? [singleId] : decodedIds
        libraryId = singleId.isEmpty ? (decodedIds.first ?? "") : singleId
        libraryNames = try c.decodeIfPresent([String].self, forKey: .libraryNames) ?? []
        libraryName = try c.decodeIfPresent(String.self, forKey: .libraryName) ?? ""
        let rawExisting = try c.decodeIfPresent([String].self, forKey: .existing) ?? []
        existing = Set(rawExisting.map { $0.lowercased() })
        usedBytes = try c.decodeIfPresent(Int64.self, forKey: .usedBytes) ?? 0
        quotaMaxBytes = try c.decodeIfPresent(Int64.self, forKey: .quotaMaxBytes) ?? 0
        maxUploadBytes = try c.decodeIfPresent(Int64.self, forKey: .maxUploadBytes) ?? MediaFormatSets.maxUploadBytes
    }
}

/// Metadata attached to both direct (`POST /api/sync/upload`) and chunked (`POST /api/sync/chunk/init`) uploads.
public struct UploadMetadata: Sendable, Codable, Hashable {
    public let sha256: String
    public let folder: String
    public let filename: String
    public let mimeType: String
    public let width: Int
    public let height: Int
    public let durationMs: Int64
    public let takenAtMs: Int64
    public let sizeBytes: Int64
    public let libraryIds: [String]
    public let dhash: String

    public init(
        sha256: String,
        folder: String,
        filename: String,
        mimeType: String,
        width: Int = 0,
        height: Int = 0,
        durationMs: Int64 = 0,
        takenAtMs: Int64 = 0,
        sizeBytes: Int64,
        libraryIds: [String] = [],
        dhash: String = ""
    ) {
        self.sha256 = sha256.lowercased()
        self.folder = folder
        self.filename = filename
        self.mimeType = mimeType
        self.width = width
        self.height = height
        self.durationMs = durationMs
        self.takenAtMs = takenAtMs
        self.sizeBytes = sizeBytes
        self.libraryIds = libraryIds
        self.dhash = dhash.lowercased()
    }
}

/// Request body for `POST /api/sync/chunk/init`.
public struct ChunkInitRequest: Sendable, Codable, Hashable {
    public let libraryIds: [String]
    public let filename: String
    public let folder: String
    public let mimeType: String
    public let totalBytes: Int64
    public let chunkSize: Int
    public let expectedSha256: String
    public let width: Int
    public let height: Int
    public let durationMs: Int64
    public let takenAtMs: Int64
    public let dhash: String?

    public init(metadata: UploadMetadata, chunkSize: Int = MediaFormatSets.defaultChunkSizeBytes) {
        self.libraryIds = metadata.libraryIds
        self.filename = metadata.filename
        self.folder = metadata.folder
        self.mimeType = metadata.mimeType.isEmpty ? "application/octet-stream" : metadata.mimeType
        self.totalBytes = metadata.sizeBytes
        self.chunkSize = chunkSize
        self.expectedSha256 = metadata.sha256
        self.width = metadata.width
        self.height = metadata.height
        self.durationMs = metadata.durationMs
        self.takenAtMs = metadata.takenAtMs
        self.dhash = metadata.dhash.count == 16 ? metadata.dhash : nil
    }

    public enum CodingKeys: String, CodingKey {
        case libraryIds = "library_ids"
        case filename
        case folder
        case mimeType = "mime_type"
        case totalBytes = "total_bytes"
        case chunkSize = "chunk_size"
        case expectedSha256 = "expected_sha256"
        case width
        case height
        case durationMs = "duration_ms"
        case takenAtMs = "taken_at_ms"
        case dhash
    }
}

/// Response from `POST /api/sync/chunk/init` covering all 3 branches:
/// instant CAS dedup (`instantDedup == true`), resumed session (`resumed == true`), and new session.
public struct ChunkInitResponse: Sendable, Codable, Hashable {
    public let ok: Bool
    public let instantDedup: Bool
    public let deduplicated: Bool
    public let resumed: Bool
    public let sessionId: String
    public let chunkSize: Int
    public let totalChunks: Int
    public let receivedChunks: [Int]
    public let totalBytes: Int64
    public let assetId: String
    public let sha256: String
    public let libraryIds: [String]
    public let thumbUploadUrl: String
    public let previewUploadUrl: String
    public let item: PictureItem?
    public let items: [PictureItem]
    public let error: String

    public init(
        ok: Bool = false,
        instantDedup: Bool = false,
        deduplicated: Bool = false,
        resumed: Bool = false,
        sessionId: String = "",
        chunkSize: Int = MediaFormatSets.defaultChunkSizeBytes,
        totalChunks: Int = 0,
        receivedChunks: [Int] = [],
        totalBytes: Int64 = 0,
        assetId: String = "",
        sha256: String = "",
        libraryIds: [String] = [],
        thumbUploadUrl: String = "",
        previewUploadUrl: String = "",
        item: PictureItem? = nil,
        items: [PictureItem] = [],
        error: String = ""
    ) {
        self.ok = ok
        self.instantDedup = instantDedup
        self.deduplicated = deduplicated
        self.resumed = resumed
        self.sessionId = sessionId
        self.chunkSize = chunkSize
        self.totalChunks = totalChunks
        self.receivedChunks = receivedChunks
        self.totalBytes = totalBytes
        self.assetId = assetId
        self.sha256 = sha256
        self.libraryIds = libraryIds
        self.thumbUploadUrl = thumbUploadUrl
        self.previewUploadUrl = previewUploadUrl
        self.item = item
        self.items = items
        self.error = error
    }

    public enum CodingKeys: String, CodingKey {
        case ok
        case instantDedup = "instant_dedup"
        case deduplicated
        case resumed
        case sessionId = "session_id"
        case chunkSize = "chunk_size"
        case totalChunks = "total_chunks"
        case receivedChunks = "received_chunks"
        case totalBytes = "total_bytes"
        case assetId = "id"
        case sha256
        case libraryIds = "library_ids"
        case thumbUploadUrl = "thumb_upload_url"
        case previewUploadUrl = "preview_upload_url"
        case item
        case items
        case error
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        instantDedup = try c.decodeIfPresent(Bool.self, forKey: .instantDedup) ?? false
        deduplicated = try c.decodeIfPresent(Bool.self, forKey: .deduplicated) ?? false
        resumed = try c.decodeIfPresent(Bool.self, forKey: .resumed) ?? false
        sessionId = try c.decodeIfPresent(String.self, forKey: .sessionId) ?? ""
        chunkSize = try c.decodeIfPresent(Int.self, forKey: .chunkSize) ?? MediaFormatSets.defaultChunkSizeBytes
        totalChunks = try c.decodeIfPresent(Int.self, forKey: .totalChunks) ?? 0
        receivedChunks = try c.decodeIfPresent([Int].self, forKey: .receivedChunks) ?? []
        totalBytes = try c.decodeIfPresent(Int64.self, forKey: .totalBytes) ?? 0
        assetId = try c.decodeIfPresent(String.self, forKey: .assetId) ?? ""
        sha256 = try c.decodeIfPresent(String.self, forKey: .sha256) ?? ""
        libraryIds = try c.decodeIfPresent([String].self, forKey: .libraryIds) ?? []
        thumbUploadUrl = try c.decodeIfPresent(String.self, forKey: .thumbUploadUrl) ?? ""
        previewUploadUrl = try c.decodeIfPresent(String.self, forKey: .previewUploadUrl) ?? ""
        item = try c.decodeIfPresent(PictureItem.self, forKey: .item)
        items = try c.decodeIfPresent([PictureItem].self, forKey: .items) ?? []
        error = try c.decodeIfPresent(String.self, forKey: .error) ?? ""
    }
}

/// Response from `GET /api/sync/chunk/:sessionId`.
public struct ChunkStatusResponse: Sendable, Codable, Hashable {
    public let ok: Bool
    public let sessionId: String
    public let status: String
    public let chunkSize: Int
    public let totalChunks: Int
    public let receivedChunks: [Int]
    public let totalBytes: Int64

    public init(
        ok: Bool = false,
        sessionId: String = "",
        status: String = "",
        chunkSize: Int = MediaFormatSets.defaultChunkSizeBytes,
        totalChunks: Int = 0,
        receivedChunks: [Int] = [],
        totalBytes: Int64 = 0
    ) {
        self.ok = ok
        self.sessionId = sessionId
        self.status = status
        self.chunkSize = chunkSize
        self.totalChunks = totalChunks
        self.receivedChunks = receivedChunks
        self.totalBytes = totalBytes
    }

    public enum CodingKeys: String, CodingKey {
        case ok
        case sessionId = "session_id"
        case status
        case chunkSize = "chunk_size"
        case totalChunks = "total_chunks"
        case receivedChunks = "received_chunks"
        case totalBytes = "total_bytes"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        sessionId = try c.decodeIfPresent(String.self, forKey: .sessionId) ?? ""
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? ""
        chunkSize = try c.decodeIfPresent(Int.self, forKey: .chunkSize) ?? MediaFormatSets.defaultChunkSizeBytes
        totalChunks = try c.decodeIfPresent(Int.self, forKey: .totalChunks) ?? 0
        receivedChunks = try c.decodeIfPresent([Int].self, forKey: .receivedChunks) ?? []
        totalBytes = try c.decodeIfPresent(Int64.self, forKey: .totalBytes) ?? 0
    }
}

/// Unified response from `POST /api/sync/upload` and `POST /api/sync/chunk/:sessionId/complete`.
public struct UploadResponse: Sendable, Codable, Hashable {
    public let ok: Bool
    public let deduplicated: Bool
    public let assetId: String
    public let sha256: String
    public let libraryId: String
    public let libraryIds: [String]
    public let thumbUploadUrl: String
    public let previewUploadUrl: String
    public let item: PictureItem?
    public let items: [PictureItem]
    public let error: String

    public init(
        ok: Bool,
        deduplicated: Bool = false,
        assetId: String = "",
        sha256: String = "",
        libraryId: String = "",
        libraryIds: [String] = [],
        thumbUploadUrl: String = "",
        previewUploadUrl: String = "",
        item: PictureItem? = nil,
        items: [PictureItem] = [],
        error: String = ""
    ) {
        self.ok = ok
        self.deduplicated = deduplicated
        self.assetId = assetId
        self.sha256 = sha256
        self.libraryId = libraryId
        self.libraryIds = libraryIds
        self.thumbUploadUrl = thumbUploadUrl
        self.previewUploadUrl = previewUploadUrl
        self.item = item
        self.items = items
        self.error = error
    }

    public enum CodingKeys: String, CodingKey {
        case ok
        case deduplicated
        case assetId = "id"
        case sha256
        case libraryId = "library_id"
        case libraryIds = "library_ids"
        case thumbUploadUrl = "thumb_upload_url"
        case previewUploadUrl = "preview_upload_url"
        case item
        case items
        case error
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        deduplicated = try c.decodeIfPresent(Bool.self, forKey: .deduplicated) ?? false
        assetId = try c.decodeIfPresent(String.self, forKey: .assetId) ?? ""
        sha256 = try c.decodeIfPresent(String.self, forKey: .sha256) ?? ""
        let ids = try c.decodeIfPresent([String].self, forKey: .libraryIds) ?? []
        let singleId = try c.decodeIfPresent(String.self, forKey: .libraryId) ?? ""
        libraryIds = ids.isEmpty && !singleId.isEmpty ? [singleId] : ids
        libraryId = singleId.isEmpty ? (ids.first ?? "") : singleId
        thumbUploadUrl = try c.decodeIfPresent(String.self, forKey: .thumbUploadUrl) ?? ""
        previewUploadUrl = try c.decodeIfPresent(String.self, forKey: .previewUploadUrl) ?? ""
        item = try c.decodeIfPresent(PictureItem.self, forKey: .item)
        items = try c.decodeIfPresent([PictureItem].self, forKey: .items) ?? []
        error = try c.decodeIfPresent(String.self, forKey: .error) ?? ""
    }
}

/// Eligible item returned by `POST /api/sync/cleanup-eligible`.
public struct CleanupEligibleItem: Sendable, Codable, Hashable {
    public let sha256: String
    public let libraryId: String
    public let itemId: String
    public let tagStatus: String
    public let coldStatus: String
    public let mediaKind: String
    public let summary: String

    public init(
        sha256: String,
        libraryId: String = "",
        itemId: String = "",
        tagStatus: String = "",
        coldStatus: String = "",
        mediaKind: String = "",
        summary: String = ""
    ) {
        self.sha256 = sha256.lowercased()
        self.libraryId = libraryId
        self.itemId = itemId
        self.tagStatus = tagStatus
        self.coldStatus = coldStatus
        self.mediaKind = mediaKind
        self.summary = summary
    }

    public enum CodingKeys: String, CodingKey {
        case sha256
        case libraryId = "library_id"
        case itemId = "item_id"
        case tagStatus = "tag_status"
        case coldStatus = "cold_status"
        case mediaKind = "media_kind"
        case summary
    }
}

/// Aggregated result of `POST /api/sync/cleanup-eligible`.
public struct CleanupEligibleResult: Sendable, Codable, Hashable {
    public let eligibleShas: Set<String>
    public let eligibleItems: [CleanupEligibleItem]
    public let pendingReasons: [String: String]

    public init(
        eligibleShas: Set<String> = [],
        eligibleItems: [CleanupEligibleItem] = [],
        pendingReasons: [String: String] = [:]
    ) {
        self.eligibleShas = eligibleShas
        self.eligibleItems = eligibleItems
        self.pendingReasons = pendingReasons
    }
}

/// Receipt recorded in `AutoCleanLedgerStore` keyed by 64-char lowercase `sha256`.
public struct PendingCleanupEntry: Sendable, Codable, Hashable, Identifiable {
    public var id: String { sha256 }
    public let sha256: String
    public let assetIdentifier: String
    public let path: String
    public let folder: String
    public let filename: String
    public let mime: String
    public let size: Int64
    public let mtime: Int64
    public let isVideo: Bool
    public let addedMs: Int64

    public init(
        sha256: String,
        assetIdentifier: String,
        path: String = "",
        folder: String,
        filename: String,
        mime: String,
        size: Int64,
        mtime: Int64,
        isVideo: Bool,
        addedMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        self.sha256 = sha256.lowercased()
        self.assetIdentifier = assetIdentifier
        self.path = path
        self.folder = folder
        self.filename = filename
        self.mime = mime
        self.size = size
        self.mtime = mtime
        self.isVideo = isVideo
        self.addedMs = addedMs
    }

    public enum CodingKeys: String, CodingKey {
        case sha256
        case assetIdentifier = "uri"
        case path
        case folder
        case filename
        case mime
        case size
        case mtime
        case isVideo = "is_video"
        case addedMs = "added_ms"
    }
}

/// Outcome of a post-tagging cleanup verification / execution pass (D3-A: PhotoKit single-prompt batch delete).
public struct AutoCleanupOutcome: Sendable, Codable, Hashable {
    public let processedCount: Int
    public let hiddenCount: Int
    public let deletedCount: Int
    public let freedBytes: Int64
    public let pendingTagCount: Int
    public let pendingArchiveCount: Int
    public let readyAssetIdentifiers: [String]
    public let readyShas: [String]
    public let readyTotalBytes: Int64
    public let summary: String

    public init(
        processedCount: Int = 0,
        hiddenCount: Int = 0,
        deletedCount: Int = 0,
        freedBytes: Int64 = 0,
        pendingTagCount: Int = 0,
        pendingArchiveCount: Int = 0,
        readyAssetIdentifiers: [String] = [],
        readyShas: [String] = [],
        readyTotalBytes: Int64 = 0,
        summary: String = ""
    ) {
        self.processedCount = processedCount
        self.hiddenCount = hiddenCount
        self.deletedCount = deletedCount
        self.freedBytes = freedBytes
        self.pendingTagCount = pendingTagCount
        self.pendingArchiveCount = pendingArchiveCount
        self.readyAssetIdentifiers = readyAssetIdentifiers
        self.readyShas = readyShas
        self.readyTotalBytes = readyTotalBytes
        self.summary = summary
    }
}

/// Hidden vault statistics (retained for API parity; zero in D3-A PhotoKit Recently Deleted model).
public struct HiddenMediaStats: Sendable, Codable, Hashable {
    public let count: Int
    public let totalBytes: Int64

    public init(count: Int = 0, totalBytes: Int64 = 0) {
        self.count = count
        self.totalBytes = totalBytes
    }

    public static let empty = HiddenMediaStats()
}

/// Target local album option presented in `DownloadAlbumSheet`.
public struct LocalDownloadTarget: Sendable, Codable, Hashable, Identifiable {
    public var id: String { albumIdentifier ?? relativePath }
    public let displayName: String
    public let relativePath: String
    public let albumIdentifier: String?
    public let isSystemRoot: Bool
    public let itemCount: Int
    public let isLastUsed: Bool
    public let isDefault: Bool
    public let isCustom: Bool

    public init(
        displayName: String,
        relativePath: String,
        albumIdentifier: String? = nil,
        isSystemRoot: Bool = false,
        itemCount: Int = 0,
        isLastUsed: Bool = false,
        isDefault: Bool = false,
        isCustom: Bool = false
    ) {
        self.displayName = displayName
        self.relativePath = relativePath
        self.albumIdentifier = albumIdentifier
        self.isSystemRoot = isSystemRoot
        self.itemCount = itemCount
        self.isLastUsed = isLastUsed
        self.isDefault = isDefault
        self.isCustom = isCustom
    }
}

/// Destination container where a lossless downloaded media item was saved.
public enum DownloadDestinationKind: String, Sendable, Codable, Hashable {
    /// Saved losslessly into iOS Photos via PhotoKit (`PHAssetCreationRequest`).
    case photoLibrary = "photo_library"
    /// Saved losslessly into the Files-visible `Documents/Downloads/<album>/` directory (e.g. `.mkv` / `.webm`).
    case filesApp = "files_app"
}

/// Result of downloading a single lossless original item.
public struct DownloadOneResult: Sendable, Codable, Hashable {
    public let ok: Bool
    public let savedAssetIdentifier: String?
    public let savedFileURL: URL?
    public let destinationKind: DownloadDestinationKind
    public let savedAlbumName: String
    public let displayName: String
    public let bytesWritten: Int64
    public let error: String
    public let cancelled: Bool

    public init(
        ok: Bool,
        savedAssetIdentifier: String? = nil,
        savedFileURL: URL? = nil,
        destinationKind: DownloadDestinationKind = .photoLibrary,
        savedAlbumName: String = "",
        displayName: String = "",
        bytesWritten: Int64 = 0,
        error: String = "",
        cancelled: Bool = false
    ) {
        self.ok = ok
        self.savedAssetIdentifier = savedAssetIdentifier
        self.savedFileURL = savedFileURL
        self.destinationKind = destinationKind
        self.savedAlbumName = savedAlbumName
        self.displayName = displayName
        self.bytesWritten = bytesWritten
        self.error = error
        self.cancelled = cancelled
    }
}

/// Live progress update emitted while downloading originals.
public struct DownloadProgressUpdate: Sendable, Hashable {
    public let currentIndex: Int
    public let totalCount: Int
    public let currentFileName: String
    public let bytesWritten: Int64
    public let expectedBytes: Int64
    public let isColdHydrating: Bool

    public init(
        currentIndex: Int,
        totalCount: Int,
        currentFileName: String,
        bytesWritten: Int64,
        expectedBytes: Int64,
        isColdHydrating: Bool = false
    ) {
        self.currentIndex = currentIndex
        self.totalCount = totalCount
        self.currentFileName = currentFileName
        self.bytesWritten = bytesWritten
        self.expectedBytes = expectedBytes
        self.isColdHydrating = isColdHydrating
    }
}

/// Ledger entry for Channel A temporary assets written into the `QuBaoBaoSend` Photos album (D4-A).
public struct TempSendEntry: Sendable, Codable, Hashable, Identifiable {
    public var id: String { assetIdentifier }
    public let assetIdentifier: String
    public let filename: String
    public let isVideo: Bool
    public let sizeBytes: Int64
    public let createdAtMs: Int64

    public init(
        assetIdentifier: String,
        filename: String,
        isVideo: Bool = false,
        sizeBytes: Int64 = 0,
        createdAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        self.assetIdentifier = assetIdentifier
        self.filename = filename
        self.isVideo = isVideo
        self.sizeBytes = sizeBytes
        self.createdAtMs = createdAtMs
    }
}
