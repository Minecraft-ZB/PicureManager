import PictureManagerCore
import SwiftUI

/// Single-item tag editor sheet matching Android `GalleryTabController.showItemTagEditorDialog`:
/// - Manual tags with `×` removal
/// - Multi-separator input (`+添加` and `⭐常用` to persist in global quick tags)
/// - Quick-tag vocabulary pills (tap to toggle, long-press to confirm deletion)
/// - AI recognition tags (tap to block wrong words)
/// - Blocked wrong words (strikethrough with `↺` to restore)
/// - One-sentence summary editor (`<= 180` chars)
/// - Notifies `appState.notifyItemMutated(_:)` upon save
public struct TagEditorSheet: View {
    private static let maxSummaryLength = 180

    public let item: PictureItem

    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var toastCenter: PMToastCenter

    @State private var workingUserTags: [String]
    @State private var workingBlockedTags: [String]
    @State private var tagInput: String = ""
    @State private var summaryText: String
    @State private var quickTags: [QuickTagItem] = []
    @State private var isSaving: Bool = false
    @State private var isAddingQuickTag: Bool = false
    @State private var pendingDeleteQuickTag: QuickTagItem?

    private let rawAITags: [String]

    public init(item: PictureItem) {
        self.item = item
        self._workingUserTags = State(initialValue: item.userTags)
        self._workingBlockedTags = State(initialValue: item.blockedTags)
        self._summaryText = State(initialValue: String(item.summary.prefix(Self.maxSummaryLength)))
        self.rawAITags = ViewerUtilities.extractRawAITags(from: item, includeBlocked: true)
    }

    private var activeAITags: [String] {
        let blocked = Set(workingBlockedTags)
        return Array(rawAITags.filter { !blocked.contains($0) }.prefix(18))
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewerSheetHeader(
                title: "🏷️ 编辑标签",
                subtitle: "人工标签搜索权重最高，AI 重跑永不覆盖；轻点 AI 标签可屏蔽错词",
                onClose: { router.dismissSheet() }
            )

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    // Section 1: Manual tags + multi-separator input
                    manualTagsSection

                    // Section 2: Global quick tags (tap toggle / long-press delete)
                    quickTagsSection

                    // Section 3: AI tags (tap to block)
                    aiTagsSection

                    // Section 4: Blocked wrong tags (tap to restore)
                    if !workingBlockedTags.isEmpty {
                        blockedTagsSection
                    }

                    // Section 5: Summary (<= 180 chars)
                    summarySection
                }
                .padding(.bottom, 8)
            }

            footerButtons
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(PMColor.bgModal.ignoresSafeArea())
        .task {
            quickTags = appState.quickTags
            await loadQuickTags()
        }
        .alert(
            "删除常用标签",
            isPresented: Binding(
                get: { pendingDeleteQuickTag != nil },
                set: { shown in
                    if !shown { pendingDeleteQuickTag = nil }
                }
            ),
            presenting: pendingDeleteQuickTag
        ) { target in
            Button("取消", role: .cancel) {
                pendingDeleteQuickTag = nil
            }
            Button("删除", role: .destructive) {
                deleteQuickTag(target.tag)
            }
        } message: { target in
            Text("确定从快捷词库中删除「\(target.tag)」吗？（不会影响已贴在图片上的标签）")
        }
    }

    // MARK: - Sections

    private var manualTagsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("人工标签（点 × 移出）")
                .font(PMFont.sectionHeader)
                .foregroundStyle(Color(hex: 0x93C5FD))

            if workingUserTags.isEmpty {
                Text("暂无人工标签，输入或点下方快捷胶囊即可添加")
                    .font(PMFont.caption)
                    .foregroundStyle(PMColor.textMuted)
                    .padding(.vertical, 4)
            } else {
                ViewerFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                    ForEach(workingUserTags, id: \.self) { tag in
                        PMChipPill(
                            title: tag,
                            isSelected: true,
                            accentColor: Color(hex: 0x123055),
                            onRemove: {
                                workingUserTags.removeAll { $0 == tag }
                            }
                        )
                    }
                }
            }

            HStack(spacing: 6) {
                PMDarkTextField(
                    "输入标签（空格/逗号/分号可填多个）",
                    text: $tagInput,
                    submitLabel: .done,
                    showsClearButton: true,
                    onSubmit: addParsedInputTags
                )

                Button {
                    PMHaptics.selection()
                    addParsedInputTags()
                } label: {
                    Text("+添加")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .frame(height: 42)
                        .background(
                            RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                                .fill(PMColor.accentBlue)
                        )
                }
                .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))

                Button {
                    PMHaptics.selection()
                    addParsedInputToQuickTags()
                } label: {
                    Group {
                        if isAddingQuickTag {
                            ProgressView()
                                .tint(Color(hex: 0xFCD34D))
                                .scaleEffect(0.8)
                        } else {
                            Text("⭐常用")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(Color(hex: 0xFCD34D))
                        }
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 42)
                    .background(
                        RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                            .fill(PMColor.secondaryButtonFill)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                            .strokeBorder(PMColor.secondaryButtonBorder, lineWidth: 1)
                    )
                }
                .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))
                .disabled(isAddingQuickTag)
            }
        }
    }

    private var quickTagsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("⭐ 常用快捷标签（轻点贴标 · 长按删常用）")
                .font(PMFont.sectionHeader)
                .foregroundStyle(Color(hex: 0xFCD34D))

            if quickTags.isEmpty {
                Text("还没有常用快捷标签，输入词点「⭐常用」即可沉淀")
                    .font(PMFont.caption)
                    .foregroundStyle(PMColor.textMuted)
                    .padding(.vertical, 4)
            } else {
                ViewerFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                    ForEach(quickTags) { qt in
                        let isActive = workingUserTags.contains(qt.tag)
                        PMChipPill(
                            title: qt.tag,
                            isSelected: isActive,
                            accentColor: Color(hex: 0x164E63),
                            leadingText: isActive ? "✓" : "+",
                            onTap: {
                                toggleUserTag(qt.tag)
                            },
                            onLongPress: {
                                pendingDeleteQuickTag = qt
                            }
                        )
                    }
                }
            }
        }
    }

    private var aiTagsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("🤖 AI 识别标签（轻点屏蔽错词）")
                .font(PMFont.sectionHeader)
                .foregroundStyle(PMColor.textSecondary)

            if activeAITags.isEmpty {
                Text("暂无 AI 标签（视频仅支持人工打标）")
                    .font(PMFont.caption)
                    .foregroundStyle(PMColor.textMuted)
                    .padding(.vertical, 4)
            } else {
                ViewerFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                    ForEach(activeAITags, id: \.self) { tag in
                        PMChipPill(
                            title: tag,
                            isSelected: false,
                            accentColor: PMColor.bgElevated,
                            onTap: {
                                blockTag(tag)
                            }
                        )
                    }
                }
            }
        }
    }

    private var blockedTagsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("🚫 已屏蔽错词（轻点 ↺ 恢复）")
                .font(PMFont.sectionHeader)
                .foregroundStyle(Color(hex: 0xFCA5A5))

            ViewerFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                ForEach(workingBlockedTags, id: \.self) { tag in
                    PMChipPill(
                        title: "\(tag)  ↺",
                        isSelected: true,
                        accentColor: Color(hex: 0x5C1922),
                        isStrikethrough: true,
                        onTap: {
                            workingBlockedTags.removeAll { $0 == tag }
                        }
                    )
                }
            }
        }
    }

    private var summarySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("一句话摘要（可选修改）")
                    .font(PMFont.sectionHeader)
                    .foregroundStyle(PMColor.textSecondary)
                Spacer(minLength: 0)
                Text("\(summaryText.count)/\(Self.maxSummaryLength)")
                    .font(PMFont.caption)
                    .foregroundStyle(
                        summaryText.count >= Self.maxSummaryLength
                            ? PMColor.accentOrange
                            : PMColor.textMuted
                    )
            }

            PMDarkTextField(
                "输入便于搜索的中文描述（最多 180 字）",
                text: $summaryText,
                submitLabel: .done,
                showsClearButton: true
            )
            .onChange(of: summaryText) { newValue in
                if newValue.count > Self.maxSummaryLength {
                    summaryText = String(newValue.prefix(Self.maxSummaryLength))
                }
            }
        }
    }

    private var footerButtons: some View {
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
            .frame(maxWidth: .infinity)

            PMFilledButton(
                "保存标签",
                backgroundColor: PMColor.accentBlue,
                height: 44,
                isLoading: isSaving
            ) {
                saveTags()
            }
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: - Tag Mutations

    private func toggleUserTag(_ tag: String) {
        if workingUserTags.contains(tag) {
            workingUserTags.removeAll { $0 == tag }
        } else {
            workingUserTags.append(tag)
            workingBlockedTags.removeAll { $0 == tag }
        }
    }

    private func blockTag(_ tag: String) {
        if !workingBlockedTags.contains(tag) {
            workingBlockedTags.append(tag)
        }
    }

    private func appendParsedTags(_ parsed: [String]) {
        for tag in parsed {
            if !workingUserTags.contains(tag) {
                workingUserTags.append(tag)
            }
            workingBlockedTags.removeAll { $0 == tag }
        }
    }

    private func addParsedInputTags() {
        let parsed = ViewerUtilities.parseTagsInput(tagInput)
        guard !parsed.isEmpty else {
            toastCenter.showWarning("请输入标签词")
            return
        }
        appendParsedTags(parsed)
        tagInput = ""
    }

    private func addParsedInputToQuickTags() {
        let parsed = ViewerUtilities.parseTagsInput(tagInput)
        guard !parsed.isEmpty else {
            toastCenter.showWarning("请先在输入框填写要存为常用的词")
            return
        }
        appendParsedTags(parsed)
        tagInput = ""

        isAddingQuickTag = true
        Task {
            defer { isAddingQuickTag = false }
            let (serverUrl, token) = await container.currentCredentials()
            var latest: [QuickTagItem]?
            do {
                for tag in parsed {
                    latest = try await container.apiClient.addQuickTag(
                        serverUrl: serverUrl,
                        token: token,
                        tag: tag,
                        groupName: "常用"
                    )
                }
                if let latest {
                    quickTags = latest
                    appState.quickTags = latest
                    toastCenter.showSuccess("⭐ 已加入常用快捷词库")
                }
            } catch {
                toastCenter.showError("保存常用词失败：\(error.localizedDescription)")
            }
        }
    }

    private func loadQuickTags() async {
        let (serverUrl, token) = await container.currentCredentials()
        guard !serverUrl.isEmpty, !token.isEmpty else { return }
        if let fetched = try? await container.apiClient.listQuickTags(serverUrl: serverUrl, token: token) {
            quickTags = fetched
            appState.quickTags = fetched
        }
    }

    private func deleteQuickTag(_ tag: String) {
        Task {
            let (serverUrl, token) = await container.currentCredentials()
            do {
                let updated = try await container.apiClient.deleteQuickTag(
                    serverUrl: serverUrl,
                    token: token,
                    tag: tag
                )
                quickTags = updated
                appState.quickTags = updated
                toastCenter.showSuccess("已从快捷词库删除「\(tag)」")
            } catch {
                toastCenter.showError("删除常用词失败：\(error.localizedDescription)")
            }
        }
    }

    private func saveTags() {
        let unsubmitted = ViewerUtilities.parseTagsInput(tagInput)
        if !unsubmitted.isEmpty {
            appendParsedTags(unsubmitted)
            tagInput = ""
        }

        let trimmedSummary = String(
            summaryText.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxSummaryLength)
        )
        guard !item.libraryId.isEmpty else {
            toastCenter.showError("缺少图库信息，无法保存标签")
            return
        }

        isSaving = true
        Task {
            defer { isSaving = false }
            let (serverUrl, token) = await container.currentCredentials()
            do {
                let result = try await container.apiClient.updateItemTags(
                    serverUrl: serverUrl,
                    token: token,
                    libraryId: item.libraryId,
                    itemId: item.id,
                    userTags: workingUserTags,
                    blockedTags: workingBlockedTags,
                    summary: trimmedSummary
                )
                let updatedItem = result.item ?? item.withUpdatedTags(
                    userTags: result.userTags,
                    blockedTags: result.blockedTags,
                    parts: result.parts.isEmpty ? nil : result.parts,
                    aliases: result.aliases,
                    summary: result.summary.isEmpty ? trimmedSummary : result.summary
                )
                appState.notifyItemMutated(updatedItem)
                appState.requestGalleryReload()
                PMHaptics.success()
                toastCenter.showSuccess("✅ 标签已保存，搜索立即生效")
                router.dismissSheet()
            } catch {
                PMHaptics.error()
                toastCenter.showError("保存失败：\(error.localizedDescription)")
            }
        }
    }
}
