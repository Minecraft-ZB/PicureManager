import Foundation

/// Actor-isolated local sync deduplication cache persisted atomically to `sync_cache.json`.
///
/// Key format: `<sortedTargetLibIdsCsv>|<PHAsset.localIdentifier>|<stableSize>|<modificationDateSec>`.
/// Value format: 64-character lowercase SHA-256 hex digest.
public actor SyncCacheStore: SyncCacheStoreProtocol {
    public let fileURL: URL

    private var entries: [String: String] = [:]
    private var loaded = false

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public init(directoryURL: URL) {
        self.fileURL = directoryURL.appendingPathComponent(StoragePaths.syncCacheFileName)
    }

    public init(appGroupIdentifier: String? = nil) {
        let dir = StoragePaths.defaultStorageDirectory(appGroupIdentifier: appGroupIdentifier)
        self.fileURL = dir.appendingPathComponent(StoragePaths.syncCacheFileName)
    }

    public func isSynced(scopedKey: String) async -> Bool {
        ensureLoaded()
        let cleanKey = scopedKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else { return false }
        return entries[cleanKey] != nil
    }

    public func syncedSha(forEntryCacheKey entryCacheKey: String) async -> String? {
        ensureLoaded()
        let cleanSuffixKey = entryCacheKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanSuffixKey.isEmpty else { return nil }
        let suffix = "|\(cleanSuffixKey)"

        for key in entries.keys.sorted() where key.hasSuffix(suffix) {
            if let rawSha = entries[key] {
                let sha = rawSha.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if sha.count == 64 {
                    return sha
                }
            }
        }
        return nil
    }

    public func markSynced(scopedKey: String, sha256: String) async {
        ensureLoaded()
        let cleanKey = scopedKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSha = sha256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleanKey.isEmpty, !cleanSha.isEmpty else { return }

        entries[cleanKey] = cleanSha
        persist()
    }

    public func clearAll() async {
        loaded = true
        entries.removeAll()
        persist()
    }

    public func count() async -> Int {
        ensureLoaded()
        return entries.count
    }

    /// Returns a snapshot copy of all cached `(scopedKey -> sha256)` entries.
    public func allEntries() async -> [String: String] {
        ensureLoaded()
        return entries
    }

    // MARK: - Persistence

    private func ensureLoaded() {
        guard !loaded else { return }
        loaded = true

        guard FileManager.default.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL),
              !data.isEmpty else {
            entries = [:]
            return
        }

        if let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            var clean: [String: String] = [:]
            clean.reserveCapacity(decoded.count)
            for (key, value) in decoded {
                let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
                let trimmedVal = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if !trimmedKey.isEmpty, !trimmedVal.isEmpty {
                    clean[trimmedKey] = trimmedVal
                }
            }
            entries = clean
        } else {
            entries = [:]
        }
    }

    private func persist() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(entries) else { return }
        try? StoragePaths.writeAtomically(data, to: fileURL)
    }
}
