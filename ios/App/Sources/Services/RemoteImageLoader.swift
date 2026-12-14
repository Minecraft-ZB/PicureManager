import Foundation
import PictureManagerCore
import UIKit

/// Thread-safe decoded `UIImage` memory cache (24 MiB Main App budget) with automatic memory-warning purge.
private final class DecodedImageMemoryCache: @unchecked Sendable {
    private let cache = NSCache<NSString, UIImage>()
    private var warningObserver: (any NSObjectProtocol)?

    init(totalCostLimit: Int = MediaCacheBudget.mainAppMemoryLimitBytes) {
        cache.totalCostLimit = totalCostLimit
        cache.countLimit = 400
        warningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.removeAll()
        }
    }

    deinit {
        if let observer = warningObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func image(forKey key: String) -> UIImage? {
        cache.object(forKey: key as NSString)
    }

    func insert(_ image: UIImage, forKey key: String) {
        let cost = Self.estimatedByteCost(for: image)
        cache.setObject(image, forKey: key as NSString, cost: cost)
    }

    func remove(forKey key: String) {
        cache.removeObject(forKey: key as NSString)
    }

    func removeAll() {
        cache.removeAllObjects()
    }

    private static func estimatedByteCost(for image: UIImage) -> Int {
        if let cgImage = image.cgImage {
            return max(1, cgImage.bytesPerRow * cgImage.height)
        }
        let pixels = Int(image.size.width * image.scale) * Int(image.size.height * image.scale)
        return max(1, pixels * 4)
    }
}

/// Cancellation-aware async concurrency limiter preventing network/decode storms during fast grid scrolling.
private actor AsyncConcurrencyLimiter {
    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, any Error>
    }

    private let limit: Int
    private var runningCount = 0
    private var waiters: [Waiter] = []

    init(limit: Int) {
        self.limit = max(1, limit)
    }

    func withPermit<T: Sendable>(
        operation: @Sendable () async throws -> T
    ) async throws -> T {
        try await acquire()
        defer { release() }
        return try await operation()
    }

    private func acquire() async throws {
        try Task.checkCancellation()
        if runningCount < limit {
            runningCount += 1
            return
        }
        let waiterID = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if runningCount < limit {
                    runningCount += 1
                    continuation.resume()
                } else {
                    waiters.append(Waiter(id: waiterID, continuation: continuation))
                }
            }
        } onCancel: {
            Task {
                await self.cancelWaiter(id: waiterID)
            }
        }
    }

    private func cancelWaiter(id: UUID) {
        if let index = waiters.firstIndex(where: { $0.id == id }) {
            let waiter = waiters.remove(at: index)
            waiter.continuation.resume(throwing: CancellationError())
        }
    }

    private func release() {
        while !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.continuation.resume()
            return
        }
        runningCount = max(0, runningCount - 1)
    }
}

/// Authenticated remote image & original file loader backed by `APIClient` + `DiskMediaCache` (24 MiB RAM)
/// + `ImageDownsampler` (`ImageIO` EXIF-aware downsampling, zero full-res UIImage decode OOM).
public actor RemoteImageLoader {
    private let apiClient: any APIClientProtocol
    private let diskCache: DiskMediaCache
    private let decodedCache: DecodedImageMemoryCache
    private let thumbLimiter: AsyncConcurrencyLimiter
    private let previewLimiter: AsyncConcurrencyLimiter
    private let originalLimiter: AsyncConcurrencyLimiter
    private let credentialsProvider: (@Sendable () async -> (serverUrl: String, token: String))?

    private var serverUrl: String
    private var apiToken: String

    public init(
        apiClient: any APIClientProtocol,
        diskCache: DiskMediaCache,
        serverUrl: String = "",
        apiToken: String = "",
        credentialsProvider: (@Sendable () async -> (serverUrl: String, token: String))? = nil,
        memoryLimitBytes: Int = MediaCacheBudget.mainAppMemoryLimitBytes,
        maxConcurrentThumbs: Int = 6,
        maxConcurrentPreviews: Int = 3
    ) {
        self.apiClient = apiClient
        self.diskCache = diskCache
        self.decodedCache = DecodedImageMemoryCache(totalCostLimit: memoryLimitBytes)
        self.thumbLimiter = AsyncConcurrencyLimiter(limit: maxConcurrentThumbs)
        self.previewLimiter = AsyncConcurrencyLimiter(limit: maxConcurrentPreviews)
        self.originalLimiter = AsyncConcurrencyLimiter(limit: 2)
        self.credentialsProvider = credentialsProvider
        self.serverUrl = AppPreferencesSnapshot.normalizeServerURL(serverUrl)
        self.apiToken = apiToken.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Credentials & Cache Maintenance

    /// Synchronizes server URL and auth token whenever preferences or account session changes.
    public func updateCredentials(serverUrl: String, token: String) {
        let normalizedURL = AppPreferencesSnapshot.normalizeServerURL(serverUrl)
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let changed = (normalizedURL != self.serverUrl) || (cleanToken != self.apiToken)
        self.serverUrl = normalizedURL
        self.apiToken = cleanToken
        if changed {
            decodedCache.removeAll()
        }
    }

    public func currentCredentials() -> (serverUrl: String, token: String) {
        (serverUrl, apiToken)
    }

    /// Synchronous lock-free memory lookup so SwiftUI cells render already-decoded images without a placeholder flash.
    public nonisolated func cachedImage(cacheKey: String, category: MediaCacheCategory) -> UIImage? {
        decodedCache.image(forKey: Self.memoryKey(cacheKey: cacheKey, category: category))
    }

    public func clearMemoryCache() async {
        decodedCache.removeAll()
        await diskCache.clearMemoryCache()
    }

    public func clearAllCaches() async {
        decodedCache.removeAll()
        await diskCache.clearAll()
    }

    // MARK: - Thumbnail & Preview Loading

    /// Loads and ImageIO-downsamples a thumbnail (default 512px max edge, 20s timeout).
    public func loadThumb(
        url: String,
        cacheKey: String,
        maxPixelSize: Int = 512,
        forceRefresh: Bool = false
    ) async throws -> UIImage {
        try await loadDecodedImage(
            url: url,
            cacheKey: cacheKey,
            category: .thumbnail,
            maxPixelSize: maxPixelSize,
            timeoutSeconds: URLSessionFactory.thumbTimeout,
            limiter: thumbLimiter,
            forceRefresh: forceRefresh
        )
    }

    /// Loads and ImageIO-downsamples a 2048px HD preview (30s timeout).
    public func loadPreview(
        url: String,
        cacheKey: String,
        maxPixelSize: Int = ImageDownsampler.previewMaxPixelSize,
        forceRefresh: Bool = false
    ) async throws -> UIImage {
        try await loadDecodedImage(
            url: url,
            cacheKey: cacheKey,
            category: .preview,
            maxPixelSize: maxPixelSize,
            timeoutSeconds: URLSessionFactory.previewTimeout,
            limiter: previewLimiter,
            forceRefresh: forceRefresh
        )
    }

    // MARK: - Original File Loading (Streaming Disk Cache)

    /// Downloads (or returns cached) lossless original file for a `PictureItem`.
    public func loadOriginalFile(
        item: PictureItem,
        forceRefresh: Bool = false,
        onProgress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws -> URL {
        let targetURL = item.originalUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? item.previewUrl
            : item.originalUrl
        let key = "orig_\(item.libraryId)_\(item.id)"
        let cleanExt = item.ext.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let ext = cleanExt.isEmpty ? (item.isVideo ? "mp4" : "jpg") : cleanExt
        return try await loadOriginalFile(
            url: targetURL,
            cacheKey: key,
            fileExtension: ext,
            forceRefresh: forceRefresh,
            onProgress: onProgress
        )
    }

    /// Downloads (or returns cached) lossless original file by URL and cache key.
    public func loadOriginalFile(
        url: String,
        cacheKey: String,
        fileExtension: String,
        forceRefresh: Bool = false,
        onProgress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws -> URL {
        try Task.checkCancellation()
        let cleanURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanURL.isEmpty else {
            throw APIError.invalidURL(url)
        }

        if !forceRefresh,
           let cachedURL = await diskCache.existingFileURL(
               forKey: cacheKey,
               category: .original,
               fileExtension: fileExtension
           ) {
            return cachedURL
        }

        let (currentServer, currentToken) = await resolveActiveCredentials()
        let client = apiClient
        let cache = diskCache

        return try await originalLimiter.withPermit {
            try Task.checkCancellation()
            let destinationURL = await cache.fileURL(
                forKey: cacheKey,
                category: .original,
                fileExtension: fileExtension
            )
            let stagingURL = destinationURL
                .deletingLastPathComponent()
                .appendingPathComponent(".\(UUID().uuidString).download", isDirectory: false)
            try FileManager.default.createDirectory(
                at: stagingURL.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: nil
            )
            defer {
                if FileManager.default.fileExists(atPath: stagingURL.path) {
                    try? FileManager.default.removeItem(at: stagingURL)
                }
            }

            _ = try await client.downloadMediaToFile(
                serverUrl: currentServer,
                token: currentToken,
                relativeOrAbsoluteUrl: cleanURL,
                destinationURL: stagingURL,
                onProgress: onProgress
            )
            try Task.checkCancellation()

            return try await cache.importFile(
                from: stagingURL,
                forKey: cacheKey,
                category: .original,
                fileExtension: fileExtension,
                moveSource: true
            )
        }
    }

    // MARK: - Private Pipeline

    private func loadDecodedImage(
        url: String,
        cacheKey: String,
        category: MediaCacheCategory,
        maxPixelSize: Int,
        timeoutSeconds: TimeInterval,
        limiter: AsyncConcurrencyLimiter,
        forceRefresh: Bool
    ) async throws -> UIImage {
        try Task.checkCancellation()
        let memKey = Self.memoryKey(cacheKey: cacheKey, category: category)

        if !forceRefresh, let cached = decodedCache.image(forKey: memKey) {
            return cached
        }

        if !forceRefresh,
           let diskData = await diskCache.data(
               forKey: cacheKey,
               category: category,
               fileExtension: "jpg",
               promoteToMemory: category == .thumbnail
           ),
           let decoded = Self.decodeDownsampledImage(data: diskData, maxPixelSize: maxPixelSize) {
            decodedCache.insert(decoded, forKey: memKey)
            return decoded
        }

        let (currentServer, currentToken) = await resolveActiveCredentials()
        let client = apiClient
        let cache = diskCache
        let memoryCache = decodedCache

        return try await limiter.withPermit {
            try Task.checkCancellation()
            let rawData = try await client.fetchMediaData(
                serverUrl: currentServer,
                token: currentToken,
                relativeOrAbsoluteUrl: url,
                timeoutSeconds: timeoutSeconds
            )
            try Task.checkCancellation()

            guard let decoded = Self.decodeDownsampledImage(data: rawData, maxPixelSize: maxPixelSize) else {
                throw APIError.decodingFailed("图片解码失败")
            }

            _ = try? await cache.store(
                rawData,
                forKey: cacheKey,
                category: category,
                fileExtension: "jpg",
                cacheInMemory: category == .thumbnail
            )
            memoryCache.insert(decoded, forKey: memKey)
            return decoded
        }
    }

    private func resolveActiveCredentials() async -> (serverUrl: String, token: String) {
        if !serverUrl.isEmpty && !apiToken.isEmpty {
            return (serverUrl, apiToken)
        }
        guard let provider = credentialsProvider else {
            return (serverUrl, apiToken)
        }
        let fetched = await provider()
        let normalizedURL = AppPreferencesSnapshot.normalizeServerURL(fetched.serverUrl)
        let cleanToken = fetched.token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !normalizedURL.isEmpty {
            serverUrl = normalizedURL
        }
        if !cleanToken.isEmpty {
            apiToken = cleanToken
        }
        return (serverUrl, apiToken)
    }

    private static func decodeDownsampledImage(data: Data, maxPixelSize: Int) -> UIImage? {
        guard !data.isEmpty else { return nil }
        if let cgImage = ImageDownsampler.downsampleImage(from: data, maxPixelSize: maxPixelSize) {
            return UIImage(cgImage: cgImage)
        }
        return UIImage(data: data)
    }

    private static func memoryKey(cacheKey: String, category: MediaCacheCategory) -> String {
        "\(category.rawValue)|\(cacheKey)"
    }
}
