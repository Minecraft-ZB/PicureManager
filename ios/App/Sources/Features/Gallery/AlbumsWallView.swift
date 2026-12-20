import PictureManagerCore
import SwiftUI
import UIKit

/// Strictly limits Layer 1 album cover collage thumbnail fetches to 2 concurrent downloads
/// so opening a wall of 2x2 collages never floods the network or decode pipeline.
private actor AlbumCoverFetchLimiter {
    static let shared = AlbumCoverFetchLimiter(limit: 2)

    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, any Error>
    }

    private let limit: Int
    private var running = 0
    private var waiters: [Waiter] = []

    init(limit: Int) {
        self.limit = max(1, limit)
    }

    func run<T: Sendable>(
        operation: @Sendable () async throws -> T
    ) async throws -> T {
        try await acquire()
        defer { release() }
        return try await operation()
    }

    private func acquire() async throws {
        try Task.checkCancellation()
        if running < limit {
            running += 1
            return
        }
        let waiterID = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if running < limit {
                    running += 1
                    continuation.resume()
                } else {
                    waiters.append(Waiter(id: waiterID, continuation: continuation))
                }
            }
        } onCancel: {
            Task {
                await self.cancelWaiter(id: waiterID)
            }
        }
    }

    private func cancelWaiter(id: UUID) {
        if let idx = waiters.firstIndex(where: { $0.id == id }) {
            let waiter = waiters.remove(at: idx)
            waiter.continuation.resume(throwing: CancellationError())
        }
    }

    private func release() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.continuation.resume()
            return
        }
        running = max(0, running - 1)
    }
}

/// Layer 1: Album Cover Wall with global search, AI deep search (tap / long-press switch),
/// quick actions (30-day Trash & Create Library), and 2-column cover/2x2 collage cards.
public struct AlbumsWallView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var router: AppRouter
    @ObservedObject public var viewModel: GalleryViewModel

    @State private var isAIButtonPressed = false

    private let gridColumns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
    ]

    public init(viewModel: GalleryViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerSection
            globalSearchBar
            quickActionsRow

            ScrollView(showsIndicators: false) {
                contentBody
                    .padding(.horizontal, 14)
                    .padding(.top, 4)
                    .padding(.bottom, PMSpacing.dockHeight + 28)
            }
            .refreshable {
                await viewModel.refreshLibraries(appState: appState, showErrorToast: true)
            }
        }
        .background(PMColor.bgCanvas.ignoresSafeArea())
    }

    // MARK: - Top Header

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("图库")
                .font(PMFont.galleryTitle)
                .tracking(-0.4)
                .foregroundStyle(PMColor.textPrimary)

            Text(headerSubtitle)
                .font(PMFont.subtitle)
                .foregroundStyle(PMColor.textSecondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    private var headerSubtitle: String {
        if !appState.isConfigured {
            return "请先在「设置」登录邮箱图库账号"
        }
        if let err = viewModel.albumsErrorMessage, appState.libraries.isEmpty {
            return "加载失败：\(err)"
        }
        if viewModel.isRefreshingLibraries && appState.libraries.isEmpty {
            return "正在加载图库封面..."
        }
        let enabledCount = appState.libraries.filter(\.enabled).count
        let uploadCount = appState.libraries.filter(\.isUploadTarget).count
        return "\(appState.libraries.count) 个图库 · 搜图 \(enabledCount) · 上传 \(uploadCount)"
    }

    // MARK: - Global Search + ✨ AI Bar

    private var globalSearchBar: some View {
        HStack(spacing: 6) {
            TextField(
                "",
                text: $viewModel.globalSearchText,
                prompt: Text("🔍 搜关键词，或输入描述点 ✨ AI").foregroundColor(Color(hex: 0x64748B))
            )
            .font(.system(size: 13.5))
            .foregroundStyle(PMColor.textPrimary)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.search)
            .onSubmit {
                viewModel.openGlobalSearch(query: viewModel.globalSearchText, appState: appState)
            }

            if !viewModel.globalSearchText.isEmpty {
                Button {
                    PMHaptics.light()
                    viewModel.globalSearchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(PMColor.textSlate)
                }
                .buttonStyle(.plain)
            }

            Button {
                PMHaptics.selection()
                viewModel.openGlobalSearch(query: viewModel.globalSearchText, appState: appState)
            } label: {
                Text("搜索")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color(hex: 0x0284C7))
                    )
            }
            .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))

            Text("✨ AI")
                .font(.system(size: 12.5, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    Capsule(style: .continuous)
                        .fill(Color(hex: 0x4F46E5))
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(Color(hex: 0x818CF8), lineWidth: 1)
                )
                .scaleEffect(isAIButtonPressed ? 0.94 : 1.0)
                .opacity(isAIButtonPressed ? 0.88 : 1.0)
                .animation(PMAnimation.pressDown, value: isAIButtonPressed)
                .contentShape(Capsule())
                .onTapGesture {
                    PMHaptics.selection()
                    viewModel.openGlobalAISearch(
                        query: viewModel.globalSearchText,
                        appState: appState,
                        router: router
                    )
                }
                .onLongPressGesture(
                    minimumDuration: 0.45,
                    pressing: { pressing in
                        isAIButtonPressed = pressing
                    },
                    perform: {
                        PMHaptics.medium()
                        router.present(.aiQuickSwitch)
                    }
                )
                .accessibilityLabel("AI 深度搜图")
                .accessibilityHint("短按用当前方案深度搜图，长按切换 AI 方案")
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: PMRadius.album, style: .continuous)
                .fill(PMColor.bgCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: PMRadius.album, style: .continuous)
                .strokeBorder(PMColor.border, lineWidth: 1)
        )
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
    }

    // MARK: - Quick Action Row (Trash & Create Library)

    private var quickActionsRow: some View {
        HStack(spacing: 8) {
            if !appState.isStaff {
                let trashLabel = appState.trashCount > 0 ? "🗑️ 回收站(\(appState.trashCount))" : "🗑️ 回收站"
                let hasTrash = appState.trashCount > 0

                Button {
                    PMHaptics.selection()
                    if !appState.isConfigured {
                        appState.toastCenter.showWarning("请先配置并登录账号后再查看回收站")
                        return
                    }
                    router.present(.trash)
                } label: {
                    Text(trashLabel)
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundStyle(hasTrash ? Color.white : PMColor.textSoftWhite)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(
                            Capsule(style: .continuous)
                                .fill(hasTrash ? PMColor.trashAmberBg : PMColor.bgElevated)
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(hasTrash ? PMColor.trashAmberBorder : Color(hex: 0x2E3240), lineWidth: 1)
                        )
                }
                .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))
            }

            if !appState.isStaff {
                Button {
                    PMHaptics.selection()
                    if !appState.isConfigured {
                        appState.toastCenter.showWarning("请先在「设置」登录邮箱账号")
                        return
                    }
                    router.present(.libraryEditor(library: nil))
                } label: {
                    Text("＋ 新建")
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 7)
                        .background(
                            Capsule(style: .continuous)
                                .fill(PMColor.accentBlue)
                        )
                }
                .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))
            }

            Spacer(minLength: 0)

            Text("下拉刷新")
                .font(.system(size: 11))
                .foregroundStyle(PMColor.textMuted)
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
    }

    // MARK: - Cover Wall Body

    @ViewBuilder
    private var contentBody: some View {
        if !appState.isConfigured {
            PMDarkCard {
                VStack(spacing: 12) {
                    Text("🖼️ 尚未连接图库账号")
                        .font(PMFont.rowTitle)
                        .foregroundStyle(PMColor.textPrimary)
                    Text("请先前往「设置」登录或配置服务器，即可浏览所有云端图库与原图。")
                        .font(PMFont.subtitle)
                        .foregroundStyle(PMColor.textSecondary)
                        .multilineTextAlignment(.center)
                    PMFilledButton("前往设置登录", backgroundColor: PMColor.accentBlue, height: 42) {
                        appState.selectTab(.settings)
                    }
                    .frame(maxWidth: 200)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
            }
            .padding(.top, 20)
        } else if viewModel.isRefreshingLibraries && appState.libraries.isEmpty {
            VStack(spacing: 12) {
                ProgressView()
                    .tint(PMColor.accentBlue)
                Text("正在加载图库封面...")
                    .font(PMFont.subtitle)
                    .foregroundStyle(PMColor.textSecondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 80)
        } else if appState.libraries.isEmpty {
            VStack(spacing: 10) {
                Text("🖼️")
                    .font(.system(size: 36))
                Text(appState.isStaff ? "暂无可访问的图库" : "暂无图片仓库，点击上方「＋ 新建」创建一个吧")
                    .font(PMFont.body)
                    .foregroundStyle(PMColor.textSlate)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 80)
        } else {
            LazyVGrid(columns: gridColumns, spacing: 12) {
                ForEach(appState.libraries) { library in
                    AlbumCoverCardView(
                        library: library,
                        onOpen: {
                            PMHaptics.selection()
                            viewModel.openAlbum(library, appState: appState)
                        },
                        onOpenSettings: {
                            PMHaptics.selection()
                            router.present(.libraryEditor(library: library))
                        }
                    )
                }
            }
        }
    }
}

// MARK: - Album Cover Card (0 placeholder / 1-3 single / >=4 2x2 Collage)

private struct AlbumCoverCardView: View {
    let library: LibraryInfo
    let onOpen: () -> Void
    let onOpenSettings: () -> Void

    private var isPrivateLibrary: Bool {
        library.kind == "legacy_private" || library.id == "lib_legacy_private"
    }

    /// 5-color status border matching Android `GalleryTabController.kt`:
    /// Private Red / Both Sky Blue / Search-Only Green / Upload-Only Indigo / Inactive Gray.
    private var statusBorderColor: Color {
        if isPrivateLibrary {
            return PMColor.accentRed
        }
        if library.enabled && library.isUploadTarget {
            return PMColor.albumBorderBoth
        }
        if library.enabled {
            return PMColor.albumBorderSearchOnly
        }
        if library.isUploadTarget {
            return PMColor.albumBorderUploadOnly
        }
        return PMColor.albumBorderInactive
    }

    private var footerMetaText: String {
        var parts: [String] = []
        if !library.isOwner {
            let shortOwner = library.ownerEmail.split(separator: "@").first.map(String.init) ?? library.ownerEmail
            if !shortOwner.isEmpty {
                parts.append("共享自 \(shortOwner)")
            }
        } else if !library.shares.isEmpty {
            parts.append("已分享\(library.shares.count)人")
        }
        if !library.shareable {
            parts.append("🔒禁分享")
        }
        parts.append(library.resolvedTagProfile.shortBadgeLabel)
        if !library.autoSuggestEnabled {
            parts.append("联想关")
        }
        if !library.enabled && !library.isUploadTarget {
            parts.append("未勾选搜图/上传")
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            coverArea
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .clipped()

            VStack(alignment: .leading, spacing: 3) {
                Text(library.name)
                    .font(PMFont.rowTitleCompact)
                    .foregroundStyle(Color(hex: 0xF1F5F9))
                    .lineLimit(1)

                Text(footerMetaText)
                    .font(PMFont.caption)
                    .foregroundStyle(PMColor.textSlate)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.top, 9)
            .padding(.bottom, 10)
        }
        .background(PMColor.albumCardSurface)
        .clipShape(RoundedRectangle(cornerRadius: PMRadius.album, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: PMRadius.album, style: .continuous)
                .strokeBorder(statusBorderColor, lineWidth: 1.2)
        )
        .contentShape(RoundedRectangle(cornerRadius: PMRadius.album, style: .continuous))
        .onTapGesture {
            onOpen()
        }
    }

    private var coverArea: some View {
        ZStack {
            Color(hex: 0x0D131E)

            if library.coverUrls.isEmpty {
                VStack(spacing: 5) {
                    Text("🖼️")
                        .font(.system(size: 30))
                    Text("空图库 · 点击进入")
                        .font(PMFont.caption)
                        .foregroundStyle(Color(hex: 0x64748B))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if library.coverUrls.count < 4 {
                AlbumCoverThumbnailView(
                    url: library.coverUrls[0],
                    cacheKey: Self.coverCacheKey(libraryId: library.id, index: 0, url: library.coverUrls[0])
                )
            } else {
                collage2x2(urls: Array(library.coverUrls.prefix(4)))
            }

            // Overlays: top-left status badges, top-right gear button, bottom-right item count.
            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 4) {
                    HStack(spacing: 4) {
                        if isPrivateLibrary {
                            tinyOverlayBadge("私密", fill: PMColor.accentRed.opacity(0.88))
                        }
                        if library.enabled {
                            tinyOverlayBadge("搜图", fill: Color(hex: 0x059669, opacity: 0.85))
                        }
                        if library.isUploadTarget {
                            tinyOverlayBadge("上传", fill: Color(hex: 0x0284C7, opacity: 0.85))
                        }
                    }

                    Spacer(minLength: 4)

                    Button {
                        onOpenSettings()
                    } label: {
                        Text("⚙")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 32, height: 32)
                            .background(
                                Circle()
                                    .fill(Color(hex: 0x0F172A, opacity: 0.82))
                            )
                            .overlay(
                                Circle()
                                    .strokeBorder(Color(hex: 0x64748B, opacity: 0.75), lineWidth: 1)
                            )
                    }
                    .buttonStyle(PMPressableButtonStyle(scaleDown: 0.90))
                    .accessibilityLabel("图库设置 \(library.name)")
                }
                .padding(.top, 7)
                .padding(.horizontal, 7)

                Spacer(minLength: 0)

                HStack {
                    Spacer(minLength: 0)
                    Text("\(library.itemCount)张")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(Color(hex: 0xF8FAFC))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color(hex: 0x0B1120, opacity: 0.78))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color(hex: 0x475569), lineWidth: 1)
                        )
                }
                .padding(.trailing, 7)
                .padding(.bottom, 7)
            }
        }
    }

    private func collage2x2(urls: [String]) -> some View {
        VStack(spacing: 1) {
            HStack(spacing: 1) {
                AlbumCoverThumbnailView(
                    url: urls[0],
                    cacheKey: Self.coverCacheKey(libraryId: library.id, index: 0, url: urls[0])
                )
                AlbumCoverThumbnailView(
                    url: urls[1],
                    cacheKey: Self.coverCacheKey(libraryId: library.id, index: 1, url: urls[1])
                )
            }
            HStack(spacing: 1) {
                AlbumCoverThumbnailView(
                    url: urls[2],
                    cacheKey: Self.coverCacheKey(libraryId: library.id, index: 2, url: urls[2])
                )
                AlbumCoverThumbnailView(
                    url: urls[3],
                    cacheKey: Self.coverCacheKey(libraryId: library.id, index: 3, url: urls[3])
                )
            }
        }
        .background(Color(hex: 0x0A0E14))
    }

    private func tinyOverlayBadge(_ title: String, fill: Color) -> some View {
        Text(title)
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(fill)
            )
    }

    /// Deterministic FNV-1a cache key so disk-cached covers remain stable across app launches.
    private static func coverCacheKey(libraryId: String, index: Int, url: String) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in url.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return "cov_\(libraryId)_\(index)_\(String(hash, radix: 16))"
    }
}

// MARK: - 2-Concurrency Cover Thumbnail Loader View

private struct AlbumCoverThumbnailView: View {
    let url: String
    let cacheKey: String

    @Environment(\.remoteImageLoader) private var remoteImageLoader
    @State private var image: UIImage?

    var body: some View {
        let fastCached = image ?? remoteImageLoader?.cachedImage(cacheKey: cacheKey, category: .thumbnail)

        GeometryReader { geo in
            ZStack {
                Color(hex: 0x0D131E)
                if let fastCached {
                    Image(uiImage: fastCached)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                }
            }
        }
        .clipped()
        .task(id: "\(cacheKey)|\(url)") {
            await loadCover()
        }
    }

    @MainActor
    private func loadCover() async {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let loader = remoteImageLoader else {
            image = nil
            return
        }
        if let mem = loader.cachedImage(cacheKey: cacheKey, category: .thumbnail) {
            image = mem
            return
        }
        do {
            let loaded = try await AlbumCoverFetchLimiter.shared.run {
                try await loader.loadThumb(url: trimmed, cacheKey: cacheKey, maxPixelSize: 384)
            }
            guard !Task.isCancelled else { return }
            image = loaded
        } catch {
            // Leave dark surface placeholder silently on transient cover failure.
        }
    }
}
