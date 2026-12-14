import CryptoKit
import Foundation
import Security

/// Structured error surfaced by `KeychainStore` for non-recoverable Keychain failures.
public enum KeychainStoreError: Error, LocalizedError, Sendable, Equatable {
    case osStatus(OSStatus, operation: String)
    case invalidUTF8Data
    case vaultPersistenceFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .osStatus(status, operation):
            "Keychain \(operation) failed (OSStatus \(status))"
        case .invalidUTF8Data:
            "Keychain item data could not be decoded as UTF-8"
        case let .vaultPersistenceFailed(detail):
            "Protected credential vault operation failed: \(detail)"
        }
    }
}

/// Internal query descriptor so Security operations can be unit-tested without macOS Keychain prompts.
struct KeychainOperationQuery: Sendable, Equatable {
    let service: String
    let account: String
    let accessGroup: String?
}

/// Internal Security.framework abstraction enabling deterministic `-34018` fallback tests.
protocol KeychainBackendProtocol: Sendable {
    func copyMatching(_ query: KeychainOperationQuery) -> (status: OSStatus, data: Data?)
    func add(_ query: KeychainOperationQuery, data: Data) -> OSStatus
    func update(_ query: KeychainOperationQuery, data: Data) -> OSStatus
    func delete(_ query: KeychainOperationQuery) -> OSStatus
}

/// Production Security.framework backend using `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`.
struct SecurityKeychainBackend: KeychainBackendProtocol {
    func copyMatching(_ query: KeychainOperationQuery) -> (status: OSStatus, data: Data?) {
        var dict = baseQuery(query)
        dict[kSecReturnData as String] = kCFBooleanTrue
        dict[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(dict as CFDictionary, &result)
        let data = result as? Data
        return (status, data)
    }

    func add(_ query: KeychainOperationQuery, data: Data) -> OSStatus {
        var dict = baseQuery(query)
        dict[kSecValueData as String] = data
        dict[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(dict as CFDictionary, nil)
    }

    func update(_ query: KeychainOperationQuery, data: Data) -> OSStatus {
        let matchQuery = baseQuery(query)
        let attributesToUpdate: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        return SecItemUpdate(matchQuery as CFDictionary, attributesToUpdate as CFDictionary)
    }

    func delete(_ query: KeychainOperationQuery) -> OSStatus {
        let dict = baseQuery(query)
        return SecItemDelete(dict as CFDictionary)
    }

    private func baseQuery(_ query: KeychainOperationQuery) -> [String: Any] {
        var dict: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: query.service,
            kSecAttrAccount as String: query.account,
        ]
        if let accessGroup = query.accessGroup, !accessGroup.isEmpty {
            dict[kSecAttrAccessGroup as String] = accessGroup
        }
        return dict
    }
}

/// Encrypted sandbox file vault used ONLY when even the app-private Keychain (`accessGroup: nil`)
/// returns `errSecMissingEntitlement (-34018)` (e.g., unsigned / linker-signed Simulator builds
/// or stripped-entitlement sideloading environments).
///
/// Guarantees:
/// - Encrypts the credential dictionary with AES-256-GCM authenticated by `service` AAD; zero
///   plaintext tokens or API keys are ever written to disk or `UserDefaults`.
/// - Persists files with `0o600` POSIX permissions, `isExcludedFromBackup = true`, and
///   `.completeFileProtectionUntilFirstUserAuthentication` on iOS.
private struct ProtectedCredentialVault: Sendable {
    let vaultFileURL: URL
    let keyFileURL: URL
    let service: String

    init(vaultFileURL: URL, service: String) {
        self.vaultFileURL = vaultFileURL
        self.keyFileURL = vaultFileURL
            .deletingLastPathComponent()
            .appendingPathComponent(".\(vaultFileURL.lastPathComponent).key", isDirectory: false)
        self.service = service
    }

    var vaultExistsOnDisk: Bool {
        FileManager.default.fileExists(atPath: vaultFileURL.path)
    }

    func read(account: String) throws -> String? {
        guard vaultExistsOnDisk else { return nil }
        let records = try loadRecords()
        return records[entryKey(account: account)]
    }

    func write(_ value: String, account: String) throws {
        var records = (try? loadRecords()) ?? [:]
        records[entryKey(account: account)] = value
        try saveRecords(records)
    }

    func delete(account: String) throws {
        guard vaultExistsOnDisk else { return }
        var records = (try? loadRecords()) ?? [:]
        guard records.removeValue(forKey: entryKey(account: account)) != nil else { return }
        if records.isEmpty {
            try? FileManager.default.removeItem(at: vaultFileURL)
        } else {
            try saveRecords(records)
        }
    }

    private func entryKey(account: String) -> String {
        "\(service)|\(account)"
    }

    private func loadRecords() throws -> [String: String] {
        guard FileManager.default.fileExists(atPath: vaultFileURL.path) else {
            return [:]
        }
        guard let key = loadExistingKey() else {
            return [:]
        }
        let combined = try Data(contentsOf: vaultFileURL)
        guard !combined.isEmpty else { return [:] }
        let sealedBox = try AES.GCM.SealedBox(combined: combined)
        let plaintext = try AES.GCM.open(
            sealedBox,
            using: derivedKey(from: key),
            authenticating: Data(service.utf8)
        )
        return try JSONDecoder().decode([String: String].self, from: plaintext)
    }

    private func saveRecords(_ records: [String: String]) throws {
        let key = try loadOrCreateKey()
        let plaintext = try JSONEncoder().encode(records)
        let sealedBox = try AES.GCM.seal(
            plaintext,
            using: derivedKey(from: key),
            authenticating: Data(service.utf8)
        )
        guard let combined = sealedBox.combined else {
            throw KeychainStoreError.vaultPersistenceFailed("AES-GCM combined representation unavailable")
        }
        try writeProtectedAtomically(combined, to: vaultFileURL)
    }

    private func loadExistingKey() -> Data? {
        guard FileManager.default.fileExists(atPath: keyFileURL.path),
              let data = try? Data(contentsOf: keyFileURL),
              data.count == 32 else {
            return nil
        }
        return data
    }

    private func loadOrCreateKey() throws -> Data {
        if let existing = loadExistingKey() {
            return existing
        }
        let freshKey = SymmetricKey(size: .bits256)
        let rawBytes = freshKey.withUnsafeBytes { Data($0) }
        try writeProtectedAtomically(rawBytes, to: keyFileURL)
        return rawBytes
    }

    private func derivedKey(from rawKeyBytes: Data) -> SymmetricKey {
        var hasher = SHA256()
        hasher.update(data: rawKeyBytes)
        hasher.update(data: Data("pm.protected_vault.v1|".utf8))
        hasher.update(data: Data(service.utf8))
        let digest = hasher.finalize()
        return SymmetricKey(data: digest)
    }

    private func writeProtectedAtomically(_ data: Data, to fileURL: URL) throws {
        let fm = FileManager.default
        let dirURL = fileURL.deletingLastPathComponent()
        try fm.createDirectory(at: dirURL, withIntermediateDirectories: true, attributes: nil)
        #if os(iOS) || os(tvOS) || os(watchOS)
        try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: fileURL, options: .atomic)
        #endif
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        var excludedURL = fileURL
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? excludedURL.setResourceValues(values)
    }
}

/// Actor-isolated Keychain credential store implementing 3-tier `-34018` (`errSecMissingEntitlement`)
/// safe fallback protection:
///
/// 1. Shared Keychain access group (`configuredAccessGroup`) when provided and entitled.
/// 2. App-private Keychain (`kSecAttrAccessGroup` omitted) if Tier 1 returns `-34018`.
/// 3. Encrypted sandbox protected file vault (`AES-256-GCM`, `0o600`, backup-excluded) if even
///    Tier 2 returns `-34018` (for example, unsigned Simulator builds without embedded entitlements
///    or stripped-entitlement sideloading environments), ensuring login tokens never silently vanish.
public actor KeychainStore: KeychainStoreProtocol {
    public static let missingEntitlementStatus: OSStatus = errSecMissingEntitlement
    public static let protectedVaultFileName = ".pm_credential_vault.bin"

    public let service: String
    public let configuredAccessGroup: String?

    /// True once a shared `accessGroup` call hit `errSecMissingEntitlement (-34018)` and fell back
    /// to the default app-private Keychain (or further to the encrypted protected file vault).
    public private(set) var didFallbackToPrivateKeychain: Bool = false

    /// True once even the app-private Keychain (`accessGroup: nil`) returned
    /// `errSecMissingEntitlement (-34018)` and credentials fell back to the encrypted file vault.
    public private(set) var didFallbackToProtectedFileVault: Bool = false

    private let backend: any KeychainBackendProtocol
    private let protectedVault: ProtectedCredentialVault?
    private let shareVaultOnPrivateFallback: Bool

    public init(
        service: String = AppGroupConstants.defaultBundleIdentifier,
        accessGroup: String? = nil,
        fallbackVaultURL: URL? = nil
    ) {
        let resolvedVaultURL = fallbackVaultURL ?? Self.defaultProtectedVaultURL(appGroupIdentifier: accessGroup)
        let hasSharedAppGroupContainer: Bool = if fallbackVaultURL == nil,
                                                  let rawGroup = accessGroup?.trimmingCharacters(in: .whitespacesAndNewlines),
                                                  !rawGroup.isEmpty {
            FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: rawGroup) != nil
        } else {
            false
        }
        self.init(
            service: service,
            accessGroup: accessGroup,
            backend: SecurityKeychainBackend(),
            fallbackVaultURL: resolvedVaultURL,
            shareVaultOnPrivateFallback: hasSharedAppGroupContainer
        )
    }

    init(
        service: String = AppGroupConstants.defaultBundleIdentifier,
        accessGroup: String? = nil,
        backend: any KeychainBackendProtocol,
        fallbackVaultURL: URL? = nil,
        shareVaultOnPrivateFallback: Bool = false
    ) {
        let cleanService = service.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedService = cleanService.isEmpty ? AppGroupConstants.defaultBundleIdentifier : cleanService
        self.service = resolvedService
        if let rawGroup = accessGroup?.trimmingCharacters(in: .whitespacesAndNewlines), !rawGroup.isEmpty {
            self.configuredAccessGroup = rawGroup
        } else {
            self.configuredAccessGroup = nil
        }
        self.backend = backend
        if let fallbackVaultURL {
            self.protectedVault = ProtectedCredentialVault(
                vaultFileURL: fallbackVaultURL,
                service: resolvedService
            )
        } else {
            self.protectedVault = nil
        }
        self.shareVaultOnPrivateFallback = shareVaultOnPrivateFallback && self.configuredAccessGroup != nil && self.protectedVault != nil
    }

    public static func defaultProtectedVaultURL(appGroupIdentifier: String? = nil) -> URL {
        StoragePaths.defaultStorageDirectory(appGroupIdentifier: appGroupIdentifier)
            .appendingPathComponent(protectedVaultFileName, isDirectory: false)
    }

    public func isUsingFallbackDefaultAccessGroup() async -> Bool {
        didFallbackToPrivateKeychain
    }

    public func isUsingProtectedFileVaultFallback() async -> Bool {
        didFallbackToProtectedFileVault
    }

    public func readString(account: String) async throws -> String? {
        let cleanAccount = account.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanAccount.isEmpty else { return nil }

        if didFallbackToProtectedFileVault, let vault = protectedVault {
            return try vault.read(account: cleanAccount)
        }

        let initialQuery = makeQuery(account: cleanAccount)
        var result = backend.copyMatching(initialQuery)

        if shouldFallbackToPrivateKeychain(status: result.status, query: initialQuery) {
            didFallbackToPrivateKeychain = true
            let privateQuery = makePrivateQuery(account: cleanAccount)
            result = backend.copyMatching(privateQuery)
        }

        if result.status == Self.missingEntitlementStatus, let vault = protectedVault {
            didFallbackToPrivateKeychain = true
            didFallbackToProtectedFileVault = true
            return try vault.read(account: cleanAccount)
        }

        if result.status == errSecItemNotFound {
            // When shared Keychain fell back to app-private Keychain on an App Group container,
            // read from the shared AES-256-GCM App Group vault without deleting it so both the
            // Main App and Keyboard Extension continue reading synchronized credentials.
            if didFallbackToPrivateKeychain, shareVaultOnPrivateFallback, let vault = protectedVault {
                if vault.vaultExistsOnDisk,
                   let sharedSecret = try? vault.read(account: cleanAccount),
                   !sharedSecret.isEmpty {
                    return sharedSecret
                }
                return nil
            }
            // Transparently migrate any prior vault-stored credential if Keychain became entitled again.
            if let vault = protectedVault,
               vault.vaultExistsOnDisk,
               let migrated = try? vault.read(account: cleanAccount),
               !migrated.isEmpty {
                let targetQuery = makeQuery(account: cleanAccount)
                if writeData(Data(migrated.utf8), query: targetQuery) == errSecSuccess {
                    try? vault.delete(account: cleanAccount)
                }
                return migrated
            }
            return nil
        }
        guard result.status == errSecSuccess else {
            throw KeychainStoreError.osStatus(result.status, operation: "read")
        }
        guard let data = result.data else {
            return nil
        }
        guard let string = String(data: data, encoding: .utf8) else {
            throw KeychainStoreError.invalidUTF8Data
        }
        return string
    }

    public func writeString(_ value: String, account: String) async throws {
        let cleanAccount = account.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanAccount.isEmpty else { return }

        if didFallbackToProtectedFileVault, let vault = protectedVault {
            try vault.write(value, account: cleanAccount)
            return
        }

        let data = Data(value.utf8)
        let initialQuery = makeQuery(account: cleanAccount)
        var status = writeData(data, query: initialQuery)

        if shouldFallbackToPrivateKeychain(status: status, query: initialQuery) {
            didFallbackToPrivateKeychain = true
            let privateQuery = makePrivateQuery(account: cleanAccount)
            status = writeData(data, query: privateQuery)
        }

        if status == Self.missingEntitlementStatus, let vault = protectedVault {
            didFallbackToPrivateKeychain = true
            didFallbackToProtectedFileVault = true
            try vault.write(value, account: cleanAccount)
            return
        }

        guard status == errSecSuccess else {
            throw KeychainStoreError.osStatus(status, operation: "write")
        }

        if let vault = protectedVault {
            if didFallbackToPrivateKeychain && shareVaultOnPrivateFallback {
                // Mirror encrypted secret into the shared App Group vault so the Keyboard Extension
                // can read credentials even when kSecAttrAccessGroup hits -34018 on sideloaded builds.
                try? vault.write(value, account: cleanAccount)
            } else if vault.vaultExistsOnDisk {
                try? vault.delete(account: cleanAccount)
            }
        }
    }

    public func delete(account: String) async throws {
        let cleanAccount = account.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanAccount.isEmpty else { return }

        if didFallbackToProtectedFileVault, let vault = protectedVault {
            try vault.delete(account: cleanAccount)
            return
        }

        let initialQuery = makeQuery(account: cleanAccount)
        var status = backend.delete(initialQuery)

        if shouldFallbackToPrivateKeychain(status: status, query: initialQuery) {
            didFallbackToPrivateKeychain = true
            let privateQuery = makePrivateQuery(account: cleanAccount)
            status = backend.delete(privateQuery)
        }

        if status == Self.missingEntitlementStatus, let vault = protectedVault {
            didFallbackToPrivateKeychain = true
            didFallbackToProtectedFileVault = true
            try vault.delete(account: cleanAccount)
            return
        }

        if status == errSecItemNotFound || status == errSecSuccess {
            if let vault = protectedVault, vault.vaultExistsOnDisk {
                try? vault.delete(account: cleanAccount)
            }
            return
        }
        throw KeychainStoreError.osStatus(status, operation: "delete")
    }

    // MARK: - Private Helpers

    private var activeAccessGroup: String? {
        didFallbackToPrivateKeychain ? nil : configuredAccessGroup
    }

    private func makeQuery(account: String) -> KeychainOperationQuery {
        KeychainOperationQuery(
            service: service,
            account: account,
            accessGroup: activeAccessGroup
        )
    }

    private func makePrivateQuery(account: String) -> KeychainOperationQuery {
        KeychainOperationQuery(
            service: service,
            account: account,
            accessGroup: nil
        )
    }

    private func shouldFallbackToPrivateKeychain(status: OSStatus, query: KeychainOperationQuery) -> Bool {
        status == Self.missingEntitlementStatus && query.accessGroup != nil
    }

    private func writeData(_ data: Data, query: KeychainOperationQuery) -> OSStatus {
        let addStatus = backend.add(query, data: data)
        if addStatus == errSecDuplicateItem {
            return backend.update(query, data: data)
        }
        return addStatus
    }
}
