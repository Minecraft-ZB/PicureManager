import ImageIO
import PictureManagerCore
import SwiftUI
import UIKit

/// Low-memory single-frame GIF player powered by `ImageIO` (`CGImageSource`) + `CADisplayLink`.
///
/// Memory & lifecycle guarantees:
/// - Never expands GIF frames into an in-memory `[UIImage]` array; decodes only the active frame on demand.
/// - Normalizes frame delays (`< 0.02s` falls back to `0.1s`).
/// - Immediately invalidates `CADisplayLink` when offscreen, dismissed, or app enters background.
/// - Supports single-tap chrome toggle and pull-down-to-dismiss matching `InteractivePhotoView`.
public struct AnimatedGIFView: View {
    public let item: PictureItem
    public let isActivePage: Bool
    public let onSingleTap: (() -> Void)?
    public let onDismissDragProgress: ((CGFloat) -> Void)?
    public let onSwipeDownDismiss: (() -> Void)?

    @EnvironmentObject private var container: AppContainer
    @Environment(\.scenePhase) private var scenePhase

    @State private var placeholderImage: UIImage?
    @State private var gifFileURL: URL?
    @State private var isLoading = false
    @State private var loadError: String?

    public init(
        item: PictureItem,
        isActivePage: Bool = true,
        onSingleTap: (() -> Void)? = nil,
        onDismissDragProgress: ((CGFloat) -> Void)? = nil,
        onSwipeDownDismiss: (() -> Void)? = nil
    ) {
        self.item = item
        self.isActivePage = isActivePage
        self.onSingleTap = onSingleTap
        self.onDismissDragProgress = onDismissDragProgress
        self.onSwipeDownDismiss = onSwipeDownDismiss
    }

    public var body: some View {
        ZStack {
            AnimatedGIFCanvasRepresentable(
                contentKey: item.uniqueKey,
                fileURL: gifFileURL,
                placeholderImage: placeholderImage,
                isPlaybackActive: isActivePage && scenePhase == .active,
                onSingleTap: onSingleTap,
                onDismissDragProgress: onDismissDragProgress,
                onSwipeDownDismiss: onSwipeDownDismiss
            )
            .ignoresSafeArea()

            if isLoading && gifFileURL == nil {
                VStack(spacing: 8) {
                    ProgressView()
                        .tint(PMColor.accentTeal)
                        .scaleEffect(1.05)
                    Text(item.hotPresent ? "正在加载动图..." : "☁️ 正在从云盘回源加载动图...")
                        .font(PMFont.caption)
                        .foregroundStyle(PMColor.textSoftWhite)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(
                    RoundedRectangle(cornerRadius: PMRadius.album, style: .continuous)
                        .fill(PMColor.videoControlsBar)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: PMRadius.album, style: .continuous)
                        .strokeBorder(PMColor.divider, lineWidth: 1)
                )
                .allowsHitTesting(false)
            } else if let loadError, gifFileURL == nil, placeholderImage == nil {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 26))
                        .foregroundStyle(PMColor.accentOrange)
                    Text(loadError)
                        .font(PMFont.subtitle)
                        .foregroundStyle(PMColor.textSoftWhite)
                        .multilineTextAlignment(.center)
                }
                .padding(18)
                .background(
                    RoundedRectangle(cornerRadius: PMRadius.album, style: .continuous)
                        .fill(PMColor.bgCard.opacity(0.92))
                )
                .padding(.horizontal, 28)
            }
        }
        .task(id: item.uniqueKey) {
            await loadGIFAssets()
        }
    }

    @MainActor
    private func loadGIFAssets() async {
        loadError = nil
        gifFileURL = nil

        let thumbKey = ViewerUtilities.thumbnailCacheKey(for: item)
        if let cachedThumb = container.remoteImageLoader.cachedImage(cacheKey: thumbKey, category: .thumbnail) {
            placeholderImage = cachedThumb
        } else if !item.thumbUrl.isEmpty {
            if let fetched = try? await container.remoteImageLoader.loadThumb(
                url: item.thumbUrl,
                cacheKey: thumbKey,
                maxPixelSize: 512
            ) {
                guard !Task.isCancelled else { return }
                placeholderImage = fetched
            }
        }

        isLoading = true
        defer { isLoading = false }

        do {
            let localURL = try await container.remoteImageLoader.loadOriginalFile(item: item)
            guard !Task.isCancelled else { return }
            gifFileURL = localURL
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            loadError = "GIF 加载失败：\(error.localizedDescription)"
        }
    }
}

// MARK: - UIViewRepresentable Backing Canvas

private struct AnimatedGIFCanvasRepresentable: UIViewRepresentable {
    let contentKey: String
    let fileURL: URL?
    let placeholderImage: UIImage?
    let isPlaybackActive: Bool
    let onSingleTap: (() -> Void)?
    let onDismissDragProgress: ((CGFloat) -> Void)?
    let onSwipeDownDismiss: (() -> Void)?

    func makeUIView(context: Context) -> AnimatedGIFContainerView {
        _ = context
        let view = AnimatedGIFContainerView()
        view.onSingleTap = onSingleTap
        view.onDismissDragProgress = onDismissDragProgress
        view.onSwipeDownDismiss = onSwipeDownDismiss
        view.update(
            contentKey: contentKey,
            fileURL: fileURL,
            placeholderImage: placeholderImage,
            isPlaybackActive: isPlaybackActive
        )
        return view
    }

    func updateUIView(_ uiView: AnimatedGIFContainerView, context: Context) {
        _ = context
        uiView.onSingleTap = onSingleTap
        uiView.onDismissDragProgress = onDismissDragProgress
        uiView.onSwipeDownDismiss = onSwipeDownDismiss
        uiView.update(
            contentKey: contentKey,
            fileURL: fileURL,
            placeholderImage: placeholderImage,
            isPlaybackActive: isPlaybackActive
        )
    }

    static func dismantleUIView(_ uiView: AnimatedGIFContainerView, coordinator: ()) {
        _ = coordinator
        uiView.teardown()
    }
}

/// Weak proxy breaking the `CADisplayLink` retain cycle while staying strictly on `@MainActor`.
@MainActor
private final class GIFDisplayLinkProxy: NSObject {
    weak var owner: AnimatedGIFContainerView?

    @objc func handleDisplayTick(_ link: CADisplayLink) {
        owner?.stepAnimation(link: link)
    }
}

@MainActor
private final class AnimatedGIFContainerView: UIView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    private static let minValidDelay: Double = 0.02
    private static let fallbackDelay: Double = 0.10
    private static let maxDecodePixelSize: Int = 2048
    private static let minZoom: CGFloat = 1.0
    private static let maxZoom: CGFloat = 4.5
    private static let doubleTapZoom: CGFloat = 2.4
    private static let dismissThreshold: CGFloat = 130.0
    private static let dismissMinFlingDistance: CGFloat = 20.0
    private static let dismissFlingVelocity: CGFloat = 1050.0

    var onSingleTap: (() -> Void)?
    var onDismissDragProgress: ((CGFloat) -> Void)?
    var onSwipeDownDismiss: (() -> Void)?

    private let scrollView = UIScrollView()
    private let imageView = UIImageView()
    private let displayLinkProxy = GIFDisplayLinkProxy()
    private var displayLink: CADisplayLink?
    private var backgroundObserver: (any NSObjectProtocol)?
    private var foregroundObserver: (any NSObjectProtocol)?

    private var currentContentKey: String = ""
    private var loadedFileURL: URL?
    private var imageSource: CGImageSource?
    private var frameDelays: [Double] = []
    private var frameCount: Int = 0
    private var currentFrameIndex: Int = 0
    private var accumulatedTime: Double = 0
    private var shouldPlay: Bool = false
    private var wasPlaybackActive: Bool = false

    private var lastBoundsSize: CGSize = .zero
    private var lastFittedImageSize: CGSize = .zero
    private var zoomAnimator: UIViewPropertyAnimator?

    private lazy var doubleTapGesture = UITapGestureRecognizer(
        target: self,
        action: #selector(handleDoubleTap(_:))
    )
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

        scrollView.backgroundColor = .clear
        scrollView.delegate = self
        scrollView.minimumZoomScale = Self.minZoom
        scrollView.maximumZoomScale = Self.maxZoom
        scrollView.bouncesZoom = true
        scrollView.alwaysBounceHorizontal = false
        scrollView.alwaysBounceVertical = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.decelerationRate = .fast
        addSubview(scrollView)

        imageView.contentMode = .scaleAspectFit
        imageView.clipsToBounds = true
        imageView.backgroundColor = .clear
        imageView.isUserInteractionEnabled = false
        scrollView.addSubview(imageView)

        displayLinkProxy.owner = self

        doubleTapGesture.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTapGesture)

        singleTapGesture.numberOfTapsRequired = 1
        singleTapGesture.require(toFail: doubleTapGesture)
        scrollView.addGestureRecognizer(singleTapGesture)

        dismissPanGesture.maximumNumberOfTouches = 1
        dismissPanGesture.delegate = self
        addGestureRecognizer(dismissPanGesture)

        installLifecycleObservers()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard !isDismissDragging && !isDismissing else { return }
        if bounds.size != lastBoundsSize {
            lastBoundsSize = bounds.size
            scrollView.transform = .identity
            scrollView.alpha = 1.0
            scrollView.frame = bounds
            if scrollView.zoomScale <= 1.01 {
                layoutImageAtRest()
            } else {
                centerImageView()
            }
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            destroyDisplayLink()
        } else {
            syncDisplayLinkState()
        }
    }

    func update(
        contentKey: String,
        fileURL: URL?,
        placeholderImage: UIImage?,
        isPlaybackActive: Bool
    ) {
        let keyChanged = (contentKey != currentContentKey)
        if keyChanged {
            currentContentKey = contentKey
            resetZoom()
        } else if wasPlaybackActive && !isPlaybackActive && scrollView.zoomScale > 1.01 {
            resetZoom()
        }
        wasPlaybackActive = isPlaybackActive
        shouldPlay = isPlaybackActive

        if loadedFileURL != fileURL || keyChanged {
            loadedFileURL = fileURL
            loadImageSource(from: fileURL, fallbackPlaceholder: placeholderImage)
        } else if imageSource == nil, let placeholderImage, imageView.image !== placeholderImage {
            imageView.image = placeholderImage
            if scrollView.zoomScale <= 1.01 {
                layoutImageAtRest()
            }
        }

        syncDisplayLinkState()
    }

    func resetZoom() {
        zoomAnimator?.stopAnimation(true)
        zoomAnimator = nil
        isDismissDragging = false
        crossedDismissThreshold = false
        isDismissing = false
        scrollView.layer.removeAllAnimations()
        scrollView.transform = .identity
        scrollView.alpha = 1.0
        scrollView.zoomScale = Self.minZoom
        scrollView.contentOffset = .zero
        lastFittedImageSize = .zero
        layoutImageAtRest()
        onDismissDragProgress?(0)
    }

    func teardown() {
        shouldPlay = false
        wasPlaybackActive = false
        destroyDisplayLink()
        removeLifecycleObservers()
        zoomAnimator?.stopAnimation(true)
        zoomAnimator = nil
        imageSource = nil
        frameDelays.removeAll()
        frameCount = 0
        currentFrameIndex = 0
        accumulatedTime = 0
        loadedFileURL = nil
        currentContentKey = ""
        lastFittedImageSize = .zero
        imageView.image = nil
        scrollView.zoomScale = Self.minZoom
        scrollView.contentOffset = .zero
    }

    // MARK: - Aspect-Fit Layout & Zoom Helpers

    private func layoutImageAtRest() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        scrollView.frame = bounds
        scrollView.zoomScale = Self.minZoom

        guard let image = imageView.image, image.size.width > 0, image.size.height > 0 else {
            imageView.frame = bounds
            scrollView.contentSize = bounds.size
            lastFittedImageSize = .zero
            return
        }

        let widthRatio = bounds.width / image.size.width
        let heightRatio = bounds.height / image.size.height
        let fitScale = min(widthRatio, heightRatio)
        let fitWidth = max(1, floor(image.size.width * fitScale))
        let fitHeight = max(1, floor(image.size.height * fitScale))

        imageView.frame = CGRect(x: 0, y: 0, width: fitWidth, height: fitHeight)
        scrollView.contentSize = CGSize(width: fitWidth, height: fitHeight)
        scrollView.contentOffset = .zero
        lastFittedImageSize = image.size
        centerImageView()
    }

    private func centerImageView() {
        let boundsSize = scrollView.bounds.size
        let contentSize = scrollView.contentSize
        let offsetX = max((boundsSize.width - contentSize.width) * 0.5, 0)
        let offsetY = max((boundsSize.height - contentSize.height) * 0.5, 0)
        imageView.center = CGPoint(
            x: contentSize.width * 0.5 + offsetX,
            y: contentSize.height * 0.5 + offsetY
        )
    }

    // MARK: - UIScrollViewDelegate

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        imageView.image == nil ? nil : imageView
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerImageView()
    }

    func scrollViewDidEndZooming(
        _ scrollView: UIScrollView,
        with view: UIView?,
        atScale scale: CGFloat
    ) {
        _ = view
        if scale <= 1.03 && scale != Self.minZoom {
            animateZoomReset()
        }
    }

    // MARK: - ImageIO Single-Frame Decoding

    private func loadImageSource(from fileURL: URL?, fallbackPlaceholder: UIImage?) {
        destroyDisplayLink()
        imageSource = nil
        frameDelays.removeAll()
        frameCount = 0
        currentFrameIndex = 0
        accumulatedTime = 0

        guard let fileURL else {
            imageView.image = fallbackPlaceholder
            if scrollView.zoomScale <= 1.01 {
                layoutImageAtRest()
            }
            return
        }

        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
        ]
        guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, sourceOptions as CFDictionary) else {
            imageView.image = fallbackPlaceholder
            if scrollView.zoomScale <= 1.01 {
                layoutImageAtRest()
            }
            return
        }

        let count = CGImageSourceGetCount(source)
        guard count > 0 else {
            imageView.image = fallbackPlaceholder
            if scrollView.zoomScale <= 1.01 {
                layoutImageAtRest()
            }
            return
        }

        var delays: [Double] = []
        delays.reserveCapacity(count)
        for idx in 0..<count {
            delays.append(Self.frameDelay(in: source, at: idx))
        }

        imageSource = source
        frameDelays = delays
        frameCount = count
        currentFrameIndex = 0
        accumulatedTime = 0

        renderFrame(at: 0, relayoutIfAtRest: true)
    }

    private func renderFrame(at index: Int, relayoutIfAtRest: Bool = false) {
        guard let source = imageSource, index >= 0, index < frameCount else { return }
        autoreleasepool {
            if let cgImage = decodeSingleFrame(in: source, at: index) {
                let frameImage = UIImage(cgImage: cgImage)
                imageView.image = frameImage
                if relayoutIfAtRest && scrollView.zoomScale <= 1.01 && frameImage.size != lastFittedImageSize {
                    layoutImageAtRest()
                }
            }
        }
    }

    private func decodeSingleFrame(in source: CGImageSource, at index: Int) -> CGImage? {
        if let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
           let pixelWidth = properties[kCGImagePropertyPixelWidth] as? Int,
           let pixelHeight = properties[kCGImagePropertyPixelHeight] as? Int,
           max(pixelWidth, pixelHeight) > Self.maxDecodePixelSize {
            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: Self.maxDecodePixelSize,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceShouldCache: false,
            ]
            if let downsampled = CGImageSourceCreateThumbnailAtIndex(source, index, thumbOptions as CFDictionary) {
                return downsampled
            }
        }

        let decodeOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateImageAtIndex(source, index, decodeOptions as CFDictionary)
    }

    private static func frameDelay(in source: CGImageSource, at index: Int) -> Double {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] else {
            return fallbackDelay
        }
        let gifDict = props[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let webpDict = props[kCGImagePropertyWebPDictionary] as? [CFString: Any]
        let rawDelay: Double? =
            (gifDict?[kCGImagePropertyGIFUnclampedDelayTime] as? Double)
            ?? (gifDict?[kCGImagePropertyGIFDelayTime] as? Double)
            ?? (webpDict?[kCGImagePropertyWebPUnclampedDelayTime] as? Double)
            ?? (webpDict?[kCGImagePropertyWebPDelayTime] as? Double)

        guard let delay = rawDelay, delay >= minValidDelay else {
            return fallbackDelay
        }
        return delay
    }

    // MARK: - CADisplayLink Lifecycle

    private func syncDisplayLinkState() {
        let appActive = UIApplication.shared.applicationState == .active
        let canAnimate = shouldPlay && appActive && window != nil && frameCount > 1 && imageSource != nil
        if canAnimate {
            if displayLink == nil {
                let link = CADisplayLink(
                    target: displayLinkProxy,
                    selector: #selector(GIFDisplayLinkProxy.handleDisplayTick(_:))
                )
                link.add(to: .main, forMode: .common)
                displayLink = link
            }
        } else {
            destroyDisplayLink()
        }
    }

    private func destroyDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    func stepAnimation(link: CADisplayLink) {
        guard frameCount > 1, !frameDelays.isEmpty else {
            destroyDisplayLink()
            return
        }
        let delta = max(0, min(link.targetTimestamp - link.timestamp, 0.25))
        accumulatedTime += delta

        let targetDelay = frameDelays[currentFrameIndex]
        guard accumulatedTime >= targetDelay else { return }

        accumulatedTime -= targetDelay
        if accumulatedTime >= targetDelay {
            accumulatedTime = 0
        }
        currentFrameIndex = (currentFrameIndex + 1) % frameCount
        renderFrame(at: currentFrameIndex)
    }

    private func installLifecycleObservers() {
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.destroyDisplayLink()
            }
        }

        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.syncDisplayLinkState()
            }
        }
    }

    private func removeLifecycleObservers() {
        if let backgroundObserver {
            NotificationCenter.default.removeObserver(backgroundObserver)
            self.backgroundObserver = nil
        }
        if let foregroundObserver {
            NotificationCenter.default.removeObserver(foregroundObserver)
            self.foregroundObserver = nil
        }
    }

    // MARK: - Tap, Focal Double-Tap Zoom & Pull-To-Dismiss Gestures

    @objc private func handleSingleTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended, !isDismissDragging, !isDismissing else { return }
        onSingleTap?()
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended, !isDismissing, imageView.image != nil else { return }
        if isDismissDragging {
            cancelDismissDrag(animated: false)
        }
        PMHaptics.selection()

        if scrollView.zoomScale > 1.15 {
            animateZoomReset()
        } else {
            let tapPoint = gesture.location(in: imageView)
            animateZoom(to: Self.doubleTapZoom, centeredAt: tapPoint)
        }
    }

    private func animateZoomReset() {
        zoomAnimator?.stopAnimation(true)
        let animator = UIViewPropertyAnimator(
            duration: 0.25,
            controlPoint1: CGPoint(x: 0.22, y: 1.0),
            controlPoint2: CGPoint(x: 0.36, y: 1.0)
        ) { [weak self] in
            guard let self else { return }
            self.scrollView.zoomScale = Self.minZoom
            self.centerImageView()
        }
        zoomAnimator = animator
        animator.startAnimation()
    }

    private func animateZoom(to targetScale: CGFloat, centeredAt pointInImage: CGPoint) {
        guard scrollView.bounds.width > 0, scrollView.bounds.height > 0 else { return }
        zoomAnimator?.stopAnimation(true)

        let clampedScale = min(Self.maxZoom, max(Self.minZoom, targetScale))
        let zoomWidth = scrollView.bounds.width / clampedScale
        let zoomHeight = scrollView.bounds.height / clampedScale
        let zoomRect = CGRect(
            x: pointInImage.x - zoomWidth * 0.5,
            y: pointInImage.y - zoomHeight * 0.5,
            width: zoomWidth,
            height: zoomHeight
        )

        let animator = UIViewPropertyAnimator(
            duration: 0.25,
            controlPoint1: CGPoint(x: 0.22, y: 1.0),
            controlPoint2: CGPoint(x: 0.36, y: 1.0)
        ) { [weak self] in
            guard let self else { return }
            self.scrollView.zoom(to: zoomRect, animated: false)
            self.centerImageView()
        }
        zoomAnimator = animator
        animator.startAnimation()
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === dismissPanGesture else {
            return super.gestureRecognizerShouldBegin(gestureRecognizer)
        }
        guard !isDismissing,
              onSwipeDownDismiss != nil,
              scrollView.zoomScale <= 1.01 else {
            return false
        }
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
            isDismissDragging = scrollView.zoomScale <= 1.01
                && translation.y > 10
                && translation.y > abs(translation.x) * 1.2

        case .changed:
            if !isDismissDragging {
                guard scrollView.zoomScale <= 1.01,
                      translation.y > 10,
                      translation.y > abs(translation.x) * 1.2 else {
                    return
                }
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
            let scale = 1.0 - progress * 0.28
            scrollView.transform = CGAffineTransform(translationX: translation.x * 0.32, y: dragY)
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
        destroyDisplayLink()
        onDismissDragProgress?(1.0)

        let targetOffsetY = max(bounds.height, 600) * 0.45
        let animator = UIViewPropertyAnimator(
            duration: 0.19,
            controlPoint1: CGPoint(x: 0.22, y: 1.0),
            controlPoint2: CGPoint(x: 0.36, y: 1.0)
        ) { [weak self] in
            guard let self else { return }
            self.scrollView.transform = CGAffineTransform(translationX: 0, y: targetOffsetY)
                .scaledBy(x: 0.62, y: 0.62)
            self.scrollView.alpha = 0.0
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
                withDuration: 0.26,
                delay: 0,
                usingSpringWithDamping: 0.80,
                initialSpringVelocity: 0.4,
                options: [.allowUserInteraction, .beginFromCurrentState]
            ) { [weak self] in
                self?.scrollView.transform = .identity
                self?.scrollView.alpha = 1.0
            }
        } else {
            scrollView.transform = .identity
            scrollView.alpha = 1.0
        }
        onDismissDragProgress?(0)
    }
}
