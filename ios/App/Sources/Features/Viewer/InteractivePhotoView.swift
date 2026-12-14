import SwiftUI
import UIKit

/// Native 120Hz UIKit `UIScrollView` interactive photo viewer matching Android `InteractivePhotoView.kt`:
/// - Pinch-to-zoom (`1.0x .. 4.5x`, `bouncesZoom = true`)
/// - Double-tap focal-point smooth zoom (`1.0x <-> 2.4x`, 250ms `APPLE_EASE_OUT` + selection haptic)
/// - Single-tap callback to toggle viewer top/bottom chrome
/// - Pull-down-to-dismiss gesture activated ONLY when `zoomScale <= 1.02` (`dy > 10 && dy > abs(dx) * 1.2`)
///   so horizontal paging swipes pass smoothly to the parent pager without conflict.
public struct InteractivePhotoView: UIViewRepresentable {
    public let image: UIImage?
    public let contentKey: String
    public let onSingleTap: (() -> Void)?
    public let onDismissDragProgress: ((CGFloat) -> Void)?
    public let onSwipeDownDismiss: (() -> Void)?

    public init(
        image: UIImage?,
        contentKey: String,
        onSingleTap: (() -> Void)? = nil,
        onDismissDragProgress: ((CGFloat) -> Void)? = nil,
        onSwipeDownDismiss: (() -> Void)? = nil
    ) {
        self.image = image
        self.contentKey = contentKey
        self.onSingleTap = onSingleTap
        self.onDismissDragProgress = onDismissDragProgress
        self.onSwipeDownDismiss = onSwipeDownDismiss
    }

    public func makeUIView(context: Context) -> InteractivePhotoContainerView {
        _ = context
        let view = InteractivePhotoContainerView()
        view.onSingleTap = onSingleTap
        view.onDismissDragProgress = onDismissDragProgress
        view.onSwipeDownDismiss = onSwipeDownDismiss
        view.update(image: image, contentKey: contentKey)
        return view
    }

    public func updateUIView(_ uiView: InteractivePhotoContainerView, context: Context) {
        _ = context
        uiView.onSingleTap = onSingleTap
        uiView.onDismissDragProgress = onDismissDragProgress
        uiView.onSwipeDownDismiss = onSwipeDownDismiss
        uiView.update(image: image, contentKey: contentKey)
    }

    public static func dismantleUIView(_ uiView: InteractivePhotoContainerView, coordinator: ()) {
        _ = coordinator
        uiView.resetStateForReuse()
    }
}

/// Backing `UIView` hosting `UIScrollView`, `UIImageView`, focal double-tap zoom, and pull-to-dismiss pan.
@MainActor
public final class InteractivePhotoContainerView: UIView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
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

    private var currentContentKey: String = ""
    private var lastBoundsSize: CGSize = .zero
    private var zoomAnimator: UIViewPropertyAnimator?
    private var isDismissDragging = false
    private var crossedDismissThreshold = false
    private var isDismissing = false

    override public init(frame: CGRect) {
        super.init(frame: frame)
        configureHierarchy()
        configureGestures()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func configureHierarchy() {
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
    }

    private func configureGestures() {
        doubleTapGesture.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTapGesture)

        singleTapGesture.numberOfTapsRequired = 1
        singleTapGesture.require(toFail: doubleTapGesture)
        scrollView.addGestureRecognizer(singleTapGesture)

        dismissPanGesture.maximumNumberOfTouches = 1
        dismissPanGesture.delegate = self
        addGestureRecognizer(dismissPanGesture)
    }

    override public func layoutSubviews() {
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

    func update(image: UIImage?, contentKey: String) {
        let keyChanged = (contentKey != currentContentKey)
        currentContentKey = contentKey

        if keyChanged {
            resetStateForReuse()
            imageView.image = image
            layoutImageAtRest()
        } else if imageView.image !== image {
            let previousScale = scrollView.zoomScale
            imageView.image = image
            if previousScale <= 1.01 {
                layoutImageAtRest()
            }
        }
    }

    func resetStateForReuse() {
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
        onDismissDragProgress?(0)
    }

    private func layoutImageAtRest() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        scrollView.frame = bounds
        scrollView.zoomScale = Self.minZoom

        guard let image = imageView.image, image.size.width > 0, image.size.height > 0 else {
            imageView.frame = bounds
            scrollView.contentSize = bounds.size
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

    public func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        imageView.image == nil ? nil : imageView
    }

    public func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerImageView()
    }

    public func scrollViewDidEndZooming(
        _ scrollView: UIScrollView,
        with view: UIView?,
        atScale scale: CGFloat
    ) {
        _ = view
        if scale <= 1.03 && scale != Self.minZoom {
            animateZoomReset()
        }
    }

    // MARK: - Tap Gestures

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

    // MARK: - Pull-Down-To-Dismiss Pan Gesture

    override public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === dismissPanGesture else {
            return super.gestureRecognizerShouldBegin(gestureRecognizer)
        }
        guard !isDismissing,
              onSwipeDownDismiss != nil,
              scrollView.zoomScale <= 1.02 else {
            return false
        }
        let velocity = dismissPanGesture.velocity(in: self)
        let translation = dismissPanGesture.translation(in: self)
        let downwardVelocity = velocity.y > 0 && velocity.y > abs(velocity.x) * 1.2
        let downwardTranslation = translation.y > 0 && translation.y > abs(translation.x) * 1.2
        return downwardVelocity || downwardTranslation
    }

    public func gestureRecognizer(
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
                guard scrollView.zoomScale <= 1.02,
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
            let tx = translation.x * 0.32
            scrollView.transform = CGAffineTransform(translationX: tx, y: dragY)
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
