import Foundation
import Network

/// Lightweight `NWPathMonitor`-backed Wi-Fi / wired-Ethernet guard matching Android `LocalSyncManager.isOnWifi`.
final class SyncNetworkPathGuard: @unchecked Sendable {
    private let monitor: NWPathMonitor
    private let queue = DispatchQueue(label: "com.qubaobao.sync.networkguard")
    private let lock = NSLock()
    private var hasSnapshot = false
    private var onWifiOrEthernet = true
    private var waiters: [CheckedContinuation<Bool, Never>] = []

    init() {
        self.monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            self?.handlePathUpdate(path)
        }
        monitor.start(queue: queue)
    }

    deinit {
        monitor.cancel()
    }

    private func handlePathUpdate(_ path: NWPath) {
        let isUnmetered = path.status == .satisfied
            && (path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet))
        let pendingWaiters: [CheckedContinuation<Bool, Never>]
        lock.lock()
        hasSnapshot = true
        onWifiOrEthernet = isUnmetered
        pendingWaiters = waiters
        waiters.removeAll()
        lock.unlock()

        for waiter in pendingWaiters {
            waiter.resume(returning: isUnmetered)
        }
    }

    func isOnWifiOrEthernet() async -> Bool {
        let immediate: Bool? = {
            lock.lock()
            defer { lock.unlock() }
            return hasSnapshot ? onWifiOrEthernet : nil
        }()
        if let immediate {
            return immediate
        }

        // Wait briefly for the first NWPathMonitor snapshot (up to 250ms) so cold starts never misclassify.
        return await withCheckedContinuation { continuation in
            lock.lock()
            if hasSnapshot {
                let value = onWifiOrEthernet
                lock.unlock()
                continuation.resume(returning: value)
                return
            }
            waiters.append(continuation)
            lock.unlock()

            queue.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self else { return }
                let timedOut: [CheckedContinuation<Bool, Never>]
                let fallbackValue: Bool
                self.lock.lock()
                if !self.waiters.isEmpty {
                    timedOut = self.waiters
                    self.waiters.removeAll()
                    fallbackValue = self.onWifiOrEthernet
                } else {
                    timedOut = []
                    fallbackValue = true
                }
                self.lock.unlock()
                for waiter in timedOut {
                    waiter.resume(returning: fallbackValue)
                }
            }
        }
    }
}

/// Lock-protected byte delta accumulator that coalesces high-frequency upload delegate callbacks
/// to 250ms windows before hopping onto `LocalSyncEngine`.
private final class TransferByteAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var totalWrittenForFile: Int64 = 0
    private var pendingDelta: Int64 = 0
    private var lastDispatchTime: TimeInterval = 0
    private let throttleInterval: TimeInterval

    init(throttleInterval: TimeInterval = 0.25) {
        self.throttleInterval = throttleInterval
    }

    /// Records `delta` bytes written and returns `(drainedDelta, totalWrittenForFile)` only when
    /// at least `throttleInterval` has elapsed since the previous dispatch.
    func record(delta: Int64, now: TimeInterval) -> (drainedDelta: Int64, totalForFile: Int64)? {
        guard delta > 0 else { return nil }
        lock.lock()
        defer { lock.unlock() }
        totalWrittenForFile += delta
        pendingDelta += delta
        if now - lastDispatchTime >= throttleInterval {
            lastDispatchTime = now
            let drained = pendingDelta
            pendingDelta = 0
            return (drained, totalWrittenForFile)
        }
        return nil
    }

    /// Drains any remaining unreported byte delta when a file finishes uploading.
    func drainRemaining() -> (drainedDelta: Int64, totalForFile: Int64) {
        lock.lock()
        defer { lock.unlock() }
        let drained = pendingDelta
        pendingDelta = 0
        return (drained, totalWrittenForFile)
    }
}

/// Whitelist-driven lossless local album synchronization actor (`LocalSyncEngineProtocol`).
///
/// Strictly aligns 1:1 with Android `LocalSyncManager`:
/// - Empty default whitelist (uploads 0 files until the user explicitly selects albums).
/// - Wi-Fi/Ethernet guard via `NWPathMonitor` (bypassable only via `ignoreWifiGuard: true`).
/// - 6 static image formats, GIF, and 4 video formats; 12 GiB single-file hard limit.
/// - 40-item batch streaming SHA-256 cloud deduplication (`POST /api/sync/check-hashes`).
/// - `<= 32 MiB` lossless direct upload vs `> 32 MiB` 16 MiB resumable chunked upload via `ChunkUploaderProtocol`.
/// - Static images upload `dhash` + `400px Q82` thumb + `2048px Q84` HD preview;
///   GIFs upload `400px Q82` thumb only; videos NEVER compress and upload `400px Q82` first-frame thumb only.
/// - 250ms-throttled EMA transfer speed & ETA progress telemetry via `AsyncStream<SyncProgress>`.
/// - Immediate batch abort on `APIError.shouldAbortSyncBatch` and full cooperative cancellation.
/// - Records synced entries to `SyncCacheStoreProtocol` and `AutoCleanLedgerProtocol`.
public actor LocalSyncEngine: LocalSyncEngineProtocol {
    public static let hashCheckBatchSize = 40
    public static let progressThrottleSeconds: TimeInterval = 0.25

    private let preferences: any PreferencesStoreProtocol
    private let syncCache: any SyncCacheStoreProtocol
    private let autoCleanLedger: any AutoCleanLedgerProtocol
    private let apiClient: any APIClientProtocol
    private let chunkUploader: any ChunkUploaderProtocol
    private let scanner: any PhotoLibraryScannerProtocol
    private let fileProvider: any PhotoAssetFileProviding
    private let autoCleanEngine: (any AutoCleanEngineProtocol)?
    private let networkGuard: SyncNetworkPathGuard?
    private let customWifiCheck: (@Sendable () async -> Bool)?
    private let autoCleanDelaySeconds: TimeInterval
    private let autoCleanDelayNanoseconds: UInt64

    private var lastProgress: SyncProgress = .idle
    private var cachedFolderSummaries: [LocalFolderSummary]?
    private var subscribers: [UUID: AsyncStream<SyncProgress>.Continuation] = [:]

    private var isRunning = false
    private var cancelRequested = false
    private var activeSyncTask: Task<Void, Never>?
    private var autoCleanPollTask: Task<Void, Never>?

    // Live telemetry state (actor-isolated)
    private var batchStartTime: Date = Date()
    private var lastEmitTime: Date = .distantPast
    private var liveUploaded = 0
    private var liveSkipped = 0
    private var liveFailed = 0
    private var liveTotalFiles = 0
    private var liveCompletedFiles = 0
    private var liveTotalBytes: Int64 = 0
    private var liveUploadedBytes: Int64 = 0
    private var liveNetBytesSent: Int64 = 0
    private var liveSmoothSpeed: Int64 = 0
    private var liveTargetLibName = ""
    private var activeFileGeneration: Int = 0
    private var netBytesBeforeActiveFile: Int64 = 0

    public init(
        preferences: any PreferencesStoreProtocol,
        syncCache: any SyncCacheStoreProtocol,
        autoCleanLedger: any AutoCleanLedgerProtocol,
        apiClient: any APIClientProtocol,
        chunkUploader: any ChunkUploaderProtocol,
        scanner: any PhotoLibraryScannerProtocol,
        fileProvider: (any PhotoAssetFileProviding)? = nil,
        autoCleanEngine: (any AutoCleanEngineProtocol)? = nil,
        wifiCheckProvider: (@Sendable () async -> Bool)? = nil,
        autoCleanDelaySeconds: TimeInterval = 20.0
    ) {
        self.preferences = preferences
        self.syncCache = syncCache
        self.autoCleanLedger = autoCleanLedger
        self.apiClient = apiClient
        self.chunkUploader = chunkUploader
        self.scanner = scanner
        self.fileProvider = fileProvider ?? (scanner as? any PhotoAssetFileProviding) ?? PhotoLibraryScanner()
        self.autoCleanEngine = autoCleanEngine
        self.customWifiCheck = wifiCheckProvider
        self.networkGuard = wifiCheckProvider == nil ? SyncNetworkPathGuard() : nil
        let clampedDelay = max(0, autoCleanDelaySeconds)
        self.autoCleanDelaySeconds = clampedDelay
        self.autoCleanDelayNanoseconds = UInt64(clampedDelay * 1_000_000_000)
    }

    deinit {
        autoCleanPollTask?.cancel()
    }

    // MARK: - LocalSyncEngineProtocol

    public func currentProgress() async -> SyncProgress {
        lastProgress
    }

    public func cachedFolders() async -> [LocalFolderSummary]? {
        cachedFolderSummaries
    }

    public func refreshFolders() async throws -> [LocalFolderSummary] {
        let folders = try await scanner.scanLocalFolders()
        cachedFolderSummaries = folders
        return folders
    }

    public func progressStream() async -> AsyncStream<SyncProgress> {
        let id = UUID()
        let initial = lastProgress
        return AsyncStream { continuation in
            self.subscribers[id] = continuation
            continuation.yield(initial)
            continuation.onTermination = { [weak self] _ in
                Task {
                    await self?.removeSubscriber(id: id)
                }
            }
        }
    }

    public func cancelSync() async {
        guard isRunning else { return }
        cancelRequested = true
        activeSyncTask?.cancel()
    }

    /// Awaits the active sync task if one is currently running (convenient for `BGProcessingTask` and tests).
    public func waitForCurrentSync() async {
        if let task = activeSyncTask {
            await task.value
        }
    }

    public func startSync(ignoreWifiGuard: Bool) async {
        let snapshot = await preferences.loadSnapshot()
        guard snapshot.isConfigured else { return }

        let whitelist = snapshot.syncWhitelistFolders.filter { !MediaFormatSets.isExcludedFolderName($0) }
        guard !whitelist.isEmpty else {
            emit(SyncProgress(running: false, message: "尚未勾选需要同步的本地文件夹", phase: .idle))
            return
        }

        guard scanner.authorizationStatus().isReadable else {
            emit(SyncProgress(running: false, message: "未授予相册/视频读取权限", phase: .idle))
            return
        }

        if !ignoreWifiGuard && snapshot.wifiOnlySync {
            let wifiOk = await isOnWifi()
            if !wifiOk {
                emit(SyncProgress(running: false, message: "等待 Wi-Fi 连接后自动无损上传", phase: .idle))
                return
            }
        }

        guard !isRunning else { return }
        isRunning = true
        cancelRequested = false
        resetTelemetry()
        emit(SyncProgress(running: true, message: "正在连接目标上传图库...", phase: .scanning))

        let task = Task {
            await self.runSyncPipeline(snapshot: snapshot, whitelist: Set(whitelist), ignoreWifiGuard: ignoreWifiGuard)
        }
        activeSyncTask = task
    }

    // MARK: - Core Sync Pipeline

    private func runSyncPipeline(
        snapshot: AppPreferencesSnapshot,
        whitelist: Set<String>,
        ignoreWifiGuard: Bool
    ) async {
        var completedCleanly = false
        defer {
            activeFileGeneration &+= 1
            cancelRequested = false
            isRunning = false
            activeSyncTask = nil
        }

        completedCleanly = await runSyncPipelineBody(
            snapshot: snapshot,
            whitelist: whitelist,
            ignoreWifiGuard: ignoreWifiGuard
        )

        // Schedule delayed 20s AutoClean verification on clean completion OR whenever >= 1 item was
        // uploaded before cancellation/abort/error.
        if completedCleanly || liveUploaded > 0 {
            await scheduleAutoCleanIfEnabled()
        }
    }

    private func runSyncPipelineBody(
        snapshot: AppPreferencesSnapshot,
        whitelist: Set<String>,
        ignoreWifiGuard: Bool
    ) async -> Bool {
        let serverUrl = snapshot.normalizedServerUrl
        let token = snapshot.apiToken

        do {
            try checkNotCancelled()

            // Step 1: Probe target upload libraries from server (empty hash list).
            let targetCheck = try await apiClient.checkSyncHashes(
                serverUrl: serverUrl,
                token: token,
                hashes: [],
                libraryIds: []
            )
            let targetLibIds = targetCheck.libraryIds
            let resolvedLibName = targetCheck.libraryName.trimmingCharacters(in: .whitespacesAndNewlines)
            liveTargetLibName = resolvedLibName.isEmpty ? "\(targetLibIds.count)个图库" : resolvedLibName

            try checkNotCancelled()
            emit(
                SyncProgress(
                    running: true,
                    message: "正在扫描 \(whitelist.count) 个目录 →「\(liveTargetLibName)」...",
                    phase: .scanning,
                    targetLibName: liveTargetLibName
                )
            )

            // Step 2: Query whitelisted local assets (already deduped, QuBaoBaoSend excluded, format filtered).
            let entries = try await scanner.queryWhitelistedEntries(
                whitelistFolders: whitelist,
                allowImages: snapshot.syncImagesEnabled,
                allowGif: snapshot.syncGifEnabled,
                allowVideo: snapshot.syncVideoEnabled,
                allowedImageExts: snapshot.syncImageFormats,
                allowedVideoExts: snapshot.syncVideoFormats
            )

            try checkNotCancelled()

            // Step 3: Local SyncCache fingerprint fast-skip + 12 GiB upper bound enforcement.
            var candidates: [LocalMediaEntry] = []
            candidates.reserveCapacity(entries.count)
            for entry in entries {
                if entry.sizeBytes > MediaFormatSets.maxUploadBytes {
                    continue
                }
                let scopedKey = entry.scopedCacheKey(targetLibraryIds: targetLibIds)
                if await syncCache.isSynced(scopedKey: scopedKey) {
                    liveSkipped += 1
                } else {
                    candidates.append(entry)
                }
            }

            if candidates.isEmpty {
                emit(
                    SyncProgress(
                        running: false,
                        message: "✅「\(liveTargetLibName)」已全部同步（跳过 \(liveSkipped) 项已传原文件）",
                        uploadedCount: 0,
                        skippedCount: liveSkipped,
                        failedCount: 0,
                        phase: .done,
                        targetLibName: liveTargetLibName
                    )
                )
                return true
            }

            liveTotalFiles = candidates.count
            liveTotalBytes = candidates.reduce(Int64(0)) { $0 + max(0, $1.sizeBytes) }
            batchStartTime = Date()
            lastEmitTime = .distantPast

            // Step 4: Process in 40-item chunks for responsive hash dedup and single-stage upload.
            var chunkStart = 0
            while chunkStart < candidates.count {
                if isCancelledNow() {
                    emitCancelled(
                        message: "⏹ 已手动停止同步（本次已上传 \(liveUploaded) 项，跳过 \(liveSkipped) 项）"
                    )
                    return false
                }

                if !ignoreWifiGuard {
                    let wifiOnly = await preferences.isWifiOnlySync()
                    if wifiOnly {
                        let wifiConnected = await isOnWifi()
                        if !wifiConnected {
                            emitCancelled(
                                message: "已切换移动网络，暂停上传（已传 \(liveUploaded) 项）"
                            )
                            return false
                        }
                    }
                }

                let chunkEnd = min(chunkStart + Self.hashCheckBatchSize, candidates.count)
                let chunk = Array(candidates[chunkStart..<chunkEnd])
                chunkStart = chunkEnd

                let shouldContinue = await processHashAndUploadChunk(
                    chunk,
                    targetLibIds: targetLibIds,
                    serverUrl: serverUrl,
                    token: token
                )
                if !shouldContinue {
                    return false
                }
            }

            // Step 5: Emit completion summary.
            let wasCancelled = isCancelledNow()
            let summary: String
            if wasCancelled {
                summary = "⏹ 已停止同步（已传 \(liveUploaded) 项，跳过 \(liveSkipped) 项）"
            } else if liveFailed == 0 {
                summary = "✅「\(liveTargetLibName)」无损同步完成：新增 \(liveUploaded) 项（\(ByteFormatters.formatBytes(liveNetBytesSent))），跳过 \(liveSkipped) 项"
            } else {
                summary = "「\(liveTargetLibName)」同步完成：新增 \(liveUploaded) 项，跳过 \(liveSkipped) 项，失败 \(liveFailed) 项"
            }

            emit(
                SyncProgress(
                    running: false,
                    message: summary,
                    uploadedCount: liveUploaded,
                    skippedCount: liveSkipped,
                    failedCount: liveFailed,
                    phase: wasCancelled ? .cancelled : .done,
                    targetLibName: liveTargetLibName,
                    totalFiles: liveTotalFiles,
                    completedFiles: liveCompletedFiles,
                    totalBytes: liveTotalBytes,
                    uploadedBytes: min(liveUploadedBytes, liveTotalBytes),
                    speedBytesPerSec: liveSmoothSpeed
                )
            )
            return !wasCancelled
        } catch {
            if isCancellationError(error) || isCancelledNow() {
                emitCancelled(
                    message: "⏹ 已停止同步（本次已上传 \(liveUploaded) 项，跳过 \(liveSkipped) 项）"
                )
            } else {
                let reason = String(error.localizedDescription.prefix(48))
                emit(
                    SyncProgress(
                        running: false,
                        message: "❌ 同步异常：\(reason)",
                        uploadedCount: liveUploaded,
                        skippedCount: liveSkipped,
                        failedCount: liveFailed,
                        phase: .error,
                        targetLibName: liveTargetLibName
                    )
                )
            }
            return false
        }
    }

    /// Processes one <=40-item batch: stages each entry ONCE for SHA-256 hashing, releases handles
    /// for skipped/server-existing items immediately after `checkSyncHashes`, and passes retained
    /// staged handles directly to `uploadSingleEntry` (guaranteed cleanup via `defer` on any exit).
    private func processHashAndUploadChunk(
        _ chunk: [LocalMediaEntry],
        targetLibIds: [String],
        serverUrl: String,
        token: String
    ) async -> Bool {
        var stagedByIndex: [Int: StagedMediaFile] = [:]
        defer {
            for staged in stagedByIndex.values {
                staged.cleanupIfTemporary()
            }
            stagedByIndex.removeAll()
        }

        emitLive(phase: .checking, currentFileName: chunk.first?.filename ?? "", force: true)

        var hashedEntries: [(index: Int, entry: LocalMediaEntry, sha256: String, effectiveSize: Int64)] = []
        hashedEntries.reserveCapacity(chunk.count)

        for (index, entry) in chunk.enumerated() {
            if isCancelledNow() { break }
            do {
                let staged = try await fileProvider.acquireReadableOriginalFile(
                    assetIdentifier: entry.assetIdentifier,
                    isVideo: entry.isVideo,
                    expectedSizeBytes: entry.sizeBytes
                )
                stagedByIndex[index] = staged

                guard staged.actualSizeBytes > 0,
                      staged.actualSizeBytes <= MediaFormatSets.maxUploadBytes else {
                    stagedByIndex.removeValue(forKey: index)?.cleanupIfTemporary()
                    throw APIError.payloadTooLarge("单个文件超出 12 GiB 上限或文件为空")
                }

                let sha = try ImageDownsampler.computeFileSHA256(at: staged.fileURL)
                let initialEstimatedSize = max(0, entry.sizeBytes)
                let effectiveSize = staged.actualSizeBytes > 0 ? staged.actualSizeBytes : initialEstimatedSize
                if effectiveSize > initialEstimatedSize {
                    liveTotalBytes += (effectiveSize - initialEstimatedSize)
                }
                hashedEntries.append((index, entry, sha, effectiveSize))
            } catch {
                stagedByIndex.removeValue(forKey: index)?.cleanupIfTemporary()
                if isCancellationError(error) || isCancelledNow() {
                    break
                }
                liveFailed += 1
                liveCompletedFiles += 1
                liveUploadedBytes = max(liveUploadedBytes, liveUploadedBytes + max(0, entry.sizeBytes))
            }
        }

        if isCancelledNow() {
            emitCancelled(
                message: "⏹ 已手动停止同步（本次已上传 \(liveUploaded) 项，跳过 \(liveSkipped) 项）"
            )
            return false
        }
        if hashedEntries.isEmpty {
            return true
        }

        // Cloud batch SHA-256 deduplication check.
        let serverExisting: Set<String>
        do {
            let checkRes = try await apiClient.checkSyncHashes(
                serverUrl: serverUrl,
                token: token,
                hashes: hashedEntries.map(\.sha256),
                libraryIds: targetLibIds
            )
            serverExisting = checkRes.existing
        } catch {
            if isCancellationError(error) || isCancelledNow() {
                emitCancelled(
                    message: "⏹ 已手动停止同步（本次已上传 \(liveUploaded) 项，跳过 \(liveSkipped) 项）"
                )
                return false
            }
            if let apiErr = error as? APIError, apiErr.shouldAbortSyncBatch {
                emitAbortError(apiErr.localizedDescription)
                return false
            }
            serverExisting = []
        }

        // Immediately release staged handles for already-synced/server-existing items to reclaim disk space.
        for item in hashedEntries where serverExisting.contains(item.sha256.lowercased()) {
            stagedByIndex.removeValue(forKey: item.index)?.cleanupIfTemporary()
        }

        // Upload non-existing entries losslessly using their already-staged handles (zero double-staging).
        for item in hashedEntries {
            if isCancelledNow() { break }

            let entry = item.entry
            let sha = item.sha256.lowercased()
            let effectiveSize = item.effectiveSize
            let scopedKey = entry.scopedCacheKey(targetLibraryIds: targetLibIds)

            if serverExisting.contains(sha) {
                await syncCache.markSynced(scopedKey: scopedKey, sha256: sha)
                await recordPendingCleanupReceipt(entry: entry, sha256: sha, actualSize: effectiveSize)
                liveSkipped += 1
                liveCompletedFiles += 1
                liveUploadedBytes += effectiveSize
                emitLive(phase: .checking, currentFileName: entry.filename, force: false)
                continue
            }

            guard let staged = stagedByIndex.removeValue(forKey: item.index) else {
                liveFailed += 1
                liveCompletedFiles += 1
                liveUploadedBytes += effectiveSize
                continue
            }
            defer {
                staged.cleanupIfTemporary()
            }

            let bytesBeforeFile = liveUploadedBytes
            emitLive(phase: .uploading, currentFileName: entry.filename, force: true)

            let uploadOutcome = await uploadSingleEntry(
                entry: entry,
                staged: staged,
                sha256: sha,
                targetLibIds: targetLibIds,
                serverUrl: serverUrl,
                token: token,
                bytesBeforeFile: bytesBeforeFile,
                effectiveSize: effectiveSize
            )

            switch uploadOutcome {
            case .uploaded, .deduplicated:
                liveCompletedFiles += 1
                liveUploadedBytes = max(liveUploadedBytes, bytesBeforeFile + effectiveSize)
                emitLive(phase: .uploading, currentFileName: entry.filename, force: true)
            case .cancelled:
                emitCancelled(
                    message: "⏹ 已手动停止同步（本次已上传 \(liveUploaded) 项，跳过 \(liveSkipped) 项）"
                )
                return false
            case .failedNonFatal:
                liveCompletedFiles += 1
                liveUploadedBytes = max(liveUploadedBytes, bytesBeforeFile + effectiveSize)
                liveFailed += 1
            case .abortBatch(let reason):
                liveCompletedFiles += 1
                liveUploadedBytes = max(liveUploadedBytes, bytesBeforeFile + effectiveSize)
                liveFailed += 1
                emitAbortError(reason)
                return false
            }
        }

        if isCancelledNow() {
            emitCancelled(
                message: "⏹ 已手动停止同步（本次已上传 \(liveUploaded) 项，跳过 \(liveSkipped) 项）"
            )
            return false
        }
        return true
    }

    private enum SingleUploadOutcome {
        case uploaded
        case deduplicated
        case cancelled
        case failedNonFatal
        case abortBatch(String)
    }

    private func uploadSingleEntry(
        entry: LocalMediaEntry,
        staged: StagedMediaFile,
        sha256: String,
        targetLibIds: [String],
        serverUrl: String,
        token: String,
        bytesBeforeFile: Int64,
        effectiveSize: Int64
    ) async -> SingleUploadOutcome {
        activeFileGeneration &+= 1
        let fileGeneration = activeFileGeneration
        netBytesBeforeActiveFile = liveNetBytesSent
        defer {
            activeFileGeneration &+= 1
        }

        let byteTracker = TransferByteAccumulator(throttleInterval: Self.progressThrottleSeconds)
        let entryFilename = entry.filename
        let entrySizeForProgress = max(0, effectiveSize)

        let onBytesWritten: @Sendable (Int64) -> Void = { [weak self] delta in
            let now = Date().timeIntervalSinceReferenceDate
            guard let report = byteTracker.record(delta: delta, now: now) else { return }
            Task { [weak self] in
                await self?.applyLiveTransferDelta(
                    generation: fileGeneration,
                    bytesBeforeFile: bytesBeforeFile,
                    writtenForFile: report.totalForFile,
                    entrySize: entrySizeForProgress,
                    currentFileName: entryFilename
                )
            }
        }

        do {
            try checkNotCancelled()
            let actualSize = staged.actualSizeBytes > 0 ? staged.actualSizeBytes : effectiveSize
            guard actualSize > 0, actualSize <= MediaFormatSets.maxUploadBytes else {
                return .failedNonFatal
            }

            // Compute 64-bit dhash for static non-GIF images only.
            let isStaticImage = !entry.isVideo && !entry.isGif
            let fileDhash = isStaticImage ? DHashCalculator.computeDHash(from: staged.fileURL) : ""

            let metadata = UploadMetadata(
                sha256: sha256,
                folder: entry.folder,
                filename: entry.filename,
                mimeType: entry.mimeType,
                width: entry.width,
                height: entry.height,
                durationMs: entry.durationMs,
                takenAtMs: entry.dateTakenMs,
                sizeBytes: actualSize,
                libraryIds: targetLibIds,
                dhash: fileDhash
            )

            // Route <= 32 MiB direct upload vs > 32 MiB 16 MiB resumable chunked upload.
            let response: UploadResponse
            if actualSize > MediaFormatSets.chunkedUploadThresholdBytes {
                response = try await chunkUploader.uploadChunked(
                    serverUrl: serverUrl,
                    token: token,
                    fileURL: staged.fileURL,
                    metadata: metadata,
                    chunkSize: MediaFormatSets.defaultChunkSizeBytes,
                    onBytesWritten: onBytesWritten
                )
            } else {
                response = try await chunkUploader.uploadOriginalDirect(
                    serverUrl: serverUrl,
                    token: token,
                    fileURL: staged.fileURL,
                    metadata: metadata,
                    onBytesWritten: onBytesWritten
                )
            }

            let remaining = byteTracker.drainRemaining()
            liveNetBytesSent = max(liveNetBytesSent, netBytesBeforeActiveFile + remaining.totalForFile)

            guard response.ok else {
                if isCancelledNow() {
                    return .cancelled
                }
                let serverErr = APIError.serverError(message: response.error)
                if serverErr.shouldAbortSyncBatch {
                    return .abortBatch(response.error.isEmpty ? serverErr.localizedDescription : response.error)
                }
                return .failedNonFatal
            }

            let scopedKey = entry.scopedCacheKey(targetLibraryIds: targetLibIds)
            await syncCache.markSynced(scopedKey: scopedKey, sha256: sha256)
            await recordPendingCleanupReceipt(entry: entry, sha256: sha256, actualSize: actualSize)

            if response.deduplicated {
                liveSkipped += 1
                return .deduplicated
            }

            liveUploaded += 1
            let outLibIds = response.libraryIds.isEmpty ? targetLibIds : response.libraryIds
            if !response.assetId.isEmpty {
                // Generate and upload 400px Q82 thumbnail for all media types.
                let thumbData: Data?
                if entry.isVideo {
                    thumbData = await ImageDownsampler.generateVideoThumbnailJPEG(fromVideoURL: staged.fileURL)
                } else {
                    thumbData = ImageDownsampler.generateThumbnailJPEG(fromImageURL: staged.fileURL)
                }
                if let thumbData {
                    try? await apiClient.uploadThumbJPEG(
                        serverUrl: serverUrl,
                        token: token,
                        assetId: response.assetId,
                        jpegData: thumbData,
                        libraryIds: outLibIds
                    )
                }

                // Generate and upload 2048px Q84 HD preview for static images ONLY (never video or GIF).
                if isStaticImage,
                   let previewData = ImageDownsampler.generatePreviewJPEG(fromImageURL: staged.fileURL) {
                    try? await apiClient.uploadPreviewJPEG(
                        serverUrl: serverUrl,
                        token: token,
                        assetId: response.assetId,
                        jpegData: previewData,
                        libraryIds: outLibIds
                    )
                }
            }
            return .uploaded
        } catch {
            let remaining = byteTracker.drainRemaining()
            liveNetBytesSent = max(liveNetBytesSent, netBytesBeforeActiveFile + remaining.totalForFile)
            if isCancellationError(error) || isCancelledNow() {
                return .cancelled
            }
            if let apiErr = error as? APIError, apiErr.shouldAbortSyncBatch {
                return .abortBatch(apiErr.localizedDescription)
            }
            return .failedNonFatal
        }
    }

    // MARK: - Helpers & Telemetry

    private func applyLiveTransferDelta(
        generation: Int,
        bytesBeforeFile: Int64,
        writtenForFile: Int64,
        entrySize: Int64,
        currentFileName: String
    ) {
        guard isRunning, generation == activeFileGeneration else { return }
        let safeWritten = max(0, writtenForFile)
        liveNetBytesSent = max(liveNetBytesSent, netBytesBeforeActiveFile + safeWritten)
        let candidateUploadedBytes = bytesBeforeFile + min(safeWritten, max(0, entrySize))
        if candidateUploadedBytes > liveUploadedBytes {
            liveUploadedBytes = candidateUploadedBytes
        }
        emitLive(phase: .uploading, currentFileName: currentFileName, force: false)
    }

    private func emitLive(phase: SyncPhase, currentFileName: String, force: Bool) {
        let now = Date()
        if !force && now.timeIntervalSince(lastEmitTime) < Self.progressThrottleSeconds {
            return
        }
        lastEmitTime = now

        let elapsedSec = max(0.2, now.timeIntervalSince(batchStartTime))
        let avgSpeed = liveNetBytesSent > 0 ? Int64(Double(liveNetBytesSent) / elapsedSec) : 0
        liveSmoothSpeed = liveSmoothSpeed == 0
            ? avgSpeed
            : ((liveSmoothSpeed * 6 + avgSpeed * 4) / 10)
        let remBytes = max(0, liveTotalBytes - liveUploadedBytes)
        let eta = (liveSmoothSpeed > 1024 && remBytes > 0) ? (remBytes / liveSmoothSpeed) : 0
        let pendingFiles = max(0, liveTotalFiles - liveCompletedFiles)

        let message: String
        if phase == .checking {
            message = "正在比对去重（剩余 \(pendingFiles) 个 · \(ByteFormatters.formatBytes(remBytes))）..."
        } else {
            message = "正在无损上传至「\(liveTargetLibName)」(\(liveCompletedFiles)/\(liveTotalFiles))"
        }

        emit(
            SyncProgress(
                running: true,
                message: message,
                uploadedCount: liveUploaded,
                skippedCount: liveSkipped,
                failedCount: liveFailed,
                phase: phase,
                targetLibName: liveTargetLibName,
                currentFileName: currentFileName,
                totalFiles: liveTotalFiles,
                completedFiles: liveCompletedFiles,
                totalBytes: liveTotalBytes,
                uploadedBytes: min(liveUploadedBytes, liveTotalBytes),
                speedBytesPerSec: liveSmoothSpeed,
                etaSeconds: eta
            )
        )
    }

    private func emitCancelled(message: String) {
        emit(
            SyncProgress(
                running: false,
                message: message,
                uploadedCount: liveUploaded,
                skippedCount: liveSkipped,
                failedCount: liveFailed,
                phase: .cancelled,
                targetLibName: liveTargetLibName,
                totalFiles: liveTotalFiles,
                completedFiles: liveCompletedFiles,
                totalBytes: liveTotalBytes,
                uploadedBytes: min(liveUploadedBytes, liveTotalBytes)
            )
        )
    }

    private func emitAbortError(_ reason: String) {
        emit(
            SyncProgress(
                running: false,
                message: "⚠️ 同步中止：\(reason)",
                uploadedCount: liveUploaded,
                skippedCount: liveSkipped,
                failedCount: liveFailed,
                phase: .error,
                targetLibName: liveTargetLibName,
                totalFiles: liveTotalFiles,
                completedFiles: liveCompletedFiles,
                totalBytes: liveTotalBytes,
                uploadedBytes: min(liveUploadedBytes, liveTotalBytes)
            )
        )
    }

    private func recordPendingCleanupReceipt(
        entry: LocalMediaEntry,
        sha256: String,
        actualSize: Int64
    ) async {
        guard !MediaFormatSets.isExcludedFolderName(entry.folder) else { return }
        let resolvedSize = actualSize > 0 ? actualSize : entry.sizeBytes
        let receipt = PendingCleanupEntry(
            sha256: sha256,
            assetIdentifier: entry.assetIdentifier,
            path: "",
            folder: entry.folder,
            filename: entry.filename,
            mime: entry.mimeType,
            size: resolvedSize,
            mtime: entry.dateModifiedSec,
            isVideo: entry.isVideo
        )
        await autoCleanLedger.upsertReceipt(receipt)
    }

    private func scheduleAutoCleanIfEnabled() async {
        guard let autoCleanEngine else { return }
        guard await preferences.isAutoCleanAfterTagEnabled() else { return }
        guard await autoCleanLedger.count() > 0 else { return }
        autoCleanPollTask?.cancel()
        autoCleanPollTask = nil

        if let concreteEngine = autoCleanEngine as? AutoCleanEngine {
            await concreteEngine.scheduleDelayedPoll(
                delaySeconds: autoCleanDelaySeconds,
                backfillSyncedWhitelist: false
            )
            return
        }

        let delay = autoCleanDelayNanoseconds
        let recursiveInterval = UInt64(AutoCleanEngine.defaultRecursivePollIntervalSeconds * 1_000_000_000)
        let maxRetries = AutoCleanEngine.defaultMaxRecursivePollRetries
        let prefs = preferences
        let ledger = autoCleanLedger
        autoCleanPollTask = Task {
            if delay > 0 {
                try? await Task.sleep(nanoseconds: delay)
            }
            for attempt in 0...maxRetries {
                guard !Task.isCancelled else { return }
                guard await prefs.isAutoCleanAfterTagEnabled() else { return }
                guard await ledger.count() > 0 else { return }
                let outcome = await autoCleanEngine.checkEligibleNow(backfillSyncedWhitelist: false)
                guard outcome.pendingTagCount > 0 || outcome.pendingArchiveCount > 0,
                      attempt < maxRetries else {
                    return
                }
                try? await Task.sleep(nanoseconds: recursiveInterval)
            }
        }
    }

    private func isOnWifi() async -> Bool {
        if let customWifiCheck {
            return await customWifiCheck()
        }
        if let networkGuard {
            return await networkGuard.isOnWifiOrEthernet()
        }
        return true
    }

    private func resetTelemetry() {
        batchStartTime = Date()
        lastEmitTime = .distantPast
        liveUploaded = 0
        liveSkipped = 0
        liveFailed = 0
        liveTotalFiles = 0
        liveCompletedFiles = 0
        liveTotalBytes = 0
        liveUploadedBytes = 0
        liveNetBytesSent = 0
        liveSmoothSpeed = 0
        liveTargetLibName = ""
        activeFileGeneration &+= 1
        netBytesBeforeActiveFile = 0
    }

    private func isCancelledNow() -> Bool {
        cancelRequested || Task.isCancelled
    }

    private func checkNotCancelled() throws {
        if isCancelledNow() {
            throw APIError.cancelled
        }
    }

    private func isCancellationError(_ error: any Error) -> Bool {
        if error is CancellationError {
            return true
        }
        if let apiError = error as? APIError, apiError.isCancelled {
            return true
        }
        return false
    }

    private func emit(_ progress: SyncProgress) {
        lastProgress = progress
        for continuation in subscribers.values {
            continuation.yield(progress)
        }
    }

    private func removeSubscriber(id: UUID) {
        subscribers.removeValue(forKey: id)
    }
}
