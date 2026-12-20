import Foundation

/// Post-tagging cloud verification & single-prompt PhotoKit batch cleanup engine (Decision D3-A).
///
/// Mirrors Android `LocalSyncManager` cleanup safety rails:
/// - Queries `POST /api/sync/cleanup-eligible` in batches of 200 SHA-256 digests,
///   respecting `autoCleanRequireCloudArchive` and `autoCleanIncludeManual` switches.
/// - Verifies three local anti-accidental-deletion guardrails before nominating any asset:
///   1. Folder is still inside the user's active whitelist (never touches removed folders).
///   2. Local `PHAsset` still exists in Photos.
///   3. Local asset stable byte size matches the uploaded receipt (never touches edited assets).
/// - Aggregates ready `localIdentifier`s and SHA-256s into `AutoCleanupOutcome` so the UI
///   can invoke `executeBatchDeleteForReadyAssets` for a single iOS confirmation dialog moving
///   all verified items into Photos "Recently Deleted" (30-day recovery), then prunes the ledger.
public actor AutoCleanEngine: AutoCleanEngineProtocol {
    public static let cleanupCheckBatchSize = 200
    public static let defaultPostSyncPollDelaySeconds: TimeInterval = 20.0
    public static let defaultForegroundPollDelaySeconds: TimeInterval = 25.0
    public static let defaultRecursivePollIntervalSeconds: TimeInterval = 60.0
    public static let defaultMaxRecursivePollRetries: Int = 15

    private let preferences: any PreferencesStoreProtocol
    private let syncCache: any SyncCacheStoreProtocol
    private let ledger: any AutoCleanLedgerProtocol
    private let apiClient: any APIClientProtocol
    private let scanner: any PhotoLibraryScannerProtocol
    private let assetCleaner: any PhotoAssetCleaning
    private let recursivePollIntervalNanoseconds: UInt64
    private let maxRecursivePollRetries: Int

    private var isChecking = false
    private var lastCheckOutcome: AutoCleanupOutcome?
    private var scheduledPollTask: Task<Void, Never>?
    private var pollGeneration: UInt64 = 0
    private var outcomeSubscribers: [UUID: AsyncStream<AutoCleanupOutcome>.Continuation] = [:]
    private var onOutcomeUpdated: (@Sendable (AutoCleanupOutcome) -> Void)?

    public init(
        preferences: any PreferencesStoreProtocol,
        syncCache: any SyncCacheStoreProtocol,
        ledger: any AutoCleanLedgerProtocol,
        apiClient: any APIClientProtocol,
        scanner: any PhotoLibraryScannerProtocol,
        assetCleaner: (any PhotoAssetCleaning)? = nil,
        recursivePollIntervalSeconds: TimeInterval = AutoCleanEngine.defaultRecursivePollIntervalSeconds,
        maxRecursivePollRetries: Int = AutoCleanEngine.defaultMaxRecursivePollRetries,
        onOutcomeUpdated: (@Sendable (AutoCleanupOutcome) -> Void)? = nil
    ) {
        self.preferences = preferences
        self.syncCache = syncCache
        self.ledger = ledger
        self.apiClient = apiClient
        self.scanner = scanner
        self.assetCleaner = assetCleaner ?? (scanner as? any PhotoAssetCleaning) ?? PhotoLibraryScanner()
        self.recursivePollIntervalNanoseconds = UInt64(max(0, recursivePollIntervalSeconds) * 1_000_000_000)
        self.maxRecursivePollRetries = max(0, maxRecursivePollRetries)
        self.onOutcomeUpdated = onOutcomeUpdated
    }

    deinit {
        scheduledPollTask?.cancel()
    }

    // MARK: - Outcome Notifications & Scheduled Polling

    /// Registers or replaces a direct `@Sendable` outcome callback invoked whenever verification or cleanup completes.
    public func setOnOutcomeUpdated(_ handler: (@Sendable (AutoCleanupOutcome) -> Void)?) {
        onOutcomeUpdated = handler
    }

    /// Returns a multi-subscriber stream emitting every `AutoCleanupOutcome` produced by delayed, background,
    /// recursive, or manual verification/cleanup passes (seeds with `lastOutcome()` if already available).
    public func outcomeStream() -> AsyncStream<AutoCleanupOutcome> {
        let id = UUID()
        let initial = lastCheckOutcome
        return AsyncStream { continuation in
            self.outcomeSubscribers[id] = continuation
            if let initial {
                continuation.yield(initial)
            }
            continuation.onTermination = { [weak self] _ in
                Task {
                    await self?.removeOutcomeSubscriber(id: id)
                }
            }
        }
    }

    /// Cancels any pending delayed or recursive AutoClean re-check timer.
    public func cancelScheduledPoll() async {
        pollGeneration &+= 1
        scheduledPollTask?.cancel()
        scheduledPollTask = nil
    }

    /// Schedules a cancellable delayed verification check (e.g., 20s post-sync or 25s startup/foreground).
    /// Replaces any previously scheduled poll timer, and automatically enters the 60s recursive re-check loop
    /// whenever the server reports `pendingTagCount > 0 || pendingArchiveCount > 0` (capped at `maxRecursivePollRetries`).
    public func scheduleDelayedPoll(
        delaySeconds: TimeInterval = AutoCleanEngine.defaultPostSyncPollDelaySeconds,
        backfillSyncedWhitelist: Bool = false
    ) async {
        await cancelScheduledPoll()
        guard await preferences.isAutoCleanAfterTagEnabled() else { return }
        if !backfillSyncedWhitelist {
            guard await ledger.count() > 0 else { return }
        }

        let generation = pollGeneration
        let delayNanos = UInt64(max(0, delaySeconds) * 1_000_000_000)
        scheduledPollTask = Task { [weak self] in
            if delayNanos > 0 {
                try? await Task.sleep(nanoseconds: delayNanos)
            }
            guard !Task.isCancelled, let self else { return }
            await self.runScheduledPollPass(
                generation: generation,
                backfillSyncedWhitelist: backfillSyncedWhitelist,
                retryIndex: 0
            )
        }
    }

    // MARK: - AutoCleanEngineProtocol

    public func lastOutcome() async -> AutoCleanupOutcome? {
        lastCheckOutcome
    }

    public func pendingReceiptCount() async -> Int {
        await ledger.count()
    }

    public func hiddenMediaStats() async -> HiddenMediaStats {
        // D3-A uses PhotoKit single-prompt batch move into system "Recently Deleted" (no local hidden vault).
        .empty
    }

    public func checkEligibleNow(backfillSyncedWhitelist: Bool) async -> AutoCleanupOutcome {
        await cancelScheduledPoll()
        let generation = pollGeneration
        return await runCheckEligibleInternal(
            backfillSyncedWhitelist: backfillSyncedWhitelist,
            generation: generation,
            retryIndex: 0
        )
    }

    private func runScheduledPollPass(
        generation: UInt64,
        backfillSyncedWhitelist: Bool,
        retryIndex: Int
    ) async {
        guard !Task.isCancelled, generation == pollGeneration else { return }
        guard await preferences.isAutoCleanAfterTagEnabled() else {
            if generation == pollGeneration {
                scheduledPollTask = nil
            }
            return
        }
        _ = await runCheckEligibleInternal(
            backfillSyncedWhitelist: backfillSyncedWhitelist,
            generation: generation,
            retryIndex: retryIndex
        )
    }

    private func runCheckEligibleInternal(
        backfillSyncedWhitelist: Bool,
        generation: UInt64,
        retryIndex: Int
    ) async -> AutoCleanupOutcome {
        let snapshot = await preferences.loadSnapshot()
        guard snapshot.isConfigured && scanner.authorizationStatus().isReadable else {
            let outcome = AutoCleanupOutcome(summary: "未配置或未授权相册权限")
            publishOutcome(outcome)
            return outcome
        }

        guard !isChecking else {
            return lastCheckOutcome ?? AutoCleanupOutcome(summary: "正在核验云端清理状态...")
        }
        isChecking = true
        defer { isChecking = false }

        do {
            let whitelist = Set(snapshot.syncWhitelistFolders.filter { !MediaFormatSets.isExcludedFolderName($0) })

            if backfillSyncedWhitelist && !whitelist.isEmpty {
                await backfillReceiptsFromSyncedWhitelist(snapshot: snapshot, whitelist: whitelist)
            }

            let receipts = await ledger.allPendingReceipts()
            let allShas = Array(receipts.keys).sorted()
            if allShas.isEmpty {
                let outcome = AutoCleanupOutcome(summary: "当前没有待处理的已同步本地图片")
                publishOutcome(outcome)
                return outcome
            }

            let serverUrl = snapshot.normalizedServerUrl
            let token = snapshot.apiToken
            let requireCloud = snapshot.autoCleanRequireCloudArchive
            let includeManual = snapshot.autoCleanIncludeManual

            var eligibleSet: Set<String> = []
            var pendingReasons: [String: String] = [:]

            var batchStart = 0
            while batchStart < allShas.count {
                let batchEnd = min(batchStart + Self.cleanupCheckBatchSize, allShas.count)
                let slice = Array(allShas[batchStart..<batchEnd])
                batchStart = batchEnd

                let res = try await apiClient.checkCleanupEligible(
                    serverUrl: serverUrl,
                    token: token,
                    sha256s: slice,
                    requireColdArchived: requireCloud,
                    includeManual: includeManual
                )
                eligibleSet.formUnion(res.eligibleShas.map { $0.lowercased() })
                for (sha, reason) in res.pendingReasons {
                    pendingReasons[sha.lowercased()] = reason
                }
            }

            var readyAssetIds: [String] = []
            var readyShas: [String] = []
            var seenAssetIds: Set<String> = []
            var readyTotalBytes: Int64 = 0
            var staleShas: [String] = []
            var resolvedScannedFolders: [LocalFolderSummary]?

            for sha in allShas where eligibleSet.contains(sha.lowercased()) {
                guard let receipt = receipts[sha] else { continue }

                // Guardrail 1: Never touch an album removed from the user's active whitelist
                // (supports localized Smart Album aliases and stable collection localIdentifier).
                if !receipt.folder.isEmpty && !whitelist.isEmpty {
                    let directMatch = whitelist.contains(receipt.folder)
                        || PhotoLibraryScanner.smartAlbumAliasesMatch(name: receipt.folder, whitelist: whitelist)
                    if !directMatch {
                        if resolvedScannedFolders == nil {
                            resolvedScannedFolders = (try? await scanner.scanLocalFolders()) ?? []
                        }
                        let matchedById = (resolvedScannedFolders ?? []).contains { folder in
                            folder.name == receipt.folder
                                && !folder.identifier.isEmpty
                                && whitelist.contains(folder.identifier)
                        }
                        if !matchedById {
                            staleShas.append(sha)
                            continue
                        }
                    }
                }
                if MediaFormatSets.isExcludedFolderName(receipt.folder) {
                    staleShas.append(sha)
                    continue
                }

                // Guardrail 2 & 3: Local asset must still exist and retain unmodified stable byte size.
                let inspection = await assetCleaner.inspectLocalAsset(identifier: receipt.assetIdentifier)
                switch inspection {
                case .missing:
                    staleShas.append(sha)
                    continue
                case .present(let currentStableSize):
                    if receipt.size > 0 && currentStableSize > 0 && currentStableSize != receipt.size {
                        // Asset was edited/rewritten since upload -> never touch!
                        staleShas.append(sha)
                        continue
                    }
                    if seenAssetIds.insert(receipt.assetIdentifier).inserted {
                        readyAssetIds.append(receipt.assetIdentifier)
                        readyShas.append(sha)
                        readyTotalBytes += max(receipt.size, currentStableSize)
                    } else {
                        staleShas.append(sha)
                    }
                }
            }

            // Prune stale receipts that were never uploaded or excluded AND already gone from Photos.
            for (sha, reason) in pendingReasons where reason == "not_uploaded" || reason == "manual_tag_excluded" {
                if let receipt = receipts[sha] {
                    let inspection = await assetCleaner.inspectLocalAsset(identifier: receipt.assetIdentifier)
                    if inspection == .missing {
                        staleShas.append(sha)
                    }
                }
            }

            if !staleShas.isEmpty {
                await ledger.removeReceipts(sha256s: staleShas)
            }

            var pendingTagCount = 0
            var pendingArchiveCount = 0
            for reason in pendingReasons.values {
                if reason == "tagging_pending" {
                    pendingTagCount += 1
                } else if reason == "awaiting_cloud_archive" {
                    pendingArchiveCount += 1
                }
            }

            let summary: String
            if !readyAssetIds.isEmpty {
                let sizeLabel = ByteFormatters.formatBytes(readyTotalBytes)
                summary = "🗑️ 有 \(readyAssetIds.count) 项（约 \(sizeLabel)）已核验达标，点击一键移入系统「最近删除」"
            } else if pendingTagCount > 0 || pendingArchiveCount > 0 {
                summary = "⏳ 等待中：\(pendingTagCount) 张待打标 · \(pendingArchiveCount) 张待云盘归档"
            } else {
                summary = "✅ 已检查完毕，暂无新的可清理图片"
            }

            let outcome = AutoCleanupOutcome(
                processedCount: 0,
                hiddenCount: 0,
                deletedCount: 0,
                freedBytes: 0,
                pendingTagCount: pendingTagCount,
                pendingArchiveCount: pendingArchiveCount,
                readyAssetIdentifiers: readyAssetIds,
                readyShas: readyShas,
                readyTotalBytes: readyTotalBytes,
                summary: summary
            )
            publishOutcome(outcome)

            // Match Android LocalSyncManager.kt:1058-1065: recursively poll every 60s (capped)
            // while server tagging or cloud archive is still pending.
            if generation == pollGeneration,
               retryIndex < maxRecursivePollRetries,
               pendingTagCount > 0 || pendingArchiveCount > 0,
               await preferences.isAutoCleanAfterTagEnabled(),
               await ledger.count() > 0 {
                scheduleRecursiveRetry(generation: generation, nextRetryIndex: retryIndex + 1)
            } else if generation == pollGeneration {
                scheduledPollTask = nil
            }

            return outcome
        } catch {
            let reason = String(error.localizedDescription.prefix(48))
            let outcome = AutoCleanupOutcome(summary: "检查失败：\(reason)")
            publishOutcome(outcome)
            if generation == pollGeneration {
                scheduledPollTask = nil
            }
            return outcome
        }
    }

    public func executeBatchDeleteForReadyAssets(
        assetIdentifiers: [String],
        shas: [String]
    ) async throws -> AutoCleanupOutcome {
        let uniqueIds = deduplicatePreservingOrder(assetIdentifiers)
        guard !uniqueIds.isEmpty else {
            let emptyOutcome = AutoCleanupOutcome(summary: "暂无可清理的本地资产")
            publishOutcome(emptyOutcome)
            return emptyOutcome
        }

        let receipts = await ledger.allPendingReceipts()
        let idSet = Set(uniqueIds)
        var estimatedBytes: Int64 = 0
        var matchedShas: Set<String> = Set(shas.map { $0.lowercased() })

        for (sha, receipt) in receipts where idSet.contains(receipt.assetIdentifier) {
            estimatedBytes += max(0, receipt.size)
            matchedShas.insert(sha.lowercased())
        }

        // Single PhotoKit confirmation sheet moving the entire verified batch into "Recently Deleted".
        let deletedCount = try await assetCleaner.batchDeleteAssets(identifiers: uniqueIds)

        // Only prune receipts AFTER PhotoKit confirms batch deletion succeeded.
        if !matchedShas.isEmpty {
            await ledger.removeReceipts(sha256s: Array(matchedShas))
        }

        let summary = "🧹 已将 \(deletedCount) 项移入系统「最近删除」，预计释放 \(ByteFormatters.formatBytes(estimatedBytes))"
        if deletedCount > 0 {
            await preferences.setLastAutoCleanSummary(summary)
        }

        let outcome = AutoCleanupOutcome(
            processedCount: deletedCount,
            hiddenCount: 0,
            deletedCount: deletedCount,
            freedBytes: estimatedBytes,
            pendingTagCount: 0,
            pendingArchiveCount: 0,
            readyAssetIdentifiers: [],
            readyShas: [],
            readyTotalBytes: 0,
            summary: summary
        )
        publishOutcome(outcome)
        return outcome
    }

    // MARK: - Private Helpers

    private func publishOutcome(_ outcome: AutoCleanupOutcome) {
        lastCheckOutcome = outcome
        for continuation in outcomeSubscribers.values {
            continuation.yield(outcome)
        }
        onOutcomeUpdated?(outcome)
    }

    private func removeOutcomeSubscriber(id: UUID) {
        outcomeSubscribers.removeValue(forKey: id)
    }

    private func scheduleRecursiveRetry(generation: UInt64, nextRetryIndex: Int) {
        guard generation == pollGeneration else { return }
        let interval = recursivePollIntervalNanoseconds
        scheduledPollTask = Task { [weak self] in
            if interval > 0 {
                try? await Task.sleep(nanoseconds: interval)
            }
            guard !Task.isCancelled, let self else { return }
            await self.runScheduledPollPass(
                generation: generation,
                backfillSyncedWhitelist: false,
                retryIndex: nextRetryIndex
            )
        }
    }

    private func backfillReceiptsFromSyncedWhitelist(
        snapshot: AppPreferencesSnapshot,
        whitelist: Set<String>
    ) async {
        guard let entries = try? await scanner.queryWhitelistedEntries(
            whitelistFolders: whitelist,
            allowImages: snapshot.syncImagesEnabled,
            allowGif: snapshot.syncGifEnabled,
            allowVideo: snapshot.syncVideoEnabled,
            allowedImageExts: snapshot.syncImageFormats,
            allowedVideoExts: snapshot.syncVideoFormats
        ) else {
            return
        }

        let existingLedger = await ledger.allPendingReceipts()
        for entry in entries {
            guard !MediaFormatSets.isExcludedFolderName(entry.folder) else { continue }
            guard let sha = await syncCache.syncedSha(forEntryCacheKey: entry.cacheKey()),
                  !sha.isEmpty else {
                continue
            }
            let normalizedSha = sha.lowercased()
            if existingLedger[normalizedSha] == nil {
                let receipt = PendingCleanupEntry(
                    sha256: normalizedSha,
                    assetIdentifier: entry.assetIdentifier,
                    path: "",
                    folder: entry.folder,
                    filename: entry.filename,
                    mime: entry.mimeType,
                    size: entry.sizeBytes,
                    mtime: entry.dateModifiedSec,
                    isVideo: entry.isVideo
                )
                await ledger.upsertReceipt(receipt)
            }
        }
    }

    private func deduplicatePreservingOrder(_ items: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for item in items where !item.isEmpty {
            if seen.insert(item).inserted {
                result.append(item)
            }
        }
        return result
    }
}
