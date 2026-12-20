import AVFoundation
import PictureManagerCore
import SwiftUI
import UIKit

/// Native `AVPlayer` video player with process-wide single-active audio isolation (`VideoPlaybackCoordinator`),
/// authenticated HTTP Range 206 streaming (`MediaStreamLoader`), 4-point ghost-audio guard,
/// frosted transport bar, and graceful MKV / WebM container fallback.
public struct MediaVideoPlayerView: View {
    public let item: PictureItem
    public let isActivePage: Bool
    public let viewerChromeVisible: Bool
    public let viewerBottomBarInset: CGFloat
    public let autoPlayWhenActive: Bool
    public let onSingleTap: (() -> Void)?
    public let onChromeVisibilityRequest: ((Bool) -> Void)?
    public let onDismissDragProgress: ((CGFloat) -> Void)?
    public let onSwipeDownDismiss: (() -> Void)?
    public let onRequestDownload: (() -> Void)?

    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var toastCenter: PMToastCenter
    @Environment(\.scenePhase) private var scenePhase

    @StateObject private var controller = MediaVideoPlayerController()

    public init(
        item: PictureItem,
        isActivePage: Bool = true,
        viewerChromeVisible: Bool = true,
        viewerBottomBarInset: CGFloat = 210,
        autoPlayWhenActive: Bool = false,
        onSingleTap: (() -> Void)? = nil,
        onChromeVisibilityRequest: ((Bool) -> Void)? = nil,
        onDismissDragProgress: ((CGFloat) -> Void)? = nil,
        onSwipeDownDismiss: (() -> Void)? = nil,
        onRequestDownload: (() -> Void)? = nil
    ) {
        self.item = item
        self.isActivePage = isActivePage
        self.viewerChromeVisible = viewerChromeVisible
        self.viewerBottomBarInset = viewerBottomBarInset
        self.autoPlayWhenActive = autoPlayWhenActive
        self.onSingleTap = onSingleTap
        self.onChromeVisibilityRequest = onChromeVisibilityRequest
        self.onDismissDragProgress = onDismissDragProgress
        self.onSwipeDownDismiss = onSwipeDownDismiss
        self.onRequestDownload = onRequestDownload
    }

    public var body: some View {
        ZStack {
            PMColor.oledBlack.ignoresSafeArea()

            // Underlying video render surface with native pull-to-dismiss & lockstep single tap
            VideoPlayerSurfaceRepresentable(
                player: controller.player,
                onSingleTap: {
                    if controller.isReady {
                        let nextVisible = !(viewerChromeVisible && controller.controlsVisible)
                        controller.setControlsVisibility(nextVisible)
                        if let onChromeVisibilityRequest {
                            onChromeVisibilityRequest(nextVisible)
                        } else {
                            onSingleTap?()
                        }
                    } else if let onChromeVisibilityRequest {
                        onChromeVisibilityRequest(!viewerChromeVisible)
                    } else {
                        onSingleTap?()
                    }
                },
                onDismissDragProgress: onDismissDragProgress,
                onSwipeDownDismiss: {
                    controller.stopAndReset(returnToCover: true)
                    onSwipeDownDismiss?()
                }
            )
            .ignoresSafeArea()

            // Initial HD cover frame + explicit tap-to-play button (or auto-play when active in viewer)
            if !controller.isReady {
                coverBackdropView
                    .allowsHitTesting(false)
            }

            // Stage-specific overlays
            stageOverlayView

            // Bottom frosted glass playback transport bar positioned cleanly above Viewer bottom bar
            if controller.isReady && controller.controlsVisible {
                VStack {
                    Spacer(minLength: 0)
                    frostedTransportBar
                        .padding(.horizontal, 12)
                        .padding(.bottom, viewerChromeVisible ? (max(viewerBottomBarInset, 140) + 12) : 28)
                }
                .transition(.opacity.animation(PMAnimation.viewerChromeFade))
            }
        }
        .onAppear {
            let visibleNow = isActivePage && scenePhase == .active
            controller.onAutoHideChrome = {
                onChromeVisibilityRequest?(false)
            }
            controller.onRequestShowChrome = {
                onChromeVisibilityRequest?(true)
            }
            controller.attach(isVisible: visibleNow)
            controller.prepareInitialState(for: item)
            controller.syncControlsVisibility(viewerChromeVisible)
            if visibleNow && autoPlayWhenActive {
                controller.autoStartIfIdle(item: item, container: container)
            }
        }
        .onDisappear {
            controller.detach()
        }
        .onChange(of: isActivePage) { active in
            let visibleNow = active && scenePhase == .active
            controller.updateVisibility(visibleNow)
            if visibleNow && autoPlayWhenActive {
                controller.autoStartIfIdle(item: item, container: container)
            }
        }
        .onChange(of: scenePhase) { phase in
            controller.updateVisibility(isActivePage && phase == .active)
        }
        .onChange(of: viewerChromeVisible) { visible in
            controller.syncControlsVisibility(visible)
        }
        .onChange(of: item.uniqueKey) { _ in
            controller.stopAndReset(returnToCover: true)
            controller.prepareInitialState(for: item)
            controller.syncControlsVisibility(viewerChromeVisible)
            if isActivePage && scenePhase == .active && autoPlayWhenActive {
                controller.autoStartIfIdle(item: item, container: container)
            }
        }
    }

    // MARK: - Cover Frame

    /// Resolves a guaranteed raster image cover source for video items.
    /// Live servers commonly set `preview_url` equal to `original_url` (`.mp4`/`.mov`/`.mkv`) when `has_preview == false`;
    /// passing a video URL to `PMAsyncImageView` would download the entire video into RAM and fail ImageIO decoding.
    static func resolveCoverSource(
        for item: PictureItem
    ) -> (url: String, cacheKey: String, tier: PMRemoteImageTier) {
        let trimmedPreview = item.previewUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedOriginal = item.originalUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedThumb = item.thumbUrl.trimmingCharacters(in: .whitespacesAndNewlines)

        let previewIsRasterImage = !trimmedPreview.isEmpty
            && item.hasPreview
            && trimmedPreview != trimmedOriginal
            && !hasVideoFileExtension(trimmedPreview)

        if previewIsRasterImage {
            return (trimmedPreview, ViewerUtilities.previewCacheKey(for: item), .preview())
        }
        return (trimmedThumb, ViewerUtilities.thumbnailCacheKey(for: item), .thumbnail())
    }

    private static func hasVideoFileExtension(_ rawURL: String) -> Bool {
        let pathOnly = rawURL.split(separator: "?", maxSplits: 1).first.map(String.init) ?? rawURL
        let ext = (pathOnly as NSString).pathExtension.lowercased()
        let videoExts: Set<String> = ["mp4", "mov", "mkv", "webm", "m4v", "3gp", "avi", "ts", "flv"]
        return videoExts.contains(ext)
    }

    private var coverBackdropView: some View {
        let cover = Self.resolveCoverSource(for: item)
        return PMAsyncImageView(
            url: cover.url,
            cacheKey: cover.cacheKey,
            tier: cover.tier,
            contentMode: .fit,
            placeholderColor: PMColor.oledBlack
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Center Overlays

    @ViewBuilder
    private var stageOverlayView: some View {
        switch controller.stage {
        case .idleCover:
            Button {
                PMHaptics.selection()
                controller.startPlayback(item: item, container: container)
            } label: {
                HStack(spacing: 8) {
                    Text("▶")
                        .font(.system(size: 16, weight: .bold))
                    Text(playCoverButtonTitle)
                        .font(.system(size: 14.5, weight: .bold))
                        .lineLimit(1)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 20)
                .padding(.vertical, 13)
                .background(
                    Capsule(style: .continuous)
                        .fill(PMColor.videoControlsBar)
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(PMColor.accentTeal.opacity(0.65), lineWidth: 1.2)
                )
                .shadow(color: .black.opacity(0.55), radius: 16, x: 0, y: 6)
            }
            .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))

        case let .loading(message, progress):
            VStack(spacing: 10) {
                ProgressView()
                    .tint(PMColor.accentTeal)
                    .scaleEffect(1.1)
                Text(message)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(PMColor.textSoftWhite)
                    .multilineTextAlignment(.center)
                if let progress, progress > 0, progress < 1 {
                    ProgressView(value: progress)
                        .tint(PMColor.accentBlue)
                        .frame(width: 180)
                }
                if controller.isColdStreamNoticeVisible {
                    Text("冷存视频正在由云端按 Range 206 流式回源")
                        .font(PMFont.caption)
                        .foregroundStyle(PMColor.accentTeal)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 16)
            .background(
                RoundedRectangle(cornerRadius: PMRadius.album, style: .continuous)
                    .fill(PMColor.videoControlsBar)
            )
            .overlay(
                RoundedRectangle(cornerRadius: PMRadius.album, style: .continuous)
                    .strokeBorder(PMColor.divider, lineWidth: 1)
            )
            .padding(.horizontal, 28)

        case .ready:
            if controller.controlsVisible || !controller.isPlaying {
                Button {
                    PMHaptics.selection()
                    controller.togglePlayPause()
                } label: {
                    Text(controller.isPlaying ? "⏸" : "▶")
                        .font(.system(size: 26, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 64, height: 64)
                        .background(
                            Circle()
                                .fill(PMColor.videoControlsBar)
                        )
                        .overlay(
                            Circle()
                                .strokeBorder(PMColor.textSlate.opacity(0.55), lineWidth: 1.2)
                        )
                }
                .buttonStyle(PMPressableButtonStyle(scaleDown: 0.92))
            }

        case let .unsupportedContainer(reason):
            unsupportedContainerCard(reason: reason)

        case let .failed(message):
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(PMColor.accentOrange)
                Text("视频加载失败")
                    .font(PMFont.modalTitle)
                    .foregroundStyle(PMColor.textPrimary)
                Text(message)
                    .font(PMFont.caption)
                    .foregroundStyle(PMColor.textSecondary)
                    .multilineTextAlignment(.center)

                HStack(spacing: 10) {
                    PMFilledButton("🔄 重试播放", backgroundColor: PMColor.accentBlue, height: 40) {
                        controller.startPlayback(item: item, container: container)
                    }
                    PMFilledButton("⬇️ 原视频下载", backgroundColor: PMColor.secondaryButtonFill, borderColor: PMColor.secondaryButtonBorder, height: 40) {
                        triggerDownload()
                    }
                }

                PMFilledButton(
                    controller.isExportingForExternalPlayer
                        ? controller.exportProgressText
                        : "📤 使用第三方播放器打开",
                    backgroundColor: PMColor.accentIndigo,
                    height: 40,
                    isLoading: controller.isExportingForExternalPlayer
                ) {
                    openInExternalPlayer()
                }
            }
            .padding(18)
            .background(
                RoundedRectangle(cornerRadius: PMRadius.card, style: .continuous)
                    .fill(PMColor.bgModal.opacity(0.95))
            )
            .overlay(
                RoundedRectangle(cornerRadius: PMRadius.card, style: .continuous)
                    .strokeBorder(PMColor.border, lineWidth: 1)
            )
            .padding(.horizontal, 26)
        }
    }

    private func unsupportedContainerCard(reason: String) -> some View {
        let extLabel = item.ext.isEmpty ? "MKV/WebM" : item.ext.uppercased()
        return VStack(spacing: 12) {
            Image(systemName: "film.stack")
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(PMColor.accentTeal)

            Text("iOS 原生播放器不支持 \(extLabel) 容器")
                .font(PMFont.modalTitle)
                .foregroundStyle(PMColor.textPrimary)
                .multilineTextAlignment(.center)

            Text(reason)
                .font(PMFont.caption)
                .foregroundStyle(PMColor.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 8) {
                PMFilledButton("⬇️ 原视频下载", backgroundColor: PMColor.accentBlue, height: 42) {
                    triggerDownload()
                }

                PMFilledButton(
                    controller.isExportingForExternalPlayer
                        ? controller.exportProgressText
                        : "📤 使用第三方播放器打开",
                    backgroundColor: PMColor.accentIndigo,
                    height: 42,
                    isLoading: controller.isExportingForExternalPlayer
                ) {
                    openInExternalPlayer()
                }
            }
            .padding(.top, 2)
        }
        .padding(20)
        .background(
            RoundedRectangle(cornerRadius: PMRadius.card, style: .continuous)
                .fill(PMColor.bgModal.opacity(0.95))
        )
        .overlay(
            RoundedRectangle(cornerRadius: PMRadius.card, style: .continuous)
                .strokeBorder(PMColor.border, lineWidth: 1)
        )
        .padding(.horizontal, 26)
    }

    // MARK: - Bottom Frosted Transport Bar

    private var frostedTransportBar: some View {
        VStack(spacing: 6) {
            // Row 1: Elapsed time + Scrubber + Total duration
            HStack(spacing: 8) {
                Text(ViewerUtilities.formatVideoClock(controller.currentTime))
                    .font(.system(size: 11.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(PMColor.textSoftWhite)
                    .frame(minWidth: 42, alignment: .leading)

                Slider(
                    value: Binding(
                        get: {
                            min(max(0, controller.currentTime), max(0.01, controller.duration))
                        },
                        set: { newVal in
                            controller.handleScrubChanged(newVal)
                        }
                    ),
                    in: 0...max(0.01, controller.duration),
                    onEditingChanged: { editing in
                        controller.handleScrubEditingChanged(editing)
                    }
                )
                .tint(PMColor.accentTeal)

                Text(ViewerUtilities.formatVideoClock(controller.duration))
                    .font(.system(size: 11.5, weight: .regular).monospacedDigit())
                    .foregroundStyle(PMColor.textSlate)
                    .frame(minWidth: 42, alignment: .trailing)
            }

            // Row 2: Play/Pause + Loop + Speed + Mute
            HStack(spacing: 8) {
                transportPillButton(
                    title: controller.isPlaying ? "⏸ 暂停" : "▶ 播放",
                    foreground: .white,
                    border: PMColor.secondaryButtonBorder
                ) {
                    controller.togglePlayPause()
                }

                Spacer(minLength: 0)

                transportPillButton(
                    title: controller.isLooping ? "🔁 循环" : "➡️ 单次",
                    foreground: controller.isLooping ? PMColor.accentGreen : PMColor.textSecondary,
                    border: controller.isLooping ? PMColor.accentGreen.opacity(0.45) : PMColor.divider
                ) {
                    controller.toggleLooping()
                }

                transportPillButton(
                    title: controller.speedLabel,
                    foreground: PMColor.accentTeal,
                    border: PMColor.divider
                ) {
                    controller.cycleSpeed()
                }

                transportPillButton(
                    title: controller.isMuted ? "🔇 静音" : "🔊 有声",
                    foreground: controller.isMuted ? PMColor.accentOrange : PMColor.textSoftWhite,
                    border: PMColor.divider
                ) {
                    controller.toggleMute()
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: PMRadius.album, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: PMRadius.album, style: .continuous)
                        .fill(PMColor.videoControlsBar)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: PMRadius.album, style: .continuous)
                .strokeBorder(PMColor.secondaryButtonBorder.opacity(0.8), lineWidth: 1)
        )
    }

    private func transportPillButton(
        title: String,
        foreground: Color,
        border: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            PMHaptics.selection()
            action()
        } label: {
            Text(title)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(foreground)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(PMColor.bgElevated.opacity(0.92))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(border, lineWidth: 1)
                )
        }
        .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))
    }

    // MARK: - Helpers

    private var playCoverButtonTitle: String {
        let dur = item.formatDuration()
        let size = item.formatSize()
        let meta = [dur, size].filter { !$0.isEmpty }.joined(separator: " · ")
        if meta.isEmpty {
            return "播放原画视频"
        }
        return "播放原画视频 (\(meta))"
    }

    private func triggerDownload() {
        if let onRequestDownload {
            onRequestDownload()
        } else {
            router.present(.downloadAlbum(items: [item]))
        }
    }

    private func openInExternalPlayer() {
        controller.exportToExternalPlayer(
            item: item,
            container: container,
            toastCenter: toastCenter
        )
    }
}

// MARK: - Viewer Swipe-Cancel Video Resume Bridge

/// Lightweight `@MainActor` registry tracking live viewer video controllers so a cancelled horizontal
/// swipe (`UIPageViewControllerDelegate.didFinishAnimating` with `completed == false`) cleanly resumes
/// playback without tearing down the buffered `AVPlayerItem`.
@MainActor
final class ViewerActiveVideoBridge {
    private struct WeakBox {
        weak var controller: MediaVideoPlayerController?
    }

    static let shared = ViewerActiveVideoBridge()

    private var entries: [WeakBox] = []

    func register(_ controller: MediaVideoPlayerController) {
        prune()
        if !entries.contains(where: { $0.controller === controller }) {
            entries.append(WeakBox(controller: controller))
        }
    }

    func unregister(_ controller: MediaVideoPlayerController) {
        entries.removeAll { $0.controller == nil || $0.controller === controller }
    }

    func isActivelyPlayingOrBuffering(itemKey: String) -> Bool {
        prune()
        return entries.contains { box in
            guard let ctrl = box.controller, ctrl.currentItemKey == itemKey else { return false }
            return ctrl.isActivelyPlayingOrBuffering
        }
    }

    func resumeAfterSwipeCancel(itemKey: String) {
        prune()
        for box in entries {
            guard let ctrl = box.controller, ctrl.currentItemKey == itemKey else { continue }
            ctrl.resumeAfterSwipeCancel()
            break
        }
    }

    private func prune() {
        entries.removeAll { $0.controller == nil }
    }
}

// MARK: - @MainActor Video Playback State Machine

@MainActor
final class MediaVideoPlayerController: ObservableObject, VideoPlaybackControllable {
    enum PlaybackStage: Equatable {
        case idleCover
        case loading(message: String, progress: Double?)
        case ready
        case unsupportedContainer(reason: String)
        case failed(message: String)
    }

    private static let speedSteps: [Float] = [0.5, 1.0, 1.5, 2.0]
    private static let autoHideDelayNanos: UInt64 = 3_500_000_000

    let player = AVPlayer()

    var onAutoHideChrome: (() -> Void)?
    var onRequestShowChrome: (() -> Void)?

    @Published private(set) var stage: PlaybackStage = .idleCover
    @Published private(set) var isPlaying = false
    @Published private(set) var isMuted = false
    @Published private(set) var isLooping = true
    @Published private(set) var speedIndex = 1
    @Published private(set) var currentTime: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var controlsVisible = true
    @Published private(set) var isColdStreamNoticeVisible = false
    @Published private(set) var isExportingForExternalPlayer = false
    @Published private(set) var exportProgressText = "准备原视频..."

    private(set) var playbackSessionID: UInt64 = 0

    private var allowAutoPlay = false
    private var isVisible = false
    private var isScrubbing = false
    private var activeStreamLoader: MediaStreamLoader?
    private var statusObservation: NSKeyValueObservation?
    private var periodicTimeObserver: Any?
    private var endObserver: (any NSObjectProtocol)?
    private var loadTask: Task<Void, Never>?
    private var autoHideTask: Task<Void, Never>?
    private var exportTask: Task<Void, Never>?
    private var currentItemMeta: PictureItem?
    private weak var lastContainerForResume: AppContainer?

    var currentItemKey: String {
        currentItemMeta?.uniqueKey ?? ""
    }

    var isReady: Bool {
        if case .ready = stage { return true }
        return false
    }

    var isActivelyPlayingOrBuffering: Bool {
        if isPlaying { return true }
        if case .loading = stage { return allowAutoPlay }
        return false
    }

    var currentSpeed: Float {
        Self.speedSteps[speedIndex]
    }

    var speedLabel: String {
        String(format: "%.1fx", currentSpeed)
    }

    init() {
        player.automaticallyWaitsToMinimizeStalling = true
    }

    // MARK: - Lifecycle

    func attach(isVisible visible: Bool) {
        self.isVisible = visible
        VideoPlaybackCoordinator.shared.register(self)
        ViewerActiveVideoBridge.shared.register(self)
    }

    func detach() {
        isVisible = false
        exportTask?.cancel()
        exportTask = nil
        stopAndReset(returnToCover: true)
        ViewerActiveVideoBridge.shared.unregister(self)
        VideoPlaybackCoordinator.shared.unregister(self)
    }

    func prepareInitialState(for item: PictureItem) {
        currentItemMeta = item
        if MediaDownloader.isPhotoKitUnsupportedContainer(ext: item.ext, mimeType: item.mime) {
            stage = .unsupportedContainer(
                reason: "请先将原视频无损保存至「文件」App，或通过系统分享直接交给 VLC / Infuse 等第三方播放器播放。"
            )
        } else {
            stage = .idleCover
        }
    }

    func updateVisibility(_ visible: Bool) {
        isVisible = visible
        if !visible {
            pauseForCoordinator()
        }
    }

    /// Auto-starts playback cleanly when landing on an active video page inside `FullScreenViewerView`,
    /// skipping MKV/WebM unsupported containers and never overriding a user's manual pause.
    func autoStartIfIdle(item: PictureItem, container: AppContainer) {
        guard isVisible,
              UIApplication.shared.applicationState == .active,
              case .idleCover = stage else {
            return
        }
        guard !MediaDownloader.isPhotoKitUnsupportedContainer(ext: item.ext, mimeType: item.mime) else {
            return
        }
        startPlayback(item: item, container: container)
    }

    /// Resumes playback when a horizontal pager drag is cancelled (`completed == false`).
    func resumeAfterSwipeCancel() {
        guard isVisible, UIApplication.shared.applicationState == .active else { return }
        switch stage {
        case .ready:
            guard !isPlaying else { return }
            let session = VideoPlaybackCoordinator.shared.beginPlayback(for: self)
            playbackSessionID = session
            allowAutoPlay = true
            configurePlaybackAudioSession()
            player.isMuted = isMuted
            player.playImmediately(atRate: currentSpeed)
            isPlaying = true
            if controlsVisible {
                scheduleAutoHide()
            }
        case .loading:
            allowAutoPlay = true
        case .idleCover:
            if let item = currentItemMeta, let container = lastContainerForResume {
                startPlayback(item: item, container: container)
            }
        case .unsupportedContainer, .failed:
            break
        }
    }

    // MARK: - VideoPlaybackControllable

    func pauseForCoordinator() {
        allowAutoPlay = false
        autoHideTask?.cancel()
        autoHideTask = nil
        player.pause()
        isPlaying = false
    }

    func stopAndResetForCoordinator() {
        stopAndReset(returnToCover: true)
    }

    // MARK: - Playback Pipeline

    func startPlayback(item: PictureItem, container: AppContainer) {
        currentItemMeta = item
        lastContainerForResume = container
        if MediaDownloader.isPhotoKitUnsupportedContainer(ext: item.ext, mimeType: item.mime) {
            stage = .unsupportedContainer(
                reason: "该视频为 .\(item.ext.lowercased()) 封装格式，iOS 原生播放器不支持解码。可无损下载至「文件」App 或用第三方播放器打开。"
            )
            return
        }

        // Process-wide single-active guarantee: stop all other players before starting.
        stopAndReset(returnToCover: false)
        let session = VideoPlaybackCoordinator.shared.beginPlayback(for: self)
        playbackSessionID = session
        allowAutoPlay = true
        isColdStreamNoticeVisible = false
        configurePlaybackAudioSession()

        loadTask = Task { [weak self] in
            guard let self else { return }
            await self.preparePlaybackAsset(item: item, sessionID: session, container: container)
        }
    }

    private func preparePlaybackAsset(
        item: PictureItem,
        sessionID: UInt64,
        container: AppContainer
    ) async {
        let cleanExt = item.ext.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let effectiveExt = cleanExt.isEmpty ? "mp4" : cleanExt
        let cacheKey = "orig_\(item.libraryId)_\(item.id)"

        // If already cached on local disk, play directly without network round-trip.
        if let cachedLocalURL = await container.diskMediaCache.existingFileURL(
            forKey: cacheKey,
            category: .original,
            fileExtension: effectiveExt
        ) {
            guard !Task.isCancelled, VideoPlaybackCoordinator.shared.isCurrentSession(sessionID) else {
                return
            }
            attachPlayerItem(AVPlayerItem(url: cachedLocalURL), sessionID: sessionID)
            return
        }

        // Branch 1: Range 206 streaming (>100 MiB or cold-archived >20 MiB)
        if item.shouldStreamRemoteVideo {
            stage = .loading(
                message: item.hotPresent ? "正在云端缓冲原画视频..." : "☁️ 正在从冷存云盘回源流式缓冲...",
                progress: nil
            )
            let (serverUrl, _) = await container.currentCredentials()
            let relUrl = item.originalUrl.isEmpty ? item.previewUrl : item.originalUrl
            guard let fullHTTPURL = ViewerUtilities.resolveMediaURL(serverUrl: serverUrl, relativeOrAbsolute: relUrl) else {
                stage = .failed(message: "视频流地址无效，请检查服务器配置")
                return
            }

            let streamLoader = await container.makeMediaStreamLoader { [weak self] event in
                Task { @MainActor [weak self] in
                    self?.handleStreamEvent(event, sessionID: sessionID)
                }
            }
            guard !Task.isCancelled, VideoPlaybackCoordinator.shared.isCurrentSession(sessionID) else {
                streamLoader.invalidate()
                return
            }
            guard let streamingAsset = streamLoader.makeStreamingAsset(from: fullHTTPURL) else {
                streamLoader.invalidate()
                stage = .failed(message: "无法初始化流媒体通道（仅支持 HTTP/HTTPS）")
                return
            }

            activeStreamLoader = streamLoader
            let playerItem = AVPlayerItem(asset: streamingAsset)
            playerItem.preferredForwardBufferDuration = 12
            attachPlayerItem(playerItem, sessionID: sessionID)
            return
        }

        // Branch 2: Cache locally via RemoteImageLoader.loadOriginalFile then play locally
        stage = .loading(
            message: item.hotPresent ? "正在加载原画视频..." : "☁️ 正在从云盘拉取原画视频...",
            progress: 0
        )
        do {
            let localURL = try await container.remoteImageLoader.loadOriginalFile(item: item) { [weak self] written, expected in
                Task { @MainActor [weak self] in
                    guard let self, VideoPlaybackCoordinator.shared.isCurrentSession(sessionID) else { return }
                    let pct: Double? = expected > 0 ? min(1.0, max(0.0, Double(written) / Double(expected))) : nil
                    let sizeText = expected > 0
                        ? "\(ByteFormatters.formatBytes(written)) / \(ByteFormatters.formatBytes(expected))"
                        : ByteFormatters.formatBytes(written)
                    let prefix = item.hotPresent ? "正在加载原画视频" : "☁️ 正在从云盘拉取原画视频"
                    self.stage = .loading(message: "\(prefix)（\(sizeText)）", progress: pct)
                }
            }
            guard !Task.isCancelled, VideoPlaybackCoordinator.shared.isCurrentSession(sessionID) else {
                return
            }
            attachPlayerItem(AVPlayerItem(url: localURL), sessionID: sessionID)
        } catch is CancellationError {
            return
        } catch {
            guard VideoPlaybackCoordinator.shared.isCurrentSession(sessionID) else { return }
            stage = .failed(message: error.localizedDescription)
        }
    }

    private func handleStreamEvent(_ event: MediaStreamEvent, sessionID: UInt64) {
        guard VideoPlaybackCoordinator.shared.isCurrentSession(sessionID) else { return }
        switch event {
        case .coldStreamDetected:
            isColdStreamNoticeVisible = true
            if case .loading = stage {
                stage = .loading(message: "☁️ 正在从冷存云盘流式回源缓冲...", progress: nil)
            }
        case let .httpError(statusCode):
            if !isReady {
                stage = .failed(message: "视频流请求失败（HTTP \(statusCode)）")
            }
        }
    }

    private func attachPlayerItem(_ playerItem: AVPlayerItem, sessionID: UInt64) {
        clearPlayerObservers()
        player.replaceCurrentItem(with: playerItem)
        player.isMuted = isMuted

        statusObservation = playerItem.observe(\.status, options: [.initial, .new]) { [weak self] observedItem, _ in
            let status = observedItem.status
            let errorMessage = observedItem.error?.localizedDescription ?? ""
            let rawError = observedItem.error as NSError?
            let durationSeconds = observedItem.duration.isNumeric ? observedItem.duration.seconds : 0
            Task { @MainActor [weak self] in
                self?.handleItemStatusChanged(
                    status: status,
                    errorDomain: rawError?.domain,
                    errorCode: rawError?.code,
                    errorMessage: errorMessage,
                    durationSeconds: durationSeconds,
                    sessionID: sessionID
                )
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: playerItem,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handlePlaybackDidFinish(sessionID: sessionID)
            }
        }
    }

    private func handleItemStatusChanged(
        status: AVPlayerItem.Status,
        errorDomain: String?,
        errorCode: Int?,
        errorMessage: String,
        durationSeconds: Double,
        sessionID: UInt64
    ) {
        switch status {
        case .unknown:
            return

        case .readyToPlay:
            // Strict quadruple guard against ghost audio:
            // (1) isCurrentSession && (2) allowAutoPlay && (3) isVisible && (4) appIsActive
            let appIsActive = UIApplication.shared.applicationState == .active
            guard VideoPlaybackCoordinator.shared.isCurrentSession(sessionID),
                  allowAutoPlay,
                  isVisible,
                  appIsActive else {
                stopAndReset(returnToCover: true)
                return
            }

            if durationSeconds.isFinite && durationSeconds > 0 {
                duration = durationSeconds
            } else if let meta = currentItemMeta, meta.durationMs > 0 {
                duration = Double(meta.durationMs) / 1000.0
            }

            stage = .ready
            isColdStreamNoticeVisible = false
            installPeriodicTimeObserver()
            player.isMuted = isMuted
            player.playImmediately(atRate: currentSpeed)
            isPlaying = true
            if controlsVisible {
                scheduleAutoHide()
            }

        case .failed:
            guard VideoPlaybackCoordinator.shared.isCurrentSession(sessionID) else { return }
            let isFormatError = Self.looksLikeUnsupportedFormatError(
                domain: errorDomain,
                code: errorCode,
                item: currentItemMeta
            )
            if isFormatError {
                stage = .unsupportedContainer(
                    reason: "该视频编码或封装容器不受 iOS 原生播放器支持（\(errorMessage.isEmpty ? "格式不兼容" : errorMessage)），建议下载至「文件」App 或用第三方播放器打开。"
                )
            } else {
                stage = .failed(message: errorMessage.isEmpty ? "视频解码或缓冲失败" : errorMessage)
            }

        @unknown default:
            break
        }
    }

    private static func looksLikeUnsupportedFormatError(
        domain: String?,
        code: Int?,
        item: PictureItem?
    ) -> Bool {
        if let item, MediaDownloader.isPhotoKitUnsupportedContainer(ext: item.ext, mimeType: item.mime) {
            return true
        }
        guard let domain, let code else { return false }
        if domain == AVFoundationErrorDomain {
            let unsupportedCodes: Set<Int> = [
                AVError.fileFormatNotRecognized.rawValue,
                AVError.decoderNotFound.rawValue,
                AVError.formatUnsupported.rawValue,
                AVError.decodeFailed.rawValue,
                AVError.fileFailedToParse.rawValue,
            ]
            return unsupportedCodes.contains(code)
        }
        if domain == NSOSStatusErrorDomain && (code == -12847 || code == -12848 || code == -12911) {
            return true
        }
        return false
    }

    private func handlePlaybackDidFinish(sessionID: UInt64) {
        guard VideoPlaybackCoordinator.shared.isCurrentSession(sessionID) else { return }
        if isLooping && isVisible && UIApplication.shared.applicationState == .active {
            player.seek(to: .zero) { [weak self] finished in
                guard finished else { return }
                Task { @MainActor [weak self] in
                    guard let self,
                          VideoPlaybackCoordinator.shared.isCurrentSession(sessionID),
                          self.isVisible,
                          UIApplication.shared.applicationState == .active else {
                        return
                    }
                    self.player.playImmediately(atRate: self.currentSpeed)
                    self.isPlaying = true
                }
            }
        } else {
            isPlaying = false
            controlsVisible = true
            onRequestShowChrome?()
            autoHideTask?.cancel()
            autoHideTask = nil
        }
    }

    // MARK: - Transport Controls

    func togglePlayPause() {
        guard isReady else { return }
        if isPlaying {
            allowAutoPlay = false
            player.pause()
            isPlaying = false
            controlsVisible = true
            onRequestShowChrome?()
            autoHideTask?.cancel()
            autoHideTask = nil
        } else {
            let session = VideoPlaybackCoordinator.shared.beginPlayback(for: self)
            playbackSessionID = session
            allowAutoPlay = true
            configurePlaybackAudioSession()
            if duration > 0 && currentTime >= duration - 0.15 {
                player.seek(to: .zero)
            }
            player.isMuted = isMuted
            player.playImmediately(atRate: currentSpeed)
            isPlaying = true
            if controlsVisible {
                scheduleAutoHide()
            }
        }
    }

    func toggleMute() {
        isMuted.toggle()
        player.isMuted = isMuted
        scheduleAutoHide()
    }

    func toggleLooping() {
        isLooping.toggle()
        scheduleAutoHide()
    }

    /// Cycles playback speed (`0.5x -> 1.0x -> 1.5x -> 2.0x`).
    /// Strictly preserves paused state so changing speed while paused NEVER auto-starts playback.
    func cycleSpeed() {
        speedIndex = (speedIndex + 1) % Self.speedSteps.count
        if isPlaying {
            player.rate = currentSpeed
            scheduleAutoHide()
        }
    }

    func syncControlsVisibility(_ visible: Bool) {
        if controlsVisible != visible {
            withAnimation(PMAnimation.viewerChromeFade) {
                controlsVisible = visible
            }
        }
        if visible {
            scheduleAutoHide()
        } else {
            autoHideTask?.cancel()
            autoHideTask = nil
        }
    }

    func setControlsVisibility(_ visible: Bool) {
        withAnimation(PMAnimation.viewerChromeFade) {
            controlsVisible = visible
        }
        if visible {
            scheduleAutoHide()
        } else {
            autoHideTask?.cancel()
            autoHideTask = nil
        }
    }

    func handleScrubChanged(_ newSeconds: Double) {
        currentTime = newSeconds
    }

    func handleScrubEditingChanged(_ editing: Bool) {
        isScrubbing = editing
        if editing {
            autoHideTask?.cancel()
            autoHideTask = nil
        } else {
            let target = CMTime(seconds: max(0, currentTime), preferredTimescale: 600)
            player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
            scheduleAutoHide()
        }
    }

    // MARK: - External Third-Party Player Export (MKV / WebM / Fallback)

    func exportToExternalPlayer(
        item: PictureItem,
        container: AppContainer,
        toastCenter: PMToastCenter
    ) {
        guard !isExportingForExternalPlayer else { return }
        isExportingForExternalPlayer = true
        exportProgressText = "正在拉取原视频..."

        exportTask?.cancel()
        exportTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.isExportingForExternalPlayer = false
                self.exportProgressText = "准备原视频..."
            }
            do {
                let localURL = try await container.remoteImageLoader.loadOriginalFile(item: item) { [weak self] written, expected in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if expected > 0 {
                            let pct = Int((Double(written) / Double(expected)) * 100)
                            self.exportProgressText = "下载中 \(min(100, max(0, pct)))%..."
                        } else {
                            self.exportProgressText = "下载中 \(ByteFormatters.formatBytes(written))..."
                        }
                    }
                }
                guard !Task.isCancelled else { return }
                let presented = container.weChatShareBridge.presentActivityController(activityItems: [localURL])
                if !presented {
                    toastCenter.showError("无法拉起系统打开方式菜单")
                }
            } catch is CancellationError {
                return
            } catch {
                toastCenter.showError("拉取原视频失败：\(error.localizedDescription)")
            }
        }
    }

    // MARK: - Reset & Observer Maintenance

    func stopAndReset(returnToCover: Bool) {
        loadTask?.cancel()
        loadTask = nil
        autoHideTask?.cancel()
        autoHideTask = nil
        allowAutoPlay = false
        isPlaying = false
        isScrubbing = false
        isColdStreamNoticeVisible = false
        currentTime = 0
        duration = 0

        clearPlayerObservers()
        player.pause()
        player.replaceCurrentItem(with: nil)

        activeStreamLoader?.invalidate()
        activeStreamLoader = nil

        if returnToCover {
            if let meta = currentItemMeta,
               MediaDownloader.isPhotoKitUnsupportedContainer(ext: meta.ext, mimeType: meta.mime) {
                stage = .unsupportedContainer(
                    reason: "请先将原视频无损保存至「文件」App，或通过系统分享直接交给 VLC / Infuse 等第三方播放器播放。"
                )
            } else {
                stage = .idleCover
            }
        }
    }

    private func installPeriodicTimeObserver() {
        if let existing = periodicTimeObserver {
            player.removeTimeObserver(existing)
            periodicTimeObserver = nil
        }
        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        periodicTimeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            let secs = time.isNumeric ? time.seconds : 0
            Task { @MainActor [weak self] in
                guard let self, !self.isScrubbing else { return }
                if secs.isFinite && secs >= 0 {
                    self.currentTime = secs
                }
                if let itemDur = self.player.currentItem?.duration,
                   itemDur.isNumeric,
                   itemDur.seconds.isFinite,
                   itemDur.seconds > 0 {
                    self.duration = itemDur.seconds
                }
            }
        }
    }

    private func clearPlayerObservers() {
        statusObservation?.invalidate()
        statusObservation = nil
        if let observer = periodicTimeObserver {
            player.removeTimeObserver(observer)
            periodicTimeObserver = nil
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
    }

    private func scheduleAutoHide() {
        autoHideTask?.cancel()
        guard isReady && isPlaying && !isScrubbing else {
            autoHideTask = nil
            return
        }
        autoHideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.autoHideDelayNanos)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.isReady, self.isPlaying, !self.isScrubbing else { return }
                withAnimation(PMAnimation.viewerChromeFade) {
                    self.controlsVisible = false
                }
                self.onAutoHideChrome?()
            }
        }
    }

    private func configurePlaybackAudioSession() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: [])
        try? AVAudioSession.sharedInstance().setActive(true)
    }
}

// MARK: - AVPlayerLayer Surface with Tap & Pull-To-Dismiss

private struct VideoPlayerSurfaceRepresentable: UIViewRepresentable {
    let player: AVPlayer
    let onSingleTap: (() -> Void)?
    let onDismissDragProgress: ((CGFloat) -> Void)?
    let onSwipeDownDismiss: (() -> Void)?

    func makeUIView(context: Context) -> VideoPlayerSurfaceView {
        _ = context
        let view = VideoPlayerSurfaceView()
        view.attach(player: player)
        view.onSingleTap = onSingleTap
        view.onDismissDragProgress = onDismissDragProgress
        view.onSwipeDownDismiss = onSwipeDownDismiss
        return view
    }

    func updateUIView(_ uiView: VideoPlayerSurfaceView, context: Context) {
        _ = context
        uiView.attach(player: player)
        uiView.onSingleTap = onSingleTap
        uiView.onDismissDragProgress = onDismissDragProgress
        uiView.onSwipeDownDismiss = onSwipeDownDismiss
    }
}

@MainActor
private final class VideoPlayerSurfaceView: UIView, UIGestureRecognizerDelegate {
    private static let dismissThreshold: CGFloat = 130.0
    private static let dismissMinFlingDistance: CGFloat = 20.0
    private static let dismissFlingVelocity: CGFloat = 1050.0

    var onSingleTap: (() -> Void)?
    var onDismissDragProgress: ((CGFloat) -> Void)?
    var onSwipeDownDismiss: (() -> Void)?

    private let playerContainer = PlayerLayerBackingView()
    private lazy var singleTapGesture = UITapGestureRecognizer(
        target: self,
        action: #selector(handleSingleTap(_:))
    )
    private lazy var dismissPanGesture = UIPanGestureRecognizer(
        target: self,
        action: #selector(handleDismissPan(_:))
    )

    private var isDismissDragging = false
    private var crossedDismissThreshold = false
    private var isDismissing = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = false

        playerContainer.backgroundColor = .clear
        playerContainer.playerLayer.videoGravity = .resizeAspect
        addSubview(playerContainer)

        singleTapGesture.numberOfTapsRequired = 1
        addGestureRecognizer(singleTapGesture)

        dismissPanGesture.maximumNumberOfTouches = 1
        dismissPanGesture.delegate = self
        addGestureRecognizer(dismissPanGesture)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard !isDismissDragging && !isDismissing else { return }
        playerContainer.frame = bounds
    }

    func attach(player: AVPlayer) {
        if playerContainer.playerLayer.player !== player {
            playerContainer.playerLayer.player = player
        }
    }

    @objc private func handleSingleTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended, !isDismissDragging, !isDismissing else { return }
        onSingleTap?()
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === dismissPanGesture else {
            return super.gestureRecognizerShouldBegin(gestureRecognizer)
        }
        guard !isDismissing, onSwipeDownDismiss != nil else { return false }
        let velocity = dismissPanGesture.velocity(in: self)
        let translation = dismissPanGesture.translation(in: self)
        let downwardVelocity = velocity.y > 0 && velocity.y > abs(velocity.x) * 1.2
        let downwardTranslation = translation.y > 0 && translation.y > abs(translation.x) * 1.2
        return downwardVelocity || downwardTranslation
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        _ = (gestureRecognizer, otherGestureRecognizer)
        return false
    }

    @objc private func handleDismissPan(_ gesture: UIPanGestureRecognizer) {
        guard !isDismissing else { return }
        let translation = gesture.translation(in: self)

        switch gesture.state {
        case .began:
            crossedDismissThreshold = false
            isDismissDragging = translation.y > 10 && translation.y > abs(translation.x) * 1.2

        case .changed:
            if !isDismissDragging {
                guard translation.y > 10, translation.y > abs(translation.x) * 1.2 else { return }
                isDismissDragging = true
            }
            let dragY = max(0, translation.y)
            let crossedNow = dragY >= Self.dismissThreshold
            if crossedNow && !crossedDismissThreshold {
                crossedDismissThreshold = true
                PMHaptics.selection()
            } else if !crossedNow && crossedDismissThreshold {
                crossedDismissThreshold = false
            }

            let progress = min(1.0, max(0.0, dragY / (Self.dismissThreshold * 2.15)))
            let scale = 1.0 - progress * 0.24
            playerContainer.transform = CGAffineTransform(translationX: translation.x * 0.28, y: dragY)
                .scaledBy(x: scale, y: scale)
            onDismissDragProgress?(progress)

        case .ended, .cancelled, .failed:
            guard isDismissDragging else {
                cancelDismissDrag(animated: false)
                return
            }
            let dragY = max(0, translation.y)
            let velocityY = gesture.velocity(in: self).y
            let shouldDismiss = gesture.state == .ended
                && (dragY >= Self.dismissThreshold
                    || (dragY > Self.dismissMinFlingDistance && velocityY > Self.dismissFlingVelocity))

            if shouldDismiss {
                commitDismissAnimation()
            } else {
                cancelDismissDrag(animated: true)
            }

        default:
            break
        }
    }

    private func commitDismissAnimation() {
        isDismissDragging = false
        isDismissing = true
        onDismissDragProgress?(1.0)

        let targetOffsetY = max(bounds.height, 600) * 0.45
        let animator = UIViewPropertyAnimator(
            duration: 0.19,
            controlPoint1: CGPoint(x: 0.22, y: 1.0),
            controlPoint2: CGPoint(x: 0.36, y: 1.0)
        ) { [weak self] in
            guard let self else { return }
            self.playerContainer.transform = CGAffineTransform(translationX: 0, y: targetOffsetY)
                .scaledBy(x: 0.65, y: 0.65)
            self.playerContainer.alpha = 0.0
        }
        animator.addCompletion { [weak self] _ in
            guard let self else { return }
            self.isDismissing = false
            self.onSwipeDownDismiss?()
        }
        animator.startAnimation()
    }

    private func cancelDismissDrag(animated: Bool) {
        isDismissDragging = false
        crossedDismissThreshold = false
        if animated {
            UIView.animate(
                withDuration: 0.24,
                delay: 0,
                usingSpringWithDamping: 0.82,
                initialSpringVelocity: 0.4,
                options: [.allowUserInteraction, .beginFromCurrentState]
            ) { [weak self] in
                self?.playerContainer.transform = .identity
                self?.playerContainer.alpha = 1.0
            }
        } else {
            playerContainer.transform = .identity
            playerContainer.alpha = 1.0
        }
        onDismissDragProgress?(0)
    }
}

private final class PlayerLayerBackingView: UIView {
    override static var layerClass: AnyClass {
        AVPlayerLayer.self
    }

    var playerLayer: AVPlayerLayer {
        (layer as? AVPlayerLayer) ?? AVPlayerLayer()
    }
}
