import PictureManagerCore
import SwiftUI

private struct ChromeHeightPreferenceKey: PreferenceKey {
    static let defaultValue: CGFloat = 172

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 {
            value = next
        }
    }
}

private struct MultiBarHeightPreferenceKey: PreferenceKey {
    static let defaultValue: CGFloat = 136

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 {
            value = next
        }
    }
}

/// Layer 2: Pure OLED `#000000` photo grid browser supporting Single Library, Global Search, and AI Deep Search.
public struct PhotoGridView: View {
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var toastCenter: PMToastCenter
    @Environment(\.remoteImageLoader) private var remoteImageLoader

    @ObservedObject public var viewModel: GalleryViewModel

    @State private var measuredChromeHeight: CGFloat = 172
    @State private var measuredMultiBarHeight: CGFloat = 136
    @State private var isAIButtonPressed = false

    public init(viewModel: GalleryViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        ZStack(alignment: .top) {
            PMColor.oledBlack
                .ignoresSafeArea()

            // Native 120Hz UICollectionView grid full-bleed behind floating translucent chrome.
            PhotoGridCollectionView(
                items: viewModel.photoItems,
                columns: viewModel.gridColumns,
                isMultiSelectMode: viewModel.isMultiSelectMode,
                selectionOrderMap: viewModel.selectionOrderMap,
                topInset: measuredChromeHeight + 2,
                bottomInset: viewModel.isMultiSelectMode ? measuredMultiBarHeight + 12 : PMSpacing.dockHeight + 22,
                scrollToTopToken: viewModel.scrollToTopToken,
                remoteImageLoader: remoteImageLoader ?? container.remoteImageLoader,
                onTapItem: { index in
                    guard index < viewModel.photoItems.count else { return }
                    if viewModel.isMultiSelectMode {
                        viewModel.toggleSelection(for: viewModel.photoItems[index])
                    } else {
                        PMHaptics.light()
                        appState.dismissKeyboard()
                        router.presentViewer(
                            items: viewModel.photoItems,
                            initialIndex: index,
                            libraryContextId: viewModel.activeLibrary?.id
                        )
                    }
                },
                onLongPressItem: { index in
                    guard index < viewModel.photoItems.count else { return }
                    viewModel.enterMultiSelect(
                        selecting: viewModel.photoItems[index],
                        appState: appState
                    )
                },
                onPinchColumnChange: { newCols in
                    viewModel.setGridColumns(
                        newCols,
                        container: container,
                        toastCenter: toastCenter,
                        showToast: true
                    )
                },
                onReachEnd: {
                    viewModel.loadNextPageIfNeeded(appState: appState)
                },
                onScrollDelta: { dy, effectiveOffsetY, isAtTop in
                    viewModel.handleScrollDelta(
                        dy: dy,
                        effectiveOffsetY: effectiveOffsetY,
                        isAtTop: isAtTop,
                        appState: appState
                    )
                },
                onScrollIdle: { isAtTop in
                    viewModel.handleScrollIdle(isAtTop: isAtTop, appState: appState)
                }
            )
            .ignoresSafeArea(edges: .bottom)

            // Empty / Loading / Error overlay when grid has zero items.
            if viewModel.photoItems.isEmpty {
                let hasRetryableError = !(viewModel.isLoadingPhotos || viewModel.isAISearching)
                    && !(viewModel.photoErrorMessage ?? "").isEmpty
                emptyStateOverlay
                    .padding(.top, measuredChromeHeight + 48)
                    .allowsHitTesting(hasRetryableError)
            }

            // Floating translucent top chrome (slides up & hides smoothly on >24pt scroll down).
            floatingTopChrome
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(key: ChromeHeightPreferenceKey.self, value: geo.size.height)
                    }
                )
                .offset(y: viewModel.isChromeHidden ? -(measuredChromeHeight + 24) : 0)
                .opacity(viewModel.isChromeHidden ? 0.0 : 1.0)
                .allowsHitTesting(!viewModel.isChromeHidden)
                .animation(viewModel.isChromeHidden ? PMAnimation.dockHide : PMAnimation.dockShow, value: viewModel.isChromeHidden)
                .zIndex(2)

            // Bottom two-row multi-select batch action bar (replaces hidden Dock cleanly).
            if viewModel.isMultiSelectMode {
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    multiSelectBottomBar
                        .background(
                            GeometryReader { geo in
                                Color.clear.preference(key: MultiBarHeightPreferenceKey.self, value: geo.size.height)
                            }
                        )
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .zIndex(3)
            }

            // Dark card modal overlays (Folder Multi-Select & 6-Option Sort Picker)
            // rendered via PMDarkDialogCard to avoid colliding with root .sheet presentations.
            if viewModel.showFolderPicker {
                FolderMultiSelectOverlay(
                    folders: viewModel.cachedFolders,
                    initialSelection: viewModel.selectedFolders,
                    onResetAll: {
                        viewModel.applyFolderSelection([], appState: appState)
                    },
                    onConfirm: { picked in
                        viewModel.applyFolderSelection(picked, appState: appState)
                    },
                    onDismiss: {
                        viewModel.showFolderPicker = false
                    }
                )
                .zIndex(8)
            }

            if viewModel.showSortPicker {
                SortPickerOverlay(
                    activeSort: viewModel.activeSort,
                    onSelect: { sort in
                        viewModel.selectSort(sort, appState: appState)
                    },
                    onDismiss: {
                        viewModel.showSortPicker = false
                    }
                )
                .zIndex(9)
            }
        }
        .onPreferenceChange(ChromeHeightPreferenceKey.self) { height in
            if abs(measuredChromeHeight - height) > 0.5 {
                measuredChromeHeight = height
            }
        }
        .onPreferenceChange(MultiBarHeightPreferenceKey.self) { height in
            if abs(measuredMultiBarHeight - height) > 0.5 {
                measuredMultiBarHeight = height
            }
        }
        .animation(PMAnimation.appleEaseOut(duration: 0.20), value: viewModel.isMultiSelectMode)
        .animation(PMAnimation.appleEaseOut(duration: 0.20), value: viewModel.isAIBannerVisible)
    }

    // MARK: - Empty / Loading State

    private var emptyStateOverlay: some View {
        let errorText = (viewModel.photoErrorMessage ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let isErrorState = !(viewModel.isLoadingPhotos || viewModel.isAISearching) && !errorText.isEmpty
        return VStack(spacing: 12) {
            if viewModel.isLoadingPhotos || viewModel.isAISearching {
                ProgressView()
                    .tint(viewModel.isAISearching ? PMColor.accentIndigo : PMColor.accentBlue)
                    .scaleEffect(1.1)
            } else if isErrorState {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(PMColor.accentOrange)
            } else {
                Text("🖼️")
                    .font(.system(size: 32))
            }
            Text(isErrorState ? "加载失败：\(errorText)" : viewModel.browserEmptyMessage)
                .font(PMFont.body)
                .foregroundStyle(isErrorState ? PMColor.accentOrange : PMColor.textSlate)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
            if isErrorState {
                PMFilledButton("🔄 重新加载", backgroundColor: PMColor.accentBlue, height: 38) {
                    viewModel.loadPhotos(reset: true, appState: appState)
                }
                .frame(maxWidth: 150)
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Floating Translucent Top Chrome

    private var floatingTopChrome: some View {
        VStack(spacing: 0) {
            navHeaderRow
            VStack(spacing: 7) {
                searchBarRow
                toolbarRow
                filterCapsulesRow
                if viewModel.isAIBannerVisible {
                    aiDeepSearchBanner
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)
            .padding(.bottom, 8)

            Rectangle()
                .fill(Color(hex: 0x243045))
                .frame(height: 1.0 / UIScreen.main.scale)
        }
        .background(
            PMColor.browserChrome
                .ignoresSafeArea(edges: .top)
        )
        .shadow(color: .black.opacity(0.35), radius: 8, x: 0, y: 4)
    }

    private var navHeaderRow: some View {
        HStack(spacing: 8) {
            Button {
                PMHaptics.selection()
                viewModel.handleBackFromBrowser(appState: appState)
            } label: {
                Text("‹ 返回")
                    .font(.system(size: 15.5, weight: .bold))
                    .foregroundStyle(PMColor.accentBlue)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 6)
            }
            .buttonStyle(PMPressableButtonStyle(scaleDown: 0.93))

            VStack(alignment: .leading, spacing: 1) {
                Text(viewModel.browserTitle)
                    .font(.system(size: 16.5, weight: .bold))
                    .foregroundStyle(Color(hex: 0xF8FAFC))
                    .lineLimit(1)
                Text(viewModel.browserSubtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(PMColor.textSlate)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let lib = viewModel.activeLibrary, !viewModel.isGlobalSearchMode {
                Button {
                    PMHaptics.selection()
                    router.present(.libraryEditor(library: lib))
                } label: {
                    Text("⚙")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Color(hex: 0xE2E8F0))
                        .frame(width: 32, height: 30)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color(hex: 0x1E293B))
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(Color(hex: 0x334155), lineWidth: 1)
                        )
                }
                .buttonStyle(PMPressableButtonStyle(scaleDown: 0.93))
                .accessibilityLabel("图库设置")
            }

            Button {
                PMHaptics.selection()
                if viewModel.isMultiSelectMode {
                    viewModel.exitMultiSelect(appState: appState)
                } else {
                    viewModel.enterMultiSelect(appState: appState)
                }
            } label: {
                Text(viewModel.isMultiSelectMode ? "完成" : "多选")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(viewModel.isMultiSelectMode ? Color.white : Color(hex: 0x38BDF8))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        Capsule(style: .continuous)
                            .fill(viewModel.isMultiSelectMode ? PMColor.accentBlue : Color(hex: 0x1E293B))
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(
                                viewModel.isMultiSelectMode ? Color(hex: 0x60A5FA) : Color(hex: 0x334155),
                                lineWidth: 1
                            )
                    )
            }
            .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .background(Color(hex: 0x141720, opacity: 0.95))
    }

    private var searchBarRow: some View {
        HStack(spacing: 6) {
            TextField(
                "",
                text: $viewModel.browserSearchText,
                prompt: Text(viewModel.browserSearchPlaceholder).foregroundColor(Color(hex: 0x64748B))
            )
            .font(.system(size: 13.5))
            .foregroundStyle(PMColor.textPrimary)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.search)
            .onSubmit {
                viewModel.submitBrowserSearch(appState: appState)
            }

            if !viewModel.browserSearchText.isEmpty || viewModel.isAIResultMode {
                Button {
                    PMHaptics.light()
                    viewModel.clearBrowserSearch(appState: appState)
                } label: {
                    Text("✕")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(PMColor.textSlate)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
            }

            Button {
                PMHaptics.selection()
                viewModel.submitBrowserSearch(appState: appState)
            } label: {
                Text("搜")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color(hex: 0x0284C7))
                    )
            }
            .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))

            Text(viewModel.isAISearching ? "✨ …" : "✨ AI")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color(hex: 0x4F46E5))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color(hex: 0x818CF8), lineWidth: 1)
                )
                .scaleEffect(isAIButtonPressed ? 0.94 : 1.0)
                .opacity(isAIButtonPressed ? 0.88 : 1.0)
                .animation(PMAnimation.pressDown, value: isAIButtonPressed)
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .onTapGesture {
                    PMHaptics.selection()
                    viewModel.triggerAISearchFromBrowser(appState: appState, router: router)
                }
                .onLongPressGesture(
                    minimumDuration: 0.45,
                    pressing: { pressing in
                        isAIButtonPressed = pressing
                    },
                    perform: {
                        PMHaptics.medium()
                        viewModel.openAIQuickSwitchFromBrowser(router: router)
                    }
                )
                .accessibilityLabel("AI 深度搜图")
                .accessibilityHint("短按深度搜图，长按切换 AI 方案并重搜")
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(PMColor.albumCardSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color(hex: 0x263348), lineWidth: 1)
        )
    }

    private var toolbarRow: some View {
        HStack(spacing: 6) {
            let folderActive = !viewModel.selectedFolders.isEmpty
            let folderLabel = folderActive
                ? "📁 \(viewModel.selectedFolders.count)目录 ▾"
                : (viewModel.isLoadingFolders ? "📁 加载中..." : "📁 目录 ▾")

            Button {
                PMHaptics.selection()
                viewModel.openFolderFilterPicker(appState: appState)
            } label: {
                Text(folderLabel)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(folderActive ? Color.white : Color(hex: 0xE2E8F0))
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        Capsule(style: .continuous)
                            .fill(folderActive ? Color(hex: 0x065F46) : Color(hex: 0x1E293B))
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(folderActive ? Color(hex: 0x34D399) : Color(hex: 0x334155), lineWidth: 1)
                    )
            }
            .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))

            let sortActive = viewModel.activeSort != .latest
            Button {
                PMHaptics.selection()
                viewModel.showSortPicker = true
            } label: {
                Text("⇅ \(viewModel.activeSort.shortLabel) ▾")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(sortActive ? Color.white : Color(hex: 0xE2E8F0))
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        Capsule(style: .continuous)
                            .fill(sortActive ? Color(hex: 0x1D4ED8) : Color(hex: 0x1E293B))
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(sortActive ? Color(hex: 0x60A5FA) : Color(hex: 0x334155), lineWidth: 1)
                    )
            }
            .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))

            Button {
                viewModel.cycleGridColumns(container: container, toastCenter: toastCenter)
            } label: {
                Text("⊞ \(viewModel.gridColumns)列")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Color(hex: 0x7DD3FC))
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color(hex: 0x1E293B))
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(Color(hex: 0x334155), lineWidth: 1)
                    )
            }
            .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))

            Spacer(minLength: 4)

            Text("捏合缩放")
                .font(.system(size: 11))
                .foregroundStyle(Color(hex: 0x64748B))
                .lineLimit(1)
        }
    }

    private var filterCapsulesRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(FilterMode.allCases) { filter in
                    PMFilterCapsule(
                        title: filter.label,
                        isSelected: viewModel.activeFilter == filter,
                        activeColor: PMColor.accentBlue
                    ) {
                        viewModel.toggleFilter(filter, appState: appState)
                    }
                }
            }
        }
    }

    // MARK: - AI Deep Search Banner

    private var aiDeepSearchBanner: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                if viewModel.isAISearching {
                    ProgressView()
                        .tint(Color(hex: 0x818CF8))
                        .scaleEffect(0.75)
                }

                Text(viewModel.aiBannerTitle)
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(viewModel.aiErrorMessage != nil ? Color(hex: 0xFCA5A5) : Color(hex: 0xA5B4FC))
                    .lineLimit(1)

                if viewModel.aiFallbackUsed && !viewModel.isAISearching {
                    PMBadge(
                        text: "扩词回退",
                        foregroundColor: Color(hex: 0xFEF3C7),
                        backgroundColor: Color(hex: 0x92400E, opacity: 0.85),
                        borderColor: Color(hex: 0xF59E0B, opacity: 0.65)
                    )
                }

                Spacer(minLength: 4)

                Button {
                    PMHaptics.selection()
                    viewModel.openAIQuickSwitchFromBrowser(router: router)
                } label: {
                    Text("切换方案 ▾")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Color(hex: 0xE0E7FF))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(Color(hex: 0x2A2E5C))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(Color(hex: 0x6366F1), lineWidth: 1)
                        )
                }
                .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))

                Button {
                    PMHaptics.light()
                    viewModel.dismissAIBanner(appState: appState)
                } label: {
                    Text("✕")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(PMColor.textSlate)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                }
                .buttonStyle(.plain)
            }

            if !viewModel.aiBannerBody.isEmpty {
                Text(viewModel.aiBannerBody)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color(hex: 0xEEF2FF))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !viewModel.aiExpandedQueries.isEmpty && !viewModel.isAISearching {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        Text("AI 扩词:")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Color(hex: 0x818CF8))
                        ForEach(viewModel.aiExpandedQueries, id: \.self) { keyword in
                            Text(keyword)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(Color(hex: 0xE0E7FF))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(Color(hex: 0x2A2E5C, opacity: 0.85))
                                )
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(hex: 0x181B38))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color(hex: 0x4F46E5), lineWidth: 1)
        )
    }

    // MARK: - Multi-Select Two-Row Bottom Batch Action Bar

    private var multiSelectBottomBar: some View {
        let selectedCount = viewModel.selectedOrder.count
        let totalBytes = viewModel.selectedTotalBytes
        let sizeSuffix = totalBytes > 0 ? " · 约 \(ByteFormatters.formatBytes(totalBytes))" : ""
        let deletableCount = viewModel.selectedDeletableItems.count

        return VStack(spacing: 8) {
            Rectangle()
                .fill(Color(hex: 0x243045))
                .frame(height: 1.0 / UIScreen.main.scale)

            VStack(spacing: 8) {
                // Header count + Select All / Cancel Multi-Select
                HStack(spacing: 8) {
                    Text("已选择 \(selectedCount) 项\(sizeSuffix)")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Color(hex: 0xE2E8F0))
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    Button {
                        viewModel.toggleSelectAllLoaded()
                    } label: {
                        Text(viewModel.isAllLoadedSelected ? "取消全选" : "全选当前页")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Color(hex: 0x38BDF8))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                    }
                    .buttonStyle(.plain)

                    Button {
                        PMHaptics.light()
                        viewModel.exitMultiSelect(appState: appState)
                    } label: {
                        Text("取消多选")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(PMColor.textSecondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                    }
                    .buttonStyle(.plain)
                }

                // Row 1 (Hero): Batch Download / Batch Image Host (<=50) / Batch WeChat (<=9)
                HStack(spacing: 7) {
                    batchHeroButton(
                        title: selectedCount > 0 ? "⬇️ 下载(\(selectedCount))" : "⬇️ 批量下载",
                        fill: PMColor.accentBlue,
                        border: Color(hex: 0x5AC8FA)
                    ) {
                        viewModel.performBatchDownload(appState: appState, router: router)
                    }

                    batchHeroButton(
                        title: selectedCount > 0 ? "🔗 外链(\(selectedCount))" : "🔗 批量出外链",
                        fill: Color(hex: 0x6366F1),
                        border: Color(hex: 0xA5B4FC)
                    ) {
                        viewModel.performBatchImageHostShare(appState: appState, router: router)
                    }

                    batchHeroButton(
                        title: selectedCount > 0 ? "📤 发微信(\(selectedCount))" : "📤 发微信",
                        fill: PMColor.wechatGreen,
                        border: Color(hex: 0x6EE7B7)
                    ) {
                        viewModel.performBatchWeChatSend(appState: appState, router: router)
                    }
                }

                // Row 2 (Management): Batch Tag / Copy / Move / Two-Step 3.5s Delete
                HStack(spacing: 6) {
                    batchSubtleButton(
                        title: "🏷️ 打标",
                        fill: Color(hex: 0x221D3A),
                        border: Color(hex: 0x6D28D9),
                        foreground: Color(hex: 0xDDD6FE)
                    ) {
                        viewModel.performBatchTag(appState: appState, router: router)
                    }

                    batchSubtleButton(
                        title: "📋 复制",
                        fill: Color(hex: 0x152236),
                        border: Color(hex: 0x2563EB),
                        foreground: Color(hex: 0xBFDBFE)
                    ) {
                        viewModel.performBatchTransfer(action: .copy, appState: appState, router: router)
                    }

                    batchSubtleButton(
                        title: "📦 移动",
                        fill: Color(hex: 0x1B1E3B),
                        border: Color(hex: 0x4F46E5),
                        foreground: Color(hex: 0xC7D2FE)
                    ) {
                        viewModel.performBatchTransfer(action: .move, appState: appState, router: router)
                    }

                    PMTwoStepConfirmButton(
                        title: deletableCount > 0 ? "🗑️ 删除(\(deletableCount))" : "🗑️ 删除",
                        confirmTitle: "确认删(\(deletableCount))?",
                        variant: .standard,
                        timeoutSeconds: 3.5,
                        isDisabled: deletableCount == 0 || viewModel.isBatchDeleting,
                        normalBackgroundColor: Color(hex: 0x32161B),
                        normalForegroundColor: Color(hex: 0xFCA5A5),
                        armedBackgroundColor: PMColor.accentRed
                    ) {
                        viewModel.performBatchDelete(appState: appState)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
        }
        .background(
            Color(hex: 0x0E1320, opacity: 0.96)
                .ignoresSafeArea(edges: .bottom)
        )
        .shadow(color: .black.opacity(0.45), radius: 12, x: 0, y: -3)
    }

    private func batchHeroButton(
        title: String,
        fill: Color,
        border: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            PMHaptics.selection()
            action()
        } label: {
            Text(title)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.82)
                .frame(maxWidth: .infinity)
                .frame(height: 40)
                .background(
                    RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                        .fill(fill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                        .strokeBorder(border.opacity(0.65), lineWidth: 1)
                )
        }
        .buttonStyle(PMPressableButtonStyle(scaleDown: 0.95))
    }

    private func batchSubtleButton(
        title: String,
        fill: Color,
        border: Color,
        foreground: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            PMHaptics.selection()
            action()
        } label: {
            Text(title)
                .font(.system(size: 12.5, weight: .bold))
                .foregroundStyle(foreground)
                .lineLimit(1)
                .minimumScaleFactor(0.82)
                .frame(maxWidth: .infinity)
                .frame(height: 38)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(fill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(border, lineWidth: 1)
                )
        }
        .buttonStyle(PMPressableButtonStyle(scaleDown: 0.95))
    }
}

// MARK: - Folder Multi-Select Overlay (`📁 目录 ▾`)

private struct FolderMultiSelectOverlay: View {
    let folders: [FolderItem]
    @State private var draftSelection: Set<String>
    let onResetAll: () -> Void
    let onConfirm: (Set<String>) -> Void
    let onDismiss: () -> Void

    init(
        folders: [FolderItem],
        initialSelection: Set<String>,
        onResetAll: @escaping () -> Void,
        onConfirm: @escaping (Set<String>) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.folders = folders
        self._draftSelection = State(initialValue: initialSelection)
        self.onResetAll = onResetAll
        self.onConfirm = onConfirm
        self.onDismiss = onDismiss
    }

    var body: some View {
        PMDarkDialogCard(onDismiss: onDismiss) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("限定目录筛选")
                        .font(PMFont.modalTitle)
                        .foregroundStyle(PMColor.textPrimary)
                    Spacer(minLength: 0)
                    Text("已选 \(draftSelection.count) 项")
                        .font(PMFont.caption)
                        .foregroundStyle(PMColor.accentTeal)
                }

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 7) {
                        ForEach(folders) { folder in
                            let isChecked = draftSelection.contains(folder.name)
                            Button {
                                PMHaptics.selection()
                                if isChecked {
                                    draftSelection.remove(folder.name)
                                } else {
                                    draftSelection.insert(folder.name)
                                }
                            } label: {
                                HStack(spacing: 8) {
                                    Text(folder.name)
                                        .font(.system(size: 14, weight: isChecked ? .bold : .regular))
                                        .foregroundStyle(isChecked ? Color.white : PMColor.textSoftWhite)
                                        .lineLimit(1)
                                    Spacer(minLength: 4)
                                    Text("\(folder.count)张")
                                        .font(.system(size: 12))
                                        .foregroundStyle(isChecked ? PMColor.accentTeal : PMColor.textSecondary)
                                    Text(isChecked ? "✓" : "")
                                        .font(.system(size: 12.5, weight: .bold))
                                        .foregroundStyle(.white)
                                        .frame(width: 22, height: 22)
                                        .background(
                                            Circle()
                                                .fill(isChecked ? PMColor.accentBlue : Color(hex: 0x181B24))
                                        )
                                        .overlay(
                                            Circle()
                                                .strokeBorder(
                                                    isChecked ? Color(hex: 0x5AC8FA) : Color(hex: 0x48484A),
                                                    lineWidth: 1
                                                )
                                        )
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(isChecked ? Color(hex: 0x11233A) : PMColor.surfaceInset)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(isChecked ? PMColor.accentBlue : PMColor.divider, lineWidth: 1)
                                )
                            }
                            .buttonStyle(PMPressableButtonStyle(scaleDown: 0.98))
                        }
                    }
                }
                .frame(maxHeight: 320)

                HStack(spacing: 10) {
                    PMFilledButton(
                        "全部目录",
                        backgroundColor: PMColor.secondaryButtonFill,
                        foregroundColor: PMColor.textSoftWhite,
                        borderColor: PMColor.secondaryButtonBorder,
                        height: 44
                    ) {
                        onResetAll()
                    }

                    PMFilledButton("确定筛选", backgroundColor: PMColor.accentBlue, height: 44) {
                        onConfirm(draftSelection)
                    }
                }
            }
        }
    }
}

// MARK: - 6-Option Sort Picker Overlay (`⇅ 排序 ▾`)

private struct SortPickerOverlay: View {
    let activeSort: SortMode
    let onSelect: (SortMode) -> Void
    let onDismiss: () -> Void

    var body: some View {
        PMDarkDialogCard(onDismiss: onDismiss) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("排序方式")
                        .font(PMFont.modalTitle)
                        .foregroundStyle(PMColor.textPrimary)
                    Text("排序与下方「收藏 / 视频 / GIF / 未打标」筛选相互独立，可自由组合")
                        .font(PMFont.caption)
                        .foregroundStyle(PMColor.textSecondary)
                }

                VStack(spacing: 8) {
                    ForEach(SortMode.allCases) { option in
                        let isSelected = option == activeSort
                        Button {
                            PMHaptics.selection()
                            onSelect(option)
                        } label: {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(option.title)
                                        .font(.system(size: 14, weight: .bold))
                                        .foregroundStyle(isSelected ? Color.white : PMColor.textPrimary)
                                    Text(option.subtitle)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(isSelected ? Color(hex: 0x93C5FD) : PMColor.textSecondary)
                                }
                                Spacer(minLength: 4)
                                if isSelected {
                                    Text("✓")
                                        .font(.system(size: 16, weight: .bold))
                                        .foregroundStyle(PMColor.accentBlue)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(
                                RoundedRectangle(cornerRadius: 13, style: .continuous)
                                    .fill(isSelected ? Color(hex: 0x11233A) : PMColor.surfaceInset)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 13, style: .continuous)
                                    .strokeBorder(isSelected ? PMColor.accentBlue : PMColor.divider, lineWidth: 1)
                            )
                        }
                        .buttonStyle(PMPressableButtonStyle(scaleDown: 0.98))
                    }
                }

                PMFilledButton(
                    "取消",
                    backgroundColor: PMColor.secondaryButtonFill,
                    foregroundColor: PMColor.textSoftWhite,
                    borderColor: PMColor.secondaryButtonBorder,
                    height: 42
                ) {
                    onDismiss()
                }
                .padding(.top, 2)
            }
        }
    }
}
