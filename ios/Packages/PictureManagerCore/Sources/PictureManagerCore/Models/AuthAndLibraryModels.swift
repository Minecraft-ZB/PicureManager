import Foundation

/// Health check response from `GET /health`.
public struct HealthStatus: Sendable, Codable, Hashable {
    public let status: String
    public let version: String
    public let loadedAt: String
    public let sampleActive: Int
    public let privateActive: Int
    public let maxUploadBytes: Int64
    public let singleUploadMaxBytes: Int64
    public let coldBridgeConfigured: Bool
    public let publicImageHostConfigured: Bool

    public init(
        status: String = "ok",
        version: String = "",
        loadedAt: String = "",
        sampleActive: Int = 0,
        privateActive: Int = 0,
        maxUploadBytes: Int64 = MediaFormatSets.maxUploadBytes,
        singleUploadMaxBytes: Int64 = 128 * 1024 * 1024,
        coldBridgeConfigured: Bool = false,
        publicImageHostConfigured: Bool = false
    ) {
        self.status = status
        self.version = version
        self.loadedAt = loadedAt
        self.sampleActive = sampleActive
        self.privateActive = privateActive
        self.maxUploadBytes = maxUploadBytes
        self.singleUploadMaxBytes = singleUploadMaxBytes
        self.coldBridgeConfigured = coldBridgeConfigured
        self.publicImageHostConfigured = publicImageHostConfigured
    }

    public enum CodingKeys: String, CodingKey {
        case status
        case version
        case loadedAt = "loaded_at"
        case sampleActive = "sample_active"
        case privateActive = "private_active"
        case maxUploadBytes = "max_upload_bytes"
        case singleUploadMaxBytes = "single_upload_max_bytes"
        case coldBridgeConfigured = "cold_bridge_configured"
        case publicImageHostConfigured = "public_image_host_configured"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? ""
        version = try c.decodeIfPresent(String.self, forKey: .version) ?? ""
        loadedAt = try c.decodeIfPresent(String.self, forKey: .loadedAt) ?? ""
        sampleActive = try c.decodeIfPresent(Int.self, forKey: .sampleActive) ?? 0
        privateActive = try c.decodeIfPresent(Int.self, forKey: .privateActive) ?? 0
        maxUploadBytes = try c.decodeIfPresent(Int64.self, forKey: .maxUploadBytes) ?? MediaFormatSets.maxUploadBytes
        singleUploadMaxBytes = try c.decodeIfPresent(Int64.self, forKey: .singleUploadMaxBytes) ?? (128 * 1024 * 1024)
        coldBridgeConfigured = try c.decodeIfPresent(Bool.self, forKey: .coldBridgeConfigured) ?? false
        publicImageHostConfigured = try c.decodeIfPresent(Bool.self, forKey: .publicImageHostConfigured) ?? false
    }
}

/// User identity and quota profile returned by `GET /api/auth/me` and auth endpoints.
public struct UserProfile: Sendable, Codable, Hashable {
    public let userId: String
    public let email: String
    public let emailBound: Bool
    public let displayName: String
    public let role: String
    public let isOwner: Bool
    public let canAccessPrivate: Bool
    public let authType: String
    public let totalItems: Int
    public let quotaMaxItems: Int
    public let enabledLibraryCount: Int
    public let totalLibraryCount: Int
    public let uploadLibraryCount: Int
    public let uploadLibraryIds: [String]
    public let uploadLibraryNames: [String]
    public let uploadLibraryId: String
    public let uploadLibraryName: String
    public let trashCount: Int
    public let trashRetentionDays: Int
    public let usedBytes: Int64
    public let quotaMaxBytes: Int64

    public init(
        userId: String = "owner",
        email: String = "",
        emailBound: Bool = false,
        displayName: String = "",
        role: String = "user",
        isOwner: Bool = false,
        canAccessPrivate: Bool = false,
        authType: String = "",
        totalItems: Int = 0,
        quotaMaxItems: Int = 0,
        enabledLibraryCount: Int = 0,
        totalLibraryCount: Int = 0,
        uploadLibraryCount: Int = 0,
        uploadLibraryIds: [String] = [],
        uploadLibraryNames: [String] = [],
        uploadLibraryId: String = "",
        uploadLibraryName: String = "",
        trashCount: Int = 0,
        trashRetentionDays: Int = 30,
        usedBytes: Int64 = 0,
        quotaMaxBytes: Int64 = 0
    ) {
        self.userId = userId
        self.email = email
        self.emailBound = emailBound
        self.displayName = displayName
        self.role = role
        self.isOwner = isOwner
        self.canAccessPrivate = canAccessPrivate
        self.authType = authType
        self.totalItems = totalItems
        self.quotaMaxItems = quotaMaxItems
        self.enabledLibraryCount = enabledLibraryCount
        self.totalLibraryCount = totalLibraryCount
        self.uploadLibraryCount = uploadLibraryCount
        self.uploadLibraryIds = uploadLibraryIds
        self.uploadLibraryNames = uploadLibraryNames
        self.uploadLibraryId = uploadLibraryId
        self.uploadLibraryName = uploadLibraryName
        self.trashCount = trashCount
        self.trashRetentionDays = trashRetentionDays
        self.usedBytes = usedBytes
        self.quotaMaxBytes = quotaMaxBytes
    }

    public var isStaff: Bool {
        role.lowercased() == "staff"
    }

    public enum CodingKeys: String, CodingKey {
        case userId = "user_id"
        case email
        case emailBound = "email_bound"
        case displayName = "display_name"
        case role
        case isOwner = "is_owner"
        case canAccessPrivate = "can_access_private"
        case authType = "auth_type"
        case totalItems = "total_items"
        case quotaMaxItems = "quota_max_items"
        case enabledLibraryCount = "enabled_library_count"
        case totalLibraryCount = "total_library_count"
        case uploadLibraryCount = "upload_library_count"
        case uploadLibraryIds = "upload_library_ids"
        case uploadLibraryNames = "upload_library_names"
        case uploadLibraryId = "upload_library_id"
        case uploadLibraryName = "upload_library_name"
        case trashCount = "trash_count"
        case trashRetentionDays = "trash_retention_days"
        case usedBytes = "used_bytes"
        case quotaMaxBytes = "quota_max_bytes"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        userId = try c.decodeIfPresent(String.self, forKey: .userId) ?? "owner"
        email = try c.decodeIfPresent(String.self, forKey: .email) ?? ""
        emailBound = try c.decodeIfPresent(Bool.self, forKey: .emailBound) ?? !email.isEmpty
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? ""
        role = try c.decodeIfPresent(String.self, forKey: .role) ?? "user"
        isOwner = try c.decodeIfPresent(Bool.self, forKey: .isOwner) ?? false
        canAccessPrivate = try c.decodeIfPresent(Bool.self, forKey: .canAccessPrivate) ?? false
        authType = try c.decodeIfPresent(String.self, forKey: .authType) ?? ""
        totalItems = try c.decodeIfPresent(Int.self, forKey: .totalItems) ?? 0
        quotaMaxItems = try c.decodeIfPresent(Int.self, forKey: .quotaMaxItems) ?? 0
        enabledLibraryCount = try c.decodeIfPresent(Int.self, forKey: .enabledLibraryCount) ?? 0
        totalLibraryCount = try c.decodeIfPresent(Int.self, forKey: .totalLibraryCount) ?? 0
        uploadLibraryCount = try c.decodeIfPresent(Int.self, forKey: .uploadLibraryCount) ?? 0
        uploadLibraryIds = try c.decodeIfPresent([String].self, forKey: .uploadLibraryIds) ?? []
        uploadLibraryNames = try c.decodeIfPresent([String].self, forKey: .uploadLibraryNames) ?? []
        uploadLibraryId = try c.decodeIfPresent(String.self, forKey: .uploadLibraryId) ?? ""
        uploadLibraryName = try c.decodeIfPresent(String.self, forKey: .uploadLibraryName) ?? ""
        trashCount = try c.decodeIfPresent(Int.self, forKey: .trashCount) ?? 0
        trashRetentionDays = try c.decodeIfPresent(Int.self, forKey: .trashRetentionDays) ?? 30
        usedBytes = try c.decodeIfPresent(Int64.self, forKey: .usedBytes) ?? 0
        quotaMaxBytes = try c.decodeIfPresent(Int64.self, forKey: .quotaMaxBytes) ?? 0
    }
}

/// Login / register / bind-email response payload.
public struct AuthResult: Sendable, Codable, Hashable {
    public let token: String
    public let user: UserProfile

    public init(token: String, user: UserProfile) {
        self.token = token
        self.user = user
    }
}

/// Brand item count returned inside `StatsResponse.topBrands`.
public struct TopBrandCount: Sendable, Codable, Hashable {
    public let brand: String
    public let count: Int

    public init(brand: String, count: Int) {
        self.brand = brand
        self.count = count
    }
}

/// Summary statistics returned by `GET /api/stats`.
/// Note: `canAccessPrivate` here reflects `auth.canAccessPrivate && privateActive > 0`.
public struct StatsResponse: Sendable, Codable, Hashable {
    public let loadedAt: String
    public let totalActive: Int
    public let sampleActive: Int
    public let privateActive: Int
    public let canAccessPrivate: Bool
    public let folderCount: Int
    public let topBrands: [TopBrandCount]
    public let userId: String
    public let email: String
    public let emailBound: Bool
    public let displayName: String
    public let role: String
    public let isOwner: Bool
    public let usedBytes: Int64
    public let quotaMaxBytes: Int64
    public let quotaMaxItems: Int
    public let enabledLibraryCount: Int
    public let totalLibraryCount: Int
    public let uploadLibraryCount: Int
    public let uploadLibraryIds: [String]
    public let uploadLibraryNames: [String]
    public let uploadLibraryId: String
    public let uploadLibraryName: String
    public let trashCount: Int
    public let trashRetentionDays: Int

    public init(
        loadedAt: String = "",
        totalActive: Int = 0,
        sampleActive: Int = 0,
        privateActive: Int = 0,
        canAccessPrivate: Bool = false,
        folderCount: Int = 0,
        topBrands: [TopBrandCount] = [],
        userId: String = "owner",
        email: String = "",
        emailBound: Bool = false,
        displayName: String = "",
        role: String = "",
        isOwner: Bool = false,
        usedBytes: Int64 = 0,
        quotaMaxBytes: Int64 = 0,
        quotaMaxItems: Int = 0,
        enabledLibraryCount: Int = 0,
        totalLibraryCount: Int = 0,
        uploadLibraryCount: Int = 0,
        uploadLibraryIds: [String] = [],
        uploadLibraryNames: [String] = [],
        uploadLibraryId: String = "",
        uploadLibraryName: String = "",
        trashCount: Int = 0,
        trashRetentionDays: Int = 30
    ) {
        self.loadedAt = loadedAt
        self.totalActive = totalActive
        self.sampleActive = sampleActive
        self.privateActive = privateActive
        self.canAccessPrivate = canAccessPrivate
        self.folderCount = folderCount
        self.topBrands = topBrands
        self.userId = userId
        self.email = email
        self.emailBound = emailBound
        self.displayName = displayName
        self.role = role
        self.isOwner = isOwner
        self.usedBytes = usedBytes
        self.quotaMaxBytes = quotaMaxBytes
        self.quotaMaxItems = quotaMaxItems
        self.enabledLibraryCount = enabledLibraryCount
        self.totalLibraryCount = totalLibraryCount
        self.uploadLibraryCount = uploadLibraryCount
        self.uploadLibraryIds = uploadLibraryIds
        self.uploadLibraryNames = uploadLibraryNames
        self.uploadLibraryId = uploadLibraryId
        self.uploadLibraryName = uploadLibraryName
        self.trashCount = trashCount
        self.trashRetentionDays = trashRetentionDays
    }

    public enum CodingKeys: String, CodingKey {
        case loadedAt = "loaded_at"
        case totalActive = "total_active"
        case sampleActive = "sample_active"
        case privateActive = "private_active"
        case canAccessPrivate = "can_access_private"
        case folderCount = "folder_count"
        case topBrands = "top_brands"
        case userId = "user_id"
        case email
        case emailBound = "email_bound"
        case displayName = "display_name"
        case role
        case isOwner = "is_owner"
        case usedBytes = "used_bytes"
        case quotaMaxBytes = "quota_max_bytes"
        case quotaMaxItems = "quota_max_items"
        case enabledLibraryCount = "enabled_library_count"
        case totalLibraryCount = "total_library_count"
        case uploadLibraryCount = "upload_library_count"
        case uploadLibraryIds = "upload_library_ids"
        case uploadLibraryNames = "upload_library_names"
        case uploadLibraryId = "upload_library_id"
        case uploadLibraryName = "upload_library_name"
        case trashCount = "trash_count"
        case trashRetentionDays = "trash_retention_days"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        loadedAt = try c.decodeIfPresent(String.self, forKey: .loadedAt) ?? ""
        totalActive = try c.decodeIfPresent(Int.self, forKey: .totalActive) ?? 0
        sampleActive = try c.decodeIfPresent(Int.self, forKey: .sampleActive) ?? 0
        privateActive = try c.decodeIfPresent(Int.self, forKey: .privateActive) ?? 0
        canAccessPrivate = try c.decodeIfPresent(Bool.self, forKey: .canAccessPrivate) ?? false
        folderCount = try c.decodeIfPresent(Int.self, forKey: .folderCount) ?? 0
        topBrands = try c.decodeIfPresent([TopBrandCount].self, forKey: .topBrands) ?? []
        userId = try c.decodeIfPresent(String.self, forKey: .userId) ?? "owner"
        email = try c.decodeIfPresent(String.self, forKey: .email) ?? ""
        emailBound = try c.decodeIfPresent(Bool.self, forKey: .emailBound) ?? false
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? ""
        role = try c.decodeIfPresent(String.self, forKey: .role) ?? ""
        isOwner = try c.decodeIfPresent(Bool.self, forKey: .isOwner) ?? false
        usedBytes = try c.decodeIfPresent(Int64.self, forKey: .usedBytes) ?? 0
        quotaMaxBytes = try c.decodeIfPresent(Int64.self, forKey: .quotaMaxBytes) ?? 0
        quotaMaxItems = try c.decodeIfPresent(Int.self, forKey: .quotaMaxItems) ?? 0
        enabledLibraryCount = try c.decodeIfPresent(Int.self, forKey: .enabledLibraryCount) ?? 0
        totalLibraryCount = try c.decodeIfPresent(Int.self, forKey: .totalLibraryCount) ?? 0
        uploadLibraryCount = try c.decodeIfPresent(Int.self, forKey: .uploadLibraryCount) ?? 0
        uploadLibraryIds = try c.decodeIfPresent([String].self, forKey: .uploadLibraryIds) ?? []
        uploadLibraryNames = try c.decodeIfPresent([String].self, forKey: .uploadLibraryNames) ?? []
        uploadLibraryId = try c.decodeIfPresent(String.self, forKey: .uploadLibraryId) ?? ""
        uploadLibraryName = try c.decodeIfPresent(String.self, forKey: .uploadLibraryName) ?? ""
        trashCount = try c.decodeIfPresent(Int.self, forKey: .trashCount) ?? 0
        trashRetentionDays = try c.decodeIfPresent(Int.self, forKey: .trashRetentionDays) ?? 30
    }
}

/// Four tagging profile presets bound bidirectionally with `ai_auto_classify`.
public enum TagProfile: String, Sendable, Codable, Hashable, CaseIterable, Identifiable {
    case carMod = "car_mod"
    case meme = "meme"
    case universal = "universal"
    case manualOnly = "manual_only"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .carMod:
            return "豪车改装"
        case .meme:
            return "表情包"
        case .universal:
            return "通用"
        case .manualOnly:
            return "仅手动"
        }
    }

    public var shortBadgeLabel: String {
        switch self {
        case .carMod:
            return "豪车模板"
        case .meme:
            return "表情模板"
        case .universal:
            return "通用模板"
        case .manualOnly:
            return "仅手动"
        }
    }

    public var impliesAIAutoClassify: Bool {
        self != .manualOnly
    }

    public static func fromRaw(_ raw: String?) -> TagProfile {
        guard let raw, let parsed = TagProfile(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) else {
            return .universal
        }
        return parsed
    }
}

/// Collaborator share record on a `LibraryInfo`.
public struct LibraryShare: Sendable, Codable, Hashable, Identifiable {
    public var id: String { userId }
    public let userId: String
    public let email: String
    public let displayName: String
    public let permission: String
    public let sharedAt: String

    public init(
        userId: String,
        email: String,
        displayName: String = "",
        permission: String = "read",
        sharedAt: String = ""
    ) {
        self.userId = userId
        self.email = email
        self.displayName = displayName
        self.permission = permission
        self.sharedAt = sharedAt
    }

    public enum CodingKeys: String, CodingKey {
        case userId = "user_id"
        case email
        case displayName = "display_name"
        case permission
        case sharedAt = "shared_at"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        userId = try c.decodeIfPresent(String.self, forKey: .userId) ?? ""
        email = try c.decodeIfPresent(String.self, forKey: .email) ?? ""
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? ""
        permission = try c.decodeIfPresent(String.self, forKey: .permission) ?? "read"
        sharedAt = try c.decodeIfPresent(String.self, forKey: .sharedAt) ?? ""
    }
}

/// Cloud library DTO matching `GET /api/libraries`.
public struct LibraryInfo: Sendable, Codable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let kind: String
    public let ownerId: String
    public let ownerEmail: String
    public let isOwner: Bool
    public let permission: String
    public let enabled: Bool
    public let isUploadTarget: Bool
    public let canUpload: Bool
    public let aiAutoClassify: Bool
    public let tagProfile: String
    public let autoSuggestEnabled: Bool
    public let itemCount: Int
    public let usedBytes: Int64
    public let coverUrls: [String]
    public let shareable: Bool
    public let deletable: Bool
    public let shares: [LibraryShare]
    public let createdAt: String

    public init(
        id: String,
        name: String,
        kind: String = "custom",
        ownerId: String = "",
        ownerEmail: String = "",
        isOwner: Bool = false,
        permission: String = "read",
        enabled: Bool = true,
        isUploadTarget: Bool = false,
        canUpload: Bool = false,
        aiAutoClassify: Bool = true,
        tagProfile: String = "universal",
        autoSuggestEnabled: Bool = true,
        itemCount: Int = 0,
        usedBytes: Int64 = 0,
        coverUrls: [String] = [],
        shareable: Bool = true,
        deletable: Bool = false,
        shares: [LibraryShare] = [],
        createdAt: String = ""
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.ownerId = ownerId
        self.ownerEmail = ownerEmail
        self.isOwner = isOwner
        self.permission = permission
        self.enabled = enabled
        self.isUploadTarget = isUploadTarget
        self.canUpload = canUpload
        self.aiAutoClassify = aiAutoClassify
        self.tagProfile = tagProfile
        self.autoSuggestEnabled = autoSuggestEnabled
        self.itemCount = itemCount
        self.usedBytes = usedBytes
        self.coverUrls = coverUrls
        self.shareable = shareable
        self.deletable = deletable
        self.shares = shares
        self.createdAt = createdAt
    }

    public var resolvedTagProfile: TagProfile {
        if !aiAutoClassify {
            return .manualOnly
        }
        return TagProfile.fromRaw(tagProfile)
    }

    public var canEditContent: Bool {
        isOwner || permission == "owner" || permission == "write"
    }

    public enum CodingKeys: String, CodingKey {
        case id
        case name
        case kind
        case ownerId = "owner_id"
        case ownerEmail = "owner_email"
        case isOwner = "is_owner"
        case permission
        case enabled
        case isUploadTarget = "is_upload_target"
        case canUpload = "can_upload"
        case aiAutoClassify = "ai_auto_classify"
        case tagProfile = "tag_profile"
        case autoSuggestEnabled = "auto_suggest_enabled"
        case itemCount = "item_count"
        case usedBytes = "used_bytes"
        case coverUrls = "cover_urls"
        case shareable
        case deletable
        case shares
        case createdAt = "created_at"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "custom"
        ownerId = try c.decodeIfPresent(String.self, forKey: .ownerId) ?? ""
        ownerEmail = try c.decodeIfPresent(String.self, forKey: .ownerEmail) ?? ""
        isOwner = try c.decodeIfPresent(Bool.self, forKey: .isOwner) ?? false
        permission = try c.decodeIfPresent(String.self, forKey: .permission) ?? "read"
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        isUploadTarget = try c.decodeIfPresent(Bool.self, forKey: .isUploadTarget) ?? false
        canUpload = try c.decodeIfPresent(Bool.self, forKey: .canUpload) ?? false
        aiAutoClassify = try c.decodeIfPresent(Bool.self, forKey: .aiAutoClassify) ?? true
        tagProfile = try c.decodeIfPresent(String.self, forKey: .tagProfile) ?? "universal"
        autoSuggestEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoSuggestEnabled) ?? true
        itemCount = try c.decodeIfPresent(Int.self, forKey: .itemCount) ?? 0
        usedBytes = try c.decodeIfPresent(Int64.self, forKey: .usedBytes) ?? 0
        coverUrls = try c.decodeIfPresent([String].self, forKey: .coverUrls) ?? []
        shareable = try c.decodeIfPresent(Bool.self, forKey: .shareable) ?? true
        deletable = try c.decodeIfPresent(Bool.self, forKey: .deletable) ?? false
        shares = try c.decodeIfPresent([LibraryShare].self, forKey: .shares) ?? []
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt) ?? ""
    }
}

/// Request payload for `POST /api/libraries`.
public struct CreateLibraryRequest: Sendable, Codable, Hashable {
    public let name: String
    public let enabled: Bool
    public let isUploadTarget: Bool
    public let shareable: Bool
    public let aiAutoClassify: Bool
    public let tagProfile: String?
    public let autoSuggestEnabled: Bool?

    public init(
        name: String,
        enabled: Bool = true,
        isUploadTarget: Bool = false,
        shareable: Bool = true,
        aiAutoClassify: Bool = true,
        tagProfile: TagProfile? = nil,
        autoSuggestEnabled: Bool? = true
    ) {
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.enabled = enabled
        self.isUploadTarget = isUploadTarget
        self.shareable = shareable
        self.aiAutoClassify = aiAutoClassify
        self.tagProfile = tagProfile?.rawValue
        self.autoSuggestEnabled = autoSuggestEnabled
    }

    public enum CodingKeys: String, CodingKey {
        case name
        case enabled
        case isUploadTarget = "is_upload_target"
        case shareable
        case aiAutoClassify = "ai_auto_classify"
        case tagProfile = "tag_profile"
        case autoSuggestEnabled = "auto_suggest_enabled"
    }
}

/// Partial update payload for `PATCH /api/libraries/:libId`.
public struct UpdateLibraryRequest: Sendable, Codable, Hashable {
    public let name: String?
    public let enabled: Bool?
    public let isUploadTarget: Bool?
    public let shareable: Bool?
    public let aiAutoClassify: Bool?
    public let tagProfile: String?
    public let autoSuggestEnabled: Bool?

    public init(
        name: String? = nil,
        enabled: Bool? = nil,
        isUploadTarget: Bool? = nil,
        shareable: Bool? = nil,
        aiAutoClassify: Bool? = nil,
        tagProfile: TagProfile? = nil,
        autoSuggestEnabled: Bool? = nil
    ) {
        self.name = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.enabled = enabled
        self.isUploadTarget = isUploadTarget
        self.shareable = shareable
        self.aiAutoClassify = aiAutoClassify
        self.tagProfile = tagProfile?.rawValue
        self.autoSuggestEnabled = autoSuggestEnabled
    }

    public enum CodingKeys: String, CodingKey {
        case name
        case enabled
        case isUploadTarget = "is_upload_target"
        case shareable
        case aiAutoClassify = "ai_auto_classify"
        case tagProfile = "tag_profile"
        case autoSuggestEnabled = "auto_suggest_enabled"
    }
}

/// Registration invite code returned by `POST /api/admin/invites`.
public struct InviteInfo: Sendable, Codable, Hashable, Identifiable {
    public var id: String { code }
    public let code: String
    public let createdBy: String
    public let note: String
    public let maxUses: Int
    public let usedCount: Int
    public let usedBy: [String]
    public let createdAt: String

    public init(
        code: String,
        createdBy: String = "",
        note: String = "",
        maxUses: Int = 1,
        usedCount: Int = 0,
        usedBy: [String] = [],
        createdAt: String = ""
    ) {
        self.code = code
        self.createdBy = createdBy
        self.note = note
        self.maxUses = maxUses
        self.usedCount = usedCount
        self.usedBy = usedBy
        self.createdAt = createdAt
    }

    public enum CodingKeys: String, CodingKey {
        case code
        case createdBy = "created_by"
        case note
        case maxUses = "max_uses"
        case usedCount = "used_count"
        case usedBy = "used_by"
        case createdAt = "created_at"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = try c.decodeIfPresent(String.self, forKey: .code) ?? ""
        createdBy = try c.decodeIfPresent(String.self, forKey: .createdBy) ?? ""
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        maxUses = try c.decodeIfPresent(Int.self, forKey: .maxUses) ?? 1
        usedCount = try c.decodeIfPresent(Int.self, forKey: .usedCount) ?? 0
        usedBy = try c.decodeIfPresent([String].self, forKey: .usedBy) ?? []
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt) ?? ""
    }
}

/// Single 30-day trash item returned by `GET /api/trash`.
public struct TrashItem: Sendable, Codable, Hashable, Identifiable {
    public var id: String { trashId }
    public let trashId: String
    public let itemId: String
    public let libraryId: String
    public let libraryName: String
    public let origName: String
    public let folder: String
    public let summary: String
    public let mediaKind: String
    public let ext: String
    public let sizeBytes: Int64
    public let isLegacy: Bool
    public let deletedAt: String
    public let expiresAt: String
    public let daysLeft: Int
    public let thumbUrl: String
    public let origUrl: String

    public init(
        trashId: String,
        itemId: String,
        libraryId: String,
        libraryName: String = "",
        origName: String = "",
        folder: String = "",
        summary: String = "",
        mediaKind: String = "image",
        ext: String = "jpg",
        sizeBytes: Int64 = 0,
        isLegacy: Bool = false,
        deletedAt: String = "",
        expiresAt: String = "",
        daysLeft: Int = 30,
        thumbUrl: String = "",
        origUrl: String = ""
    ) {
        self.trashId = trashId
        self.itemId = itemId
        self.libraryId = libraryId
        self.libraryName = libraryName
        self.origName = origName
        self.folder = folder
        self.summary = summary
        self.mediaKind = mediaKind
        self.ext = ext
        self.sizeBytes = sizeBytes
        self.isLegacy = isLegacy
        self.deletedAt = deletedAt
        self.expiresAt = expiresAt
        self.daysLeft = daysLeft
        self.thumbUrl = thumbUrl
        self.origUrl = origUrl
    }

    public enum CodingKeys: String, CodingKey {
        case trashId = "trash_id"
        case itemId = "item_id"
        case libraryId = "library_id"
        case libraryName = "library_name"
        case origName = "orig_name"
        case folder
        case summary
        case mediaKind = "media_kind"
        case ext
        case sizeBytes = "size_bytes"
        case isLegacy = "is_legacy"
        case deletedAt = "deleted_at"
        case expiresAt = "expires_at"
        case daysLeft = "days_left"
        case thumbUrl = "thumb_url"
        case origUrl = "orig_url"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        trashId = try c.decodeIfPresent(String.self, forKey: .trashId) ?? ""
        itemId = try c.decodeIfPresent(String.self, forKey: .itemId) ?? ""
        libraryId = try c.decodeIfPresent(String.self, forKey: .libraryId) ?? ""
        libraryName = try c.decodeIfPresent(String.self, forKey: .libraryName) ?? ""
        origName = try c.decodeIfPresent(String.self, forKey: .origName) ?? ""
        folder = try c.decodeIfPresent(String.self, forKey: .folder) ?? ""
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        mediaKind = try c.decodeIfPresent(String.self, forKey: .mediaKind) ?? "image"
        ext = try c.decodeIfPresent(String.self, forKey: .ext) ?? "jpg"
        sizeBytes = try c.decodeIfPresent(Int64.self, forKey: .sizeBytes) ?? 0
        isLegacy = try c.decodeIfPresent(Bool.self, forKey: .isLegacy) ?? false
        deletedAt = try c.decodeIfPresent(String.self, forKey: .deletedAt) ?? ""
        expiresAt = try c.decodeIfPresent(String.self, forKey: .expiresAt) ?? ""
        daysLeft = try c.decodeIfPresent(Int.self, forKey: .daysLeft) ?? 30
        thumbUrl = try c.decodeIfPresent(String.self, forKey: .thumbUrl) ?? ""
        origUrl = try c.decodeIfPresent(String.self, forKey: .origUrl) ?? ""
    }
}

/// Response payload from `GET /api/trash`.
public struct TrashListResponse: Sendable, Codable, Hashable {
    public let retentionDays: Int
    public let total: Int
    public let totalBytes: Int64
    public let items: [TrashItem]

    public init(retentionDays: Int = 30, total: Int = 0, totalBytes: Int64 = 0, items: [TrashItem] = []) {
        self.retentionDays = retentionDays
        self.total = total
        self.totalBytes = totalBytes
        self.items = items
    }

    public enum CodingKeys: String, CodingKey {
        case retentionDays = "retention_days"
        case total
        case totalBytes = "total_bytes"
        case items
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        retentionDays = try c.decodeIfPresent(Int.self, forKey: .retentionDays) ?? 30
        total = try c.decodeIfPresent(Int.self, forKey: .total) ?? 0
        totalBytes = try c.decodeIfPresent(Int64.self, forKey: .totalBytes) ?? 0
        items = try c.decodeIfPresent([TrashItem].self, forKey: .items) ?? []
    }
}

/// Result of restoring a single trash item.
public struct TrashRestoreResult: Sendable, Codable, Hashable {
    public let restoredLibraryId: String
    public let restoredLibraryName: String

    public init(restoredLibraryId: String = "", restoredLibraryName: String = "") {
        self.restoredLibraryId = restoredLibraryId
        self.restoredLibraryName = restoredLibraryName
    }

    public enum CodingKeys: String, CodingKey {
        case restoredLibraryId = "restored_library_id"
        case restoredLibraryName = "restored_library_name"
    }
}

/// Result of `POST /api/items/delete`.
public struct BatchDeleteResult: Sendable, Codable, Hashable {
    public let ok: Bool
    public let deleted: Int
    public let failed: Int
    public let retentionDays: Int
    public let trashIds: [String]
    public let error: String

    public init(
        ok: Bool,
        deleted: Int = 0,
        failed: Int = 0,
        retentionDays: Int = 30,
        trashIds: [String] = [],
        error: String = ""
    ) {
        self.ok = ok
        self.deleted = deleted
        self.failed = failed
        self.retentionDays = retentionDays
        self.trashIds = trashIds
        self.error = error
    }

    public enum CodingKeys: String, CodingKey {
        case ok
        case deleted
        case failed
        case retentionDays = "retention_days"
        case trashIds = "trash_ids"
        case error
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        deleted = try c.decodeIfPresent(Int.self, forKey: .deleted) ?? 0
        failed = try c.decodeIfPresent(Int.self, forKey: .failed) ?? 0
        retentionDays = try c.decodeIfPresent(Int.self, forKey: .retentionDays) ?? 30
        trashIds = try c.decodeIfPresent([String].self, forKey: .trashIds) ?? []
        error = try c.decodeIfPresent(String.self, forKey: .error) ?? ""
    }
}

/// Cross-library transfer action (`copy` or `move`).
public enum TransferAction: String, Sendable, Codable, Hashable {
    case copy = "copy"
    case move = "move"
}

/// Result of `POST /api/items/transfer`.
public struct TransferResult: Sendable, Codable, Hashable {
    public let ok: Bool
    public let action: String
    public let transferred: Int
    public let skipped: Int
    public let failed: Int
    public let targetLibraryNames: [String]
    public let error: String

    public init(
        ok: Bool,
        action: String,
        transferred: Int = 0,
        skipped: Int = 0,
        failed: Int = 0,
        targetLibraryNames: [String] = [],
        error: String = ""
    ) {
        self.ok = ok
        self.action = action
        self.transferred = transferred
        self.skipped = skipped
        self.failed = failed
        self.targetLibraryNames = targetLibraryNames
        self.error = error
    }

    public enum CodingKeys: String, CodingKey {
        case ok
        case action
        case transferred
        case skipped
        case failed
        case targetLibraryNames = "target_library_names"
        case error
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        action = try c.decodeIfPresent(String.self, forKey: .action) ?? "copy"
        transferred = try c.decodeIfPresent(Int.self, forKey: .transferred) ?? 0
        skipped = try c.decodeIfPresent(Int.self, forKey: .skipped) ?? 0
        failed = try c.decodeIfPresent(Int.self, forKey: .failed) ?? 0
        targetLibraryNames = try c.decodeIfPresent([String].self, forKey: .targetLibraryNames) ?? []
        error = try c.decodeIfPresent(String.self, forKey: .error) ?? ""
    }
}

/// Result of `PATCH /api/libraries/:libId/items/:itemId/tags`.
public struct TagUpdateResult: Sendable, Codable, Hashable {
    public let ok: Bool
    public let item: PictureItem?
    public let userTags: [String]
    public let blockedTags: [String]
    public let parts: [String]
    public let aliases: [String]
    public let summary: String
    public let error: String

    public init(
        ok: Bool,
        item: PictureItem? = nil,
        userTags: [String] = [],
        blockedTags: [String] = [],
        parts: [String] = [],
        aliases: [String] = [],
        summary: String = "",
        error: String = ""
    ) {
        self.ok = ok
        self.item = item
        self.userTags = userTags
        self.blockedTags = blockedTags
        self.parts = parts
        self.aliases = aliases
        self.summary = summary
        self.error = error
    }

    public enum CodingKeys: String, CodingKey {
        case ok
        case item
        case userTags = "user_tags"
        case blockedTags = "blocked_tags"
        case parts
        case aliases
        case summary
        case error
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        let decodedItem = try c.decodeIfPresent(PictureItem.self, forKey: .item)
        item = decodedItem
        userTags = try c.decodeIfPresent([String].self, forKey: .userTags) ?? decodedItem?.userTags ?? []
        blockedTags = try c.decodeIfPresent([String].self, forKey: .blockedTags) ?? decodedItem?.blockedTags ?? []
        parts = try c.decodeIfPresent([String].self, forKey: .parts) ?? decodedItem?.parts ?? []
        aliases = try c.decodeIfPresent([String].self, forKey: .aliases) ?? decodedItem?.aliases ?? []
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? decodedItem?.summary ?? ""
        error = try c.decodeIfPresent(String.self, forKey: .error) ?? ""
    }
}

/// Result of `POST /api/items/batch-tags`.
public struct BatchTagResult: Sendable, Codable, Hashable {
    public let ok: Bool
    public let updated: Int
    public let failed: Int
    public let error: String

    public init(ok: Bool, updated: Int = 0, failed: Int = 0, error: String = "") {
        self.ok = ok
        self.updated = updated
        self.failed = failed
        self.error = error
    }

    public enum CodingKeys: String, CodingKey {
        case ok
        case updated
        case failed
        case error
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        updated = try c.decodeIfPresent(Int.self, forKey: .updated) ?? 0
        failed = try c.decodeIfPresent(Int.self, forKey: .failed) ?? 0
        error = try c.decodeIfPresent(String.self, forKey: .error) ?? ""
    }
}

/// Result of `POST /api/items/star`.
public struct StarUpdateResult: Sendable, Codable, Hashable {
    public let ok: Bool
    public let starred: Bool
    public let item: PictureItem?
    public let error: String

    public init(ok: Bool, starred: Bool, item: PictureItem? = nil, error: String = "") {
        self.ok = ok
        self.starred = starred
        self.item = item
        self.error = error
    }
}
