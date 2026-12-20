import PictureManagerCore
import SwiftUI

/// Main App full-screen Quick Search Workbench (D1-A + D2-A), faithfully porting Android
/// `FloatingSearchService` core search, 21 quick chips, Mandarin voice search, folder filter,
/// 3-state private scope with 5-minute safety auto-reset, semantic hints, 3-column grid,
/// and 1–9 multi-select WeChat/ImageHost/Download action bar.
public struct QuickSearchWorkbenchView: View {
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var toastCenter: PMToastCenter

    @StateObject private var viewModel = QuickSearchViewModel()
    @FocusState private var isSearchFocused: Bool

    @State private var showFolderPicker = false
    @State private var showPrivateSendConfirm = false
    @State private var showBatchDeleteConfirm = false

    private let gridColumns: [GridItem] = Array(
        repeating: GridItem(.flexible(), spacing: 4),
        count: 3
    )

    public init() {}

    public var body: some View {
        ZStack {
            PMColor.oledBlack
                .ignoresSafeArea()

            VStack(spacing: 0) {
                topChromePanel
                semanticHintStrip
                resultsGridSection
            }

            if viewModel.hasSelection {
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    multiSelectActionBar
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .zIndex(8)
            }

            if showFolderPicker {
                QuickSearchFolderPickerOverlay(
                    folders: appState.folders,
                    initialSelection: viewModel.selectedFolders,
                    onRefresh: {
                        await appState.refreshFolders(scope: viewModel.scope)
                    },
                    onApply: { chosen in
                        showFolderPicker = false
                        viewModel.applySelectedFolders(chosen)
                    },
                    onDismiss: {
                        showFolderPicker = false
                    }
                )
                .zIndex(15)
            }
        }
        .animation(PMAnimation.appleEaseOut(duration: 0.20), value: viewModel.hasSelection)
        .task {
            await viewModel.attachIfNeeded(
                container: container,
                appState: appState,
                toastCenter: toastCenter
            )
        }
        .onAppear {
            viewModel.handleReappearIfNeeded()
        }
        .onDisappear {
            viewModel.teardown()
        }
        .onChange(of: viewModel.query) { newQuery in
            viewModel.handleQueryEdited(newQuery)
        }
        .onChange(of: appState.quickSearchAutoClearToken) { newToken in
            viewModel.handleAutoClearTokenChanged(newToken)
        }
        .onChange(of: appState.viewerMutatedItem) { updatedItem in
            if let updatedItem {
                viewModel.applyMutatedItem(updatedItem)
            }
        }
        .onChange(of: appState.deletedItemKeys) { deletedKeys in
            viewModel.applyDeletedKeys(deletedKeys)
        }
        .onChange(of: appState.canAccessPrivate) { allowed in
            viewModel.enforcePrivateCapability(allowed)
        }
        .onChange(of: appState.isConfigured) { configured in
            viewModel.handleConfigurationChanged(isConfigured: configured)
        }
        .alert("⚠️ 确认包含私密照片", isPresented: $showPrivateSendConfirm) {
            Button("取消", role: .cancel) {}
            Button("确认存入临时发图相册", role: .destructive) {
                Task {
                    await viewModel.performQuickSaveToAlbum()
                }
            }
        } message: {
            Text("当前选中的素材包含私密家庭照片，请再次确认不是误发给客户。")
        }
        .alert("确认移入回收站", isPresented: $showBatchDeleteConfirm) {
            Button("取消", role: .cancel) {}
            Button("确认删除", role: .destructive) {
                Task {
                    await viewModel.performBatchDelete()
                }
            }
        } message: {
            let total = viewModel.selectedCount
            let deletable = viewModel.deletableSelectedItems.count
            if deletable < total {
                Text("将把所选中的 \(deletable) 项可删除素材移入 30 天回收站（其余 \(total - deletable) 项为只读将跳过）。确定继续？")
            } else {
                Text("确定将已选中的 \(deletable) 项素材移入 30 天回收站吗？（可在「图库 → 回收站」随时恢复）")
            }
        }
    }

    // MARK: - Top Chrome (Header + Search Input + 21 Quick Chips + Toolbar)

    private var topChromePanel: some View {
        #if PM_APP_STORE
        let headerUpdate: AppUpdateInfo? = nil
        #else
        let headerUpdate = appState.availableUpdate
        #endif
        return VStack(alignment: .leading, spacing: 8) {
            QuickSearchHeaderRow(
                speechController: container.speechSearchController,
                isConfigured: appState.isConfigured,
                isLoading: viewModel.isLoading,
                hasLoadedOnce: viewModel.hasLoadedOnce,
                totalMatches: viewModel.totalMatches,
                latencyMs: viewModel.latencyMs,
                availableUpdate: headerUpdate,
                onTapUpdate: { info in
                    #if PM_APP_STORE
                    _ = info
                    #else
                    PMHaptics.selection()
                    router.present(.updateRelease(info: info))
                    #endif
                },
                onClose: {
                    PMHaptics.light()
                    isSearchFocused = false
                    viewModel.teardown()
                    router.dismissFullScreen()
                }
            )
            QuickSearchInputRow(
                query: $viewModel.query,
                speechController: container.speechSearchController,
                isSearchFocused: $isSearchFocused,
                onSubmit: {
                    isSearchFocused = false
                    viewModel.triggerSearchImmediately()
                },
                onClear: {
                    PMHaptics.light()
                    container.speechSearchController.cancelListening()
                    viewModel.clearQuery(runSearch: true)
                },
                onVoiceToggle: {
                    handleVoiceButtonTap()
                }
            )
            quickChipsRow
            toolbarRow
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .background(PMColor.bgModal)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(PMColor.divider)
                .frame(height: 1.0 / UIScreen.main.scale)
        }
    }

    // MARK: - 21 Hot Car-Mod Quick Chips Horizontal Scroll Bar

    private var quickChipsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(QuickChips.defaults, id: \.self) { chip in
                    let active = viewModel.isChipActive(chip)
                    Button {
                        PMHaptics.selection()
                        viewModel.toggleQuickChip(chip)
                    } label: {
                        Text(chip)
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundStyle(active ? Color.white : PMColor.textSoftWhite)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(active ? PMColor.accentBlue : PMColor.bgElevated)
                            )
                            .overlay(
                                Capsule(style: .continuous)
                                    .strokeBorder(
                                        active ? PMColor.accentTeal.opacity(0.8) : PMColor.secondaryButtonBorder,
                                        lineWidth: 1
                                    )
                            )
                    }
                    .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))
                }
            }
            .padding(.vertical, 1)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Toolbar Row (Folder Picker + 3-State Private Toggle + Multi-Select)

    private var toolbarRow: some View {
        HStack(spacing: 8) {
            // Folder multi-select pill
            let hasFolders = !viewModel.selectedFolders.isEmpty
            Button {
                PMHaptics.selection()
                isSearchFocused = false
                showFolderPicker = true
            } label: {
                Text(viewModel.folderButtonTitle)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        Capsule(style: .continuous)
                            .fill(hasFolders ? Color(hex: 0x0F766E) : PMColor.bgElevated)
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(
                                hasFolders ? Color(hex: 0x2DD4BF) : PMColor.secondaryButtonBorder,
                                lineWidth: 1
                            )
                    )
            }
            .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))

            // 3-state private scope toggle (strictly gated on appState.canAccessPrivate)
            if appState.canAccessPrivate {
                privateScopeButton
            }

            Spacer(minLength: 4)

            // Multi-select mode toggle (1–9 items)
            Button {
                PMHaptics.selection()
                isSearchFocused = false
                viewModel.toggleMultiSelectMode()
            } label: {
                Text(multiSelectButtonTitle)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(viewModel.isMultiSelectMode || viewModel.hasSelection ? .white : PMColor.textSoftWhite)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        Capsule(style: .continuous)
                            .fill(
                                (viewModel.isMultiSelectMode || viewModel.hasSelection)
                                    ? PMColor.accentBlue
                                    : PMColor.bgElevated
                            )
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(
                                (viewModel.isMultiSelectMode || viewModel.hasSelection)
                                    ? PMColor.accentTeal.opacity(0.6)
                                    : PMColor.secondaryButtonBorder,
                                lineWidth: 1
                            )
                    )
            }
            .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))
        }
    }

    private var multiSelectButtonTitle: String {
        if viewModel.hasSelection {
            return "多选 \(viewModel.selectedCount)/\(QuickSearchViewModel.maxMultiSelectCount)"
        }
        if viewModel.isMultiSelectMode {
            return "完成多选"
        }
        return "☑️ 多选"
    }

    private var privateScopeButton: some View {
        let style: (label: String, fill: Color, border: Color, text: Color)
        switch viewModel.scope {
        case .sample:
            style = ("🔒 仅样品", Color(hex: 0x312E81), Color(hex: 0x818CF8), Color(hex: 0xE0E7FF))
        case .all:
            style = ("⚠️ 全部·5m复位", Color(hex: 0xB91C1C), Color(hex: 0xFCA5A5), .white)
        case .privateOnly:
            style = ("🔐 仅私密·5m复位", Color(hex: 0xDC2626), Color(hex: 0xFECACA), .white)
        }

        return Button {
            PMHaptics.selection()
            viewModel.cyclePrivateScope()
        } label: {
            Text(style.label)
                .font(.system(size: 11.5, weight: .bold))
                .foregroundStyle(style.text)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    Capsule(style: .continuous)
                        .fill(style.fill)
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(style.border, lineWidth: 1)
                )
        }
        .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))
    }

    // MARK: - Semantic Understanding Hint Line

    @ViewBuilder
    private var semanticHintStrip: some View {
        let hint = semanticHintContent
        if !hint.isEmpty {
            HStack(spacing: 6) {
                Text(hint)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color(hex: 0x6EE7B7))
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if viewModel.isLoading && viewModel.hasLoadedOnce {
                    ProgressView()
                        .tint(PMColor.accentTeal)
                        .scaleEffect(0.7)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(Color(hex: 0x090D16))
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(PMColor.divider.opacity(0.6))
                    .frame(height: 1.0 / UIScreen.main.scale)
            }
        }
    }

    private var semanticHintContent: String {
        var segments: [String] = []

        let folders = viewModel.effectiveRestrictedFolders
        if !folders.isEmpty {
            segments.append("📁 \(folders.joined(separator: "、"))")
        }

        if !viewModel.parsedNotes.isEmpty {
            segments.append("理解：\(viewModel.parsedNotes.joined(separator: " · "))")
        }

        if !viewModel.residuals.isEmpty {
            segments.append("未识别：\(viewModel.residuals.joined(separator: "、"))")
        }

        if viewModel.latencyMs > 0 && (!viewModel.parsedNotes.isEmpty || !viewModel.residuals.isEmpty || !folders.isEmpty) {
            segments.append("\(viewModel.latencyMs)ms")
        }

        if !segments.isEmpty {
            return segments.joined(separator: "  |  ")
        }

        if appState.isConfigured && viewModel.hasLoadedOnce && !viewModel.isLoading && viewModel.totalMatches == 0 {
            if viewModel.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "当前已启用图库暂无图片 · 请前往「图库」启用搜图仓库或同步新图"
            }
            return "未匹配到「\(viewModel.query.trimmingCharacters(in: .whitespacesAndNewlines))」相关素材"
        }

        return ""
    }

    // MARK: - 3-Column Dark Thumbnail Grid

    @ViewBuilder
    private var resultsGridSection: some View {
        if !appState.isConfigured {
            unconfiguredPlaceholderView
        } else if viewModel.isLoading && viewModel.items.isEmpty {
            loadingPlaceholderView
        } else if let errorMsg = viewModel.errorMessage, viewModel.items.isEmpty {
            errorPlaceholderView(message: errorMsg)
        } else if viewModel.items.isEmpty && viewModel.hasLoadedOnce {
            emptyResultsPlaceholderView
        } else {
            ScrollView(showsIndicators: true) {
                LazyVGrid(columns: gridColumns, spacing: 4) {
                    ForEach(Array(viewModel.items.enumerated()), id: \.element.uniqueKey) { index, item in
                        QuickSearchGridCell(
                            item: item,
                            selectionNumber: viewModel.selectionNumber(for: item),
                            isMultiSelectMode: viewModel.isMultiSelectMode || viewModel.hasSelection,
                            onTap: {
                                isSearchFocused = false
                                if viewModel.isMultiSelectMode {
                                    viewModel.toggleSelection(for: item)
                                } else {
                                    PMHaptics.light()
                                    router.presentViewer(
                                        items: viewModel.items,
                                        initialIndex: index,
                                        libraryContextId: nil
                                    )
                                }
                            },
                            onToggleCheck: {
                                isSearchFocused = false
                                viewModel.toggleSelection(for: item)
                            },
                            onLongPress: {
                                isSearchFocused = false
                                PMHaptics.medium()
                                viewModel.enterMultiSelectAndSelect(item)
                            }
                        )
                        .onAppear {
                            viewModel.loadMoreIfNeeded(currentIndex: index)
                        }
                    }
                }
                .padding(.horizontal, 4)
                .padding(.top, 4)
                .padding(.bottom, viewModel.hasSelection ? 148 : 28)

                if viewModel.isLoadingMore {
                    HStack(spacing: 8) {
                        ProgressView()
                            .tint(PMColor.accentBlue)
                        Text("正在加载更多素材...")
                            .font(PMFont.caption)
                            .foregroundStyle(PMColor.textSecondary)
                    }
                    .padding(.vertical, 14)
                    .padding(.bottom, viewModel.hasSelection ? 132 : 16)
                }
            }
            .background(PMColor.oledBlack)
            .scrollDismissesKeyboard(.immediately)
            .refreshable {
                await viewModel.refreshResults()
            }
        }
    }

    // MARK: - Placeholder States

    private var unconfiguredPlaceholderView: some View {
        VStack(spacing: 14) {
            Spacer(minLength: 0)
            Text("🔌 尚未连接云端图库")
                .font(PMFont.modalTitle)
                .foregroundStyle(PMColor.textPrimary)
            Text("配置服务器地址与访问口令后，即可在此使用 21 个改装快捷标签与语音极速找图。")
                .font(PMFont.subtitle)
                .foregroundStyle(PMColor.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
            PMFilledButton("🔧 配置服务器与账号", backgroundColor: PMColor.accentBlue, height: 44) {
                router.present(.serverConfig)
            }
            .frame(maxWidth: 240)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PMColor.oledBlack)
    }

    private var loadingPlaceholderView: some View {
        VStack(spacing: 12) {
            Spacer(minLength: 0)
            ProgressView()
                .tint(PMColor.accentBlue)
                .scaleEffect(1.15)
            Text("正在极速检索图库...")
                .font(PMFont.subtitle)
                .foregroundStyle(PMColor.textSecondary)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PMColor.oledBlack)
    }

    private func errorPlaceholderView(message: String) -> some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 12) {
                Text("⚠️ 搜图失败")
                    .font(PMFont.modalTitle)
                    .foregroundStyle(PMColor.accentOrange)
                Text(message)
                    .font(PMFont.subtitle)
                    .foregroundStyle(PMColor.textSecondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                PMFilledButton("🔄 重新搜索", backgroundColor: PMColor.accentBlue, height: 42) {
                    viewModel.triggerSearchImmediately()
                }
                .frame(maxWidth: 180)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 110)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PMColor.oledBlack)
        .refreshable {
            await viewModel.refreshResults()
        }
    }

    private var emptyResultsPlaceholderView: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 12) {
                Text("🔍 暂无匹配素材")
                    .font(PMFont.modalTitle)
                    .foregroundStyle(PMColor.textPrimary)
                Text("可尝试删减关键词、切换目录范围或点选上方热门改装标签。")
                    .font(PMFont.subtitle)
                    .foregroundStyle(PMColor.textSecondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
                if !viewModel.query.isEmpty || !viewModel.selectedFolders.isEmpty {
                    PMFilledButton("清空关键词与目录筛选", backgroundColor: PMColor.secondaryButtonFill, borderColor: PMColor.secondaryButtonBorder, height: 40) {
                        viewModel.clearQuery(runSearch: false)
                        viewModel.applySelectedFolders([])
                    }
                    .frame(maxWidth: 220)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 110)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PMColor.oledBlack)
        .refreshable {
            await viewModel.refreshResults()
        }
    }

    // MARK: - Multi-Select Bottom Action Bar (1–9 Items)

    private var multiSelectActionBar: some View {
        let selected = viewModel.selectedItems
        return VStack(spacing: 8) {
            // Selection summary header
            HStack(spacing: 8) {
                Text("已选 \(selected.count)/\(QuickSearchViewModel.maxMultiSelectCount) 张 · \(ByteFormatters.formatBytes(viewModel.totalSelectedBytes))")
                    .font(.system(size: 12, weight: .bold).monospacedDigit())
                    .foregroundStyle(PMColor.textSoftWhite)

                if viewModel.hasPrivateSelection {
                    PMBadge(
                        text: "⚠️ 含私密",
                        foregroundColor: .white,
                        backgroundColor: PMColor.accentRed
                    )
                }

                Spacer(minLength: 4)

                Button {
                    PMHaptics.light()
                    viewModel.clearSelection()
                } label: {
                    Text("清空选择")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(PMColor.textSecondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            Capsule(style: .continuous)
                                .fill(PMColor.bgElevated)
                        )
                }
                .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))
            }

            // Row 1: Primary send actions
            HStack(spacing: 8) {
                Button {
                    PMHaptics.medium()
                    if viewModel.hasPrivateSelection {
                        showPrivateSendConfirm = true
                    } else {
                        Task {
                            await viewModel.performQuickSaveToAlbum()
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        if viewModel.isQuickSavingToAlbum {
                            ProgressView()
                                .tint(.white)
                                .scaleEffect(0.8)
                        }
                        Text(
                            viewModel.isQuickSavingToAlbum
                                ? viewModel.quickSaveProgressText
                                : "⚡ 存相册发原图"
                        )
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 42)
                    .background(
                        RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                            .fill(PMColor.wechatGreen)
                    )
                }
                .buttonStyle(PMPressableButtonStyle(scaleDown: 0.96))
                .disabled(viewModel.isQuickSavingToAlbum)

                Button {
                    PMHaptics.selection()
                    router.present(.wechatSend(items: selected))
                } label: {
                    Text("📤 微信三通道发图")
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                        .frame(maxWidth: .infinity)
                        .frame(height: 42)
                        .background(
                            RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                                .fill(PMColor.accentBlue)
                        )
                }
                .buttonStyle(PMPressableButtonStyle(scaleDown: 0.96))
            }

            // Row 2: Secondary link, download & batch delete actions
            HStack(spacing: 8) {
                Button {
                    PMHaptics.selection()
                    router.present(.imageHostShare(items: selected))
                } label: {
                    Text("🔗 出外链")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background(
                            RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                                .fill(PMColor.accentIndigo)
                        )
                }
                .buttonStyle(PMPressableButtonStyle(scaleDown: 0.96))

                Button {
                    PMHaptics.selection()
                    router.present(.downloadAlbum(items: selected))
                } label: {
                    Text("⬇️ 下载原图")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(PMColor.textSoftWhite)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background(
                            RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                                .fill(PMColor.secondaryButtonFill)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                                .strokeBorder(PMColor.secondaryButtonBorder, lineWidth: 1)
                        )
                }
                .buttonStyle(PMPressableButtonStyle(scaleDown: 0.96))

                if appState.canPerformWriteOperations {
                    let deletableCount = viewModel.deletableSelectedItems.count
                    Button {
                        if !viewModel.canBatchDeleteSelection {
                            PMHaptics.warning()
                            toastCenter.showWarning("所选项目均为只读，无法删除")
                            return
                        }
                        PMHaptics.warning()
                        showBatchDeleteConfirm = true
                    } label: {
                        HStack(spacing: 4) {
                            if viewModel.isBatchDeleting {
                                ProgressView()
                                    .tint(Color(hex: 0xFCA5A5))
                                    .scaleEffect(0.75)
                            }
                            Text(deletableCount > 0 ? "🗑️ 删除(\(deletableCount))" : "🗑️ 删除")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(Color(hex: 0xFCA5A5))
                                .lineLimit(1)
                                .minimumScaleFactor(0.82)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background(
                            RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                                .fill(Color(hex: 0x32161B))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                                .strokeBorder(Color(hex: 0x991B1B), lineWidth: 1)
                        )
                        .opacity(viewModel.canBatchDeleteSelection && !viewModel.isBatchDeleting ? 1.0 : 0.45)
                    }
                    .buttonStyle(PMPressableButtonStyle(scaleDown: 0.96))
                    .disabled(viewModel.isBatchDeleting)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .background(
            PMColor.viewerBottomBar
                .ignoresSafeArea(edges: .bottom)
        )
        .overlay(alignment: .top) {
            Rectangle()
                .fill(PMColor.divider)
                .frame(height: 1.0 / UIScreen.main.scale)
        }
        .shadow(color: .black.opacity(0.45), radius: 14, x: 0, y: -4)
    }

    // MARK: - Voice Search Action (SpeechSearchController + Keyboard Dictation Fallback)

    private func handleVoiceButtonTap() {
        let speech = container.speechSearchController
        if speech.isListening {
            PMHaptics.light()
            speech.stopListening()
            return
        }

        let availability = speech.currentAvailability()
        if !availability.speechSupported {
            fallbackToKeyboardVoice(reason: availability.fallbackMessage ?? "当前设备不支持中文语音识别，请点键盘语音键说话")
            return
        }

        PMHaptics.medium()
        isSearchFocused = false
        viewModel.prepareForVoiceInput()

        Task {
            await speech.startListening(
                onPartial: { partial in
                    viewModel.applyVoicePartial(partial)
                },
                onFinal: { finalText in
                    viewModel.applyVoiceFinal(finalText)
                }
            )
            await appState.refreshLocalCounters(checkServerHealth: false)

            switch speech.state {
            case let .unavailable(reason):
                fallbackToKeyboardVoice(reason: reason)
            case let .permissionDenied(reason):
                fallbackToKeyboardVoice(reason: reason)
            case let .error(message):
                fallbackToKeyboardVoice(reason: message)
            default:
                break
            }
        }
    }

    private func fallbackToKeyboardVoice(reason: String) {
        PMHaptics.warning()
        toastCenter.showWarning(reason)
        isSearchFocused = true
    }
}

// MARK: - Header Row (Observes SpeechSearchController Directly)

private struct QuickSearchHeaderRow: View {
    @ObservedObject var speechController: SpeechSearchController
    let isConfigured: Bool
    let isLoading: Bool
    let hasLoadedOnce: Bool
    let totalMatches: Int
    let latencyMs: Int
    let availableUpdate: AppUpdateInfo?
    let onTapUpdate: (AppUpdateInfo) -> Void
    let onClose: () -> Void

    private var statusTitle: String {
        if speechController.isListening {
            return "🎤 正在听，请说出车型或改装件..."
        }
        if !isConfigured {
            return "⚡ 极速找图 · 未配置服务器"
        }
        if isLoading && !hasLoadedOnce {
            return "⚡ 极速找图 · 搜索中..."
        }
        let latencySuffix = latencyMs > 0 ? " (\(latencyMs)ms)" : ""
        return "⚡ 极速找图 · \(totalMatches) 张\(latencySuffix)"
    }

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(statusTitle)
                .font(.system(size: 14.5, weight: .bold))
                .foregroundStyle(speechController.isListening ? PMColor.accentRed : PMColor.textPrimary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 4)

            #if !PM_APP_STORE
            if let update = availableUpdate, update.available {
                Button {
                    onTapUpdate(update)
                } label: {
                    Text("🆕 更新")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Color(hex: 0x052E16))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: PMRadius.badge, style: .continuous)
                                .fill(PMColor.accentGreen)
                        )
                }
                .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))
            }
            #endif

            Button(action: onClose) {
                Text("关闭 ✕")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(PMColor.textSoftWhite)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(PMColor.secondaryButtonFill)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(PMColor.secondaryButtonBorder, lineWidth: 1)
                    )
            }
            .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))
        }
    }
}

// MARK: - Search Input Row (Observes SpeechSearchController Directly)

private struct QuickSearchInputRow: View {
    @Binding var query: String
    @ObservedObject var speechController: SpeechSearchController
    var isSearchFocused: FocusState<Bool>.Binding
    let onSubmit: () -> Void
    let onClear: () -> Void
    let onVoiceToggle: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(speechController.isListening ? PMColor.accentRed : PMColor.textSecondary)

                TextField(
                    "",
                    text: $query,
                    prompt: Text(
                        speechController.isListening
                            ? "🎤 正在听，请说出车型或配件..."
                            : "说话或输入车型（如：库里南前杠、大G）"
                    )
                    .foregroundColor(PMColor.textMuted)
                )
                .font(.system(size: 14.5))
                .foregroundStyle(PMColor.textPrimary)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused(isSearchFocused)
                .onSubmit(onSubmit)

                if !query.isEmpty {
                    Button(action: onClear) {
                        Text("×")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(PMColor.textPrimary)
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(PMColor.accentOrange))
                    }
                    .buttonStyle(PMPressableButtonStyle(scaleDown: 0.90))
                    .accessibilityLabel("清空搜索词")
                }
            }
            .padding(.horizontal, 11)
            .frame(height: 42)
            .background(
                RoundedRectangle(cornerRadius: PMRadius.input, style: .continuous)
                    .fill(PMColor.bgInput)
            )
            .overlay(
                RoundedRectangle(cornerRadius: PMRadius.input, style: .continuous)
                    .strokeBorder(
                        speechController.isListening ? PMColor.accentRed : PMColor.secondaryButtonBorder,
                        lineWidth: 1
                    )
            )

            Button(action: onVoiceToggle) {
                Text(speechController.isListening ? "⏹ 停止" : "🎤 说话")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .frame(height: 42)
                    .background(
                        RoundedRectangle(cornerRadius: PMRadius.input, style: .continuous)
                            .fill(speechController.isListening ? PMColor.accentRed : PMColor.accentBlue)
                    )
            }
            .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))
        }
    }
}

// MARK: - 3-Column Thumbnail Grid Cell

private struct QuickSearchGridCell: View {
    let item: PictureItem
    let selectionNumber: Int?
    let isMultiSelectMode: Bool
    let onTap: () -> Void
    let onToggleCheck: () -> Void
    let onLongPress: () -> Void

    private var isSelected: Bool {
        selectionNumber != nil
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color(hex: 0x05080F)

                PMAsyncImageView(
                    url: item.thumbUrl,
                    cacheKey: ViewerUtilities.thumbnailCacheKey(for: item),
                    tier: .thumbnail(maxPixelSize: 512),
                    contentMode: .fill,
                    placeholderColor: Color(hex: 0x0D1119)
                )
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                .clipped()

                if isSelected {
                    PMColor.selectionOverlay
                }

                // Corner badges overlay
                VStack(spacing: 0) {
                    // Top row: Private red badge (left) + Selection circle (right)
                    HStack(alignment: .top, spacing: 4) {
                        if item.isPrivate {
                            Text("私密")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .fill(Color(hex: 0xDC2626))
                                )
                        }

                        Spacer(minLength: 2)

                        selectionBadgeButton
                    }
                    .padding(4)

                    Spacer(minLength: 0)

                    // Bottom row: Video/GIF badge (left) + Star badge (right)
                    HStack(alignment: .bottom, spacing: 4) {
                        mediaKindBadge
                        Spacer(minLength: 2)
                        if item.starred {
                            Text("⭐")
                                .font(.system(size: 9.5))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1.5)
                                .background(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(Color(hex: 0x0F172A, opacity: 0.78))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .strokeBorder(Color(hex: 0xF59E0B, opacity: 0.8), lineWidth: 0.8)
                                )
                        }
                    }
                    .padding(4)
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .clipped()

            Text(item.displayTitle())
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Color(hex: 0xE2E8F0))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 5)
                .frame(height: 22)
                .background(Color(hex: 0x131926))
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    isSelected ? PMColor.wechatGreen : Color(hex: 0x263147),
                    lineWidth: isSelected ? 1.8 : 0.8
                )
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .onLongPressGesture(minimumDuration: 0.42, perform: onLongPress)
    }

    @ViewBuilder
    private var mediaKindBadge: some View {
        if item.isGif {
            Text("GIF")
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(PMColor.gifBadgeBg)
                )
        } else if item.isVideo {
            let duration = item.formatDuration()
            Text(duration.isEmpty ? "▶ 视频" : "▶ \(duration)")
                .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color(hex: 0x0F172A, opacity: 0.82))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(Color(hex: 0x38BDF8, opacity: 0.85), lineWidth: 0.8)
                )
        }
    }

    private var selectionBadgeButton: some View {
        Button(action: onToggleCheck) {
            ZStack {
                Circle()
                    .fill(
                        isSelected
                            ? PMColor.wechatGreen
                            : Color(hex: 0x0F172A, opacity: isMultiSelectMode ? 0.72 : 0.48)
                    )
                    .frame(width: 24, height: 24)
                    .overlay(
                        Circle()
                            .strokeBorder(
                                isSelected ? Color(hex: 0x6EE7B7) : Color.white.opacity(isMultiSelectMode ? 0.85 : 0.45),
                                lineWidth: 1.2
                            )
                    )

                if let num = selectionNumber {
                    Text("\(num)")
                        .font(.system(size: 11.5, weight: .bold).monospacedDigit())
                        .foregroundStyle(.white)
                }
            }
            .frame(width: 30, height: 30, alignment: .topTrailing)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Embedded Folder Multi-Select Overlay (PMDarkDialogCard)

private struct QuickSearchFolderPickerOverlay: View {
    let folders: [FolderItem]
    let onRefresh: () async -> Void
    let onApply: ([String]) -> Void
    let onDismiss: () -> Void

    @State private var draftSelection: Set<String>
    @State private var searchFilter: String = ""
    @State private var isRefreshing: Bool = false

    init(
        folders: [FolderItem],
        initialSelection: [String],
        onRefresh: @escaping () async -> Void,
        onApply: @escaping ([String]) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.folders = folders
        self.onRefresh = onRefresh
        self.onApply = onApply
        self.onDismiss = onDismiss
        self._draftSelection = State(initialValue: Set(initialSelection))
    }

    private var filteredFolders: [FolderItem] {
        let keyword = searchFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return folders }
        return folders.filter {
            $0.name.localizedCaseInsensitiveContains(keyword)
        }
    }

    private var totalItemCount: Int {
        folders.reduce(0) { $0 + $1.count }
    }

    var body: some View {
        PMDarkDialogCard(widthRatio: 0.92, dismissOnBackdropTap: true, onDismiss: onDismiss) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text("📁 限定搜索目录（可多选）")
                        .font(PMFont.modalTitle)
                        .foregroundStyle(PMColor.textPrimary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if isRefreshing {
                        ProgressView()
                            .tint(PMColor.accentTeal)
                            .scaleEffect(0.75)
                    }

                    Button(action: onDismiss) {
                        Text("关闭")
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundStyle(PMColor.textSoftWhite)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: PMRadius.badge, style: .continuous)
                                    .fill(PMColor.secondaryButtonFill)
                            )
                    }
                    .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))
                }

                if folders.count > 6 {
                    PMDarkTextField("筛选目录名...", text: $searchFilter, showsClearButton: true)
                }

                ScrollView(showsIndicators: true) {
                    LazyVStack(spacing: 6) {
                        allFoldersRow

                        if filteredFolders.isEmpty {
                            Text(folders.isEmpty ? "当前图库暂无目录记录" : "未找到匹配的目录")
                                .font(PMFont.subtitle)
                                .foregroundStyle(PMColor.textSecondary)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.vertical, 20)
                        } else {
                            ForEach(filteredFolders) { folder in
                                folderRow(folder)
                            }
                        }
                    }
                }
                .frame(maxHeight: 340)

                HStack(spacing: 10) {
                    PMFilledButton(
                        "重置全部",
                        backgroundColor: PMColor.secondaryButtonFill,
                        foregroundColor: PMColor.textSoftWhite,
                        borderColor: PMColor.secondaryButtonBorder,
                        height: 42
                    ) {
                        draftSelection.removeAll()
                        onApply([])
                    }

                    PMFilledButton(
                        draftSelection.isEmpty ? "✅ 确定（全部）" : "✅ 确定筛选（\(draftSelection.count)）",
                        backgroundColor: Color(hex: 0x0D9488),
                        borderColor: Color(hex: 0x2DD4BF).opacity(0.6),
                        height: 42
                    ) {
                        let ordered = folders
                            .map(\.name)
                            .filter { draftSelection.contains($0) }
                        let extras = draftSelection.subtracting(ordered).sorted()
                        onApply(ordered + extras)
                    }
                }
            }
        }
        .task {
            isRefreshing = true
            await onRefresh()
            isRefreshing = false
        }
    }

    private var allFoldersRow: some View {
        let allSelected = draftSelection.isEmpty
        return Button {
            PMHaptics.selection()
            draftSelection.removeAll()
            onApply([])
        } label: {
            HStack(spacing: 8) {
                Text(allSelected ? "✅ 全部目录（不限范围）" : "🌐 全部目录（不限范围）")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("\(totalItemCount) 张")
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Color(hex: 0x99F6E4))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(allSelected ? Color(hex: 0x0F766E) : PMColor.surfaceInset)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(allSelected ? Color(hex: 0x2DD4BF) : PMColor.divider, lineWidth: 1)
            )
        }
        .buttonStyle(PMPressableButtonStyle(scaleDown: 0.98))
    }

    private func folderRow(_ folder: FolderItem) -> some View {
        let checked = draftSelection.contains(folder.name)
        return Button {
            PMHaptics.selection()
            if checked {
                draftSelection.remove(folder.name)
            } else {
                draftSelection.insert(folder.name)
            }
        } label: {
            HStack(spacing: 8) {
                Text(checked ? "☑ \(folder.name)" : "☐ \(folder.name)")
                    .font(.system(size: 13.5, weight: checked ? .bold : .regular))
                    .foregroundStyle(checked ? Color(hex: 0xCCFBF1) : PMColor.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if folder.hasPrivate {
                    PMBadge(
                        text: "私密",
                        foregroundColor: .white,
                        backgroundColor: PMColor.accentRed.opacity(0.85)
                    )
                }

                Spacer(minLength: 4)

                Text("\(folder.count) 张")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(checked ? Color(hex: 0x5EEAD4) : PMColor.textSecondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(checked ? Color(hex: 0x134E4A) : PMColor.bgElevated)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(checked ? Color(hex: 0x2DD4BF) : PMColor.border, lineWidth: 1)
            )
        }
        .buttonStyle(PMPressableButtonStyle(scaleDown: 0.98))
    }
}
