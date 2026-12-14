import Foundation

/// Aggregated statistics for pending post-tagging cleanup receipts in `AutoCleanLedgerStore`.
public struct AutoCleanLedgerSummary: Sendable, Codable, Equatable, Hashable {
    public let totalCount: Int
    public let imageCount: Int
    public let videoCount: Int
    public let totalBytes: Int64

    public init(
        totalCount: Int = 0,
        imageCount: Int = 0,
        videoCount: Int = 0,
        totalBytes: Int64 = 0
    ) {
        self.totalCount = totalCount
        self.imageCount = imageCount
        self.videoCount = videoCount
        self.totalBytes = totalBytes
    }

    public static let empty = AutoCleanLedgerSummary()
}

/// Actor-isolated post-tagging cleanup receipt ledger persisted atomically to `autoclean_ledger.json`.
///
/// Keyed by 64-character lowercase `sha256` matching Android `Prefs.kt` (`pending_cleanup_json`).
public actor AutoCleanLedgerStore: AutoCleanLedgerProtocol {
    private struct DiskPayload: Codable {
        var pendingCleanup: [String: PendingCleanupEntry]

        enum CodingKeys: String, CodingKey {
            case pendingCleanup = "pending_cleanup"
        }
    }

    public let fileURL: URL

    private var receipts: [String: PendingCleanupEntry] = [:]
    private var loaded = false

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public init(directoryURL: URL) {
        self.fileURL = directoryURL.appendingPathComponent(StoragePaths.autoCleanLedgerFileName)
    }

    public init(appGroupIdentifier: String? = nil) {
        let dir = StoragePaths.defaultStorageDirectory(appGroupIdentifier: appGroupIdentifier)
        self.fileURL = dir.appendingPathComponent(StoragePaths.autoCleanLedgerFileName)
    }

    public func allPendingReceipts() async -> [String: PendingCleanupEntry] {
        ensureLoaded()
        return receipts
    }

    public func upsertReceipt(_ entry: PendingCleanupEntry) async {
        ensureLoaded()
        let cleanSha = entry.sha256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard cleanSha.count == 64 else { return }

        let normalized = PendingCleanupEntry(
            sha256: cleanSha,
            assetIdentifier: entry.assetIdentifier.trimmingCharacters(in: .whitespacesAndNewlines),
            path: entry.path.trimmingCharacters(in: .whitespacesAndNewlines),
            folder: entry.folder.trimmingCharacters(in: .whitespacesAndNewlines),
            filename: entry.filename.trimmingCharacters(in: .whitespacesAndNewlines),
            mime: entry.mime.trimmingCharacters(in: .whitespacesAndNewlines),
            size: max(0, entry.size),
            mtime: entry.mtime,
            isVideo: entry.isVideo,
            addedMs: entry.addedMs
        )
        receipts[cleanSha] = normalized
        persist()
    }

    public func removeReceipts(sha256s: [String]) async {
        guard !sha256s.isEmpty else { return }
        ensureLoaded()

        var removedAny = false
        for rawSha in sha256s {
            let cleanSha = rawSha.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if receipts.removeValue(forKey: cleanSha) != nil {
                removedAny = true
            }
        }
        if removedAny {
            persist()
        }
    }

    public func count() async -> Int {
        ensureLoaded()
        return receipts.count
    }

    public func clearAll() async {
        loaded = true
        receipts.removeAll()
        persist()
    }

    /// Returns the pending verification queue ordered oldest-first by `addedMs`, tie-breaking by `sha256`.
    public func pendingQueue() async -> [PendingCleanupEntry] {
        ensureLoaded()
        return receipts.values.sorted { lhs, rhs in
            if lhs.addedMs != rhs.addedMs {
                return lhs.addedMs < rhs.addedMs
            }
            return lhs.sha256 < rhs.sha256
        }
    }

    /// Looks up a single pending receipt by its 64-character SHA-256 digest.
    public func receipt(forSha256 sha256: String) async -> PendingCleanupEntry? {
        ensureLoaded()
        let cleanSha = sha256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard cleanSha.count == 64 else { return nil }
        return receipts[cleanSha]
    }

    /// Computes aggregate counts (images / videos) and total bytes of all pending cleanup receipts.
    public func summary() async -> AutoCleanLedgerSummary {
        ensureLoaded()
        var imageCount = 0
        var videoCount = 0
        var totalBytes: Int64 = 0
        for entry in receipts.values {
            if entry.isVideo {
                videoCount += 1
            } else {
                imageCount += 1
            }
            totalBytes += max(0, entry.size)
        }
        return AutoCleanLedgerSummary(
            totalCount: receipts.count,
            imageCount: imageCount,
            videoCount: videoCount,
            totalBytes: totalBytes
        )
    }

    // MARK: - Persistence

    private func ensureLoaded() {
        guard !loaded else { return }
        loaded = true

        guard FileManager.default.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL),
              !data.isEmpty else {
            receipts = [:]
            return
        }

        let decoder = JSONDecoder()
        let rawMap: [String: PendingCleanupEntry]
        if let wrapped = try? decoder.decode(DiskPayload.self, from: data) {
            rawMap = wrapped.pendingCleanup
        } else if let direct = try? decoder.decode([String: PendingCleanupEntry].self, from: data) {
            rawMap = direct
        } else {
            receipts = [:]
            return
        }

        var normalized: [String: PendingCleanupEntry] = [:]
        normalized.reserveCapacity(rawMap.count)
        for (rawKey, entry) in rawMap {
            let keySha = rawKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let entrySha = entry.sha256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let finalSha = entrySha.count == 64 ? entrySha : keySha
            guard finalSha.count == 64 else { continue }
            normalized[finalSha] = PendingCleanupEntry(
                sha256: finalSha,
                assetIdentifier: entry.assetIdentifier,
                path: entry.path,
                folder: entry.folder,
                filename: entry.filename,
                mime: entry.mime,
                size: max(0, entry.size),
                mtime: entry.mtime,
                isVideo: entry.isVideo,
                addedMs: entry.addedMs
            )
        }
        receipts = normalized
    }

    private func persist() {
        let payload = DiskPayload(pendingCleanup: receipts)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(payload) else { return }
        try? StoragePaths.writeAtomically(data, to: fileURL)
    }
}
