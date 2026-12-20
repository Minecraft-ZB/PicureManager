import Foundation

#if canImport(Photos)
import Photos
#endif

/// Abstracts lossless saving of a downloaded original file into Photos so `MediaDownloader`
/// can be unit-tested cleanly on macOS (including simulated `PHPhotosErrorDomain 3302` fallback).
public protocol PhotoLibraryOriginalSaving: Sendable {
    func ensureWriteAuthorization(for target: LocalDownloadTarget) async -> PhotoLibraryAuthState
    func saveOriginalToPhotoLibrary(
        fileURL: URL,
        isVideo: Bool,
        originalFilename: String,
        target: LocalDownloadTarget
    ) async throws -> String
}

public extension PhotoLibraryOriginalSaving {
    func ensureWriteAuthorization(for target: LocalDownloadTarget) async -> PhotoLibraryAuthState {
        _ = target
        return .authorized
    }
}

/// Thread-safe value box for capturing `PHObjectPlaceholder.localIdentifier` inside `PHPhotoLibrary.performChanges`.
private final class LockedStringBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String = ""

    func set(_ newValue: String) {
        lock.lock()
        value = newValue
        lock.unlock()
    }

    func get() -> String {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

/// Real PhotoKit lossless saver (`PHAssetCreationRequest` + `PHAssetCollectionChangeRequest`).
/// Never re-encodes pixels; leaves `shouldMoveFile = false` so a `3302` rejection preserves
/// the downloaded temporary file for seamless fallback to `Documents/Downloads/<album>/`.
public final class PhotoKitOriginalSaver: PhotoLibraryOriginalSaving, Sendable {
    public init() {}

    public func ensureWriteAuthorization(for target: LocalDownloadTarget) async -> PhotoLibraryAuthState {
        #if canImport(Photos)
        let accessLevel: PHAccessLevel = target.isSystemRoot ? .addOnly : .readWrite
        let current = PHPhotoLibrary.authorizationStatus(for: accessLevel)
        let resolved: PHAuthorizationStatus
        if current == .notDetermined {
            resolved = await PHPhotoLibrary.requestAuthorization(for: accessLevel)
        } else {
            resolved = current
        }
        switch resolved {
        case .authorized:
            return .authorized
        case .limited:
            return .limited
        case .notDetermined:
            return .notDetermined
        case .restricted:
            return .restricted
        case .denied:
            return .denied
        @unknown default:
            return .denied
        }
        #else
        _ = target
        return .denied
        #endif
    }

    public func saveOriginalToPhotoLibrary(
        fileURL: URL,
        isVideo: Bool,
        originalFilename: String,
        target: LocalDownloadTarget
    ) async throws -> String {
        #if canImport(Photos)
        let resolvedAlbumId: String?
        if target.isSystemRoot {
            resolvedAlbumId = nil
        } else {
            resolvedAlbumId = try await findOrCreateWritableAlbumIdentifier(for: target)
        }

        let createdIdBox = LockedStringBox()
        let resourceType: PHAssetResourceType = isVideo ? .video : .photo

        try await PHPhotoLibrary.shared().performChanges {
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = originalFilename
            options.shouldMoveFile = false

            let creationRequest = PHAssetCreationRequest.forAsset()
            creationRequest.addResource(with: resourceType, fileURL: fileURL, options: options)

            guard let placeholder = creationRequest.placeholderForCreatedAsset else {
                return
            }
            createdIdBox.set(placeholder.localIdentifier)

            if let albumId = resolvedAlbumId,
               let collection = PHAssetCollection.fetchAssetCollections(
                   withLocalIdentifiers: [albumId],
                   options: nil
               ).firstObject,
               collection.canPerform(.addContent),
               let albumChange = PHAssetCollectionChangeRequest(for: collection) {
                albumChange.addAssets([placeholder] as NSArray)
            }
        }

        return createdIdBox.get()
        #else
        _ = (fileURL, isVideo, originalFilename, target)
        throw APIError.photoLibraryPermissionDenied
        #endif
    }

    #if canImport(Photos)
    private func findOrCreateWritableAlbumIdentifier(for target: LocalDownloadTarget) async throws -> String? {
        if let existingId = target.albumIdentifier, !existingId.isEmpty {
            let fetched = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [existingId], options: nil)
            if let col = fetched.firstObject, col.canPerform(.addContent) {
                return col.localIdentifier
            }
        }

        let desiredTitle = MediaDownloadTargetPlanner.normalizeAlbumName(target.relativePath)
        let effectiveTitle = (desiredTitle.isEmpty || desiredTitle == MediaDownloadTargetPlanner.systemRootRelativePath)
            ? MediaFormatSets.defaultDownloadAlbumName
            : desiredTitle

        if let foundId = findWritableAlbumByTitle(effectiveTitle) {
            return foundId
        }

        let newAlbumIdBox = LockedStringBox()
        try await PHPhotoLibrary.shared().performChanges {
            let createReq = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: effectiveTitle)
            newAlbumIdBox.set(createReq.placeholderForCreatedAssetCollection.localIdentifier)
        }
        let createdId = newAlbumIdBox.get()
        return createdId.isEmpty ? findWritableAlbumByTitle(effectiveTitle) : createdId
    }

    private func findWritableAlbumByTitle(_ title: String) -> String? {
        let userAlbums = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
        var matchedId: String?
        userAlbums.enumerateObjects { collection, _, stop in
            guard collection.canPerform(.addContent) else { return }
            let colTitle = (collection.localizedTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if colTitle.caseInsensitiveCompare(title) == .orderedSame {
                matchedId = collection.localIdentifier
                stop.pointee = true
            }
        }
        return matchedId
    }
    #endif
}

// MARK: - 64 KiB Streaming Download Session Delegate

private struct StreamedDownloadMetadata: Sendable {
    let bytesWritten: Int64
    let contentType: String
}

private enum StreamDownloadError: Error, Sendable {
    case httpStatus(Int)
    case cancelled
    case emptyBody
    case ioFailure(String)
    case transport(String)
}

/// Reusable serial-queue-isolated 64 KiB streaming HTTP downloader with exact 180s/604800s timeouts
/// and zero retain cycles (weak proxy forwards `URLSessionDataDelegate` callbacks).
private final class StreamingFileDownloader: @unchecked Sendable {
    private static let writeChunkSize = 64 * 1024

    private final class WeakDelegateProxy: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        weak var owner: StreamingFileDownloader?

        func urlSession(
            _ session: URLSession,
            dataTask: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
        ) {
            owner?.handleResponse(dataTask: dataTask, response: response, completionHandler: completionHandler)
                ?? completionHandler(.cancel)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            owner?.handleData(dataTask: dataTask, data: data)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            owner?.handleComplete(task: task, error: error)
        }
    }

    private final class ActiveDownload {
        let destinationURL: URL
        let fallbackExpectedBytes: Int64
        let onProgress: (@Sendable (Int64, Int64, Bool) -> Void)?
        let continuation: CheckedContinuation<StreamedDownloadMetadata, any Error>

        var fileHandle: FileHandle?
        var expectedBytes: Int64
        var bytesWritten: Int64 = 0
        var contentType: String = ""
        var validatedOK = false
        var finished = false
        var explicitError: StreamDownloadError?

        init(
            destinationURL: URL,
            fallbackExpectedBytes: Int64,
            onProgress: (@Sendable (Int64, Int64, Bool) -> Void)?,
            continuation: CheckedContinuation<StreamedDownloadMetadata, any Error>
        ) {
            self.destinationURL = destinationURL
            self.fallbackExpectedBytes = fallbackExpectedBytes
            self.expectedBytes = fallbackExpectedBytes
            self.onProgress = onProgress
            self.continuation = continuation
        }
    }

    private let queue = DispatchQueue(label: "com.qubaobao.mediadownloader.stream")
    private let session: URLSession
    let sessionConfiguration: URLSessionConfiguration
    private var activeByTaskId: [Int: ActiveDownload] = [:]

    init(configuration: URLSessionConfiguration? = nil) {
        let config = (configuration?.copy() as? URLSessionConfiguration) ?? .ephemeral
        config.timeoutIntervalForRequest = MediaDownloader.requestIdleTimeoutSeconds
        config.timeoutIntervalForResource = MediaDownloader.resourceTotalTimeoutSeconds
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.httpCookieStorage = nil
        self.sessionConfiguration = config

        let delegateQueue = OperationQueue()
        delegateQueue.name = "com.qubaobao.mediadownloader.session"
        delegateQueue.maxConcurrentOperationCount = 1
        delegateQueue.underlyingQueue = queue

        let proxy = WeakDelegateProxy()
        self.session = URLSession(configuration: config, delegate: proxy, delegateQueue: delegateQueue)
        proxy.owner = self
    }

    deinit {
        session.invalidateAndCancel()
    }

    func download(
        request: URLRequest,
        to destinationURL: URL,
        expectedBytes: Int64,
        isColdSource: Bool,
        onProgress: (@Sendable (Int64, Int64, Bool) -> Void)?
    ) async throws -> StreamedDownloadMetadata {
        if Task.isCancelled {
            throw StreamDownloadError.cancelled
        }
        if isColdSource {
            onProgress?(0, expectedBytes, true)
        }

        final class TaskBox: @unchecked Sendable {
            private let lock = NSLock()
            private var task: URLSessionDataTask?
            private var cancelled = false

            var isCancelled: Bool {
                lock.withLock { cancelled }
            }

            /// Binds the underlying task if not already cancelled.
            /// Returns `false` if cancellation already occurred before binding.
            func bind(_ newTask: URLSessionDataTask) -> Bool {
                lock.withLock {
                    guard !cancelled else { return false }
                    task = newTask
                    return true
                }
            }

            func cancel() {
                let toCancel: URLSessionDataTask? = lock.withLock {
                    cancelled = true
                    return task
                }
                toCancel?.cancel()
            }
        }

        let taskBox = TaskBox()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { [weak self] in
                    guard let self else {
                        continuation.resume(throwing: StreamDownloadError.cancelled)
                        return
                    }
                    if taskBox.isCancelled {
                        continuation.resume(throwing: StreamDownloadError.cancelled)
                        return
                    }
                    let task = self.session.dataTask(with: request)
                    let entry = ActiveDownload(
                        destinationURL: destinationURL,
                        fallbackExpectedBytes: expectedBytes,
                        onProgress: onProgress,
                        continuation: continuation
                    )
                    self.activeByTaskId[task.taskIdentifier] = entry
                    guard taskBox.bind(task) else {
                        self.activeByTaskId.removeValue(forKey: task.taskIdentifier)
                        task.cancel()
                        continuation.resume(throwing: StreamDownloadError.cancelled)
                        return
                    }
                    task.resume()
                }
            }
        } onCancel: {
            taskBox.cancel()
        }
    }

    private func handleResponse(
        dataTask: URLSessionDataTask,
        response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let entry = activeByTaskId[dataTask.taskIdentifier], !entry.finished else {
            completionHandler(.cancel)
            return
        }
        guard let http = response as? HTTPURLResponse else {
            entry.explicitError = .transport("无效的服务器响应")
            completionHandler(.cancel)
            return
        }
        guard (200...299).contains(http.statusCode) else {
            entry.explicitError = .httpStatus(http.statusCode)
            completionHandler(.cancel)
            return
        }

        let rawContentType = http.value(forHTTPHeaderField: "Content-Type") ?? http.mimeType ?? ""
        entry.contentType = rawContentType
            .split(separator: ";")
            .first
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines).lowercased() } ?? ""

        if http.expectedContentLength > 0 {
            entry.expectedBytes = http.expectedContentLength
        }

        let fileManager = FileManager.default
        try? fileManager.removeItem(at: entry.destinationURL)
        guard fileManager.createFile(atPath: entry.destinationURL.path, contents: nil) else {
            entry.explicitError = .ioFailure("无法创建本地临时下载文件")
            completionHandler(.cancel)
            return
        }
        do {
            entry.fileHandle = try FileHandle(forWritingTo: entry.destinationURL)
        } catch {
            entry.explicitError = .ioFailure("无法打开本地临时文件：\(error.localizedDescription)")
            completionHandler(.cancel)
            return
        }

        entry.validatedOK = true
        completionHandler(.allow)
    }

    private func handleData(dataTask: URLSessionDataTask, data: Data) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let entry = activeByTaskId[dataTask.taskIdentifier],
              !entry.finished,
              entry.validatedOK,
              let handle = entry.fileHandle,
              !data.isEmpty else {
            return
        }

        // Write in bounded <= 64 KiB slices to guarantee constant low memory overhead.
        var offset = data.startIndex
        while offset < data.endIndex {
            let sliceEnd = min(data.index(offset, offsetBy: Self.writeChunkSize, limitedBy: data.endIndex) ?? data.endIndex, data.endIndex)
            let chunk = data[offset..<sliceEnd]
            do {
                try autoreleasepool {
                    try handle.write(contentsOf: chunk)
                }
            } catch {
                entry.explicitError = .ioFailure("写入本地临时文件失败：\(error.localizedDescription)")
                dataTask.cancel()
                return
            }
            entry.bytesWritten += Int64(chunk.count)
            offset = sliceEnd
        }

        entry.onProgress?(entry.bytesWritten, entry.expectedBytes, false)
    }

    private func handleComplete(task: URLSessionTask, error: (any Error)?) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let entry = activeByTaskId.removeValue(forKey: task.taskIdentifier),
              !entry.finished else {
            return
        }
        entry.finished = true
        if let handle = entry.fileHandle {
            try? handle.synchronize()
            try? handle.close()
            entry.fileHandle = nil
        }

        if let explicitError = entry.explicitError {
            try? FileManager.default.removeItem(at: entry.destinationURL)
            entry.continuation.resume(throwing: explicitError)
            return
        }

        if let error {
            try? FileManager.default.removeItem(at: entry.destinationURL)
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                entry.continuation.resume(throwing: StreamDownloadError.cancelled)
            } else {
                entry.continuation.resume(throwing: StreamDownloadError.transport(error.localizedDescription))
            }
            return
        }

        guard entry.bytesWritten > 0 else {
            try? FileManager.default.removeItem(at: entry.destinationURL)
            entry.continuation.resume(throwing: StreamDownloadError.emptyBody)
            return
        }

        entry.continuation.resume(
            returning: StreamedDownloadMetadata(
                bytesWritten: entry.bytesWritten,
                contentType: entry.contentType
            )
        )
    }
}

/// Lossless original media downloader (`MediaDownloaderProtocol`).
///
/// Key guarantees aligned 1:1 with Android `MediaDownloader.kt` and iOS design plan:
/// - Discovers writable custom Photos albums (`canPerform(.addContent) == true`, excluding `QuBaoBaoSend`)
///   with deterministic 5-tier sorting (Last Used -> Default `QuBaoBao` -> Custom -> Real Albums DESC -> System Root).
/// - Streams lossless original bytes in 64 KiB chunks (`timeoutIntervalForRequest = 180s`,
///   `timeoutIntervalForResource = 604800s`) with cooperative cancellation and cold-hydration progress signals.
/// - Saves Photos-compatible formats via `PHPhotoLibrary.performChanges` with zero re-encoding.
/// - Automatically exports PhotoKit-rejected containers (`.mkv` / `.webm`, or any `PHPhotosErrorDomain 3302`)
///   losslessly into `Documents/Downloads/<album>/<originalFilename>` with `DownloadDestinationKind.filesApp`.
public actor MediaDownloader: MediaDownloaderProtocol {
    public static let requestIdleTimeoutSeconds: TimeInterval = 180
    public static let resourceTotalTimeoutSeconds: TimeInterval = 604_800
    public static let photoKitInvalidResourceErrorCode = 3302
    /// Safety margin (128 MiB) required on top of `item.sizeBytes` before starting an original download.
    public static let diskSpaceSafetyMarginBytes: Int64 = 128 * 1024 * 1024

    private let preferences: (any PreferencesStoreProtocol)?
    private let scanner: any PhotoLibraryScannerProtocol
    private let photoSaver: any PhotoLibraryOriginalSaving
    private let streamingDownloader: StreamingFileDownloader
    private let documentsDirectoryURL: URL
    private let tempDirectoryURL: URL
    private let availableDiskSpaceProvider: (@Sendable (URL) -> Int64?)?

    var sessionConfigurationForTesting: URLSessionConfiguration {
        streamingDownloader.sessionConfiguration
    }

    public init(
        preferences: (any PreferencesStoreProtocol)? = nil,
        scanner: any PhotoLibraryScannerProtocol = PhotoLibraryScanner(),
        photoSaver: any PhotoLibraryOriginalSaving = PhotoKitOriginalSaver(),
        sessionConfiguration: URLSessionConfiguration? = nil,
        documentsDirectoryURL: URL? = nil,
        tempDirectoryURL: URL? = nil,
        availableDiskSpaceProvider: (@Sendable (URL) -> Int64?)? = nil
    ) {
        self.preferences = preferences
        self.scanner = scanner
        self.photoSaver = photoSaver
        self.streamingDownloader = StreamingFileDownloader(configuration: sessionConfiguration)
        self.documentsDirectoryURL = documentsDirectoryURL
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.tempDirectoryURL = tempDirectoryURL
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("pm_downloads_tmp", isDirectory: true)
        self.availableDiskSpaceProvider = availableDiskSpaceProvider
    }

    // MARK: - Pure Static Naming, Sorting & Format Helpers

    public static func normalizeAlbumName(_ raw: String) -> String {
        MediaDownloadTargetPlanner.normalizeAlbumName(raw)
    }

    public static func friendlyAlbumName(_ albumName: String, isSystemRoot: Bool = false) -> String {
        MediaDownloadTargetPlanner.friendlyAlbumName(albumName, isSystemRoot: isSystemRoot)
    }

    public static func buildDownloadTargets(
        lastUsedAlbum: String,
        customAlbums: [String],
        discoveredAlbums: [DiscoveredWritableAlbum]
    ) -> [LocalDownloadTarget] {
        MediaDownloadTargetPlanner.buildTargets(
            lastUsedAlbum: lastUsedAlbum,
            customAlbums: customAlbums,
            discoveredAlbums: discoveredAlbums
        )
    }

    public static func extFromContentType(_ contentType: String) -> String {
        let mime = contentType
            .split(separator: ";")
            .first
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines).lowercased() } ?? ""
        switch mime {
        case "image/png": return "png"
        case "image/webp": return "webp"
        case "image/gif": return "gif"
        case "image/heic", "image/heif": return "heic"
        case "image/bmp": return "bmp"
        case "image/avif": return "avif"
        case "image/jpeg", "image/jpg": return "jpg"
        case "video/mp4", "video/x-m4v": return "mp4"
        case "video/quicktime": return "mov"
        case "video/x-matroska": return "mkv"
        case "video/webm": return "webm"
        case "video/3gpp": return "3gp"
        default: return ""
        }
    }

    public static func resolveMimeType(item: PictureItem, ext: String) -> String {
        let normalizedItemMime = item.mime.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalizedItemMime.hasPrefix("image/") || normalizedItemMime.hasPrefix("video/") {
            return normalizedItemMime
        }
        switch ext.lowercased() {
        case "png": return "image/png"
        case "webp": return "image/webp"
        case "gif": return "image/gif"
        case "heic", "heif": return "image/heic"
        case "bmp": return "image/bmp"
        case "avif": return "image/avif"
        case "mp4", "m4v": return "video/mp4"
        case "mov": return "video/quicktime"
        case "mkv": return "video/x-matroska"
        case "webm": return "video/webm"
        default: return item.isVideo ? "video/mp4" : "image/jpeg"
        }
    }

    /// Returns true if the container format is physically rejected by PhotoKit (`mkv` / `webm`)
    /// and must be saved losslessly into `Documents/Downloads/<album>/`.
    public static func isPhotoKitUnsupportedContainer(ext: String, mimeType: String) -> Bool {
        let normalizedExt = ext
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .lowercased()
        if MediaFormatSets.photoKitUnsupportedVideoFormats.contains(normalizedExt) {
            return true
        }
        let normalizedMime = mimeType
            .split(separator: ";")
            .first
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines).lowercased() } ?? ""
        return normalizedMime == "video/x-matroska" || normalizedMime == "video/webm"
    }

    /// Detects `PHPhotosErrorDomain Code=3302` or `APIError.unsupportedLocalContainer`.
    public static func isPhotoKitRejection3302(_ error: any Error) -> Bool {
        if case APIError.unsupportedLocalContainer = error {
            return true
        }
        let nsError = error as NSError
        if nsError.domain == "PHPhotosErrorDomain" && nsError.code == photoKitInvalidResourceErrorCode {
            return true
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isPhotoKitRejection3302(underlying)
        }
        return false
    }

    /// Builds a clean, collision-safe filename preserving original names and compatible extension families
    /// (1:1 aligned with Android `MediaDownloader.buildCleanFilename`).
    public static func buildCleanFilename(for item: PictureItem, resolvedExt: String) -> String {
        let cleanedExt = resolvedExt
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .lowercased()
        let ext = cleanedExt.isEmpty ? (item.isVideo ? "mp4" : "jpg") : cleanedExt

        let illegalChars = CharacterSet(charactersIn: "\\/:*?\"<>|").union(.controlCharacters)
        let orig = item.origName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !orig.isEmpty {
            let clean = String(
                orig.unicodeScalars.map { illegalChars.contains($0) ? "_" : String($0) }
                    .joined()
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .prefix(80)
            )
            if !clean.isEmpty {
                if let dotIndex = clean.lastIndex(of: ".") {
                    let curExt = String(clean[clean.index(after: dotIndex)...]).lowercased()
                    if (2...5).contains(curExt.count) {
                        let sameFamily = curExt == ext
                            || (curExt == "jpeg" && ext == "jpg")
                            || (curExt == "jpg" && ext == "jpeg")
                            || (curExt == "heif" && ext == "heic")
                            || (curExt == "heic" && ext == "heif")
                        if sameFamily {
                            return clean
                        }
                        let stem = String(clean[..<dotIndex])
                        return "\(stem).\(ext)"
                    }
                }
                return "\(clean).\(ext)"
            }
        }

        let illegalWithSpace = illegalChars.union(.whitespacesAndNewlines)
        let titleParts = [item.brand, item.model, item.kit].filter {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0 != "未知"
        }
        let titleSeg = String(
            titleParts.joined(separator: "_")
                .unicodeScalars.map { illegalWithSpace.contains($0) ? "_" : String($0) }
                .joined()
                .prefix(32)
        ).trimmingCharacters(in: CharacterSet(charactersIn: "_"))

        let shortIdRaw = String(item.id.prefix(8))
        let shortId = shortIdRaw.isEmpty ? "\(Int(Date().timeIntervalSince1970) % 100_000)" : shortIdRaw
        if !titleSeg.isEmpty {
            return "QBB_\(titleSeg)_\(shortId).\(ext)"
        }
        return "QBB_\(shortId).\(ext)"
    }

    // MARK: - MediaDownloaderProtocol

    public func discoverTargets() async -> [LocalDownloadTarget] {
        let lastUsed: String
        let custom: [String]
        if let preferences {
            lastUsed = await preferences.getLastDownloadAlbum()
            custom = await preferences.getCustomDownloadAlbums()
        } else {
            lastUsed = MediaFormatSets.defaultDownloadAlbumName
            custom = []
        }
        return await scanner.discoverWritableDownloadAlbums(
            lastUsedAlbum: lastUsed,
            customAlbums: custom
        )
    }

    public func downloadOriginal(
        item: PictureItem,
        to target: LocalDownloadTarget,
        serverUrl: String,
        token: String,
        onProgress: (@Sendable (Int64, Int64, Bool) -> Void)?
    ) async -> DownloadOneResult {
        if Task.isCancelled {
            return DownloadOneResult(ok: false, error: "已取消", cancelled: true)
        }

        let relUrl = item.originalUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? item.previewUrl.trimmingCharacters(in: .whitespacesAndNewlines)
            : item.originalUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !relUrl.isEmpty else {
            return DownloadOneResult(ok: false, error: "该文件暂无可用下载地址")
        }

        let url: URL
        do {
            url = try NetworkHelpers.resolveMediaURL(serverUrl: serverUrl, relativeOrAbsoluteUrl: relUrl)
        } catch {
            return DownloadOneResult(ok: false, error: "无效的下载地址")
        }

        // Upfront PhotoKit authorization pre-check (skipped for .mkv / .webm which route directly to Files App).
        let routesDirectlyToFilesApp = Self.isPhotoKitUnsupportedContainer(ext: item.ext, mimeType: item.mime)
        if !routesDirectlyToFilesApp {
            let authState = await precheckPhotoLibraryWriteAuthorization(for: target)
            if authState == .denied || authState == .restricted {
                return DownloadOneResult(ok: false, error: "未授予系统相册写入权限，请在系统设置中开启照片访问")
            }
        }

        // Upfront free disk space pre-check (item.sizeBytes + 128 MiB safety margin) before streaming.
        if item.sizeBytes > 0 {
            let requiredBytes = item.sizeBytes + Self.diskSpaceSafetyMarginBytes
            let availableBytes = availableDiskSpaceProvider?(tempDirectoryURL)
                ?? Self.queryAvailableDiskBytes(at: tempDirectoryURL)
            if let availableBytes, availableBytes < requiredBytes {
                let err = APIError.insufficientLocalDiskSpace(
                    requiredBytes: requiredBytes,
                    availableBytes: availableBytes
                )
                return DownloadOneResult(ok: false, error: err.localizedDescription)
            }
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = Self.requestIdleTimeoutSeconds
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedToken.isEmpty {
            request.setValue(trimmedToken, forHTTPHeaderField: "X-API-Token")
        }

        do {
            try FileManager.default.createDirectory(at: tempDirectoryURL, withIntermediateDirectories: true)
        } catch {
            return DownloadOneResult(ok: false, error: "无法创建临时目录：\(error.localizedDescription)")
        }

        let tempFileURL = tempDirectoryURL.appendingPathComponent("dl_\(UUID().uuidString).tmp")
        defer {
            try? FileManager.default.removeItem(at: tempFileURL)
        }

        let streamed: StreamedDownloadMetadata
        do {
            streamed = try await streamingDownloader.download(
                request: request,
                to: tempFileURL,
                expectedBytes: item.sizeBytes,
                isColdSource: !item.hotPresent,
                onProgress: onProgress
            )
        } catch let dlError as StreamDownloadError {
            switch dlError {
            case .cancelled:
                return DownloadOneResult(ok: false, error: "已取消下载", cancelled: true)
            case .httpStatus(401):
                return DownloadOneResult(ok: false, error: "登录已失效（401）")
            case .httpStatus(403):
                return DownloadOneResult(ok: false, error: "无权下载该文件（403）")
            case .httpStatus(let code):
                return DownloadOneResult(ok: false, error: "服务器返回异常（HTTP \(code)）")
            case .emptyBody:
                return DownloadOneResult(ok: false, error: "下载内容为空")
            case .ioFailure(let msg):
                return DownloadOneResult(ok: false, error: String(msg.prefix(80)))
            case .transport(let msg):
                let trimmed = String(msg.prefix(80))
                return DownloadOneResult(ok: false, error: trimmed.isEmpty ? "网络或写入异常" : trimmed)
            }
        } catch {
            if error is CancellationError || Task.isCancelled {
                return DownloadOneResult(ok: false, error: "已取消下载", cancelled: true)
            }
            return DownloadOneResult(ok: false, error: String(error.localizedDescription.prefix(80)))
        }

        if Task.isCancelled {
            return DownloadOneResult(ok: false, error: "已取消下载", cancelled: true)
        }

        let extFromMime = Self.extFromContentType(streamed.contentType)
        let fallbackExt = item.ext.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (item.isVideo ? "mp4" : "jpg")
            : item.ext
        let finalExt = extFromMime.isEmpty ? fallbackExt : extFromMime
        let finalMime = (streamed.contentType.hasPrefix("image/") || streamed.contentType.hasPrefix("video/"))
            ? streamed.contentType
            : Self.resolveMimeType(item: item, ext: finalExt)
        let fileName = Self.buildCleanFilename(for: item, resolvedExt: finalExt)

        let safeFilesAlbum = resolveSafeFilesSubfolder(for: target)
        let displayAlbumLabel = target.isSystemRoot ? target.displayName : safeFilesAlbum

        // Branch A: PhotoKit-unsupported containers (.mkv / .webm) go straight to Files app losslessly.
        if Self.isPhotoKitUnsupportedContainer(ext: finalExt, mimeType: finalMime) {
            let filesResult = persistLosslesslyToFilesApp(
                fromTempURL: tempFileURL,
                albumFolderName: safeFilesAlbum,
                fileName: fileName,
                bytesWritten: streamed.bytesWritten
            )
            if filesResult.ok, let preferences {
                await preferences.setLastDownloadAlbum(target.relativePath)
            }
            return filesResult
        }

        // Rename temp file with proper extension so PhotoKit validates container headers accurately.
        let typedTempURL = tempDirectoryURL.appendingPathComponent("dl_\(UUID().uuidString).\(finalExt)")
        defer {
            try? FileManager.default.removeItem(at: typedTempURL)
        }
        let stagingURLForPhotos: URL
        if (try? FileManager.default.moveItem(at: tempFileURL, to: typedTempURL)) != nil {
            stagingURLForPhotos = typedTempURL
        } else {
            stagingURLForPhotos = tempFileURL
        }

        // Branch B: Save losslessly into iOS Photos via PhotoKit; auto-fallback on 3302 rejection.
        do {
            let savedId = try await photoSaver.saveOriginalToPhotoLibrary(
                fileURL: stagingURLForPhotos,
                isVideo: item.isVideo,
                originalFilename: fileName,
                target: target
            )
            if let preferences {
                await preferences.setLastDownloadAlbum(target.relativePath)
            }
            return DownloadOneResult(
                ok: true,
                savedAssetIdentifier: savedId.isEmpty ? nil : savedId,
                savedFileURL: nil,
                destinationKind: .photoLibrary,
                savedAlbumName: displayAlbumLabel,
                displayName: fileName,
                bytesWritten: streamed.bytesWritten
            )
        } catch {
            if Self.isPhotoKitRejection3302(error) {
                let fallbackResult = persistLosslesslyToFilesApp(
                    fromTempURL: stagingURLForPhotos,
                    albumFolderName: safeFilesAlbum,
                    fileName: fileName,
                    bytesWritten: streamed.bytesWritten
                )
                if fallbackResult.ok, let preferences {
                    await preferences.setLastDownloadAlbum(target.relativePath)
                }
                return fallbackResult
            }
            if error is CancellationError || Task.isCancelled {
                return DownloadOneResult(ok: false, error: "已取消下载", cancelled: true)
            }
            let msg = String(error.localizedDescription.prefix(80))
            return DownloadOneResult(ok: false, error: msg.isEmpty ? "保存到系统相册失败" : msg)
        }
    }

    public func downloadBatch(
        items: [PictureItem],
        to target: LocalDownloadTarget,
        serverUrl: String,
        token: String,
        onProgress: (@Sendable (DownloadProgressUpdate) -> Void)?
    ) async -> [DownloadOneResult] {
        guard !items.isEmpty else { return [] }
        var results: [DownloadOneResult] = []
        results.reserveCapacity(items.count)

        let totalCount = items.count
        for (index, item) in items.enumerated() {
            if Task.isCancelled {
                results.append(DownloadOneResult(ok: false, error: "已取消下载", cancelled: true))
                break
            }

            let currentIndex = index + 1
            let displayName = Self.buildCleanFilename(for: item, resolvedExt: item.ext)
            onProgress?(
                DownloadProgressUpdate(
                    currentIndex: currentIndex,
                    totalCount: totalCount,
                    currentFileName: displayName,
                    bytesWritten: 0,
                    expectedBytes: item.sizeBytes,
                    isColdHydrating: !item.hotPresent
                )
            )

            let result = await downloadOriginal(
                item: item,
                to: target,
                serverUrl: serverUrl,
                token: token,
                onProgress: { written, expected, hydrating in
                    onProgress?(
                        DownloadProgressUpdate(
                            currentIndex: currentIndex,
                            totalCount: totalCount,
                            currentFileName: displayName,
                            bytesWritten: written,
                            expectedBytes: expected,
                            isColdHydrating: hydrating
                        )
                    )
                }
            )
            results.append(result)
            if result.cancelled {
                break
            }
        }
        return results
    }

    // MARK: - Files App Lossless Export (`Documents/Downloads/<album>/<filename>`)

    private func resolveSafeFilesSubfolder(for target: LocalDownloadTarget) -> String {
        if target.isSystemRoot {
            return MediaFormatSets.defaultDownloadAlbumName
        }
        let normalized = Self.normalizeAlbumName(target.relativePath)
        if normalized.isEmpty || normalized == MediaDownloadTargetPlanner.systemRootRelativePath {
            return MediaFormatSets.defaultDownloadAlbumName
        }
        return normalized
    }

    private func persistLosslesslyToFilesApp(
        fromTempURL tempURL: URL,
        albumFolderName: String,
        fileName: String,
        bytesWritten: Int64
    ) -> DownloadOneResult {
        let downloadsRoot = documentsDirectoryURL
            .appendingPathComponent("Downloads", isDirectory: true)
            .appendingPathComponent(albumFolderName, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: downloadsRoot, withIntermediateDirectories: true)
            let destURL = uniqueDestinationURL(in: downloadsRoot, filename: fileName)
            do {
                try FileManager.default.moveItem(at: tempURL, to: destURL)
            } catch {
                try FileManager.default.copyItem(at: tempURL, to: destURL)
                try? FileManager.default.removeItem(at: tempURL)
            }
            return DownloadOneResult(
                ok: true,
                savedAssetIdentifier: nil,
                savedFileURL: destURL,
                destinationKind: .filesApp,
                savedAlbumName: albumFolderName,
                displayName: destURL.lastPathComponent,
                bytesWritten: bytesWritten
            )
        } catch {
            return DownloadOneResult(
                ok: false,
                error: "保存到「文件」目录失败：\(String(error.localizedDescription.prefix(64)))"
            )
        }
    }

    private func uniqueDestinationURL(in directory: URL, filename: String) -> URL {
        let fileManager = FileManager.default
        var candidate = directory.appendingPathComponent(filename, isDirectory: false)
        if !fileManager.fileExists(atPath: candidate.path) {
            return candidate
        }
        let ext = candidate.pathExtension
        let stem = candidate.deletingPathExtension().lastPathComponent
        for idx in 1...999 {
            let nextName = ext.isEmpty ? "\(stem)_\(idx)" : "\(stem)_\(idx).\(ext)"
            candidate = directory.appendingPathComponent(nextName, isDirectory: false)
            if !fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        let ts = Int64(Date().timeIntervalSince1970 * 1000)
        let fallbackName = ext.isEmpty ? "\(stem)_\(ts)" : "\(stem)_\(ts).\(ext)"
        return directory.appendingPathComponent(fallbackName, isDirectory: false)
    }

    // MARK: - Pre-Flight Authorization & Disk Space Guards

    private func precheckPhotoLibraryWriteAuthorization(for target: LocalDownloadTarget) async -> PhotoLibraryAuthState {
        let saverStatus = await photoSaver.ensureWriteAuthorization(for: target)
        if saverStatus == .denied || saverStatus == .restricted {
            return saverStatus
        }
        if !(photoSaver is PhotoKitOriginalSaver) {
            let scannerStatus = scanner.authorizationStatus()
            if scannerStatus == .denied || scannerStatus == .restricted {
                return scannerStatus
            }
        }
        return saverStatus
    }

    private static func queryAvailableDiskBytes(at directoryURL: URL) -> Int64? {
        var probeURL = directoryURL
        let fm = FileManager.default
        while !fm.fileExists(atPath: probeURL.path) {
            let parent = probeURL.deletingLastPathComponent()
            if parent.path == probeURL.path { break }
            probeURL = parent
        }
        if let values = try? probeURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let important = values.volumeAvailableCapacityForImportantUsage,
           important > 0 {
            return important
        }
        if let values = try? probeURL.resourceValues(forKeys: [.volumeAvailableCapacityKey]),
           let standard = values.volumeAvailableCapacity,
           standard > 0 {
            return Int64(standard)
        }
        return nil
    }
}
