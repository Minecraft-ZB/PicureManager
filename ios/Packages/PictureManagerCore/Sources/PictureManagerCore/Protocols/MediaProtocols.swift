import Foundation

/// Cross-platform mirror of PhotoKit `PHAuthorizationStatus` (keeps `Protocols/` free of UIKit/Photos UI coupling).
public enum PhotoLibraryAuthState: String, Sendable, Codable, Hashable {
    case notDetermined
    case authorized
    case limited
    case denied
    case restricted

    /// Both `.authorized` and `.limited` are readable on iOS 16+.
    public var isReadable: Bool {
        self == .authorized || self == .limited
    }
}

/// Local PhotoKit album scanner & whitelist query engine.
/// Must unconditionally exclude `QuBaoBaoSend` and `.QuBaoBaoHidden`, deduplicate across albums
/// by `PHAsset.localIdentifier`, and extract only still-photo resources for Live Photos.
public protocol PhotoLibraryScannerProtocol: Sendable {
    func authorizationStatus() -> PhotoLibraryAuthState
    func requestReadWriteAuthorization() async -> PhotoLibraryAuthState
    func scanLocalFolders() async throws -> [LocalFolderSummary]
    func queryWhitelistedEntries(
        whitelistFolders: Set<String>,
        allowImages: Bool,
        allowGif: Bool,
        allowVideo: Bool,
        allowedImageExts: Set<String>,
        allowedVideoExts: Set<String>
    ) async throws -> [LocalMediaEntry]
    func discoverWritableDownloadAlbums(
        lastUsedAlbum: String,
        customAlbums: [String]
    ) async -> [LocalDownloadTarget]
}

/// Lossless original media downloader supporting PhotoKit custom albums and automatic Files-app
/// fallback (`Documents/Downloads/<album>/`) for PhotoKit-rejected `.mkv` / `.webm` containers.
public protocol MediaDownloaderProtocol: Sendable {
    func discoverTargets() async -> [LocalDownloadTarget]
    func downloadOriginal(
        item: PictureItem,
        to target: LocalDownloadTarget,
        serverUrl: String,
        token: String,
        onProgress: (@Sendable (Int64, Int64, Bool) -> Void)?
    ) async -> DownloadOneResult
    func downloadBatch(
        items: [PictureItem],
        to target: LocalDownloadTarget,
        serverUrl: String,
        token: String,
        onProgress: (@Sendable (DownloadProgressUpdate) -> Void)?
    ) async -> [DownloadOneResult]
}

/// Whitelist-driven lossless local album synchronization engine.
public protocol LocalSyncEngineProtocol: Sendable {
    func currentProgress() async -> SyncProgress
    func cachedFolders() async -> [LocalFolderSummary]?
    func refreshFolders() async throws -> [LocalFolderSummary]
    func startSync(ignoreWifiGuard: Bool) async
    func cancelSync() async
    func progressStream() async -> AsyncStream<SyncProgress>
}

/// Post-tagging cloud verification & single-prompt PhotoKit batch cleanup engine (D3-A).
public protocol AutoCleanEngineProtocol: Sendable {
    func checkEligibleNow(backfillSyncedWhitelist: Bool) async -> AutoCleanupOutcome
    func lastOutcome() async -> AutoCleanupOutcome?
    func executeBatchDeleteForReadyAssets(
        assetIdentifiers: [String],
        shas: [String]
    ) async throws -> AutoCleanupOutcome
    func pendingReceiptCount() async -> Int
    func hiddenMediaStats() async -> HiddenMediaStats
    func scheduleDelayedPoll(delaySeconds: TimeInterval, backfillSyncedWhitelist: Bool) async
    func cancelScheduledPoll() async
}

public extension AutoCleanEngineProtocol {
    func scheduleDelayedPoll(delaySeconds: TimeInterval, backfillSyncedWhitelist: Bool) async {
        _ = (delaySeconds, backfillSyncedWhitelist)
    }

    func cancelScheduledPoll() async {}
}
