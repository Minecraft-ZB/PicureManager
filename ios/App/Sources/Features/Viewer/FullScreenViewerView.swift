import PictureManagerCore
import SwiftUI
import UIKit

private struct ViewerBottomBarHeightPreferenceKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 {
            value = next
        }
    }
}

/// Layer 3 full-screen immersive media viewer (`#000000` OLED overlay).
///
/// Features:
/// - 120Hz UIKit horizontal paging (`UIPageViewController`) that immediately pauses active videos on drag start
/// - Dispatches static images (`InteractivePhotoView`), GIFs (`AnimatedGIFView`), and videos (`MediaVideoPlayerView`)
/// - Persistent red warning banner for private family photos (`item.isPrivate == true`)
/// - Single-tap chrome toggle, optimistic star toggle with rollback, metadata + tag preview strip
/// - Hero 3-column primary actions (`原图` / `图床外链` / `发微信`) + secondary 4-button management row
/// - 3.5s two-step anti-accidental-delete strictly serialized via `ItemRefByItemId`
public struct FullScreenViewerView: View {
    public let libraryContextId: String?

    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var toastCenter: PMToastCenter

    @State private var items: [PictureItem]
    @State private var currentIndex: Int
    @State private var chromeVisible: Bool = true
    @State private var measuredBottomBarHeight: CGFloat = 210
    @State private var dismissDragProgress: CGFloat = 0
    @State private var isDeleting: Bool = false
    @State private var isTogglingStar: Bool = false
    @State private var knownDeletedKeys: Set<String> = []

    public init(
        items: [PictureItem],
        initialIndex: Int = 0,
        libraryContextId: String? = nil
    ) {
        self.libraryContextId = libraryContextId
        let clamped = items.isEmpty ? 0 : min(items.count - 1, max(0, initialIndex))
        self._items = State(initialValue: items)
        self._currentIndex = State(initialValue: clamped)
    }

    private var currentItem: PictureItem? {
        guard currentIndex >= 0, currentIndex < items.count else { return nil }
        return items[currentIndex]
    }

    private var backgroundOpacity: Double {
        max(0.08, 1.0 - Double(dismissDragProgress) * 0.85)
    }

    private var chromeOpacity: Double {
        guard chromeVisible else { return 0 }
        return max(0.0, 1.0 - Double(dismissDragProgress) * 1.45)
    }

    public var body: some View {
        ZStack {
            PMColor.oledBlack
                .opacity(backgroundOpacity)
                .ignoresSafeArea()

            if !items.isEmpty {
                ViewerHorizontalPagerRepresentable(
                    items: items,
                    currentIndex: $currentIndex,
                    viewerChromeVisible: chromeVisible,
                    viewerBottomBarInset: measuredBottomBarHeight,
                    container: container,
                    appState: appState,
                    router: router,
                    toastCenter: toastCenter,
                    onSingleTap: toggleChrome,
                    onChromeVisibilityRequest: setChromeVisible,
                    onDismissDragProgress: { progress in
                        dismissDragProgress = progress
                    },
                    onSwipeDownDismiss: dismissViewer
                )
                .ignoresSafeArea()
            }

            if let item = currentItem {
                overlayChrome(for: item)
            }
        }
        .statusBarHidden(!chromeVisible)
        .onPreferenceChange(ViewerBottomBarHeightPreferenceKey.self) { height in
            if height > 0 && abs(measuredBottomBarHeight - height) > 1.0 {
                measuredBottomBarHeight = height
            }
        }
        .onAppear {
            knownDeletedKeys = appState.deletedItemKeys
            appState.setViewerOpen(true)
            preloadAdjacentPreviews(around: currentIndex)
        }
        .onDisappear {
            VideoPlaybackCoordinator.shared.stopAll()
            let hasActiveFullScreen = !router.fullScreenStack.isEmpty
            if !hasActiveFullScreen {
                appState.setViewerOpen(false)
            }
        }
        .onChange(of: currentIndex) { newIndex in
            preloadAdjacentPreviews(around: newIndex)
        }
        .onChange(of: appState.viewerMutatedItem) { mutated in
            guard let mutated else { return }
            if let idx = items.firstIndex(where: { $0.uniqueKey == mutated.uniqueKey }) {
                items[idx] = mutated
            }
        }
        .onChange(of: appState.deletedItemKeys) { updatedKeys in
            let newlyDeleted = updatedKeys.subtracting(knownDeletedKeys)
            knownDeletedKeys = updatedKeys
            guard !newlyDeleted.isEmpty else { return }
            removeItemsMatching(uniqueKeys: newlyDeleted)
        }
    }

    // MARK: - Top, Private Banner & Bottom Chrome

    private func overlayChrome(for item: PictureItem) -> some View {
        VStack(spacing: 0) {
            if chromeVisible {
                topBar(for: item)
                    .opacity(chromeOpacity)
                    .transition(.opacity.animation(PMAnimation.viewerChromeFade))
            }

            if item.isPrivate {
                privateWarningBanner
                    .opacity(max(0.0, 1.0 - Double(dismissDragProgress) * 1.3))
            }

            Spacer(minLength: 0)

            if chromeVisible {
                bottomBar(for: item)
                    .background(
                        GeometryReader { geo in
                            Color.clear.preference(
                                key: ViewerBottomBarHeightPreferenceKey.self,
                                value: geo.size.height
                            )
                        }
                    )
                    .opacity(chromeOpacity)
                    .transition(.opacity.animation(PMAnimation.viewerChromeFade))
            }
        }
    }

    private func topBar(for item: PictureItem) -> some View {
        HStack(spacing: 8) {
            Button {
                PMHaptics.light()
                dismissViewer()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 14, weight: .bold))
                    Text("返回")
                        .font(.system(size: 14, weight: .bold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    Capsule(style: .continuous)
                        .fill(PMColor.bgElevated.opacity(0.9))
                )
            }
            .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))

            VStack(alignment: .leading, spacing: 1) {
                Text(headerTitle(for: item))
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(PMColor.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                toggleStar(for: item)
            } label: {
                Text(item.starred ? "⭐" : "☆")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(item.starred ? Color(hex: 0xFDE68A) : PMColor.textSoftWhite)
                    .frame(width: 34, height: 34)
                    .background(
                        Circle()
                            .fill(item.starred ? Color(hex: 0x78350F) : PMColor.bgElevated.opacity(0.9))
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(
                                item.starred ? Color(hex: 0xF59E0B) : PMColor.divider,
                                lineWidth: 1
                            )
                    )
            }
            .buttonStyle(PMPressableButtonStyle(scaleDown: 0.92))
            .disabled(isTogglingStar)
            .accessibilityLabel(item.starred ? "取消收藏" : "收藏")

            Button {
                PMHaptics.selection()
                router.present(.itemDetail(item: item))
            } label: {
                Text("ⓘ")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(PMColor.textSoftWhite)
                    .frame(width: 34, height: 34)
                    .background(
                        Circle()
                            .fill(PMColor.bgElevated.opacity(0.9))
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(PMColor.divider, lineWidth: 1)
                    )
            }
            .buttonStyle(PMPressableButtonStyle(scaleDown: 0.92))
            .accessibilityLabel("媒体详情")
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .background(
            PMColor.viewerTopBar
                .ignoresSafeArea(edges: .top)
        )
    }

    /// Always visible whenever `currentItem.isPrivate == true`, preventing accidental dispatch to customers.
    private var privateWarningBanner: some View {
        HStack(spacing: 6) {
            Text("⚠️ 私密家庭照片 · 请确认不是发给客户！")
                .font(.system(size: 12.5, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(hex: 0x991B1B, opacity: 0.94))
        .overlay(
            Rectangle()
                .frame(height: 1)
                .foregroundStyle(Color(hex: 0xFCA5A5, opacity: 0.55)),
            alignment: .bottom
        )
    }

    private func bottomBar(for item: PictureItem) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            metadataStrip(for: item)

            // Hero 3-column primary action row
            HStack(spacing: 8) {
                heroActionButton(
                    title: downloadButtonLabel(for: item),
                    background: PMColor.accentBlue,
                    border: PMColor.accentTeal.opacity(0.35)
                ) {
                    router.present(.downloadAlbum(items: [item]))
                }

                heroActionButton(
                    title: "🔗 图床外链",
                    background: PMColor.accentIndigo,
                    border: Color(hex: 0x818CF8, opacity: 0.45)
                ) {
                    router.present(.imageHostShare(items: [item]))
                }

                heroActionButton(
                    title: "📤 发微信",
                    background: PMColor.wechatGreenDark,
                    border: PMColor.speedEmerald.opacity(0.55)
                ) {
                    router.present(.wechatSend(items: [item]))
                }
            }

            // Secondary 4-button management row
            HStack(spacing: 8) {
                secondaryActionButton(title: "🏷️ 标签") {
                    if appState.isStaff {
                        toastCenter.showWarning("当前为客服只读模式，无法修改标签")
                    } else {
                        router.present(.tagEditor(item: item))
                    }
                }

                secondaryActionButton(title: "📋 复制") {
                    if appState.isStaff {
                        toastCenter.showWarning("当前为客服只读模式，无法跨图库复制")
                    } else {
                        router.present(.transfer(items: [item], action: .copy))
                    }
                }

                secondaryActionButton(title: "📦 移动") {
                    if appState.isStaff {
                        toastCenter.showWarning("当前为客服只读模式，无法移动图片")
                    } else {
                        router.present(.transfer(items: [item], action: .move))
                    }
                }

                PMTwoStepConfirmButton(
                    title: "🗑️ 删除",
                    confirmTitle: "确认删除",
                    variant: .standard,
                    timeoutSeconds: 3.5,
                    isDisabled: !canDelete(item) || isDeleting,
                    normalBackgroundColor: Color(hex: 0x32161B),
                    normalForegroundColor: Color(hex: 0xFCA5A5),
                    armedBackgroundColor: PMColor.accentRed
                ) {
                    performDelete(item: item)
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
        .overlay(
            Rectangle()
                .frame(height: 1)
                .foregroundStyle(PMColor.divider),
            alignment: .top
        )
    }

    private func metadataStrip(for item: PictureItem) -> some View {
        let metaLine = buildMetadataLine(for: item)
        let manualTags = item.userTags
        let blockedSet = Set(item.blockedTags)
        let aiTags = ViewerUtilities.extractRawAITags(from: item, includeBlocked: false)
            .filter { !blockedSet.contains($0) && !manualTags.contains($0) }
            .prefix(8)

        return VStack(alignment: .leading, spacing: 6) {
            Text(metaLine)
                .font(PMFont.caption)
                .foregroundStyle(PMColor.textSlate)
                .lineLimit(2)

            if !manualTags.isEmpty || !aiTags.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(manualTags, id: \.self) { tag in
                            Text(tag)
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(Color(hex: 0xE0F2FE))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(Color(hex: 0x123055))
                                )
                                .overlay(
                                    Capsule(style: .continuous)
                                        .strokeBorder(PMColor.accentBlue.opacity(0.65), lineWidth: 0.8)
                                )
                        }
                        ForEach(Array(aiTags), id: \.self) { tag in
                            Text(tag)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(PMColor.textSlate)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(PMColor.bgElevated.opacity(0.9))
                                )
                                .overlay(
                                    Capsule(style: .continuous)
                                        .strokeBorder(PMColor.divider, lineWidth: 0.8)
                                )
                        }
                    }
                }
            }
        }
    }

    private func heroActionButton(
        title: String,
        background: Color,
        border: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            PMHaptics.selection()
            action()
        } label: {
            Text(title)
                .font(.system(size: 13.5, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(
                    RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                        .fill(background)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                        .strokeBorder(border, lineWidth: 1)
                )
        }
        .buttonStyle(PMPressableButtonStyle(scaleDown: 0.96))
    }

    private func secondaryActionButton(
        title: String,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            PMHaptics.selection()
            action()
        } label: {
            Text(title)
                .font(PMFont.buttonCompact)
                .foregroundStyle(PMColor.textSoftWhite)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity)
                .frame(height: 38)
                .background(
                    RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                        .fill(PMColor.secondaryButtonFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                        .strokeBorder(PMColor.secondaryButtonBorder, lineWidth: 1)
                )
        }
        .buttonStyle(PMPressableButtonStyle(scaleDown: 0.95))
    }

    // MARK: - Actions

    private func toggleChrome() {
        setChromeVisible(!chromeVisible)
    }

    private func setChromeVisible(_ visible: Bool) {
        guard chromeVisible != visible else { return }
        withAnimation(PMAnimation.viewerChromeFade) {
            chromeVisible = visible
        }
    }

    private func dismissViewer() {
        VideoPlaybackCoordinator.shared.stopAll()
        router.dismissFullScreen()
        if router.fullScreenStack.isEmpty {
            appState.setViewerOpen(false)
        }
    }

    private func resolvedLibraryId(for item: PictureItem) -> String {
        if !item.libraryId.isEmpty {
            return item.libraryId
        }
        return libraryContextId ?? ""
    }

    private func canDelete(_ item: PictureItem) -> Bool {
        item.canDelete && !resolvedLibraryId(for: item).isEmpty && !appState.isStaff
    }

    private func toggleStar(for item: PictureItem) {
        if appState.isStaff {
            toastCenter.showWarning("当前为客服只读模式，无法修改收藏")
            return
        }
        let libId = resolvedLibraryId(for: item)
        guard !libId.isEmpty else {
            toastCenter.showWarning("缺少图库标识，无法收藏")
            return
        }
        guard let idx = items.firstIndex(where: { $0.uniqueKey == item.uniqueKey }) else { return }

        let previousItem = items[idx]
        let nextStarred = !previousItem.starred
        let optimistic = previousItem.withStarred(nextStarred)
        items[idx] = optimistic
        appState.notifyItemMutated(optimistic)
        PMHaptics.selection()

        isTogglingStar = true
        Task {
            defer { isTogglingStar = false }
            let (serverUrl, token) = await container.currentCredentials()
            do {
                let result = try await container.apiClient.setItemStarred(
                    serverUrl: serverUrl,
                    token: token,
                    item: ItemRefById(libraryId: libId, id: item.id),
                    starred: nextStarred
                )
                let finalItem = result.item ?? optimistic
                if let curIdx = items.firstIndex(where: { $0.uniqueKey == item.uniqueKey }) {
                    items[curIdx] = finalItem
                }
                appState.notifyItemMutated(finalItem)
                toastCenter.showSuccess(
                    nextStarred ? "⭐ 已收藏置顶（搜索优先展示）" : "已取消收藏"
                )
            } catch {
                if let curIdx = items.firstIndex(where: { $0.uniqueKey == item.uniqueKey }) {
                    items[curIdx] = previousItem
                }
                appState.notifyItemMutated(previousItem)
                PMHaptics.error()
                toastCenter.showError("收藏操作失败：\(error.localizedDescription)")
            }
        }
    }

    private func performDelete(item: PictureItem) {
        let libId = resolvedLibraryId(for: item)
        guard !libId.isEmpty else {
            toastCenter.showWarning("缺少图库标识，无法删除")
            return
        }

        isDeleting = true
        Task {
            defer { isDeleting = false }
            let (serverUrl, token) = await container.currentCredentials()
            do {
                // Strictly serialize `item_id` via `ItemRefByItemId` for `/api/items/delete`.
                let ref = ItemRefByItemId(libraryId: libId, itemId: item.id)
                let result = try await container.apiClient.deleteItemsBatch(
                    serverUrl: serverUrl,
                    token: token,
                    items: [ref]
                )
                guard result.ok || result.deleted > 0 else {
                    let msg = result.error.isEmpty ? "删除失败" : result.error
                    toastCenter.showError(msg)
                    return
                }

                VideoPlaybackCoordinator.shared.stopAll()
                let deletedKey = item.uniqueKey
                knownDeletedKeys.insert(deletedKey)
                appState.notifyItemsDeleted(uniqueKeys: [deletedKey])
                toastCenter.showSuccess("🗑️ 已移入 \(result.retentionDays) 天回收站")
                removeItemsMatching(uniqueKeys: [deletedKey])
            } catch {
                PMHaptics.error()
                toastCenter.showError("删除失败：\(error.localizedDescription)")
            }
        }
    }

    private func removeItemsMatching(uniqueKeys: Set<String>) {
        let beforeCount = items.count
        items.removeAll { uniqueKeys.contains($0.uniqueKey) }
        guard items.count < beforeCount else { return }

        if items.isEmpty {
            dismissViewer()
        } else {
            currentIndex = min(currentIndex, items.count - 1)
        }
    }

    // MARK: - Formatting & Preloading

    private func headerTitle(for item: PictureItem) -> String {
        let kindPrefix: String
        if item.isGif {
            kindPrefix = "[GIF] "
        } else if item.isVideo {
            kindPrefix = "[视频] "
        } else {
            kindPrefix = ""
        }
        return "(\(currentIndex + 1)/\(items.count)) \(kindPrefix)\(item.displayTitle())"
    }

    private func downloadButtonLabel(for item: PictureItem) -> String {
        if item.isVideo {
            return "⬇️ 原视频"
        }
        if item.isGif {
            return "⬇️ 原 GIF"
        }
        return "⬇️ 原图"
    }

    private func buildMetadataLine(for item: PictureItem) -> String {
        var parts: [String] = []
        let libName = item.libraryName.isEmpty
            ? (appState.libraries.first(where: { $0.id == resolvedLibraryId(for: item) })?.name ?? "图库")
            : item.libraryName
        parts.append(libName)

        if item.width > 0 && item.height > 0 {
            parts.append("\(item.width)×\(item.height)")
        }

        let sizeStr = item.formatSize()
        if !sizeStr.isEmpty {
            parts.append(sizeStr)
        }

        let extStr = item.ext.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if !extStr.isEmpty {
            parts.append(extStr)
        }

        if !item.cap.isEmpty {
            parts.append(item.cap)
        } else if item.takenAtMs > 0 {
            let formattedDate = ViewerUtilities.formatTimestampMs(item.takenAtMs)
            if !formattedDate.isEmpty {
                parts.append(formattedDate)
            }
        }

        return parts.joined(separator: " · ")
    }

    private func preloadAdjacentPreviews(around index: Int) {
        let candidates = [index - 1, index + 1].filter { $0 >= 0 && $0 < items.count }
        let adjacentStaticItems = candidates
            .map { items[$0] }
            .filter { !$0.isVideo && !$0.isGif }
        guard !adjacentStaticItems.isEmpty else { return }

        let loader = container.remoteImageLoader
        Task(priority: .utility) {
            for item in adjacentStaticItems {
                let targetURL = item.previewUrl.isEmpty ? item.originalUrl : item.previewUrl
                guard !targetURL.isEmpty else { continue }
                _ = try? await loader.loadPreview(
                    url: targetURL,
                    cacheKey: ViewerUtilities.previewCacheKey(for: item),
                    maxPixelSize: ImageDownsampler.previewMaxPixelSize
                )
            }
        }
    }
}

// MARK: - Static Photo Page (Thumbnail Placeholder -> 2048px HD Preview Upgrade)

private struct ViewerStaticPhotoPageView: View {
    let item: PictureItem
    let onSingleTap: () -> Void
    let onDismissDragProgress: (CGFloat) -> Void
    let onSwipeDownDismiss: () -> Void

    @EnvironmentObject private var container: AppContainer

    @State private var displayImage: UIImage?
    @State private var isLoadingPreview = false
    @State private var loadError: String?

    var body: some View {
        ZStack {
            InteractivePhotoView(
                image: displayImage,
                contentKey: item.uniqueKey,
                onSingleTap: onSingleTap,
                onDismissDragProgress: onDismissDragProgress,
                onSwipeDownDismiss: onSwipeDownDismiss
            )
            .ignoresSafeArea()

            if displayImage == nil && isLoadingPreview {
                VStack(spacing: 8) {
                    ProgressView()
                        .tint(PMColor.accentTeal)
                    Text(item.hotPresent ? "加载高清图..." : "☁️ 正在从云盘拉取...")
                        .font(PMFont.caption)
                        .foregroundStyle(PMColor.textSoftWhite)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(
                    RoundedRectangle(cornerRadius: PMRadius.album, style: .continuous)
                        .fill(PMColor.videoControlsBar)
                )
                .allowsHitTesting(false)
            } else if displayImage == nil, let loadError {
                VStack(spacing: 8) {
                    Image(systemName: "photo")
                        .font(.system(size: 28))
                        .foregroundStyle(PMColor.textMuted)
                    Text(loadError)
                        .font(PMFont.caption)
                        .foregroundStyle(PMColor.textSecondary)
                        .multilineTextAlignment(.center)
                }
                .padding(16)
            }
        }
        .task(id: item.uniqueKey) {
            await loadStaticPhotoPipeline()
        }
    }

    @MainActor
    private func loadStaticPhotoPipeline() async {
        loadError = nil
        let loader = container.remoteImageLoader
        let previewKey = ViewerUtilities.previewCacheKey(for: item)
        let thumbKey = ViewerUtilities.thumbnailCacheKey(for: item)

        // Fast synchronous RAM hit for 2048px HD preview
        if let cachedPreview = loader.cachedImage(cacheKey: previewKey, category: .preview) {
            displayImage = cachedPreview
            isLoadingPreview = false
            return
        }

        // Instant synchronous RAM placeholder from thumbnail
        if let cachedThumb = loader.cachedImage(cacheKey: thumbKey, category: .thumbnail) {
            displayImage = cachedThumb
        } else {
            displayImage = nil
            if !item.thumbUrl.isEmpty {
                if let loadedThumb = try? await loader.loadThumb(
                    url: item.thumbUrl,
                    cacheKey: thumbKey,
                    maxPixelSize: 512
                ) {
                    guard !Task.isCancelled else { return }
                    if displayImage == nil {
                        displayImage = loadedThumb
                    }
                }
            }
        }

        // Upgrade asynchronously to 2048px previewUrl (falling back to originalUrl)
        let targetURL = item.previewUrl.isEmpty ? item.originalUrl : item.previewUrl
        guard !targetURL.isEmpty else {
            if displayImage == nil {
                loadError = "暂无可用预览地址"
            }
            return
        }

        isLoadingPreview = true
        defer { isLoadingPreview = false }

        do {
            let hdImage = try await loader.loadPreview(
                url: targetURL,
                cacheKey: previewKey,
                maxPixelSize: ImageDownsampler.previewMaxPixelSize
            )
            guard !Task.isCancelled else { return }
            displayImage = hdImage
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            if displayImage == nil {
                loadError = "图片加载失败：\(error.localizedDescription)"
            }
        }
    }
}

// MARK: - 120Hz UIPageViewController Horizontal Pager with Immediate Drag-Start Video Pause

private struct ViewerPageRenderSnapshot: Equatable {
    let pageIndex: Int
    let item: PictureItem
    let viewerChromeVisible: Bool
    let viewerBottomBarInset: Int
    let isActivePage: Bool
}

private struct ViewerHorizontalPagerRepresentable: UIViewControllerRepresentable {
    let items: [PictureItem]
    @Binding var currentIndex: Int
    let viewerChromeVisible: Bool
    let viewerBottomBarInset: CGFloat
    let container: AppContainer
    let appState: AppState
    let router: AppRouter
    let toastCenter: PMToastCenter
    let onSingleTap: () -> Void
    let onChromeVisibilityRequest: (Bool) -> Void
    let onDismissDragProgress: (CGFloat) -> Void
    let onSwipeDownDismiss: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIViewController(context: Context) -> UIPageViewController {
        let controller = UIPageViewController(
            transitionStyle: .scroll,
            navigationOrientation: .horizontal,
            options: [.interPageSpacing: 20]
        )
        controller.view.backgroundColor = .clear
        controller.dataSource = context.coordinator
        controller.delegate = context.coordinator

        let initialPage = context.coordinator.makePageController(at: currentIndex)
        if let initialPage {
            controller.setViewControllers([initialPage], direction: .forward, animated: false)
        }
        context.coordinator.lastSyncedKeys = items.map(\.uniqueKey)
        context.coordinator.lastDisplayedIndex = currentIndex
        return controller
    }

    func updateUIViewController(_ uiViewController: UIPageViewController, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self

        let currentKeys = items.map(\.uniqueKey)
        let listStructureChanged = currentKeys != coordinator.lastSyncedKeys
        let safeIndex = items.isEmpty ? 0 : min(items.count - 1, max(0, currentIndex))

        if listStructureChanged || safeIndex != coordinator.lastDisplayedIndex {
            coordinator.lastSyncedKeys = currentKeys
            coordinator.lastDisplayedIndex = safeIndex
            if let page = coordinator.makePageController(at: safeIndex) {
                uiViewController.setViewControllers([page], direction: .forward, animated: false)
            }
        } else if let visiblePage = uiViewController.viewControllers?.first as? ViewerIndexedHostingController,
                  visiblePage.pageIndex == safeIndex,
                  safeIndex < items.count {
            let nextSnapshot = coordinator.makeRenderSnapshot(at: safeIndex, isActive: true)
            if visiblePage.lastRenderedSnapshot != nextSnapshot {
                visiblePage.lastRenderedSnapshot = nextSnapshot
                visiblePage.rootView = coordinator.makePageRootView(at: safeIndex, isActive: true)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
        var parent: ViewerHorizontalPagerRepresentable
        var lastSyncedKeys: [String] = []
        var lastDisplayedIndex: Int = -1
        private var pausedVideoItemKeyForSwipe: String?

        init(parent: ViewerHorizontalPagerRepresentable) {
            self.parent = parent
        }

        func makeRenderSnapshot(at index: Int, isActive: Bool) -> ViewerPageRenderSnapshot {
            ViewerPageRenderSnapshot(
                pageIndex: index,
                item: parent.items[index],
                viewerChromeVisible: parent.viewerChromeVisible,
                viewerBottomBarInset: Int(parent.viewerBottomBarInset.rounded()),
                isActivePage: isActive
            )
        }

        func makePageController(at index: Int) -> ViewerIndexedHostingController? {
            guard index >= 0, index < parent.items.count else { return nil }
            let isActive = (index == parent.currentIndex)
            let snapshot = makeRenderSnapshot(at: index, isActive: isActive)
            let rootView = makePageRootView(at: index, isActive: isActive)
            return ViewerIndexedHostingController(
                pageIndex: index,
                rootView: rootView,
                renderedSnapshot: snapshot
            )
        }

        func makePageRootView(at index: Int, isActive: Bool) -> AnyView {
            let item = parent.items[index]
            let content: AnyView
            if item.isVideo {
                content = AnyView(
                    MediaVideoPlayerView(
                        item: item,
                        isActivePage: isActive,
                        viewerChromeVisible: parent.viewerChromeVisible,
                        viewerBottomBarInset: parent.viewerBottomBarInset,
                        autoPlayWhenActive: true,
                        onSingleTap: parent.onSingleTap,
                        onChromeVisibilityRequest: parent.onChromeVisibilityRequest,
                        onDismissDragProgress: parent.onDismissDragProgress,
                        onSwipeDownDismiss: parent.onSwipeDownDismiss
                    )
                )
            } else if item.isGif {
                content = AnyView(
                    AnimatedGIFView(
                        item: item,
                        isActivePage: isActive,
                        onSingleTap: parent.onSingleTap,
                        onDismissDragProgress: parent.onDismissDragProgress,
                        onSwipeDownDismiss: parent.onSwipeDownDismiss
                    )
                )
            } else {
                content = AnyView(
                    ViewerStaticPhotoPageView(
                        item: item,
                        onSingleTap: parent.onSingleTap,
                        onDismissDragProgress: parent.onDismissDragProgress,
                        onSwipeDownDismiss: parent.onSwipeDownDismiss
                    )
                )
            }

            return AnyView(
                content
                    .environmentObject(parent.container)
                    .environmentObject(parent.appState)
                    .environmentObject(parent.router)
                    .environmentObject(parent.toastCenter)
                    .environment(\.remoteImageLoader, parent.container.remoteImageLoader)
            )
        }

        // MARK: - UIPageViewControllerDataSource

        func pageViewController(
            _ pageViewController: UIPageViewController,
            viewControllerBefore viewController: UIViewController
        ) -> UIViewController? {
            _ = pageViewController
            guard let indexed = viewController as? ViewerIndexedHostingController else { return nil }
            return makePageController(at: indexed.pageIndex - 1)
        }

        func pageViewController(
            _ pageViewController: UIPageViewController,
            viewControllerAfter viewController: UIViewController
        ) -> UIViewController? {
            _ = pageViewController
            guard let indexed = viewController as? ViewerIndexedHostingController else { return nil }
            return makePageController(at: indexed.pageIndex + 1)
        }

        // MARK: - UIPageViewControllerDelegate

        func pageViewController(
            _ pageViewController: UIPageViewController,
            willTransitionTo pendingViewControllers: [UIViewController]
        ) {
            _ = pendingViewControllers
            if let visible = pageViewController.viewControllers?.first as? ViewerIndexedHostingController,
               visible.pageIndex >= 0,
               visible.pageIndex < parent.items.count {
                let currentKey = parent.items[visible.pageIndex].uniqueKey
                pausedVideoItemKeyForSwipe = ViewerActiveVideoBridge.shared.isActivelyPlayingOrBuffering(itemKey: currentKey)
                    ? currentKey
                    : nil
            } else {
                pausedVideoItemKeyForSwipe = nil
            }
            // Immediately pause any active video the moment horizontal dragging begins.
            VideoPlaybackCoordinator.shared.pauseAll()
        }

        func pageViewController(
            _ pageViewController: UIPageViewController,
            didFinishAnimating finished: Bool,
            previousViewControllers: [UIViewController],
            transitionCompleted completed: Bool
        ) {
            _ = (finished, previousViewControllers)
            if !completed {
                if let keyToResume = pausedVideoItemKeyForSwipe {
                    pausedVideoItemKeyForSwipe = nil
                    ViewerActiveVideoBridge.shared.resumeAfterSwipeCancel(itemKey: keyToResume)
                }
                return
            }

            pausedVideoItemKeyForSwipe = nil
            guard let visible = pageViewController.viewControllers?.first as? ViewerIndexedHostingController,
                  visible.pageIndex >= 0,
                  visible.pageIndex < parent.items.count else {
                return
            }
            VideoPlaybackCoordinator.shared.stopAll()
            lastDisplayedIndex = visible.pageIndex
            if parent.currentIndex != visible.pageIndex {
                parent.currentIndex = visible.pageIndex
            }
            let nextSnapshot = makeRenderSnapshot(at: visible.pageIndex, isActive: true)
            if visible.lastRenderedSnapshot != nextSnapshot {
                visible.lastRenderedSnapshot = nextSnapshot
                visible.rootView = makePageRootView(at: visible.pageIndex, isActive: true)
            }
        }
    }
}

private final class ViewerIndexedHostingController: UIHostingController<AnyView> {
    let pageIndex: Int
    var lastRenderedSnapshot: ViewerPageRenderSnapshot?

    init(pageIndex: Int, rootView: AnyView, renderedSnapshot: ViewerPageRenderSnapshot) {
        self.pageIndex = pageIndex
        self.lastRenderedSnapshot = renderedSnapshot
        super.init(rootView: rootView)
        view.backgroundColor = .clear
    }

    @available(*, unavailable)
    @MainActor dynamic required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
