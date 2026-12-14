import Foundation

/// Actor-isolated ledger for Channel A temporary assets written to the `QuBaoBaoSend` Photos album (D4-A).
/// Persisted atomically to `temp_send_ledger.json` so users can inspect counts and clear all temporary
/// send assets in a single PhotoKit batch prompt.
public actor TempSendLedgerStore: TempSendLedgerProtocol {
    private struct DiskPayload: Codable {
        var entries: [TempSendEntry]
    }

    public let fileURL: URL

    private var entries: [TempSendEntry] = []
    private var loaded = false

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public init(directoryURL: URL) {
        self.fileURL = directoryURL.appendingPathComponent(StoragePaths.tempSendLedgerFileName)
    }

    public init(appGroupIdentifier: String? = nil) {
        let dir = StoragePaths.defaultStorageDirectory(appGroupIdentifier: appGroupIdentifier)
        self.fileURL = dir.appendingPathComponent(StoragePaths.tempSendLedgerFileName)
    }

    public func allEntries() async -> [TempSendEntry] {
        ensureLoaded()
        return entries
    }

    public func addEntries(_ newEntries: [TempSendEntry]) async {
        guard !newEntries.isEmpty else { return }
        ensureLoaded()

        var changed = false
        for rawEntry in newEntries {
            let cleanId = rawEntry.assetIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanId.isEmpty else { continue }

            let cleanEntry = TempSendEntry(
                assetIdentifier: cleanId,
                filename: rawEntry.filename.trimmingCharacters(in: .whitespacesAndNewlines),
                isVideo: rawEntry.isVideo,
                sizeBytes: max(0, rawEntry.sizeBytes),
                createdAtMs: rawEntry.createdAtMs
            )

            if let existingIndex = entries.firstIndex(where: { $0.assetIdentifier == cleanId }) {
                entries[existingIndex] = cleanEntry
            } else {
                entries.append(cleanEntry)
            }
            changed = true
        }

        if changed {
            persist()
        }
    }

    public func removeEntries(assetIdentifiers: [String]) async {
        guard !assetIdentifiers.isEmpty else { return }
        ensureLoaded()

        let targets = Set(
            assetIdentifiers
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        )
        guard !targets.isEmpty else { return }

        let beforeCount = entries.count
        entries.removeAll { targets.contains($0.assetIdentifier) }
        if entries.count < beforeCount {
            persist()
        }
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

    /// Returns all tracked `PHAsset.localIdentifier` values for one-tap batch PhotoKit cleanup.
    public func allAssetIdentifiers() async -> [String] {
        ensureLoaded()
        return entries.map(\.assetIdentifier)
    }

    /// Returns the total byte footprint of all tracked temporary send assets.
    public func totalBytes() async -> Int64 {
        ensureLoaded()
        return entries.reduce(into: Int64(0)) { partial, entry in
            partial += max(0, entry.sizeBytes)
        }
    }

    // MARK: - Persistence

    private func ensureLoaded() {
        guard !loaded else { return }
        loaded = true

        guard FileManager.default.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL),
              !data.isEmpty else {
            entries = []
            return
        }

        let decoder = JSONDecoder()
        let rawList: [TempSendEntry]
        if let wrapped = try? decoder.decode(DiskPayload.self, from: data) {
            rawList = wrapped.entries
        } else if let direct = try? decoder.decode([TempSendEntry].self, from: data) {
            rawList = direct
        } else {
            entries = []
            return
        }

        var seen = Set<String>()
        var deduplicated: [TempSendEntry] = []
        deduplicated.reserveCapacity(rawList.count)
        for entry in rawList {
            let cleanId = entry.assetIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanId.isEmpty, seen.insert(cleanId).inserted else { continue }
            deduplicated.append(
                TempSendEntry(
                    assetIdentifier: cleanId,
                    filename: entry.filename.trimmingCharacters(in: .whitespacesAndNewlines),
                    isVideo: entry.isVideo,
                    sizeBytes: max(0, entry.sizeBytes),
                    createdAtMs: entry.createdAtMs
                )
            )
        }
        entries = deduplicated
    }

    private func persist() {
        let payload = DiskPayload(entries: entries)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(payload) else { return }
        try? StoragePaths.writeAtomically(data, to: fileURL)
    }
}
