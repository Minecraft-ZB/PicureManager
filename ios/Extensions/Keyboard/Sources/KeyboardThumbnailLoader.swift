import CoreGraphics
import Foundation
import ImageIO
import PictureManagerCore
import UIKit

/// Thread-safe decoded `UIImage` memory cache strictly bounded to 8 MiB (`MediaCacheBudget.keyboardExtensionMemoryLimitBytes`)
/// to respect iOS Keyboard Extension Jetsam memory redlines (40–70 MB).
///
/// Intentionally avoids `UIApplication` notifications so `APPLICATION_EXTENSION_API_ONLY = YES` holds cleanly;
/// `KeyboardViewController.didReceiveMemoryWarning()` explicitly calls `KeyboardThumbnailLoader.handleMemoryWarning()`.
private final class KeyboardThumbnailMemoryCache: @unchecked Sendable {
    private let cache = NSCache<NSString, UIImage>()

    init(
        totalCostLimit: Int = KeyboardThumbnailLoader.memoryLimitBytes,
        countLimit: Int = KeyboardThumbnailLoader.memoryCountLimit
    ) {
        cache.totalCostLimit = max(0, totalCostLimit)
        cache.countLimit = max(1, countLimit)
    }

    func image(forKey key: String) -> UIImage? {
        cache.object(forKey: key as NSString)
    }

    func insert(_ image: UIImage, forKey key: String) {
        let cost = Self.estimatedByteCost(for: image)
        cache.setObject(image, forKey: key as NSString, cost: cost)
    }

    func removeAll() {
        cache.removeAllObjects()
    }

    private static func estimatedByteCost(for image: UIImage) -> Int {
        if let cgImage = image.cgImage {
            return max(1, cgImage.bytesPerRow * cgImage.height)
        }
        let widthPx = Int(image.size.width * image.scale)
        let heightPx = Int(image.size.height * image.scale)
        return max(1, widthPx * heightPx * 4)
    }
}

/// Cancellation-aware async concurrency gate capping in-flight thumbnail fetches/decodes to `limit` (strictly 2).
private actor KeyboardConcurrencyGate {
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
        try Task.checkCancellation()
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
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.continuation.resume()
            return
        }
        runningCount = max(0, runningCount - 1)
    }
}

/// Lightweight, Jetsam-safe thumbnail loader dedicated to the Custom Keyboard Extension (`PictureManagerKeyboard`).
///
/// Hard guarantees (§4.6):
/// - In-memory `NSCache` capped strictly at `8 * 1024 * 1024` (8 MiB).
/// - Strict `CGImageSourceCreateThumbnailAtIndex` downsampling to max edge `240px` inside `autoreleasepool`
///   (never decodes full-size images into RAM).
/// - Strict concurrency ceiling of `2` simultaneous thumbnail requests.
/// - Immediate cancellation per cell token (`prepareForReuse` / `didEndDisplaying`) and global purge on
///   `didReceiveMemoryWarning()`.
actor KeyboardThumbnailLoader {
    static let memoryLimitBytes: Int = 8 * 1024 * 1024
    static let memoryCountLimit: Int = 80
    static let maxThumbnailPixelSize: Int = 240
    static let maxQuickPreviewPixelSize: Int = 480
    static let maxConcurrentRequests: Int = 2

    private struct TrackedTask {
        let generation: UInt64
        let task: Task<UIImage?, Never>
    }

    private let apiClient: any APIClientProtocol
    private let diskCache: DiskMediaCache
    private let memoryCache: KeyboardThumbnailMemoryCache
    private let concurrencyGate: KeyboardConcurrencyGate

    private var serverUrl: String
    private var apiToken: String
    private var activeTasks: [UUID: TrackedTask] = [:]
    private var generationCounter: UInt64 = 0

    init(
        apiClient: any APIClientProtocol,
        diskCache: DiskMediaCache,
        serverUrl: String = "",
        apiToken: String = ""
    ) {
        self.apiClient = apiClient
        self.diskCache = diskCache
        self.memoryCache = KeyboardThumbnailMemoryCache(
            totalCostLimit: Self.memoryLimitBytes,
            countLimit: Self.memoryCountLimit
        )
        self.concurrencyGate = KeyboardConcurrencyGate(limit: Self.maxConcurrentRequests)
        self.serverUrl = AppPreferencesSnapshot.normalizeServerURL(serverUrl)
        self.apiToken = apiToken.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Credentials & Fast Lookup

    func updateCredentials(serverUrl: String, token: String) {
        let normalizedServer = AppPreferencesSnapshot.normalizeServerURL(serverUrl)
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let changed = normalizedServer != self.serverUrl || cleanToken != self.apiToken
        self.serverUrl = normalizedServer
        self.apiToken = cleanToken
        if changed {
            cancelAll()
            memoryCache.removeAll()
        }
    }

    /// Synchronous lock-free lookup in the 8 MiB `NSCache` for flicker-free cell reuse.
    nonisolated func cachedImage(forKey cacheKey: String) -> UIImage? {
        guard !cacheKey.isEmpty else { return nil }
        return memoryCache.image(forKey: cacheKey)
    }

    /// Synchronously purges the 8 MiB decoded `NSCache` on the calling thread for immediate Jetsam relief
    /// inside `KeyboardViewController.didReceiveMemoryWarning()`.
    nonisolated func clearDecodedMemoryCacheImmediately() {
        memoryCache.removeAll()
    }

    // MARK: - Thumbnail Loading & Token Cancellation

    /// Loads and ImageIO-downsamples a thumbnail to `240px` longest edge under the strict 2-concurrency limit.
    /// Cancelling the calling `Task` or invoking `cancel(token:)` immediately aborts queued or in-flight work.
    func loadThumbnail(
        token: UUID,
        url: String,
        cacheKey: String
    ) async -> UIImage? {
        let cleanURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanKey = cacheKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanURL.isEmpty, !cleanKey.isEmpty else {
            return nil
        }

        if let cached = memoryCache.image(forKey: cleanKey) {
            return cached
        }

        let currentServer = serverUrl
        let currentToken = apiToken
        guard !currentServer.isEmpty, !currentToken.isEmpty else {
            return nil
        }

        if let previous = activeTasks.removeValue(forKey: token) {
            previous.task.cancel()
        }

        generationCounter &+= 1
        let generation = generationCounter
        let client = apiClient
        let cache = diskCache
        let memCache = memoryCache
        let gate = concurrencyGate

        let task = Task<UIImage?, Never> {
            do {
                return try await gate.withPermit {
                    try Task.checkCancellation()

                    if let cached = memCache.image(forKey: cleanKey) {
                        return cached
                    }

                    if let diskData = await cache.data(
                        forKey: cleanKey,
                        category: .thumbnail,
                        fileExtension: "jpg",
                        promoteToMemory: false
                    ) {
                        try Task.checkCancellation()
                        if let decoded = Self.downsampleThumbnail(data: diskData) {
                            memCache.insert(decoded, forKey: cleanKey)
                            return decoded
                        }
                    }

                    try Task.checkCancellation()
                    let rawData = try await client.fetchMediaData(
                        serverUrl: currentServer,
                        token: currentToken,
                        relativeOrAbsoluteUrl: cleanURL,
                        timeoutSeconds: URLSessionFactory.thumbTimeout
                    )
                    try Task.checkCancellation()

                    guard let decoded = Self.downsampleThumbnail(data: rawData) else {
                        return nil
                    }

                    _ = try? await cache.store(
                        rawData,
                        forKey: cleanKey,
                        category: .thumbnail,
                        fileExtension: "jpg",
                        cacheInMemory: false
                    )
                    memCache.insert(decoded, forKey: cleanKey)
                    return decoded
                }
            } catch {
                return nil
            }
        }

        activeTasks[token] = TrackedTask(generation: generation, task: task)

        let image = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }

        if activeTasks[token]?.generation == generation {
            activeTasks.removeValue(forKey: token)
        }
        return image
    }

    /// Loads a transient ImageIO-downsampled quick-preview image (`<= 480px` longest edge)
    /// inside `autoreleasepool` without storing into the 8 MiB thumbnail `NSCache`.
    func loadQuickPreview(
        url: String,
        maxPixelSize: Int = KeyboardThumbnailLoader.maxQuickPreviewPixelSize
    ) async -> UIImage? {
        let cleanURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanURL.isEmpty else { return nil }

        let currentServer = serverUrl
        let currentToken = apiToken
        guard !currentServer.isEmpty, !currentToken.isEmpty else { return nil }

        let clampedMax = min(Self.maxQuickPreviewPixelSize, max(120, maxPixelSize))
        let client = apiClient
        let gate = concurrencyGate

        do {
            return try await gate.withPermit {
                try Task.checkCancellation()
                let rawData = try await client.fetchMediaData(
                    serverUrl: currentServer,
                    token: currentToken,
                    relativeOrAbsoluteUrl: cleanURL,
                    timeoutSeconds: URLSessionFactory.thumbTimeout
                )
                try Task.checkCancellation()
                return Self.downsampleImage(data: rawData, maxPixelSize: clampedMax)
            }
        } catch {
            return nil
        }
    }

    func cancel(token: UUID) {
        if let tracked = activeTasks.removeValue(forKey: token) {
            tracked.task.cancel()
        }
    }

    func cancelAll() {
        let entries = activeTasks.values
        activeTasks.removeAll()
        for entry in entries {
            entry.task.cancel()
        }
    }

    /// Invoked directly from `KeyboardViewController.didReceiveMemoryWarning()`.
    func handleMemoryWarning() async {
        cancelAll()
        memoryCache.removeAll()
        await diskCache.clearMemoryCache()
    }

    // MARK: - Strict 240px ImageIO Downsampling

    /// Downsamples raw encoded bytes strictly to `maxThumbnailPixelSize` (`240px`) via
    /// `CGImageSourceCreateThumbnailAtIndex` inside `autoreleasepool` without decoding the full bitmap.
    nonisolated static func downsampleThumbnail(data: Data) -> UIImage? {
        downsampleImage(data: data, maxPixelSize: maxThumbnailPixelSize)
    }

    /// Downsamples raw encoded bytes to `maxPixelSize` via `CGImageSourceCreateThumbnailAtIndex`
    /// inside `autoreleasepool` so the extension never decodes full-size bitmaps into RAM.
    nonisolated static func downsampleImage(data: Data, maxPixelSize: Int) -> UIImage? {
        guard !data.isEmpty else { return nil }
        return autoreleasepool {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
                return nil
            }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: false,
                kCGImageSourceShouldCache: false,
                kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixelSize),
            ]
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                return nil
            }
            return UIImage(cgImage: cgImage)
        }
    }
}
