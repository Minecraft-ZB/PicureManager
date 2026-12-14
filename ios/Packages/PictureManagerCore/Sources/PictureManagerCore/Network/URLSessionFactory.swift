import Foundation

/// Preconfigured `URLSession` suite covering all 5 timeout profiles from the architecture specification (§4.5).
///
/// Session profiles:
/// - `standardSession`: 30s request / 60s resource (REST GET/POST/PATCH/DELETE, AI test, thumb/preview)
/// - `aiSearchSession`: 110s request / 120s resource (two-stage AI deep search)
/// - `transferSession`: 180s request / 604800s (7d) resource (≤32 MiB direct upload, 16 MiB chunk PUT, multi-GB downloads)
/// - `streamSession`: 180s request / 604800s (7d) resource (Range 206 cold-storage video streaming)
/// - `chunkCompleteSession`: 300s request / 320s resource (multi-GB server-side full SHA-256 merge verification)
public struct URLSessionFactory: Sendable {
    // MARK: - Session Timeout Constants (Design Plan §4.5)

    public static let standardRequestTimeout: TimeInterval = 30
    public static let standardResourceTimeout: TimeInterval = 60

    public static let aiSearchRequestTimeout: TimeInterval = 110
    public static let aiSearchResourceTimeout: TimeInterval = 120

    public static let transferRequestTimeout: TimeInterval = 180
    public static let transferResourceTimeout: TimeInterval = 604_800 // 7 days; never cut off multi-GB transfers

    public static let streamRequestTimeout: TimeInterval = 180
    public static let streamResourceTimeout: TimeInterval = 604_800 // 7 days; never cut off long cold streams

    public static let chunkCompleteRequestTimeout: TimeInterval = 300
    public static let chunkCompleteResourceTimeout: TimeInterval = 320

    // MARK: - Per-Request Timeout Constants (Audit §5.2)

    public static let ordinaryGETTimeout: TimeInterval = 15
    public static let ordinaryWriteTimeout: TimeInterval = 20
    public static let aiTestTimeout: TimeInterval = 30
    public static let aiSearchTimeout: TimeInterval = 110
    public static let thumbTimeout: TimeInterval = 20
    public static let previewTimeout: TimeInterval = 30
    public static let diskCacheTimeout: TimeInterval = 120
    public static let originalTransferTimeout: TimeInterval = 180
    public static let chunkCompleteTimeout: TimeInterval = 300

    /// Default production factory backed by ephemeral, cookie-isolated sessions.
    public static let shared = URLSessionFactory()

    // MARK: - Five Preconfigured Sessions

    public let standardSession: URLSession
    public let aiSearchSession: URLSession
    public let transferSession: URLSession
    public let streamSession: URLSession
    public let chunkCompleteSession: URLSession

    /// Creates a factory with optional custom `URLProtocol` subclasses (for deterministic unit tests)
    /// and an optional per-configuration customizer.
    public init(
        protocolClasses: [AnyClass] = [],
        configure: ((URLSessionConfiguration) -> Void)? = nil
    ) {
        let standardConfig = Self.makeConfiguration(
            requestTimeout: Self.standardRequestTimeout,
            resourceTimeout: Self.standardResourceTimeout,
            protocolClasses: protocolClasses,
            configure: configure
        )
        let aiSearchConfig = Self.makeConfiguration(
            requestTimeout: Self.aiSearchRequestTimeout,
            resourceTimeout: Self.aiSearchResourceTimeout,
            protocolClasses: protocolClasses,
            configure: configure
        )
        let transferConfig = Self.makeConfiguration(
            requestTimeout: Self.transferRequestTimeout,
            resourceTimeout: Self.transferResourceTimeout,
            protocolClasses: protocolClasses,
            configure: configure
        )
        let streamConfig = Self.makeConfiguration(
            requestTimeout: Self.streamRequestTimeout,
            resourceTimeout: Self.streamResourceTimeout,
            protocolClasses: protocolClasses,
            configure: configure
        )
        let chunkCompleteConfig = Self.makeConfiguration(
            requestTimeout: Self.chunkCompleteRequestTimeout,
            resourceTimeout: Self.chunkCompleteResourceTimeout,
            protocolClasses: protocolClasses,
            configure: configure
        )

        self.standardSession = URLSession(configuration: standardConfig)
        self.aiSearchSession = URLSession(configuration: aiSearchConfig)
        self.transferSession = URLSession(configuration: transferConfig)
        self.streamSession = URLSession(configuration: streamConfig)
        self.chunkCompleteSession = URLSession(configuration: chunkCompleteConfig)
    }

    /// Initializes the factory with explicitly supplied `URLSession` instances.
    public init(
        standardSession: URLSession,
        aiSearchSession: URLSession,
        transferSession: URLSession,
        streamSession: URLSession,
        chunkCompleteSession: URLSession
    ) {
        self.standardSession = standardSession
        self.aiSearchSession = aiSearchSession
        self.transferSession = transferSession
        self.streamSession = streamSession
        self.chunkCompleteSession = chunkCompleteSession
    }

    /// Builds an ephemeral, cookie-isolated `URLSessionConfiguration` with exact timeouts.
    ///
    /// Cookie storage is intentionally disabled so explicit `X-API-Token` headers never collide
    /// with stale `pm_session` cookies across account switches or owner/staff roles.
    public static func makeConfiguration(
        requestTimeout: TimeInterval,
        resourceTimeout: TimeInterval,
        protocolClasses: [AnyClass] = [],
        configure: ((URLSessionConfiguration) -> Void)? = nil
    ) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = requestTimeout
        config.timeoutIntervalForResource = resourceTimeout
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.httpCookieStorage = nil
        if !protocolClasses.isEmpty {
            let existing = config.protocolClasses ?? []
            config.protocolClasses = protocolClasses + existing
        }
        configure?(config)
        return config
    }

    /// Builds a dedicated `URLSessionConfiguration` matching the `streamSession` profile (180s / 604800s)
    /// for delegate-driven callers such as `MediaStreamLoader`.
    public static func makeStreamConfiguration(
        protocolClasses: [AnyClass] = [],
        configure: ((URLSessionConfiguration) -> Void)? = nil
    ) -> URLSessionConfiguration {
        makeConfiguration(
            requestTimeout: streamRequestTimeout,
            resourceTimeout: streamResourceTimeout,
            protocolClasses: protocolClasses,
            configure: configure
        )
    }
}

// MARK: - Internal Shared Network Helpers

enum NetworkHelpers {
    static let maxErrorBodyBytes = 16_384

    static func normalizeBaseURL(_ rawServerUrl: String) throws -> String {
        let normalized = AppPreferencesSnapshot.normalizeServerURL(rawServerUrl)
        guard !normalized.isEmpty else {
            throw APIError.notConfigured
        }
        guard
            let url = URL(string: normalized),
            let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https",
            let host = url.host,
            !host.isEmpty
        else {
            throw APIError.invalidURL(rawServerUrl)
        }
        return normalized
    }

    static func buildURL(
        serverUrl: String,
        path: String,
        queryItems: [(String, String)] = []
    ) throws -> URL {
        let base = try normalizeBaseURL(serverUrl)
        let normalizedPath = path.hasPrefix("/") ? path : "/\(path)"
        var raw = "\(base)\(normalizedPath)"
        if !queryItems.isEmpty {
            raw += "?\(RFC3986Encoder.encodeQuery(queryItems))"
        }
        guard let url = URL(string: raw) else {
            throw APIError.invalidURL(raw)
        }
        return url
    }

    static func resolveMediaURL(serverUrl: String, relativeOrAbsoluteUrl: String) throws -> URL {
        let trimmed = relativeOrAbsoluteUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw APIError.invalidURL(relativeOrAbsoluteUrl)
        }
        let lower = trimmed.lowercased()
        let fullString: String
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            fullString = trimmed
        } else {
            let base = try normalizeBaseURL(serverUrl)
            let rel = trimmed.hasPrefix("/") ? trimmed : "/\(trimmed)"
            fullString = "\(base)\(rel)"
        }
        if let direct = URL(string: fullString) {
            return direct
        }
        if
            let encoded = fullString.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed),
            let fallback = URL(string: encoded)
        {
            return fallback
        }
        throw APIError.invalidURL(fullString)
    }

    struct ParsedErrorBody: Sendable {
        let message: String
        let requirePrivateConfirm: Bool
    }

    static func parseErrorBody(from data: Data, fallback: String) -> ParsedErrorBody {
        if !data.isEmpty,
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        {
            let requirePrivateConfirm = (obj["require_private_confirm"] as? Bool) ?? false
            let rawErr = (obj["error"] as? String)
                ?? (obj["message"] as? String)
                ?? ""
            let trimmed = rawErr.trimmingCharacters(in: .whitespacesAndNewlines)
            return ParsedErrorBody(
                message: trimmed.isEmpty ? fallback : trimmed,
                requirePrivateConfirm: requirePrivateConfirm
            )
        }

        if let text = String(data: data, encoding: .utf8) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return ParsedErrorBody(
                    message: String(trimmed.prefix(120)),
                    requirePrivateConfirm: false
                )
            }
        }
        return ParsedErrorBody(message: fallback, requirePrivateConfirm: false)
    }

    static func mapTransportError(_ error: any Error) -> APIError {
        if let apiError = error as? APIError {
            return apiError
        }
        if error is CancellationError {
            return .cancelled
        }
        if let urlError = error as? URLError {
            if urlError.code == .cancelled {
                return .cancelled
            }
            return .networkError(urlError.localizedDescription)
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            return .cancelled
        }
        return .networkError(error.localizedDescription)
    }

    static func checkCancellation() throws {
        if Task.isCancelled {
            throw APIError.cancelled
        }
    }
}
