import Foundation
import Photos
import PictureManagerCore
import UIKit
import UniformTypeIdentifiers

/// Three-channel WeChat / system sharing options (Decision D4-A).
public enum WeChatSendChannel: String, Sendable, CaseIterable, Identifiable {
    case saveAlbumOriginal = "save_album"
    case quickForward = "quick_forward"
    case originalFileForward = "original_file"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .saveAlbumOriginal:
            return "⚡ 存相册发真原图"
        case .quickForward:
            return "📤 快捷转发"
        case .originalFileForward:
            return "📎 以原文件转发"
        }
    }

    public var subtitle: String {
        switch self {
        case .saveAlbumOriginal:
            return "无损存入 QuBaoBaoSend 相册（单图同步复制剪贴板），微信点 +→相册 勾原图发"
        case .quickForward:
            return "下载 1–9 张原图/视频，直接拉起系统分享转发至微信 / 企微 / 隔空投送"
        case .originalFileForward:
            return "保留原始文件名以无损文档文件形式拉起系统分享，避免图片被压缩"
        }
    }
}

/// Outcome returned by any of the three `WeChatShareBridge` send channels.
public struct WeChatSendResult: Sendable, Equatable {
    public let ok: Bool
    public let channel: WeChatSendChannel
    public let succeededCount: Int
    public let failedCount: Int
    public let copiedToPasteboard: Bool
    public let tempAlbumCount: Int
    public let message: String
    public let error: String

    public init(
        ok: Bool,
        channel: WeChatSendChannel,
        succeededCount: Int = 0,
        failedCount: Int = 0,
        copiedToPasteboard: Bool = false,
        tempAlbumCount: Int = 0,
        message: String = "",
        error: String = ""
    ) {
        self.ok = ok
        self.channel = channel
        self.succeededCount = succeededCount
        self.failedCount = failedCount
        self.copiedToPasteboard = copiedToPasteboard
        self.tempAlbumCount = tempAlbumCount
        self.message = message
        self.error = error
    }
}

/// Outcome of one-tap batch cleanup for the `QuBaoBaoSend` temporary Photos album (D4-A).
public struct TempAlbumCleanupResult: Sendable, Equatable {
    public let ok: Bool
    public let deletedCount: Int
    public let remainingCount: Int
    public let message: String

    public init(ok: Bool, deletedCount: Int, remainingCount: Int, message: String) {
        self.ok = ok
        self.deletedCount = deletedCount
        self.remainingCount = remainingCount
        self.message = message
    }
}

/// Thread-safe value box for capturing PhotoKit placeholders across `@Sendable` change blocks.
private final class ShareBridgeLockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ initial: Value) {
        self.value = initial
    }

    func set(_ newValue: Value) {
        lock.lock()
        value = newValue
        lock.unlock()
    }

    func get() -> Value {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

/// Presents a file URL with explicit generic document UTI (`public.data`) so share targets
/// forward the file byte-for-byte with its original filename instead of recompressing it.
private final class OriginalDocumentActivityItemSource: NSObject, UIActivityItemSource {
    private let fileURL: URL
    private let displayName: String

    init(fileURL: URL, displayName: String) {
        self.fileURL = fileURL
        self.displayName = displayName
    }

    func activityViewControllerPlaceholderItem(_ activityViewController: UIActivityViewController) -> Any {
        fileURL
    }

    func activityViewController(
        _ activityViewController: UIActivityViewController,
        itemForActivityType activityType: UIActivity.ActivityType?
    ) -> Any? {
        fileURL
    }

    func activityViewController(
        _ activityViewController: UIActivityViewController,
        subjectForActivityType activityType: UIActivity.ActivityType?
    ) -> String {
        displayName
    }

    func activityViewController(
        _ activityViewController: UIActivityViewController,
        dataTypeIdentifierForActivityType activityType: UIActivity.ActivityType?
    ) -> String {
        UTType.data.identifier
    }
}

/// Unified iOS WeChat / System 3-Channel Share Bridge (Decision D4-A):
/// - Channel A (`saveAlbumOriginal`): Losslessly saves 1–9 originals into the `QuBaoBaoSend` Photos album,
///   tracks identifiers in `TempSendLedgerStore`, and copies a single non-video image losslessly to `UIPasteboard`.
/// - Channel B (`quickForward`): Downloads 1–9 originals and presents `UIActivityViewController`.
/// - Channel C (`originalFileForward`): Preserves exact original filenames and shares as lossless document files.
/// - All channels silently report `POST /api/items/record-send` using `ItemRefById`.
/// - Provides one-tap single-prompt batch cleanup for `QuBaoBaoSend` via `cleanupTempSendAlbum()`.
@MainActor
public final class WeChatShareBridge {
    public static let maxBatchCount = 9
    private static let maxPasteboardImageBytes = 40 * 1024 * 1024 // 40 MiB safety guard

    private let apiClient: any APIClientProtocol
    private let preferences: any PreferencesStoreProtocol
    private let tempSendLedger: any TempSendLedgerProtocol
    private let remoteImageLoader: RemoteImageLoader
    private let shareStagingRoot: URL

    public init(
        apiClient: any APIClientProtocol,
        preferences: any PreferencesStoreProtocol,
        tempSendLedger: any TempSendLedgerProtocol,
        remoteImageLoader: RemoteImageLoader
    ) {
        self.apiClient = apiClient
        self.preferences = preferences
        self.tempSendLedger = tempSendLedger
        self.remoteImageLoader = remoteImageLoader
        self.shareStagingRoot = StoragePaths.defaultCachesDirectory()
            .appendingPathComponent("share_bridge", isDirectory: true)
    }

    // MARK: - Direct Lossless Clipboard Copy (Zero Photos Writes)

    /// Downloads a single non-video image and copies its original bytes losslessly to `UIPasteboard`
    /// without writing into iOS Photos or requesting photo library permissions.
    public func copyImageToPasteboard(
        _ item: PictureItem,
        recordSendStats: Bool = true
    ) async -> WeChatSendResult {
        guard !item.isVideo else {
            return WeChatSendResult(
                ok: false,
                channel: .saveAlbumOriginal,
                failedCount: 1,
                copiedToPasteboard: false,
                error: "视频不支持直接复制到剪贴板，请使用存相册或原文件转发"
            )
        }

        do {
            let fileURL = try await remoteImageLoader.loadOriginalFile(item: item)
            let size = Self.fileSize(at: fileURL)
            if size > Int64(Self.maxPasteboardImageBytes) {
                return WeChatSendResult(
                    ok: false,
                    channel: .saveAlbumOriginal,
                    failedCount: 1,
                    copiedToPasteboard: false,
                    error: "原图体积超过 40MB，不支持剪贴板直贴，请改用存相册或原文件转发"
                )
            }

            let copied = Self.copyLosslessImageToPasteboard(
                fileURL: fileURL,
                ext: item.ext,
                mime: item.mime
            )
            guard copied else {
                return WeChatSendResult(
                    ok: false,
                    channel: .saveAlbumOriginal,
                    failedCount: 1,
                    copiedToPasteboard: false,
                    error: "复制原图到剪贴板失败，请重试"
                )
            }

            if recordSendStats {
                recordItemsSentSilently([item])
            }
            let tempCount = await tempSendCount()
            return WeChatSendResult(
                ok: true,
                channel: .saveAlbumOriginal,
                succeededCount: 1,
                failedCount: 0,
                copiedToPasteboard: true,
                tempAlbumCount: tempCount,
                message: "✅ 已无损复制原图到剪贴板，切回微信可直接粘贴发送"
            )
        } catch {
            return WeChatSendResult(
                ok: false,
                channel: .saveAlbumOriginal,
                failedCount: 1,
                copiedToPasteboard: false,
                error: "原图下载失败，无法复制到剪贴板：\(error.localizedDescription)"
            )
        }
    }

    /// Removes stale `Caches/share_bridge/` temporary folders older than 30 minutes (safe to call on app startup).
    public func cleanupStaleShareStaging() {
        let root = shareStagingRoot
        Task.detached(priority: .utility) {
            Self.removeStaleStagingFolders(in: root, excluding: nil)
        }
    }

    // MARK: - Unified Dispatch

    public func send(
        items: [PictureItem],
        via channel: WeChatSendChannel,
        onProgress: (@MainActor (Int, Int) -> Void)? = nil
    ) async -> WeChatSendResult {
        switch channel {
        case .saveAlbumOriginal:
            return await sendViaSaveAlbumOriginal(items: items, onProgress: onProgress)
        case .quickForward:
            return await sendViaQuickForward(items: items, onProgress: onProgress)
        case .originalFileForward:
            return await sendViaOriginalFile(items: items, onProgress: onProgress)
        }
    }

    // MARK: - Channel A: ⚡ 存相册发真原图

    public func sendViaSaveAlbumOriginal(
        items: [PictureItem],
        onProgress: (@MainActor (Int, Int) -> Void)? = nil
    ) async -> WeChatSendResult {
        let batch = Array(items.prefix(Self.maxBatchCount))
        guard !batch.isEmpty else {
            return WeChatSendResult(ok: false, channel: .saveAlbumOriginal, error: "未选择任何素材")
        }

        let authStatus = await ensurePhotoReadWritePermission()
        guard authStatus == .authorized || authStatus == .limited else {
            return WeChatSendResult(
                ok: false,
                channel: .saveAlbumOriginal,
                error: "未授予系统相册写入权限，请在系统设置开启照片访问"
            )
        }

        let (downloaded, failedCount) = await downloadOriginals(batch: batch, onProgress: onProgress)
        guard !downloaded.isEmpty else {
            return WeChatSendResult(
                ok: false,
                channel: .saveAlbumOriginal,
                failedCount: failedCount,
                error: "原图下载失败，请检查网络连接"
            )
        }

        do {
            let albumId = try await findOrCreateTempSendAlbumIdentifier()
            let now = Date()
            let total = downloaded.count

            var ledgerEntries: [TempSendEntry] = []
            var savedItems: [PictureItem] = []
            var copiedToPasteboard = false
            var saveFailures = failedCount

            var supportedSpecs: [BatchAssetWriteSpec] = []
            supportedSpecs.reserveCapacity(downloaded.count)

            for (index, pair) in downloaded.enumerated() {
                let item = pair.item
                if MediaDownloader.isPhotoKitUnsupportedContainer(ext: item.ext, mimeType: item.mime) {
                    saveFailures += 1
                    continue
                }
                let safeFilename = Self.buildTempSendFilename(for: item, index: index)
                let creationDate = now.addingTimeInterval(Double(total - index))
                supportedSpecs.append(
                    BatchAssetWriteSpec(
                        index: index,
                        fileURL: pair.fileURL,
                        isVideo: item.isVideo,
                        originalFilename: safeFilename,
                        creationDate: creationDate
                    )
                )
            }

            var createdIdsByIndex: [Int: String] = [:]
            if !supportedSpecs.isEmpty {
                do {
                    createdIdsByIndex = try await Self.saveLosslessAssetsBatchOffMainActor(
                        specs: supportedSpecs,
                        albumIdentifier: albumId
                    )
                } catch {
                    let nsError = error as NSError
                    let userCancelled = nsError.domain == PHPhotosErrorDomain
                        && nsError.code == PHPhotosError.userCancelled.rawValue
                    if supportedSpecs.count > 1 && !userCancelled {
                        // Graceful per-item fallback if one corrupted asset aborted the batch transaction.
                        for spec in supportedSpecs {
                            do {
                                let assetId = try await saveLosslessAsset(
                                    fileURL: spec.fileURL,
                                    isVideo: spec.isVideo,
                                    originalFilename: spec.originalFilename,
                                    creationDate: spec.creationDate,
                                    albumIdentifier: albumId
                                )
                                createdIdsByIndex[spec.index] = assetId
                            } catch {
                                saveFailures += 1
                            }
                        }
                    } else {
                        saveFailures += supportedSpecs.count
                    }
                }
            }

            for spec in supportedSpecs {
                guard let assetId = createdIdsByIndex[spec.index] else { continue }
                let pair = downloaded[spec.index]
                let item = pair.item
                let fileSize = Self.fileSize(at: pair.fileURL)
                if !assetId.isEmpty {
                    ledgerEntries.append(
                        TempSendEntry(
                            assetIdentifier: assetId,
                            filename: spec.originalFilename,
                            isVideo: item.isVideo,
                            sizeBytes: fileSize > 0 ? fileSize : item.sizeBytes
                        )
                    )
                }
                savedItems.append(item)

                // Single non-video image: also copy losslessly to UIPasteboard for instant paste in WeChat.
                if batch.count == 1 && !item.isVideo {
                    copiedToPasteboard = Self.copyLosslessImageToPasteboard(
                        fileURL: pair.fileURL,
                        ext: item.ext,
                        mime: item.mime
                    )
                }
            }

            if !ledgerEntries.isEmpty {
                await tempSendLedger.addEntries(ledgerEntries)
            }

            let tempCount = await tempSendCount()
            guard !savedItems.isEmpty else {
                return WeChatSendResult(
                    ok: false,
                    channel: .saveAlbumOriginal,
                    failedCount: saveFailures,
                    tempAlbumCount: tempCount,
                    error: "写入系统相册失败（视频若为 MKV/WebM 请改用原文件转发）"
                )
            }

            recordItemsSentSilently(savedItems)

            let pasteHint = copiedToPasteboard ? "并已无损复制到剪贴板，切回微信可直接粘贴或相册勾原图发" : "请切回微信点 + → 相册 勾选原图发送"
            let message = savedItems.count == 1
                ? "✅ 已存入「\(MediaFormatSets.tempSendAlbumName)」相册，\(pasteHint)"
                : "✅ 已存入 \(savedItems.count) 项至「\(MediaFormatSets.tempSendAlbumName)」相册，\(pasteHint)"

            return WeChatSendResult(
                ok: true,
                channel: .saveAlbumOriginal,
                succeededCount: savedItems.count,
                failedCount: saveFailures,
                copiedToPasteboard: copiedToPasteboard,
                tempAlbumCount: tempCount,
                message: message
            )
        } catch {
            return WeChatSendResult(
                ok: false,
                channel: .saveAlbumOriginal,
                failedCount: batch.count,
                error: "写入临时发图相册失败：\(error.localizedDescription)"
            )
        }
    }

    // MARK: - Channel B: 📤 快捷转发 (UIActivityViewController)

    public func sendViaQuickForward(
        items: [PictureItem],
        onProgress: (@MainActor (Int, Int) -> Void)? = nil
    ) async -> WeChatSendResult {
        let batch = Array(items.prefix(Self.maxBatchCount))
        guard !batch.isEmpty else {
            return WeChatSendResult(ok: false, channel: .quickForward, error: "未选择任何素材")
        }

        let (downloaded, failedCount) = await downloadOriginals(batch: batch, onProgress: onProgress)
        guard !downloaded.isEmpty else {
            return WeChatSendResult(
                ok: false,
                channel: .quickForward,
                failedCount: failedCount,
                error: "下载待转发素材失败，请检查网络连接"
            )
        }

        let stagedURLs = stageFilesForSharing(pairs: downloaded, preserveOriginalName: false)
        guard !stagedURLs.isEmpty else {
            return WeChatSendResult(
                ok: false,
                channel: .quickForward,
                failedCount: batch.count,
                error: "准备分享临时文件失败"
            )
        }

        let sentItems = downloaded.map(\.item)
        let presented = presentActivityController(activityItems: stagedURLs) { [weak self] completed in
            if completed {
                self?.recordItemsSentSilently(sentItems)
            }
        }
        guard presented else {
            return WeChatSendResult(
                ok: false,
                channel: .quickForward,
                failedCount: failedCount,
                error: "无法拉起系统分享面板"
            )
        }

        return WeChatSendResult(
            ok: true,
            channel: .quickForward,
            succeededCount: sentItems.count,
            failedCount: failedCount,
            message: "已拉起系统转发（\(sentItems.count) 项）"
        )
    }

    // MARK: - Channel C: 📎 以原文件转发 (Exact Original Filename Document Forward)

    public func sendViaOriginalFile(
        items: [PictureItem],
        onProgress: (@MainActor (Int, Int) -> Void)? = nil
    ) async -> WeChatSendResult {
        let batch = Array(items.prefix(Self.maxBatchCount))
        guard !batch.isEmpty else {
            return WeChatSendResult(ok: false, channel: .originalFileForward, error: "未选择任何素材")
        }

        let (downloaded, failedCount) = await downloadOriginals(batch: batch, onProgress: onProgress)
        guard !downloaded.isEmpty else {
            return WeChatSendResult(
                ok: false,
                channel: .originalFileForward,
                failedCount: failedCount,
                error: "下载原文件失败，请检查网络连接"
            )
        }

        let stagedURLs = stageFilesForSharing(pairs: downloaded, preserveOriginalName: true)
        guard !stagedURLs.isEmpty else {
            return WeChatSendResult(
                ok: false,
                channel: .originalFileForward,
                failedCount: batch.count,
                error: "准备原文件分享失败"
            )
        }

        let sources: [Any] = stagedURLs.map { url in
            OriginalDocumentActivityItemSource(
                fileURL: url,
                displayName: url.lastPathComponent
            )
        }

        let sentItems = downloaded.map(\.item)
        let presented = presentActivityController(activityItems: sources) { [weak self] completed in
            if completed {
                self?.recordItemsSentSilently(sentItems)
            }
        }
        guard presented else {
            return WeChatSendResult(
                ok: false,
                channel: .originalFileForward,
                failedCount: failedCount,
                error: "无法拉起系统文件分享面板"
            )
        }

        return WeChatSendResult(
            ok: true,
            channel: .originalFileForward,
            succeededCount: sentItems.count,
            failedCount: failedCount,
            message: "已准备原文件转发（\(sentItems.count) 项）"
        )
    }

    // MARK: - One-Tap QuBaoBaoSend Album Cleanup (D4-A)

    public func tempSendCount() async -> Int {
        let ledgerCount = await tempSendLedger.count()
        if ledgerCount > 0 {
            return ledgerCount
        }
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited else {
            return 0
        }
        return collectAlbumAssetIdentifiers().count
    }

    /// Reads tracked `localIdentifier`s from `TempSendLedgerStore` (plus any remaining assets inside
    /// `QuBaoBaoSend`), performs ONE single system-confirmed `PHAssetChangeRequest.deleteAssets`,
    /// and clears the ledger on confirmation.
    public func cleanupTempSendAlbum() async -> TempAlbumCleanupResult {
        let authStatus = await ensurePhotoReadWritePermission()
        guard authStatus == .authorized || authStatus == .limited else {
            return TempAlbumCleanupResult(
                ok: false,
                deletedCount: 0,
                remainingCount: await tempSendLedger.count(),
                message: "未授予相册访问权限，无法清理临时发图相册"
            )
        }

        let ledgerIds = await tempSendLedger.allEntries().map(\.assetIdentifier)
        let albumIds = collectAlbumAssetIdentifiers()
        let combinedIds = Array(Set(ledgerIds + albumIds))

        guard !combinedIds.isEmpty else {
            await tempSendLedger.clearAll()
            return TempAlbumCleanupResult(
                ok: true,
                deletedCount: 0,
                remainingCount: 0,
                message: "临时发图相册已为空，无需清理"
            )
        }

        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: combinedIds, options: nil)
        let deleteCount = fetched.count
        guard fetched.firstObject != nil else {
            await tempSendLedger.clearAll()
            return TempAlbumCleanupResult(
                ok: true,
                deletedCount: 0,
                remainingCount: 0,
                message: "已清理陈旧发图记录，临时相册已为空"
            )
        }

        var existingIds: [String] = []
        existingIds.reserveCapacity(deleteCount)
        fetched.enumerateObjects { asset, _, _ in
            existingIds.append(asset.localIdentifier)
        }

        do {
            try await Self.deletePhotoAssets(identifiers: existingIds)
            await tempSendLedger.removeEntries(assetIdentifiers: combinedIds)
            let remaining = await tempSendCount()
            return TempAlbumCleanupResult(
                ok: true,
                deletedCount: deleteCount,
                remainingCount: remaining,
                message: "✅ 已清空临时发图相册（\(deleteCount) 项）"
            )
        } catch {
            let remaining = await tempSendCount()
            return TempAlbumCleanupResult(
                ok: false,
                deletedCount: 0,
                remainingCount: remaining,
                message: "已取消或清理失败：\(error.localizedDescription)"
            )
        }
    }

    // MARK: - Reusable System Share Sheet Presentation

    /// Presents `UIActivityViewController` from the active key window's top-most `UIViewController`.
    /// Safe on both iPhone and iPad (sets popover source rect to avoid iPad crash).
    @discardableResult
    public func presentActivityController(
        activityItems: [Any],
        completion: (@MainActor (Bool) -> Void)? = nil
    ) -> Bool {
        guard !activityItems.isEmpty, let presenter = Self.topMostViewController() else {
            return false
        }

        let activityVC = UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
        activityVC.completionWithItemsHandler = { _, completed, _, _ in
            Task { @MainActor in
                completion?(completed)
            }
        }

        if let popover = activityVC.popoverPresentationController {
            popover.sourceView = presenter.view
            popover.sourceRect = CGRect(
                x: presenter.view.bounds.midX,
                y: presenter.view.bounds.maxY - 64,
                width: 1,
                height: 1
            )
            popover.permittedArrowDirections = [.down, .up]
        }

        presenter.present(activityVC, animated: true)
        return true
    }

    // MARK: - Private Helpers

    private func downloadOriginals(
        batch: [PictureItem],
        onProgress: (@MainActor (Int, Int) -> Void)?
    ) async -> (downloaded: [(item: PictureItem, fileURL: URL)], failedCount: Int) {
        var results: [(item: PictureItem, fileURL: URL)] = []
        var failedCount = 0
        let total = batch.count

        for (index, item) in batch.enumerated() {
            onProgress?(index + 1, total)
            do {
                let url = try await remoteImageLoader.loadOriginalFile(item: item)
                results.append((item: item, fileURL: url))
            } catch {
                failedCount += 1
            }
        }
        return (results, failedCount)
    }

    private func stageFilesForSharing(
        pairs: [(item: PictureItem, fileURL: URL)],
        preserveOriginalName: Bool
    ) -> [URL] {
        let fm = FileManager.default
        let sessionDir = shareStagingRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try fm.createDirectory(at: sessionDir, withIntermediateDirectories: true, attributes: nil)
        } catch {
            return pairs.map(\.fileURL)
        }

        cleanupStaleStagingFolders(excluding: sessionDir.lastPathComponent)

        var usedNames = Set<String>()
        var output: [URL] = []

        for (idx, pair) in pairs.enumerated() {
            let filename = preserveOriginalName
                ? Self.buildOriginalExportFilename(for: pair.item, index: idx, usedNames: &usedNames)
                : Self.buildTempSendFilename(for: pair.item, index: idx)
            let destURL = sessionDir.appendingPathComponent(filename, isDirectory: false)
            do {
                if fm.fileExists(atPath: destURL.path) {
                    try fm.removeItem(at: destURL)
                }
                try fm.copyItem(at: pair.fileURL, to: destURL)
                output.append(destURL)
            } catch {
                output.append(pair.fileURL)
            }
        }
        return output
    }

    private func cleanupStaleStagingFolders(excluding activeName: String) {
        Self.removeStaleStagingFolders(in: shareStagingRoot, excluding: activeName)
    }

    private nonisolated static func removeStaleStagingFolders(in root: URL, excluding activeName: String?) {
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.creationDateKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        let cutoff = Date().addingTimeInterval(-1800) // 30 minutes
        for folder in children {
            if let activeName, folder.lastPathComponent == activeName {
                continue
            }
            let values = try? folder.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
            let timestamp = values?.contentModificationDate ?? values?.creationDate ?? .distantPast
            if timestamp < cutoff {
                try? fm.removeItem(at: folder)
            }
        }
    }

    private func recordItemsSentSilently(_ items: [PictureItem]) {
        let refs = items
            .filter { !$0.id.isEmpty }
            .map { ItemRefById(item: $0) }
        guard !refs.isEmpty else { return }

        let client = apiClient
        let prefs = preferences
        Task.detached(priority: .utility) {
            let serverUrl = await prefs.getServerUrl()
            let token = await prefs.getAPIToken()
            guard !serverUrl.isEmpty, !token.isEmpty else { return }
            await client.recordItemsSent(serverUrl: serverUrl, token: token, items: refs)
        }
    }

    private func ensurePhotoReadWritePermission() async -> PHAuthorizationStatus {
        let current = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if current == .notDetermined {
            return await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        return current
    }

    private func findOrCreateTempSendAlbumIdentifier() async throws -> String {
        if let existing = findTempSendAlbumIdentifier() {
            return existing
        }

        let title = MediaFormatSets.tempSendAlbumName
        let id = try await Self.createTempSendAlbum(title: title)
        if !id.isEmpty {
            return id
        }
        if let found = findTempSendAlbumIdentifier() {
            return found
        }
        throw APIError.fileReadFailed("无法创建 \(title) 临时相册")
    }

    private func findTempSendAlbumIdentifier() -> String? {
        let albums = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
        var matched: String?
        albums.enumerateObjects { collection, _, stop in
            guard collection.canPerform(.addContent) else { return }
            let title = (collection.localizedTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if title.caseInsensitiveCompare(MediaFormatSets.tempSendAlbumName) == .orderedSame {
                matched = collection.localIdentifier
                stop.pointee = true
            }
        }
        return matched
    }

    private func collectAlbumAssetIdentifiers() -> [String] {
        guard let albumId = findTempSendAlbumIdentifier(),
              let collection = PHAssetCollection.fetchAssetCollections(
                  withLocalIdentifiers: [albumId],
                  options: nil
              ).firstObject else {
            return []
        }
        let assets = PHAsset.fetchAssets(in: collection, options: nil)
        var ids: [String] = []
        ids.reserveCapacity(assets.count)
        assets.enumerateObjects { asset, _, _ in
            ids.append(asset.localIdentifier)
        }
        return ids
    }

    private func saveLosslessAsset(
        fileURL: URL,
        isVideo: Bool,
        originalFilename: String,
        creationDate: Date,
        albumIdentifier: String
    ) async throws -> String {
        try await Self.saveLosslessAssetOffMainActor(
            fileURL: fileURL,
            isVideo: isVideo,
            originalFilename: originalFilename,
            creationDate: creationDate,
            albumIdentifier: albumIdentifier
        )
    }

    // MARK: - Non-Isolated PhotoKit Helpers (Swift 6 Safe)

    private struct BatchAssetWriteSpec: Sendable {
        let index: Int
        let fileURL: URL
        let isVideo: Bool
        let originalFilename: String
        let creationDate: Date
    }

    /// Executes `PHPhotoLibrary.performChanges` outside `@MainActor` isolation so PhotoKit's
    /// internal background change queue never trips Swift 6's MainActor executor assertion (`SIGTRAP`).
    private nonisolated static func createTempSendAlbum(title: String) async throws -> String {
        let createdIdBox = ShareBridgeLockedBox<String>("")
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title)
            createdIdBox.set(request.placeholderForCreatedAssetCollection.localIdentifier)
        }
        return createdIdBox.get()
    }

    /// Writes 1–9 assets into `QuBaoBaoSend` inside ONE single `PHPhotoLibrary.shared().performChanges`
    /// transaction and returns `[spec.index: createdAssetLocalIdentifier]`.
    private nonisolated static func saveLosslessAssetsBatchOffMainActor(
        specs: [BatchAssetWriteSpec],
        albumIdentifier: String
    ) async throws -> [Int: String] {
        let createdIdsBox = ShareBridgeLockedBox<[Int: String]>([:])

        try await PHPhotoLibrary.shared().performChanges {
            var placeholders: [PHObjectPlaceholder] = []
            placeholders.reserveCapacity(specs.count)
            var idsByIndex: [Int: String] = [:]
            idsByIndex.reserveCapacity(specs.count)

            for spec in specs {
                let options = PHAssetResourceCreationOptions()
                options.originalFilename = spec.originalFilename
                options.shouldMoveFile = false

                let creation = PHAssetCreationRequest.forAsset()
                creation.creationDate = spec.creationDate
                let resourceType: PHAssetResourceType = spec.isVideo ? .video : .photo
                creation.addResource(with: resourceType, fileURL: spec.fileURL, options: options)

                if let placeholder = creation.placeholderForCreatedAsset {
                    placeholders.append(placeholder)
                    idsByIndex[spec.index] = placeholder.localIdentifier
                }
            }

            if !placeholders.isEmpty,
               let collection = PHAssetCollection.fetchAssetCollections(
                   withLocalIdentifiers: [albumIdentifier],
                   options: nil
               ).firstObject,
               collection.canPerform(.addContent),
               let albumChange = PHAssetCollectionChangeRequest(for: collection) {
                albumChange.addAssets(placeholders as NSArray)
            }

            createdIdsBox.set(idsByIndex)
        }

        return createdIdsBox.get()
    }

    private nonisolated static func saveLosslessAssetOffMainActor(
        fileURL: URL,
        isVideo: Bool,
        originalFilename: String,
        creationDate: Date,
        albumIdentifier: String
    ) async throws -> String {
        let createdIdBox = ShareBridgeLockedBox<String>("")
        let resourceType: PHAssetResourceType = isVideo ? .video : .photo

        try await PHPhotoLibrary.shared().performChanges {
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = originalFilename
            options.shouldMoveFile = false

            let creation = PHAssetCreationRequest.forAsset()
            creation.creationDate = creationDate
            creation.addResource(with: resourceType, fileURL: fileURL, options: options)

            guard let placeholder = creation.placeholderForCreatedAsset else { return }
            createdIdBox.set(placeholder.localIdentifier)

            if let collection = PHAssetCollection.fetchAssetCollections(
                withLocalIdentifiers: [albumIdentifier],
                options: nil
            ).firstObject,
               collection.canPerform(.addContent),
               let albumChange = PHAssetCollectionChangeRequest(for: collection) {
                albumChange.addAssets([placeholder] as NSArray)
            }
        }
        return createdIdBox.get()
    }

    private nonisolated static func deletePhotoAssets(identifiers: [String]) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            let assetsToDelete = PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: nil)
            if assetsToDelete.firstObject != nil {
                PHAssetChangeRequest.deleteAssets(assetsToDelete)
            }
        }
    }

    private static func copyLosslessImageToPasteboard(fileURL: URL, ext: String, mime: String) -> Bool {
        let size = fileSize(at: fileURL)
        guard size > 0, size <= Int64(maxPasteboardImageBytes),
              let data = try? Data(contentsOf: fileURL, options: .mappedIfSafe),
              !data.isEmpty else {
            return false
        }

        let cleanExt = ext.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .lowercased()
        let utType: UTType = UTType(filenameExtension: cleanExt)
            ?? UTType(mimeType: mime)
            ?? .jpeg

        UIPasteboard.general.setItems([[utType.identifier: data]], options: [:])
        return true
    }

    private static func buildTempSendFilename(for item: PictureItem, index: Int) -> String {
        let ts = Int64(Date().timeIntervalSince1970 * 1000)
        let shortId = String(item.id.prefix(20))
        let ext = sanitizedExtension(for: item)
        return "QBB_\(ts)_\(index)_\(shortId).\(ext)"
    }

    private static func buildOriginalExportFilename(
        for item: PictureItem,
        index: Int,
        usedNames: inout Set<String>
    ) -> String {
        let ext = sanitizedExtension(for: item)
        let rawName = item.origName.trimmingCharacters(in: .whitespacesAndNewlines)
        var candidate: String
        if !rawName.isEmpty {
            let cleaned = sanitizeFileNameComponent(rawName)
            if cleaned.lowercased().hasSuffix(".\(ext)") {
                candidate = cleaned
            } else if cleaned.contains(".") {
                candidate = cleaned
            } else {
                candidate = "\(cleaned).\(ext)"
            }
        } else {
            let base = sanitizeFileNameComponent(item.displayTitle())
            let safeBase = base.isEmpty ? "QBB_\(String(item.id.prefix(12)))" : String(base.prefix(64))
            candidate = "\(safeBase).\(ext)"
        }

        if usedNames.insert(candidate.lowercased()).inserted {
            return candidate
        }
        let stem = (candidate as NSString).deletingPathExtension
        let suffixExt = (candidate as NSString).pathExtension
        let deduped = suffixExt.isEmpty ? "\(stem)_\(index + 1)" : "\(stem)_\(index + 1).\(suffixExt)"
        usedNames.insert(deduped.lowercased())
        return deduped
    }

    private static func sanitizedExtension(for item: PictureItem) -> String {
        let raw = item.ext
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .lowercased()
        if !raw.isEmpty {
            return raw
        }
        return item.isVideo ? "mp4" : "jpg"
    }

    private static func sanitizeFileNameComponent(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|\r\n\t")
        let parts = raw.components(separatedBy: invalid).filter { !$0.isEmpty }
        let joined = parts.joined(separator: "_").trimmingCharacters(in: .whitespacesAndNewlines)
        return String(joined.prefix(120))
    }

    private static func fileSize(at url: URL) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        return Int64(values?.fileSize ?? 0)
    }

    private static func topMostViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }

        let keyWindow = scenes
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
            ?? scenes.flatMap(\.windows).first

        guard var top = keyWindow?.rootViewController else {
            return nil
        }
        while let presented = top.presentedViewController {
            top = presented
        }
        return top
    }
}
