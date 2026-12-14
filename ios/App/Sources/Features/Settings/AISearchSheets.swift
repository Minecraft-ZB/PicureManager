import PictureManagerCore
import SwiftUI
import UIKit

// MARK: - 1. AISearchProfileEditorSheet

public struct AISearchProfileEditorSheet: View {
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var toastCenter: PMToastCenter

    public let profile: AISearchProfile?

    @State private var selectedProvider: AISearchProvider = .openAIAPI
    @State private var name: String = ""
    @State private var apiUrl: String = ""
    @State private var apiKey: String = ""
    @State private var model: String = ""
    @State private var showAPIKey = false

    @State private var totalProfileCount = 1
    @State private var isTesting = false
    @State private var testStatusMessage = ""
    @State private var testStatusKind: SettingsInlineStatusBanner.Kind = .info
    @State private var testTask: Task<Void, Never>?
    @State private var showDeleteConfirm = false
    @State private var didSeed = false

    public init(profile: AISearchProfile?) {
        self.profile = profile
    }

    private var isNew: Bool {
        profile == nil
    }

    private var canDelete: Bool {
        !isNew && totalProfileCount > 1
    }

    private var presetDefaultNames: Set<String> {
        Set(AISearchPreset.defaults.map(\.profileName))
    }

    public var body: some View {
        VStack(spacing: 0) {
            SettingsSheetHeader(
                title: isNew ? "✨ 新增 AI 深度搜图方案" : "✨ 编辑 AI 搜图方案",
                subtitle: "可为不同大模型接口或新加坡免费通道分别命名保存，搜图时自由切换。"
            ) {
                testTask?.cancel()
                router.dismissSheet()
            }

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    // Provider segmented control (Scheme 1 vs Scheme 2)
                    PMSegmentedControl(
                        options: AISearchProvider.allCases,
                        selection: $selectedProvider,
                        titleProvider: \.segmentTitle
                    )
                    .onChange(of: selectedProvider) { newProvider in
                        testTask?.cancel()
                        isTesting = false
                        testStatusMessage = ""
                        if newProvider == .geminiWeb && name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            name = AISearchProfile.defaultBuiltinGeminiName
                        }
                    }

                    // Common Profile Name
                    VStack(alignment: .leading, spacing: 6) {
                        SettingsFieldLabel("方案名称（用于保存和切换）")
                        PMDarkTextField(
                            "例如：DeepSeek-V3 / 通义千问 / 免费 Gemini",
                            text: $name,
                            submitLabel: .next,
                            showsClearButton: true
                        )
                    }

                    if selectedProvider == .openAIAPI {
                        customAPIFieldsSection
                    } else {
                        geminiWebInfoSection
                    }

                    if !testStatusMessage.isEmpty {
                        SettingsInlineStatusBanner(message: testStatusMessage, kind: testStatusKind)
                    }

                    // Connectivity test (30s timeout)
                    PMFilledButton(
                        isTesting ? "⏳ 正在测试连通性（30s 超时）..." : "⚡ 测试连通性",
                        backgroundColor: Color(hex: 0x1E293B),
                        foregroundColor: Color(hex: 0x7DD3FC),
                        borderColor: Color(hex: 0x475569),
                        height: 42,
                        isLoading: isTesting
                    ) {
                        runConnectivityTest()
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
                    "💾 保存方案",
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
            let profiles = await container.preferencesStore.getAISearchProfiles()
            totalProfileCount = profiles.count
        }
        .onAppear {
            if !didSeed {
                didSeed = true
                if let profile {
                    selectedProvider = profile.provider
                    name = profile.name
                    apiUrl = profile.apiUrl
                    apiKey = profile.apiKey
                    model = profile.model
                } else {
                    selectedProvider = .openAIAPI
                }
            }
        }
        .onDisappear {
            testTask?.cancel()
            testTask = nil
        }
        .alert("删除 AI 搜图方案", isPresented: $showDeleteConfirm) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                Task { await deleteProfile() }
            }
        } message: {
            Text("确定删除「\(profile?.name ?? name)」吗？")
        }
    }

    // MARK: - Scheme 1: Custom OpenAI-Compatible API Fields

    private var customAPIFieldsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 5 One-tap presets
            VStack(alignment: .leading, spacing: 6) {
                SettingsFieldLabel("一键填入常用接口（选填，只需再粘贴密钥）")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(AISearchPreset.defaults) { preset in
                            let normalizedCurrent = AppPreferencesSnapshot.normalizeServerURL(apiUrl)
                            let normalizedPreset = AppPreferencesSnapshot.normalizeServerURL(preset.apiUrl)
                            let isActive = normalizedCurrent.caseInsensitiveCompare(normalizedPreset) == .orderedSame
                            PMFilterCapsule(
                                title: preset.label,
                                isSelected: isActive,
                                activeColor: Color(hex: 0x4F46E5)
                            ) {
                                applyPreset(preset)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                SettingsFieldLabel("API 地址（OpenAI 兼容接口）")
                PMDarkTextField(
                    "如 https://api.deepseek.com/v1",
                    text: $apiUrl,
                    keyboardType: .URL,
                    submitLabel: .next,
                    showsClearButton: true
                )
            }

            VStack(alignment: .leading, spacing: 6) {
                SettingsFieldLabel("API 密钥（仅保存在本机 Keychain）", trailingButtonTitle: "📋 粘贴密钥") {
                    let clip = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if clip.isEmpty {
                        toastCenter.showWarning("剪贴板为空，请先复制你的 API 密钥")
                    } else {
                        apiKey = clip
                        toastCenter.showSuccess("✅ 已粘贴密钥（\(AISearchProfile.maskAPIKey(clip))）")
                    }
                }

                HStack(spacing: 8) {
                    PMDarkTextField(
                        "例如 sk-xxxxxxxxxxxxxxxx",
                        text: $apiKey,
                        isSecure: !showAPIKey,
                        submitLabel: .next,
                        showsClearButton: true
                    )

                    Button {
                        PMHaptics.light()
                        showAPIKey.toggle()
                    } label: {
                        Image(systemName: showAPIKey ? "eye.slash" : "eye")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(PMColor.textSecondary)
                            .frame(width: 40, height: 42)
                            .background(
                                RoundedRectangle(cornerRadius: PMRadius.input, style: .continuous)
                                    .fill(PMColor.bgInput)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: PMRadius.input, style: .continuous)
                                    .strokeBorder(PMColor.border, lineWidth: 1)
                            )
                    }
                    .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                SettingsFieldLabel("模型名称（选填，留空自动识别）")
                PMDarkTextField(
                    "如 deepseek-chat / qwen-plus / gpt-4o-mini",
                    text: $model,
                    submitLabel: .done,
                    showsClearButton: true
                )
            }
        }
    }

    // MARK: - Scheme 2: Free Singapore Gemini Web Info

    private var geminiWebInfoSection: some View {
        PMDarkCard(
            horizontalPadding: 14,
            verticalPadding: 12,
            cornerRadius: 12,
            fillColor: Color(hex: 0x0B2622),
            borderColor: Color(hex: 0x10B981)
        ) {
            VStack(alignment: .leading, spacing: 6) {
                Text("🌐 新加坡免费 Gemini Web 通道（0费用）")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(Color(hex: 0x6EE7B7))
                Text("通过新加坡服务器已登录的免费 Gemini 网页执行深度搜图，无需 API 地址与密钥；与后台识图自动排队互斥不打架。单次深搜约 15~40 秒，同样支持自定义命名保存。")
                    .font(PMFont.caption)
                    .foregroundStyle(Color(hex: 0xD1FAE5))
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Validation & Actions

    private func applyPreset(_ preset: AISearchPreset) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedName.isEmpty || presetDefaultNames.contains(trimmedName) {
            name = preset.profileName
        }
        apiUrl = preset.apiUrl
        model = preset.model
        testStatusMessage = ""
        toastCenter.showSuccess("已填入 \(preset.label)，再粘贴 API 密钥即可")
    }

    private func buildValidatedDraft(requireName: Bool) -> AISearchProfile? {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if requireName && cleanName.isEmpty {
            PMHaptics.error()
            toastCenter.showWarning("请先填写方案名称")
            return nil
        }

        let cleanUrl = apiUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanModel = model.trimmingCharacters(in: .whitespacesAndNewlines)

        if selectedProvider == .openAIAPI {
            guard cleanUrl.hasPrefix("http://") || cleanUrl.hasPrefix("https://"),
                  let parsed = URL(string: cleanUrl),
                  let host = parsed.host,
                  !host.isEmpty else {
                PMHaptics.error()
                toastCenter.showWarning("请填写以 http:// 或 https:// 开头的有效 API 地址")
                return nil
            }
            guard cleanKey.count >= 4 else {
                PMHaptics.error()
                toastCenter.showWarning("请填写有效的 API 密钥")
                return nil
            }
        }

        let fallbackName = selectedProvider == .geminiWeb
            ? AISearchProfile.defaultBuiltinGeminiName
            : "自定义 API"

        return AISearchProfile(
            id: profile?.id ?? "",
            name: cleanName.isEmpty ? fallbackName : cleanName,
            provider: selectedProvider,
            apiUrl: selectedProvider == .geminiWeb ? "" : cleanUrl,
            apiKey: selectedProvider == .geminiWeb ? "" : cleanKey,
            model: selectedProvider == .geminiWeb ? "" : cleanModel
        )
    }

    private func runConnectivityTest() {
        appState.dismissKeyboard()
        guard appState.isConfigured else {
            PMHaptics.warning()
            toastCenter.showWarning("请先配置并登录图库服务器")
            return
        }
        guard let draft = buildValidatedDraft(requireName: false) else { return }

        testTask?.cancel()
        isTesting = true
        testStatusKind = .info
        testStatusMessage = "⏳ 正在测试连通性（超时上限 30 秒）..."

        let serverUrl = appState.serverURL
        let token = appState.apiToken
        let client = container.apiClient

        testTask = Task {
            defer {
                if !Task.isCancelled {
                    isTesting = false
                }
            }
            do {
                let res = try await client.testAISearchProfile(
                    serverUrl: serverUrl,
                    token: token,
                    profile: draft
                )
                guard !Task.isCancelled else { return }
                if res.ok {
                    PMHaptics.success()
                    let fallbackMsg = "连通成功（\(res.model.isEmpty ? "自动模型" : res.model) · \(res.latencyMs)ms）"
                    let display = res.message.isEmpty ? fallbackMsg : res.message
                    testStatusKind = .success
                    testStatusMessage = "✅ \(display)"
                } else {
                    PMHaptics.error()
                    let errMsg = res.error.isEmpty ? "连通失败" : res.error
                    testStatusKind = .error
                    testStatusMessage = "❌ \(errMsg)"
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                PMHaptics.error()
                testStatusKind = .error
                testStatusMessage = "❌ 测试异常：\(String(error.localizedDescription.prefix(100)))"
            }
        }
    }

    private func saveProfile() async {
        appState.dismissKeyboard()
        guard let draft = buildValidatedDraft(requireName: true) else { return }
        testTask?.cancel()
        let saved = await container.preferencesStore.saveAISearchProfile(draft, setActive: isNew)
        appState.notifyAIProfilesChanged()
        PMHaptics.success()
        toastCenter.showSuccess("✅ 已保存方案「\(saved.name)」")
        router.dismissSheet()
    }

    private func deleteProfile() async {
        guard let profile else { return }
        testTask?.cancel()
        let ok = await container.preferencesStore.deleteAISearchProfile(id: profile.id)
        if ok {
            appState.notifyAIProfilesChanged()
            PMHaptics.success()
            toastCenter.showSuccess("已删除方案「\(profile.name)」")
            router.dismissSheet()
        } else {
            PMHaptics.warning()
            toastCenter.showWarning("至少需保留 1 套 AI 搜图方案，无法删除")
        }
    }
}

// MARK: - 2. AISearchQuickSwitchSheet

public struct AISearchQuickSwitchSheet: View {
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var toastCenter: PMToastCenter

    @State private var profiles: [AISearchProfile] = [.defaultBuiltin]
    @State private var activeProfileId: String = AISearchProfile.builtinGeminiWebId

    public init() {}

    public var body: some View {
        VStack(spacing: 0) {
            SettingsSheetHeader(
                title: "✨ 切换 AI 深度搜图方案",
                subtitle: "轻点立即切换当前默认方案，可在下方新增或编辑自定义 API 与免费通道"
            ) {
                router.dismissSheet()
            }

            ScrollView(showsIndicators: false) {
                VStack(spacing: 9) {
                    ForEach(profiles) { item in
                        let isSelected = item.id == activeProfileId
                        HStack(spacing: 10) {
                            Button {
                                PMHaptics.selection()
                                Task { await pickProfile(item) }
                            } label: {
                                HStack(spacing: 10) {
                                    ZStack {
                                        Circle()
                                            .fill(isSelected ? Color(hex: 0x6366F1) : Color.clear)
                                            .overlay(
                                                Circle()
                                                    .strokeBorder(
                                                        isSelected ? Color(hex: 0xA5B4FC) : PMColor.textTertiary,
                                                        lineWidth: 1.5
                                                    )
                                            )
                                        if isSelected {
                                            Text("✓")
                                                .font(.system(size: 11.5, weight: .bold))
                                                .foregroundStyle(.white)
                                        }
                                    }
                                    .frame(width: 22, height: 22)

                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text(item.name)
                                                .font(.system(size: 14, weight: .bold))
                                                .foregroundStyle(isSelected ? .white : PMColor.textPrimary)
                                                .lineLimit(1)
                                            PMBadge(
                                                text: item.provider.badgeLabel,
                                                foregroundColor: item.isCustomAPI ? Color(hex: 0x93C5FD) : Color(hex: 0x6EE7B7),
                                                backgroundColor: item.isCustomAPI ? Color(hex: 0x172554) : Color(hex: 0x064E3B),
                                                borderColor: item.isCustomAPI ? Color(hex: 0x3B82F6) : Color(hex: 0x10B981)
                                            )
                                        }
                                        Text(item.subtitle())
                                            .font(PMFont.caption)
                                            .foregroundStyle(isSelected ? Color(hex: 0xC7D2FE) : PMColor.textSecondary)
                                            .lineLimit(1)
                                    }

                                    Spacer(minLength: 0)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Button {
                                PMHaptics.selection()
                                router.present(.aiProfileEditor(profile: item))
                            } label: {
                                Text("编辑")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(Color(hex: 0xE0E7FF))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(
                                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                                            .fill(Color(hex: 0x252836))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                                            .strokeBorder(Color(hex: 0x3E445B), lineWidth: 1)
                                    )
                            }
                            .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))
                        }
                        .padding(.horizontal, 13)
                        .padding(.vertical, 11)
                        .background(
                            RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                                .fill(isSelected ? Color(hex: 0x1D1B3A) : PMColor.surfaceInset)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                                .strokeBorder(isSelected ? Color(hex: 0x818CF8) : PMColor.divider, lineWidth: 1)
                        )
                    }
                }
                .padding(18)
            }

            PMGroupedDivider(insetLeading: 0)

            HStack(spacing: 10) {
                PMFilledButton(
                    "关闭",
                    backgroundColor: PMColor.secondaryButtonFill,
                    foregroundColor: PMColor.textSoftWhite,
                    borderColor: PMColor.secondaryButtonBorder,
                    height: 44
                ) {
                    router.dismissSheet()
                }
                .frame(maxWidth: 100)

                PMFilledButton(
                    "＋ 新增方案",
                    backgroundColor: Color(hex: 0x4F46E5),
                    borderColor: Color(hex: 0x818CF8),
                    height: 44
                ) {
                    router.present(.aiProfileEditor(profile: nil))
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
        }
        .background(PMColor.bgModal.ignoresSafeArea())
        .task {
            await reloadProfiles()
        }
        .onChange(of: appState.aiProfileChangedToken) { _ in
            Task { await reloadProfiles() }
        }
    }

    private func reloadProfiles() async {
        let fetched = await container.preferencesStore.getAISearchProfiles()
        let activeId = await container.preferencesStore.getActiveAIProfileId()
        profiles = fetched.isEmpty ? [.defaultBuiltin] : fetched
        activeProfileId = activeId
    }

    private func pickProfile(_ item: AISearchProfile) async {
        await container.preferencesStore.setActiveAIProfileId(item.id)
        activeProfileId = item.id
        appState.notifyAIProfilesChanged()
        PMHaptics.success()
        toastCenter.showSuccess("✅ 已切换 AI 方案：\(item.name)")
        router.dismissSheet()
    }
}
