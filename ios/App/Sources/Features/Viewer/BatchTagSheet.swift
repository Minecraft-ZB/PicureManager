import PictureManagerCore
import SwiftUI

/// Batch tagging sheet for multi-selected gallery items:
/// - Batch add manual tags (free-form multi-separator input + quick-tag multi-select pills)
/// - Batch remove manual tags (free-form multi-separator input)
/// - Batch block wrong AI tags (free-form multi-separator input)
/// - Strictly serializes target items via `ItemRefById` (`POST /api/items/batch-tags`).
public struct BatchTagSheet: View {
    public let items: [PictureItem]

    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var toastCenter: PMToastCenter

    @State private var addTagsInput: String = ""
    @State private var removeTagsInput: String = ""
    @State private var blockTagsInput: String = ""
    @State private var selectedQuickTags: Set<String> = []
    @State private var quickTags: [QuickTagItem] = []
    @State private var isSubmitting: Bool = false

    public init(items: [PictureItem]) {
        self.items = items
    }

    private var validRefs: [ItemRefById] {
        items
            .filter { !$0.libraryId.isEmpty && !$0.id.isEmpty }
            .map { ItemRefById(item: $0) }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ViewerSheetHeader(
                title: "🏷️ 批量打标（已选 \(validRefs.count) 项）",
                subtitle: "批量添加的人工标签权重最高，AI 重跑不会覆盖；支持同时移除旧标签与屏蔽 AI 错词",
                onClose: { router.dismissSheet() }
            )

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    // Add manual tags
                    VStack(alignment: .leading, spacing: 6) {
                        Text("批量新增人工标签")
                            .font(PMFont.sectionHeader)
                            .foregroundStyle(Color(hex: 0x93C5FD))

                        PMDarkTextField(
                            "空格/逗号分隔（如：新款 客户案例 实拍）",
                            text: $addTagsInput,
                            submitLabel: .done,
                            showsClearButton: true
                        )
                    }

                    // Quick tags multi-select
                    VStack(alignment: .leading, spacing: 8) {
                        Text("⭐ 点选常用快捷标签（可多选累加）")
                            .font(PMFont.sectionHeader)
                            .foregroundStyle(Color(hex: 0xFCD34D))

                        if quickTags.isEmpty {
                            Text("暂无常用快捷标签（可在单图标签页点「⭐常用」沉淀）")
                                .font(PMFont.caption)
                                .foregroundStyle(PMColor.textMuted)
                                .padding(.vertical, 4)
                        } else {
                            ViewerFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                                ForEach(quickTags) { qt in
                                    let isPicked = selectedQuickTags.contains(qt.tag)
                                    PMChipPill(
                                        title: qt.tag,
                                        isSelected: isPicked,
                                        accentColor: Color(hex: 0x164E63),
                                        leadingText: isPicked ? "✓" : "+",
                                        onTap: {
                                            if isPicked {
                                                selectedQuickTags.remove(qt.tag)
                                            } else {
                                                selectedQuickTags.insert(qt.tag)
                                            }
                                        }
                                    )
                                }
                            }
                        }
                    }

                    // Remove manual tags
                    VStack(alignment: .leading, spacing: 6) {
                        Text("可选：批量移除人工标签")
                            .font(PMFont.sectionHeader)
                            .foregroundStyle(PMColor.accentOrange)

                        PMDarkTextField(
                            "输入要批量移除的人工标签（空格/逗号分隔）",
                            text: $removeTagsInput,
                            submitLabel: .done,
                            showsClearButton: true
                        )
                    }

                    // Block AI tags
                    VStack(alignment: .leading, spacing: 6) {
                        Text("可选：批量屏蔽 AI 错词")
                            .font(PMFont.sectionHeader)
                            .foregroundStyle(Color(hex: 0xFCA5A5))

                        PMDarkTextField(
                            "输入要批量屏蔽的 AI 误识别词（空格/逗号分隔）",
                            text: $blockTagsInput,
                            submitLabel: .done,
                            showsClearButton: true
                        )
                    }
                }
                .padding(.bottom, 8)
            }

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
                    "批量应用",
                    backgroundColor: PMColor.accentPurple,
                    height: 44,
                    isLoading: isSubmitting,
                    isDisabled: validRefs.isEmpty
                ) {
                    applyBatchTags()
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(PMColor.bgModal.ignoresSafeArea())
        .task {
            quickTags = appState.quickTags
            let (serverUrl, token) = await container.currentCredentials()
            guard !serverUrl.isEmpty, !token.isEmpty else { return }
            if let fetched = try? await container.apiClient.listQuickTags(serverUrl: serverUrl, token: token) {
                quickTags = fetched
                appState.quickTags = fetched
            }
        }
    }

    private func applyBatchTags() {
        var addList: [String] = []
        var seenAdd = Set<String>()
        for qt in quickTags where selectedQuickTags.contains(qt.tag) {
            if seenAdd.insert(qt.tag).inserted {
                addList.append(qt.tag)
            }
        }
        for parsed in ViewerUtilities.parseTagsInput(addTagsInput) where seenAdd.insert(parsed).inserted {
            addList.append(parsed)
        }

        let removeList = ViewerUtilities.parseTagsInput(removeTagsInput)
        let blockList = ViewerUtilities.parseTagsInput(blockTagsInput)

        guard !addList.isEmpty || !removeList.isEmpty || !blockList.isEmpty else {
            toastCenter.showWarning("请先选择或输入至少一个标签操作")
            return
        }
        guard !validRefs.isEmpty else {
            toastCenter.showError("所选项目缺少图库标识")
            return
        }

        isSubmitting = true
        Task {
            defer { isSubmitting = false }
            let (serverUrl, token) = await container.currentCredentials()
            do {
                let result = try await container.apiClient.batchUpdateTags(
                    serverUrl: serverUrl,
                    token: token,
                    items: validRefs,
                    addUserTags: addList,
                    removeUserTags: removeList,
                    addBlockedTags: blockList,
                    removeBlockedTags: []
                )
                guard result.ok || result.updated > 0 else {
                    let msg = result.error.isEmpty ? "批量打标失败" : result.error
                    toastCenter.showError(msg)
                    return
                }
                appState.requestGalleryReload()
                NotificationCenter.default.post(name: .pmGalleryBatchActionDidComplete, object: nil)
                PMHaptics.success()
                toastCenter.showSuccess("✅ 已为 \(result.updated) 项批量更新标签")
                router.dismissSheet()
            } catch {
                PMHaptics.error()
                toastCenter.showError("批量打标失败：\(error.localizedDescription)")
            }
        }
    }
}
