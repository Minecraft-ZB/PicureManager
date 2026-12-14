import Foundation
import UniformTypeIdentifiers

/// Pure Apple-native multi-image-host engine (zero third-party dependencies, Extension-safe).
/// 1:1 port of Android `ImageHostClient.kt` covering all 9 `ImageHostProviderType` implementations:
/// `self_hosted`, `lsky_pro`, `smms`, `imgbb`, `imgur`, `chevereto`, `github`, `s3`, and `custom_http`.
public actor ImageHostClient: ImageHostClientProtocol {
    public static let connectTimeoutSeconds: TimeInterval = 15
    public static let uploadReadTimeoutSeconds: TimeInterval = 90
    public static let apiReadTimeoutSeconds: TimeInterval = 30
    public static let testTimeoutSeconds: TimeInterval = 15
    public static let githubMaxBytes: Int64 = 25 * 1024 * 1024

    public static let defaultUserAgent = "QuBaoBao-iOS/1.13"
    public static let browserUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 "
            + "(KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1 QuBaoBao/1.13"

    private let uploadChannel: SessionChannel
    private let apiChannel: SessionChannel
    private let testChannel: SessionChannel
    private let dateProvider: @Sendable () -> Date

    public init(
        configuration: URLSessionConfiguration? = nil,
        dateProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        let baseConfig = configuration ?? URLSessionConfiguration.ephemeral

        self.dateProvider = dateProvider
        self.uploadChannel = Self.makeChannel(
            baseConfiguration: baseConfig,
            requestTimeout: Self.uploadReadTimeoutSeconds,
            resourceTimeout: max(Self.uploadReadTimeoutSeconds * 2, 180)
        )
        self.apiChannel = Self.makeChannel(
            baseConfiguration: baseConfig,
            requestTimeout: Self.apiReadTimeoutSeconds,
            resourceTimeout: max(Self.apiReadTimeoutSeconds * 2, 60)
        )
        self.testChannel = Self.makeChannel(
            baseConfiguration: baseConfig,
            requestTimeout: Self.testTimeoutSeconds,
            resourceTimeout: max(Self.testTimeoutSeconds * 2, 30)
        )
    }

    deinit {
        uploadChannel.session.finishTasksAndInvalidate()
        apiChannel.session.finishTasksAndInvalidate()
        testChannel.session.finishTasksAndInvalidate()
    }

    // MARK: - ImageHostClientProtocol

    public func uploadFile(
        profile: ImageHostProfile,
        fileURL: URL,
        fileName: String,
        mimeType: String,
        title: String = "",
        libraryId: String = "",
        itemId: String = "",
        isPrivate: Bool = false,
        expiresDays: Int = 0
    ) async -> ImageHostUploadResult {
        guard let fileSize = regularFileSize(at: fileURL), fileSize > 0 else {
            return ImageHostUploadResult(ok: false, error: "待上传文件不存在或为空")
        }

        let trimmedFileName = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidateName = trimmedFileName.isEmpty ? fileURL.lastPathComponent : trimmedFileName
        let safeName = Self.sanitizeUploadFileName(fileName: candidateName, mimeType: mimeType)
        let trimmedMime = mimeType.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeMime = trimmedMime.isEmpty ? Self.guessMimeType(fileName: safeName) : trimmedMime
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeTitle = trimmedTitle.isEmpty ? safeName : trimmedTitle

        do {
            switch profile.type {
            case .selfHosted:
                return ImageHostUploadResult(ok: false, error: "当前服务器图床请使用内置外链通道")
            case .lskyPro:
                return try await uploadLskyPro(
                    profile: profile,
                    fileURL: fileURL,
                    fileName: safeName,
                    mimeType: safeMime,
                    title: safeTitle,
                    libraryId: libraryId,
                    itemId: itemId,
                    isPrivate: isPrivate
                )
            case .smms:
                return try await uploadSmms(
                    profile: profile,
                    fileURL: fileURL,
                    fileName: safeName,
                    mimeType: safeMime,
                    title: safeTitle,
                    libraryId: libraryId,
                    itemId: itemId,
                    isPrivate: isPrivate
                )
            case .imgbb:
                return try await uploadImgBb(
                    profile: profile,
                    fileURL: fileURL,
                    fileName: safeName,
                    mimeType: safeMime,
                    title: safeTitle,
                    libraryId: libraryId,
                    itemId: itemId,
                    isPrivate: isPrivate,
                    expiresDays: expiresDays
                )
            case .imgur:
                return try await uploadImgur(
                    profile: profile,
                    fileURL: fileURL,
                    fileName: safeName,
                    mimeType: safeMime,
                    title: safeTitle,
                    libraryId: libraryId,
                    itemId: itemId,
                    isPrivate: isPrivate
                )
            case .chevereto:
                return try await uploadChevereto(
                    profile: profile,
                    fileURL: fileURL,
                    fileName: safeName,
                    mimeType: safeMime,
                    title: safeTitle,
                    libraryId: libraryId,
                    itemId: itemId,
                    isPrivate: isPrivate
                )
            case .github:
                return try await uploadGitHub(
                    profile: profile,
                    fileURL: fileURL,
                    fileSize: fileSize,
                    fileName: safeName,
                    mimeType: safeMime,
                    title: safeTitle,
                    libraryId: libraryId,
                    itemId: itemId,
                    isPrivate: isPrivate
                )
            case .s3:
                return try await uploadS3(
                    profile: profile,
                    fileURL: fileURL,
                    fileSize: fileSize,
                    fileName: safeName,
                    mimeType: safeMime,
                    title: safeTitle,
                    libraryId: libraryId,
                    itemId: itemId,
                    isPrivate: isPrivate
                )
            case .customHTTP:
                return try await uploadCustomHTTP(
                    profile: profile,
                    fileURL: fileURL,
                    fileName: safeName,
                    mimeType: safeMime,
                    title: safeTitle,
                    libraryId: libraryId,
                    itemId: itemId,
                    isPrivate: isPrivate
                )
            }
        } catch {
            return ImageHostUploadResult(ok: false, error: Self.formatExceptionError(error, fallback: "上传失败"))
        }
    }

    public func deleteRemote(
        profile: ImageHostProfile?,
        record: ExternalShareRecord
    ) async -> ImageHostDeleteResult {
        let provider = profile?.type ?? ImageHostProviderType.fromId(record.providerType)
        do {
            switch provider {
            case .selfHosted:
                return ImageHostDeleteResult(ok: false, message: "自建图床请在服务器外链页撤销")
            case .lskyPro:
                return try await deleteLskyPro(profile: profile, record: record)
            case .smms:
                return try await deleteSmms(record: record)
            case .imgbb:
                return ImageHostDeleteResult(
                    ok: false,
                    message: "ImgBB 需通过删除链接手动删除",
                    requiresManualDelete: true,
                    manualDeleteUrl: record.deleteUrl.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            case .imgur:
                return try await deleteImgur(profile: profile, record: record)
            case .chevereto:
                return ImageHostDeleteResult(
                    ok: false,
                    message: "Chevereto 需通过删除链接手动删除",
                    requiresManualDelete: true,
                    manualDeleteUrl: record.deleteUrl.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            case .github:
                return try await deleteGitHub(profile: profile, record: record)
            case .s3:
                return try await deleteS3(profile: profile, record: record)
            case .customHTTP:
                return try await deleteCustomHTTP(profile: profile, record: record)
            }
        } catch {
            return ImageHostDeleteResult(ok: false, message: Self.formatExceptionError(error, fallback: "远端删除失败"))
        }
    }

    public func testConnection(
        profile: ImageHostProfile,
        fallbackServerUrl: String = "",
        fallbackToken: String = ""
    ) async -> ImageHostTestResult {
        do {
            switch profile.type {
            case .selfHosted:
                return try await testSelfHosted(
                    profile: profile,
                    fallbackServerUrl: fallbackServerUrl,
                    fallbackToken: fallbackToken
                )
            case .lskyPro:
                return try await testLskyPro(profile: profile)
            case .smms:
                return try await testSmms(profile: profile)
            case .imgbb:
                return try await testImgBb(profile: profile)
            case .imgur:
                return try await testImgur(profile: profile)
            case .chevereto:
                return try await testChevereto(profile: profile)
            case .github:
                return try await testGitHub(profile: profile)
            case .s3:
                return try await testS3(profile: profile)
            case .customHTTP:
                return try await testCustomHTTP(profile: profile)
            }
        } catch {
            return ImageHostTestResult(ok: false, message: Self.formatExceptionError(error, fallback: "连接测试失败"))
        }
    }

    // MARK: - Public Static Helpers (1:1 Parity with ImageHostClient.kt)

    public static func extractJsonPath(rawBody: String, dotPath: String) -> String {
        JSONPathExtractor.extract(rawBody: rawBody, dotPath: dotPath)
    }

    public static func resolveSafeFileExt(fileName: String, mimeType: String) -> String {
        let baseName = leafComponent(of: fileName.trimmingCharacters(in: .whitespacesAndNewlines))
        let rawExt = if let dotIdx = baseName.lastIndex(of: ".") {
            String(baseName[baseName.index(after: dotIdx)...]).lowercased()
        } else {
            ""
        }
        let cleanExt = String(rawExt.filter { ($0 >= "a" && $0 <= "z") || ($0 >= "0" && $0 <= "9") })
        let blockedExts: Set = ["tmp", "temp", "part", "bin"]
        if (2 ... 6).contains(cleanExt.count),
           cleanExt.contains(where: { $0 >= "a" && $0 <= "z" }),
           !blockedExts.contains(cleanExt) {
            return cleanExt == "jpeg" ? "jpg" : cleanExt
        }

        let cleanMime = mimeType
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ";", maxSplits: 1)
            .first
            .map { String($0).lowercased() } ?? ""

        switch cleanMime {
        case "image/jpeg", "image/jpg":
            return "jpg"
        case "image/png":
            return "png"
        case "image/gif":
            return "gif"
        case "image/webp":
            return "webp"
        case "image/bmp":
            return "bmp"
        case "image/avif":
            return "avif"
        case "image/heic":
            return "heic"
        case "image/heif":
            return "heif"
        case "image/svg+xml":
            return "svg"
        case "image/tiff":
            return "tiff"
        case "image/x-icon", "image/vnd.microsoft.icon":
            return "ico"
        case "video/mp4":
            return "mp4"
        case "video/quicktime":
            return "mov"
        case "video/webm":
            return "webm"
        case "video/x-matroska":
            return "mkv"
        default:
            if !cleanMime.isEmpty,
               let utType = UTType(mimeType: cleanMime),
               let mapped = utType.preferredFilenameExtension?.lowercased() {
                let filtered = String(mapped.filter { ($0 >= "a" && $0 <= "z") || ($0 >= "0" && $0 <= "9") })
                if !filtered.isEmpty {
                    return filtered == "jpeg" ? "jpg" : filtered
                }
            }
            return "jpg"
        }
    }

    public static func guessMimeType(fileName: String, fallback: String = "image/jpeg") -> String {
        let trimmedFallback = fallback.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedFallback = trimmedFallback.isEmpty ? "image/jpeg" : trimmedFallback
        let baseName = leafComponent(of: fileName.trimmingCharacters(in: .whitespacesAndNewlines))
        let ext = if let dotIdx = baseName.lastIndex(of: ".") {
            String(baseName[baseName.index(after: dotIdx)...]).lowercased()
        } else {
            ""
        }
        guard !ext.isEmpty else { return resolvedFallback }

        switch ext {
        case "jpg", "jpeg", "jpe":
            return "image/jpeg"
        case "png":
            return "image/png"
        case "gif":
            return "image/gif"
        case "webp":
            return "image/webp"
        case "bmp":
            return "image/bmp"
        case "avif":
            return "image/avif"
        case "heic":
            return "image/heic"
        case "heif":
            return "image/heif"
        case "svg":
            return "image/svg+xml"
        case "ico":
            return "image/x-icon"
        case "tif", "tiff":
            return "image/tiff"
        case "mp4":
            return "video/mp4"
        case "mov":
            return "video/quicktime"
        case "mkv":
            return "video/x-matroska"
        case "webm":
            return "video/webm"
        case "avi":
            return "video/x-msvideo"
        default:
            if let utType = UTType(filenameExtension: ext),
               let mime = utType.preferredMIMEType,
               !mime.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return mime
            }
            return resolvedFallback
        }
    }

    // MARK: - Provider Implementations: Upload

    private func uploadLskyPro(
        profile: ImageHostProfile,
        fileURL: URL,
        fileName: String,
        mimeType: String,
        title: String,
        libraryId: String,
        itemId: String,
        isPrivate: Bool
    ) async throws -> ImageHostUploadResult {
        guard let uploadUrl = Self.normalizeApiEndpoint(profile.endpoint, defaultSuffix: "/api/v1/upload") else {
            return ImageHostUploadResult(ok: false, error: "请填写有效的 Lsky Pro 地址")
        }
        var headers: [(String, String)] = [
            ("Accept", "application/json"),
            ("User-Agent", Self.defaultUserAgent),
        ]
        let tok = profile.token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tok.isEmpty {
            headers.append(("Authorization", "Bearer \(tok)"))
        }
        var fields: [(name: String, value: String)] = []
        let strategyId = profile.bucketOrRepo.trimmingCharacters(in: .whitespacesAndNewlines)
        if !strategyId.isEmpty {
            fields.append(("strategy_id", strategyId))
        }

        let reply = try await postMultipart(
            requestUrl: uploadUrl,
            headers: headers,
            textFields: fields,
            fileField: "file",
            fileURL: fileURL,
            fileName: fileName,
            mimeType: mimeType
        )
        let json = JSONPathExtractor.parseJSONObjectSafe(reply.body)
        if !(200 ... 299).contains(reply.code)
            || json == nil
            || !JSONPathExtractor.optBool(json ?? [:], key: "status", default: false) {
            return ImageHostUploadResult(
                ok: false,
                error: JSONPathExtractor.extractErrorMessage(
                    statusCode: reply.code,
                    rawBody: reply.body,
                    fallback: "Lsky Pro 上传失败"
                )
            )
        }

        let primaryUrl = JSONPathExtractor.extract(rawBody: reply.body, dotPath: "data.links.url")
        let url = primaryUrl.isEmpty
            ? JSONPathExtractor.extract(rawBody: reply.body, dotPath: "data.url")
            : primaryUrl
        if url.isEmpty {
            return ImageHostUploadResult(
                ok: false,
                error: JSONPathExtractor.extractErrorMessage(
                    statusCode: reply.code,
                    rawBody: reply.body,
                    fallback: "Lsky Pro 未返回图片链接"
                )
            )
        }
        let deleteToken = JSONPathExtractor.extract(rawBody: reply.body, dotPath: "data.key")
        let thumbUrl = JSONPathExtractor.extract(rawBody: reply.body, dotPath: "data.links.thumbnail_url")
        return buildSuccessResult(
            profile: profile,
            url: url,
            deleteUrl: "",
            deleteToken: deleteToken,
            thumbUrl: thumbUrl,
            title: title,
            libraryId: libraryId,
            itemId: itemId,
            isPrivate: isPrivate
        )
    }

    private func uploadSmms(
        profile: ImageHostProfile,
        fileURL: URL,
        fileName: String,
        mimeType: String,
        title: String,
        libraryId: String,
        itemId: String,
        isPrivate: Bool
    ) async throws -> ImageHostUploadResult {
        let token = profile.token.trimmingCharacters(in: .whitespacesAndNewlines)
        if token.isEmpty {
            return ImageHostUploadResult(ok: false, error: "请填写 SM.MS API Token")
        }
        let rawEndpoint = profile.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let uploadUrl = rawEndpoint.isEmpty ? "https://smms.app/api/v2/upload" : rawEndpoint
        if !Self.isValidHttpUrl(uploadUrl) {
            return ImageHostUploadResult(ok: false, error: "SM.MS 接口地址无效")
        }
        // SM.MS strictly requires raw API token WITHOUT "Bearer " prefix + browser User-Agent.
        let headers: [(String, String)] = [
            ("Authorization", token),
            ("Accept", "application/json"),
            ("User-Agent", Self.browserUserAgent),
        ]

        let reply = try await postMultipart(
            requestUrl: uploadUrl,
            headers: headers,
            textFields: [],
            fileField: "smfile",
            fileURL: fileURL,
            fileName: fileName,
            mimeType: mimeType
        )
        guard let json = JSONPathExtractor.parseJSONObjectSafe(reply.body) else {
            return ImageHostUploadResult(
                ok: false,
                error: JSONPathExtractor.extractErrorMessage(
                    statusCode: reply.code,
                    rawBody: reply.body,
                    fallback: "SM.MS 上传失败"
                )
            )
        }

        let repeatedImageUrl = JSONPathExtractor.optString(json, key: "images")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let isRepeated = JSONPathExtractor.optString(json, key: "code") == "image_repeated"
            && !repeatedImageUrl.isEmpty
        let ok = ((200 ... 299).contains(reply.code)
            && JSONPathExtractor.optBool(json, key: "success", default: false))
            || isRepeated
        if !ok {
            return ImageHostUploadResult(
                ok: false,
                error: JSONPathExtractor.extractErrorMessage(
                    statusCode: reply.code,
                    rawBody: reply.body,
                    fallback: "SM.MS 上传失败"
                )
            )
        }

        let url = isRepeated
            ? repeatedImageUrl
            : JSONPathExtractor.extract(rawBody: reply.body, dotPath: "data.url")
        if url.isEmpty {
            return ImageHostUploadResult(ok: false, error: "SM.MS 未返回图片链接")
        }
        let deleteUrl = JSONPathExtractor.extract(rawBody: reply.body, dotPath: "data.delete")
        return buildSuccessResult(
            profile: profile,
            url: url,
            deleteUrl: deleteUrl,
            deleteToken: "",
            thumbUrl: "",
            title: title,
            libraryId: libraryId,
            itemId: itemId,
            isPrivate: isPrivate
        )
    }

    private func uploadImgBb(
        profile: ImageHostProfile,
        fileURL: URL,
        fileName: String,
        mimeType: String,
        title: String,
        libraryId: String,
        itemId: String,
        isPrivate: Bool,
        expiresDays: Int
    ) async throws -> ImageHostUploadResult {
        let apiKey = profile.token.trimmingCharacters(in: .whitespacesAndNewlines)
        if apiKey.isEmpty {
            return ImageHostUploadResult(ok: false, error: "请填写 ImgBB API Key")
        }
        let rawEndpoint = profile.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = rawEndpoint.isEmpty ? "https://api.imgbb.com/1/upload" : rawEndpoint
        if !Self.isValidHttpUrl(base) {
            return ImageHostUploadResult(ok: false, error: "ImgBB 接口地址无效")
        }
        let sep = base.contains("?") ? "&" : "?"
        var requestUrl = "\(base)\(sep)key=\(AWSSigV4Signer.rfc3986Encode(apiKey))"
        if expiresDays > 0 {
            let seconds = min(max(Int64(expiresDays) * 86400, 60), 15_552_000)
            requestUrl += "&expiration=\(seconds)"
        }

        let headers: [(String, String)] = [
            ("Accept", "application/json"),
            ("User-Agent", Self.defaultUserAgent),
        ]
        let reply = try await postMultipart(
            requestUrl: requestUrl,
            headers: headers,
            textFields: [],
            fileField: "image",
            fileURL: fileURL,
            fileName: fileName,
            mimeType: mimeType
        )
        let json = JSONPathExtractor.parseJSONObjectSafe(reply.body)
        if !(200 ... 299).contains(reply.code)
            || json == nil
            || !JSONPathExtractor.optBool(json ?? [:], key: "success", default: false) {
            return ImageHostUploadResult(
                ok: false,
                error: JSONPathExtractor.extractErrorMessage(
                    statusCode: reply.code,
                    rawBody: reply.body,
                    fallback: "ImgBB 上传失败"
                )
            )
        }

        let primaryUrl = JSONPathExtractor.extract(rawBody: reply.body, dotPath: "data.url")
        let url = primaryUrl.isEmpty
            ? JSONPathExtractor.extract(rawBody: reply.body, dotPath: "data.display_url")
            : primaryUrl
        if url.isEmpty {
            return ImageHostUploadResult(ok: false, error: "ImgBB 未返回图片链接")
        }
        let deleteUrl = JSONPathExtractor.extract(rawBody: reply.body, dotPath: "data.delete_url")
        let primaryThumb = JSONPathExtractor.extract(rawBody: reply.body, dotPath: "data.thumb.url")
        let thumbUrl = primaryThumb.isEmpty
            ? JSONPathExtractor.extract(rawBody: reply.body, dotPath: "data.medium.url")
            : primaryThumb
        return buildSuccessResult(
            profile: profile,
            url: url,
            deleteUrl: deleteUrl,
            deleteToken: "",
            thumbUrl: thumbUrl,
            title: title,
            libraryId: libraryId,
            itemId: itemId,
            isPrivate: isPrivate
        )
    }

    private func uploadImgur(
        profile: ImageHostProfile,
        fileURL: URL,
        fileName: String,
        mimeType: String,
        title: String,
        libraryId: String,
        itemId: String,
        isPrivate: Bool
    ) async throws -> ImageHostUploadResult {
        guard let authHeader = Self.buildImgurAuthHeader(profile) else {
            return ImageHostUploadResult(ok: false, error: "请填写 Imgur Token 或 Client-ID")
        }
        let rawEndpoint = profile.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let uploadUrl = rawEndpoint.isEmpty ? "https://api.imgur.com/3/image" : rawEndpoint
        if !Self.isValidHttpUrl(uploadUrl) {
            return ImageHostUploadResult(ok: false, error: "Imgur 接口地址无效")
        }
        let headers: [(String, String)] = [
            ("Authorization", authHeader),
            ("Accept", "application/json"),
            ("User-Agent", Self.defaultUserAgent),
        ]
        let reply = try await postMultipart(
            requestUrl: uploadUrl,
            headers: headers,
            textFields: [],
            fileField: "image",
            fileURL: fileURL,
            fileName: fileName,
            mimeType: mimeType
        )
        let json = JSONPathExtractor.parseJSONObjectSafe(reply.body)
        if !(200 ... 299).contains(reply.code)
            || json == nil
            || !JSONPathExtractor.optBool(json ?? [:], key: "success", default: false) {
            return ImageHostUploadResult(
                ok: false,
                error: JSONPathExtractor.extractErrorMessage(
                    statusCode: reply.code,
                    rawBody: reply.body,
                    fallback: "Imgur 上传失败"
                )
            )
        }

        let url = JSONPathExtractor.extract(rawBody: reply.body, dotPath: "data.link")
        if url.isEmpty {
            return ImageHostUploadResult(ok: false, error: "Imgur 未返回图片链接")
        }
        let deleteHash = JSONPathExtractor.extract(rawBody: reply.body, dotPath: "data.deletehash")
        return buildSuccessResult(
            profile: profile,
            url: url,
            deleteUrl: "",
            deleteToken: deleteHash,
            thumbUrl: "",
            title: title,
            libraryId: libraryId,
            itemId: itemId,
            isPrivate: isPrivate
        )
    }

    private func uploadChevereto(
        profile: ImageHostProfile,
        fileURL: URL,
        fileName: String,
        mimeType: String,
        title: String,
        libraryId: String,
        itemId: String,
        isPrivate: Bool
    ) async throws -> ImageHostUploadResult {
        guard let uploadUrl = Self.normalizeApiEndpoint(profile.endpoint, defaultSuffix: "/api/1/upload") else {
            return ImageHostUploadResult(ok: false, error: "请填写有效的 Chevereto 地址")
        }
        let apiKey = profile.token.trimmingCharacters(in: .whitespacesAndNewlines)
        if apiKey.isEmpty {
            return ImageHostUploadResult(ok: false, error: "请填写 Chevereto API Key")
        }
        // Chevereto v3/v4 compatibility: send API key in BOTH X-API-Key header and multipart `key` form field.
        let headers: [(String, String)] = [
            ("X-API-Key", apiKey),
            ("Accept", "application/json"),
            ("User-Agent", Self.defaultUserAgent),
        ]
        let fields: [(name: String, value: String)] = [
            ("format", "json"),
            ("key", apiKey),
        ]
        let reply = try await postMultipart(
            requestUrl: uploadUrl,
            headers: headers,
            textFields: fields,
            fileField: "source",
            fileURL: fileURL,
            fileName: fileName,
            mimeType: mimeType
        )
        if !(200 ... 299).contains(reply.code) {
            return ImageHostUploadResult(
                ok: false,
                error: JSONPathExtractor.extractErrorMessage(
                    statusCode: reply.code,
                    rawBody: reply.body,
                    fallback: "Chevereto 上传失败"
                )
            )
        }

        let url = Self.firstNonEmptyExtracted(
            in: reply.body,
            paths: ["image.url", "image.display_url", "url", "data.url"]
        )
        if url.isEmpty {
            return ImageHostUploadResult(
                ok: false,
                error: JSONPathExtractor.extractErrorMessage(
                    statusCode: reply.code,
                    rawBody: reply.body,
                    fallback: "Chevereto 未返回图片链接"
                )
            )
        }
        let deleteUrl = Self.firstNonEmptyExtracted(
            in: reply.body,
            paths: ["image.delete_url", "delete_url"]
        )
        let thumbUrl = Self.firstNonEmptyExtracted(
            in: reply.body,
            paths: ["image.thumb.url", "image.medium.url"]
        )
        return buildSuccessResult(
            profile: profile,
            url: url,
            deleteUrl: deleteUrl,
            deleteToken: "",
            thumbUrl: thumbUrl,
            title: title,
            libraryId: libraryId,
            itemId: itemId,
            isPrivate: isPrivate
        )
    }

    private func uploadGitHub(
        profile: ImageHostProfile,
        fileURL: URL,
        fileSize: Int64,
        fileName: String,
        mimeType: String,
        title: String,
        libraryId: String,
        itemId: String,
        isPrivate: Bool
    ) async throws -> ImageHostUploadResult {
        guard let repo = Self.parseGitHubRepo(profile.bucketOrRepo) else {
            return ImageHostUploadResult(ok: false, error: "请填写 GitHub 仓库（owner/repo）")
        }
        let token = profile.token.trimmingCharacters(in: .whitespacesAndNewlines)
        if token.isEmpty {
            return ImageHostUploadResult(ok: false, error: "请填写 GitHub PAT Token")
        }
        if fileSize > Self.githubMaxBytes {
            return ImageHostUploadResult(ok: false, error: "GitHub 单文件不能超过 25 MB")
        }

        let rawBranch = profile.regionOrBranch.trimmingCharacters(in: .whitespacesAndNewlines)
        let branch = rawBranch.isEmpty ? "main" : rawBranch
        let ext = Self.resolveSafeFileExt(fileName: fileName, mimeType: mimeType)
        let objectPath = Self.buildUniqueObjectPath(rawPrefix: profile.pathPrefix, ext: ext, date: dateProvider())
        let encodedPath = AWSSigV4Signer.encodeObjectPath(objectPath)
        let apiBase = Self.resolveGitHubApiBase(profile.endpoint)
        let putUrl = "\(apiBase)/repos/\(repo)/contents/\(encodedPath)"

        let leafName = Self.leafComponent(of: objectPath)
        let prepared = try MultipartStreamBuilder.buildGitHubContentsPutJSON(
            fileURL: fileURL,
            message: "Upload \(leafName)",
            branch: branch
        )
        defer { prepared.cleanup() }

        let headers: [(String, String)] = [
            ("Authorization", "Bearer \(token)"),
            ("Accept", "application/vnd.github+json"),
            ("X-GitHub-Api-Version", "2022-11-28"),
            ("Content-Type", prepared.contentType),
            ("User-Agent", Self.defaultUserAgent),
        ]
        let reply = try await executeFileUploadRequest(
            method: "PUT",
            requestUrl: putUrl,
            headers: headers,
            bodyFileURL: prepared.fileURL,
            contentLength: prepared.contentLength,
            channel: uploadChannel,
            timeout: Self.uploadReadTimeoutSeconds,
            followRedirects: true
        )
        if !(200 ... 299).contains(reply.code) {
            return ImageHostUploadResult(
                ok: false,
                error: JSONPathExtractor.extractErrorMessage(
                    statusCode: reply.code,
                    rawBody: reply.body,
                    fallback: "GitHub 上传失败"
                )
            )
        }

        let sha = JSONPathExtractor.extract(rawBody: reply.body, dotPath: "content.sha")
        let downloadUrl = JSONPathExtractor.extract(rawBody: reply.body, dotPath: "content.download_url")
        let publicUrl = Self.resolveGitHubPublicUrl(
            customDomain: profile.customDomain,
            repo: repo,
            branch: branch,
            encodedPath: encodedPath,
            downloadUrl: downloadUrl
        )
        let deleteToken = sha.isEmpty ? "" : "\(objectPath)|\(sha)"
        return buildSuccessResult(
            profile: profile,
            url: publicUrl,
            deleteUrl: "",
            deleteToken: deleteToken,
            thumbUrl: "",
            title: title,
            libraryId: libraryId,
            itemId: itemId,
            isPrivate: isPrivate
        )
    }

    private func uploadS3(
        profile: ImageHostProfile,
        fileURL: URL,
        fileSize: Int64,
        fileName: String,
        mimeType: String,
        title: String,
        libraryId: String,
        itemId: String,
        isPrivate: Bool
    ) async throws -> ImageHostUploadResult {
        guard let target = S3Target.parse(from: profile) else {
            return ImageHostUploadResult(ok: false, error: "请完整填写 S3 Endpoint、Bucket、AK 和 SK")
        }

        let now = dateProvider()
        let ext = Self.resolveSafeFileExt(fileName: fileName, mimeType: mimeType)
        let objectKey = Self.buildUniqueObjectPath(rawPrefix: profile.pathPrefix, ext: ext, date: now)
        let encodedKey = AWSSigV4Signer.encodeObjectPath(objectKey)
        let spec = AWSSigV4Signer.buildObjectRequest(target: target, encodedKey: encodedKey)
        let payloadHash = try AWSSigV4Signer.sha256Hex(fileURL: fileURL)
        let canonicalQuery = AWSSigV4Signer.canonicalizeQuery(target.rawQuery)
        let signed = AWSSigV4Signer.sign(
            method: "PUT",
            canonicalURI: spec.canonicalURI,
            canonicalQuery: canonicalQuery,
            hostHeader: spec.hostHeader,
            payloadHashHex: payloadHash,
            target: target,
            date: now
        )

        var headers: [(String, String)] = [
            ("Content-Type", mimeType),
            ("User-Agent", Self.defaultUserAgent),
        ]
        for (key, value) in signed.headers.sorted(by: { $0.key < $1.key }) {
            headers.append((key, value))
        }

        let reply = try await executeFileUploadRequest(
            method: "PUT",
            requestUrl: spec.requestURL,
            headers: headers,
            bodyFileURL: fileURL,
            contentLength: fileSize,
            channel: uploadChannel,
            timeout: Self.uploadReadTimeoutSeconds,
            followRedirects: false
        )
        if !(200 ... 299).contains(reply.code) {
            return ImageHostUploadResult(
                ok: false,
                error: JSONPathExtractor.extractErrorMessage(
                    statusCode: reply.code,
                    rawBody: reply.body,
                    fallback: "S3 上传失败"
                )
            )
        }

        let custom = profile.customDomain.trimmingCharacters(in: .whitespacesAndNewlines)
        let publicUrl: String = if !custom.isEmpty {
            "\(Self.trimTrailingSlashes(Self.ensureHttpScheme(custom)))/\(encodedKey)"
        } else {
            spec.requestURL
        }
        return buildSuccessResult(
            profile: profile,
            url: publicUrl,
            deleteUrl: "",
            deleteToken: objectKey,
            thumbUrl: "",
            title: title,
            libraryId: libraryId,
            itemId: itemId,
            isPrivate: isPrivate
        )
    }

    private func uploadCustomHTTP(
        profile: ImageHostProfile,
        fileURL: URL,
        fileName: String,
        mimeType: String,
        title: String,
        libraryId: String,
        itemId: String,
        isPrivate: Bool
    ) async throws -> ImageHostUploadResult {
        let endpoint = profile.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        if !Self.isValidHttpUrl(endpoint) {
            return ImageHostUploadResult(ok: false, error: "请填写有效的自定义上传 URL")
        }
        let (customHeaders, hdrErr) = JSONPathExtractor.parseKeyValueJSON(profile.headersJson, label: "请求头 JSON")
        if let hdrErr {
            return ImageHostUploadResult(ok: false, error: hdrErr)
        }
        let (extraFields, formErr) = JSONPathExtractor.parseKeyValueJSON(profile.extraFormJson, label: "附加表单 JSON")
        if let formErr {
            return ImageHostUploadResult(ok: false, error: formErr)
        }

        var headers: [(String, String)] = [
            ("Accept", "application/json, text/plain, */*"),
            ("User-Agent", Self.defaultUserAgent),
        ]
        for (key, value) in customHeaders {
            if key.caseInsensitiveCompare("Content-Type") != .orderedSame,
               key.caseInsensitiveCompare("Content-Length") != .orderedSame {
                headers.append((key, value))
            }
        }

        let rawFileField = profile.fileField.trimmingCharacters(in: .whitespacesAndNewlines)
        let fileField = rawFileField.isEmpty ? "file" : rawFileField
        let reply = try await postMultipart(
            requestUrl: endpoint,
            headers: headers,
            textFields: extraFields.map { (name: $0.0, value: $0.1) },
            fileField: fileField,
            fileURL: fileURL,
            fileName: fileName,
            mimeType: mimeType
        )
        if !(200 ... 299).contains(reply.code) {
            return ImageHostUploadResult(
                ok: false,
                error: JSONPathExtractor.extractErrorMessage(
                    statusCode: reply.code,
                    rawBody: reply.body,
                    fallback: "自定义接口上传失败"
                )
            )
        }

        let rawUrlPath = profile.urlJsonPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let urlPath = rawUrlPath.isEmpty ? "data.url" : rawUrlPath
        var extractedUrl = JSONPathExtractor.extract(rawBody: reply.body, dotPath: urlPath)
        if extractedUrl.hasPrefix("/") {
            let customDomain = profile.customDomain.trimmingCharacters(in: .whitespacesAndNewlines)
            let base = customDomain.isEmpty
                ? Self.extractOrigin(endpoint)
                : Self.trimTrailingSlashes(Self.ensureHttpScheme(customDomain))
            if !base.isEmpty {
                extractedUrl = "\(base)\(extractedUrl)"
            }
        }
        if extractedUrl.isEmpty {
            return ImageHostUploadResult(
                ok: false,
                error: JSONPathExtractor.extractErrorMessage(
                    statusCode: reply.code,
                    rawBody: reply.body,
                    fallback: "未提取到外链（\(urlPath)）"
                )
            )
        }

        let deletePath = profile.deleteUrlJsonPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let deleteUrl = deletePath.isEmpty ? "" : JSONPathExtractor.extract(rawBody: reply.body, dotPath: deletePath)
        return buildSuccessResult(
            profile: profile,
            url: extractedUrl,
            deleteUrl: deleteUrl,
            deleteToken: "",
            thumbUrl: "",
            title: title,
            libraryId: libraryId,
            itemId: itemId,
            isPrivate: isPrivate
        )
    }

    // MARK: - Provider Implementations: Delete

    private func deleteLskyPro(
        profile: ImageHostProfile?,
        record: ExternalShareRecord
    ) async throws -> ImageHostDeleteResult {
        let deleteToken = record.deleteToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if deleteToken.isEmpty {
            return ImageHostDeleteResult(ok: false, message: "缺少 Lsky 删除凭证")
        }
        let endpoint = profile?.endpoint.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let base = Self.resolveApiBasePrefix(endpoint) else {
            return ImageHostDeleteResult(ok: false, message: "缺少 Lsky 图床配置")
        }
        let deleteUrl = "\(base)/api/v1/images/\(AWSSigV4Signer.rfc3986Encode(deleteToken))"
        var headers: [(String, String)] = [
            ("Accept", "application/json"),
            ("User-Agent", Self.defaultUserAgent),
        ]
        let tok = profile?.token.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !tok.isEmpty {
            headers.append(("Authorization", "Bearer \(tok)"))
        }
        let reply = try await executeSimpleRequest(
            method: "DELETE",
            requestUrl: deleteUrl,
            headers: headers,
            channel: apiChannel,
            timeout: Self.apiReadTimeoutSeconds
        )
        let json = JSONPathExtractor.parseJSONObjectSafe(reply.body)
        let ok = (200 ... 299).contains(reply.code)
            && (json == nil || JSONPathExtractor.optBool(json ?? [:], key: "status", default: true))
        if ok {
            return ImageHostDeleteResult(ok: true, message: "已从 Lsky Pro 删除")
        }
        return ImageHostDeleteResult(
            ok: false,
            message: JSONPathExtractor.extractErrorMessage(
                statusCode: reply.code,
                rawBody: reply.body,
                fallback: "Lsky Pro 删除失败"
            )
        )
    }

    private func deleteSmms(record: ExternalShareRecord) async throws -> ImageHostDeleteResult {
        let deleteUrl = record.deleteUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        if deleteUrl.isEmpty {
            return ImageHostDeleteResult(ok: false, message: "缺少 SM.MS 删除链接")
        }
        if !Self.isValidHttpUrl(deleteUrl) {
            return ImageHostDeleteResult(ok: false, message: "SM.MS 删除链接无效")
        }
        let headers: [(String, String)] = [
            ("User-Agent", Self.browserUserAgent),
            ("Accept", "application/json, text/html, */*"),
        ]
        let reply = try await executeSimpleRequest(
            method: "GET",
            requestUrl: deleteUrl,
            headers: headers,
            channel: apiChannel,
            timeout: Self.apiReadTimeoutSeconds
        )
        let json = JSONPathExtractor.parseJSONObjectSafe(reply.body)
        let ok = (200 ... 299).contains(reply.code)
            && (json == nil || JSONPathExtractor.optBool(json ?? [:], key: "success", default: true))
        if ok {
            return ImageHostDeleteResult(ok: true, message: "已从 SM.MS 删除")
        }
        return ImageHostDeleteResult(
            ok: false,
            message: JSONPathExtractor.extractErrorMessage(
                statusCode: reply.code,
                rawBody: reply.body,
                fallback: "SM.MS 删除失败"
            )
        )
    }

    private func deleteImgur(
        profile: ImageHostProfile?,
        record: ExternalShareRecord
    ) async throws -> ImageHostDeleteResult {
        let deleteHash = record.deleteToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if deleteHash.isEmpty {
            return ImageHostDeleteResult(ok: false, message: "缺少 Imgur deletehash")
        }
        guard let prof = profile, let authHeader = Self.buildImgurAuthHeader(prof) else {
            return ImageHostDeleteResult(ok: false, message: "缺少 Imgur 鉴权配置")
        }
        let trimmedBase = Self.trimTrailingSlashes(prof.endpoint.trimmingCharacters(in: .whitespacesAndNewlines))
        let base = trimmedBase.isEmpty ? "https://api.imgur.com/3/image" : trimmedBase
        if !Self.isValidHttpUrl(base) {
            return ImageHostDeleteResult(ok: false, message: "Imgur 接口地址无效")
        }
        let deleteUrl = "\(base)/\(AWSSigV4Signer.rfc3986Encode(deleteHash))"
        let headers: [(String, String)] = [
            ("Authorization", authHeader),
            ("Accept", "application/json"),
            ("User-Agent", Self.defaultUserAgent),
        ]
        let reply = try await executeSimpleRequest(
            method: "DELETE",
            requestUrl: deleteUrl,
            headers: headers,
            channel: apiChannel,
            timeout: Self.apiReadTimeoutSeconds
        )
        let json = JSONPathExtractor.parseJSONObjectSafe(reply.body)
        let ok = (200 ... 299).contains(reply.code)
            && (json == nil || JSONPathExtractor.optBool(json ?? [:], key: "success", default: true))
        if ok {
            return ImageHostDeleteResult(ok: true, message: "已从 Imgur 删除")
        }
        return ImageHostDeleteResult(
            ok: false,
            message: JSONPathExtractor.extractErrorMessage(
                statusCode: reply.code,
                rawBody: reply.body,
                fallback: "Imgur 删除失败"
            )
        )
    }

    private func deleteGitHub(
        profile: ImageHostProfile?,
        record: ExternalShareRecord
    ) async throws -> ImageHostDeleteResult {
        let rawToken = record.deleteToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let sepIdx = rawToken.lastIndex(of: "|"),
              sepIdx > rawToken.startIndex,
              rawToken.index(after: sepIdx) < rawToken.endIndex
        else {
            return ImageHostDeleteResult(ok: false, message: "缺少 GitHub 文件路径或 SHA")
        }
        let objectPath = Self.trimSlashes(String(rawToken[..<sepIdx]))
        let sha = String(rawToken[rawToken.index(after: sepIdx)...])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if objectPath.isEmpty || sha.isEmpty {
            return ImageHostDeleteResult(ok: false, message: "缺少 GitHub 删除凭证")
        }
        guard let prof = profile else {
            return ImageHostDeleteResult(ok: false, message: "缺少 GitHub 仓库配置")
        }
        guard let repo = Self.parseGitHubRepo(prof.bucketOrRepo) else {
            return ImageHostDeleteResult(ok: false, message: "GitHub 仓库配置无效")
        }
        let token = prof.token.trimmingCharacters(in: .whitespacesAndNewlines)
        if token.isEmpty {
            return ImageHostDeleteResult(ok: false, message: "缺少 GitHub PAT Token")
        }

        let rawBranch = prof.regionOrBranch.trimmingCharacters(in: .whitespacesAndNewlines)
        let branch = rawBranch.isEmpty ? "main" : rawBranch
        let apiBase = Self.resolveGitHubApiBase(prof.endpoint)
        let deleteUrl = "\(apiBase)/repos/\(repo)/contents/\(AWSSigV4Signer.encodeObjectPath(objectPath))"
        let leaf = Self.leafComponent(of: objectPath)
        let payloadDict: [String: String] = [
            "message": "Delete \(leaf)",
            "sha": sha,
            "branch": branch,
        ]
        let bodyBytes = try JSONSerialization.data(withJSONObject: payloadDict, options: [])
        let headers: [(String, String)] = [
            ("Authorization", "Bearer \(token)"),
            ("Accept", "application/vnd.github+json"),
            ("X-GitHub-Api-Version", "2022-11-28"),
            ("Content-Type", "application/json; charset=utf-8"),
            ("User-Agent", Self.defaultUserAgent),
        ]
        let reply = try await executeBodyRequest(
            method: "DELETE",
            requestUrl: deleteUrl,
            headers: headers,
            bodyData: bodyBytes,
            channel: apiChannel,
            timeout: Self.apiReadTimeoutSeconds
        )
        if (200 ... 299).contains(reply.code) {
            return ImageHostDeleteResult(ok: true, message: "已从 GitHub 删除")
        }
        return ImageHostDeleteResult(
            ok: false,
            message: JSONPathExtractor.extractErrorMessage(
                statusCode: reply.code,
                rawBody: reply.body,
                fallback: "GitHub 删除失败"
            )
        )
    }

    private func deleteS3(
        profile: ImageHostProfile?,
        record: ExternalShareRecord
    ) async throws -> ImageHostDeleteResult {
        var objectKey = record.deleteToken.trimmingCharacters(in: .whitespacesAndNewlines)
        while objectKey.hasPrefix("/") {
            objectKey.removeFirst()
        }
        if objectKey.isEmpty {
            return ImageHostDeleteResult(ok: false, message: "缺少 S3 对象路径")
        }
        guard let prof = profile else {
            return ImageHostDeleteResult(ok: false, message: "缺少 S3 存储配置")
        }
        guard let target = S3Target.parse(from: prof) else {
            return ImageHostDeleteResult(ok: false, message: "S3 配置不完整")
        }

        let encodedKey = AWSSigV4Signer.encodeObjectPath(objectKey)
        let spec = AWSSigV4Signer.buildObjectRequest(target: target, encodedKey: encodedKey)
        let canonicalQuery = AWSSigV4Signer.canonicalizeQuery(target.rawQuery)
        let signed = AWSSigV4Signer.sign(
            method: "DELETE",
            canonicalURI: spec.canonicalURI,
            canonicalQuery: canonicalQuery,
            hostHeader: spec.hostHeader,
            payloadHashHex: AWSSigV4Signer.emptySHA256Hex,
            target: target,
            date: dateProvider()
        )
        var headers: [(String, String)] = signed.headers
            .sorted(by: { $0.key < $1.key })
            .map { ($0.key, $0.value) }
        headers.append(("User-Agent", Self.defaultUserAgent))

        let reply = try await executeSimpleRequest(
            method: "DELETE",
            requestUrl: spec.requestURL,
            headers: headers,
            channel: apiChannel,
            timeout: Self.apiReadTimeoutSeconds,
            followRedirects: false
        )
        if (200 ... 299).contains(reply.code) {
            return ImageHostDeleteResult(ok: true, message: "已从 S3 删除")
        }
        return ImageHostDeleteResult(
            ok: false,
            message: JSONPathExtractor.extractErrorMessage(
                statusCode: reply.code,
                rawBody: reply.body,
                fallback: "S3 删除失败"
            )
        )
    }

    private func deleteCustomHTTP(
        profile: ImageHostProfile?,
        record: ExternalShareRecord
    ) async throws -> ImageHostDeleteResult {
        let deleteUrl = record.deleteUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        if deleteUrl.isEmpty {
            return ImageHostDeleteResult(ok: false, message: "该记录无删除链接")
        }
        if !Self.isValidHttpUrl(deleteUrl) {
            return ImageHostDeleteResult(ok: false, message: "删除链接格式无效")
        }
        var headers: [(String, String)] = [
            ("Accept", "application/json, text/plain, */*"),
            ("User-Agent", Self.defaultUserAgent),
        ]
        if let profile {
            let (customHeaders, _) = JSONPathExtractor.parseKeyValueJSON(profile.headersJson, label: "请求头 JSON")
            headers.append(contentsOf: customHeaders)
        }
        let reply = try await executeSimpleRequest(
            method: "DELETE",
            requestUrl: deleteUrl,
            headers: headers,
            channel: apiChannel,
            timeout: Self.apiReadTimeoutSeconds
        )
        if (200 ... 299).contains(reply.code) {
            return ImageHostDeleteResult(ok: true, message: "已请求远端删除")
        }
        return ImageHostDeleteResult(
            ok: false,
            message: JSONPathExtractor.extractErrorMessage(
                statusCode: reply.code,
                rawBody: reply.body,
                fallback: "远端删除失败"
            )
        )
    }

    // MARK: - Provider Implementations: Test Connection

    private func testSelfHosted(
        profile: ImageHostProfile,
        fallbackServerUrl: String,
        fallbackToken: String
    ) async throws -> ImageHostTestResult {
        let profileBase = Self.trimTrailingSlashes(profile.endpoint.trimmingCharacters(in: .whitespacesAndNewlines))
        let baseUrl = profileBase.isEmpty
            ? Self.trimTrailingSlashes(fallbackServerUrl.trimmingCharacters(in: .whitespacesAndNewlines))
            : profileBase
        let profileToken = profile.token.trimmingCharacters(in: .whitespacesAndNewlines)
        let tok = profileToken.isEmpty ? fallbackToken.trimmingCharacters(in: .whitespacesAndNewlines) : profileToken
        if !Self.isValidHttpUrl(baseUrl) {
            return ImageHostTestResult(ok: false, message: "请填写有效的服务器地址")
        }

        let commonHeaders: [(String, String)] = [
            ("Accept", "application/json"),
            ("User-Agent", Self.defaultUserAgent),
        ]
        let health = try await executeSimpleRequest(
            method: "GET",
            requestUrl: "\(baseUrl)/health",
            headers: commonHeaders,
            channel: testChannel,
            timeout: Self.testTimeoutSeconds
        )
        if !(200 ... 299).contains(health.code) {
            return ImageHostTestResult(
                ok: false,
                message: JSONPathExtractor.extractErrorMessage(
                    statusCode: health.code,
                    rawBody: health.body,
                    fallback: "服务器不可达"
                )
            )
        }

        var authHeaders = commonHeaders
        if !tok.isEmpty {
            authHeaders.append(("X-API-Token", tok))
        }
        let shares = try await executeSimpleRequest(
            method: "GET",
            requestUrl: "\(baseUrl)/api/shares?limit=1",
            headers: authHeaders,
            channel: testChannel,
            timeout: Self.testTimeoutSeconds
        )
        if (200 ... 299).contains(shares.code) {
            return ImageHostTestResult(ok: true, message: "服务器连通且图床鉴权正常")
        }
        if shares.code == 401 {
            return ImageHostTestResult(ok: false, message: "服务器可达，但 API 口令无效（HTTP 401）")
        }
        return ImageHostTestResult(
            ok: false,
            message: JSONPathExtractor.extractErrorMessage(
                statusCode: shares.code,
                rawBody: shares.body,
                fallback: "图床接口校验失败"
            )
        )
    }

    private func testLskyPro(profile: ImageHostProfile) async throws -> ImageHostTestResult {
        guard let base = Self.resolveApiBasePrefix(profile.endpoint) else {
            return ImageHostTestResult(ok: false, message: "请填写有效的 Lsky Pro 地址")
        }
        let token = profile.token.trimmingCharacters(in: .whitespacesAndNewlines)
        var headers: [(String, String)] = [
            ("Accept", "application/json"),
            ("User-Agent", Self.defaultUserAgent),
        ]
        if !token.isEmpty {
            headers.append(("Authorization", "Bearer \(token)"))
        }

        if !token.isEmpty {
            let reply = try await executeSimpleRequest(
                method: "GET",
                requestUrl: "\(base)/api/v1/profile",
                headers: headers,
                channel: testChannel,
                timeout: Self.testTimeoutSeconds
            )
            let json = JSONPathExtractor.parseJSONObjectSafe(reply.body)
            if (200 ... 299).contains(reply.code),
               let json,
               JSONPathExtractor.optBool(json, key: "status", default: false) {
                let name = JSONPathExtractor.extract(rawBody: reply.body, dotPath: "data.name")
                let user = name.isEmpty
                    ? JSONPathExtractor.extract(rawBody: reply.body, dotPath: "data.email")
                    : name
                let msg = user.isEmpty ? "Lsky Pro 鉴权与连通正常" : "Lsky Pro 连通正常（\(user)）"
                return ImageHostTestResult(ok: true, message: msg)
            }
            return ImageHostTestResult(
                ok: false,
                message: JSONPathExtractor.extractErrorMessage(
                    statusCode: reply.code,
                    rawBody: reply.body,
                    fallback: "Lsky Pro 鉴权失败"
                )
            )
        }

        let strategies = try await executeSimpleRequest(
            method: "GET",
            requestUrl: "\(base)/api/v1/strategies",
            headers: headers,
            channel: testChannel,
            timeout: Self.testTimeoutSeconds
        )
        if (200 ... 299).contains(strategies.code) {
            return ImageHostTestResult(ok: true, message: "Lsky Pro 站点连通正常（游客模式）")
        }
        if strategies.code == 401 || strategies.code == 403 {
            return ImageHostTestResult(ok: false, message: "站点可达，但需要填写 Token（HTTP \(strategies.code)）")
        }
        let probe = try await probeReachable(url: "\(base)/", headers: headers)
        if (200 ... 399).contains(probe.code) {
            return ImageHostTestResult(ok: true, message: "Lsky Pro 站点连通正常（未填 Token）")
        }
        return ImageHostTestResult(
            ok: false,
            message: JSONPathExtractor.extractErrorMessage(
                statusCode: probe.code,
                rawBody: probe.body,
                fallback: "Lsky Pro 站点不可达"
            )
        )
    }

    private func testSmms(profile: ImageHostProfile) async throws -> ImageHostTestResult {
        let token = profile.token.trimmingCharacters(in: .whitespacesAndNewlines)
        if token.isEmpty {
            return ImageHostTestResult(ok: false, message: "请填写 SM.MS API Token")
        }
        let rawEndpoint = profile.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let endpoint = rawEndpoint.isEmpty ? "https://smms.app/api/v2/upload" : rawEndpoint
        if !Self.isValidHttpUrl(endpoint) {
            return ImageHostTestResult(ok: false, message: "SM.MS 接口地址无效")
        }
        let profileUrl: String = if endpoint.range(of: "/upload", options: .caseInsensitive) != nil {
            endpoint.replacingOccurrences(
                of: #"/upload/?$"#,
                with: "/profile",
                options: [.regularExpression, .caseInsensitive]
            )
        } else {
            "https://smms.app/api/v2/profile"
        }

        let headers: [(String, String)] = [
            ("Authorization", token),
            ("Accept", "application/json"),
            ("User-Agent", Self.browserUserAgent),
        ]
        let reply = try await executeBodyRequest(
            method: "POST",
            requestUrl: profileUrl,
            headers: headers,
            bodyData: Data(),
            channel: testChannel,
            timeout: Self.testTimeoutSeconds
        )
        let json = JSONPathExtractor.parseJSONObjectSafe(reply.body)
        if (200 ... 299).contains(reply.code),
           let json,
           JSONPathExtractor.optBool(json, key: "success", default: false) {
            let user = JSONPathExtractor.extract(rawBody: reply.body, dotPath: "data.username")
            let msg = user.isEmpty ? "SM.MS 鉴权与连通正常" : "SM.MS 连通正常（\(user)）"
            return ImageHostTestResult(ok: true, message: msg)
        }
        return ImageHostTestResult(
            ok: false,
            message: JSONPathExtractor.extractErrorMessage(
                statusCode: reply.code,
                rawBody: reply.body,
                fallback: "SM.MS 鉴权失败"
            )
        )
    }

    private func testImgBb(profile: ImageHostProfile) async throws -> ImageHostTestResult {
        if profile.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ImageHostTestResult(ok: false, message: "请填写 ImgBB API Key")
        }
        let rawBase = profile.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = rawBase.isEmpty ? "https://api.imgbb.com/" : rawBase
        let extracted = Self.extractOrigin(base)
        let origin = extracted.isEmpty ? "https://api.imgbb.com" : extracted
        let reply = try await probeReachable(url: "\(origin)/", headers: [("User-Agent", Self.defaultUserAgent)])
        if (200 ... 499).contains(reply.code) {
            return ImageHostTestResult(ok: true, message: "ImgBB 接口连通正常（Key 已填写）")
        }
        return ImageHostTestResult(ok: false, message: "ImgBB 站点不可达（HTTP \(reply.code)）")
    }

    private func testImgur(profile: ImageHostProfile) async throws -> ImageHostTestResult {
        guard let authHeader = Self.buildImgurAuthHeader(profile) else {
            return ImageHostTestResult(ok: false, message: "请填写 Imgur Token 或 Client-ID")
        }
        let rawEndpoint = profile.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let endpoint = rawEndpoint.isEmpty ? "https://api.imgur.com/3/image" : rawEndpoint
        let extracted = Self.extractOrigin(endpoint)
        let origin = extracted.isEmpty ? "https://api.imgur.com" : extracted
        let headers: [(String, String)] = [
            ("Authorization", authHeader),
            ("Accept", "application/json"),
            ("User-Agent", Self.defaultUserAgent),
        ]
        let reply = try await executeSimpleRequest(
            method: "GET",
            requestUrl: "\(origin)/3/credits",
            headers: headers,
            channel: testChannel,
            timeout: Self.testTimeoutSeconds
        )
        let json = JSONPathExtractor.parseJSONObjectSafe(reply.body)
        if (200 ... 299).contains(reply.code),
           let json,
           JSONPathExtractor.optBool(json, key: "success", default: false) {
            let rem = JSONPathExtractor.extract(rawBody: reply.body, dotPath: "data.ClientRemaining")
            let msg = rem.isEmpty ? "Imgur 鉴权与连通正常" : "Imgur 连通正常（剩余配额 \(rem)）"
            return ImageHostTestResult(ok: true, message: msg)
        }
        return ImageHostTestResult(
            ok: false,
            message: JSONPathExtractor.extractErrorMessage(
                statusCode: reply.code,
                rawBody: reply.body,
                fallback: "Imgur 鉴权失败"
            )
        )
    }

    private func testChevereto(profile: ImageHostProfile) async throws -> ImageHostTestResult {
        guard let uploadUrl = Self.normalizeApiEndpoint(profile.endpoint, defaultSuffix: "/api/1/upload") else {
            return ImageHostTestResult(ok: false, message: "请填写有效的 Chevereto 地址")
        }
        if profile.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ImageHostTestResult(ok: false, message: "请填写 Chevereto API Key")
        }
        let origin = Self.extractOrigin(uploadUrl)
        let reply = try await probeReachable(url: "\(origin)/", headers: [("User-Agent", Self.defaultUserAgent)])
        if (200 ... 399).contains(reply.code) {
            return ImageHostTestResult(ok: true, message: "Chevereto 主机连通正常（API Key 已填写）")
        }
        return ImageHostTestResult(ok: false, message: "Chevereto 主机不可达（HTTP \(reply.code)）")
    }

    private func testGitHub(profile: ImageHostProfile) async throws -> ImageHostTestResult {
        guard let repo = Self.parseGitHubRepo(profile.bucketOrRepo) else {
            return ImageHostTestResult(ok: false, message: "请填写 GitHub 仓库（owner/repo）")
        }
        let token = profile.token.trimmingCharacters(in: .whitespacesAndNewlines)
        if token.isEmpty {
            return ImageHostTestResult(ok: false, message: "请填写 GitHub PAT Token")
        }
        let apiBase = Self.resolveGitHubApiBase(profile.endpoint)
        let headers: [(String, String)] = [
            ("Authorization", "Bearer \(token)"),
            ("Accept", "application/vnd.github+json"),
            ("X-GitHub-Api-Version", "2022-11-28"),
            ("User-Agent", Self.defaultUserAgent),
        ]
        let reply = try await executeSimpleRequest(
            method: "GET",
            requestUrl: "\(apiBase)/repos/\(repo)",
            headers: headers,
            channel: testChannel,
            timeout: Self.testTimeoutSeconds
        )
        let json = JSONPathExtractor.parseJSONObjectSafe(reply.body)
        if (200 ... 299).contains(reply.code), let json {
            let permissions = json["permissions"] as? [String: Any]
            let canPush = permissions.map { JSONPathExtractor.optBool($0, key: "push", default: true) } ?? true
            if canPush {
                return ImageHostTestResult(ok: true, message: "GitHub 仓库连通且具备写入权限")
            }
            return ImageHostTestResult(ok: false, message: "仓库可达，但当前 Token 无写入权限")
        }
        switch reply.code {
        case 401:
            return ImageHostTestResult(ok: false, message: "GitHub Token 无效或已过期（HTTP 401）")
        case 404:
            return ImageHostTestResult(ok: false, message: "仓库不存在或无访问权限（HTTP 404）")
        default:
            return ImageHostTestResult(
                ok: false,
                message: JSONPathExtractor.extractErrorMessage(
                    statusCode: reply.code,
                    rawBody: reply.body,
                    fallback: "GitHub 校验失败"
                )
            )
        }
    }

    private func testS3(profile: ImageHostProfile) async throws -> ImageHostTestResult {
        guard let target = S3Target.parse(from: profile) else {
            return ImageHostTestResult(ok: false, message: "请完整填写 S3 Endpoint、Bucket、AK 和 SK")
        }

        let spec = AWSSigV4Signer.buildBucketHeadRequest(target: target)
        let canonicalQuery = AWSSigV4Signer.canonicalizeQuery(target.rawQuery)
        let signed = AWSSigV4Signer.sign(
            method: "HEAD",
            canonicalURI: spec.canonicalURI,
            canonicalQuery: canonicalQuery,
            hostHeader: spec.hostHeader,
            payloadHashHex: AWSSigV4Signer.emptySHA256Hex,
            target: target,
            date: dateProvider()
        )
        var headers: [(String, String)] = signed.headers
            .sorted(by: { $0.key < $1.key })
            .map { ($0.key, $0.value) }
        headers.append(("User-Agent", Self.defaultUserAgent))

        let reply = try await executeSimpleRequest(
            method: "HEAD",
            requestUrl: spec.requestURL,
            headers: headers,
            channel: testChannel,
            timeout: Self.testTimeoutSeconds,
            followRedirects: false
        )
        switch reply.code {
        case 200:
            return ImageHostTestResult(ok: true, message: "S3 存储桶连通且鉴权成功")
        case 403:
            return ImageHostTestResult(ok: false, message: "S3 鉴权失败或无权访问存储桶（HTTP 403）")
        case 404:
            return ImageHostTestResult(ok: false, message: "节点可达，但存储桶 \(target.bucket) 不存在（HTTP 404）")
        case 301, 307:
            return ImageHostTestResult(ok: false, message: "Region 可能不匹配（HTTP \(reply.code)）")
        default:
            return ImageHostTestResult(
                ok: false,
                message: JSONPathExtractor.extractErrorMessage(
                    statusCode: reply.code,
                    rawBody: reply.body,
                    fallback: "S3 连接失败"
                )
            )
        }
    }

    private func testCustomHTTP(profile: ImageHostProfile) async throws -> ImageHostTestResult {
        let endpoint = profile.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        if !Self.isValidHttpUrl(endpoint) {
            return ImageHostTestResult(ok: false, message: "请填写有效的自定义上传 URL")
        }
        let (customHeaders, hdrErr) = JSONPathExtractor.parseKeyValueJSON(profile.headersJson, label: "请求头 JSON")
        if let hdrErr {
            return ImageHostTestResult(ok: false, message: hdrErr)
        }
        let (_, formErr) = JSONPathExtractor.parseKeyValueJSON(profile.extraFormJson, label: "附加表单 JSON")
        if let formErr {
            return ImageHostTestResult(ok: false, message: formErr)
        }

        var headers: [(String, String)] = [("User-Agent", Self.defaultUserAgent)]
        headers.append(contentsOf: customHeaders)

        let headReply = try await executeSimpleRequest(
            method: "HEAD",
            requestUrl: endpoint,
            headers: headers,
            channel: testChannel,
            timeout: Self.testTimeoutSeconds
        )
        if (200 ... 399).contains(headReply.code) {
            return ImageHostTestResult(ok: true, message: "配置合法，接口域名可达（HTTP \(headReply.code)）")
        }
        if headReply.code == 404 || headReply.code == 405 || headReply.code == 501 {
            let optReply = try await executeSimpleRequest(
                method: "OPTIONS",
                requestUrl: endpoint,
                headers: headers,
                channel: testChannel,
                timeout: Self.testTimeoutSeconds
            )
            if (200 ... 399).contains(optReply.code) || optReply.code == 405 {
                return ImageHostTestResult(ok: true, message: "配置合法，接口域名可达（HTTP \(optReply.code)）")
            }
            let origin = Self.extractOrigin(endpoint)
            if !origin.isEmpty {
                let rootReply = try await probeReachable(url: "\(origin)/", headers: headers)
                if (200 ... 499).contains(rootReply.code) {
                    return ImageHostTestResult(ok: true, message: "配置合法，接口域名可达")
                }
            }
        }
        if (400 ... 499).contains(headReply.code) {
            return ImageHostTestResult(ok: false, message: "域名可达，但接口返回 HTTP \(headReply.code)")
        }
        return ImageHostTestResult(
            ok: false,
            message: JSONPathExtractor.extractErrorMessage(
                statusCode: headReply.code,
                rawBody: headReply.body,
                fallback: "接口域名不可达"
            )
        )
    }

    // MARK: - HTTP & Streaming Multipart Helpers

    private func postMultipart(
        requestUrl: String,
        headers: [(String, String)],
        textFields: [(name: String, value: String)],
        fileField: String,
        fileURL: URL,
        fileName: String,
        mimeType: String
    ) async throws -> BoundedHTTPReply {
        let prepared = try MultipartStreamBuilder.buildMultipartFile(
            textFields: textFields,
            fileField: fileField,
            fileURL: fileURL,
            fileName: fileName,
            mimeType: mimeType
        )
        defer { prepared.cleanup() }

        var allHeaders = headers
        allHeaders.append(("Content-Type", prepared.contentType))
        return try await executeFileUploadRequest(
            method: "POST",
            requestUrl: requestUrl,
            headers: allHeaders,
            bodyFileURL: prepared.fileURL,
            contentLength: prepared.contentLength,
            channel: uploadChannel,
            timeout: Self.uploadReadTimeoutSeconds,
            followRedirects: true
        )
    }

    private func probeReachable(
        url: String,
        headers: [(String, String)]
    ) async throws -> BoundedHTTPReply {
        let head = try await executeSimpleRequest(
            method: "HEAD",
            requestUrl: url,
            headers: headers,
            channel: testChannel,
            timeout: Self.testTimeoutSeconds
        )
        if head.code != 405, head.code != 501 {
            return head
        }
        return try await executeSimpleRequest(
            method: "GET",
            requestUrl: url,
            headers: headers,
            channel: testChannel,
            timeout: Self.testTimeoutSeconds
        )
    }

    private func executeSimpleRequest(
        method: String,
        requestUrl: String,
        headers: [(String, String)],
        channel: SessionChannel,
        timeout: TimeInterval,
        followRedirects: Bool = true
    ) async throws -> BoundedHTTPReply {
        guard let url = URL(string: requestUrl) else {
            throw APIError.invalidURL(requestUrl)
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = method
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        return try await performDataTask(request: request, channel: channel, followRedirects: followRedirects)
    }

    private func executeBodyRequest(
        method: String,
        requestUrl: String,
        headers: [(String, String)],
        bodyData: Data,
        channel: SessionChannel,
        timeout: TimeInterval,
        followRedirects: Bool = true
    ) async throws -> BoundedHTTPReply {
        guard let url = URL(string: requestUrl) else {
            throw APIError.invalidURL(requestUrl)
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = method
        request.httpBody = bodyData
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        request.setValue(String(bodyData.count), forHTTPHeaderField: "Content-Length")
        return try await performDataTask(request: request, channel: channel, followRedirects: followRedirects)
    }

    private func executeFileUploadRequest(
        method: String,
        requestUrl: String,
        headers: [(String, String)],
        bodyFileURL: URL,
        contentLength: Int64,
        channel: SessionChannel,
        timeout: TimeInterval,
        followRedirects: Bool
    ) async throws -> BoundedHTTPReply {
        guard let url = URL(string: requestUrl) else {
            throw APIError.invalidURL(requestUrl)
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = method
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        request.setValue(String(contentLength), forHTTPHeaderField: "Content-Length")
        return try await performUploadTask(
            request: request,
            fileURL: bodyFileURL,
            channel: channel,
            followRedirects: followRedirects
        )
    }

    private func performDataTask(
        request: URLRequest,
        channel: SessionChannel,
        followRedirects: Bool
    ) async throws -> BoundedHTTPReply {
        let cancelBox = TaskCancellationBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = channel.session.dataTask(with: request)
                channel.delegate.register(
                    task: task,
                    followRedirects: followRedirects,
                    maxBytes: JSONPathExtractor.maxReplyBytes,
                    continuation: continuation
                )
                if cancelBox.bind(task) {
                    channel.delegate.failImmediatelyIfPending(
                        task: task,
                        error: CancellationError()
                    )
                    task.cancel()
                } else {
                    task.resume()
                }
            }
        } onCancel: {
            cancelBox.cancel()
        }
    }

    private func performUploadTask(
        request: URLRequest,
        fileURL: URL,
        channel: SessionChannel,
        followRedirects: Bool
    ) async throws -> BoundedHTTPReply {
        let cancelBox = TaskCancellationBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = channel.session.uploadTask(with: request, fromFile: fileURL)
                channel.delegate.register(
                    task: task,
                    followRedirects: followRedirects,
                    maxBytes: JSONPathExtractor.maxReplyBytes,
                    continuation: continuation
                )
                if cancelBox.bind(task) {
                    channel.delegate.failImmediatelyIfPending(
                        task: task,
                        error: CancellationError()
                    )
                    task.cancel()
                } else {
                    task.resume()
                }
            }
        } onCancel: {
            cancelBox.cancel()
        }
    }

    // MARK: - Formatting, Path & Parsing Helpers

    private func buildSuccessResult(
        profile: ImageHostProfile,
        url: String,
        deleteUrl: String,
        deleteToken: String,
        thumbUrl: String,
        title: String,
        libraryId: String,
        itemId: String,
        isPrivate: Bool
    ) -> ImageHostUploadResult {
        let cleanUrl = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let formatted = ShareLinkFormat.formatAll(url: cleanUrl, title: title)
        let nowMs = Int64(dateProvider().timeIntervalSince1970 * 1000)
        let trimmedProfileName = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedProfileName = trimmedProfileName.isEmpty ? profile.type.label : trimmedProfileName
        let cleanDeleteUrl = deleteUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanDeleteToken = deleteToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanThumb = thumbUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedThumb = cleanThumb.isEmpty ? cleanUrl : cleanThumb

        let record = ExternalShareRecord(
            id: "ex_\(nowMs)_\(MultipartStreamBuilder.randomHex6())",
            profileId: profile.id,
            profileName: resolvedProfileName,
            providerType: profile.type.id,
            libraryId: libraryId,
            itemId: itemId,
            title: title,
            url: cleanUrl,
            markdown: formatted.markdown,
            html: formatted.html,
            bbcode: formatted.bbcode,
            deleteUrl: cleanDeleteUrl,
            deleteToken: cleanDeleteToken,
            thumbUrl: resolvedThumb,
            isPrivate: isPrivate,
            createdAt: nowMs
        )
        return ImageHostUploadResult(
            ok: true,
            url: cleanUrl,
            deleteUrl: record.deleteUrl,
            deleteToken: record.deleteToken,
            thumbUrl: record.thumbUrl,
            markdown: formatted.markdown,
            html: formatted.html,
            bbcode: formatted.bbcode,
            record: record
        )
    }

    private func regularFileSize(at fileURL: URL) -> Int64? {
        guard fileURL.isFileURL else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: fileURL.path, isDirectory: &isDirectory),
              !isDirectory.boolValue
        else {
            return nil
        }
        guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile != false,
              let size = values.fileSize
        else {
            if let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
               let number = attrs[.size] as? NSNumber {
                return number.int64Value
            }
            return nil
        }
        return Int64(size)
    }

    private static func makeChannel(
        baseConfiguration: URLSessionConfiguration,
        requestTimeout: TimeInterval,
        resourceTimeout: TimeInterval
    ) -> SessionChannel {
        let copied = (baseConfiguration.copy() as? URLSessionConfiguration) ?? URLSessionConfiguration.ephemeral
        copied.timeoutIntervalForRequest = requestTimeout
        copied.timeoutIntervalForResource = resourceTimeout
        let delegate = BoundedURLSessionDelegate()
        let session = URLSession(configuration: copied, delegate: delegate, delegateQueue: nil)
        return SessionChannel(session: session, delegate: delegate)
    }

    private static func buildImgurAuthHeader(_ profile: ImageHostProfile) -> String? {
        let bearer = profile.token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !bearer.isEmpty {
            return "Bearer \(bearer)"
        }
        let clientId = profile.accessKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clientId.isEmpty {
            return "Client-ID \(clientId)"
        }
        return nil
    }

    private static func parseGitHubRepo(_ raw: String) -> String? {
        let trimmed = trimSlashes(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        let parts = trimmed
            .split(separator: "/")
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard parts.count == 2 else { return nil }
        let owner = parts[0]
        let repo = parts[1]
        guard isValidGitHubSegment(owner), isValidGitHubSegment(repo) else { return nil }
        return "\(owner)/\(repo)"
    }

    private static func isValidGitHubSegment(_ value: String) -> Bool {
        guard !value.isEmpty else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 0x41 && scalar.value <= 0x5A)
                || (scalar.value >= 0x61 && scalar.value <= 0x7A)
                || (scalar.value >= 0x30 && scalar.value <= 0x39)
                || scalar == "."
                || scalar == "_"
                || scalar == "-"
        }
    }

    private static func resolveGitHubApiBase(_ rawEndpoint: String) -> String {
        let trimmed = trimTrailingSlashes(rawEndpoint.trimmingCharacters(in: .whitespacesAndNewlines))
        return isValidHttpUrl(trimmed) ? trimmed : "https://api.github.com"
    }

    private static func resolveGitHubPublicUrl(
        customDomain: String,
        repo: String,
        branch: String,
        encodedPath: String,
        downloadUrl: String
    ) -> String {
        let encodedPathBranch = AWSSigV4Signer.encodeObjectPath(branch)
        let encodedBranch = encodedPathBranch.isEmpty ? AWSSigV4Signer.rfc3986Encode(branch) : encodedPathBranch
        let custom = customDomain.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty {
            let base = ensureHttpScheme(custom)
            let hasTemplate = base.contains("{repo}") || base.contains("{branch}") || base.contains("{path}")
            if hasTemplate {
                return base
                    .replacingOccurrences(of: "{repo}", with: repo)
                    .replacingOccurrences(of: "{branch}", with: encodedBranch)
                    .replacingOccurrences(of: "{path}", with: encodedPath)
            }
            return "\(trimTrailingSlashes(base))/\(encodedPath)"
        }
        let cleanDownload = downloadUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanDownload.isEmpty {
            return cleanDownload
        }
        return "https://raw.githubusercontent.com/\(repo)/\(encodedBranch)/\(encodedPath)"
    }

    static func buildUniqueObjectPath(rawPrefix: String, ext: String, date: Date = Date()) -> String {
        let timestamps = AWSSigV4Signer.amzTimestamps(for: date)
        let dateStamp = timestamps.dateStamp // YYYYMMDD
        let amzDate = timestamps.amzDate // YYYYMMDDTHHMMSSZ
        let ym = String(dateStamp.prefix(6)) // YYYYMM
        let timeStart = amzDate.index(amzDate.startIndex, offsetBy: 9)
        let timeEnd = amzDate.index(timeStart, offsetBy: 6)
        let hms = String(amzDate[timeStart ..< timeEnd]) // HHMMSS
        let fileSlug = "\(dateStamp)_\(hms)_\(MultipartStreamBuilder.randomHex6()).\(ext)"

        let cleanPrefix = rawPrefix
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/")
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != "." && $0 != ".." }
            .joined(separator: "/")

        return cleanPrefix.isEmpty ? "\(ym)/\(fileSlug)" : "\(cleanPrefix)/\(ym)/\(fileSlug)"
    }

    private static func normalizeApiEndpoint(_ rawEndpoint: String, defaultSuffix: String) -> String? {
        let trimmed = trimTrailingSlashes(rawEndpoint.trimmingCharacters(in: .whitespacesAndNewlines))
        guard isValidHttpUrl(trimmed) else { return nil }
        let lower = trimmed.lowercased()
        if lower.contains("/api/") {
            return trimmed
        }
        if lower.hasSuffix("/api") {
            let suffix = defaultSuffix.hasPrefix("/api") ? String(defaultSuffix.dropFirst(4)) : defaultSuffix
            return trimmed + suffix
        }
        return trimmed + defaultSuffix
    }

    private static func resolveApiBasePrefix(_ rawEndpoint: String) -> String? {
        let trimmed = trimTrailingSlashes(rawEndpoint.trimmingCharacters(in: .whitespacesAndNewlines))
        guard isValidHttpUrl(trimmed) else { return nil }
        if let range = trimmed.range(of: "/api/", options: .caseInsensitive),
           range.lowerBound > trimmed.startIndex {
            return String(trimmed[..<range.lowerBound])
        }
        if trimmed.lowercased().hasSuffix("/api") {
            return trimTrailingSlashes(String(trimmed.dropLast(4)))
        }
        return trimmed
    }

    private static func extractOrigin(_ rawUrl: String) -> String {
        let trimmed = rawUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              !scheme.isEmpty,
              let host = components.host,
              !host.isEmpty
        else {
            return ""
        }
        let formattedHost = (host.contains(":") && !host.hasPrefix("[")) ? "[\(host)]" : host
        if let port = components.port {
            return "\(scheme)://\(formattedHost):\(port)"
        }
        return "\(scheme)://\(formattedHost)"
    }

    private static func isValidHttpUrl(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              URL(string: trimmed) != nil,
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return false
        }
        return true
    }

    private static func ensureHttpScheme(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return trimmed
        }
        return "https://\(trimmed)"
    }

    private static func firstNonEmptyExtracted(in rawBody: String, paths: [String]) -> String {
        for path in paths {
            let value = JSONPathExtractor.extract(rawBody: rawBody, dotPath: path)
            if !value.isEmpty {
                return value
            }
        }
        return ""
    }

    private static func sanitizeUploadFileName(fileName: String, mimeType: String) -> String {
        let leaf = leafComponent(of: fileName.trimmingCharacters(in: .whitespacesAndNewlines))
            .replacingOccurrences(of: #"[\r\n"\\/]"#, with: "_", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let ext = resolveSafeFileExt(fileName: leaf, mimeType: mimeType)
        if leaf.isEmpty {
            return "upload.\(ext)"
        }
        if !leaf.contains(".") {
            return "\(leaf).\(ext)"
        }
        return leaf
    }

    private static func leafComponent(of path: String) -> String {
        let afterSlash = path.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? path
        return afterSlash.split(separator: "\\", omittingEmptySubsequences: false).last.map(String.init) ?? afterSlash
    }

    private static func trimTrailingSlashes(_ value: String) -> String {
        var result = value
        while result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }

    private static func trimSlashes(_ value: String) -> String {
        var result = value
        while result.hasPrefix("/") {
            result.removeFirst()
        }
        while result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }

    private static func formatExceptionError(_ error: any Error, fallback: String) -> String {
        let msg = error.localizedDescription
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !msg.isEmpty {
            return "\(fallback)：\(String(msg.prefix(JSONPathExtractor.maxErrorSnippetChars)))"
        }
        return fallback
    }
}

// MARK: - Bounded HTTP Execution Support

private struct SessionChannel: Sendable {
    let session: URLSession
    let delegate: BoundedURLSessionDelegate
}

private struct BoundedHTTPReply: Sendable {
    let code: Int
    let body: String
}

private final class TaskCancellationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionTask?
    private var cancelled = false

    func bind(_ task: URLSessionTask) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        self.task = task
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let currentTask = task
        lock.unlock()
        currentTask?.cancel()
    }
}

private final class BoundedURLSessionDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private struct TaskState {
        var statusCode: Int = 0
        var buffer = Data()
        var followRedirects: Bool
        var maxBytes: Int
        var truncatedAtLimit = false
        var continuation: CheckedContinuation<BoundedHTTPReply, any Error>?
    }

    private let lock = NSLock()
    private var states: [ObjectIdentifier: TaskState] = [:]

    func register(
        task: URLSessionTask,
        followRedirects: Bool,
        maxBytes: Int,
        continuation: CheckedContinuation<BoundedHTTPReply, any Error>
    ) {
        let key = ObjectIdentifier(task)
        lock.lock()
        states[key] = TaskState(
            followRedirects: followRedirects,
            maxBytes: maxBytes,
            continuation: continuation
        )
        lock.unlock()
    }

    func failImmediatelyIfPending(task: URLSessionTask, error: any Error) {
        let key = ObjectIdentifier(task)
        lock.lock()
        let state = states.removeValue(forKey: key)
        lock.unlock()
        state?.continuation?.resume(throwing: error)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let key = ObjectIdentifier(task)
        lock.lock()
        let allow = states[key]?.followRedirects ?? true
        if !allow {
            states[key]?.statusCode = response.statusCode
        }
        lock.unlock()
        completionHandler(allow ? request : nil)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        if let http = response as? HTTPURLResponse {
            let key = ObjectIdentifier(dataTask)
            lock.lock()
            states[key]?.statusCode = http.statusCode
            lock.unlock()
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let key = ObjectIdentifier(dataTask)
        var shouldCancel = false
        lock.lock()
        if var state = states[key] {
            let remaining = state.maxBytes - state.buffer.count
            if remaining > 0 {
                if data.count <= remaining {
                    state.buffer.append(data)
                } else {
                    state.buffer.append(data.prefix(remaining))
                    state.truncatedAtLimit = true
                    shouldCancel = true
                }
            } else {
                state.truncatedAtLimit = true
                shouldCancel = true
            }
            states[key] = state
        }
        lock.unlock()
        if shouldCancel {
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let key = ObjectIdentifier(task)
        lock.lock()
        let state = states.removeValue(forKey: key)
        lock.unlock()

        guard let state, let continuation = state.continuation else { return }

        let finalCode = (task.response as? HTTPURLResponse)?.statusCode ?? state.statusCode
        if let error {
            let nsError = error as NSError
            if state.truncatedAtLimit, nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled {
                let body = JSONPathExtractor.decodeBoundedBody(from: state.buffer, maxBytes: state.maxBytes)
                continuation.resume(returning: BoundedHTTPReply(code: finalCode, body: body))
                return
            }
            continuation.resume(throwing: error)
            return
        }

        let body = JSONPathExtractor.decodeBoundedBody(from: state.buffer, maxBytes: state.maxBytes)
        continuation.resume(returning: BoundedHTTPReply(code: finalCode, body: body))
    }
}
