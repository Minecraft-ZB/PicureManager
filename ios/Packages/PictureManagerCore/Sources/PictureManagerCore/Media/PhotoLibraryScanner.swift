import AVFoundation
import Foundation
import UniformTypeIdentifiers

#if canImport(Photos)
import Photos
#endif

/// Handle to a readable local original media file produced by `PhotoAssetFileProviding`.
/// When `isTemporary == true`, callers MUST clean up the temporary file via `cleanupIfTemporary()`
/// (typically inside a `defer` block or via `withReadableOriginalFile`).
public struct StagedMediaFile: Sendable {
    public let fileURL: URL
    public let actualSizeBytes: Int64
    public let isTemporary: Bool

    public init(fileURL: URL, actualSizeBytes: Int64, isTemporary: Bool) {
        self.fileURL = fileURL
        self.actualSizeBytes = actualSizeBytes
        self.isTemporary = isTemporary
    }

    public func cleanupIfTemporary() {
        guard isTemporary else { return }
        try? FileManager.default.removeItem(at: fileURL)
    }
}

/// Abstracts reading lossless original bytes for a local asset (zero-copy `AVURLAsset` passthrough
/// or disk-space-checked `PHAssetResourceManager.writeData` staging) so `LocalSyncEngine` can be
/// unit-tested deterministically on macOS without live PhotoKit permissions.
public protocol PhotoAssetFileProviding: Sendable {
    func acquireReadableOriginalFile(
        assetIdentifier: String,
        isVideo: Bool,
        expectedSizeBytes: Int64
    ) async throws -> StagedMediaFile
}

public extension PhotoAssetFileProviding {
    func withReadableOriginalFile<T: Sendable>(
        assetIdentifier: String,
        isVideo: Bool,
        expectedSizeBytes: Int64,
        isolation: isolated (any Actor)? = #isolation,
        _ body: (StagedMediaFile) async throws -> T
    ) async throws -> T {
        let staged = try await acquireReadableOriginalFile(
            assetIdentifier: assetIdentifier,
            isVideo: isVideo,
            expectedSizeBytes: expectedSizeBytes
        )
        defer {
            staged.cleanupIfTemporary()
        }
        return try await body(staged)
    }
}

/// Result of inspecting a local photo asset prior to post-tagging cleanup.
public enum LocalAssetInspection: Sendable, Equatable {
    case missing
    case present(stableSize: Int64)
}

/// Abstracts PhotoKit asset existence/size verification and single-prompt batch deletion (D3-A).
public protocol PhotoAssetCleaning: Sendable {
    func inspectLocalAsset(identifier: String) async -> LocalAssetInspection
    func batchDeleteAssets(identifiers: [String]) async throws -> Int
}

/// Lightweight descriptor of a real writable user album discovered in Photos.
public struct DiscoveredWritableAlbum: Sendable, Equatable, Hashable {
    public let name: String
    public let albumIdentifier: String?
    public let itemCount: Int

    public init(name: String, albumIdentifier: String? = nil, itemCount: Int = 0) {
        self.name = name
        self.albumIdentifier = albumIdentifier
        self.itemCount = itemCount
    }
}

/// Pure, cross-platform album name normalization, friendly naming, and 5-tier download target sorting.
/// Shared by `PhotoLibraryScanner` and `MediaDownloader` and unit-testable without PhotoKit.
public enum MediaDownloadTargetPlanner {
    public static let systemRootRelativePath = "__SYSTEM_ROOT__"
    public static let systemRootDisplayName = "最近项目（系统相册根目录）"
    private static let maxAlbumNameLength = 48
    private static let legacyRootPrefixes = ["pictures/", "dcim/", "movies/"]

    /// Normalizes a user-entered album name or legacy relative path into a safe single-level album / directory name.
    /// Strips illegal path/control characters, trims dots and whitespace, clamps to 48 characters,
    /// and rejects excluded names (`QuBaoBaoSend`, `.QuBaoBaoHidden`, dot-prefixed).
    public static func normalizeAlbumName(_ raw: String) -> String {
        let unified = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
        guard !unified.isEmpty else { return "" }

        if isSystemRootIdentifier(unified) {
            return systemRootRelativePath
        }

        var working = unified
        while working.hasPrefix("/") {
            working.removeFirst()
        }
        while working.hasSuffix("/") {
            working.removeLast()
        }

        let lowerWorking = working.lowercased()
        for prefix in legacyRootPrefixes where lowerWorking.hasPrefix(prefix) {
            let remainder = String(working.dropFirst(prefix.count))
            if !remainder.isEmpty {
                working = remainder
            }
            break
        }

        if isSystemRootIdentifier(working) {
            return systemRootRelativePath
        }

        // Reject any hidden (dot-prefixed) or excluded raw segment (e.g., QuBaoBaoSend, .QuBaoBaoHidden)
        // BEFORE trimming dots so hidden directories can never slip through as normal album names.
        let rawSegments = working.split(separator: "/").map {
            String($0).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !rawSegments.isEmpty else { return "" }
        for rawSeg in rawSegments where MediaFormatSets.isExcludedFolderName(rawSeg) {
            return ""
        }

        // Clean path segments and join nested segments cleanly with "_" so directory creation is always safe.
        let illegalChars = CharacterSet(charactersIn: "\\/:*?\"<>|").union(.controlCharacters)
        let segments = rawSegments
            .map { segment -> String in
                let replaced = segment.unicodeScalars.map { scalar -> String in
                    illegalChars.contains(scalar) ? "_" : String(scalar)
                }.joined()
                let trimmedDots = replaced
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "."))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmedDots
            }
            .filter { !$0.isEmpty && $0 != "." && $0 != ".." }

        guard !segments.isEmpty else { return "" }

        for seg in segments where MediaFormatSets.isExcludedFolderName(seg) {
            return ""
        }

        let joined = segments.joined(separator: "_")
        let truncated = String(joined.prefix(maxAlbumNameLength))
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !truncated.isEmpty, !MediaFormatSets.isExcludedFolderName(truncated) else {
            return ""
        }
        return truncated
    }

    /// Returns true if the input represents the Photos system root ("Recents" / "最近项目" / legacy `DCIM/Camera`).
    public static func isSystemRootIdentifier(_ raw: String) -> Bool {
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .lowercased()
        return trimmed == systemRootRelativePath.lowercased()
            || trimmed == "recents"
            || trimmed == "最近项目"
            || trimmed == systemRootDisplayName.lowercased()
            || trimmed == "dcim/camera"
    }

    /// Maps a canonical album name into its user-facing friendly Chinese label matching `MediaDownloader.kt`.
    public static func friendlyAlbumName(_ albumName: String, isSystemRoot: Bool = false) -> String {
        if isSystemRoot || isSystemRootIdentifier(albumName) {
            return systemRootDisplayName
        }
        let norm = albumName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if norm.caseInsensitiveCompare(MediaFormatSets.defaultDownloadAlbumName) == .orderedSame
            || norm.caseInsensitiveCompare("Pictures/QuBaoBao") == .orderedSame {
            return "QuBaoBao（趣宝宝下载）"
        }
        let leaf = norm.split(separator: "/").last.map(String.init) ?? norm
        switch leaf.lowercased() {
        case "camera":
            return "相机"
        case "weixin", "wechat":
            return "微信"
        case "screenshots":
            return "截屏"
        case "qq_images":
            return "QQ 图片"
        case "pictures":
            return "Pictures 主目录"
        case "dcim":
            return "DCIM 相册主目录"
        case "movies":
            return "Movies 视频目录"
        default:
            return leaf.isEmpty ? MediaFormatSets.defaultDownloadAlbumName : leaf
        }
    }

    /// Builds the strictly ordered 5-tier download target list:
    /// 1. Last-used album (`isLastUsed = true`)
    /// 2. Default recommended `QuBaoBao` (`isDefault = true`)
    /// 3. User-created custom albums (`isCustom = true`)
    /// 4. Real writable Photos albums sorted by `itemCount` descending
    /// 5. Fallback system root (`最近项目（系统相册根目录）`, `isSystemRoot = true`)
    public static func buildTargets(
        lastUsedAlbum: String,
        customAlbums: [String],
        discoveredAlbums: [DiscoveredWritableAlbum]
    ) -> [LocalDownloadTarget] {
        let normalizedLastRaw = normalizeAlbumName(lastUsedAlbum)
        let lastPath = normalizedLastRaw.isEmpty
            ? MediaFormatSets.defaultDownloadAlbumName
            : normalizedLastRaw
        let lastIsSystemRoot = (lastPath == systemRootRelativePath)

        var normalizedCustom: [String] = []
        var customKeySet: Set<String> = []
        for raw in customAlbums {
            let norm = normalizeAlbumName(raw)
            guard !norm.isEmpty, norm != systemRootRelativePath else { continue }
            let key = norm.lowercased()
            if customKeySet.insert(key).inserted {
                normalizedCustom.append(norm)
            }
        }

        // Deduplicate discovered real albums (excluding QuBaoBaoSend / hidden) keeping highest item count.
        var discoveredByKey: [String: DiscoveredWritableAlbum] = [:]
        for album in discoveredAlbums {
            let norm = normalizeAlbumName(album.name)
            guard !norm.isEmpty, norm != systemRootRelativePath else { continue }
            let key = norm.lowercased()
            if let existing = discoveredByKey[key] {
                if album.itemCount > existing.itemCount {
                    discoveredByKey[key] = DiscoveredWritableAlbum(
                        name: norm,
                        albumIdentifier: album.albumIdentifier ?? existing.albumIdentifier,
                        itemCount: album.itemCount
                    )
                }
            } else {
                discoveredByKey[key] = DiscoveredWritableAlbum(
                    name: norm,
                    albumIdentifier: album.albumIdentifier,
                    itemCount: album.itemCount
                )
            }
        }

        var output: [LocalDownloadTarget] = []
        var seenKeys: Set<String> = []

        func appendTarget(
            path: String,
            isSystemRoot: Bool,
            isLast: Bool,
            isDefault: Bool,
            isCustom: Bool
        ) {
            let key = isSystemRoot ? systemRootRelativePath.lowercased() : path.lowercased()
            guard seenKeys.insert(key).inserted else { return }
            let matched = isSystemRoot ? nil : discoveredByKey[key]
            let canonicalPath = isSystemRoot ? systemRootRelativePath : (matched?.name ?? path)
            output.append(
                LocalDownloadTarget(
                    displayName: friendlyAlbumName(canonicalPath, isSystemRoot: isSystemRoot),
                    relativePath: canonicalPath,
                    albumIdentifier: matched?.albumIdentifier,
                    isSystemRoot: isSystemRoot,
                    itemCount: matched?.itemCount ?? 0,
                    isLastUsed: isLast,
                    isDefault: isDefault,
                    isCustom: isCustom
                )
            )
        }

        // Tier 1: Last-used target pinned first
        let lastIsDefault = !lastIsSystemRoot
            && lastPath.caseInsensitiveCompare(MediaFormatSets.defaultDownloadAlbumName) == .orderedSame
        let lastIsCustom = !lastIsSystemRoot && customKeySet.contains(lastPath.lowercased())
        appendTarget(
            path: lastPath,
            isSystemRoot: lastIsSystemRoot,
            isLast: true,
            isDefault: lastIsDefault,
            isCustom: lastIsCustom
        )

        // Tier 2: Default QuBaoBao download album
        appendTarget(
            path: MediaFormatSets.defaultDownloadAlbumName,
            isSystemRoot: false,
            isLast: false,
            isDefault: true,
            isCustom: false
        )

        // Tier 3: User-created custom download albums
        for custom in normalizedCustom {
            appendTarget(
                path: custom,
                isSystemRoot: false,
                isLast: false,
                isDefault: false,
                isCustom: true
            )
        }

        // Tier 4: Real discovered writable Photos albums sorted by itemCount DESC (tie-break by name ASC)
        let sortedDiscovered = discoveredByKey.values.sorted { lhs, rhs in
            if lhs.itemCount != rhs.itemCount {
                return lhs.itemCount > rhs.itemCount
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
        for album in sortedDiscovered {
            appendTarget(
                path: album.name,
                isSystemRoot: false,
                isLast: false,
                isDefault: false,
                isCustom: false
            )
        }

        // Tier 5: Fallback system root ("最近项目")
        appendTarget(
            path: systemRootRelativePath,
            isSystemRoot: true,
            isLast: false,
            isDefault: false,
            isCustom: false
        )

        return output
    }
}

/// Thread-safe one-shot latch to ensure PhotoKit callbacks resume a Swift continuation at most once.
private final class OnceContinuationLatch: @unchecked Sendable {
    private let lock = NSLock()
    private var completed = false

    func tryClaim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !completed else { return false }
        completed = true
        return true
    }
}

/// PhotoKit local album scanner, whitelist query engine, and lossless original file provider.
///
/// Key guarantees:
/// - Compatible with `.authorized` and `.limited` permissions (iOS 16+ / macOS 13+).
/// - Unconditionally collects all `PHAsset.localIdentifier`s in `QuBaoBaoSend` (and `.QuBaoBaoHidden`)
///   before scanning and hard-excludes them to prevent Channel A send-loop re-uploads.
/// - Deduplicates across multiple whitelisted albums by `PHAsset.localIdentifier`, attributing each asset
///   to its most specific custom user album first.
/// - Live Photos strictly select `.fullSizePhoto` / `.photo` main still image, NEVER `.pairedVideo`.
/// - Single unified `resolveStableAssetSize(asset:resource:)` keeps `SyncCache` fingerprint keys consistent.
/// - Video original access tries zero-copy read-only `AVURLAsset` passthrough first, falling back to
///   disk-space-checked `PHAssetResourceManager.writeData` staging with guaranteed `defer` cleanup.
public final class PhotoLibraryScanner: PhotoLibraryScannerProtocol, PhotoAssetFileProviding, PhotoAssetCleaning, Sendable {
    /// Safety margin (256 MiB) required before staging a local media resource to temporary disk.
    public static let diskSpaceSafetyMarginBytes: Int64 = 256 * 1024 * 1024

    /// Known localized title groups for iOS system Smart Albums so switching system display language
    /// never silently breaks already-saved whitelist preferences.
    private static let smartAlbumLocaleGroups: [Set<String>] = [
        ["截屏", "屏幕快照", "screenshots"],
        ["自拍", "selfies"],
        ["动图", "animated"],
        ["视频", "videos"],
        ["个人收藏", "favorites", "favourites"],
        ["最近项目", "所有照片", "相机胶卷", "recents", "all photos", "camera roll"],
    ]

    /// Evaluates whether a PhotoKit collection matches the user's saved whitelist.
    /// Supports stable `collection.localIdentifier` matching first, with fallback to `localizedTitle`
    /// and cross-locale Smart Album aliases for backward compatibility with already-saved preferences.
    public static func matchesWhitelist(
        collectionIdentifier: String,
        collectionName: String,
        isSmartAlbum: Bool = false,
        whitelist: Set<String>
    ) -> Bool {
        guard !whitelist.isEmpty else { return false }
        if !collectionIdentifier.isEmpty && whitelist.contains(collectionIdentifier) {
            return true
        }
        if whitelist.contains(collectionName) {
            return true
        }
        if isSmartAlbum {
            return smartAlbumAliasesMatch(name: collectionName, whitelist: whitelist)
        }
        return false
    }

    /// Returns true when `name` belongs to the same known Smart Album locale group as any entry in `whitelist`.
    public static func smartAlbumAliasesMatch(name: String, whitelist: Set<String>) -> Bool {
        let loweredName = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !loweredName.isEmpty else { return false }
        guard let group = smartAlbumLocaleGroups.first(where: { $0.contains(loweredName) }) else {
            return false
        }
        return whitelist.contains { entry in
            group.contains(entry.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        }
    }

    private let stageDirectoryURL: URL

    public init(stageDirectoryURL: URL? = nil) {
        self.stageDirectoryURL = stageDirectoryURL
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("pm_sync_stage", isDirectory: true)
    }

    // MARK: - Authorization

    public func authorizationStatus() -> PhotoLibraryAuthState {
        #if canImport(Photos)
        return Self.mapAuthorizationStatus(PHPhotoLibrary.authorizationStatus(for: .readWrite))
        #else
        return .denied
        #endif
    }

    public func requestReadWriteAuthorization() async -> PhotoLibraryAuthState {
        #if canImport(Photos)
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        return Self.mapAuthorizationStatus(status)
        #else
        return .denied
        #endif
    }

    #if canImport(Photos)
    private static func mapAuthorizationStatus(_ status: PHAuthorizationStatus) -> PhotoLibraryAuthState {
        switch status {
        case .notDetermined:
            return .notDetermined
        case .authorized:
            return .authorized
        case .denied:
            return .denied
        case .restricted:
            return .restricted
        case .limited:
            return .limited
        @unknown default:
            return .denied
        }
    }
    #endif

    // MARK: - Unified Size & Primary Resource Resolution

    #if canImport(Photos)
    /// Single source of truth for stable asset byte size used in `SyncCache` fingerprint keys and
    /// `AutoCleanEngine` modification guards.
    /// Returns positive `PHAssetResource.value(forKey: "fileSize")` when available, otherwise `0`.
    public static func resolveStableAssetSize(asset: PHAsset, resource: PHAssetResource?) -> Int64 {
        _ = asset
        guard let resource else { return 0 }
        if let rawInt64 = resource.value(forKey: "fileSize") as? Int64, rawInt64 > 0 {
            return rawInt64
        }
        if let rawNumber = resource.value(forKey: "fileSize") as? NSNumber {
            let value = rawNumber.int64Value
            return value > 0 ? value : 0
        }
        return 0
    }

    /// Selects the single canonical lossless original resource for a `PHAsset`.
    /// - For images (including **Live Photos**): selects `.fullSizePhoto` or `.photo` ONLY;
    ///   NEVER selects `.pairedVideo` or `.fullSizePairedVideo`.
    /// - For videos: selects `.fullSizeVideo` or `.video`.
    public static func resolveOriginalResource(for asset: PHAsset) -> PHAssetResource? {
        let resources = PHAssetResource.assetResources(for: asset)
        guard !resources.isEmpty else { return nil }

        switch asset.mediaType {
        case .image:
            // Strictly still photo resources only — never extract paired video from Live Photos.
            if let fullPhoto = resources.first(where: { $0.type == .fullSizePhoto }) {
                return fullPhoto
            }
            if let basePhoto = resources.first(where: { $0.type == .photo }) {
                return basePhoto
            }
            return nil
        case .video:
            if let fullVideo = resources.first(where: { $0.type == .fullSizeVideo }) {
                return fullVideo
            }
            if let baseVideo = resources.first(where: { $0.type == .video }) {
                return baseVideo
            }
            return nil
        default:
            return nil
        }
    }

    private static func resolveMimeType(for resource: PHAssetResource, isVideo: Bool, filename: String) -> String {
        if let utType = UTType(resource.uniformTypeIdentifier),
           let preferredMime = utType.preferredMIMEType,
           !preferredMime.isEmpty {
            return preferredMime.lowercased()
        }
        let lowerName = filename.lowercased()
        let rawExt: String
        if let dot = lowerName.lastIndex(of: ".") {
            rawExt = String(lowerName[lowerName.index(after: dot)...])
        } else {
            rawExt = ""
        }
        if isVideo {
            switch rawExt {
            case "mov": return "video/quicktime"
            case "mkv": return "video/x-matroska"
            case "webm": return "video/webm"
            case "3gp": return "video/3gpp"
            default: return "video/mp4"
            }
        }
        switch rawExt {
        case "png": return "image/png"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "heic", "heif": return "image/heic"
        case "bmp": return "image/bmp"
        case "avif": return "image/avif"
        default: return "image/jpeg"
        }
    }

    private static func resolveFilename(for asset: PHAsset, resource: PHAssetResource, isVideo: Bool) -> String {
        let raw = resource.originalFilename.trimmingCharacters(in: .whitespacesAndNewlines)
        if !raw.isEmpty {
            return raw
        }
        let shortId = String(
            asset.localIdentifier
                .replacingOccurrences(of: "/", with: "_")
                .prefix(16)
        )
        let ext: String
        if let utType = UTType(resource.uniformTypeIdentifier),
           let preferredExt = utType.preferredFilenameExtension,
           !preferredExt.isEmpty {
            ext = preferredExt.lowercased()
        } else {
            ext = isVideo ? "mp4" : "jpg"
        }
        return "media_\(shortId).\(ext)"
    }

    /// Collects all `PHAsset.localIdentifier`s inside `QuBaoBaoSend` and `.QuBaoBaoHidden` albums
    /// so scanning and syncing unconditionally exclude temporary send-channel assets.
    private static func collectHardExcludedAssetIdentifiers() -> Set<String> {
        var excluded: Set<String> = []
        let userAlbums = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
        userAlbums.enumerateObjects { collection, _, _ in
            let title = (collection.localizedTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard MediaFormatSets.isExcludedFolderName(title) else { return }
            let assets = PHAsset.fetchAssets(in: collection, options: nil)
            assets.enumerateObjects { asset, _, _ in
                excluded.insert(asset.localIdentifier)
            }
        }
        return excluded
    }

    private struct ScannedCollection {
        let collection: PHAssetCollection
        let name: String
        let isUserAlbum: Bool
        let priority: Int
    }

    /// Returns user albums followed by key smart albums in attribution priority order
    /// (user custom albums -> specific smart albums -> broad Recents smart album).
    private static func fetchCandidateCollections() -> [ScannedCollection] {
        var collections: [ScannedCollection] = []
        var seenNames: Set<String> = []

        // 1. User albums (highest attribution priority)
        let userAlbums = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
        userAlbums.enumerateObjects { collection, _, _ in
            let title = (collection.localizedTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, !MediaFormatSets.isExcludedFolderName(title) else { return }
            let key = title.lowercased()
            guard seenNames.insert(key).inserted else { return }
            collections.append(
                ScannedCollection(
                    collection: collection,
                    name: title,
                    isUserAlbum: true,
                    priority: 0
                )
            )
        }

        // 2. Key smart albums (specific albums before broad Recents)
        let smartSpecs: [(PHAssetCollectionSubtype, String, Int)] = [
            (.smartAlbumScreenshots, "截屏", 10),
            (.smartAlbumSelfPortraits, "自拍", 11),
            (.smartAlbumAnimated, "动图", 12),
            (.smartAlbumVideos, "视频", 13),
            (.smartAlbumFavorites, "个人收藏", 14),
            (.smartAlbumUserLibrary, "最近项目", 20),
        ]

        for (subtype, fallbackTitle, priority) in smartSpecs {
            let fetched = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: subtype, options: nil)
            fetched.enumerateObjects { collection, _, _ in
                let rawTitle = (collection.localizedTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let title = rawTitle.isEmpty ? fallbackTitle : rawTitle
                guard !title.isEmpty, !MediaFormatSets.isExcludedFolderName(title) else { return }
                let key = title.lowercased()
                guard seenNames.insert(key).inserted else { return }
                collections.append(
                    ScannedCollection(
                        collection: collection,
                        name: title,
                        isUserAlbum: false,
                        priority: priority
                    )
                )
            }
        }

        return collections.sorted { lhs, rhs in
            if lhs.priority != rhs.priority {
                return lhs.priority < rhs.priority
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }
    #endif

    // MARK: - PhotoLibraryScannerProtocol

    public func scanLocalFolders() async throws -> [LocalFolderSummary] {
        guard authorizationStatus().isReadable else {
            throw APIError.photoLibraryPermissionDenied
        }
        #if canImport(Photos)
        return try await Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let excludedIds = Self.collectHardExcludedAssetIdentifiers()
            let candidateCollections = Self.fetchCandidateCollections()
            var summaries: [LocalFolderSummary] = []

            let fetchOptions = PHFetchOptions()
            fetchOptions.predicate = NSPredicate(
                format: "mediaType == %d OR mediaType == %d",
                PHAssetMediaType.image.rawValue,
                PHAssetMediaType.video.rawValue
            )

            for item in candidateCollections {
                try Task.checkCancellation()
                let assets = PHAsset.fetchAssets(in: item.collection, options: fetchOptions)
                var imageCount = 0
                var gifCount = 0
                var videoCount = 0
                var totalBytes: Int64 = 0

                assets.enumerateObjects { asset, _, stop in
                    if Task.isCancelled {
                        stop.pointee = true
                        return
                    }
                    if excludedIds.contains(asset.localIdentifier) {
                        return
                    }
                    guard let resource = Self.resolveOriginalResource(for: asset) else {
                        return
                    }
                    let isVideo = (asset.mediaType == .video)
                    let filename = Self.resolveFilename(for: asset, resource: resource, isVideo: isVideo)
                    let mime = Self.resolveMimeType(for: resource, isVideo: isVideo, filename: filename)
                    let stableSize = Self.resolveStableAssetSize(asset: asset, resource: resource)
                    if stableSize > MediaFormatSets.maxUploadBytes {
                        return
                    }

                    if isVideo {
                        videoCount += 1
                    } else if MediaFormatSets.resolveNormalizedImageExt(filename: filename, mimeType: mime) == "gif" {
                        gifCount += 1
                    } else {
                        imageCount += 1
                    }
                    if stableSize > 0 {
                        totalBytes += stableSize
                    }
                }

                let total = imageCount + gifCount + videoCount
                if total > 0 {
                    summaries.append(
                        LocalFolderSummary(
                            identifier: item.collection.localIdentifier,
                            name: item.name,
                            imageCount: imageCount,
                            gifCount: gifCount,
                            videoCount: videoCount,
                            totalBytes: totalBytes
                        )
                    )
                }
            }

            return summaries.sorted { lhs, rhs in
                if lhs.totalCount != rhs.totalCount {
                    return lhs.totalCount > rhs.totalCount
                }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
        }.value
        #else
        return []
        #endif
    }

    public func queryWhitelistedEntries(
        whitelistFolders: Set<String>,
        allowImages: Bool,
        allowGif: Bool,
        allowVideo: Bool,
        allowedImageExts: Set<String>,
        allowedVideoExts: Set<String>
    ) async throws -> [LocalMediaEntry] {
        guard authorizationStatus().isReadable else {
            throw APIError.photoLibraryPermissionDenied
        }
        guard !whitelistFolders.isEmpty else {
            return []
        }
        if !allowImages && !allowGif && !allowVideo {
            return []
        }
        #if canImport(Photos)
        return try await Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            // Hard-exclude every asset residing in QuBaoBaoSend / .QuBaoBaoHidden first.
            var seenAssetIds = Self.collectHardExcludedAssetIdentifiers()
            let candidateCollections = Self.fetchCandidateCollections()
            var entries: [LocalMediaEntry] = []

            let fetchOptions = PHFetchOptions()
            fetchOptions.sortDescriptors = [NSSortDescriptor(key: "modificationDate", ascending: false)]
            fetchOptions.predicate = NSPredicate(
                format: "mediaType == %d OR mediaType == %d",
                PHAssetMediaType.image.rawValue,
                PHAssetMediaType.video.rawValue
            )

            for item in candidateCollections {
                try Task.checkCancellation()
                guard Self.matchesWhitelist(
                    collectionIdentifier: item.collection.localIdentifier,
                    collectionName: item.name,
                    isSmartAlbum: !item.isUserAlbum,
                    whitelist: whitelistFolders
                ) else {
                    continue
                }
                guard !MediaFormatSets.isExcludedFolderName(item.name) else { continue }

                let assets = PHAsset.fetchAssets(in: item.collection, options: fetchOptions)
                assets.enumerateObjects { asset, _, stop in
                    if Task.isCancelled {
                        stop.pointee = true
                        return
                    }
                    // Global deduplication across albums by PHAsset.localIdentifier
                    // (also skips all hard-excluded QuBaoBaoSend assets).
                    guard seenAssetIds.insert(asset.localIdentifier).inserted else {
                        return
                    }
                    guard let resource = Self.resolveOriginalResource(for: asset) else {
                        return
                    }

                    let isVideo = (asset.mediaType == .video)
                    let filename = Self.resolveFilename(for: asset, resource: resource, isVideo: isVideo)
                    let mime = Self.resolveMimeType(for: resource, isVideo: isVideo, filename: filename)
                    guard MediaFormatSets.matchesUserFormatFilter(
                        allowImages: allowImages,
                        allowGif: allowGif,
                        allowVideo: allowVideo,
                        allowedImageExts: allowedImageExts,
                        allowedVideoExts: allowedVideoExts,
                        filename: filename,
                        mimeType: mime,
                        isVideo: isVideo
                    ) else {
                        return
                    }

                    let stableSize = Self.resolveStableAssetSize(asset: asset, resource: resource)
                    if stableSize > MediaFormatSets.maxUploadBytes {
                        return
                    }

                    let isGif = !isVideo
                        && MediaFormatSets.resolveNormalizedImageExt(filename: filename, mimeType: mime) == "gif"
                    let modDate = asset.modificationDate ?? asset.creationDate ?? Date(timeIntervalSince1970: 0)
                    let takenDate = asset.creationDate ?? modDate
                    let dateModifiedSec = Int64(modDate.timeIntervalSince1970)
                    let dateTakenMs = Int64((takenDate.timeIntervalSince1970 * 1000.0).rounded())
                    let durationMs = isVideo ? Int64((asset.duration * 1000.0).rounded()) : 0

                    entries.append(
                        LocalMediaEntry(
                            assetIdentifier: asset.localIdentifier,
                            folder: item.name,
                            filename: filename,
                            mimeType: mime,
                            isVideo: isVideo,
                            isGif: isGif,
                            sizeBytes: stableSize,
                            dateModifiedSec: dateModifiedSec,
                            dateTakenMs: dateTakenMs,
                            width: asset.pixelWidth,
                            height: asset.pixelHeight,
                            durationMs: durationMs
                        )
                    )
                }
            }

            return entries.sorted { $0.dateModifiedSec > $1.dateModifiedSec }
        }.value
        #else
        return []
        #endif
    }

    public func discoverWritableDownloadAlbums(
        lastUsedAlbum: String,
        customAlbums: [String]
    ) async -> [LocalDownloadTarget] {
        #if canImport(Photos)
        var discovered: [DiscoveredWritableAlbum] = []
        if authorizationStatus().isReadable {
            discovered = await Task.detached(priority: .userInitiated) {
                var albums: [DiscoveredWritableAlbum] = []
                let userAlbums = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
                userAlbums.enumerateObjects { collection, _, _ in
                    guard collection.canPerform(.addContent) else { return }
                    let title = (collection.localizedTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !title.isEmpty, !MediaFormatSets.isExcludedFolderName(title) else { return }
                    let count = PHAsset.fetchAssets(in: collection, options: nil).count
                    albums.append(
                        DiscoveredWritableAlbum(
                            name: title,
                            albumIdentifier: collection.localIdentifier,
                            itemCount: count
                        )
                    )
                }
                return albums
            }.value
        }
        return MediaDownloadTargetPlanner.buildTargets(
            lastUsedAlbum: lastUsedAlbum,
            customAlbums: customAlbums,
            discoveredAlbums: discovered
        )
        #else
        return MediaDownloadTargetPlanner.buildTargets(
            lastUsedAlbum: lastUsedAlbum,
            customAlbums: customAlbums,
            discoveredAlbums: []
        )
        #endif
    }

    // MARK: - Original File Access (Zero-Copy AVURLAsset Passthrough + Disk-Checked Fallback)

    public func acquireReadableOriginalFile(
        assetIdentifier: String,
        isVideo: Bool,
        expectedSizeBytes: Int64
    ) async throws -> StagedMediaFile {
        if Task.isCancelled {
            throw APIError.cancelled
        }
        #if canImport(Photos)
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [assetIdentifier], options: nil).firstObject else {
            throw APIError.fileReadFailed("本地相册资产已不存在")
        }
        guard let resource = Self.resolveOriginalResource(for: asset) else {
            throw APIError.fileReadFailed("无法定位原始媒体资源")
        }
        let stableSize = Self.resolveStableAssetSize(asset: asset, resource: resource)

        // Priority Path: Zero-copy read-only AVURLAsset passthrough for local videos (avoids 12 GiB disk copy).
        if isVideo || asset.mediaType == .video {
            if let passthrough = try await tryZeroCopyVideoPassthrough(asset: asset, stableSize: stableSize) {
                return passthrough
            }
        }

        if Task.isCancelled {
            throw APIError.cancelled
        }

        // Fallback Path: Check disk space safety margin (size + 256 MiB) before PHAssetResourceManager.writeData.
        let requiredEstimate = max(stableSize, expectedSizeBytes)
        try ensureSufficientDiskSpace(forBytes: requiredEstimate)

        try FileManager.default.createDirectory(at: stageDirectoryURL, withIntermediateDirectories: true)
        let ext = Self.resolveStageExtension(for: resource, isVideo: isVideo || asset.mediaType == .video)
        let stageURL = stageDirectoryURL.appendingPathComponent("stage_\(UUID().uuidString).\(ext)")

        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true

        do {
            try await writeResourceData(resource: resource, to: stageURL, options: options)
        } catch {
            try? FileManager.default.removeItem(at: stageURL)
            if Task.isCancelled {
                throw APIError.cancelled
            }
            if let apiErr = error as? APIError {
                throw apiErr
            }
            throw APIError.fileReadFailed("导出本地原件失败：\(error.localizedDescription)")
        }

        if Task.isCancelled {
            try? FileManager.default.removeItem(at: stageURL)
            throw APIError.cancelled
        }

        let actualSize = Self.fileSizeBytes(at: stageURL)
        guard actualSize > 0 else {
            try? FileManager.default.removeItem(at: stageURL)
            throw APIError.fileReadFailed("导出的本地原件为空")
        }
        return StagedMediaFile(fileURL: stageURL, actualSizeBytes: actualSize, isTemporary: true)
        #else
        _ = (assetIdentifier, isVideo, expectedSizeBytes)
        throw APIError.photoLibraryPermissionDenied
        #endif
    }

    /// Validates available disk capacity using `volumeAvailableCapacityForImportantUsageKey`
    /// with a 256 MiB safety margin before staging temporary files.
    public func ensureSufficientDiskSpace(forBytes sizeBytes: Int64) throws {
        let requiredBytes = max(0, sizeBytes) + Self.diskSpaceSafetyMarginBytes
        let checkURL = stageDirectoryURL.deletingLastPathComponent()
        if let values = try? checkURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let available = values.volumeAvailableCapacityForImportantUsage,
           available > 0 {
            if available < requiredBytes {
                throw APIError.insufficientLocalDiskSpace(
                    requiredBytes: requiredBytes,
                    availableBytes: available
                )
            }
        }
    }

    #if canImport(Photos)
    private func tryZeroCopyVideoPassthrough(
        asset: PHAsset,
        stableSize: Int64
    ) async throws -> StagedMediaFile? {
        let options = PHVideoRequestOptions()
        options.version = .original
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true

        final class RequestIdBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value: PHImageRequestID = PHInvalidImageRequestID
            private var cancelled = false

            var isCancelled: Bool {
                lock.withLock { cancelled }
            }

            func bind(_ id: PHImageRequestID) {
                let shouldCancelImmediately: Bool = lock.withLock {
                    value = id
                    return cancelled
                }
                if shouldCancelImmediately && id != PHInvalidImageRequestID {
                    PHImageManager.default().cancelImageRequest(id)
                }
            }

            func cancel() {
                let reqId: PHImageRequestID = lock.withLock {
                    cancelled = true
                    return value
                }
                if reqId != PHInvalidImageRequestID {
                    PHImageManager.default().cancelImageRequest(reqId)
                }
            }
        }

        let requestIdBox = RequestIdBox()
        let urlResult: URL? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let latch = OnceContinuationLatch()
                if requestIdBox.isCancelled {
                    if latch.tryClaim() {
                        continuation.resume(returning: nil)
                    }
                    return
                }
                let reqId = PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { avAsset, _, _ in
                    guard latch.tryClaim() else { return }
                    if let urlAsset = avAsset as? AVURLAsset {
                        continuation.resume(returning: urlAsset.url)
                    } else {
                        continuation.resume(returning: nil)
                    }
                }
                requestIdBox.bind(reqId)
            }
        } onCancel: {
            requestIdBox.cancel()
        }

        if Task.isCancelled {
            throw APIError.cancelled
        }
        guard let url = urlResult,
              url.isFileURL,
              FileManager.default.isReadableFile(atPath: url.path) else {
            return nil
        }

        let actualSize = Self.fileSizeBytes(at: url)
        guard actualSize > 0 else { return nil }
        // Require strict byte-size agreement when PhotoKit reported a positive stableSize.
        if stableSize > 0 && actualSize != stableSize {
            return nil
        }
        return StagedMediaFile(fileURL: url, actualSizeBytes: actualSize, isTemporary: false)
    }

    private func writeResourceData(
        resource: PHAssetResource,
        to destinationURL: URL,
        options: PHAssetResourceRequestOptions
    ) async throws {
        if Task.isCancelled {
            throw APIError.cancelled
        }

        let fm = FileManager.default
        if fm.fileExists(atPath: destinationURL.path) {
            try? fm.removeItem(at: destinationURL)
        }
        guard fm.createFile(atPath: destinationURL.path, contents: nil) else {
            throw APIError.fileReadFailed("无法创建本地临时导出文件")
        }
        let handle = try FileHandle(forWritingTo: destinationURL)

        final class ResourceDataRequestBox: @unchecked Sendable {
            private let lock = NSLock()
            private var requestId: PHAssetResourceDataRequestID = PHInvalidAssetResourceDataRequestID
            private var cancelled = false
            private var finished = false
            private var didCompleteFromPhotoKit = false
            private var writeError: (any Error)?
            private var fileHandle: FileHandle?
            private var continuation: CheckedContinuation<Void, any Error>?

            init(fileHandle: FileHandle) {
                self.fileHandle = fileHandle
            }

            func start(
                continuation: CheckedContinuation<Void, any Error>,
                launch: () -> PHAssetResourceDataRequestID
            ) {
                let alreadyCancelled: Bool = lock.withLock {
                    if cancelled || finished {
                        closeHandleLocked(synchronize: false)
                        return true
                    }
                    self.continuation = continuation
                    return false
                }
                if alreadyCancelled {
                    continuation.resume(throwing: APIError.cancelled)
                    return
                }

                let reqId = launch()
                let cancelNow: Bool = lock.withLock {
                    requestId = reqId
                    return (cancelled || writeError != nil) && !didCompleteFromPhotoKit
                }
                if cancelNow && reqId != PHInvalidAssetResourceDataRequestID {
                    PHAssetResourceManager.default().cancelDataRequest(reqId)
                }
            }

            func appendData(_ data: Data) {
                guard !data.isEmpty else { return }
                let failedReqId: PHAssetResourceDataRequestID? = lock.withLock {
                    guard !cancelled, !finished, writeError == nil, let fh = fileHandle else {
                        return nil
                    }
                    do {
                        try autoreleasepool {
                            try fh.write(contentsOf: data)
                        }
                        return nil
                    } catch {
                        writeError = error
                        closeHandleLocked(synchronize: false)
                        return requestId != PHInvalidAssetResourceDataRequestID ? requestId : nil
                    }
                }
                if let failedReqId {
                    PHAssetResourceManager.default().cancelDataRequest(failedReqId)
                }
            }

            func complete(error: (any Error)?) {
                let result: (CheckedContinuation<Void, any Error>?, Result<Void, any Error>) = lock.withLock {
                    didCompleteFromPhotoKit = true
                    guard !finished else { return (nil, .success(())) }
                    finished = true
                    let pendingError = writeError
                    let didCancel = cancelled
                    let cont = continuation
                    continuation = nil
                    let shouldSync = !didCancel && pendingError == nil && error == nil
                    closeHandleLocked(synchronize: shouldSync)
                    if didCancel {
                        return (cont, .failure(APIError.cancelled))
                    }
                    if let pendingError {
                        return (cont, .failure(pendingError))
                    }
                    if let error {
                        return (cont, .failure(error))
                    }
                    return (cont, .success(()))
                }
                guard let cont = result.0 else { return }
                switch result.1 {
                case .success:
                    cont.resume(returning: ())
                case .failure(let err):
                    cont.resume(throwing: err)
                }
            }

            func cancel() {
                let action: (PHAssetResourceDataRequestID, CheckedContinuation<Void, any Error>?) = lock.withLock {
                    cancelled = true
                    closeHandleLocked(synchronize: false)
                    let reqId = requestId
                    if !finished, let cont = continuation {
                        finished = true
                        continuation = nil
                        return (reqId, cont)
                    }
                    return (reqId, nil)
                }
                if action.0 != PHInvalidAssetResourceDataRequestID {
                    PHAssetResourceManager.default().cancelDataRequest(action.0)
                }
                action.1?.resume(throwing: APIError.cancelled)
            }

            private func closeHandleLocked(synchronize: Bool) {
                guard let fh = fileHandle else { return }
                if synchronize {
                    try? fh.synchronize()
                }
                try? fh.close()
                fileHandle = nil
            }
        }

        let box = ResourceDataRequestBox(fileHandle: handle)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                box.start(continuation: continuation) {
                    PHAssetResourceManager.default().requestData(
                        for: resource,
                        options: options,
                        dataReceivedHandler: { chunk in
                            box.appendData(chunk)
                        },
                        completionHandler: { error in
                            box.complete(error: error)
                        }
                    )
                }
            }
        } onCancel: {
            box.cancel()
        }
    }

    private static func resolveStageExtension(for resource: PHAssetResource, isVideo: Bool) -> String {
        let filename = resource.originalFilename
        if let dot = filename.lastIndex(of: ".") {
            let ext = String(filename[filename.index(after: dot)...]).lowercased()
            if !ext.isEmpty && ext.count <= 6 {
                return ext
            }
        }
        if let utType = UTType(resource.uniformTypeIdentifier),
           let preferred = utType.preferredFilenameExtension,
           !preferred.isEmpty {
            return preferred.lowercased()
        }
        return isVideo ? "mp4" : "jpg"
    }
    #endif

    private static func fileSizeBytes(at url: URL) -> Int64 {
        if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
           let fileSize = values.fileSize,
           fileSize > 0 {
            return Int64(fileSize)
        }
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let sizeNumber = attrs[.size] as? NSNumber {
            return sizeNumber.int64Value
        }
        return 0
    }

    // MARK: - PhotoAssetCleaning (D3-A)

    public func inspectLocalAsset(identifier: String) async -> LocalAssetInspection {
        #if canImport(Photos)
        guard !identifier.isEmpty else { return .missing }
        return await Task.detached(priority: .utility) {
            guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil).firstObject else {
                return .missing
            }
            let resource = Self.resolveOriginalResource(for: asset)
            let stableSize = Self.resolveStableAssetSize(asset: asset, resource: resource)
            return .present(stableSize: stableSize)
        }.value
        #else
        _ = identifier
        return .missing
        #endif
    }

    public func batchDeleteAssets(identifiers: [String]) async throws -> Int {
        guard !identifiers.isEmpty else { return 0 }
        #if canImport(Photos)
        guard authorizationStatus().isReadable else {
            throw APIError.photoLibraryPermissionDenied
        }
        let targetIds = identifiers
        let preCount = PHAsset.fetchAssets(withLocalIdentifiers: targetIds, options: nil).count
        guard preCount > 0 else { return 0 }

        do {
            try await PHPhotoLibrary.shared().performChanges {
                let toDelete = PHAsset.fetchAssets(withLocalIdentifiers: targetIds, options: nil)
                let deleteCount = toDelete.count
                guard deleteCount > 0 else { return }
                PHAssetChangeRequest.deleteAssets(toDelete)
            }
            return preCount
        } catch {
            let nsError = error as NSError
            if nsError.domain == PHPhotosErrorDomain && nsError.code == PHPhotosError.userCancelled.rawValue {
                throw APIError.cancelled
            }
            throw error
        }
        #else
        throw APIError.photoLibraryPermissionDenied
        #endif
    }
}
