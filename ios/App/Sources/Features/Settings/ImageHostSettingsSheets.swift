import PictureManagerCore
import SwiftUI
import UIKit

// MARK: - 1. ImageHostProfileEditorSheet (All 9 Providers + Validation + Connectivity Test)

public struct ImageHostProfileEditorSheet: View {
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var toastCenter: PMToastCenter

    public let profile: ImageHostProfile?

    @State private var selectedType: ImageHostProviderType = .selfHosted
    @State private var name: String = ""
    @State private var endpoint: String = ""
    @State private var token: String = ""
    @State private var accessKey: String = ""
    @State private var bucketOrRepo: String = ""
    @State private var regionOrBranch: String = ""
    @State private var pathPrefix: String = ""
    @State private var customDomain: String = ""
    @State private var fileField: String = ""
    @State private var urlJsonPath: String = ""
    @State private var deleteUrlJsonPath: String = ""
    @State private var headersJson: String = ""
    @State private var extraFormJson: String = ""
    @State private var pathStyle: Bool = true

    @State private var totalProfileCount = 1
    @State private var isTesting = false
    @State private var testSeq = 0
    @State private var testStatusMessage = ""
    @State private var testStatusKind: SettingsInlineStatusBanner.Kind = .info
    @State private var testTask: Task<Void, Never>?
    @State private var showDeleteConfirm = false
    @State private var didSeed = false

    public init(profile: ImageHostProfile?) {
        self.profile = profile
    }

    private var isNew: Bool {
        profile == nil
    }

    private var isBuiltInSelfHosted: Bool {
        profile?.id == ImageHostProfile.defaultSelfHostedId
    }

    private var canDelete: Bool {
        !isNew && !isBuiltInSelfHosted && totalProfileCount > 1
    }

    public var body: some View {
        VStack(spacing: 0) {
            SettingsSheetHeader(
                title: isNew ? "🌐 添加图床" : "🌐 编辑图床",
                subtitle: "支持 9 类主流图床渠道，Token / AccessKey / 请求头自动隔离保存至本机 Keychain。"
            ) {
                testTask?.cancel()
                router.dismissSheet()
            }

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    // 9-provider horizontal selector
                    providerTypeStrip

                    // Common Name field
                    VStack(alignment: .leading, spacing: 6) {
                        SettingsFieldLabel("名称")
                        PMDarkTextField(
                            selectedType.label,
                            text: $name,
                            submitLabel: .next,
                            showsClearButton: true
                        )
                    }

                    // Dynamic provider-specific form fields
                    dynamicFieldsSection

                    if !testStatusMessage.isEmpty {
                        SettingsInlineStatusBanner(message: testStatusMessage, kind: testStatusKind)
                    }

                    // Connectivity test button
                    PMFilledButton(
                        isTesting ? "⏳ 正在测试连接..." : "⚡ 测试连通性",
                        backgroundColor: Color(hex: 0x1E293B),
                        foregroundColor: Color(hex: 0x7DD3FC),
                        borderColor: Color(hex: 0x475569),
                        height: 42,
                        isLoading: isTesting
                    ) {
                        runConnectionTest()
                    }
                }
                .padding(18)
            }

            PMGroupedDivider(insetLeading: 0)

            HStack(spacing: 8) {
                PMFilledButton(
                    "取消",
                    backgroundColor: PMColor.secondaryButtonFill,
                    foregroundColor: PMColor.textSoftWhite,
                    borderColor: PMColor.secondaryButtonBorder,
                    height: 44
                ) {
                    testTask?.cancel()
                    router.dismissSheet()
                }
                .frame(maxWidth: 86)

                if canDelete {
                    PMFilledButton(
                        "删除",
                        backgroundColor: Color(hex: 0x5C1B1B),
                        foregroundColor: Color(hex: 0xFCA5A5),
                        borderColor: Color(hex: 0xF87171),
                        height: 44
                    ) {
                        showDeleteConfirm = true
                    }
                    .frame(maxWidth: 76)
                }

                PMFilledButton(
                    "💾 保存",
                    backgroundColor: Color(hex: 0x4F46E5),
                    borderColor: Color(hex: 0x818CF8),
                    height: 44
                ) {
                    Task { await saveProfile() }
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
        }
        .background(PMColor.bgModal.ignoresSafeArea())
        .task {
            let all = await container.imageHostStore.getProfiles()
            totalProfileCount = all.count
        }
        .onAppear {
            if !didSeed {
                didSeed = true
                seedFieldsFromExisting()
            }
        }
        .onDisappear {
            testTask?.cancel()
            testTask = nil
        }
        .alert("删除图床", isPresented: $showDeleteConfirm) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                Task { await deleteProfile() }
            }
        } message: {
            let label = profile?.name.isEmpty == false ? (profile?.name ?? "") : selectedType.label
            Text("确定删除「\(label)」吗？该图床在 Keychain 中保存的凭据也会一并移除。")
        }
    }

    // MARK: - 9-Provider Horizontal Chips

    private var providerTypeStrip: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                SettingsFieldLabel("图床类型（9 类渠道）")
                if isBuiltInSelfHosted {
                    PMBadge(
                        text: "内置自建锁定",
                        foregroundColor: Color(hex: 0xCBD5E1),
                        backgroundColor: Color(hex: 0x1E293B),
                        borderColor: Color(hex: 0x475569)
                    )
                }
            }

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(ImageHostProviderType.allCases) { provider in
                            PMFilterCapsule(
                                title: provider.shortLabel,
                                isSelected: selectedType == provider,
                                activeColor: Color(hex: 0x4F46E5)
                            ) {
                                guard !isBuiltInSelfHosted else {
                                    toastCenter.showWarning("内置当前服务器图床类型不可更改，如需其他图床请点击「＋ 添加」")
                                    return
                                }
                                if selectedType != provider {
                                    selectedType = provider
                                    testSeq &+= 1
                                    testTask?.cancel()
                                    isTesting = false
                                    testStatusMessage = ""
                                }
                            }
                            .id(provider)
                            .opacity(isBuiltInSelfHosted && provider != .selfHosted ? 0.45 : 1.0)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .onAppear {
                    proxy.scrollTo(selectedType, anchor: .center)
                }
            }
        }
    }

    // MARK: - Dynamic Provider Form Fields

    @ViewBuilder
    private var dynamicFieldsSection: some View {
        switch selectedType {
        case .selfHosted:
            fieldBlock("服务器地址（可选）", placeholder: "https://img.example.com", text: $endpoint, keyboardType: .URL)
            fieldBlock("API 口令（可选）", placeholder: "留空沿用当前登录口令", text: $token, withPaste: true)

        case .lskyPro:
            fieldBlock("接口地址", placeholder: "https://host/api/v1/upload", text: $endpoint, keyboardType: .URL)
            fieldBlock("Token（可选）", placeholder: "Bearer Token", text: $token, withPaste: true)
            fieldBlock("策略 ID（可选）", placeholder: "strategy_id", text: $bucketOrRepo)

        case .smms:
            fieldBlock("API Token", placeholder: "SM.MS API Token", text: $token, withPaste: true)
            fieldBlock("接口地址（可选）", placeholder: "https://smms.app/api/v2/upload", text: $endpoint, keyboardType: .URL)

        case .imgbb:
            fieldBlock("API Key", placeholder: "ImgBB API Key", text: $token, withPaste: true)

        case .imgur:
            fieldBlock("Access Token（可选）", placeholder: "Bearer Access Token", text: $token, withPaste: true)
            fieldBlock("Client-ID（可选）", placeholder: "Client-ID", text: $accessKey, withPaste: true)

        case .chevereto:
            fieldBlock("接口地址", placeholder: "https://host/api/1/upload", text: $endpoint, keyboardType: .URL)
            fieldBlock("API Key", placeholder: "Chevereto API Key", text: $token, withPaste: true)

        case .github:
            fieldBlock("仓库（owner/repo）", placeholder: "owner/repo", text: $bucketOrRepo)
            fieldBlock("分支", placeholder: "main", text: $regionOrBranch)
            fieldBlock("目录前缀（可选）", placeholder: "images", text: $pathPrefix)
            fieldBlock("PAT Token", placeholder: "GitHub PAT Token", text: $token, withPaste: true)
            fieldBlock("自定义域名（可选）", placeholder: "https://img.example.com（支持 {repo}/{branch}/{path}）", text: $customDomain, keyboardType: .URL)

        case .s3:
            fieldBlock("Endpoint", placeholder: "https://<id>.r2.cloudflarestorage.com", text: $endpoint, keyboardType: .URL)
            fieldBlock("Bucket", placeholder: "bucket-name", text: $bucketOrRepo)
            fieldBlock("Region", placeholder: "auto", text: $regionOrBranch)
            fieldBlock("Access Key", placeholder: "Access Key ID", text: $accessKey, withPaste: true)
            fieldBlock("Secret Key", placeholder: "Secret Access Key", text: $token, withPaste: true)
            fieldBlock("公开访问域名", placeholder: "https://img.example.com", text: $customDomain, keyboardType: .URL)
            fieldBlock("目录前缀（可选）", placeholder: "uploads", text: $pathPrefix)

            PMDarkCard(
                horizontalPadding: 12,
                verticalPadding: 8,
                cornerRadius: PMRadius.input,
                fillColor: PMColor.surfaceInset
            ) {
                Toggle(isOn: $pathStyle) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Path-Style 路径")
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundStyle(PMColor.textPrimary)
                        Text("Cloudflare R2 / MinIO 等兼容存储建议开启（默认开启）")
                            .font(PMFont.caption)
                            .foregroundStyle(PMColor.textSecondary)
                    }
                }
                .tint(PMColor.accentIndigo)
            }

        case .customHTTP:
            fieldBlock("上传接口 URL", placeholder: "https://img.example.com/api/v1/upload", text: $endpoint, keyboardType: .URL)
            fieldBlock("文件字段名", placeholder: "file", text: $fileField)
            fieldBlock("URL 提取路径（responseUrlPath）", placeholder: "data.url", text: $urlJsonPath)
            fieldBlock("删除链接路径（可选）", placeholder: "data.delete_url", text: $deleteUrlJsonPath)
            fieldBlock("请求头 JSON（可选，存入 Keychain）", placeholder: "{\"Authorization\":\"Bearer ...\"}", text: $headersJson, withPaste: true)
            fieldBlock("附加表单 JSON（可选）", placeholder: "{\"album\":\"default\"}", text: $extraFormJson, withPaste: true)
        }
    }

    private func fieldBlock(
        _ label: String,
        placeholder: String,
        text: Binding<String>,
        keyboardType: UIKeyboardType = .default,
        withPaste: Bool = false
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if withPaste {
                SettingsFieldLabel(label, trailingButtonTitle: "📋 粘贴") {
                    let clip = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if clip.isEmpty {
                        toastCenter.showWarning("剪贴板为空")
                    } else {
                        text.wrappedValue = clip
                        toastCenter.showSuccess("已粘贴")
                    }
                }
            } else {
                SettingsFieldLabel(label)
            }

            PMDarkTextField(
                placeholder,
                text: text,
                keyboardType: keyboardType,
                submitLabel: .next,
                showsClearButton: true
            )
        }
    }

    // MARK: - Seed & Validation (1:1 Parity with MainActivity.kt:2377-2518)

    private func seedFieldsFromExisting() {
        guard let existing = profile else {
            selectedType = .selfHosted
            pathStyle = true
            return
        }
        selectedType = existing.type
        name = existing.name
        endpoint = existing.endpoint
        token = existing.token
        accessKey = existing.accessKey
        bucketOrRepo = existing.bucketOrRepo
        regionOrBranch = (existing.type == .github || existing.type == .s3) ? existing.regionOrBranch : ""
        pathPrefix = existing.pathPrefix
        customDomain = existing.customDomain
        fileField = existing.type == .customHTTP ? existing.fileField : ""
        urlJsonPath = existing.type == .customHTTP ? existing.urlJsonPath : ""
        deleteUrlJsonPath = existing.deleteUrlJsonPath
        headersJson = existing.headersJson
        extraFormJson = existing.extraFormJson
        pathStyle = existing.pathStyle
    }

    private func isValidHTTPURL(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty else {
            return false
        }
        return true
    }

    private func isValidJSONObject(_ raw: String) -> Bool {
        guard let data = raw.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data),
              parsed is [String: Any] else {
            return false
        }
        return true
    }

    private func buildValidatedDraft() -> (profile: ImageHostProfile?, error: String?) {
        let cleanEndpoint = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanAccessKey = accessKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBucket = bucketOrRepo.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanRegion = regionOrBranch.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPrefix = pathPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanDomain = customDomain.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanFileField = fileField.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanUrlPath = urlJsonPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanDeletePath = deleteUrlJsonPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanHeaders = headersJson.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanExtraForm = extraFormJson.trimmingCharacters(in: .whitespacesAndNewlines)

        switch selectedType {
        case .selfHosted:
            if !cleanEndpoint.isEmpty && !isValidHTTPURL(cleanEndpoint) {
                return (nil, "服务器地址需以 http:// 或 https:// 开头")
            }
        case .lskyPro:
            if !isValidHTTPURL(cleanEndpoint) {
                return (nil, "请填写有效的接口地址")
            }
        case .smms:
            if cleanToken.isEmpty {
                return (nil, "请填写 API Token")
            }
            if !cleanEndpoint.isEmpty && !isValidHTTPURL(cleanEndpoint) {
                return (nil, "接口地址需以 http:// 或 https:// 开头")
            }
        case .imgbb:
            if cleanToken.isEmpty {
                return (nil, "请填写 API Key")
            }
        case .imgur:
            if cleanToken.isEmpty && cleanAccessKey.isEmpty {
                return (nil, "请填写 Access Token 或 Client-ID")
            }
        case .chevereto:
            if !isValidHTTPURL(cleanEndpoint) {
                return (nil, "请填写有效的接口地址")
            }
            if cleanToken.isEmpty {
                return (nil, "请填写 API Key")
            }
        case .github:
            let parts = cleanBucket.split(separator: "/", omittingEmptySubsequences: false)
            if parts.count != 2
                || parts[0].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || parts[1].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return (nil, "请按 owner/repo 格式填写仓库")
            }
            if cleanToken.isEmpty {
                return (nil, "请填写 PAT Token")
            }
            if !cleanDomain.isEmpty {
                let sanitized = cleanDomain
                    .replacingOccurrences(of: "{repo}", with: "x")
                    .replacingOccurrences(of: "{branch}", with: "x")
                    .replacingOccurrences(of: "{path}", with: "x")
                if !isValidHTTPURL(sanitized) {
                    return (nil, "自定义域名需以 http:// 或 https:// 开头")
                }
            }
        case .s3:
            if !isValidHTTPURL(cleanEndpoint) {
                return (nil, "请填写有效的 Endpoint")
            }
            if cleanBucket.isEmpty {
                return (nil, "请填写 Bucket")
            }
            if cleanAccessKey.isEmpty {
                return (nil, "请填写 Access Key")
            }
            if cleanToken.isEmpty {
                return (nil, "请填写 Secret Key")
            }
            if !cleanDomain.isEmpty && !isValidHTTPURL(cleanDomain) {
                return (nil, "公开访问域名需以 http:// 或 https:// 开头")
            }
        case .customHTTP:
            if !isValidHTTPURL(cleanEndpoint) {
                return (nil, "请填写有效的上传接口 URL")
            }
            if !cleanHeaders.isEmpty && !isValidJSONObject(cleanHeaders) {
                return (nil, "请求头 JSON 格式无效，需为标准 JSON 对象")
            }
            if !cleanExtraForm.isEmpty && !isValidJSONObject(cleanExtraForm) {
                return (nil, "附加表单 JSON 格式无效，需为标准 JSON 对象")
            }
        }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmedName.isEmpty ? selectedType.label : trimmedName
        let baseId = profile?.id ?? ""

        let draft: ImageHostProfile
        switch selectedType {
        case .selfHosted:
            draft = ImageHostProfile(
                id: baseId,
                name: finalName,
                type: .selfHosted,
                endpoint: cleanEndpoint,
                token: cleanToken
            )
        case .lskyPro:
            draft = ImageHostProfile(
                id: baseId,
                name: finalName,
                type: .lskyPro,
                endpoint: cleanEndpoint,
                token: cleanToken,
                bucketOrRepo: cleanBucket
            )
        case .smms:
            draft = ImageHostProfile(
                id: baseId,
                name: finalName,
                type: .smms,
                endpoint: cleanEndpoint,
                token: cleanToken
            )
        case .imgbb:
            draft = ImageHostProfile(
                id: baseId,
                name: finalName,
                type: .imgbb,
                token: cleanToken
            )
        case .imgur:
            draft = ImageHostProfile(
                id: baseId,
                name: finalName,
                type: .imgur,
                token: cleanToken,
                accessKey: cleanAccessKey
            )
        case .chevereto:
            draft = ImageHostProfile(
                id: baseId,
                name: finalName,
                type: .chevereto,
                endpoint: cleanEndpoint,
                token: cleanToken
            )
        case .github:
            draft = ImageHostProfile(
                id: baseId,
                name: finalName,
                type: .github,
                token: cleanToken,
                bucketOrRepo: cleanBucket,
                regionOrBranch: cleanRegion.isEmpty ? "main" : cleanRegion,
                pathPrefix: cleanPrefix,
                customDomain: cleanDomain
            )
        case .s3:
            draft = ImageHostProfile(
                id: baseId,
                name: finalName,
                type: .s3,
                endpoint: cleanEndpoint,
                token: cleanToken,
                accessKey: cleanAccessKey,
                bucketOrRepo: cleanBucket,
                regionOrBranch: cleanRegion.isEmpty ? "auto" : cleanRegion,
                pathPrefix: cleanPrefix,
                customDomain: cleanDomain,
                pathStyle: pathStyle
            )
        case .customHTTP:
            draft = ImageHostProfile(
                id: baseId,
                name: finalName,
                type: .customHTTP,
                endpoint: cleanEndpoint,
                fileField: cleanFileField.isEmpty ? "file" : cleanFileField,
                headersJson: cleanHeaders,
                extraFormJson: cleanExtraForm,
                urlJsonPath: cleanUrlPath.isEmpty ? "data.url" : cleanUrlPath,
                deleteUrlJsonPath: cleanDeletePath
            )
        }
        return (draft, nil)
    }

    // MARK: - Test, Save, Delete

    private func runConnectionTest() {
        appState.dismissKeyboard()
        let result = buildValidatedDraft()
        guard let draft = result.profile else {
            PMHaptics.error()
            toastCenter.showWarning(result.error ?? "请检查配置")
            return
        }

        let fallbackUrl = appState.serverURL
        let fallbackTok = appState.apiToken
        if draft.type == .selfHosted && draft.endpoint.isEmpty && fallbackUrl.isEmpty {
            PMHaptics.warning()
            toastCenter.showWarning("请先配置图库服务器或填写服务器地址")
            return
        }

        testSeq &+= 1
        let mySeq = testSeq
        testTask?.cancel()
        isTesting = true
        testStatusKind = .info
        testStatusMessage = "⏳ 正在测试连接..."

        let client = container.imageHostClient
        testTask = Task {
            let testRes = await client.testConnection(
                profile: draft,
                fallbackServerUrl: fallbackUrl,
                fallbackToken: fallbackTok
            )
            guard !Task.isCancelled, mySeq == testSeq else { return }
            isTesting = false
            let fallbackMsg = testRes.ok ? "连接成功" : "连接失败"
            let msg = testRes.message.isEmpty ? fallbackMsg : testRes.message
            if testRes.ok {
                PMHaptics.success()
                testStatusKind = .success
                testStatusMessage = "✅ \(msg)"
                toastCenter.showSuccess("✅ \(msg)")
            } else {
                PMHaptics.error()
                testStatusKind = .error
                testStatusMessage = "❌ \(msg)"
                toastCenter.showError("❌ \(msg)")
            }
        }
    }

    private func saveProfile() async {
        appState.dismissKeyboard()
        let result = buildValidatedDraft()
        guard let draft = result.profile else {
            PMHaptics.error()
            toastCenter.showWarning(result.error ?? "请检查配置")
            return
        }

        testTask?.cancel()
        let activeId = await container.imageHostStore.getActiveProfileId()
        let wasActive = (profile?.id == activeId)
        let saved = await container.imageHostStore.saveProfile(draft, setActive: isNew || wasActive)
        appState.notifyImageHostsChanged()
        PMHaptics.success()
        toastCenter.showSuccess("✅ 已保存「\(saved.name)」")
        router.dismissSheet()
    }

    private func deleteProfile() async {
        guard let profile, !isBuiltInSelfHosted else {
            toastCenter.showWarning("内置当前服务器图床不可删除")
            return
        }
        testTask?.cancel()
        _ = await container.imageHostStore.deleteProfile(id: profile.id)
        appState.notifyImageHostsChanged()
        PMHaptics.success()
        toastCenter.showSuccess("已删除图床「\(profile.name)」")
        router.dismissSheet()
    }
}

// MARK: - 2. ImageHostManageSheet (Dual-Tab External Link Manager)

public struct ImageHostManageSheet: View {
    private enum ManageTab: Int, CaseIterable, Hashable {
        case selfHosted = 0
        case external = 1

        var title: String {
            switch self {
            case .selfHosted:
                return "服务器外链"
            case .external:
                return "外部图床"
            }
        }
    }

    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var toastCenter: PMToastCenter

    @State private var selectedTab: ManageTab = .selfHosted
    @State private var didChooseInitialTab = false

    // Tab 1: Self-hosted shares state
    @State private var selfServerUrl: String = ""
    @State private var selfToken: String = ""
    @State private var serverShares: [SelfHostedShareRecord] = []
    @State private var isLoadingServer = false
    @State private var serverError: String = ""
    @State private var pendingRevokeRecord: SelfHostedShareRecord?

    // Tab 2: External host local history state (up to 500 FIFO)
    @State private var externalShares: [ExternalShareRecord] = []
    @State private var externalSearchQuery: String = ""
    @State private var hostProfilesById: [String: ImageHostProfile] = [:]

    // Delete / manual delete confirmation state
    @State private var pendingDeleteExternal: ExternalShareRecord?
    @State private var manualDeletePrompt: ManualDeletePrompt?
    @State private var remoteDeleteFallbackPrompt: RemoteDeleteFallbackPrompt?
    @State private var isDeletingExternal = false

    private struct ManualDeletePrompt: Identifiable {
        let id: String
        let record: ExternalShareRecord
        let deleteUrl: String
        let message: String
    }

    private struct RemoteDeleteFallbackPrompt: Identifiable {
        let id: String
        let record: ExternalShareRecord
        let reason: String
    }

    public init() {}

    private var filteredExternalShares: [ExternalShareRecord] {
        let q = externalSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return externalShares }
        return externalShares.filter { rec in
            rec.title.lowercased().contains(q)
                || rec.profileName.lowercased().contains(q)
                || rec.providerType.lowercased().contains(q)
                || rec.url.lowercased().contains(q)
        }
    }

    private var activeCount: Int {
        selectedTab == .selfHosted ? serverShares.count : externalShares.count
    }

    public var body: some View {
        VStack(spacing: 0) {
            SettingsSheetHeader(
                title: "🔗 图床外链管理（\(activeCount)）",
                subtitle: selectedTab == .selfHosted
                    ? "查看生效中的自建服务器公开外链，支持 2×2 多格式复制与一键撤销"
                    : "本地保存最近 500 条外部图床外链历史，支持关键词搜索、2×2 复制与删图"
            ) {
                router.dismissSheet()
            }

            VStack(spacing: 10) {
                PMSegmentedControl(
                    options: ManageTab.allCases,
                    selection: $selectedTab,
                    titleProvider: \.title
                )
                .onChange(of: selectedTab) { newTab in
                    Task {
                        if newTab == .selfHosted {
                            await loadServerShares()
                        } else {
                            await loadExternalShares()
                        }
                    }
                }

                if selectedTab == .external {
                    PMDarkTextField(
                        "🔍 搜索标题、图床名称或外链 URL...",
                        text: $externalSearchQuery,
                        submitLabel: .search,
                        showsClearButton: true
                    )
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 8)

            // Main scrollable list
            if selectedTab == .selfHosted {
                selfHostedTabContent
            } else {
                externalTabContent
            }

            PMGroupedDivider(insetLeading: 0)

            HStack(spacing: 10) {
                PMFilledButton(
                    "🔄 刷新",
                    backgroundColor: PMColor.secondaryButtonFill,
                    foregroundColor: PMColor.textSoftWhite,
                    borderColor: PMColor.secondaryButtonBorder,
                    height: 42
                ) {
                    Task {
                        if selectedTab == .selfHosted {
                            await loadServerShares()
                        } else {
                            await loadExternalShares()
                        }
                    }
                }
                .frame(maxWidth: 110)

                PMFilledButton(
                    "关闭",
                    backgroundColor: PMColor.accentBlue,
                    height: 42
                ) {
                    router.dismissSheet()
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
        .background(PMColor.bgModal.ignoresSafeArea())
        .overlay {
            if let prompt = manualDeletePrompt {
                manualDeleteOverlay(prompt)
            }
        }
        .task {
            await bootstrapManageSheet()
        }
        .alert(
            "撤销此图床外链",
            isPresented: Binding(
                get: { pendingRevokeRecord != nil },
                set: { if !$0 { pendingRevokeRecord = nil } }
            )
        ) {
            Button("取消", role: .cancel) {
                pendingRevokeRecord = nil
            }
            Button("确认撤销", role: .destructive) {
                if let target = pendingRevokeRecord {
                    pendingRevokeRecord = nil
                    Task { await revokeServerShare(target) }
                }
            }
        } message: {
            Text("撤销后该公开外链将立即失效停止访问，云端原图不受影响。")
        }
        .alert(
            "删除外链记录",
            isPresented: Binding(
                get: { pendingDeleteExternal != nil },
                set: { if !$0 { pendingDeleteExternal = nil } }
            )
        ) {
            Button("取消", role: .cancel) {
                pendingDeleteExternal = nil
            }
            Button("确认删除", role: .destructive) {
                if let target = pendingDeleteExternal {
                    pendingDeleteExternal = nil
                    Task { await executeExternalDelete(target) }
                }
            }
        } message: {
            if let target = pendingDeleteExternal {
                let supportsRemote = externalSupportsRemoteDelete(target)
                Text(
                    supportsRemote
                        ? "将尝试调用外部图床接口删除远端图片，并移出本地外链历史。确认继续？"
                        : "该图床不支持远端接口删图，将仅移出本地外链历史记录。确认继续？"
                )
            } else {
                Text("确认删除该外链记录？")
            }
        }
        .alert(
            "远端删图失败",
            isPresented: Binding(
                get: { remoteDeleteFallbackPrompt != nil },
                set: { if !$0 { remoteDeleteFallbackPrompt = nil } }
            )
        ) {
            Button("取消", role: .cancel) {
                remoteDeleteFallbackPrompt = nil
            }
            Button("仅移出本地记录", role: .destructive) {
                if let prompt = remoteDeleteFallbackPrompt {
                    remoteDeleteFallbackPrompt = nil
                    Task {
                        await container.imageHostStore.removeExternalShare(id: prompt.record.id)
                        await loadExternalShares()
                        toastCenter.showSuccess("✅ 已移出本地外链历史")
                    }
                }
            }
        } message: {
            Text("远端删除失败：\(remoteDeleteFallbackPrompt?.reason ?? "网络异常")。\n\n是否仅将该条目移出本地历史记录？")
        }
    }

    // MARK: - Tab 1: Self-Hosted Server Shares

    private var selfHostedTabContent: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 10) {
                if selfServerUrl.isEmpty || selfToken.isEmpty {
                    emptyStateView(
                        icon: "link.badge.plus",
                        title: "未登录图库服务器",
                        subtitle: "请先在「设置 → 账号与云端连接」配置并登录图库服务器。"
                    )
                } else if isLoadingServer && serverShares.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView()
                            .tint(PMColor.accentBlue)
                        Text("正在加载服务器外链...")
                            .font(PMFont.subtitle)
                            .foregroundStyle(PMColor.textSecondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 60)
                } else if !serverError.isEmpty && serverShares.isEmpty {
                    VStack(spacing: 12) {
                        Text("加载失败：\(serverError)")
                            .font(PMFont.subtitle)
                            .foregroundStyle(PMColor.accentOrange)
                            .multilineTextAlignment(.center)
                        PMFilledButton("重试加载", backgroundColor: PMColor.accentBlue, height: 38) {
                            Task { await loadServerShares() }
                        }
                        .frame(maxWidth: 160)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 48)
                } else if serverShares.isEmpty {
                    emptyStateView(
                        icon: "sparkles",
                        title: "✨ 暂无生效中的服务器外链",
                        subtitle: "在图库或全屏查看器点击「🔗 图床外链」即可一键生成公开分享链接。"
                    )
                } else {
                    ForEach(serverShares) { share in
                        selfHostedShareCard(share)
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
        }
    }

    private func selfHostedShareCard(_ share: SelfHostedShareRecord) -> some View {
        PMDarkCard(
            horizontalPadding: 12,
            verticalPadding: 11,
            cornerRadius: PMRadius.album,
            fillColor: PMColor.bgCard,
            borderColor: PMColor.divider
        ) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .center, spacing: 10) {
                    PMAsyncImageView(
                        url: share.thumbUrl,
                        cacheKey: "t_\(share.itemId.isEmpty ? share.code : share.itemId)",
                        tier: .thumbnail(maxPixelSize: 256)
                    )
                    .frame(width: 52, height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(PMColor.divider, lineWidth: 1)
                    )

                    VStack(alignment: .leading, spacing: 3) {
                        Text(share.title.isEmpty ? share.itemId : share.title)
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundStyle(PMColor.textPrimary)
                            .lineLimit(1)

                        let qualityTag = share.variant == "original" ? "无损原图" : "高清图"
                        let expiryTag = formatShareExpiry(share.expiresAt)
                        let privTag = share.isPrivate ? " · 🔒私密" : ""
                        Text("\(qualityTag) · 访问 \(share.hitCount) 次 · \(expiryTag)\(privTag)")
                            .font(PMFont.caption)
                            .foregroundStyle(PMColor.textSecondary)
                            .lineLimit(1)

                        Text(share.url)
                            .font(.system(size: 11))
                            .foregroundStyle(Color(hex: 0x93C5FD))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
                }

                // 2x2 Copy Grid (Direct URL / Markdown / HTML / BBCode)
                let md = share.markdown.isEmpty
                    ? ShareLinkFormat.format(url: share.url, title: share.title, as: .markdown)
                    : share.markdown
                let html = share.html.isEmpty
                    ? ShareLinkFormat.format(url: share.url, title: share.title, as: .html)
                    : share.html
                let bbcode = share.bbcode.isEmpty
                    ? ShareLinkFormat.format(url: share.url, title: share.title, as: .bbcode)
                    : share.bbcode

                copyGrid2x2(
                    directLabel: "📋 全球直链",
                    directValue: share.url,
                    markdownValue: md,
                    htmlValue: html,
                    bbcodeValue: bbcode
                )

                // Secondary action row: CN direct URL (if different) + Revoke
                HStack(spacing: 6) {
                    if !share.cnUrl.isEmpty && share.cnUrl != share.url {
                        miniChipButton(
                            "⚡ 复制广州直连",
                            bg: Color(hex: 0x132A24),
                            fg: Color(hex: 0x6EE7B7)
                        ) {
                            copyToPasteboard(label: "广州直连链接", value: share.cnUrl)
                        }
                    }

                    miniChipButton(
                        "🗑️ 撤销外链",
                        bg: Color(hex: 0x32161B),
                        fg: Color(hex: 0xFCA5A5)
                    ) {
                        pendingRevokeRecord = share
                    }
                }
            }
        }
    }

    // MARK: - Tab 2: External Image Host Local History (500 FIFO)

    private var externalTabContent: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 10) {
                if externalShares.isEmpty {
                    emptyStateView(
                        icon: "externaldrive.badge.icloud",
                        title: "✨ 暂无外部图床外链历史",
                        subtitle: "上传至外部图床的外链会自动按时间倒序保留最近 500 条记录。"
                    )
                } else if filteredExternalShares.isEmpty {
                    emptyStateView(
                        icon: "magnifyingglass",
                        title: "未找到匹配的外链记录",
                        subtitle: "尝试更换关键词或清空搜索框查看全部 \(externalShares.count) 条记录。"
                    )
                } else {
                    HStack {
                        Text(
                            externalSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? "共 \(externalShares.count) 条外部图床外链记录（最多保留 500 条）"
                                : "匹配 \(filteredExternalShares.count) / 共 \(externalShares.count) 条"
                        )
                        .font(PMFont.caption)
                        .foregroundStyle(PMColor.textSecondary)
                        Spacer(minLength: 0)
                    }

                    ForEach(filteredExternalShares) { rec in
                        externalShareCard(rec)
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
        }
    }

    private func externalShareCard(_ rec: ExternalShareRecord) -> some View {
        PMDarkCard(
            horizontalPadding: 12,
            verticalPadding: 11,
            cornerRadius: PMRadius.album,
            fillColor: PMColor.bgCard,
            borderColor: PMColor.divider
        ) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .center, spacing: 10) {
                    if !rec.thumbUrl.isEmpty {
                        PMAsyncImageView(
                            url: rec.thumbUrl,
                            cacheKey: "t_\(rec.itemId.isEmpty ? rec.id : rec.itemId)",
                            tier: .thumbnail(maxPixelSize: 256)
                        )
                        .frame(width: 52, height: 52)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(PMColor.divider, lineWidth: 1)
                        )
                    } else {
                        ZStack {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(PMColor.surfaceInset)
                            Image(systemName: "photo.on.rectangle")
                                .font(.system(size: 18, weight: .medium))
                                .foregroundStyle(PMColor.textMuted)
                        }
                        .frame(width: 52, height: 52)
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(PMColor.divider, lineWidth: 1)
                        )
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            let titleText = !rec.title.isEmpty
                                ? rec.title
                                : (!rec.itemId.isEmpty ? rec.itemId : rec.url)
                            Text(titleText)
                                .font(.system(size: 13.5, weight: .bold))
                                .foregroundStyle(PMColor.textPrimary)
                                .lineLimit(1)

                            Spacer(minLength: 0)

                            let providerBadge = rec.profileName.isEmpty
                                ? ImageHostProviderType.fromId(rec.providerType).shortLabel
                                : rec.profileName
                            PMBadge(
                                text: providerBadge,
                                foregroundColor: Color(hex: 0xC7D2FE),
                                backgroundColor: Color(hex: 0x1E1B3A),
                                borderColor: Color(hex: 0x4F46E5)
                            )
                        }

                        let privTag = rec.isPrivate ? " · 🔒私密" : ""
                        Text("\(formatShareCreatedAt(rec.createdAt))\(privTag)")
                            .font(PMFont.caption)
                            .foregroundStyle(PMColor.textSecondary)
                            .lineLimit(1)

                        Text(rec.url)
                            .font(.system(size: 11))
                            .foregroundStyle(Color(hex: 0x93C5FD))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                // 2x2 Copy Grid (Direct URL / Markdown / HTML / BBCode)
                let md = rec.markdown.isEmpty
                    ? ShareLinkFormat.format(url: rec.url, title: rec.title, as: .markdown)
                    : rec.markdown
                let html = rec.html.isEmpty
                    ? ShareLinkFormat.format(url: rec.url, title: rec.title, as: .html)
                    : rec.html
                let bbcode = rec.bbcode.isEmpty
                    ? ShareLinkFormat.format(url: rec.url, title: rec.title, as: .bbcode)
                    : rec.bbcode

                copyGrid2x2(
                    directLabel: "📋 直链",
                    directValue: rec.url,
                    markdownValue: md,
                    htmlValue: html,
                    bbcodeValue: bbcode
                )

                miniChipButton(
                    isDeletingExternal ? "⏳ 正在删除..." : "🗑️ 删除外链 / 移出记录",
                    bg: Color(hex: 0x32161B),
                    fg: Color(hex: 0xFCA5A5)
                ) {
                    handleExternalDeleteTap(rec)
                }
                .disabled(isDeletingExternal)
            }
        }
    }

    // MARK: - Manual Delete Dialog Overlay (ImgBB / Chevereto)

    private func manualDeleteOverlay(_ prompt: ManualDeletePrompt) -> some View {
        PMDarkDialogCard(
            widthRatio: 0.90,
            dismissOnBackdropTap: true,
            onDismiss: { manualDeletePrompt = nil }
        ) {
            VStack(alignment: .leading, spacing: 12) {
                Text("移出外部图床记录")
                    .font(PMFont.modalTitle)
                    .foregroundStyle(PMColor.textPrimary)

                Text(prompt.message)
                    .font(PMFont.body)
                    .foregroundStyle(PMColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                if !prompt.deleteUrl.isEmpty {
                    Text(prompt.deleteUrl)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color(hex: 0x93C5FD))
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(PMColor.surfaceInset)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(PMColor.divider, lineWidth: 1)
                        )

                    HStack(spacing: 8) {
                        PMFilledButton(
                            "📋 复制删除页链接",
                            backgroundColor: Color(hex: 0x1E293B),
                            foregroundColor: Color(hex: 0x93C5FD),
                            borderColor: Color(hex: 0x475569),
                            height: 40
                        ) {
                            copyToPasteboard(label: "手动删除页链接", value: prompt.deleteUrl)
                        }

                        if let url = URL(string: prompt.deleteUrl),
                           url.scheme == "https" || url.scheme == "http" {
                            PMFilledButton(
                                "🌐 浏览器打开",
                                backgroundColor: Color(hex: 0x172554),
                                foregroundColor: Color(hex: 0xBFDBFE),
                                borderColor: Color(hex: 0x3B82F6),
                                height: 40
                            ) {
                                UIApplication.shared.open(url)
                            }
                            .frame(maxWidth: 126)
                        }
                    }
                }

                HStack(spacing: 10) {
                    PMFilledButton(
                        "取消",
                        backgroundColor: PMColor.secondaryButtonFill,
                        foregroundColor: PMColor.textSoftWhite,
                        borderColor: PMColor.secondaryButtonBorder,
                        height: 42
                    ) {
                        manualDeletePrompt = nil
                    }

                    PMFilledButton(
                        "移出本地历史",
                        backgroundColor: PMColor.accentRed,
                        height: 42
                    ) {
                        let targetId = prompt.record.id
                        manualDeletePrompt = nil
                        Task {
                            await container.imageHostStore.removeExternalShare(id: targetId)
                            await loadExternalShares()
                            PMHaptics.success()
                            toastCenter.showSuccess("✅ 已移出本地记录")
                        }
                    }
                }
            }
        }
    }

    // MARK: - Reusable Subviews

    private func copyGrid2x2(
        directLabel: String,
        directValue: String,
        markdownValue: String,
        htmlValue: String,
        bbcodeValue: String
    ) -> some View {
        let cols = [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)]
        return LazyVGrid(columns: cols, spacing: 6) {
            miniChipButton(directLabel, bg: Color(hex: 0x142640), fg: Color(hex: 0x93C5FD)) {
                copyToPasteboard(label: "图片直链", value: directValue)
            }
            miniChipButton("📝 Markdown", bg: Color(hex: 0x201D40), fg: Color(hex: 0xC7D2FE)) {
                copyToPasteboard(label: "Markdown 外链", value: markdownValue)
            }
            miniChipButton("🌐 HTML", bg: Color(hex: 0x1E293B), fg: Color(hex: 0xCBD5E1)) {
                copyToPasteboard(label: "HTML 图片标签", value: htmlValue)
            }
            miniChipButton("🏷️ BBCode", bg: Color(hex: 0x241B35), fg: Color(hex: 0xDDD6FE)) {
                copyToPasteboard(label: "BBCode 外链", value: bbcodeValue)
            }
        }
    }

    private func miniChipButton(_ title: String, bg: Color, fg: Color, action: @escaping () -> Void) -> some View {
        Button {
            PMHaptics.selection()
            action()
        } label: {
            Text(title)
                .font(.system(size: 11.5, weight: .bold))
                .foregroundStyle(fg)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 8)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(bg)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(PMColor.divider, lineWidth: 1)
                )
        }
        .buttonStyle(PMPressableButtonStyle(scaleDown: 0.95))
    }

    private func emptyStateView(icon: String, title: String, subtitle: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(PMColor.textMuted)
            Text(title)
                .font(PMFont.rowTitle)
                .foregroundStyle(PMColor.textSoftWhite)
            Text(subtitle)
                .font(PMFont.caption)
                .foregroundStyle(PMColor.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 20)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 56)
    }

    // MARK: - Data & Delete Actions

    private func bootstrapManageSheet() async {
        let profiles = await container.imageHostStore.getProfiles()
        var map: [String: ImageHostProfile] = [:]
        for p in profiles {
            map[p.id] = p
        }
        hostProfilesById = map

        let activeProfile = await container.imageHostStore.getActiveProfile()
        let selfProfile = (activeProfile?.type == .selfHosted ? activeProfile : nil)
            ?? profiles.first { $0.type == .selfHosted }

        let resolvedUrl = AppPreferencesSnapshot.normalizeServerURL(
            selfProfile?.endpoint.isEmpty == false ? (selfProfile?.endpoint ?? "") : appState.serverURL
        )
        let resolvedToken = (selfProfile?.token.isEmpty == false ? (selfProfile?.token ?? "") : appState.apiToken)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        selfServerUrl = resolvedUrl
        selfToken = resolvedToken

        let ext = await container.imageHostStore.getExternalShares(limit: ImageHostStore.maxExternalShares)
        externalShares = ext

        if !didChooseInitialTab {
            didChooseInitialTab = true
            let preferExternal = (activeProfile != nil && activeProfile?.type != .selfHosted)
                || (!ext.isEmpty && (resolvedUrl.isEmpty || resolvedToken.isEmpty))
            selectedTab = preferExternal ? .external : .selfHosted
        }

        if selectedTab == .selfHosted {
            await loadServerShares()
        }
    }

    private func loadServerShares() async {
        guard !selfServerUrl.isEmpty, !selfToken.isEmpty else {
            serverShares = []
            return
        }
        isLoadingServer = true
        serverError = ""
        defer { isLoadingServer = false }

        do {
            let res = try await container.apiClient.listPublicShares(
                serverUrl: selfServerUrl,
                token: selfToken,
                limit: 200
            )
            serverShares = res.shares
        } catch {
            serverError = error.localizedDescription
        }
    }

    private func loadExternalShares() async {
        let profiles = await container.imageHostStore.getProfiles()
        var map: [String: ImageHostProfile] = [:]
        for p in profiles {
            map[p.id] = p
        }
        hostProfilesById = map
        externalShares = await container.imageHostStore.getExternalShares(limit: ImageHostStore.maxExternalShares)
    }

    private func revokeServerShare(_ record: SelfHostedShareRecord) async {
        do {
            try await container.apiClient.revokePublicShare(
                serverUrl: selfServerUrl,
                token: selfToken,
                shareCode: record.code
            )
            PMHaptics.success()
            toastCenter.showSuccess("✅ 已撤销外链")
            await loadServerShares()
        } catch {
            PMHaptics.error()
            toastCenter.showError("撤销失败：\(error.localizedDescription)")
        }
    }

    private func resolveProviderType(for rec: ExternalShareRecord) -> ImageHostProviderType {
        hostProfilesById[rec.profileId]?.type ?? ImageHostProviderType.fromId(rec.providerType)
    }

    private func externalSupportsRemoteDelete(_ rec: ExternalShareRecord) -> Bool {
        let provider = resolveProviderType(for: rec)
        let isManual = (provider == .imgbb || provider == .chevereto)
        return !isManual && (!rec.deleteUrl.isEmpty || !rec.deleteToken.isEmpty)
    }

    private func handleExternalDeleteTap(_ rec: ExternalShareRecord) {
        let provider = resolveProviderType(for: rec)
        let isManualWebDelete = (provider == .imgbb || provider == .chevereto)

        if isManualWebDelete && !rec.deleteUrl.isEmpty {
            manualDeletePrompt = ManualDeletePrompt(
                id: rec.id,
                record: rec,
                deleteUrl: rec.deleteUrl,
                message: "\(provider.label) 不支持接口直接删图。你可以复制或打开下方手动删除页链接进行远端删除，然后点击「移出本地历史」。"
            )
            return
        }

        pendingDeleteExternal = rec
    }

    private func executeExternalDelete(_ rec: ExternalShareRecord) async {
        let supportsRemote = externalSupportsRemoteDelete(rec)
        if !supportsRemote {
            await container.imageHostStore.removeExternalShare(id: rec.id)
            await loadExternalShares()
            PMHaptics.success()
            toastCenter.showSuccess("✅ 已移出本地记录")
            return
        }

        isDeletingExternal = true
        defer { isDeletingExternal = false }

        let profile = hostProfilesById[rec.profileId]
        let deleteRes = await container.imageHostClient.deleteRemote(profile: profile, record: rec)

        if deleteRes.ok {
            await container.imageHostStore.removeExternalShare(id: rec.id)
            await loadExternalShares()
            PMHaptics.success()
            toastCenter.showSuccess("✅ 已从外部图床删除并移出本地记录")
        } else if deleteRes.requiresManualDelete && !deleteRes.manualDeleteUrl.isEmpty {
            manualDeletePrompt = ManualDeletePrompt(
                id: rec.id,
                record: rec,
                deleteUrl: deleteRes.manualDeleteUrl,
                message: "\(deleteRes.message)\n可复制下方手动删除页链接，并移出本地历史。"
            )
        } else {
            PMHaptics.warning()
            remoteDeleteFallbackPrompt = RemoteDeleteFallbackPrompt(
                id: rec.id,
                record: rec,
                reason: deleteRes.message.isEmpty ? "网络或权限异常" : deleteRes.message
            )
        }
    }

    private func copyToPasteboard(label: String, value: String) {
        UIPasteboard.general.string = value
        PMHaptics.success()
        toastCenter.showSuccess("✅ 已复制\(label)")
    }

    private func formatShareExpiry(_ expiresAtMs: Int64) -> String {
        guard expiresAtMs > 0 else { return "永久有效" }
        let date = Date(timeIntervalSince1970: TimeInterval(expiresAtMs) / 1000.0)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd"
        return "至 \(formatter.string(from: date))"
    }

    private func formatShareCreatedAt(_ createdAtMs: Int64) -> String {
        guard createdAtMs > 0 else { return "刚刚" }
        let date = Date(timeIntervalSince1970: TimeInterval(createdAtMs) / 1000.0)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter.string(from: date)
    }
}
