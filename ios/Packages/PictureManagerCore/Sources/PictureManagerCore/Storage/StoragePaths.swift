import Foundation

/// Resolves default on-disk persistence and cache locations for `PictureManagerCore`.
/// Prefers the shared App Group container (`group.<bundleId>`) when available so the Main App
/// and Keyboard Extension share preferences and metadata cleanly, falling back to process-local
/// `Application Support` / `Caches` / `UserDefaults.standard` when unsigned or outside an App Group.
public enum StoragePaths {
    public static let appFolderName = "PictureManager"
    public static let syncCacheFileName = "sync_cache.json"
    public static let autoCleanLedgerFileName = "autoclean_ledger.json"
    public static let tempSendLedgerFileName = "temp_send_ledger.json"
    public static let imageHostsFileName = "image_hosts.json"

    /// Derives the default App Group identifier from the active process bundle identifier.
    public static func defaultAppGroupIdentifier(
        bundleIdentifier: String? = Bundle.main.bundleIdentifier
    ) -> String {
        let resolvedBundleId: String = if let raw = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
                                          !raw.isEmpty {
            raw
        } else {
            AppGroupConstants.defaultBundleIdentifier
        }
        return AppGroupConstants.appGroupIdentifier(bundleIdentifier: resolvedBundleId)
    }

    /// Resolves the `Application Support/PictureManager` directory, preferring the App Group container.
    public static func defaultStorageDirectory(
        appGroupIdentifier: String? = nil
    ) -> URL {
        let fileManager = FileManager.default
        if let groupId = normalizedAppGroupIdentifier(appGroupIdentifier),
           let groupURL = fileManager.containerURL(forSecurityApplicationGroupIdentifier: groupId) {
            return groupURL
                .appendingPathComponent("Library", isDirectory: true)
                .appendingPathComponent("Application Support", isDirectory: true)
                .appendingPathComponent(appFolderName, isDirectory: true)
        }
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        return appSupport.appendingPathComponent(appFolderName, isDirectory: true)
    }

    /// Resolves the `Caches/PictureManager` directory, preferring the App Group container when requested.
    public static func defaultCachesDirectory(
        appGroupIdentifier: String? = nil
    ) -> URL {
        let fileManager = FileManager.default
        if let groupId = normalizedAppGroupIdentifier(appGroupIdentifier),
           let groupURL = fileManager.containerURL(forSecurityApplicationGroupIdentifier: groupId) {
            return groupURL
                .appendingPathComponent("Library", isDirectory: true)
                .appendingPathComponent("Caches", isDirectory: true)
                .appendingPathComponent(appFolderName, isDirectory: true)
        }
        let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        return caches.appendingPathComponent(appFolderName, isDirectory: true)
    }

    /// Resolves `UserDefaults`, preferring the App Group suite and safely falling back to `.standard`.
    public static func defaultUserDefaults(
        appGroupIdentifier: String? = nil
    ) -> UserDefaults {
        if let groupId = normalizedAppGroupIdentifier(appGroupIdentifier),
           let suite = UserDefaults(suiteName: groupId) {
            return suite
        }
        return .standard
    }

    /// Atomically writes `data` to `fileURL`, creating missing parent directories as needed.
    public static func writeAtomically(_ data: Data, to fileURL: URL) throws {
        let directoryURL = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true,
            attributes: nil
        )
        try data.write(to: fileURL, options: .atomic)
    }

    private static func normalizedAppGroupIdentifier(_ explicit: String?) -> String? {
        if let explicit {
            let trimmed = explicit.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return defaultAppGroupIdentifier()
    }
}
