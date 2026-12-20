import Foundation

/// Full picture/video/GIF item DTO matching `services/picture-api/server.mjs` and Android `PictureItem`.
public struct PictureItem: Sendable, Codable, Hashable, Identifiable {
    public let id: String
    public let isPrivate: Bool
    public let scope: String
    public let pool: String
    public let folder: String
    public let brand: String
    public let model: String
    public let year: String
    public let kit: String
    public let parts: [String]
    public let color: String
    public let standalone: Bool
    public let summary: String
    public let width: Int
    public let height: Int
    public let cap: String
    public let thumbUrl: String
    public let previewUrl: String
    public let originalUrl: String
    public let ext: String
    public let mime: String
    public let mediaKind: String
    public let sizeBytes: Int64
    public let durationMs: Int64
    public let origName: String
    public let tagStatus: String
    public let libraryId: String
    public let libraryName: String
    public let canDelete: Bool
    public let hasPreview: Bool
    public let hotPresent: Bool
    public let coldStatus: String
    public let starred: Bool
    public let sendCount: Int
    public let lastSentAtMs: Int64
    public let takenAtMs: Int64
    public let uploadedAtMs: Int64
    public let dhash: String
    public let userTags: [String]
    public let blockedTags: [String]
    public let aliases: [String]
    public let ocrText: String
    public let tagProfile: String
    public let conf: Double?
    public let score: Double?
    public let matchReasons: [String]

    public init(
        id: String,
        isPrivate: Bool = false,
        scope: String = "sample",
        pool: String = "",
        folder: String = "",
        brand: String = "",
        model: String = "",
        year: String = "",
        kit: String = "",
        parts: [String] = [],
        color: String = "",
        standalone: Bool = false,
        summary: String = "",
        width: Int = 0,
        height: Int = 0,
        cap: String = "",
        thumbUrl: String = "",
        previewUrl: String = "",
        originalUrl: String? = nil,
        ext: String = "jpg",
        mime: String = "image/jpeg",
        mediaKind: String = "image",
        sizeBytes: Int64 = 0,
        durationMs: Int64 = 0,
        origName: String = "",
        tagStatus: String = "done",
        libraryId: String = "",
        libraryName: String = "",
        canDelete: Bool = false,
        hasPreview: Bool = false,
        hotPresent: Bool = true,
        coldStatus: String = "hot_only",
        starred: Bool = false,
        sendCount: Int = 0,
        lastSentAtMs: Int64 = 0,
        takenAtMs: Int64 = 0,
        uploadedAtMs: Int64 = 0,
        dhash: String = "",
        userTags: [String] = [],
        blockedTags: [String] = [],
        aliases: [String] = [],
        ocrText: String = "",
        tagProfile: String = "",
        conf: Double? = nil,
        score: Double? = nil,
        matchReasons: [String] = []
    ) {
        self.id = id
        self.isPrivate = isPrivate
        self.scope = scope
        self.pool = pool
        self.folder = folder
        self.brand = brand
        self.model = model
        self.year = year
        self.kit = kit
        self.parts = parts
        self.color = color
        self.standalone = standalone
        self.summary = summary
        self.width = width
        self.height = height
        self.cap = cap
        self.thumbUrl = thumbUrl
        self.previewUrl = previewUrl
        self.originalUrl = originalUrl ?? previewUrl
        self.ext = ext
        self.mime = mime
        self.mediaKind = mediaKind
        self.sizeBytes = sizeBytes
        self.durationMs = durationMs
        self.origName = origName
        self.tagStatus = tagStatus
        self.libraryId = libraryId
        self.libraryName = libraryName
        self.canDelete = canDelete
        self.hasPreview = hasPreview
        self.hotPresent = hotPresent
        self.coldStatus = coldStatus
        self.starred = starred
        self.sendCount = sendCount
        self.lastSentAtMs = lastSentAtMs
        self.takenAtMs = takenAtMs
        self.uploadedAtMs = uploadedAtMs
        self.dhash = dhash
        self.userTags = userTags
        self.blockedTags = blockedTags
        self.aliases = aliases
        self.ocrText = ocrText
        self.tagProfile = tagProfile
        self.conf = conf
        self.score = score
        self.matchReasons = matchReasons
    }

    public enum CodingKeys: String, CodingKey {
        case id
        case isPrivate = "is_private"
        case scope
        case pool
        case folder
        case brand
        case model
        case year
        case kit
        case parts
        case color
        case standalone
        case summary
        case width = "w"
        case height = "h"
        case cap
        case thumbUrl = "thumb_url"
        case previewUrl = "preview_url"
        case originalUrl = "original_url"
        case ext
        case mime
        case mediaKind = "media_kind"
        case sizeBytes = "size_bytes"
        case durationMs = "duration_ms"
        case origName = "orig_name"
        case tagStatus = "tag_status"
        case libraryId = "library_id"
        case libraryName = "library_name"
        case canDelete = "can_delete"
        case hasPreview = "has_preview"
        case hotPresent = "hot_present"
        case coldStatus = "cold_status"
        case starred
        case sendCount = "send_count"
        case lastSentAtMs = "last_sent_at_ms"
        case takenAtMs = "taken_at_ms"
        case uploadedAtMs = "uploaded_at_ms"
        case dhash
        case userTags = "user_tags"
        case blockedTags = "blocked_tags"
        case aliases
        case ocrText = "ocr_text"
        case tagProfile = "tag_profile"
        case conf
        case score
        case matchReasons = "match_reasons"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        isPrivate = try c.decodeIfPresent(Bool.self, forKey: .isPrivate) ?? false
        scope = try c.decodeIfPresent(String.self, forKey: .scope) ?? (isPrivate ? "private_family" : "sample")
        pool = try c.decodeIfPresent(String.self, forKey: .pool) ?? ""
        folder = try c.decodeIfPresent(String.self, forKey: .folder) ?? ""
        brand = try c.decodeIfPresent(String.self, forKey: .brand) ?? ""
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
        if let strYear = try? c.decodeIfPresent(String.self, forKey: .year) {
            year = strYear
        } else if let intYear = try? c.decodeIfPresent(Int.self, forKey: .year) {
            year = String(intYear)
        } else {
            year = ""
        }
        kit = try c.decodeIfPresent(String.self, forKey: .kit) ?? ""
        parts = try c.decodeIfPresent([String].self, forKey: .parts) ?? []
        color = try c.decodeIfPresent(String.self, forKey: .color) ?? ""
        standalone = try c.decodeIfPresent(Bool.self, forKey: .standalone) ?? false
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        width = try c.decodeIfPresent(Int.self, forKey: .width) ?? 0
        height = try c.decodeIfPresent(Int.self, forKey: .height) ?? 0
        cap = try c.decodeIfPresent(String.self, forKey: .cap) ?? ""
        thumbUrl = try c.decodeIfPresent(String.self, forKey: .thumbUrl) ?? ""
        let decodedPreview = try c.decodeIfPresent(String.self, forKey: .previewUrl) ?? ""
        previewUrl = decodedPreview
        let decodedOriginal = try c.decodeIfPresent(String.self, forKey: .originalUrl) ?? ""
        originalUrl = decodedOriginal.isEmpty ? decodedPreview : decodedOriginal
        ext = try c.decodeIfPresent(String.self, forKey: .ext) ?? "jpg"
        mime = try c.decodeIfPresent(String.self, forKey: .mime) ?? "image/jpeg"
        mediaKind = try c.decodeIfPresent(String.self, forKey: .mediaKind) ?? "image"
        sizeBytes = try c.decodeIfPresent(Int64.self, forKey: .sizeBytes) ?? 0
        durationMs = try c.decodeIfPresent(Int64.self, forKey: .durationMs) ?? 0
        origName = try c.decodeIfPresent(String.self, forKey: .origName) ?? ""
        tagStatus = try c.decodeIfPresent(String.self, forKey: .tagStatus) ?? "done"
        libraryId = try c.decodeIfPresent(String.self, forKey: .libraryId) ?? ""
        libraryName = try c.decodeIfPresent(String.self, forKey: .libraryName) ?? ""
        canDelete = try c.decodeIfPresent(Bool.self, forKey: .canDelete) ?? false
        hasPreview = try c.decodeIfPresent(Bool.self, forKey: .hasPreview) ?? false
        hotPresent = try c.decodeIfPresent(Bool.self, forKey: .hotPresent) ?? true
        coldStatus = try c.decodeIfPresent(String.self, forKey: .coldStatus) ?? "hot_only"
        starred = try c.decodeIfPresent(Bool.self, forKey: .starred) ?? false
        sendCount = try c.decodeIfPresent(Int.self, forKey: .sendCount) ?? 0
        lastSentAtMs = try c.decodeIfPresent(Int64.self, forKey: .lastSentAtMs) ?? 0
        takenAtMs = try c.decodeIfPresent(Int64.self, forKey: .takenAtMs) ?? 0
        uploadedAtMs = try c.decodeIfPresent(Int64.self, forKey: .uploadedAtMs) ?? 0
        dhash = try c.decodeIfPresent(String.self, forKey: .dhash) ?? ""
        userTags = try c.decodeIfPresent([String].self, forKey: .userTags) ?? []
        blockedTags = try c.decodeIfPresent([String].self, forKey: .blockedTags) ?? []
        aliases = try c.decodeIfPresent([String].self, forKey: .aliases) ?? []
        ocrText = try c.decodeIfPresent(String.self, forKey: .ocrText) ?? ""
        tagProfile = try c.decodeIfPresent(String.self, forKey: .tagProfile) ?? ""
        if let numericConf = try? c.decodeIfPresent(Double.self, forKey: .conf) {
            conf = numericConf
        } else if let stringConf = try? c.decodeIfPresent(String.self, forKey: .conf) {
            let normalizedConf = stringConf.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let parsed = Double(normalizedConf) {
                conf = parsed
            } else {
                switch normalizedConf {
                case "high":
                    conf = 0.9
                case "medium", "mid":
                    conf = 0.6
                case "low":
                    conf = 0.3
                default:
                    conf = nil
                }
            }
        } else {
            conf = nil
        }

        if let numericScore = try? c.decodeIfPresent(Double.self, forKey: .score) {
            score = numericScore
        } else if let stringScore = try? c.decodeIfPresent(String.self, forKey: .score) {
            score = Double(stringScore.trimmingCharacters(in: .whitespacesAndNewlines))
        } else {
            score = nil
        }
        matchReasons = try c.decodeIfPresent([String].self, forKey: .matchReasons) ?? []
    }

    /// Composite deduplication key across multi-library results (`${libraryId}_${id}`).
    public var uniqueKey: String {
        "\(libraryId)_\(id)"
    }

    public var isVideo: Bool {
        mediaKind == "video"
    }

    public var isGif: Bool {
        mediaKind == "gif"
    }

    /// Video streaming threshold matching Android (`> 100 MiB`, or cold-archived and `> 20 MiB`).
    public var shouldStreamRemoteVideo: Bool {
        sizeBytes > 100 * 1024 * 1024 || (!hotPresent && sizeBytes > 20 * 1024 * 1024)
    }

    /// Display title strictly matching Android `PictureItem.displayTitle()`.
    public func displayTitle() -> String {
        if isPrivate {
            let effectiveFolder = folder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "家庭" : folder
            return "[私密] \(effectiveFolder) \(cap)".trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let pieces = [brand, model, kit].filter {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0 != "未知"
        }
        if !pieces.isEmpty {
            return pieces.joined(separator: " · ")
        }
        if !origName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return origName
        }
        return folder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "图库文件" : folder
    }

    /// Video duration string strictly matching Android `PictureItem.formatDuration()` (e.g. `1:05`).
    public func formatDuration() -> String {
        guard durationMs > 0 else { return "" }
        let totalSec = max(1, Int(durationMs / 1000))
        let minutes = totalSec / 60
        let seconds = totalSec % 60
        return String(format: "%d:%02d", minutes, seconds)
    }

    /// File size string strictly matching Android `PictureItem.formatSize()` (e.g. `2.4MB`, `512KB`, `800B`).
    public func formatSize() -> String {
        guard sizeBytes > 0 else { return "" }
        if sizeBytes >= 1024 * 1024 {
            return String(format: "%.1fMB", Double(sizeBytes) / (1024.0 * 1024.0))
        }
        if sizeBytes >= 1024 {
            return "\(sizeBytes / 1024)KB"
        }
        return "\(sizeBytes)B"
    }

    /// Returns a copy with updated `starred` state (for optimistic UI updates).
    public func withStarred(_ newValue: Bool) -> PictureItem {
        PictureItem(
            id: id,
            isPrivate: isPrivate,
            scope: scope,
            pool: pool,
            folder: folder,
            brand: brand,
            model: model,
            year: year,
            kit: kit,
            parts: parts,
            color: color,
            standalone: standalone,
            summary: summary,
            width: width,
            height: height,
            cap: cap,
            thumbUrl: thumbUrl,
            previewUrl: previewUrl,
            originalUrl: originalUrl,
            ext: ext,
            mime: mime,
            mediaKind: mediaKind,
            sizeBytes: sizeBytes,
            durationMs: durationMs,
            origName: origName,
            tagStatus: tagStatus,
            libraryId: libraryId,
            libraryName: libraryName,
            canDelete: canDelete,
            hasPreview: hasPreview,
            hotPresent: hotPresent,
            coldStatus: coldStatus,
            starred: newValue,
            sendCount: sendCount,
            lastSentAtMs: lastSentAtMs,
            takenAtMs: takenAtMs,
            uploadedAtMs: uploadedAtMs,
            dhash: dhash,
            userTags: userTags,
            blockedTags: blockedTags,
            aliases: aliases,
            ocrText: ocrText,
            tagProfile: tagProfile,
            conf: conf,
            score: score,
            matchReasons: matchReasons
        )
    }

    /// Returns a copy with updated user tags, blocked tags, AI parts/aliases, and summary.
    public func withUpdatedTags(
        userTags: [String],
        blockedTags: [String],
        parts: [String]? = nil,
        aliases: [String]? = nil,
        summary: String? = nil
    ) -> PictureItem {
        PictureItem(
            id: id,
            isPrivate: isPrivate,
            scope: scope,
            pool: pool,
            folder: folder,
            brand: brand,
            model: model,
            year: year,
            kit: kit,
            parts: parts ?? self.parts,
            color: color,
            standalone: standalone,
            summary: summary ?? self.summary,
            width: width,
            height: height,
            cap: cap,
            thumbUrl: thumbUrl,
            previewUrl: previewUrl,
            originalUrl: originalUrl,
            ext: ext,
            mime: mime,
            mediaKind: mediaKind,
            sizeBytes: sizeBytes,
            durationMs: durationMs,
            origName: origName,
            tagStatus: tagStatus,
            libraryId: libraryId,
            libraryName: libraryName,
            canDelete: canDelete,
            hasPreview: hasPreview,
            hotPresent: hotPresent,
            coldStatus: coldStatus,
            starred: starred,
            sendCount: sendCount,
            lastSentAtMs: lastSentAtMs,
            takenAtMs: takenAtMs,
            uploadedAtMs: uploadedAtMs,
            dhash: dhash,
            userTags: userTags,
            blockedTags: blockedTags,
            aliases: aliases ?? self.aliases,
            ocrText: ocrText,
            tagProfile: tagProfile,
            conf: conf,
            score: score,
            matchReasons: matchReasons
        )
    }
}

/// Response from `GET /api/search`.
public struct SearchResponse: Sendable, Codable, Hashable {
    public let q: String
    public let mode: String
    public let scope: String
    public let sort: String
    public let filter: String
    public let total: Int
    public let offset: Int
    public let limit: Int
    public let latencyMs: Int
    public let triggered: Bool
    public let suggestedQuery: String
    public let parsedNotes: [String]
    public let residuals: [String]
    public let activeFolders: [String]
    public let items: [PictureItem]

    public init(
        q: String = "",
        mode: String = "query",
        scope: String = "sample",
        sort: String = "",
        filter: String = "all",
        total: Int = 0,
        offset: Int = 0,
        limit: Int = 60,
        latencyMs: Int = 0,
        triggered: Bool = false,
        suggestedQuery: String = "",
        parsedNotes: [String] = [],
        residuals: [String] = [],
        activeFolders: [String] = [],
        items: [PictureItem] = []
    ) {
        self.q = q
        self.mode = mode
        self.scope = scope
        self.sort = sort
        self.filter = filter
        self.total = total
        self.offset = offset
        self.limit = limit
        self.latencyMs = latencyMs
        self.triggered = triggered
        self.suggestedQuery = suggestedQuery
        self.parsedNotes = parsedNotes
        self.residuals = residuals
        self.activeFolders = activeFolders
        self.items = items
    }

    public enum CodingKeys: String, CodingKey {
        case q
        case mode
        case scope
        case sort
        case filter
        case total
        case offset
        case limit
        case latencyMs = "latency_ms"
        case triggered
        case suggestedQuery = "suggested_query"
        case parsedNotes = "parsed_notes"
        case residuals
        case activeFolders = "active_folders"
        case items
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        q = try c.decodeIfPresent(String.self, forKey: .q) ?? ""
        mode = try c.decodeIfPresent(String.self, forKey: .mode) ?? "query"
        scope = try c.decodeIfPresent(String.self, forKey: .scope) ?? "sample"
        sort = try c.decodeIfPresent(String.self, forKey: .sort) ?? ""
        filter = try c.decodeIfPresent(String.self, forKey: .filter) ?? "all"
        total = try c.decodeIfPresent(Int.self, forKey: .total) ?? 0
        offset = try c.decodeIfPresent(Int.self, forKey: .offset) ?? 0
        limit = try c.decodeIfPresent(Int.self, forKey: .limit) ?? 60
        latencyMs = try c.decodeIfPresent(Int.self, forKey: .latencyMs) ?? 0
        triggered = try c.decodeIfPresent(Bool.self, forKey: .triggered) ?? false
        suggestedQuery = try c.decodeIfPresent(String.self, forKey: .suggestedQuery) ?? ""
        parsedNotes = try c.decodeIfPresent([String].self, forKey: .parsedNotes) ?? []
        residuals = try c.decodeIfPresent([String].self, forKey: .residuals) ?? []
        activeFolders = try c.decodeIfPresent([String].self, forKey: .activeFolders) ?? []
        items = try c.decodeIfPresent([PictureItem].self, forKey: .items) ?? []
    }
}

/// Search privacy scope (`sample | all | private`).
public enum SearchScope: String, Sendable, Codable, Hashable, CaseIterable, Identifiable {
    case sample = "sample"
    case all = "all"
    case privateOnly = "private"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .sample:
            return "私密:关"
        case .all:
            return "含私密"
        case .privateOnly:
            return "仅私密"
        }
    }

    public func nextCycle() -> SearchScope {
        switch self {
        case .sample:
            return .all
        case .all:
            return .privateOnly
        case .privateOnly:
            return .sample
        }
    }
}

/// Search query mode (`query` vs `sentence`).
public enum SearchMode: String, Sendable, Codable, Hashable {
    case query = "query"
    case sentence = "sentence"
}

/// Six independent sort modes matching Gallery Layer 2 (`GalleryTabController.kt`).
public enum SortMode: String, Sendable, Codable, Hashable, CaseIterable, Identifiable {
    case latest = "latest"
    case oldest = "oldest"
    case uploaded = "uploaded"
    case size = "size"
    case sizeAsc = "size_asc"
    case frequent = "frequent"

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .latest:
            return "最新"
        case .oldest:
            return "最早"
        case .uploaded:
            return "上传"
        case .size:
            return "大→小"
        case .sizeAsc:
            return "小→大"
        case .frequent:
            return "常发"
        }
    }

    public var title: String {
        switch self {
        case .latest:
            return "拍摄时间 · 最新优先"
        case .oldest:
            return "拍摄时间 · 最早优先"
        case .uploaded:
            return "上传时间 · 最新优先"
        case .size:
            return "文件大小 · 从大到小"
        case .sizeAsc:
            return "文件大小 · 从小到大"
        case .frequent:
            return "发图频次 · 最常发优先"
        }
    }

    public var subtitle: String {
        switch self {
        case .latest:
            return "默认顺序（有搜索词时保持相关性优先）"
        case .oldest:
            return "按拍摄或创建日期从早到晚排列"
        case .uploaded:
            return "最近同步上传入库的照片排在最前"
        case .size:
            return "优先查看原画大视频与高清大图"
        case .sizeAsc:
            return "优先查看轻量小图与缩略素材"
        case .frequent:
            return "发给客户次数最多的热门素材优先"
        }
    }

    /// Critical contract rule: when searching with a non-empty query and sort is `.latest`,
    /// send empty `sort=""` to preserve backend relevance ranking.
    public func queryValue(hasQuery: Bool) -> String {
        if hasQuery && self == .latest {
            return ""
        }
        return rawValue
    }
}

/// Five decoupled filter capsules matching Gallery Layer 2 (`GalleryTabController.kt`).
public enum FilterMode: String, Sendable, Codable, Hashable, CaseIterable, Identifiable {
    case all = "all"
    case starred = "starred"
    case video = "video"
    case gif = "gif"
    case untagged = "untagged"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .all:
            return "全部"
        case .starred:
            return "⭐ 收藏"
        case .video:
            return "🎬 视频"
        case .gif:
            return "🎞️ GIF"
        case .untagged:
            return "🏷️ 未打标"
        }
    }

    /// Returns `nil` for `.all` so the `filter` query param is omitted (matching Android).
    public var queryValue: String? {
        self == .all ? nil : rawValue
    }
}

/// Item reference serialized with **`item_id`** — EXCLUSIVELY for:
/// - `POST /api/items/delete`
/// - `POST /api/items/transfer`
/// - `POST /api/shares`
///
/// Never substitute `ItemRefById` for these three endpoints; `server.mjs` only reads `entry?.item_id`
/// for delete and transfer!
public struct ItemRefByItemId: Sendable, Codable, Hashable {
    public let libraryId: String
    public let itemId: String

    public init(libraryId: String, itemId: String) {
        self.libraryId = libraryId
        self.itemId = itemId
    }

    public init(item: PictureItem) {
        self.libraryId = item.libraryId
        self.itemId = item.id
    }

    public enum CodingKeys: String, CodingKey {
        case libraryId = "library_id"
        case itemId = "item_id"
    }
}

/// Item reference serialized with **`id`** — EXCLUSIVELY for:
/// - `POST /api/items/batch-tags`
/// - `POST /api/items/star`
/// - `POST /api/items/record-send`
/// - `POST /api/items/reset-stats`
public struct ItemRefById: Sendable, Codable, Hashable {
    public let libraryId: String
    public let id: String

    public init(libraryId: String, id: String) {
        self.libraryId = libraryId
        self.id = id
    }

    public init(item: PictureItem) {
        self.libraryId = item.libraryId
        self.id = item.id
    }

    public enum CodingKeys: String, CodingKey {
        case libraryId = "library_id"
        case id = "id"
    }
}

/// Directory item returned by `GET /api/folders`.
public struct FolderItem: Sendable, Codable, Hashable, Identifiable {
    public var id: String { name }
    public let name: String
    public let count: Int
    public let hasPrivate: Bool

    public init(name: String, count: Int = 0, hasPrivate: Bool = false) {
        self.name = name
        self.count = count
        self.hasPrivate = hasPrivate
    }

    public enum CodingKeys: String, CodingKey {
        case name
        case count
        case hasPrivate = "has_private"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        count = try c.decodeIfPresent(Int.self, forKey: .count) ?? 0
        hasPrivate = try c.decodeIfPresent(Bool.self, forKey: .hasPrivate) ?? false
    }
}

/// User quick-tag preset returned by `GET /api/quick-tags`.
public struct QuickTagItem: Sendable, Codable, Hashable, Identifiable {
    public var id: String { tag }
    public let tag: String
    public let groupName: String
    public let pinned: Bool
    public let useCount: Int
    public let lastUsedAtMs: Int64
    public let updatedAt: String

    public init(
        tag: String,
        groupName: String = "常用",
        pinned: Bool = false,
        useCount: Int = 0,
        lastUsedAtMs: Int64 = 0,
        updatedAt: String = ""
    ) {
        self.tag = tag
        self.groupName = groupName
        self.pinned = pinned
        self.useCount = useCount
        self.lastUsedAtMs = lastUsedAtMs
        self.updatedAt = updatedAt
    }

    public enum CodingKeys: String, CodingKey {
        case tag
        case groupName = "group_name"
        case pinned
        case useCount = "use_count"
        case lastUsedAtMs = "last_used_at_ms"
        case updatedAt = "updated_at"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tag = try c.decodeIfPresent(String.self, forKey: .tag) ?? ""
        groupName = try c.decodeIfPresent(String.self, forKey: .groupName) ?? "常用"
        pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        useCount = try c.decodeIfPresent(Int.self, forKey: .useCount) ?? 0
        lastUsedAtMs = try c.decodeIfPresent(Int64.self, forKey: .lastUsedAtMs) ?? 0
        updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt) ?? ""
    }
}

/// Exact 21 built-in hot car-modification quick search chips matching `FloatingSearchService.kt`.
public enum QuickChips {
    public static let defaults: [String] = [
        "大G", "W463", "W464", "前杠", "后杠", "中网", "机盖", "轮毂", "卡钳",
        "尾翼", "碳纤维", "散件", "巴博斯", "Mansory", "库里南", "帕拉梅拉",
        "Urus", "揽胜", "卫士", "赛那", "坦克700",
    ]

    /// Checks whether `chip` is currently present in `query` as a standalone token (case-insensitive).
    /// ASCII/alphanumeric edges use `(?<![a-zA-Z0-9/])` and `(?![a-zA-Z0-9/])` boundaries so substrings
    /// inside model codes or slash-delimited tokens (e.g. `W463A` or `W463/W464`) are never matched.
    public static func containsChip(_ chip: String, in query: String) -> Bool {
        let trimmedChip = chip.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedChip.isEmpty else { return false }
        let tokens = query
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
        if tokens.contains(where: { $0.caseInsensitiveCompare(trimmedChip) == .orderedSame }) {
            return true
        }
        let pattern = chipBoundaryPattern(for: trimmedChip)
        return query.range(of: pattern, options: .regularExpression) != nil
    }

    /// Toggles `chip` in `query`: appends with a space if absent, or removes only the first matching
    /// boundary-checked token if present without corrupting unrelated substrings.
    public static func toggleChip(_ chip: String, in query: String) -> String {
        let trimmedChip = chip.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedChip.isEmpty else { return query }
        var tokens = query
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
        if let matchIndex = tokens.firstIndex(where: { $0.caseInsensitiveCompare(trimmedChip) == .orderedSame }) {
            tokens.remove(at: matchIndex)
            return tokens.joined(separator: " ")
        }
        let pattern = chipBoundaryPattern(for: trimmedChip)
        if let matchRange = query.range(of: pattern, options: .regularExpression) {
            var stripped = query
            stripped.replaceSubrange(matchRange, with: " ")
            return stripped
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
        }
        if tokens.isEmpty {
            return trimmedChip
        }
        return (tokens + [trimmedChip]).joined(separator: " ")
    }

    private static func chipBoundaryPattern(for trimmedChip: String) -> String {
        let escaped = NSRegularExpression.escapedPattern(for: trimmedChip)
        let prefix = isASCIIAlnum(trimmedChip.first) ? "(?<![a-zA-Z0-9/])" : ""
        let suffix = isASCIIAlnum(trimmedChip.last) ? "(?![a-zA-Z0-9/])" : ""
        return "(?i)\(prefix)\(escaped)\(suffix)"
    }

    private static func isASCIIAlnum(_ character: Character?) -> Bool {
        guard let character,
              character.unicodeScalars.count == 1,
              let scalar = character.unicodeScalars.first else {
            return false
        }
        return (scalar >= "a" && scalar <= "z")
            || (scalar >= "A" && scalar <= "Z")
            || (scalar >= "0" && scalar <= "9")
    }
}
