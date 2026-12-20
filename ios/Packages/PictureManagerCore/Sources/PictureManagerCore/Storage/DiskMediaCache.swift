import Foundation

/// Logical storage buckets under `Caches/PictureManager/` managed by `DiskMediaCache`.
public enum MediaCacheCategory: String, Sendable, CaseIterable, Hashable {
    case thumbnail = "thumbs"
    case preview = "previews"
    case original = "originals"
    case share
}

/// Standard memory and disk budgets for Main App vs. Custom Keyboard Extension (§4.6).
public enum MediaCacheBudget {
    /// Main App in-memory media cache budget (`24 MiB`, aligned with Android LRU budget).
    public static let mainAppMemoryLimitBytes: Int = 24 * 1024 * 1024
    /// Keyboard Extension strict in-memory budget (`8 MiB` to stay under Jetsam 40–70 MB cap).
    public static let keyboardExtensionMemoryLimitBytes: Int = 8 * 1024 * 1024
    /// Default Main App on-disk cache cap (`512 MiB`).
    public static let defaultDiskLimitBytes: Int64 = 512 * 1024 * 1024
    /// Default Keyboard Extension on-disk cache cap (`64 MiB`).
    public static let keyboardExtensionDiskLimitBytes: Int64 = 64 * 1024 * 1024
}

/// Snapshot of disk and memory utilization reported by `DiskMediaCache`.
public struct DiskMediaCacheStats: Sendable, Equatable, Hashable {
    public let diskBytes: Int64
    public let diskFileCount: Int
    public let memoryBytes: Int
    public let memoryItemCount: Int
    public let bytesByCategory: [MediaCacheCategory: Int64]

    public init(
        diskBytes: Int64 = 0,
        diskFileCount: Int = 0,
        memoryBytes: Int = 0,
        memoryItemCount: Int = 0,
        bytesByCategory: [MediaCacheCategory: Int64] = [:]
    ) {
        self.diskBytes = diskBytes
        self.diskFileCount = diskFileCount
        self.memoryBytes = memoryBytes
        self.memoryItemCount = memoryItemCount
        self.bytesByCategory = bytesByCategory
    }
}

/// Actor-isolated disk + in-memory LRU media cache for thumbnails, 2048px previews, originals, and share files.
///
/// Design properties:
/// - Zero `UIKit` imports (`APPLICATION_EXTENSION_API_ONLY = YES`).
/// - Atomic disk writes (`.atomic`) with deterministic FNV-1a hashed filenames preserving file extensions.
/// - Deterministic LRU eviction for both memory (default `24 MiB` Main App / `8 MiB` Keyboard Extension)
///   and disk (`Caches/PictureManager/`).
public actor DiskMediaCache {
    private struct MemoryEntry {
        let data: Data
        let cost: Int
        var accessSequence: UInt64
    }

    private struct DiskFileRecord {
        let url: URL
        let standardizedPath: String
        let category: MediaCacheCategory
        let sizeBytes: Int64
        let modificationDate: Date
        let accessSequence: UInt64?
    }

    public let rootDirectoryURL: URL
    public private(set) var memoryLimitBytes: Int
    public private(set) var diskLimitBytes: Int64

    private var memoryEntries: [String: MemoryEntry] = [:]
    private var currentMemoryBytes: Int = 0
    private var memorySequenceCounter: UInt64 = 0

    private var diskAccessSequence: [String: UInt64] = [:]
    private var diskSequenceCounter: UInt64 = 0

    public init(
        directoryURL: URL? = nil,
        memoryLimitBytes: Int = MediaCacheBudget.mainAppMemoryLimitBytes,
        diskLimitBytes: Int64 = MediaCacheBudget.defaultDiskLimitBytes
    ) {
        self.rootDirectoryURL = directoryURL ?? StoragePaths.defaultCachesDirectory()
        self.memoryLimitBytes = max(0, memoryLimitBytes)
        self.diskLimitBytes = max(0, diskLimitBytes)
    }

    /// Convenience factory with Main App budgets (`24 MiB` RAM / `512 MiB` Disk).
    public static func mainApp(directoryURL: URL? = nil) -> DiskMediaCache {
        DiskMediaCache(
            directoryURL: directoryURL,
            memoryLimitBytes: MediaCacheBudget.mainAppMemoryLimitBytes,
            diskLimitBytes: MediaCacheBudget.defaultDiskLimitBytes
        )
    }

    /// Convenience factory with Keyboard Extension budgets (`8 MiB` RAM / `64 MiB` Disk).
    public static func keyboardExtension(directoryURL: URL? = nil) -> DiskMediaCache {
        DiskMediaCache(
            directoryURL: directoryURL,
            memoryLimitBytes: MediaCacheBudget.keyboardExtensionMemoryLimitBytes,
            diskLimitBytes: MediaCacheBudget.keyboardExtensionDiskLimitBytes
        )
    }

    // MARK: - Limits Configuration

    public func updateLimits(memoryLimitBytes: Int? = nil, diskLimitBytes: Int64? = nil) {
        if let memoryLimitBytes {
            self.memoryLimitBytes = max(0, memoryLimitBytes)
            evictMemoryIfNeeded()
        }
        if let diskLimitBytes {
            self.diskLimitBytes = max(0, diskLimitBytes)
            _ = trimDiskCache(toMaxBytes: self.diskLimitBytes)
        }
    }

    // MARK: - File URL Lookup

    /// Returns the deterministic cache file URL for `(key, category, fileExtension)` (file may not yet exist).
    public func fileURL(
        forKey key: String,
        category: MediaCacheCategory,
        fileExtension: String = ""
    ) -> URL {
        let categoryDir = categoryDirectoryURL(for: category)
        let filename = cacheFilename(forKey: key, fileExtension: fileExtension)
        return categoryDir.appendingPathComponent(filename, isDirectory: false)
    }

    /// Returns the on-disk file URL if the cached file currently exists and is non-empty,
    /// refreshing its LRU access metadata.
    public func existingFileURL(
        forKey key: String,
        category: MediaCacheCategory,
        fileExtension: String = ""
    ) -> URL? {
        guard let url = resolveExistingFileURL(forKey: key, category: category, fileExtension: fileExtension) else {
            return nil
        }
        touchDiskAccess(at: url)
        return url
    }

    // MARK: - Read & Write Operations

    /// Reads cached bytes from the in-memory LRU cache only (does not touch disk).
    public func memoryData(forKey key: String, category: MediaCacheCategory) -> Data? {
        let compositeKey = memoryCacheKey(forKey: key, category: category)
        guard var entry = memoryEntries[compositeKey] else { return nil }
        memorySequenceCounter &+= 1
        entry.accessSequence = memorySequenceCounter
        memoryEntries[compositeKey] = entry
        return entry.data
    }

    /// Inserts bytes into the in-memory LRU cache only, evicting least-recently-used items above `memoryLimitBytes`.
    public func storeInMemoryOnly(_ data: Data, forKey key: String, category: MediaCacheCategory) {
        insertMemory(data, forKey: key, category: category)
    }

    /// Reads cached bytes, checking in-memory LRU first and falling back to on-disk cache.
    /// On a disk hit, touches LRU metadata and promotes the payload into memory if it fits `memoryLimitBytes`.
    public func data(
        forKey key: String,
        category: MediaCacheCategory,
        fileExtension: String = "",
        promoteToMemory: Bool = true
    ) -> Data? {
        if let cached = memoryData(forKey: key, category: category) {
            return cached
        }
        guard let diskURL = resolveExistingFileURL(forKey: key, category: category, fileExtension: fileExtension),
              let data = try? Data(contentsOf: diskURL),
              !data.isEmpty else {
            return nil
        }
        touchDiskAccess(at: diskURL)
        if promoteToMemory {
            insertMemory(data, forKey: key, category: category)
        }
        return data
    }

    /// Atomically writes `data` to disk cache (and optionally memory cache), then enforces disk & memory LRU limits.
    @discardableResult
    public func store(
        _ data: Data,
        forKey key: String,
        category: MediaCacheCategory,
        fileExtension: String = "",
        cacheInMemory: Bool = true,
        minValidBytes: Int = 0
    ) throws -> URL {
        guard data.count >= minValidBytes else {
            throw APIError.fileReadFailed("Cached payload size (\(data.count)B) is below minimum (\(minValidBytes)B)")
        }

        let targetURL = fileURL(forKey: key, category: category, fileExtension: fileExtension)
        try StoragePaths.writeAtomically(data, to: targetURL)
        touchDiskAccess(at: targetURL)

        if cacheInMemory {
            insertMemory(data, forKey: key, category: category)
        }

        _ = trimDiskCache(
            toMaxBytes: diskLimitBytes,
            excludingStandardizedPath: targetURL.standardizedFileURL.path
        )
        return targetURL
    }

    /// Imports an existing temporary file into the disk cache atomically without loading it into RAM.
    @discardableResult
    public func importFile(
        from sourceURL: URL,
        forKey key: String,
        category: MediaCacheCategory,
        fileExtension: String = "",
        moveSource: Bool = false
    ) throws -> URL {
        let fm = FileManager.default
        let targetURL = fileURL(forKey: key, category: category, fileExtension: fileExtension)
        let dirURL = targetURL.deletingLastPathComponent()
        try fm.createDirectory(at: dirURL, withIntermediateDirectories: true, attributes: nil)

        let stagingURL = dirURL.appendingPathComponent(".\(UUID().uuidString).tmp", isDirectory: false)
        defer {
            if fm.fileExists(atPath: stagingURL.path) {
                try? fm.removeItem(at: stagingURL)
            }
        }

        if moveSource {
            try fm.moveItem(at: sourceURL, to: stagingURL)
        } else {
            try fm.copyItem(at: sourceURL, to: stagingURL)
        }

        if fm.fileExists(atPath: targetURL.path) {
            _ = try fm.replaceItemAt(targetURL, withItemAt: stagingURL)
        } else {
            try fm.moveItem(at: stagingURL, to: targetURL)
        }

        touchDiskAccess(at: targetURL)
        _ = trimDiskCache(
            toMaxBytes: diskLimitBytes,
            excludingStandardizedPath: targetURL.standardizedFileURL.path
        )
        return targetURL
    }

    // MARK: - Eviction & Removal

    public func remove(
        forKey key: String,
        category: MediaCacheCategory,
        fileExtension: String = ""
    ) {
        let compositeKey = memoryCacheKey(forKey: key, category: category)
        if let removed = memoryEntries.removeValue(forKey: compositeKey) {
            currentMemoryBytes = max(0, currentMemoryBytes - removed.cost)
        }

        if let diskURL = resolveExistingFileURL(forKey: key, category: category, fileExtension: fileExtension) {
            let stdPath = diskURL.standardizedFileURL.path
            diskAccessSequence.removeValue(forKey: stdPath)
            try? FileManager.default.removeItem(at: diskURL)
        }
    }

    /// Immediately clears the in-memory cache (e.g. on `didReceiveMemoryWarning()`).
    public func clearMemoryCache() {
        memoryEntries.removeAll()
        currentMemoryBytes = 0
    }

    /// Clears on-disk cache files for a specific category, or all categories if `category` is `nil`.
    public func clearDiskCache(category: MediaCacheCategory? = nil) {
        let fm = FileManager.default
        let targets = category.map { [$0] } ?? MediaCacheCategory.allCases
        for cat in targets {
            let dirURL = categoryDirectoryURL(for: cat)
            if fm.fileExists(atPath: dirURL.path) {
                try? fm.removeItem(at: dirURL)
            }
            let prefix = dirURL.standardizedFileURL.path
            diskAccessSequence = diskAccessSequence.filter { !$0.key.hasPrefix(prefix) }
        }
    }

    /// Clears both in-memory and on-disk caches completely.
    public func clearAll() {
        clearMemoryCache()
        clearDiskCache(category: nil)
    }

    /// Evicts least-recently-used on-disk files until total disk usage is at or below `maxBytes`.
    /// Files matching `excludingStandardizedPath` are protected from eviction (e.g. a newly imported >512 MiB file).
    /// Returns the number of evicted files.
    @discardableResult
    public func trimDiskCache(
        toMaxBytes maxBytes: Int64? = nil,
        excludingStandardizedPath: String? = nil
    ) -> Int {
        let limit = max(0, maxBytes ?? diskLimitBytes)
        let records = collectDiskFileRecords()
        var totalBytes = records.reduce(into: Int64(0)) { partial, rec in
            partial += rec.sizeBytes
        }
        guard totalBytes > limit else { return 0 }

        // Sort oldest / least-recently-used first.
        let sorted = records.sorted { lhs, rhs in
            switch (lhs.accessSequence, rhs.accessSequence) {
            case let (lSeq?, rSeq?):
                if lSeq != rSeq { return lSeq < rSeq }
            case (nil, _?):
                return true
            case (_?, nil):
                return false
            case (nil, nil):
                break
            }
            if lhs.modificationDate != rhs.modificationDate {
                return lhs.modificationDate < rhs.modificationDate
            }
            return lhs.standardizedPath < rhs.standardizedPath
        }

        let fm = FileManager.default
        var evictedCount = 0
        for record in sorted {
            guard totalBytes > limit else { break }
            if let excluded = excludingStandardizedPath, record.standardizedPath == excluded {
                continue
            }
            do {
                try fm.removeItem(at: record.url)
                diskAccessSequence.removeValue(forKey: record.standardizedPath)
                totalBytes = max(0, totalBytes - record.sizeBytes)
                evictedCount += 1
            } catch {
                continue
            }
        }
        return evictedCount
    }

    // MARK: - Statistics

    public func totalDiskBytes(category: MediaCacheCategory? = nil) -> Int64 {
        let records = collectDiskFileRecords(category: category)
        return records.reduce(into: Int64(0)) { partial, rec in
            partial += rec.sizeBytes
        }
    }

    public func totalMemoryBytes() -> Int {
        currentMemoryBytes
    }

    public func stats() -> DiskMediaCacheStats {
        let records = collectDiskFileRecords()
        var byCategory: [MediaCacheCategory: Int64] = [:]
        var totalDisk: Int64 = 0
        for rec in records {
            totalDisk += rec.sizeBytes
            byCategory[rec.category, default: 0] += rec.sizeBytes
        }
        return DiskMediaCacheStats(
            diskBytes: totalDisk,
            diskFileCount: records.count,
            memoryBytes: currentMemoryBytes,
            memoryItemCount: memoryEntries.count,
            bytesByCategory: byCategory
        )
    }

    // MARK: - Private Helpers

    private func categoryDirectoryURL(for category: MediaCacheCategory) -> URL {
        rootDirectoryURL.appendingPathComponent(category.rawValue, isDirectory: true)
    }

    private func memoryCacheKey(forKey key: String, category: MediaCacheCategory) -> String {
        "\(category.rawValue)|\(key)"
    }

    private func insertMemory(_ data: Data, forKey key: String, category: MediaCacheCategory) {
        let compositeKey = memoryCacheKey(forKey: key, category: category)
        if let existing = memoryEntries.removeValue(forKey: compositeKey) {
            currentMemoryBytes = max(0, currentMemoryBytes - existing.cost)
        }

        let cost = data.count
        guard memoryLimitBytes > 0, cost > 0, cost <= memoryLimitBytes else {
            return
        }

        while currentMemoryBytes + cost > memoryLimitBytes, !memoryEntries.isEmpty {
            guard let oldestKey = memoryEntries.min(by: { $0.value.accessSequence < $1.value.accessSequence })?.key,
                  let evicted = memoryEntries.removeValue(forKey: oldestKey) else {
                break
            }
            currentMemoryBytes = max(0, currentMemoryBytes - evicted.cost)
        }

        memorySequenceCounter &+= 1
        memoryEntries[compositeKey] = MemoryEntry(
            data: data,
            cost: cost,
            accessSequence: memorySequenceCounter
        )
        currentMemoryBytes += cost
    }

    private func evictMemoryIfNeeded() {
        while currentMemoryBytes > memoryLimitBytes, !memoryEntries.isEmpty {
            guard let oldestKey = memoryEntries.min(by: { $0.value.accessSequence < $1.value.accessSequence })?.key,
                  let evicted = memoryEntries.removeValue(forKey: oldestKey) else {
                break
            }
            currentMemoryBytes = max(0, currentMemoryBytes - evicted.cost)
        }
    }

    private func resolveExistingFileURL(
        forKey key: String,
        category: MediaCacheCategory,
        fileExtension: String
    ) -> URL? {
        let fm = FileManager.default
        let exactURL = fileURL(forKey: key, category: category, fileExtension: fileExtension)
        if isNonEmptyRegularFile(at: exactURL, fileManager: fm) {
            return exactURL
        }

        // If caller omitted fileExtension, check for a file matching `<baseName>.<ext>` in the same category.
        let cleanExt = sanitizeExtension(fileExtension)
        guard cleanExt.isEmpty else { return nil }

        let baseName = cacheBaseName(forKey: key)
        let prefix = "\(baseName)."
        let dirURL = categoryDirectoryURL(for: category)
        guard let children = try? fm.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        for candidate in children where candidate.lastPathComponent.hasPrefix(prefix) {
            if !candidate.lastPathComponent.hasSuffix(".tmp"),
               isNonEmptyRegularFile(at: candidate, fileManager: fm) {
                return candidate
            }
        }
        return nil
    }

    private func isNonEmptyRegularFile(at url: URL, fileManager: FileManager) -> Bool {
        guard fileManager.fileExists(atPath: url.path),
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true,
              let size = values.fileSize,
              size > 0 else {
            return false
        }
        return true
    }

    private func touchDiskAccess(at url: URL) {
        diskSequenceCounter &+= 1
        diskAccessSequence[url.standardizedFileURL.path] = diskSequenceCounter
        try? FileManager.default.setAttributes(
            [.modificationDate: Date()],
            ofItemAtPath: url.path
        )
    }

    private func collectDiskFileRecords(category: MediaCacheCategory? = nil) -> [DiskFileRecord] {
        let fm = FileManager.default
        let categories = category.map { [$0] } ?? MediaCacheCategory.allCases
        var records: [DiskFileRecord] = []

        for cat in categories {
            let dirURL = categoryDirectoryURL(for: cat)
            guard let children = try? fm.contentsOfDirectory(
                at: dirURL,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }

            for child in children {
                let name = child.lastPathComponent
                if name.hasSuffix(".tmp") { continue }
                guard let values = try? child.resourceValues(
                    forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
                ), values.isRegularFile == true else {
                    continue
                }
                let size = Int64(values.fileSize ?? 0)
                let mtime = values.contentModificationDate ?? .distantPast
                let stdPath = child.standardizedFileURL.path
                records.append(
                    DiskFileRecord(
                        url: child,
                        standardizedPath: stdPath,
                        category: cat,
                        sizeBytes: max(0, size),
                        modificationDate: mtime,
                        accessSequence: diskAccessSequence[stdPath]
                    )
                )
            }
        }
        return records
    }

    private func cacheBaseName(forKey key: String) -> String {
        let hashHex = Self.fnv1a64Hex(key)
        let allowedScalars = key.unicodeScalars.filter { scalar in
            (scalar >= "a" && scalar <= "z")
                || (scalar >= "A" && scalar <= "Z")
                || (scalar >= "0" && scalar <= "9")
                || scalar == "_"
                || scalar == "-"
        }
        let prefix = String(String.UnicodeScalarView(allowedScalars).prefix(32))
        return prefix.isEmpty ? "item_\(hashHex)" : "\(prefix)_\(hashHex)"
    }

    private func cacheFilename(forKey key: String, fileExtension: String) -> String {
        let base = cacheBaseName(forKey: key)
        let ext = sanitizeExtension(fileExtension)
        return ext.isEmpty ? base : "\(base).\(ext)"
    }

    private func sanitizeExtension(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let withoutDot = trimmed.hasPrefix(".") ? String(trimmed.dropFirst()) : trimmed
        let filtered = withoutDot.unicodeScalars.filter { scalar in
            (scalar >= "a" && scalar <= "z") || (scalar >= "0" && scalar <= "9")
        }
        return String(String.UnicodeScalarView(filtered).prefix(12))
    }

    /// Deterministic 64-bit FNV-1a hex hash (stable across processes and OS versions).
    private static func fnv1a64Hex(_ input: String) -> String {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in input.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return String(format: "%016llx", hash)
    }
}
