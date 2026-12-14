import Foundation

/// Full REST API client implementing `APIClientProtocol` against `services/picture-api/server.mjs`.
public actor APIClient: APIClientProtocol {
    public let sessions: URLSessionFactory
    private let chunkUploader: ChunkUploader
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(sessions: URLSessionFactory = .shared) {
        self.sessions = sessions
        self.chunkUploader = ChunkUploader(sessions: sessions)
    }

    // MARK: - Health, Authentication & Invites

    public func checkHealth(serverUrl: String) async throws -> HealthStatus {
        let request = try makeRequest(
            method: "GET",
            serverUrl: serverUrl,
            path: "/health",
            token: nil,
            timeout: URLSessionFactory.ordinaryGETTimeout
        )
        let (data, http) = try await execute(request, on: sessions.standardSession)
        try ensureSuccessStatus(http: http, data: data, fallback: "健康检查失败")
        return try decode(HealthStatus.self, from: data)
    }

    public func loginWithEmail(
        serverUrl: String,
        email: String,
        password: String,
        deviceLabel: String = "iOS"
    ) async throws -> AuthResult {
        let label = deviceLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let payload = LoginRequestBody(
            email: email.trimmingCharacters(in: .whitespacesAndNewlines),
            password: password,
            deviceLabel: String((label.isEmpty ? "iOS" : label).prefix(64))
        )
        let request = try makeJSONRequest(
            method: "POST",
            serverUrl: serverUrl,
            path: "/api/auth/login",
            token: nil,
            body: payload,
            timeout: URLSessionFactory.ordinaryWriteTimeout
        )
        let (data, http) = try await execute(request, on: sessions.standardSession)
        try ensureSuccessStatus(http: http, data: data, fallback: "登录失败")
        let envelope = try decode(AuthEnvelope.self, from: data)
        guard envelope.ok, let token = envelope.token, !token.isEmpty, let user = envelope.user else {
            let msg = envelope.error?.isEmpty == false ? (envelope.error ?? "登录失败") : "登录失败（HTTP \(http.statusCode)）"
            throw APIError.serverError(message: msg)
        }
        return AuthResult(token: token, user: user)
    }

    public func registerWithEmail(
        serverUrl: String,
        email: String,
        password: String,
        inviteCode: String,
        displayName: String? = nil,
        deviceLabel: String = "iOS"
    ) async throws -> AuthResult {
        let label = deviceLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let payload = RegisterRequestBody(
            email: email.trimmingCharacters(in: .whitespacesAndNewlines),
            password: password,
            inviteCode: inviteCode.trimmingCharacters(in: .whitespacesAndNewlines),
            displayName: (displayName ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            deviceLabel: String((label.isEmpty ? "iOS" : label).prefix(64))
        )
        let request = try makeJSONRequest(
            method: "POST",
            serverUrl: serverUrl,
            path: "/api/auth/register",
            token: nil,
            body: payload,
            timeout: URLSessionFactory.ordinaryWriteTimeout
        )
        let (data, http) = try await execute(request, on: sessions.standardSession)
        try ensureSuccessStatus(http: http, data: data, fallback: "注册失败")
        let envelope = try decode(AuthEnvelope.self, from: data)
        guard envelope.ok, let token = envelope.token, !token.isEmpty, let user = envelope.user else {
            let msg = envelope.error?.isEmpty == false ? (envelope.error ?? "注册失败") : "注册失败（HTTP \(http.statusCode)）"
            throw APIError.serverError(message: msg)
        }
        return AuthResult(token: token, user: user)
    }

    public func bindEmail(
        serverUrl: String,
        token: String,
        email: String,
        password: String?,
        currentPassword: String?,
        displayName: String?
    ) async throws -> AuthResult {
        let payload = BindEmailRequestBody(
            email: email.trimmingCharacters(in: .whitespacesAndNewlines),
            password: password ?? "",
            currentPassword: currentPassword ?? "",
            displayName: (displayName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        )
        let request = try makeJSONRequest(
            method: "POST",
            serverUrl: serverUrl,
            path: "/api/auth/bind-email",
            token: token,
            body: payload,
            timeout: URLSessionFactory.ordinaryWriteTimeout
        )
        let (data, http) = try await execute(request, on: sessions.standardSession)
        try ensureSuccessStatus(http: http, data: data, fallback: "绑定邮箱失败")
        let envelope = try decode(AuthEnvelope.self, from: data)
        guard envelope.ok, let newToken = envelope.token, !newToken.isEmpty, let user = envelope.user else {
            let msg = envelope.error?.isEmpty == false ? (envelope.error ?? "绑定邮箱失败") : "绑定邮箱失败（HTTP \(http.statusCode)）"
            throw APIError.serverError(message: msg)
        }
        return AuthResult(token: newToken, user: user)
    }

    public func logout(serverUrl: String, token: String) async {
        guard let request = try? makeJSONRequest(
            method: "POST",
            serverUrl: serverUrl,
            path: "/api/auth/logout",
            token: token,
            body: EmptyBody(),
            timeout: URLSessionFactory.ordinaryWriteTimeout
        ) else {
            return
        }
        _ = try? await sessions.standardSession.data(for: request)
    }

    public func fetchMe(serverUrl: String, token: String) async throws -> UserProfile {
        let request = try makeRequest(
            method: "GET",
            serverUrl: serverUrl,
            path: "/api/auth/me",
            token: token,
            timeout: URLSessionFactory.ordinaryGETTimeout
        )
        let (data, http) = try await execute(request, on: sessions.standardSession)
        try ensureSuccessStatus(http: http, data: data, fallback: "获取账号信息失败")
        return try decode(UserProfile.self, from: data)
    }

    public func fetchStats(serverUrl: String, token: String) async throws -> StatsResponse {
        let request = try makeRequest(
            method: "GET",
            serverUrl: serverUrl,
            path: "/api/stats",
            token: token,
            timeout: URLSessionFactory.ordinaryGETTimeout
        )
        let (data, http) = try await execute(request, on: sessions.standardSession)
        try ensureSuccessStatus(http: http, data: data, fallback: "获取统计信息失败")
        return try decode(StatsResponse.self, from: data)
    }

    public func createInviteCode(
        serverUrl: String,
        token: String,
        note: String,
        maxUses: Int
    ) async throws -> InviteInfo {
        let cleanNote = String(note.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        let payload = CreateInviteRequestBody(
            note: cleanNote,
            maxUses: min(50, max(1, maxUses))
        )
        let request = try makeJSONRequest(
            method: "POST",
            serverUrl: serverUrl,
            path: "/api/admin/invites",
            token: token,
            body: payload,
            timeout: URLSessionFactory.ordinaryWriteTimeout
        )
        let (data, http) = try await execute(request, on: sessions.standardSession)
        try ensureSuccessStatus(http: http, data: data, fallback: "生成邀请码失败")
        let envelope = try decode(CreateInviteEnvelope.self, from: data)
        guard envelope.ok, let invite = envelope.invite else {
            let msg = envelope.error?.isEmpty == false ? (envelope.error ?? "生成邀请码失败") : "生成邀请码失败（HTTP \(http.statusCode)）"
            throw APIError.serverError(message: msg)
        }
        return invite
    }

    // MARK: - Folders, Search & AI Deep Search

    public func fetchFolders(
        serverUrl: String,
        token: String,
        scope: SearchScope,
        libraryId: String?
    ) async throws -> [FolderItem] {
        var queryItems: [(String, String)] = [("scope", scope.rawValue)]
        if let libId = libraryId?.trimmingCharacters(in: .whitespacesAndNewlines), !libId.isEmpty {
            queryItems.append(("library_id", libId))
        }
        let request = try makeRequest(
            method: "GET",
            serverUrl: serverUrl,
            path: "/api/folders",
            queryItems: queryItems,
            token: token,
            timeout: URLSessionFactory.ordinaryGETTimeout
        )
        let (data, http) = try await execute(request, on: sessions.standardSession)
        try ensureSuccessStatus(http: http, data: data, fallback: "获取目录失败")
        let envelope = try decode(FoldersEnvelope.self, from: data)
        return envelope.folders ?? []
    }

    public func search(
        serverUrl: String,
        token: String,
        query: String,
        scope: SearchScope,
        limit: Int,
        offset: Int,
        mode: SearchMode,
        folders: [String],
        libraryId: String?,
        sort: SortMode,
        filter: FilterMode
    ) async throws -> SearchResponse {
        let clampedLimit = min(120, max(1, limit))
        let clampedOffset = max(0, offset)
        var queryItems: [(String, String)] = [
            ("q", query),
            ("scope", scope.rawValue),
            ("mode", mode.rawValue),
            ("limit", String(clampedLimit)),
            ("offset", String(clampedOffset)),
        ]

        let cleanFolders = folders
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !cleanFolders.isEmpty {
            queryItems.append(("folders", cleanFolders.joined(separator: ",")))
        }

        if let libId = libraryId?.trimmingCharacters(in: .whitespacesAndNewlines), !libId.isEmpty {
            queryItems.append(("library_id", libId))
        }

        // Preserve backend relevance ordering when a query is present and sort is `.latest`.
        let hasQuery = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let sortValue = sort.queryValue(hasQuery: hasQuery)
        if !sortValue.isEmpty {
            queryItems.append(("sort", sortValue))
        }

        if let filterValue = filter.queryValue {
            queryItems.append(("filter", filterValue))
        }

        let request = try makeRequest(
            method: "GET",
            serverUrl: serverUrl,
            path: "/api/search",
            queryItems: queryItems,
            token: token,
            timeout: URLSessionFactory.ordinaryGETTimeout
        )
        let (data, http) = try await execute(request, on: sessions.standardSession)
        try ensureSuccessStatus(http: http, data: data, fallback: "搜索失败")
        return try decode(SearchResponse.self, from: data)
    }

    public func testAISearchProfile(
        serverUrl: String,
        token: String,
        profile: AISearchProfile
    ) async throws -> AIProviderTestResult {
        let payload = AITestRequestBody(
            provider: profile.provider.rawValue,
            apiUrl: profile.apiUrl.trimmingCharacters(in: .whitespacesAndNewlines),
            apiKey: profile.apiKey.trimmingCharacters(in: .whitespacesAndNewlines),
            model: profile.model.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        let request = try makeJSONRequest(
            method: "POST",
            serverUrl: serverUrl,
            path: "/api/search/ai/test",
            token: token,
            body: payload,
            timeout: URLSessionFactory.aiTestTimeout
        )
        let (data, http) = try await execute(request, on: sessions.standardSession)

        // Authentication / authorization errors belong to our server session and must throw.
        if http.statusCode == 401 || http.statusCode == 403 {
            try ensureSuccessStatus(http: http, data: data, fallback: "AI 连通性测试失败")
        }

        if let decoded = try? decoder.decode(AIProviderTestResult.self, from: data) {
            let ok = (200...299).contains(http.statusCode) && decoded.ok
            let message = decoded.message.isEmpty ? (ok ? "连接测试成功" : "") : decoded.message
            let errorText = decoded.error.isEmpty ? (ok ? "" : "测试失败（HTTP \(http.statusCode)）") : decoded.error
            return AIProviderTestResult(
                ok: ok,
                provider: decoded.provider.isEmpty ? profile.provider.rawValue : decoded.provider,
                model: decoded.model.isEmpty ? profile.model : decoded.model,
                endpoint: decoded.endpoint,
                latencyMs: decoded.latencyMs,
                message: message,
                error: errorText
            )
        }

        try ensureSuccessStatus(http: http, data: data, fallback: "AI 连通性测试失败")
        throw APIError.decodingFailed("无法解析 AI 连通性测试响应")
    }

    public func aiSearch(
        serverUrl: String,
        token: String,
        query: String,
        profile: AISearchProfile,
        scope: SearchScope,
        folders: [String],
        libraryId: String?,
        limit: Int
    ) async throws -> AISearchResponse {
        let cleanFolders = folders
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let payload = AISearchRequestBody(
            query: query.trimmingCharacters(in: .whitespacesAndNewlines),
            provider: profile.provider.rawValue,
            profileName: profile.name,
            apiUrl: profile.apiUrl.trimmingCharacters(in: .whitespacesAndNewlines),
            apiKey: profile.apiKey.trimmingCharacters(in: .whitespacesAndNewlines),
            model: profile.model.trimmingCharacters(in: .whitespacesAndNewlines),
            scope: scope.rawValue,
            folders: cleanFolders,
            libraryId: (libraryId ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            limit: min(40, max(1, limit))
        )
        let request = try makeJSONRequest(
            method: "POST",
            serverUrl: serverUrl,
            path: "/api/search/ai",
            token: token,
            body: payload,
            timeout: URLSessionFactory.aiSearchTimeout
        )
        let (data, http) = try await execute(request, on: sessions.aiSearchSession)
        try ensureSuccessStatus(http: http, data: data, fallback: "AI 搜图失败")
        let decoded = try decode(AISearchResponse.self, from: data)
        guard decoded.ok else {
            let msg = decoded.error.isEmpty ? "AI 搜图失败（HTTP \(http.statusCode)）" : decoded.error
            throw APIError.serverError(message: msg)
        }
        return decoded
    }

    // MARK: - Libraries & Collaborator Shares

    public func fetchLibraries(serverUrl: String, token: String) async throws -> [LibraryInfo] {
        let request = try makeRequest(
            method: "GET",
            serverUrl: serverUrl,
            path: "/api/libraries",
            token: token,
            timeout: URLSessionFactory.ordinaryGETTimeout
        )
        let (data, http) = try await execute(request, on: sessions.standardSession)
        return try parseLibrariesEnvelope(data: data, http: http, fallback: "获取图库列表失败")
    }

    public func createLibrary(
        serverUrl: String,
        token: String,
        request payload: CreateLibraryRequest
    ) async throws -> [LibraryInfo] {
        let request = try makeJSONRequest(
            method: "POST",
            serverUrl: serverUrl,
            path: "/api/libraries",
            token: token,
            body: payload,
            timeout: URLSessionFactory.ordinaryWriteTimeout
        )
        let (data, http) = try await execute(request, on: sessions.standardSession)
        return try parseLibrariesEnvelope(data: data, http: http, fallback: "新建图库失败")
    }

    public func updateLibrary(
        serverUrl: String,
        token: String,
        libraryId: String,
        request payload: UpdateLibraryRequest
    ) async throws -> [LibraryInfo] {
        let encodedId = RFC3986Encoder.encode(libraryId.trimmingCharacters(in: .whitespacesAndNewlines))
        let request = try makeJSONRequest(
            method: "PATCH",
            serverUrl: serverUrl,
            path: "/api/libraries/\(encodedId)",
            token: token,
            body: payload,
            timeout: URLSessionFactory.ordinaryWriteTimeout
        )
        let (data, http) = try await execute(request, on: sessions.standardSession)
        return try parseLibrariesEnvelope(data: data, http: http, fallback: "更新图库失败")
    }

    public func deleteOrLeaveLibrary(
        serverUrl: String,
        token: String,
        libraryId: String
    ) async throws -> [LibraryInfo] {
        let encodedId = RFC3986Encoder.encode(libraryId.trimmingCharacters(in: .whitespacesAndNewlines))
        let request = try makeRequest(
            method: "DELETE",
            serverUrl: serverUrl,
            path: "/api/libraries/\(encodedId)",
            token: token,
            timeout: URLSessionFactory.ordinaryWriteTimeout
        )
        let (data, http) = try await execute(request, on: sessions.standardSession)
        return try parseLibrariesEnvelope(data: data, http: http, fallback: "删除或退出图库失败")
    }

    public func shareLibrary(
        serverUrl: String,
        token: String,
        libraryId: String,
        targetEmail: String,
        permission: String
    ) async throws -> [LibraryInfo] {
        let encodedId = RFC3986Encoder.encode(libraryId.trimmingCharacters(in: .whitespacesAndNewlines))
        let cleanPerm = permission.trimmingCharacters(in: .whitespacesAndNewlines)
        let payload = ShareLibraryRequestBody(
            email: targetEmail.trimmingCharacters(in: .whitespacesAndNewlines),
            permission: cleanPerm.isEmpty ? "read" : cleanPerm
        )
        let request = try makeJSONRequest(
            method: "POST",
            serverUrl: serverUrl,
            path: "/api/libraries/\(encodedId)/shares",
            token: token,
            body: payload,
            timeout: URLSessionFactory.ordinaryWriteTimeout
        )
        let (data, http) = try await execute(request, on: sessions.standardSession)
        return try parseLibrariesEnvelope(data: data, http: http, fallback: "分享图库失败")
    }

    public func revokeLibraryShare(
        serverUrl: String,
        token: String,
        libraryId: String,
        targetUserId: String
    ) async throws -> [LibraryInfo] {
        let encodedLib = RFC3986Encoder.encode(libraryId.trimmingCharacters(in: .whitespacesAndNewlines))
        let encodedUser = RFC3986Encoder.encode(targetUserId.trimmingCharacters(in: .whitespacesAndNewlines))
        let request = try makeRequest(
            method: "DELETE",
            serverUrl: serverUrl,
            path: "/api/libraries/\(encodedLib)/shares/\(encodedUser)",
            token: token,
            timeout: URLSessionFactory.ordinaryWriteTimeout
        )
        let (data, http) = try await execute(request, on: sessions.standardSession)
        return try parseLibrariesEnvelope(data: data, http: http, fallback: "取消分享失败")
    }

    // MARK: - Item Mutations (Strict `item_id` vs `id` Isolation)

    public func deleteSingleItem(
        serverUrl: String,
        token: String,
        libraryId: String,
        itemId: String
    ) async throws {
        let encodedLib = RFC3986Encoder.encode(libraryId.trimmingCharacters(in: .whitespacesAndNewlines))
        let encodedItem = RFC3986Encoder.encode(itemId.trimmingCharacters(in: .whitespacesAndNewlines))
        let request = try makeRequest(
            method: "DELETE",
            serverUrl: serverUrl,
            path: "/api/libraries/\(encodedLib)/items/\(encodedItem)",
            token: token,
            timeout: URLSessionFactory.ordinaryWriteTimeout
        )
        let (data, http) = try await execute(request, on: sessions.standardSession)
        try ensureOKEnvelope(http: http, data: data, fallback: "删除失败")
    }

    public func deleteItemsBatch(
        serverUrl: String,
        token: String,
        items: [ItemRefByItemId]
    ) async throws -> BatchDeleteResult {
        // Strictly serializes `item_id` via `ItemRefByItemId`.
        let payload = BatchItemsByItemIdBody(items: items)
        let request = try makeJSONRequest(
            method: "POST",
            serverUrl: serverUrl,
            path: "/api/items/delete",
            token: token,
            body: payload,
            timeout: URLSessionFactory.ordinaryWriteTimeout
        )
        let (data, http) = try await execute(request, on: sessions.standardSession)
        if let decoded = try? decoder.decode(BatchDeleteResult.self, from: data) {
            if !(200...299).contains(http.statusCode) && decoded.deleted == 0 {
                let msg = decoded.error.isEmpty ? "批量删除失败（HTTP \(http.statusCode)）" : decoded.error
                throw APIError.fromHTTP(statusCode: http.statusCode, message: msg)
            }
            return decoded
        }
        try ensureSuccessStatus(http: http, data: data, fallback: "批量删除失败")
        throw APIError.decodingFailed("无法解析批量删除响应")
    }

    public func transferItems(
        serverUrl: String,
        token: String,
        action: TransferAction,
        items: [ItemRefByItemId],
        targetLibraryIds: [String]
    ) async throws -> TransferResult {
        // Strictly serializes `item_id` via `ItemRefByItemId`.
        let payload = TransferRequestBody(
            action: action.rawValue,
            items: items,
            targetLibraryIds: targetLibraryIds
        )
        let request = try makeJSONRequest(
            method: "POST",
            serverUrl: serverUrl,
            path: "/api/items/transfer",
            token: token,
            body: payload,
            timeout: URLSessionFactory.ordinaryWriteTimeout
        )
        let (data, http) = try await execute(request, on: sessions.standardSession)
        if let decoded = try? decoder.decode(TransferResult.self, from: data) {
            if !(200...299).contains(http.statusCode) && decoded.transferred == 0 {
                let msg = decoded.error.isEmpty ? "跨库传输失败（HTTP \(http.statusCode)）" : decoded.error
                throw APIError.fromHTTP(statusCode: http.statusCode, message: msg)
            }
            return decoded
        }
        try ensureSuccessStatus(http: http, data: data, fallback: "跨库传输失败")
        throw APIError.decodingFailed("无法解析跨库传输响应")
    }

    public func updateItemTags(
        serverUrl: String,
        token: String,
        libraryId: String,
        itemId: String,
        userTags: [String]?,
        blockedTags: [String]?,
        summary: String?
    ) async throws -> TagUpdateResult {
        let encodedLib = RFC3986Encoder.encode(libraryId.trimmingCharacters(in: .whitespacesAndNewlines))
        let encodedItem = RFC3986Encoder.encode(itemId.trimmingCharacters(in: .whitespacesAndNewlines))
        let payload = UpdateItemTagsRequestBody(
            userTags: userTags.map(cleanTagList),
            blockedTags: blockedTags.map(cleanTagList),
            summary: summary?.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        let request = try makeJSONRequest(
            method: "PATCH",
            serverUrl: serverUrl,
            path: "/api/libraries/\(encodedLib)/items/\(encodedItem)/tags",
            token: token,
            body: payload,
            timeout: URLSessionFactory.ordinaryWriteTimeout
        )
        let (data, http) = try await execute(request, on: sessions.standardSession)
        try ensureSuccessStatus(http: http, data: data, fallback: "保存标签失败")
        let decoded = try decode(TagUpdateResult.self, from: data)
        guard decoded.ok else {
            let msg = decoded.error.isEmpty ? "保存标签失败（HTTP \(http.statusCode)）" : decoded.error
            throw APIError.serverError(message: msg)
        }
        return decoded
    }

    public func batchUpdateTags(
        serverUrl: String,
        token: String,
        items: [ItemRefById],
        addUserTags: [String],
        removeUserTags: [String],
        addBlockedTags: [String],
        removeBlockedTags: [String]
    ) async throws -> BatchTagResult {
        // Strictly serializes `id` via `ItemRefById`.
        let cleanAddUser = cleanTagList(addUserTags)
        let cleanRemUser = cleanTagList(removeUserTags)
        let cleanAddBlocked = cleanTagList(addBlockedTags)
        let cleanRemBlocked = cleanTagList(removeBlockedTags)
        let payload = BatchUpdateTagsRequestBody(
            items: items,
            addUserTags: cleanAddUser.isEmpty ? nil : cleanAddUser,
            removeUserTags: cleanRemUser.isEmpty ? nil : cleanRemUser,
            addBlockedTags: cleanAddBlocked.isEmpty ? nil : cleanAddBlocked,
            removeBlockedTags: cleanRemBlocked.isEmpty ? nil : cleanRemBlocked
        )
        let request = try makeJSONRequest(
            method: "POST",
            serverUrl: serverUrl,
            path: "/api/items/batch-tags",
            token: token,
            body: payload,
            timeout: URLSessionFactory.ordinaryWriteTimeout
        )
        let (data, http) = try await execute(request, on: sessions.standardSession)
        if let decoded = try? decoder.decode(BatchTagResult.self, from: data) {
            if !(200...299).contains(http.statusCode) && decoded.updated == 0 {
                let msg = decoded.error.isEmpty ? "批量打标失败（HTTP \(http.statusCode)）" : decoded.error
                throw APIError.fromHTTP(statusCode: http.statusCode, message: msg)
            }
            return decoded
        }
        try ensureSuccessStatus(http: http, data: data, fallback: "批量打标失败")
        throw APIError.decodingFailed("无法解析批量打标响应")
    }

    public func listQuickTags(serverUrl: String, token: String) async throws -> [QuickTagItem] {
        let request = try makeRequest(
            method: "GET",
            serverUrl: serverUrl,
            path: "/api/quick-tags",
            token: token,
            timeout: URLSessionFactory.ordinaryGETTimeout
        )
        let (data, http) = try await execute(request, on: sessions.standardSession)
        return try parseQuickTagsEnvelope(data: data, http: http, fallback: "获取快捷标签失败")
    }

    public func addQuickTag(
        serverUrl: String,
        token: String,
        tag: String,
        groupName: String
    ) async throws -> [QuickTagItem] {
        let cleanGroup = groupName.trimmingCharacters(in: .whitespacesAndNewlines)
        let payload = AddQuickTagRequestBody(
            tag: tag.trimmingCharacters(in: .whitespacesAndNewlines),
            groupName: cleanGroup.isEmpty ? "常用" : cleanGroup
        )
        let request = try makeJSONRequest(
            method: "POST",
            serverUrl: serverUrl,
            path: "/api/quick-tags",
            token: token,
            body: payload,
            timeout: URLSessionFactory.ordinaryWriteTimeout
        )
        let (data, http) = try await execute(request, on: sessions.standardSession)
        return try parseQuickTagsEnvelope(data: data, http: http, fallback: "添加快捷标签失败")
    }

    public func deleteQuickTag(
        serverUrl: String,
        token: String,
        tag: String
    ) async throws -> [QuickTagItem] {
        let encodedTag = RFC3986Encoder.encode(tag.trimmingCharacters(in: .whitespacesAndNewlines))
        let request = try makeRequest(
            method: "DELETE",
            serverUrl: serverUrl,
            path: "/api/quick-tags/\(encodedTag)",
            token: token,
            timeout: URLSessionFactory.ordinaryWriteTimeout
        )
        let (data, http) = try await execute(request, on: sessions.standardSession)
        return try parseQuickTagsEnvelope(data: data, http: http, fallback: "删除快捷标签失败")
    }

    public func setItemStarred(
        serverUrl: String,
        token: String,
        item: ItemRefById,
        starred: Bool
    ) async throws -> StarUpdateResult {
        // Strictly serializes `id` via `StarItemRequestBody`.
        let payload = StarItemRequestBody(
            libraryId: item.libraryId,
            id: item.id,
            starred: starred
        )
        let request = try makeJSONRequest(
            method: "POST",
            serverUrl: serverUrl,
            path: "/api/items/star",
            token: token,
            body: payload,
            timeout: URLSessionFactory.ordinaryWriteTimeout
        )
        let (data, http) = try await execute(request, on: sessions.standardSession)
        try ensureSuccessStatus(http: http, data: data, fallback: "收藏操作失败")
        let envelope = try decode(StarResponseEnvelope.self, from: data)
        guard envelope.ok == true else {
            let msg = envelope.error?.isEmpty == false ? (envelope.error ?? "收藏操作失败") : "收藏操作失败（HTTP \(http.statusCode)）"
            throw APIError.serverError(message: msg)
        }
        return StarUpdateResult(
            ok: true,
            starred: envelope.starred ?? starred,
            item: envelope.item,
            error: envelope.error ?? ""
        )
    }

    public func recordItemsSent(
        serverUrl: String,
        token: String,
        items: [ItemRefById]
    ) async {
        let trimmedServer = serverUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let validItems = items.filter {
            !$0.libraryId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !$0.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !trimmedServer.isEmpty, !trimmedToken.isEmpty, !validItems.isEmpty else {
            return
        }
        // Strictly serializes `id` via `ItemRefById`.
        guard let request = try? makeJSONRequest(
            method: "POST",
            serverUrl: trimmedServer,
            path: "/api/items/record-send",
            token: trimmedToken,
            body: BatchItemsByIdBody(items: validItems),
            timeout: URLSessionFactory.ordinaryWriteTimeout
        ) else {
            return
        }
        _ = try? await sessions.standardSession.data(for: request)
    }

    public func resetSendStats(
        serverUrl: String,
        token: String,
        item: ItemRefById?
    ) async throws -> Int {
        // Strictly serializes `id` (or empty object `{}` for resetting all editable libraries).
        let lib = item?.libraryId.trimmingCharacters(in: .whitespacesAndNewlines)
        let itemId = item?.id.trimmingCharacters(in: .whitespacesAndNewlines)
        let payload = ResetStatsRequestBody(
            libraryId: (lib?.isEmpty == false) ? lib : nil,
            id: (itemId?.isEmpty == false) ? itemId : nil
        )
        let request = try makeJSONRequest(
            method: "POST",
            serverUrl: serverUrl,
            path: "/api/items/reset-stats",
            token: token,
            body: payload,
            timeout: URLSessionFactory.ordinaryWriteTimeout
        )
        let (data, http) = try await execute(request, on: sessions.standardSession)
        try ensureSuccessStatus(http: http, data: data, fallback: "重置发图统计失败")
        let envelope = try decode(ResetStatsEnvelope.self, from: data)
        guard envelope.ok == true else {
            let msg = envelope.error?.isEmpty == false ? (envelope.error ?? "重置发图统计失败") : "重置发图统计失败（HTTP \(http.statusCode)）"
            throw APIError.serverError(message: msg)
        }
        return envelope.resetCount ?? 0
    }

    // MARK: - 30-Day Trash

    public func fetchTrash(serverUrl: String, token: String) async throws -> TrashListResponse {
        let request = try makeRequest(
            method: "GET",
            serverUrl: serverUrl,
            path: "/api/trash",
            token: token,
            timeout: URLSessionFactory.ordinaryGETTimeout
        )
        let (data, http) = try await execute(request, on: sessions.standardSession)
        try ensureOKEnvelope(http: http, data: data, fallback: "获取回收站失败")
        return try decode(TrashListResponse.self, from: data)
    }

    public func restoreTrashItem(
        serverUrl: String,
        token: String,
        trashId: String
    ) async throws -> TrashRestoreResult {
        let encodedId = RFC3986Encoder.encode(trashId.trimmingCharacters(in: .whitespacesAndNewlines))
        let request = try makeJSONRequest(
            method: "POST",
            serverUrl: serverUrl,
            path: "/api/trash/\(encodedId)/restore",
            token: token,
            body: EmptyBody(),
            timeout: URLSessionFactory.ordinaryWriteTimeout
        )
        let (data, http) = try await execute(request, on: sessions.standardSession)
        try ensureSuccessStatus(http: http, data: data, fallback: "恢复失败")
        let envelope = try decode(TrashRestoreEnvelope.self, from: data)
        guard envelope.ok == true else {
            let msg = envelope.error?.isEmpty == false ? (envelope.error ?? "恢复失败") : "恢复失败（HTTP \(http.statusCode)）"
            throw APIError.serverError(message: msg)
        }
        return TrashRestoreResult(
            restoredLibraryId: envelope.restoredLibraryId ?? "",
            restoredLibraryName: envelope.restoredLibraryName ?? ""
        )
    }

    public func restoreAllTrash(serverUrl: String, token: String) async throws -> Int {
        let request = try makeJSONRequest(
            method: "POST",
            serverUrl: serverUrl,
            path: "/api/trash/restore-batch",
            token: token,
            body: RestoreAllTrashRequestBody(all: true),
            timeout: URLSessionFactory.ordinaryWriteTimeout
        )
        let (data, http) = try await execute(request, on: sessions.standardSession)
        try ensureSuccessStatus(http: http, data: data, fallback: "全部恢复失败")
        let envelope = try decode(RestoreBatchEnvelope.self, from: data)
        guard envelope.ok == true else {
            let msg = envelope.error?.isEmpty == false ? (envelope.error ?? "全部恢复失败") : "全部恢复失败（HTTP \(http.statusCode)）"
            throw APIError.serverError(message: msg)
        }
        return envelope.restored ?? 0
    }

    public func permanentlyDeleteTrashItem(
        serverUrl: String,
        token: String,
        trashId: String
    ) async throws -> Int64 {
        let encodedId = RFC3986Encoder.encode(trashId.trimmingCharacters(in: .whitespacesAndNewlines))
        let request = try makeRequest(
            method: "DELETE",
            serverUrl: serverUrl,
            path: "/api/trash/\(encodedId)",
            token: token,
            timeout: URLSessionFactory.ordinaryWriteTimeout
        )
        let (data, http) = try await execute(request, on: sessions.standardSession)
        try ensureSuccessStatus(http: http, data: data, fallback: "彻底删除失败")
        let envelope = try decode(TrashDeleteEnvelope.self, from: data)
        guard envelope.ok == true else {
            let msg = envelope.error?.isEmpty == false ? (envelope.error ?? "彻底删除失败") : "彻底删除失败（HTTP \(http.statusCode)）"
            throw APIError.serverError(message: msg)
        }
        return envelope.freedBytes ?? 0
    }

    public func emptyTrash(serverUrl: String, token: String) async throws -> Int {
        let request = try makeJSONRequest(
            method: "POST",
            serverUrl: serverUrl,
            path: "/api/trash/empty",
            token: token,
            body: EmptyBody(),
            timeout: URLSessionFactory.ordinaryWriteTimeout
        )
        let (data, http) = try await execute(request, on: sessions.standardSession)
        try ensureSuccessStatus(http: http, data: data, fallback: "清空回收站失败")
        let envelope = try decode(EmptyTrashEnvelope.self, from: data)
        guard envelope.ok == true else {
            let msg = envelope.error?.isEmpty == false ? (envelope.error ?? "清空回收站失败") : "清空回收站失败（HTTP \(http.statusCode)）"
            throw APIError.serverError(message: msg)
        }
        return envelope.purged ?? 0
    }

    // MARK: - Self-Hosted Public Image Shares

    public func createPublicShares(
        serverUrl: String,
        token: String,
        items: [ItemRefByItemId],
        variant: SelfHostedShareVariant,
        expiresDays: Int,
        confirmPrivate: Bool
    ) async throws -> SelfHostedSharesResponse {
        // Strictly serializes `item_id` via `ItemRefByItemId`.
        let payload = CreateSharesRequestBody(
            items: items,
            variant: variant.rawValue,
            expiresDays: min(3650, max(0, expiresDays)),
            confirmPrivate: confirmPrivate
        )
        let request = try makeJSONRequest(
            method: "POST",
            serverUrl: serverUrl,
            path: "/api/shares",
            token: token,
            body: payload,
            timeout: URLSessionFactory.ordinaryWriteTimeout
        )
        let (data, http) = try await execute(request, on: sessions.standardSession)
        if !(200...299).contains(http.statusCode) {
            let parsed = NetworkHelpers.parseErrorBody(
                from: data,
                fallback: "生成外链失败（HTTP \(http.statusCode)）"
            )
            throw APIError.fromHTTP(
                statusCode: http.statusCode,
                message: parsed.message,
                requirePrivateConfirm: parsed.requirePrivateConfirm
            )
        }
        let decoded = try decode(SelfHostedSharesResponse.self, from: data)
        if decoded.requirePrivateConfirm {
            throw APIError.requirePrivateConfirm(decoded.error)
        }
        guard decoded.ok else {
            let msg = decoded.error.isEmpty ? "生成外链失败（HTTP \(http.statusCode)）" : decoded.error
            throw APIError.serverError(message: msg)
        }
        return decoded
    }

    public func listPublicShares(
        serverUrl: String,
        token: String,
        limit: Int
    ) async throws -> SelfHostedSharesResponse {
        let clampedLimit = min(300, max(1, limit))
        let request = try makeRequest(
            method: "GET",
            serverUrl: serverUrl,
            path: "/api/shares",
            queryItems: [("limit", String(clampedLimit))],
            token: token,
            timeout: URLSessionFactory.ordinaryGETTimeout
        )
        let (data, http) = try await execute(request, on: sessions.standardSession)
        try ensureSuccessStatus(http: http, data: data, fallback: "获取外链列表失败")
        let decoded = try decode(SelfHostedSharesResponse.self, from: data)
        guard decoded.ok else {
            let msg = decoded.error.isEmpty ? "获取外链列表失败（HTTP \(http.statusCode)）" : decoded.error
            throw APIError.serverError(message: msg)
        }
        return decoded
    }

    public func revokePublicShare(
        serverUrl: String,
        token: String,
        shareCode: String
    ) async throws {
        let encodedCode = RFC3986Encoder.encode(shareCode.trimmingCharacters(in: .whitespacesAndNewlines))
        let request = try makeRequest(
            method: "DELETE",
            serverUrl: serverUrl,
            path: "/api/shares/\(encodedCode)",
            token: token,
            timeout: URLSessionFactory.ordinaryWriteTimeout
        )
        let (data, http) = try await execute(request, on: sessions.standardSession)
        try ensureOKEnvelope(http: http, data: data, fallback: "撤销外链失败")
    }

    // MARK: - Sync Helpers & Authenticated Media Streaming

    public func checkSyncHashes(
        serverUrl: String,
        token: String,
        hashes: [String],
        libraryIds: [String]
    ) async throws -> HashCheckResult {
        let cleanHashes = hashes
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        let cleanLibs = libraryIds
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let payload = CheckHashesRequestBody(
            hashes: cleanHashes,
            libraryIds: cleanLibs.isEmpty ? nil : cleanLibs
        )
        let request = try makeJSONRequest(
            method: "POST",
            serverUrl: serverUrl,
            path: "/api/sync/check-hashes",
            token: token,
            body: payload,
            timeout: URLSessionFactory.ordinaryWriteTimeout
        )
        let (data, http) = try await execute(request, on: sessions.standardSession)
        try ensureOKEnvelope(http: http, data: data, fallback: "同步查重失败")
        let decoded = try decode(HashCheckResult.self, from: data)
        if decoded.libraryIds.isEmpty && !cleanLibs.isEmpty {
            return HashCheckResult(
                libraryIds: cleanLibs,
                libraryNames: decoded.libraryNames,
                libraryId: decoded.libraryId.isEmpty ? (cleanLibs.first ?? "") : decoded.libraryId,
                libraryName: decoded.libraryName,
                existing: decoded.existing,
                usedBytes: decoded.usedBytes,
                quotaMaxBytes: decoded.quotaMaxBytes,
                maxUploadBytes: decoded.maxUploadBytes
            )
        }
        return decoded
    }

    /// Convenience wrapper delegating direct raw binary upload (`POST /api/sync/upload`) to `ChunkUploader`.
    public func uploadOriginalDirect(
        serverUrl: String,
        token: String,
        fileURL: URL,
        metadata: UploadMetadata,
        onBytesWritten: (@Sendable (Int64) -> Void)? = nil
    ) async throws -> UploadResponse {
        try await chunkUploader.uploadOriginalDirect(
            serverUrl: serverUrl,
            token: token,
            fileURL: fileURL,
            metadata: metadata,
            onBytesWritten: onBytesWritten
        )
    }

    public func uploadThumbJPEG(
        serverUrl: String,
        token: String,
        assetId: String,
        jpegData: Data,
        libraryIds: [String]
    ) async throws {
        try await uploadDerivedJPEG(
            serverUrl: serverUrl,
            token: token,
            path: "/api/sync/thumb",
            assetId: assetId,
            jpegData: jpegData,
            libraryIds: libraryIds,
            timeout: URLSessionFactory.thumbTimeout,
            fallbackError: "缩略图上传失败"
        )
    }

    public func uploadPreviewJPEG(
        serverUrl: String,
        token: String,
        assetId: String,
        jpegData: Data,
        libraryIds: [String]
    ) async throws {
        try await uploadDerivedJPEG(
            serverUrl: serverUrl,
            token: token,
            path: "/api/sync/preview",
            assetId: assetId,
            jpegData: jpegData,
            libraryIds: libraryIds,
            timeout: URLSessionFactory.previewTimeout,
            fallbackError: "高清预览图上传失败"
        )
    }

    public func checkCleanupEligible(
        serverUrl: String,
        token: String,
        sha256s: [String],
        requireColdArchived: Bool,
        includeManual: Bool
    ) async throws -> CleanupEligibleResult {
        let cleanShas = sha256s
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        guard !cleanShas.isEmpty else {
            return CleanupEligibleResult()
        }
        let payload = CleanupEligibleRequestBody(
            sha256s: cleanShas,
            requireColdArchived: requireColdArchived,
            includeManual: includeManual
        )
        let request = try makeJSONRequest(
            method: "POST",
            serverUrl: serverUrl,
            path: "/api/sync/cleanup-eligible",
            token: token,
            body: payload,
            timeout: URLSessionFactory.ordinaryWriteTimeout
        )
        let (data, http) = try await execute(request, on: sessions.standardSession)
        try ensureSuccessStatus(http: http, data: data, fallback: "清理校验失败")
        let envelope = try decode(CleanupEligibleEnvelope.self, from: data)
        guard envelope.ok == true else {
            let msg = envelope.error?.isEmpty == false ? (envelope.error ?? "清理校验失败") : "清理校验失败（HTTP \(http.statusCode)）"
            throw APIError.serverError(message: msg)
        }

        var eligibleShas = Set<String>()
        var eligibleItems: [CleanupEligibleItem] = []
        for entry in envelope.eligible ?? [] {
            let sha = (entry.sha256 ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if sha.count == 64 {
                eligibleShas.insert(sha)
                eligibleItems.append(
                    CleanupEligibleItem(
                        sha256: sha,
                        libraryId: entry.libraryId ?? "",
                        itemId: entry.itemId ?? "",
                        tagStatus: entry.tagStatus ?? "",
                        coldStatus: entry.coldStatus ?? "",
                        mediaKind: entry.mediaKind ?? "",
                        summary: entry.summary ?? ""
                    )
                )
            }
        }

        var pendingReasons: [String: String] = [:]
        for entry in envelope.pending ?? [] {
            let sha = (entry.sha256 ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let reason = (entry.reason ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if sha.count == 64 {
                pendingReasons[sha] = reason
            }
        }

        return CleanupEligibleResult(
            eligibleShas: eligibleShas,
            eligibleItems: eligibleItems,
            pendingReasons: pendingReasons
        )
    }

    public func fetchMediaData(
        serverUrl: String,
        token: String,
        relativeOrAbsoluteUrl: String,
        timeoutSeconds: TimeInterval = URLSessionFactory.previewTimeout
    ) async throws -> Data {
        try NetworkHelpers.checkCancellation()
        let url = try NetworkHelpers.resolveMediaURL(
            serverUrl: serverUrl,
            relativeOrAbsoluteUrl: relativeOrAbsoluteUrl
        )
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = max(1, timeoutSeconds)
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedToken.isEmpty {
            request.setValue(trimmedToken, forHTTPHeaderField: "X-API-Token")
        }

        let targetSession = timeoutSeconds <= URLSessionFactory.standardRequestTimeout
            ? sessions.standardSession
            : sessions.transferSession
        let (data, http) = try await execute(request, on: targetSession)
        try ensureSuccessStatus(http: http, data: data, fallback: "拉取媒体失败")
        return data
    }

    /// Convenience thumbnail fetch using the 20s timeout profile.
    public func fetchThumbnailData(
        serverUrl: String,
        token: String,
        relativeOrAbsoluteUrl: String
    ) async throws -> Data {
        try await fetchMediaData(
            serverUrl: serverUrl,
            token: token,
            relativeOrAbsoluteUrl: relativeOrAbsoluteUrl,
            timeoutSeconds: URLSessionFactory.thumbTimeout
        )
    }

    /// Convenience preview image fetch using the 30s timeout profile.
    public func fetchPreviewData(
        serverUrl: String,
        token: String,
        relativeOrAbsoluteUrl: String
    ) async throws -> Data {
        try await fetchMediaData(
            serverUrl: serverUrl,
            token: token,
            relativeOrAbsoluteUrl: relativeOrAbsoluteUrl,
            timeoutSeconds: URLSessionFactory.previewTimeout
        )
    }

    public func downloadMediaToFile(
        serverUrl: String,
        token: String,
        relativeOrAbsoluteUrl: String,
        destinationURL: URL,
        onProgress: (@Sendable (Int64, Int64) -> Void)?
    ) async throws -> (bytesWritten: Int64, contentType: String?) {
        try NetworkHelpers.checkCancellation()
        let url = try NetworkHelpers.resolveMediaURL(
            serverUrl: serverUrl,
            relativeOrAbsoluteUrl: relativeOrAbsoluteUrl
        )

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = URLSessionFactory.originalTransferTimeout
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedToken.isEmpty {
            request.setValue(trimmedToken, forHTTPHeaderField: "X-API-Token")
        }

        let parentDir = destinationURL.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: parentDir.path) {
            do {
                try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
            } catch {
                throw APIError.fileReadFailed("无法创建下载目录：\(error.localizedDescription)")
            }
        }
        let tempFileURL = parentDir.appendingPathComponent(".\(destinationURL.lastPathComponent).\(UUID().uuidString).tmp")

        let transferConfig = sessions.transferSession.configuration
        let box = DownloadTaskBox()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(throwing: APIError.cancelled)
                    return
                }
                let delegate = StreamingDownloadDelegate(
                    tempFileURL: tempFileURL,
                    destinationURL: destinationURL,
                    onProgress: onProgress,
                    continuation: continuation
                )
                let queue = OperationQueue()
                queue.name = "com.qubaobao.download.stream"
                queue.maxConcurrentOperationCount = 1
                let taskSession = URLSession(configuration: transferConfig, delegate: delegate, delegateQueue: queue)
                let task = taskSession.dataTask(with: request)
                let shouldStart = box.register(task: task, session: taskSession, delegate: delegate)
                if shouldStart {
                    task.resume()
                }
            }
        } onCancel: {
            box.cancel()
        }
    }

    // MARK: - Internal Request / Response Helpers

    private func uploadDerivedJPEG(
        serverUrl: String,
        token: String,
        path: String,
        assetId: String,
        jpegData: Data,
        libraryIds: [String],
        timeout: TimeInterval,
        fallbackError: String
    ) async throws {
        try NetworkHelpers.checkCancellation()
        let cleanAssetId = assetId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleanAssetId.isEmpty, jpegData.count >= 64 else {
            throw APIError.httpError(statusCode: 400, message: "\(fallbackError)：无效参数或图片过小")
        }

        var queryItems: [(String, String)] = [("id", cleanAssetId)]
        let cleanLibs = libraryIds
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !cleanLibs.isEmpty {
            queryItems.append(("library_ids", cleanLibs.joined(separator: ",")))
        }

        var request = try makeRequest(
            method: "POST",
            serverUrl: serverUrl,
            path: path,
            queryItems: queryItems,
            token: token,
            timeout: timeout
        )
        request.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
        request.setValue(String(jpegData.count), forHTTPHeaderField: "Content-Length")
        request.httpBody = jpegData

        let (data, http) = try await execute(request, on: sessions.standardSession)
        try ensureOKEnvelope(http: http, data: data, fallback: fallbackError)
    }

    private func makeRequest(
        method: String,
        serverUrl: String,
        path: String,
        queryItems: [(String, String)] = [],
        token: String?,
        timeout: TimeInterval
    ) throws -> URLRequest {
        let url = try NetworkHelpers.buildURL(serverUrl: serverUrl, path: path, queryItems: queryItems)
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token {
            let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                request.setValue(trimmed, forHTTPHeaderField: "X-API-Token")
            }
        }
        return request
    }

    private func makeJSONRequest<Body: Encodable>(
        method: String,
        serverUrl: String,
        path: String,
        queryItems: [(String, String)] = [],
        token: String?,
        body: Body,
        timeout: TimeInterval
    ) throws -> URLRequest {
        var request = try makeRequest(
            method: method,
            serverUrl: serverUrl,
            path: path,
            queryItems: queryItems,
            token: token,
            timeout: timeout
        )
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = try encoder.encode(body)
        return request
    }

    private func execute(
        _ request: URLRequest,
        on session: URLSession
    ) async throws -> (Data, HTTPURLResponse) {
        try NetworkHelpers.checkCancellation()
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw NetworkHelpers.mapTransportError(error)
        }
        try NetworkHelpers.checkCancellation()
        guard let http = response as? HTTPURLResponse else {
            throw APIError.networkError("服务器响应格式异常")
        }
        return (data, http)
    }

    private func ensureSuccessStatus(
        http: HTTPURLResponse,
        data: Data,
        fallback: String
    ) throws {
        guard (200...299).contains(http.statusCode) else {
            let parsed = NetworkHelpers.parseErrorBody(
                from: data,
                fallback: "\(fallback)（HTTP \(http.statusCode)）"
            )
            throw APIError.fromHTTP(
                statusCode: http.statusCode,
                message: parsed.message,
                requirePrivateConfirm: parsed.requirePrivateConfirm
            )
        }
    }

    private func ensureOKEnvelope(
        http: HTTPURLResponse,
        data: Data,
        fallback: String
    ) throws {
        try ensureSuccessStatus(http: http, data: data, fallback: fallback)
        let envelope = try decode(OKStatusEnvelope.self, from: data)
        guard envelope.ok == true else {
            let msg = envelope.error?.isEmpty == false ? (envelope.error ?? fallback) : "\(fallback)（HTTP \(http.statusCode)）"
            throw APIError.serverError(message: msg)
        }
    }

    private func parseLibrariesEnvelope(
        data: Data,
        http: HTTPURLResponse,
        fallback: String
    ) throws -> [LibraryInfo] {
        try ensureSuccessStatus(http: http, data: data, fallback: fallback)
        let envelope = try decode(LibrariesEnvelope.self, from: data)
        guard envelope.ok == true else {
            let msg = envelope.error?.isEmpty == false ? (envelope.error ?? fallback) : "\(fallback)（HTTP \(http.statusCode)）"
            throw APIError.serverError(message: msg)
        }
        return envelope.libraries ?? []
    }

    private func parseQuickTagsEnvelope(
        data: Data,
        http: HTTPURLResponse,
        fallback: String
    ) throws -> [QuickTagItem] {
        try ensureSuccessStatus(http: http, data: data, fallback: fallback)
        let envelope = try decode(QuickTagsEnvelope.self, from: data)
        guard envelope.ok == true else {
            let msg = envelope.error?.isEmpty == false ? (envelope.error ?? fallback) : "\(fallback)（HTTP \(http.statusCode)）"
            throw APIError.serverError(message: msg)
        }
        return envelope.tags ?? []
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try decoder.decode(type, from: data)
        } catch {
            throw APIError.decodingFailed(error.localizedDescription)
        }
    }

    private func cleanTagList(_ raw: [String]) -> [String] {
        raw
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}

// MARK: - Private Request Payloads

private struct EmptyBody: Encodable {}

private struct LoginRequestBody: Encodable {
    let email: String
    let password: String
    let deviceLabel: String

    enum CodingKeys: String, CodingKey {
        case email
        case password
        case deviceLabel = "device_label"
    }
}

private struct RegisterRequestBody: Encodable {
    let email: String
    let password: String
    let inviteCode: String
    let displayName: String
    let deviceLabel: String

    enum CodingKeys: String, CodingKey {
        case email
        case password
        case inviteCode = "invite_code"
        case displayName = "display_name"
        case deviceLabel = "device_label"
    }
}

private struct BindEmailRequestBody: Encodable {
    let email: String
    let password: String
    let currentPassword: String
    let displayName: String

    enum CodingKeys: String, CodingKey {
        case email
        case password
        case currentPassword = "current_password"
        case displayName = "display_name"
    }
}

private struct CreateInviteRequestBody: Encodable {
    let note: String
    let maxUses: Int

    enum CodingKeys: String, CodingKey {
        case note
        case maxUses = "max_uses"
    }
}

private struct AITestRequestBody: Encodable {
    let provider: String
    let apiUrl: String
    let apiKey: String
    let model: String

    enum CodingKeys: String, CodingKey {
        case provider
        case apiUrl = "api_url"
        case apiKey = "api_key"
        case model
    }
}

private struct AISearchRequestBody: Encodable {
    let query: String
    let provider: String
    let profileName: String
    let apiUrl: String
    let apiKey: String
    let model: String
    let scope: String
    let folders: [String]
    let libraryId: String
    let limit: Int

    enum CodingKeys: String, CodingKey {
        case query
        case provider
        case profileName = "profile_name"
        case apiUrl = "api_url"
        case apiKey = "api_key"
        case model
        case scope
        case folders
        case libraryId = "library_id"
        case limit
    }
}

private struct ShareLibraryRequestBody: Encodable {
    let email: String
    let permission: String
}

private struct BatchItemsByItemIdBody: Encodable {
    let items: [ItemRefByItemId]
}

private struct BatchItemsByIdBody: Encodable {
    let items: [ItemRefById]
}

private struct TransferRequestBody: Encodable {
    let action: String
    let items: [ItemRefByItemId]
    let targetLibraryIds: [String]

    enum CodingKeys: String, CodingKey {
        case action
        case items
        case targetLibraryIds = "target_library_ids"
    }
}

private struct UpdateItemTagsRequestBody: Encodable {
    let userTags: [String]?
    let blockedTags: [String]?
    let summary: String?

    enum CodingKeys: String, CodingKey {
        case userTags = "user_tags"
        case blockedTags = "blocked_tags"
        case summary
    }
}

private struct BatchUpdateTagsRequestBody: Encodable {
    let items: [ItemRefById]
    let addUserTags: [String]?
    let removeUserTags: [String]?
    let addBlockedTags: [String]?
    let removeBlockedTags: [String]?

    enum CodingKeys: String, CodingKey {
        case items
        case addUserTags = "add_user_tags"
        case removeUserTags = "remove_user_tags"
        case addBlockedTags = "add_blocked_tags"
        case removeBlockedTags = "remove_blocked_tags"
    }
}

private struct AddQuickTagRequestBody: Encodable {
    let tag: String
    let groupName: String

    enum CodingKeys: String, CodingKey {
        case tag
        case groupName = "group_name"
    }
}

private struct StarItemRequestBody: Encodable {
    let libraryId: String
    let id: String
    let starred: Bool

    enum CodingKeys: String, CodingKey {
        case libraryId = "library_id"
        case id
        case starred
    }
}

private struct ResetStatsRequestBody: Encodable {
    let libraryId: String?
    let id: String?

    enum CodingKeys: String, CodingKey {
        case libraryId = "library_id"
        case id
    }
}

private struct RestoreAllTrashRequestBody: Encodable {
    let all: Bool
}

private struct CreateSharesRequestBody: Encodable {
    let items: [ItemRefByItemId]
    let variant: String
    let expiresDays: Int
    let confirmPrivate: Bool

    enum CodingKeys: String, CodingKey {
        case items
        case variant
        case expiresDays = "expires_days"
        case confirmPrivate = "confirm_private"
    }
}

private struct CheckHashesRequestBody: Encodable {
    let hashes: [String]
    let libraryIds: [String]?

    enum CodingKeys: String, CodingKey {
        case hashes
        case libraryIds = "library_ids"
    }
}

private struct CleanupEligibleRequestBody: Encodable {
    let sha256s: [String]
    let requireColdArchived: Bool
    let includeManual: Bool

    enum CodingKeys: String, CodingKey {
        case sha256s
        case requireColdArchived = "require_cold_archived"
        case includeManual = "include_manual"
    }
}

// MARK: - Private Response Envelopes

private struct OKStatusEnvelope: Decodable {
    let ok: Bool?
    let error: String?
}

private struct AuthEnvelope: Decodable {
    let ok: Bool
    let token: String?
    let user: UserProfile?
    let error: String?

    enum CodingKeys: String, CodingKey {
        case ok
        case token
        case user
        case error
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        token = try c.decodeIfPresent(String.self, forKey: .token)
        user = try c.decodeIfPresent(UserProfile.self, forKey: .user)
        error = try c.decodeIfPresent(String.self, forKey: .error)
    }
}

private struct CreateInviteEnvelope: Decodable {
    let ok: Bool
    let invite: InviteInfo?
    let error: String?

    enum CodingKeys: String, CodingKey {
        case ok
        case invite
        case error
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        invite = try c.decodeIfPresent(InviteInfo.self, forKey: .invite)
        error = try c.decodeIfPresent(String.self, forKey: .error)
    }
}

private struct FoldersEnvelope: Decodable {
    let folders: [FolderItem]?
}

private struct LibrariesEnvelope: Decodable {
    let ok: Bool?
    let libraries: [LibraryInfo]?
    let error: String?
}

private struct QuickTagsEnvelope: Decodable {
    let ok: Bool?
    let tags: [QuickTagItem]?
    let error: String?
}

private struct StarResponseEnvelope: Decodable {
    let ok: Bool?
    let starred: Bool?
    let item: PictureItem?
    let error: String?
}

private struct ResetStatsEnvelope: Decodable {
    let ok: Bool?
    let resetCount: Int?
    let error: String?

    enum CodingKeys: String, CodingKey {
        case ok
        case resetCount = "reset_count"
        case error
    }
}

private struct TrashRestoreEnvelope: Decodable {
    let ok: Bool?
    let restoredLibraryId: String?
    let restoredLibraryName: String?
    let error: String?

    enum CodingKeys: String, CodingKey {
        case ok
        case restoredLibraryId = "restored_library_id"
        case restoredLibraryName = "restored_library_name"
        case error
    }
}

private struct RestoreBatchEnvelope: Decodable {
    let ok: Bool?
    let restored: Int?
    let error: String?
}

private struct TrashDeleteEnvelope: Decodable {
    let ok: Bool?
    let freedBytes: Int64?
    let error: String?

    enum CodingKeys: String, CodingKey {
        case ok
        case freedBytes = "freed_bytes"
        case error
    }
}

private struct EmptyTrashEnvelope: Decodable {
    let ok: Bool?
    let purged: Int?
    let error: String?
}

private struct CleanupEligibleItemEnvelope: Decodable {
    let sha256: String?
    let libraryId: String?
    let itemId: String?
    let tagStatus: String?
    let coldStatus: String?
    let mediaKind: String?
    let summary: String?

    enum CodingKeys: String, CodingKey {
        case sha256
        case libraryId = "library_id"
        case itemId = "item_id"
        case tagStatus = "tag_status"
        case coldStatus = "cold_status"
        case mediaKind = "media_kind"
        case summary
    }
}

private struct CleanupPendingEnvelope: Decodable {
    let sha256: String?
    let reason: String?
}

private struct CleanupEligibleEnvelope: Decodable {
    let ok: Bool?
    let eligible: [CleanupEligibleItemEnvelope]?
    let pending: [CleanupPendingEnvelope]?
    let error: String?
}

// MARK: - Streaming File Download Delegate

private final class DownloadTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var task: URLSessionDataTask?
    private var session: URLSession?
    private var delegate: StreamingDownloadDelegate?

    /// Returns `true` if the caller should call `task.resume()`, or `false` if already cancelled.
    func register(
        task: URLSessionDataTask,
        session: URLSession,
        delegate: StreamingDownloadDelegate
    ) -> Bool {
        lock.lock()
        if cancelled {
            lock.unlock()
            delegate.cancelAndFail()
            task.cancel()
            session.invalidateAndCancel()
            return false
        }
        self.task = task
        self.session = session
        self.delegate = delegate
        lock.unlock()
        return true
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let activeTask = task
        let activeSession = session
        let activeDelegate = delegate
        lock.unlock()

        activeDelegate?.cancelAndFail()
        activeTask?.cancel()
        activeSession?.invalidateAndCancel()
    }
}

private final class StreamingDownloadDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let tempFileURL: URL
    private let destinationURL: URL
    private let onProgress: (@Sendable (Int64, Int64) -> Void)?
    private var continuation: CheckedContinuation<(bytesWritten: Int64, contentType: String?), any Error>?
    private var fileHandle: FileHandle?
    private var bytesWritten: Int64 = 0
    private var expectedBytes: Int64 = -1
    private var statusCode: Int = 0
    private var contentType: String?
    private var errorBuffer = Data()
    private var cancelled = false
    private var writeError: APIError?

    init(
        tempFileURL: URL,
        destinationURL: URL,
        onProgress: (@Sendable (Int64, Int64) -> Void)?,
        continuation: CheckedContinuation<(bytesWritten: Int64, contentType: String?), any Error>
    ) {
        self.tempFileURL = tempFileURL
        self.destinationURL = destinationURL
        self.onProgress = onProgress
        self.continuation = continuation
    }

    func cancelAndFail() {
        let pending: CheckedContinuation<(bytesWritten: Int64, contentType: String?), any Error>?
        lock.lock()
        cancelled = true
        closeHandleLocked()
        cleanupTempFileLocked()
        pending = takeContinuationLocked()
        lock.unlock()
        pending?.resume(throwing: APIError.cancelled)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            lock.lock()
            writeError = .networkError("服务器响应格式异常")
            lock.unlock()
            completionHandler(.cancel)
            return
        }

        lock.lock()
        if cancelled {
            lock.unlock()
            completionHandler(.cancel)
            return
        }
        statusCode = http.statusCode
        expectedBytes = response.expectedContentLength
        contentType = http.value(forHTTPHeaderField: "Content-Type")

        if (200...299).contains(http.statusCode) {
            if !FileManager.default.createFile(atPath: tempFileURL.path, contents: nil) {
                writeError = .fileReadFailed("无法创建临时下载文件")
                lock.unlock()
                completionHandler(.cancel)
                return
            }
            do {
                fileHandle = try FileHandle(forWritingTo: tempFileURL)
            } catch {
                cleanupTempFileLocked()
                writeError = .fileReadFailed("无法打开临时下载文件：\(error.localizedDescription)")
                lock.unlock()
                completionHandler(.cancel)
                return
            }
        }
        lock.unlock()
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        var progressSnapshot: (Int64, Int64)?
        var shouldCancel = false

        lock.lock()
        if cancelled || writeError != nil {
            shouldCancel = true
        } else if !(200...299).contains(statusCode) {
            let remaining = max(0, NetworkHelpers.maxErrorBodyBytes - errorBuffer.count)
            if remaining > 0 {
                errorBuffer.append(data.prefix(remaining))
            }
            if errorBuffer.count >= NetworkHelpers.maxErrorBodyBytes {
                shouldCancel = true
            }
        } else if let handle = fileHandle {
            do {
                try handle.write(contentsOf: data)
                bytesWritten += Int64(data.count)
                progressSnapshot = (bytesWritten, expectedBytes)
            } catch {
                writeError = .fileReadFailed("写入下载文件失败：\(error.localizedDescription)")
                shouldCancel = true
            }
        }
        lock.unlock()

        if shouldCancel {
            dataTask.cancel()
            return
        }
        if let progressSnapshot {
            onProgress?(progressSnapshot.0, progressSnapshot.1)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let outcome: Result<(bytesWritten: Int64, contentType: String?), any Error>
        let pending: CheckedContinuation<(bytesWritten: Int64, contentType: String?), any Error>?

        lock.lock()
        closeHandleLocked()

        if cancelled {
            cleanupTempFileLocked()
            outcome = .failure(APIError.cancelled)
        } else if let writeErr = writeError {
            cleanupTempFileLocked()
            outcome = .failure(writeErr)
        } else if statusCode != 0 && !(200...299).contains(statusCode) {
            cleanupTempFileLocked()
            let parsed = NetworkHelpers.parseErrorBody(
                from: errorBuffer,
                fallback: "下载媒体失败（HTTP \(statusCode)）"
            )
            outcome = .failure(APIError.fromHTTP(statusCode: statusCode, message: parsed.message))
        } else if let error {
            cleanupTempFileLocked()
            outcome = .failure(NetworkHelpers.mapTransportError(error))
        } else {
            do {
                try moveTempFileAtomicallyLocked()
                outcome = .success((bytesWritten: bytesWritten, contentType: contentType))
            } catch {
                cleanupTempFileLocked()
                outcome = .failure(APIError.fileReadFailed("保存下载文件失败：\(error.localizedDescription)"))
            }
        }
        pending = takeContinuationLocked()
        lock.unlock()

        session.finishTasksAndInvalidate()
        pending?.resume(with: outcome)
    }

    func urlSession(_ session: URLSession, didBecomeInvalidWithError error: (any Error)?) {
        let pending: CheckedContinuation<(bytesWritten: Int64, contentType: String?), any Error>?
        lock.lock()
        closeHandleLocked()
        cleanupTempFileLocked()
        pending = takeContinuationLocked()
        lock.unlock()
        if let pending {
            if let error {
                pending.resume(throwing: NetworkHelpers.mapTransportError(error))
            } else {
                pending.resume(throwing: APIError.cancelled)
            }
        }
    }

    private func closeHandleLocked() {
        if let handle = fileHandle {
            try? handle.close()
            fileHandle = nil
        }
    }

    private func cleanupTempFileLocked() {
        if FileManager.default.fileExists(atPath: tempFileURL.path) {
            try? FileManager.default.removeItem(at: tempFileURL)
        }
    }

    private func moveTempFileAtomicallyLocked() throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: destinationURL.path) {
            _ = try fm.replaceItemAt(destinationURL, withItemAt: tempFileURL)
        } else {
            try fm.moveItem(at: tempFileURL, to: destinationURL)
        }
    }

    private func takeContinuationLocked() -> CheckedContinuation<(bytesWritten: Int64, contentType: String?), any Error>? {
        let current = continuation
        continuation = nil
        return current
    }
}
