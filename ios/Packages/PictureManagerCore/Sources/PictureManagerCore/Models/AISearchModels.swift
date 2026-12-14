import Foundation

/// AI deep search backend provider scheme (`openai_api` vs built-in free `gemini_web`).
public enum AISearchProvider: String, Sendable, Codable, Hashable, CaseIterable, Identifiable {
    case openAIAPI = "openai_api"
    case geminiWeb = "gemini_web"

    public var id: String { rawValue }

    public var badgeLabel: String {
        switch self {
        case .openAIAPI:
            return "方案一 API"
        case .geminiWeb:
            return "方案二 免费"
        }
    }

    public var segmentTitle: String {
        switch self {
        case .openAIAPI:
            return "方案一：自定义 API"
        case .geminiWeb:
            return "方案二：免费 Gemini Web"
        }
    }
}

/// Named AI deep search profile stored in preferences (`apiKey` persisted in Keychain on iOS).
public struct AISearchProfile: Sendable, Codable, Hashable, Identifiable {
    public static let builtinGeminiWebId = "builtin_gemini_web"
    public static let legacyBuiltinGeminiName = "新加坡免费 Gemini Web（0费用）"
    public static let defaultBuiltinGeminiName = "免费 Gemini Web"

    public let id: String
    public let name: String
    public let provider: AISearchProvider
    public let apiUrl: String
    public let apiKey: String
    public let model: String

    public init(
        id: String,
        name: String,
        provider: AISearchProvider,
        apiUrl: String = "",
        apiKey: String = "",
        model: String = ""
    ) {
        self.id = id
        self.name = name
        self.provider = provider
        self.apiUrl = apiUrl
        self.apiKey = apiKey
        self.model = model
    }

    public static var defaultBuiltin: AISearchProfile {
        AISearchProfile(
            id: builtinGeminiWebId,
            name: defaultBuiltinGeminiName,
            provider: .geminiWeb
        )
    }

    public var isCustomAPI: Bool {
        provider == .openAIAPI
    }

    public enum CodingKeys: String, CodingKey {
        case id
        case name
        case provider
        case apiUrl = "api_url"
        case apiKey = "api_key"
        case model
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        let rawProvider = try c.decodeIfPresent(String.self, forKey: .provider)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        provider = rawProvider == AISearchProvider.geminiWeb.rawValue ? .geminiWeb : .openAIAPI
        apiUrl = try c.decodeIfPresent(String.self, forKey: .apiUrl) ?? ""
        apiKey = try c.decodeIfPresent(String.self, forKey: .apiKey) ?? ""
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
    }

    /// Migrates legacy built-in name (`新加坡免费 Gemini Web（0费用）` -> `免费 Gemini Web`).
    public func migratedIfNeeded() -> AISearchProfile {
        if id == Self.builtinGeminiWebId && name == Self.legacyBuiltinGeminiName {
            return AISearchProfile(
                id: id,
                name: Self.defaultBuiltinGeminiName,
                provider: provider,
                apiUrl: apiUrl,
                apiKey: apiKey,
                model: model
            )
        }
        return self
    }

    /// Strips `apiKey` before serializing non-secret profile metadata to UserDefaults.
    public func redactedForNonSecretStorage() -> AISearchProfile {
        AISearchProfile(
            id: id,
            name: name,
            provider: provider,
            apiUrl: apiUrl,
            apiKey: "",
            model: model
        )
    }

    /// Returns a copy populated with the given secret `apiKey` loaded from Keychain.
    public func withAPIKey(_ newAPIKey: String) -> AISearchProfile {
        AISearchProfile(
            id: id,
            name: name,
            provider: provider,
            apiUrl: apiUrl,
            apiKey: newAPIKey,
            model: model
        )
    }

    public func shortHost() -> String {
        guard isCustomAPI else { return "新加坡免费通道" }
        let trimmed = apiUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        if let host = URL(string: trimmed)?.host, !host.isEmpty {
            return host
        }
        return String(trimmed.prefix(28))
    }

    public func subtitle() -> String {
        if isCustomAPI {
            let host = shortHost().isEmpty ? "未填地址" : shortHost()
            let masked = Self.maskAPIKey(apiKey)
            let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedModel.isEmpty {
                return "\(host) · \(trimmedModel) · \(masked)"
            }
            return "\(host) · 自动模型 · \(masked)"
        }
        return "新加坡内置通道 · 0 费用 · 免密钥"
    }

    public static func maskAPIKey(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "未填密钥" }
        if trimmed.count <= 8 { return "****" }
        return "\(trimmed.prefix(3))****\(trimmed.suffix(4))"
    }
}

/// Built-in 1-tap OpenAI-compatible presets matching `MainActivity.kt:1829-1835`.
public struct AISearchPreset: Sendable, Hashable, Identifiable {
    public let id: String
    public let label: String
    public let profileName: String
    public let apiUrl: String
    public let model: String

    public init(id: String, label: String, profileName: String, apiUrl: String, model: String) {
        self.id = id
        self.label = label
        self.profileName = profileName
        self.apiUrl = apiUrl
        self.model = model
    }

    public static let defaults: [AISearchPreset] = [
        AISearchPreset(
            id: "deepseek",
            label: "DeepSeek",
            profileName: "DeepSeek-V3",
            apiUrl: "https://api.deepseek.com/v1",
            model: "deepseek-chat"
        ),
        AISearchPreset(
            id: "qwen",
            label: "通义千问",
            profileName: "通义千问 Plus",
            apiUrl: "https://dashscope.aliyuncs.com/compatible-mode/v1",
            model: "qwen-plus"
        ),
        AISearchPreset(
            id: "siliconflow",
            label: "硅基流动",
            profileName: "硅基流动 Qwen",
            apiUrl: "https://api.siliconflow.cn/v1",
            model: "Qwen/Qwen2.5-72B-Instruct"
        ),
        AISearchPreset(
            id: "openai",
            label: "OpenAI",
            profileName: "GPT-4o mini",
            apiUrl: "https://api.openai.com/v1",
            model: "gpt-4o-mini"
        ),
        AISearchPreset(
            id: "openrouter",
            label: "OpenRouter",
            profileName: "OpenRouter Flash",
            apiUrl: "https://openrouter.ai/api/v1",
            model: "google/gemini-2.5-flash"
        ),
    ]
}

/// Response payload from `POST /api/search/ai` (110s read timeout).
public struct AISearchResponse: Sendable, Codable, Hashable {
    public let ok: Bool
    public let q: String
    public let provider: String
    public let profileName: String
    public let model: String
    public let scope: String
    public let activeFolders: [String]
    public let explanation: String
    public let intentSummary: String
    public let expandedQueries: [String]
    public let candidateCount: Int
    public let fallbackUsed: Bool
    public let total: Int
    public let latencyMs: Int
    public let items: [PictureItem]
    public let error: String

    public init(
        ok: Bool = false,
        q: String = "",
        provider: String = "",
        profileName: String = "",
        model: String = "",
        scope: String = "all",
        activeFolders: [String] = [],
        explanation: String = "",
        intentSummary: String = "",
        expandedQueries: [String] = [],
        candidateCount: Int = 0,
        fallbackUsed: Bool = false,
        total: Int = 0,
        latencyMs: Int = 0,
        items: [PictureItem] = [],
        error: String = ""
    ) {
        self.ok = ok
        self.q = q
        self.provider = provider
        self.profileName = profileName
        self.model = model
        self.scope = scope
        self.activeFolders = activeFolders
        self.explanation = explanation
        self.intentSummary = intentSummary
        self.expandedQueries = expandedQueries
        self.candidateCount = candidateCount
        self.fallbackUsed = fallbackUsed
        self.total = total
        self.latencyMs = latencyMs
        self.items = items
        self.error = error
    }

    public enum CodingKeys: String, CodingKey {
        case ok
        case q
        case provider
        case profileName = "profile_name"
        case model
        case scope
        case activeFolders = "active_folders"
        case explanation
        case intentSummary = "intent_summary"
        case expandedQueries = "expanded_queries"
        case candidateCount = "candidate_count"
        case fallbackUsed = "fallback_used"
        case total
        case latencyMs = "latency_ms"
        case items
        case error
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        q = try c.decodeIfPresent(String.self, forKey: .q) ?? ""
        provider = try c.decodeIfPresent(String.self, forKey: .provider) ?? ""
        profileName = try c.decodeIfPresent(String.self, forKey: .profileName) ?? ""
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
        scope = try c.decodeIfPresent(String.self, forKey: .scope) ?? "all"
        activeFolders = try c.decodeIfPresent([String].self, forKey: .activeFolders) ?? []
        explanation = try c.decodeIfPresent(String.self, forKey: .explanation) ?? ""
        intentSummary = try c.decodeIfPresent(String.self, forKey: .intentSummary) ?? ""
        expandedQueries = try c.decodeIfPresent([String].self, forKey: .expandedQueries) ?? []
        candidateCount = try c.decodeIfPresent(Int.self, forKey: .candidateCount) ?? 0
        fallbackUsed = try c.decodeIfPresent(Bool.self, forKey: .fallbackUsed) ?? false
        total = try c.decodeIfPresent(Int.self, forKey: .total) ?? 0
        latencyMs = try c.decodeIfPresent(Int.self, forKey: .latencyMs) ?? 0
        items = try c.decodeIfPresent([PictureItem].self, forKey: .items) ?? []
        error = try c.decodeIfPresent(String.self, forKey: .error) ?? ""
    }
}

/// Connectivity test result from `POST /api/search/ai/test` (30s read timeout).
public struct AIProviderTestResult: Sendable, Codable, Hashable {
    public let ok: Bool
    public let provider: String
    public let model: String
    public let endpoint: String
    public let latencyMs: Int
    public let message: String
    public let error: String

    public init(
        ok: Bool,
        provider: String = "",
        model: String = "",
        endpoint: String = "",
        latencyMs: Int = 0,
        message: String = "",
        error: String = ""
    ) {
        self.ok = ok
        self.provider = provider
        self.model = model
        self.endpoint = endpoint
        self.latencyMs = latencyMs
        self.message = message
        self.error = error
    }

    public enum CodingKeys: String, CodingKey {
        case ok
        case provider
        case model
        case endpoint
        case latencyMs = "latency_ms"
        case message
        case error
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        provider = try c.decodeIfPresent(String.self, forKey: .provider) ?? ""
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
        endpoint = try c.decodeIfPresent(String.self, forKey: .endpoint) ?? ""
        latencyMs = try c.decodeIfPresent(Int.self, forKey: .latencyMs) ?? 0
        message = try c.decodeIfPresent(String.self, forKey: .message) ?? ""
        error = try c.decodeIfPresent(String.self, forKey: .error) ?? ""
    }
}
