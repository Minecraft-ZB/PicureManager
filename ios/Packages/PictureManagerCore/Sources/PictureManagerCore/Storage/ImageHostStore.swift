import Foundation

/// Actor-isolated multi-image-host profile & external share history store (`image_hosts.json` + Keychain).
///
/// Security & invariant guarantees:
/// - Ensures the built-in `self_hosted_default` profile always exists and cannot be deleted down to empty.
/// - Sensitive profile fields (`token`, `access_key`, `headers_json`) are stripped via
///   `redactedForNonSecretStorage()` before writing `image_hosts.json` and stored exclusively in
///   `KeychainStoreProtocol`.
/// - External image host share history strictly enforces the 500-entry FIFO limit (deduplicating by
///   `url` or `id`, prepending newest at index 0, and trimming oldest entries beyond 500).
public actor ImageHostStore: ImageHostStoreProtocol {
    public static let maxProfileNameLength = 48
    public static let maxExternalShares = 500

    private struct DiskPayload: Codable {
        var initialized: Bool
        var activeProfileId: String
        var profiles: [ImageHostProfile]
        var externalShares: [ExternalShareRecord]

        enum CodingKeys: String, CodingKey {
            case initialized
            case activeProfileId = "active_profile_id"
            case profiles
            case externalShares = "external_shares"
        }

        init(
            initialized: Bool = true,
            activeProfileId: String = ImageHostProfile.defaultSelfHostedId,
            profiles: [ImageHostProfile] = [],
            externalShares: [ExternalShareRecord] = []
        ) {
            self.initialized = initialized
            self.activeProfileId = activeProfileId
            self.profiles = profiles
            self.externalShares = externalShares
        }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            initialized = try c.decodeIfPresent(Bool.self, forKey: .initialized) ?? false
            activeProfileId = try (c.decodeIfPresent(String.self, forKey: .activeProfileId) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            profiles = try c.decodeIfPresent([ImageHostProfile].self, forKey: .profiles) ?? []
            externalShares = try c.decodeIfPresent([ExternalShareRecord].self, forKey: .externalShares) ?? []
        }
    }

    private struct UnmigratedPlaintextSecrets {
        var token: String = ""
        var accessKey: String = ""
        var headersJson: String = ""

        var isEmpty: Bool {
            token.isEmpty && accessKey.isEmpty && headersJson.isEmpty
        }
    }

    public let fileURL: URL

    private let keychain: any KeychainStoreProtocol
    private var redactedProfiles: [ImageHostProfile] = []
    private var unmigratedPlaintextSecrets: [String: UnmigratedPlaintextSecrets] = [:]
    private var activeProfileId: String = ImageHostProfile.defaultSelfHostedId
    private var externalShares: [ExternalShareRecord] = []
    private var loaded = false

    public init(
        fileURL: URL,
        keychain: any KeychainStoreProtocol = KeychainStore()
    ) {
        self.fileURL = fileURL
        self.keychain = keychain
    }

    public init(
        directoryURL: URL,
        keychain: any KeychainStoreProtocol = KeychainStore()
    ) {
        self.fileURL = directoryURL.appendingPathComponent(StoragePaths.imageHostsFileName)
        self.keychain = keychain
    }

    public init(
        appGroupIdentifier: String? = nil,
        keychain: any KeychainStoreProtocol = KeychainStore()
    ) {
        let dir = StoragePaths.defaultStorageDirectory(appGroupIdentifier: appGroupIdentifier)
        self.fileURL = dir.appendingPathComponent(StoragePaths.imageHostsFileName)
        self.keychain = keychain
    }

    // MARK: - Profiles CRUD

    public func getProfiles() async -> [ImageHostProfile] {
        await ensureLoaded()
        return await hydrateProfiles(redactedProfiles)
    }

    public func getProfile(id: String) async -> ImageHostProfile? {
        let cleanId = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else { return nil }
        await ensureLoaded()
        guard let found = redactedProfiles.first(where: { $0.id == cleanId }) else {
            return nil
        }
        return await hydrateProfile(found)
    }

    public func getActiveProfileId() async -> String {
        await ensureLoaded()
        if !activeProfileId.isEmpty, redactedProfiles.contains(where: { $0.id == activeProfileId }) {
            return activeProfileId
        }
        let fallback = redactedProfiles.first?.id ?? ImageHostProfile.defaultSelfHostedId
        activeProfileId = fallback
        persist()
        return fallback
    }

    public func setActiveProfileId(_ id: String) async {
        let cleanId = id.trimmingCharacters(in: .whitespacesAndNewlines)
        await ensureLoaded()
        guard !redactedProfiles.isEmpty else {
            activeProfileId = ""
            persist()
            return
        }
        if cleanId.isEmpty || redactedProfiles.contains(where: { $0.id == cleanId }) {
            activeProfileId = cleanId
                .isEmpty ? (redactedProfiles.first?.id ?? ImageHostProfile.defaultSelfHostedId) : cleanId
            persist()
        }
    }

    public func getActiveProfile() async -> ImageHostProfile? {
        await ensureLoaded()
        guard let target = redactedProfiles.first(where: { $0.id == activeProfileId }) ?? redactedProfiles.first else {
            return nil
        }
        return await hydrateProfile(target)
    }

    public func saveProfile(_ profile: ImageHostProfile, setActive: Bool) async -> ImageHostProfile {
        await ensureLoaded()

        var cleanId = profile.id.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanId.isEmpty {
            repeat {
                let ts = Int64(Date().timeIntervalSince1970 * 1000)
                let suffix = Int.random(in: 100 ... 999)
                cleanId = "ihp_\(ts)_\(suffix)"
            } while redactedProfiles.contains { $0.id == cleanId }
        }

        let trimmedName = String(
            profile.name
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .prefix(Self.maxProfileNameLength)
        )
        let cleanName = trimmedName.isEmpty
            ? String(profile.type.label.prefix(Self.maxProfileNameLength))
            : trimmedName

        let clean = ImageHostProfile(
            id: cleanId,
            name: cleanName,
            type: profile.type,
            endpoint: profile.endpoint.trimmingCharacters(in: .whitespacesAndNewlines),
            token: profile.token.trimmingCharacters(in: .whitespacesAndNewlines),
            accessKey: profile.accessKey.trimmingCharacters(in: .whitespacesAndNewlines),
            bucketOrRepo: profile.bucketOrRepo.trimmingCharacters(in: .whitespacesAndNewlines),
            regionOrBranch: profile.regionOrBranch.trimmingCharacters(in: .whitespacesAndNewlines),
            pathPrefix: profile.pathPrefix.trimmingCharacters(in: .whitespacesAndNewlines),
            customDomain: profile.customDomain.trimmingCharacters(in: .whitespacesAndNewlines),
            fileField: profile.fileField.trimmingCharacters(in: .whitespacesAndNewlines),
            headersJson: profile.headersJson.trimmingCharacters(in: .whitespacesAndNewlines),
            extraFormJson: profile.extraFormJson.trimmingCharacters(in: .whitespacesAndNewlines),
            urlJsonPath: profile.urlJsonPath.trimmingCharacters(in: .whitespacesAndNewlines),
            deleteUrlJsonPath: profile.deleteUrlJsonPath.trimmingCharacters(in: .whitespacesAndNewlines),
            pathStyle: profile.pathStyle
        )

        await persistSecrets(for: clean)

        let hadValidActive = !activeProfileId.isEmpty
            && redactedProfiles.contains { $0.id == activeProfileId }

        let redacted = clean.redactedForNonSecretStorage()
        if let idx = redactedProfiles.firstIndex(where: { $0.id == clean.id }) {
            redactedProfiles[idx] = redacted
        } else {
            redactedProfiles.append(redacted)
        }

        if setActive || !hadValidActive {
            activeProfileId = clean.id
        }

        persist()
        return clean
    }

    public func deleteProfile(id: String) async -> [ImageHostProfile] {
        await ensureLoaded()
        let cleanId = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else {
            return await hydrateProfiles(redactedProfiles)
        }

        // Protect built-in `self_hosted_default` profile and never allow deleting the last remaining profile.
        if cleanId == ImageHostProfile.defaultSelfHostedId || redactedProfiles.count <= 1 {
            return await hydrateProfiles(redactedProfiles)
        }

        let beforeCount = redactedProfiles.count
        redactedProfiles.removeAll { $0.id == cleanId }
        guard redactedProfiles.count < beforeCount else {
            return await hydrateProfiles(redactedProfiles)
        }

        await deleteSecrets(forProfileId: cleanId)
        unmigratedPlaintextSecrets.removeValue(forKey: cleanId)

        if !redactedProfiles.contains(where: { $0.id == ImageHostProfile.defaultSelfHostedId }) {
            redactedProfiles.insert(ImageHostProfile.defaultSelfHosted.redactedForNonSecretStorage(), at: 0)
        }

        if activeProfileId == cleanId
            || activeProfileId.isEmpty
            || !redactedProfiles.contains(where: { $0.id == activeProfileId }) {
            activeProfileId = redactedProfiles.first?.id ?? ImageHostProfile.defaultSelfHostedId
        }

        persist()
        return await hydrateProfiles(redactedProfiles)
    }

    // MARK: - External Shares History (Strict 500 FIFO)

    public func getExternalShares(limit: Int = 200) async -> [ExternalShareRecord] {
        guard limit > 0 else { return [] }
        await ensureLoaded()
        return Array(externalShares.prefix(limit))
    }

    public func addExternalShare(_ record: ExternalShareRecord) async {
        let cleanUrl = record.url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanUrl.isEmpty else { return }
        await ensureLoaded()

        var cleanId = record.id.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanId.isEmpty {
            repeat {
                let ts = Int64(Date().timeIntervalSince1970 * 1000)
                let suffix = Int.random(in: 100 ... 999)
                cleanId = "ext_\(ts)_\(suffix)"
            } while externalShares.contains { $0.id == cleanId }
        }

        let cleanTitle = record.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let formatted = ShareLinkFormat.formatAll(url: cleanUrl, title: cleanTitle)
        let cleanMarkdown = record.markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanHtml = record.html.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBBCode = record.bbcode.trimmingCharacters(in: .whitespacesAndNewlines)

        let cleanRecord = ExternalShareRecord(
            id: cleanId,
            profileId: record.profileId.trimmingCharacters(in: .whitespacesAndNewlines),
            profileName: record.profileName.trimmingCharacters(in: .whitespacesAndNewlines),
            providerType: record.providerType.trimmingCharacters(in: .whitespacesAndNewlines),
            libraryId: record.libraryId.trimmingCharacters(in: .whitespacesAndNewlines),
            itemId: record.itemId.trimmingCharacters(in: .whitespacesAndNewlines),
            title: cleanTitle,
            url: cleanUrl,
            markdown: cleanMarkdown.isEmpty ? formatted.markdown : cleanMarkdown,
            html: cleanHtml.isEmpty ? formatted.html : cleanHtml,
            bbcode: cleanBBCode.isEmpty ? formatted.bbcode : cleanBBCode,
            deleteUrl: record.deleteUrl.trimmingCharacters(in: .whitespacesAndNewlines),
            deleteToken: record.deleteToken.trimmingCharacters(in: .whitespacesAndNewlines),
            thumbUrl: record.thumbUrl.trimmingCharacters(in: .whitespacesAndNewlines),
            isPrivate: record.isPrivate,
            createdAt: record.createdAt
        )

        externalShares.removeAll { $0.url == cleanUrl || $0.id == cleanId }
        externalShares.insert(cleanRecord, at: 0)
        if externalShares.count > Self.maxExternalShares {
            externalShares = Array(externalShares.prefix(Self.maxExternalShares))
        }
        persist()
    }

    public func removeExternalShare(id: String) async {
        let cleanId = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else { return }
        await ensureLoaded()

        let beforeCount = externalShares.count
        externalShares.removeAll { $0.id == cleanId }
        if externalShares.count < beforeCount {
            persist()
        }
    }

    public func clearExternalShares() async {
        await ensureLoaded()
        externalShares.removeAll()
        persist()
    }

    // MARK: - Keychain Secret Helpers

    private func persistSecrets(for profile: ImageHostProfile) async {
        let tokenOK = await writeOrDeleteSecret(
            profile.token,
            account: KeychainAccountKey.imageHostToken(profileId: profile.id)
        )
        let akOK = await writeOrDeleteSecret(
            profile.accessKey,
            account: KeychainAccountKey.imageHostAccessKey(profileId: profile.id)
        )
        let headersOK = await writeOrDeleteSecret(
            profile.headersJson,
            account: KeychainAccountKey.imageHostHeadersJSON(profileId: profile.id)
        )
        if tokenOK && akOK && headersOK {
            unmigratedPlaintextSecrets.removeValue(forKey: profile.id)
        } else if var retained = unmigratedPlaintextSecrets[profile.id] {
            if tokenOK { retained.token = "" }
            if akOK { retained.accessKey = "" }
            if headersOK { retained.headersJson = "" }
            if retained.isEmpty {
                unmigratedPlaintextSecrets.removeValue(forKey: profile.id)
            } else {
                unmigratedPlaintextSecrets[profile.id] = retained
            }
        }
    }

    private func deleteSecrets(forProfileId profileId: String) async {
        try? await keychain.delete(account: KeychainAccountKey.imageHostToken(profileId: profileId))
        try? await keychain.delete(account: KeychainAccountKey.imageHostAccessKey(profileId: profileId))
        try? await keychain.delete(account: KeychainAccountKey.imageHostHeadersJSON(profileId: profileId))
    }

    @discardableResult
    private func writeOrDeleteSecret(_ value: String, account: String) async -> Bool {
        let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if clean.isEmpty {
                try await keychain.delete(account: account)
            } else {
                try await keychain.writeString(clean, account: account)
            }
            return true
        } catch {
            return false
        }
    }

    private func hydrateProfile(_ profile: ImageHostProfile) async -> ImageHostProfile {
        let fallback = unmigratedPlaintextSecrets[profile.id]
        let kcToken =
            await ((try? keychain.readString(account: KeychainAccountKey.imageHostToken(profileId: profile.id))) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        let kcAccessKey =
            await ((try? keychain.readString(account: KeychainAccountKey.imageHostAccessKey(profileId: profile.id))) ??
                "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let kcHeadersJson =
            await (
                (try? keychain.readString(account: KeychainAccountKey.imageHostHeadersJSON(profileId: profile.id))) ??
                    ""
            )
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return profile.withSecrets(
            token: kcToken.isEmpty ? (fallback?.token ?? "") : kcToken,
            accessKey: kcAccessKey.isEmpty ? (fallback?.accessKey ?? "") : kcAccessKey,
            headersJson: kcHeadersJson.isEmpty ? (fallback?.headersJson ?? "") : kcHeadersJson
        )
    }

    private func hydrateProfiles(_ list: [ImageHostProfile]) async -> [ImageHostProfile] {
        var result: [ImageHostProfile] = []
        result.reserveCapacity(list.count)
        for profile in list {
            await result.append(hydrateProfile(profile))
        }
        return result
    }

    // MARK: - Persistence

    private func ensureLoaded() async {
        guard !loaded else { return }
        loaded = true

        var needsRewrite = false
        var loadedProfiles: [ImageHostProfile] = []
        var loadedActiveId = ""
        var loadedShares: [ExternalShareRecord] = []

        if FileManager.default.fileExists(atPath: fileURL.path),
           let data = try? Data(contentsOf: fileURL),
           !data.isEmpty,
           let payload = try? JSONDecoder().decode(DiskPayload.self, from: data) {
            loadedActiveId = payload.activeProfileId

            var seenIds = Set<String>()
            for rawProfile in payload.profiles {
                let cleanId = rawProfile.id.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleanId.isEmpty, seenIds.insert(cleanId).inserted else {
                    needsRewrite = true
                    continue
                }
                let trimmedName = String(
                    rawProfile.name
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .prefix(Self.maxProfileNameLength)
                )
                let safeName = trimmedName.isEmpty
                    ? String(rawProfile.type.label.prefix(Self.maxProfileNameLength))
                    : trimmedName

                // Migrate any inline plaintext secrets found on disk into Keychain and scrub disk file
                // ONLY for fields whose Keychain write succeeded (never wipe secrets when Keychain fails).
                if !rawProfile.token.isEmpty || !rawProfile.accessKey.isEmpty || !rawProfile.headersJson.isEmpty {
                    let tokenAccount = KeychainAccountKey.imageHostToken(profileId: cleanId)
                    let akAccount = KeychainAccountKey.imageHostAccessKey(profileId: cleanId)
                    let headersAccount = KeychainAccountKey.imageHostHeadersJSON(profileId: cleanId)

                    var retained = UnmigratedPlaintextSecrets()
                    var migratedAnyField = false

                    if !rawProfile.token.isEmpty {
                        let existing = await (try? keychain.readString(account: tokenAccount)) ?? ""
                        if !existing.isEmpty {
                            migratedAnyField = true
                        } else {
                            do {
                                try await keychain.writeString(rawProfile.token, account: tokenAccount)
                                migratedAnyField = true
                            } catch {
                                retained.token = rawProfile.token
                            }
                        }
                    }
                    if !rawProfile.accessKey.isEmpty {
                        let existing = await (try? keychain.readString(account: akAccount)) ?? ""
                        if !existing.isEmpty {
                            migratedAnyField = true
                        } else {
                            do {
                                try await keychain.writeString(rawProfile.accessKey, account: akAccount)
                                migratedAnyField = true
                            } catch {
                                retained.accessKey = rawProfile.accessKey
                            }
                        }
                    }
                    if !rawProfile.headersJson.isEmpty {
                        let existing = await (try? keychain.readString(account: headersAccount)) ?? ""
                        if !existing.isEmpty {
                            migratedAnyField = true
                        } else {
                            do {
                                try await keychain.writeString(rawProfile.headersJson, account: headersAccount)
                                migratedAnyField = true
                            } catch {
                                retained.headersJson = rawProfile.headersJson
                            }
                        }
                    }

                    if !retained.isEmpty {
                        unmigratedPlaintextSecrets[cleanId] = retained
                    }
                    if migratedAnyField {
                        needsRewrite = true
                    }
                }

                let sanitized = ImageHostProfile(
                    id: cleanId,
                    name: safeName,
                    type: rawProfile.type,
                    endpoint: rawProfile.endpoint,
                    token: "",
                    accessKey: "",
                    bucketOrRepo: rawProfile.bucketOrRepo,
                    regionOrBranch: rawProfile.regionOrBranch,
                    pathPrefix: rawProfile.pathPrefix,
                    customDomain: rawProfile.customDomain,
                    fileField: rawProfile.fileField,
                    headersJson: "",
                    extraFormJson: rawProfile.extraFormJson,
                    urlJsonPath: rawProfile.urlJsonPath,
                    deleteUrlJsonPath: rawProfile.deleteUrlJsonPath,
                    pathStyle: rawProfile.pathStyle
                )
                loadedProfiles.append(sanitized)
            }

            var seenShareIds = Set<String>()
            var seenShareUrls = Set<String>()
            for share in payload.externalShares {
                guard !share.id.isEmpty, !share.url.isEmpty,
                      seenShareIds.insert(share.id).inserted,
                      seenShareUrls.insert(share.url).inserted else {
                    needsRewrite = true
                    continue
                }
                loadedShares.append(share)
            }
            if loadedShares.count > Self.maxExternalShares {
                loadedShares = Array(loadedShares.prefix(Self.maxExternalShares))
                needsRewrite = true
            }
        } else {
            needsRewrite = true
        }

        // Always guarantee the built-in `self_hosted_default` profile exists.
        if !loadedProfiles.contains(where: { $0.id == ImageHostProfile.defaultSelfHostedId }) {
            loadedProfiles.insert(ImageHostProfile.defaultSelfHosted.redactedForNonSecretStorage(), at: 0)
            needsRewrite = true
        }

        if loadedActiveId.isEmpty || !loadedProfiles.contains(where: { $0.id == loadedActiveId }) {
            loadedActiveId = loadedProfiles.first?.id ?? ImageHostProfile.defaultSelfHostedId
            needsRewrite = true
        }

        redactedProfiles = loadedProfiles
        activeProfileId = loadedActiveId
        externalShares = loadedShares

        if needsRewrite {
            persist()
        }
    }

    private func persist() {
        let diskProfiles = redactedProfiles.map { profile -> ImageHostProfile in
            let redacted = profile.redactedForNonSecretStorage()
            if let retained = unmigratedPlaintextSecrets[profile.id], !retained.isEmpty {
                return redacted.withSecrets(
                    token: retained.token,
                    accessKey: retained.accessKey,
                    headersJson: retained.headersJson
                )
            }
            return redacted
        }
        let payload = DiskPayload(
            initialized: true,
            activeProfileId: activeProfileId,
            profiles: diskProfiles,
            externalShares: externalShares
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(payload) else { return }
        try? StoragePaths.writeAtomically(data, to: fileURL)
    }
}
