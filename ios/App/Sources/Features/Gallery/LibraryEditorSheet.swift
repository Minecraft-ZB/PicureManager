import PictureManagerCore
import SwiftUI

/// Equal-rights Library Creation & Settings Sheet (`SheetRoute.libraryEditor(library:)`).
/// - Create mode (`library == nil`): name + 4 independent switches + shareable + 4-preset tagging template.
/// - Edit mode (`library != nil`): live-synced toggles (`enabled`, decoupled `is_upload_target`, `auto_suggest_enabled`,
///   `ai_auto_classify` bidirectionally synced with 4-preset `TagProfile`), nested collaborator share manager entry,
///   rename, and destructive delete or leave shared library with confirmation.
public struct LibraryEditorSheet: View {
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var toastCenter: PMToastCenter

    private let initialLibrary: LibraryInfo?

    // Create-mode form state
    @State private var createName: String = ""
    @State private var createEnabled: Bool = true
    @State private var createIsUploadTarget: Bool = true
    @State private var createAutoSuggestEnabled: Bool = true
    @State private var createAIAutoClassify: Bool = true
    @State private var createTagProfile: TagProfile = .universal
    @State private var createShareable: Bool = true

    // Edit-mode local mirrored state (for smooth SwiftUI Toggle animation + error rollback)
    @State private var editEnabled: Bool = true
    @State private var editIsUploadTarget: Bool = false
    @State private var editAutoSuggestEnabled: Bool = true
    @State private var editAIAutoClassify: Bool = true
    @State private var editTagProfile: TagProfile = .universal
    @State private var editShareable: Bool = true
    @State private var lastAITagProfile: TagProfile = .universal

    // Transient UI & confirmation state
    @State private var isSubmitting: Bool = false
    @State private var showRenameOverlay: Bool = false
    @State private var renameDraft: String = ""
    @State private var showDestructiveConfirm: Bool = false

    public init(library: LibraryInfo? = nil) {
        self.initialLibrary = library
    }

    private var isCreateMode: Bool {
        initialLibrary == nil
    }

    private var liveLibrary: LibraryInfo? {
        guard let initialLibrary else { return nil }
        return appState.libraries.first(where: { $0.id == initialLibrary.id }) ?? initialLibrary
    }

    public var body: some View {
        ZStack {
            VStack(spacing: 0) {
                sheetHeader
                PMGroupedDivider(insetLeading: 0)

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 14) {
                        if appState.isStaff {
                            staffReadOnlyCard
                        } else if let library = liveLibrary {
                            editModeBody(library: library)
                        } else {
                            createModeBody
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 16)
                }

                PMGroupedDivider(insetLeading: 0)
                sheetFooter
            }
            .background(PMColor.bgModal.ignoresSafeArea())

            if showRenameOverlay, let library = liveLibrary {
                renameOverlay(for: library)
                    .zIndex(10)
            }
        }
        .onAppear {
            syncEditStateFromLiveLibrary()
        }
        .onChange(of: liveLibrary) { _ in
            syncEditStateFromLiveLibrary()
        }
        .alert(
            destructiveActionTitle,
            isPresented: $showDestructiveConfirm
        ) {
            Button("取消", role: .cancel) {}
            Button(destructiveConfirmLabel, role: .destructive) {
                if let library = liveLibrary {
                    performDeleteOrLeave(library: library)
                }
            }
        } message: {
            Text(destructiveConfirmMessage)
        }
    }

    // MARK: - Header & Footer

    private var sheetHeader: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(headerTitle)
                    .font(PMFont.modalTitleLarge)
                    .foregroundStyle(PMColor.textPrimary)
                    .lineLimit(1)
                if let subtitle = headerSubtitle {
                    Text(subtitle)
                        .font(PMFont.caption)
                        .foregroundStyle(PMColor.textSecondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            Button {
                PMHaptics.light()
                router.dismissSheet()
            } label: {
                Text("✕")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(PMColor.textSecondary)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(PMColor.bgElevated))
            }
            .buttonStyle(PMPressableButtonStyle(scaleDown: 0.90))
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    private var headerTitle: String {
        if let library = liveLibrary {
            return "⚙ \(library.name)"
        }
        return "＋ 新建独立图库"
    }

    private var headerSubtitle: String? {
        guard let library = liveLibrary else {
            return "新旧图库全平权，支持独立搜图、上传目标与打标策略"
        }
        if library.isOwner {
            return "自有图库 · \(library.itemCount) 项 · 占 \(ByteFormatters.formatBytes(library.usedBytes))"
        }
        let permText = library.permission == "write" ? "可编辑" : "只读"
        return "共享自 \(library.ownerEmail)（\(permText)）· \(library.itemCount) 项"
    }

    @ViewBuilder
    private var sheetFooter: some View {
        if isCreateMode && !appState.isStaff {
            HStack(spacing: 10) {
                PMFilledButton(
                    "取消",
                    backgroundColor: PMColor.secondaryButtonFill,
                    foregroundColor: PMColor.textSoftWhite,
                    borderColor: PMColor.secondaryButtonBorder,
                    height: 44
                ) {
                    router.dismissSheet()
                }
                PMFilledButton(
                    "立即创建",
                    backgroundColor: PMColor.accentBlue,
                    height: 44,
                    isLoading: isSubmitting,
                    isDisabled: createName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ) {
                    performCreateLibrary()
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        } else {
            PMFilledButton(
                "完成",
                backgroundColor: PMColor.secondaryButtonFill,
                foregroundColor: PMColor.textPrimary,
                borderColor: PMColor.secondaryButtonBorder,
                height: 44
            ) {
                router.dismissSheet()
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
    }

    // MARK: - Staff Read-Only Notice

    private var staffReadOnlyCard: some View {
        PMDarkCard {
            VStack(alignment: .leading, spacing: 8) {
                Text("🔒 客服只读模式")
                    .font(PMFont.rowTitle)
                    .foregroundStyle(PMColor.accentOrange)
                Text("当前账号为只读角色，仅支持浏览与搜图，暂不支持新建、修改或删除图库配置。")
                    .font(PMFont.subtitle)
                    .foregroundStyle(PMColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 6)
        }
    }

    // MARK: - Create Mode Body

    private var createModeBody: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                PMSectionHeader("图库名称")
                PMDarkTextField(
                    "输入图库名称（如：2026新款样品）",
                    text: $createName,
                    submitLabel: .done,
                    showsClearButton: true
                ) {
                    if !createName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        performCreateLibrary()
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                PMSectionHeader("图库功能开关")
                PMDarkCard(verticalPadding: 4) {
                    switchRow(
                        title: "🔍 参与搜图",
                        subtitle: "开启后极速找图、键盘与全局搜索会包含本图库",
                        tint: PMColor.accentGreen,
                        isOn: $createEnabled
                    )
                    PMGroupedDivider(insetLeading: 0)
                    switchRow(
                        title: "📤 设为本地上传目标",
                        subtitle: "接收手机相册无损同步的原图（与搜图开关严格独立）",
                        tint: PMColor.accentBlue,
                        isOn: $createIsUploadTarget
                    )
                    PMGroupedDivider(insetLeading: 0)
                    switchRow(
                        title: "💬 参与微信联想",
                        subtitle: "关闭后仅支持手动搜索，联想推荐不包含本图库",
                        tint: PMColor.accentOrange,
                        isOn: $createAutoSuggestEnabled
                    )
                    PMGroupedDivider(insetLeading: 0)
                    switchRow(
                        title: "🤖 AI 自动打标",
                        subtitle: "开启后上传的新图片将按下方模板自动 AI 识别打标",
                        tint: PMColor.accentPurple,
                        isOn: Binding(
                            get: { createAIAutoClassify },
                            set: { newValue in
                                createAIAutoClassify = newValue
                                if !newValue {
                                    if createTagProfile != .manualOnly {
                                        lastAITagProfile = createTagProfile
                                    }
                                    createTagProfile = .manualOnly
                                } else if createTagProfile == .manualOnly {
                                    createTagProfile = lastAITagProfile == .manualOnly ? .universal : lastAITagProfile
                                }
                            }
                        )
                    )
                    PMGroupedDivider(insetLeading: 0)
                    switchRow(
                        title: "🔓 允许分享给其他账号",
                        subtitle: "可按账号分享只读或编辑权限",
                        tint: PMColor.accentIndigo,
                        isOn: $createShareable
                    )
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                PMSectionHeader("🤖 图片打标模板（视频始终仅手动）")
                PMDarkCard {
                    VStack(alignment: .leading, spacing: 10) {
                        PMSegmentedControl(
                            options: TagProfile.allCases,
                            selection: Binding(
                                get: { createTagProfile },
                                set: { nextProfile in
                                    createTagProfile = nextProfile
                                    createAIAutoClassify = nextProfile.impliesAIAutoClassify
                                    if nextProfile != .manualOnly {
                                        lastAITagProfile = nextProfile
                                    }
                                }
                            )
                        ) { profile in
                            profile.label
                        }

                        Text(Self.tagProfileDescription(for: createTagProfile))
                            .font(PMFont.caption)
                            .foregroundStyle(PMColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    // MARK: - Edit Mode Body

    private func editModeBody(library: LibraryInfo) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            PMDarkCard(verticalPadding: 4) {
                switchRow(
                    title: "🔍 参与搜图",
                    subtitle: "开启后极速找图、键盘与全局搜索会包含该图库",
                    tint: PMColor.accentGreen,
                    isOn: Binding(
                        get: { editEnabled },
                        set: { nextVal in
                            editEnabled = nextVal
                            performUpdate(
                                library: library,
                                request: UpdateLibraryRequest(enabled: nextVal)
                            )
                        }
                    )
                )

                if library.canUpload {
                    PMGroupedDivider(insetLeading: 0)
                    switchRow(
                        title: "📤 设为本地上传目标",
                        subtitle: "本地相册无损同步将写入该图库（支持多选，与搜图独立）",
                        tint: PMColor.accentBlue,
                        isOn: Binding(
                            get: { editIsUploadTarget },
                            set: { nextVal in
                                editIsUploadTarget = nextVal
                                performUpdate(
                                    library: library,
                                    request: UpdateLibraryRequest(isUploadTarget: nextVal)
                                )
                            }
                        )
                    )
                }

                PMGroupedDivider(insetLeading: 0)
                switchRow(
                    title: "💬 参与微信联想",
                    subtitle: "关闭后仅支持手动搜索，联想推荐不包含本图库",
                    tint: PMColor.accentOrange,
                    isOn: Binding(
                        get: { editAutoSuggestEnabled },
                        set: { nextVal in
                            editAutoSuggestEnabled = nextVal
                            performUpdate(
                                library: library,
                                request: UpdateLibraryRequest(autoSuggestEnabled: nextVal)
                            )
                        }
                    )
                )

                if library.canEditContent {
                    PMGroupedDivider(insetLeading: 0)
                    switchRow(
                        title: "🤖 AI 自动打标",
                        subtitle: "与下方 4 档打标模板双向联动，视频始终仅手动",
                        tint: PMColor.accentPurple,
                        isOn: Binding(
                            get: { editAIAutoClassify },
                            set: { nextVal in
                                editAIAutoClassify = nextVal
                                let targetProfile: TagProfile
                                if !nextVal {
                                    if editTagProfile != .manualOnly {
                                        lastAITagProfile = editTagProfile
                                    }
                                    targetProfile = .manualOnly
                                } else {
                                    targetProfile = lastAITagProfile == .manualOnly ? .universal : lastAITagProfile
                                }
                                editTagProfile = targetProfile
                                performUpdate(
                                    library: library,
                                    request: UpdateLibraryRequest(
                                        aiAutoClassify: nextVal,
                                        tagProfile: targetProfile
                                    )
                                )
                            }
                        )
                    )

                    VStack(alignment: .leading, spacing: 8) {
                        Text("打标模板")
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundStyle(PMColor.textSecondary)

                        PMSegmentedControl(
                            options: TagProfile.allCases,
                            selection: Binding(
                                get: { editTagProfile },
                                set: { nextProfile in
                                    editTagProfile = nextProfile
                                    let nextAI = nextProfile.impliesAIAutoClassify
                                    editAIAutoClassify = nextAI
                                    if nextProfile != .manualOnly {
                                        lastAITagProfile = nextProfile
                                    }
                                    performUpdate(
                                        library: library,
                                        request: UpdateLibraryRequest(
                                            aiAutoClassify: nextAI,
                                            tagProfile: nextProfile
                                        )
                                    )
                                }
                            )
                        ) { profile in
                            profile.label
                        }

                        Text(Self.tagProfileDescription(for: editTagProfile))
                            .font(PMFont.caption)
                            .foregroundStyle(PMColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 8)
                }

                if library.isOwner {
                    PMGroupedDivider(insetLeading: 0)
                    switchRow(
                        title: "🔓 允许分享给其他账号",
                        subtitle: "关闭后会立即暂停所有已分享成员的访问",
                        tint: PMColor.accentPurple,
                        isOn: Binding(
                            get: { editShareable },
                            set: { nextVal in
                                editShareable = nextVal
                                performUpdate(
                                    library: library,
                                    request: UpdateLibraryRequest(shareable: nextVal)
                                )
                            }
                        )
                    )

                    if editShareable {
                        PMNestedSubGroup(accentColor: PMColor.accentPurple) {
                            Button {
                                PMHaptics.selection()
                                router.present(.libraryShares(library: library))
                            } label: {
                                HStack(spacing: 8) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("🔗 管理已分享账号（\(library.shares.count) 人）")
                                            .font(PMFont.childRowTitle)
                                            .foregroundStyle(PMColor.textSoftWhite)
                                        Text("添加协作者、设置只读/可编辑或随时撤销")
                                            .font(PMFont.caption)
                                            .foregroundStyle(PMColor.textSecondary)
                                    }
                                    Spacer(minLength: 4)
                                    Text("›")
                                        .font(.system(size: 18, weight: .semibold))
                                        .foregroundStyle(PMColor.textSecondary)
                                }
                                .padding(.vertical, 6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(PMPressableButtonStyle(scaleDown: 0.98))
                        }
                        .padding(.bottom, 8)
                    }
                }
            }
            .disabled(isSubmitting)
            .opacity(isSubmitting ? 0.8 : 1.0)

            // Action buttons row: Rename / Delete or Leave Shared Library
            HStack(spacing: 10) {
                if library.isOwner {
                    PMFilledButton(
                        "✏️ 重命名",
                        backgroundColor: PMColor.secondaryButtonFill,
                        foregroundColor: PMColor.textPrimary,
                        borderColor: PMColor.secondaryButtonBorder,
                        height: 42,
                        isDisabled: isSubmitting
                    ) {
                        renameDraft = library.name
                        showRenameOverlay = true
                    }
                }

                if !library.isOwner || library.deletable {
                    PMFilledButton(
                        library.isOwner ? "🗑️ 删除图库" : "退出共享",
                        backgroundColor: PMColor.accentRed,
                        height: 42,
                        isDisabled: isSubmitting
                    ) {
                        showDestructiveConfirm = true
                    }
                }
            }
        }
    }

    // MARK: - Rename Overlay

    private func renameOverlay(for library: LibraryInfo) -> some View {
        PMDarkDialogCard(onDismiss: { showRenameOverlay = false }) {
            VStack(alignment: .leading, spacing: 14) {
                Text("重命名图库")
                    .font(PMFont.modalTitle)
                    .foregroundStyle(PMColor.textPrimary)

                PMDarkTextField(
                    "输入新的图库名称",
                    text: $renameDraft,
                    submitLabel: .done,
                    showsClearButton: true
                ) {
                    commitRename(for: library)
                }

                HStack(spacing: 10) {
                    PMFilledButton(
                        "取消",
                        backgroundColor: PMColor.secondaryButtonFill,
                        foregroundColor: PMColor.textSoftWhite,
                        borderColor: PMColor.secondaryButtonBorder,
                        height: 42
                    ) {
                        showRenameOverlay = false
                    }
                    PMFilledButton(
                        "保存",
                        backgroundColor: PMColor.accentBlue,
                        height: 42,
                        isDisabled: renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ) {
                        commitRename(for: library)
                    }
                }
            }
        }
    }

    // MARK: - Reusable Switch Row

    private func switchRow(
        title: String,
        subtitle: String,
        tint: Color,
        isOn: Binding<Bool>
    ) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(PMFont.rowTitleCompact)
                    .foregroundStyle(PMColor.textPrimary)
                Text(subtitle)
                    .font(PMFont.caption)
                    .foregroundStyle(PMColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .tint(tint)
        .padding(.vertical, 8)
    }

    // MARK: - API Operations

    private func syncEditStateFromLiveLibrary() {
        guard let library = liveLibrary else { return }
        editEnabled = library.enabled
        editIsUploadTarget = library.isUploadTarget
        editAutoSuggestEnabled = library.autoSuggestEnabled
        let resolvedProfile = library.resolvedTagProfile
        editTagProfile = resolvedProfile
        editAIAutoClassify = library.aiAutoClassify && resolvedProfile != .manualOnly
        if resolvedProfile != .manualOnly {
            lastAITagProfile = resolvedProfile
        }
        editShareable = library.shareable
    }

    private func performCreateLibrary() {
        let trimmedName = createName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            toastCenter.showWarning("请输入图库名称")
            return
        }
        guard appState.isConfigured else {
            toastCenter.showWarning("请先登录账号")
            return
        }

        let request = CreateLibraryRequest(
            name: trimmedName,
            enabled: createEnabled,
            isUploadTarget: createIsUploadTarget,
            shareable: createShareable,
            aiAutoClassify: createAIAutoClassify && createTagProfile != .manualOnly,
            tagProfile: createTagProfile,
            autoSuggestEnabled: createAutoSuggestEnabled
        )
        let url = appState.serverURL
        let token = appState.apiToken
        let client = container.apiClient

        isSubmitting = true
        Task {
            defer { isSubmitting = false }
            do {
                let updated = try await client.createLibrary(
                    serverUrl: url,
                    token: token,
                    request: request
                )
                appState.notifyLibrariesMutated(updated)
                await appState.refreshAuthAndStats()
                toastCenter.showSuccess("✅ 已新建图库「\(trimmedName)」")
                router.dismissSheet()
            } catch {
                toastCenter.showError("创建失败：\(error.localizedDescription)")
            }
        }
    }

    private func performUpdate(
        library: LibraryInfo,
        request: UpdateLibraryRequest,
        successMessage: String? = nil
    ) {
        guard appState.isConfigured else { return }
        let url = appState.serverURL
        let token = appState.apiToken
        let client = container.apiClient

        isSubmitting = true
        Task {
            defer { isSubmitting = false }
            do {
                let updated = try await client.updateLibrary(
                    serverUrl: url,
                    token: token,
                    libraryId: library.id,
                    request: request
                )
                appState.notifyLibrariesMutated(updated)
                await appState.refreshAuthAndStats()
                if let successMessage, !successMessage.isEmpty {
                    toastCenter.showSuccess(successMessage)
                }
            } catch {
                syncEditStateFromLiveLibrary()
                toastCenter.showError("设置失败：\(error.localizedDescription)")
            }
        }
    }

    private func commitRename(for library: LibraryInfo) {
        let newName = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newName.isEmpty else {
            toastCenter.showWarning("图库名称不能为空")
            return
        }
        showRenameOverlay = false
        guard newName != library.name else { return }
        performUpdate(
            library: library,
            request: UpdateLibraryRequest(name: newName),
            successMessage: "✅ 已重命名为「\(newName)」"
        )
    }

    private func performDeleteOrLeave(library: LibraryInfo) {
        guard appState.isConfigured else { return }
        let url = appState.serverURL
        let token = appState.apiToken
        let client = container.apiClient
        let actionWord = library.isOwner ? "删除图库" : "退出共享"

        isSubmitting = true
        Task {
            defer { isSubmitting = false }
            do {
                let updated = try await client.deleteOrLeaveLibrary(
                    serverUrl: url,
                    token: token,
                    libraryId: library.id
                )
                appState.notifyLibrariesMutated(updated)
                await appState.refreshAuthAndStats()
                toastCenter.showSuccess("✅ 已\(actionWord)「\(library.name)」")
                router.dismissSheet()
            } catch {
                toastCenter.showError("操作失败：\(error.localizedDescription)")
            }
        }
    }

    // MARK: - Helpers

    private var destructiveActionTitle: String {
        guard let library = liveLibrary else { return "确认操作" }
        return library.isOwner ? "确认删除图库" : "确认退出共享"
    }

    private var destructiveConfirmLabel: String {
        guard let library = liveLibrary else { return "确认" }
        return library.isOwner ? "永久删除" : "确认退出"
    }

    private var destructiveConfirmMessage: String {
        guard let library = liveLibrary else { return "" }
        if library.isOwner {
            return "确定永久删除图库「\(library.name)」及其内全部 \(library.itemCount) 个文件吗？此操作无法撤销。"
        }
        return "确定退出共享图库「\(library.name)」吗？退出后将不再显示该图库。"
    }

    private static func tagProfileDescription(for profile: TagProfile) -> String {
        switch profile {
        case .carMod:
            return "豪车改装（car_mod）：重点识别品牌、车型、改装套件与配件部位。"
        case .meme:
            return "表情包梗图（meme）：重点提取情绪语气、画面文字 OCR 与热梗语义。"
        case .universal:
            return "日常通用（universal）：通用识别人物、场景、物体与拍摄主题。"
        case .manualOnly:
            return "仅手动（manual_only）：关闭云端 AI 自动打标，仅保留手动标签与文件名搜索。"
        }
    }
}
