import Foundation

/// All 9 supported image host provider types strictly matching `ImageHostModels.kt`.
public enum ImageHostProviderType: String, Sendable, Codable, Hashable, CaseIterable, Identifiable {
    case selfHosted = "self_hosted"
    case lskyPro = "lsky_pro"
    case smms = "smms"
    case imgbb = "imgbb"
    case imgur = "imgur"
    case chevereto = "chevereto"
    case github = "github"
    case s3 = "s3"
    case customHTTP = "custom_http"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .selfHosted:
            return "当前服务器图床"
        case .lskyPro:
            return "Lsky Pro (兰空)"
        case .smms:
            return "SM.MS"
        case .imgbb:
            return "ImgBB"
        case .imgur:
            return "Imgur"
        case .chevereto:
            return "Chevereto"
        case .github:
            return "GitHub 仓库"
        case .s3:
            return "S3 兼容存储"
        case .customHTTP:
            return "自定义 HTTP"
        }
    }

    public var shortLabel: String {
        switch self {
        case .selfHosted:
            return "当前服务器"
        case .lskyPro:
            return "兰空"
        case .smms:
            return "SM.MS"
        case .imgbb:
            return "ImgBB"
        case .imgur:
            return "Imgur"
        case .chevereto:
            return "Chevereto"
        case .github:
            return "GitHub"
        case .s3:
            return "S3/R2"
        case .customHTTP:
            return "自定义"
        }
    }

    /// True if this provider supports programmatic remote deletion via API.
    public var supportsDirectAPIDelete: Bool {
        switch self {
        case .selfHosted, .imgbb, .chevereto:
            return false
        case .lskyPro, .smms, .imgur, .github, .s3, .customHTTP:
            return true
        }
    }

    /// True if expiration days selector should be shown (`self_hosted` and `imgbb`).
    public var supportsExpirationDays: Bool {
        self == .selfHosted || self == .imgbb
    }

    public static func fromId(_ raw: String?) -> ImageHostProviderType {
        let clean = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if clean.isEmpty { return .customHTTP }
        if let exact = ImageHostProviderType(rawValue: clean) {
            return exact
        }
        switch clean {
        case "selfhosted":
            return .selfHosted
        case "lskypro":
            return .lskyPro
        case "customhttp":
            return .customHTTP
        default:
            return .customHTTP
        }
    }
}

/// Configurable profile for any of the 9 image host providers.
/// Secrets (`token`, `accessKey`, `headersJson`) are persisted in Keychain on iOS.
public struct ImageHostProfile: Sendable, Codable, Hashable, Identifiable {
    public static let defaultSelfHostedId = "self_hosted_default"

    public let id: String
    public let name: String
    public let type: ImageHostProviderType
    public let endpoint: String
    public let token: String
    public let accessKey: String
    public let bucketOrRepo: String
    public let regionOrBranch: String
    public let pathPrefix: String
    public let customDomain: String
    public let fileField: String
    public let headersJson: String
    public let extraFormJson: String
    public let urlJsonPath: String
    public let deleteUrlJsonPath: String
    public let pathStyle: Bool

    public init(
        id: String = "",
        name: String = "",
        type: ImageHostProviderType = .customHTTP,
        endpoint: String = "",
        token: String = "",
        accessKey: String = "",
        bucketOrRepo: String = "",
        regionOrBranch: String = "",
        pathPrefix: String = "",
        customDomain: String = "",
        fileField: String = "file",
        headersJson: String = "",
        extraFormJson: String = "",
        urlJsonPath: String = "data.url",
        deleteUrlJsonPath: String = "",
        pathStyle: Bool = true
    ) {
        self.id = id
        self.name = name
        self.type = type
        self.endpoint = endpoint
        self.token = token
        self.accessKey = accessKey
        self.bucketOrRepo = bucketOrRepo
        self.regionOrBranch = regionOrBranch
        self.pathPrefix = pathPrefix
        self.customDomain = customDomain
        self.fileField = fileField
        self.headersJson = headersJson
        self.extraFormJson = extraFormJson
        self.urlJsonPath = urlJsonPath
        self.deleteUrlJsonPath = deleteUrlJsonPath
        self.pathStyle = pathStyle
    }

    public static var defaultSelfHosted: ImageHostProfile {
        ImageHostProfile(
            id: defaultSelfHostedId,
            name: ImageHostProviderType.selfHosted.label,
            type: .selfHosted
        )
    }

    public enum CodingKeys: String, CodingKey {
        case id
        case name
        case type
        case endpoint
        case token
        case accessKey = "access_key"
        case bucketOrRepo = "bucket_or_repo"
        case regionOrBranch = "region_or_branch"
        case pathPrefix = "path_prefix"
        case customDomain = "custom_domain"
        case fileField = "file_field"
        case headersJson = "headers_json"
        case extraFormJson = "extra_form_json"
        case urlJsonPath = "url_json_path"
        case deleteUrlJsonPath = "delete_url_json_path"
        case pathStyle = "path_style"
    }

    private enum CamelCodingKeys: String, CodingKey {
        case accessKey
        case bucketOrRepo
        case regionOrBranch
        case pathPrefix
        case customDomain
        case fileField
        case headersJson
        case extraFormJson
        case urlJsonPath
        case deleteUrlJsonPath
        case pathStyle
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let camel = try decoder.container(keyedBy: CamelCodingKeys.self)
        id = (try c.decodeIfPresent(String.self, forKey: .id) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        name = (try c.decodeIfPresent(String.self, forKey: .name) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let rawType = try c.decodeIfPresent(String.self, forKey: .type)
        type = ImageHostProviderType.fromId(rawType)
        endpoint = (try c.decodeIfPresent(String.self, forKey: .endpoint) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        token = (try c.decodeIfPresent(String.self, forKey: .token) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        accessKey = (
            try c.decodeIfPresent(String.self, forKey: .accessKey)
                ?? camel.decodeIfPresent(String.self, forKey: .accessKey)
                ?? ""
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        bucketOrRepo = (
            try c.decodeIfPresent(String.self, forKey: .bucketOrRepo)
                ?? camel.decodeIfPresent(String.self, forKey: .bucketOrRepo)
                ?? ""
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        regionOrBranch = (
            try c.decodeIfPresent(String.self, forKey: .regionOrBranch)
                ?? camel.decodeIfPresent(String.self, forKey: .regionOrBranch)
                ?? ""
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        pathPrefix = (
            try c.decodeIfPresent(String.self, forKey: .pathPrefix)
                ?? camel.decodeIfPresent(String.self, forKey: .pathPrefix)
                ?? ""
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        customDomain = (
            try c.decodeIfPresent(String.self, forKey: .customDomain)
                ?? camel.decodeIfPresent(String.self, forKey: .customDomain)
                ?? ""
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        fileField = (
            try c.decodeIfPresent(String.self, forKey: .fileField)
                ?? camel.decodeIfPresent(String.self, forKey: .fileField)
                ?? "file"
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        headersJson = (
            try c.decodeIfPresent(String.self, forKey: .headersJson)
                ?? camel.decodeIfPresent(String.self, forKey: .headersJson)
                ?? ""
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        extraFormJson = (
            try c.decodeIfPresent(String.self, forKey: .extraFormJson)
                ?? camel.decodeIfPresent(String.self, forKey: .extraFormJson)
                ?? ""
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        urlJsonPath = (
            try c.decodeIfPresent(String.self, forKey: .urlJsonPath)
                ?? camel.decodeIfPresent(String.self, forKey: .urlJsonPath)
                ?? "data.url"
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        deleteUrlJsonPath = (
            try c.decodeIfPresent(String.self, forKey: .deleteUrlJsonPath)
                ?? camel.decodeIfPresent(String.self, forKey: .deleteUrlJsonPath)
                ?? ""
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        pathStyle = try c.decodeIfPresent(Bool.self, forKey: .pathStyle)
            ?? camel.decodeIfPresent(Bool.self, forKey: .pathStyle)
            ?? true
    }

    public func redactedForNonSecretStorage() -> ImageHostProfile {
        ImageHostProfile(
            id: id,
            name: name,
            type: type,
            endpoint: endpoint,
            token: "",
            accessKey: "",
            bucketOrRepo: bucketOrRepo,
            regionOrBranch: regionOrBranch,
            pathPrefix: pathPrefix,
            customDomain: customDomain,
            fileField: fileField,
            headersJson: "",
            extraFormJson: extraFormJson,
            urlJsonPath: urlJsonPath,
            deleteUrlJsonPath: deleteUrlJsonPath,
            pathStyle: pathStyle
        )
    }

    public func withSecrets(token: String, accessKey: String, headersJson: String) -> ImageHostProfile {
        ImageHostProfile(
            id: id,
            name: name,
            type: type,
            endpoint: endpoint,
            token: token,
            accessKey: accessKey,
            bucketOrRepo: bucketOrRepo,
            regionOrBranch: regionOrBranch,
            pathPrefix: pathPrefix,
            customDomain: customDomain,
            fileField: fileField,
            headersJson: headersJson,
            extraFormJson: extraFormJson,
            urlJsonPath: urlJsonPath,
            deleteUrlJsonPath: deleteUrlJsonPath,
            pathStyle: pathStyle
        )
    }

    /// Redacted subtitle matching `ImageHostModels.kt:86-143`.
    public func subtitle() -> String {
        switch type {
        case .selfHosted:
            let host = Self.extractHost(endpoint)
            let maskedToken = Self.maskSecret(token)
            if !host.isEmpty && !maskedToken.isEmpty { return "\(host) · \(maskedToken)" }
            if !host.isEmpty { return "\(host) · 默认口令" }
            if !maskedToken.isEmpty { return "当前服务器 · \(maskedToken)" }
            return "跟随当前已登录服务器"
        case .lskyPro:
            let host = Self.extractHost(endpoint).isEmpty ? "未填地址" : Self.extractHost(endpoint)
            let strategy = bucketOrRepo.trimmingCharacters(in: .whitespacesAndNewlines)
            let sec = Self.maskSecret(token).isEmpty ? "免Token" : Self.maskSecret(token)
            let items = [host, strategy.isEmpty ? nil : "策略 \(strategy)", sec].compactMap { $0 }
            return items.joined(separator: " · ")
        case .smms:
            let host = Self.extractHost(endpoint).isEmpty ? "smms.app" : Self.extractHost(endpoint)
            let sec = Self.maskSecret(token).isEmpty ? "未填Token" : Self.maskSecret(token)
            return "\(host) · \(sec)"
        case .imgbb:
            let host = Self.extractHost(endpoint).isEmpty ? "api.imgbb.com" : Self.extractHost(endpoint)
            let sec = Self.maskSecret(token).isEmpty ? "未填Key" : Self.maskSecret(token)
            return "\(host) · \(sec)"
        case .imgur:
            let host = Self.extractHost(endpoint).isEmpty ? "api.imgur.com" : Self.extractHost(endpoint)
            let firstSec = Self.maskSecret(token)
            let secondSec = Self.maskSecret(accessKey)
            let sec = !firstSec.isEmpty ? firstSec : (!secondSec.isEmpty ? secondSec : "未填凭证")
            return "\(host) · \(sec)"
        case .chevereto:
            let host = Self.extractHost(endpoint).isEmpty ? "未填地址" : Self.extractHost(endpoint)
            let sec = Self.maskSecret(token).isEmpty ? "未填Key" : Self.maskSecret(token)
            return "\(host) · \(sec)"
        case .github:
            let trimmedRepo = bucketOrRepo.trimmingCharacters(in: .whitespacesAndNewlines)
            let repo = trimmedRepo.isEmpty ? "未填仓库" : trimmedRepo
            let trimmedBranch = regionOrBranch.trimmingCharacters(in: .whitespacesAndNewlines)
            let branch = trimmedBranch.isEmpty ? "main" : trimmedBranch
            let sec = Self.maskSecret(token).isEmpty ? "未填Token" : Self.maskSecret(token)
            return "\(repo)@\(branch) · \(sec)"
        case .s3:
            let trimmedBucket = bucketOrRepo.trimmingCharacters(in: .whitespacesAndNewlines)
            let bucket = trimmedBucket.isEmpty ? "未填Bucket" : trimmedBucket
            let domainHost = Self.extractHost(customDomain)
            let epHost = Self.extractHost(endpoint)
            let host = !domainHost.isEmpty ? domainHost : (!epHost.isEmpty ? epHost : "未填Endpoint")
            let akSec = Self.maskSecret(accessKey)
            let skSec = Self.maskSecret(token)
            let sec = !akSec.isEmpty ? akSec : (!skSec.isEmpty ? skSec : "未填密钥")
            return "\(bucket) · \(host) · \(sec)"
        case .customHTTP:
            let host = Self.extractHost(endpoint).isEmpty ? "未填地址" : Self.extractHost(endpoint)
            let trimmedField = fileField.trimmingCharacters(in: .whitespacesAndNewlines)
            let field = trimmedField.isEmpty ? "file" : trimmedField
            let trimmedPath = urlJsonPath.trimmingCharacters(in: .whitespacesAndNewlines)
            let path = trimmedPath.isEmpty ? "data.url" : trimmedPath
            return "\(host) · \(field) → \(path)"
        }
    }

    public static func maskSecret(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return "" }
        if s.count <= 8 { return "****" }
        if s.count <= 12 { return "\(s.prefix(2))****\(s.suffix(2))" }
        return "\(s.prefix(3))****\(s.suffix(4))"
    }

    private static func extractHost(_ rawUrl: String) -> String {
        let clean = rawUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty { return "" }
        if let url = URL(string: clean), let host = url.host, !host.isEmpty {
            if let port = url.port {
                return "\(host):\(port)"
            }
            return host
        }
        var fallback = clean
        if fallback.hasPrefix("https://") { fallback.removeFirst("https://".count) }
        if fallback.hasPrefix("http://") { fallback.removeFirst("http://".count) }
        if let slashIdx = fallback.firstIndex(of: "/") {
            fallback = String(fallback[..<slashIdx])
        }
        return String(fallback.prefix(32))
    }
}

/// Four copy/export share link formats with exact escaping matching `ImageHostStorage.kt:308-350`.
public enum ShareLinkFormat: String, Sendable, Codable, Hashable, CaseIterable, Identifiable {
    case directUrl = "url"
    case markdown = "markdown"
    case html = "html"
    case bbcode = "bbcode"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .directUrl:
            return "直链"
        case .markdown:
            return "Markdown"
        case .html:
            return "HTML <img>"
        case .bbcode:
            return "BBCode"
        }
    }

    public static func format(url: String, title: String = "", as format: ShareLinkFormat) -> String {
        let cleanUrl = url
            .replacingOccurrences(of: #"[\r\n]+"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanUrl.isEmpty else { return "" }
        let formatted = formatAll(url: cleanUrl, title: title)
        switch format {
        case .directUrl:
            return cleanUrl
        case .markdown:
            return formatted.markdown
        case .html:
            return formatted.html
        case .bbcode:
            return formatted.bbcode
        }
    }

    public static func formatAll(url: String, title: String = "") -> (markdown: String, html: String, bbcode: String) {
        let cleanUrl = url
            .replacingOccurrences(of: #"[\r\n]+"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanUrl.isEmpty else { return ("", "", "") }

        let normalizedTitle = title
            .replacingOccurrences(of: #"[\r\n]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let truncated = String(normalizedTitle.prefix(80))
        let baseTitle = truncated.isEmpty ? "image" : truncated

        let strippedBrackets = baseTitle
            .replacingOccurrences(of: "[", with: "")
            .replacingOccurrences(of: "]", with: "")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let mdAlt = strippedBrackets.isEmpty ? "image" : strippedBrackets

        let htmlAlt = escapeHTMLAttribute(baseTitle)
        let htmlUrl = escapeHTMLAttribute(cleanUrl)

        return (
            markdown: "![\(mdAlt)](\(cleanUrl))",
            html: "<img src=\"\(htmlUrl)\" alt=\"\(htmlAlt)\" />",
            bbcode: "[img]\(cleanUrl)[/img]"
        )
    }

    public static func escapeHTMLAttribute(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        var out = String()
        out.reserveCapacity(raw.count + 8)
        for ch in raw {
            switch ch {
            case "&":
                out.append("&amp;")
            case "\"":
                out.append("&quot;")
            case "<":
                out.append("&lt;")
            case ">":
                out.append("&gt;")
            case "\r", "\n":
                out.append(" ")
            default:
                out.append(ch)
            }
        }
        return out
    }
}

/// Self-hosted share quality variant (`preview` vs `original`).
public enum SelfHostedShareVariant: String, Sendable, Codable, Hashable, CaseIterable {
    case preview = "preview"
    case original = "original"
}

/// Self-hosted public share record returned by `/api/shares` (matches Android `PublicShareInfo`).
public struct SelfHostedShareRecord: Sendable, Codable, Hashable, Identifiable {
    public var id: String { code }
    public let code: String
    public let libraryId: String
    public let itemId: String
    public let variant: String
    public let ext: String
    public let mime: String
    public let isPrivate: Bool
    public let title: String
    public let expiresAt: Int64
    public let hitCount: Int
    public let lastHitAt: Int64
    public let createdAt: Int64
    public let path: String
    public let url: String
    public let cnUrl: String
    public let markdown: String
    public let html: String
    public let bbcode: String
    public let cnMarkdown: String
    public let thumbUrl: String
    public let exists: Bool
    public let reused: Bool

    public init(
        code: String,
        libraryId: String = "",
        itemId: String = "",
        variant: String = "preview",
        ext: String = "jpg",
        mime: String = "image/jpeg",
        isPrivate: Bool = false,
        title: String = "",
        expiresAt: Int64 = 0,
        hitCount: Int = 0,
        lastHitAt: Int64 = 0,
        createdAt: Int64 = 0,
        path: String = "",
        url: String = "",
        cnUrl: String = "",
        markdown: String = "",
        html: String = "",
        bbcode: String = "",
        cnMarkdown: String = "",
        thumbUrl: String = "",
        exists: Bool = true,
        reused: Bool = false
    ) {
        self.code = code
        self.libraryId = libraryId
        self.itemId = itemId
        self.variant = variant
        self.ext = ext
        self.mime = mime
        self.isPrivate = isPrivate
        self.title = title
        self.expiresAt = expiresAt
        self.hitCount = hitCount
        self.lastHitAt = lastHitAt
        self.createdAt = createdAt
        self.path = path
        self.url = url
        self.cnUrl = cnUrl
        self.markdown = markdown
        self.html = html
        self.bbcode = bbcode
        self.cnMarkdown = cnMarkdown
        self.thumbUrl = thumbUrl
        self.exists = exists
        self.reused = reused
    }

    public enum CodingKeys: String, CodingKey {
        case code
        case libraryId = "library_id"
        case itemId = "item_id"
        case variant
        case ext
        case mime
        case isPrivate = "is_private"
        case title
        case expiresAt = "expires_at"
        case hitCount = "hit_count"
        case lastHitAt = "last_hit_at"
        case createdAt = "created_at"
        case path
        case url
        case cnUrl = "cn_url"
        case markdown
        case html
        case bbcode
        case cnMarkdown = "cn_markdown"
        case thumbUrl = "thumb_url"
        case exists
        case reused
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = try c.decodeIfPresent(String.self, forKey: .code) ?? ""
        libraryId = try c.decodeIfPresent(String.self, forKey: .libraryId) ?? ""
        itemId = try c.decodeIfPresent(String.self, forKey: .itemId) ?? ""
        variant = try c.decodeIfPresent(String.self, forKey: .variant) ?? "preview"
        ext = try c.decodeIfPresent(String.self, forKey: .ext) ?? "jpg"
        mime = try c.decodeIfPresent(String.self, forKey: .mime) ?? "image/jpeg"
        isPrivate = try c.decodeIfPresent(Bool.self, forKey: .isPrivate) ?? false
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        expiresAt = try c.decodeIfPresent(Int64.self, forKey: .expiresAt) ?? 0
        hitCount = try c.decodeIfPresent(Int.self, forKey: .hitCount) ?? 0
        lastHitAt = try c.decodeIfPresent(Int64.self, forKey: .lastHitAt) ?? 0
        createdAt = try c.decodeIfPresent(Int64.self, forKey: .createdAt) ?? 0
        path = try c.decodeIfPresent(String.self, forKey: .path) ?? ""
        url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
        cnUrl = try c.decodeIfPresent(String.self, forKey: .cnUrl) ?? ""
        markdown = try c.decodeIfPresent(String.self, forKey: .markdown) ?? ""
        html = try c.decodeIfPresent(String.self, forKey: .html) ?? ""
        bbcode = try c.decodeIfPresent(String.self, forKey: .bbcode) ?? ""
        cnMarkdown = try c.decodeIfPresent(String.self, forKey: .cnMarkdown) ?? ""
        thumbUrl = try c.decodeIfPresent(String.self, forKey: .thumbUrl) ?? ""
        exists = try c.decodeIfPresent(Bool.self, forKey: .exists) ?? true
        reused = try c.decodeIfPresent(Bool.self, forKey: .reused) ?? false
    }
}

public typealias PublicShareInfo = SelfHostedShareRecord

/// Response payload from `POST /api/shares` and `GET /api/shares`.
public struct SelfHostedSharesResponse: Sendable, Codable, Hashable {
    public let ok: Bool
    public let publicBaseUrl: String
    public let cnBaseUrl: String
    public let globalCdnConfigured: Bool
    public let total: Int
    public let shares: [SelfHostedShareRecord]
    public let requirePrivateConfirm: Bool
    public let error: String

    public init(
        ok: Bool = false,
        publicBaseUrl: String = "",
        cnBaseUrl: String = "",
        globalCdnConfigured: Bool = false,
        total: Int = 0,
        shares: [SelfHostedShareRecord] = [],
        requirePrivateConfirm: Bool = false,
        error: String = ""
    ) {
        self.ok = ok
        self.publicBaseUrl = publicBaseUrl
        self.cnBaseUrl = cnBaseUrl
        self.globalCdnConfigured = globalCdnConfigured
        self.total = total
        self.shares = shares
        self.requirePrivateConfirm = requirePrivateConfirm
        self.error = error
    }

    public enum CodingKeys: String, CodingKey {
        case ok
        case publicBaseUrl = "public_base_url"
        case cnBaseUrl = "cn_base_url"
        case globalCdnConfigured = "global_cdn_configured"
        case total
        case shares
        case requirePrivateConfirm = "require_private_confirm"
        case error
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        publicBaseUrl = try c.decodeIfPresent(String.self, forKey: .publicBaseUrl) ?? ""
        cnBaseUrl = try c.decodeIfPresent(String.self, forKey: .cnBaseUrl) ?? ""
        globalCdnConfigured = try c.decodeIfPresent(Bool.self, forKey: .globalCdnConfigured) ?? false
        let decodedShares = try c.decodeIfPresent([SelfHostedShareRecord].self, forKey: .shares) ?? []
        shares = decodedShares
        total = try c.decodeIfPresent(Int.self, forKey: .total) ?? decodedShares.count
        requirePrivateConfirm = try c.decodeIfPresent(Bool.self, forKey: .requirePrivateConfirm) ?? false
        error = try c.decodeIfPresent(String.self, forKey: .error) ?? ""
    }
}

/// Locally persisted external image host upload history entry (FIFO capped at 500 records).
public struct ExternalShareRecord: Sendable, Codable, Hashable, Identifiable {
    public let id: String
    public let profileId: String
    public let profileName: String
    public let providerType: String
    public let libraryId: String
    public let itemId: String
    public let title: String
    public let url: String
    public let markdown: String
    public let html: String
    public let bbcode: String
    public let deleteUrl: String
    public let deleteToken: String
    public let thumbUrl: String
    public let isPrivate: Bool
    public let createdAt: Int64

    public init(
        id: String,
        profileId: String,
        profileName: String,
        providerType: String,
        libraryId: String = "",
        itemId: String = "",
        title: String = "",
        url: String,
        markdown: String = "",
        html: String = "",
        bbcode: String = "",
        deleteUrl: String = "",
        deleteToken: String = "",
        thumbUrl: String = "",
        isPrivate: Bool = false,
        createdAt: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        self.id = id
        self.profileId = profileId
        self.profileName = profileName
        self.providerType = providerType
        self.libraryId = libraryId
        self.itemId = itemId
        self.title = title
        self.url = url
        let formatted = ShareLinkFormat.formatAll(url: url, title: title)
        self.markdown = markdown.isEmpty ? formatted.markdown : markdown
        self.html = html.isEmpty ? formatted.html : html
        self.bbcode = bbcode.isEmpty ? formatted.bbcode : bbcode
        self.deleteUrl = deleteUrl
        self.deleteToken = deleteToken
        self.thumbUrl = thumbUrl
        self.isPrivate = isPrivate
        self.createdAt = createdAt
    }

    public enum CodingKeys: String, CodingKey {
        case id
        case profileId = "profile_id"
        case profileName = "profile_name"
        case providerType = "provider_type"
        case libraryId = "library_id"
        case itemId = "item_id"
        case title
        case url
        case markdown
        case html
        case bbcode
        case deleteUrl = "delete_url"
        case deleteToken = "delete_token"
        case thumbUrl = "thumb_url"
        case isPrivate = "is_private"
        case createdAt = "created_at"
    }

    private enum CamelCodingKeys: String, CodingKey {
        case profileId
        case profileName
        case providerType
        case libraryId
        case itemId
        case deleteUrl
        case deleteToken
        case thumbUrl
        case isPrivate
        case createdAt
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let camel = try decoder.container(keyedBy: CamelCodingKeys.self)
        id = (try c.decodeIfPresent(String.self, forKey: .id) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        profileId = (
            try c.decodeIfPresent(String.self, forKey: .profileId)
                ?? camel.decodeIfPresent(String.self, forKey: .profileId)
                ?? ""
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        profileName = (
            try c.decodeIfPresent(String.self, forKey: .profileName)
                ?? camel.decodeIfPresent(String.self, forKey: .profileName)
                ?? ""
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        providerType = (
            try c.decodeIfPresent(String.self, forKey: .providerType)
                ?? camel.decodeIfPresent(String.self, forKey: .providerType)
                ?? ""
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        libraryId = (
            try c.decodeIfPresent(String.self, forKey: .libraryId)
                ?? camel.decodeIfPresent(String.self, forKey: .libraryId)
                ?? ""
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        itemId = (
            try c.decodeIfPresent(String.self, forKey: .itemId)
                ?? camel.decodeIfPresent(String.self, forKey: .itemId)
                ?? ""
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        title = (try c.decodeIfPresent(String.self, forKey: .title) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        url = (try c.decodeIfPresent(String.self, forKey: .url) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        markdown = (try c.decodeIfPresent(String.self, forKey: .markdown) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        html = (try c.decodeIfPresent(String.self, forKey: .html) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        bbcode = (try c.decodeIfPresent(String.self, forKey: .bbcode) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        deleteUrl = (
            try c.decodeIfPresent(String.self, forKey: .deleteUrl)
                ?? camel.decodeIfPresent(String.self, forKey: .deleteUrl)
                ?? ""
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        deleteToken = (
            try c.decodeIfPresent(String.self, forKey: .deleteToken)
                ?? camel.decodeIfPresent(String.self, forKey: .deleteToken)
                ?? ""
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        thumbUrl = (
            try c.decodeIfPresent(String.self, forKey: .thumbUrl)
                ?? camel.decodeIfPresent(String.self, forKey: .thumbUrl)
                ?? ""
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        isPrivate = try c.decodeIfPresent(Bool.self, forKey: .isPrivate)
            ?? camel.decodeIfPresent(Bool.self, forKey: .isPrivate)
            ?? false
        createdAt = try c.decodeIfPresent(Int64.self, forKey: .createdAt)
            ?? camel.decodeIfPresent(Int64.self, forKey: .createdAt)
            ?? Int64(Date().timeIntervalSince1970 * 1000)
    }
}

public typealias ExternalImageShareRecord = ExternalShareRecord

/// Upload result returned by `ImageHostClientProtocol.uploadFile(...)`.
public struct ImageHostUploadResult: Sendable, Codable, Hashable {
    public let ok: Bool
    public let url: String
    public let deleteUrl: String
    public let deleteToken: String
    public let thumbUrl: String
    public let markdown: String
    public let html: String
    public let bbcode: String
    public let record: ExternalShareRecord?
    public let error: String

    public init(
        ok: Bool,
        url: String = "",
        deleteUrl: String = "",
        deleteToken: String = "",
        thumbUrl: String = "",
        markdown: String = "",
        html: String = "",
        bbcode: String = "",
        record: ExternalShareRecord? = nil,
        error: String = ""
    ) {
        self.ok = ok
        self.url = url
        self.deleteUrl = deleteUrl
        self.deleteToken = deleteToken
        self.thumbUrl = thumbUrl
        self.markdown = markdown
        self.html = html
        self.bbcode = bbcode
        self.record = record
        self.error = error
    }
}

/// Connection test result returned by `ImageHostClientProtocol.testConnection(...)`.
public struct ImageHostTestResult: Sendable, Codable, Hashable {
    public let ok: Bool
    public let message: String

    public init(ok: Bool, message: String) {
        self.ok = ok
        self.message = message
    }
}

/// Remote delete result returned by `ImageHostClientProtocol.deleteRemote(...)`.
public struct ImageHostDeleteResult: Sendable, Codable, Hashable {
    public let ok: Bool
    public let message: String
    public let requiresManualDelete: Bool
    public let manualDeleteUrl: String

    public init(
        ok: Bool,
        message: String,
        requiresManualDelete: Bool = false,
        manualDeleteUrl: String = ""
    ) {
        self.ok = ok
        self.message = message
        self.requiresManualDelete = requiresManualDelete
        self.manualDeleteUrl = manualDeleteUrl
    }
}
