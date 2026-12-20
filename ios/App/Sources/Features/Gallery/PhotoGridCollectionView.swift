import PictureManagerCore
import SwiftUI
import UIKit

/// Native 120Hz UIKit `UICollectionView` backing Gallery Layer 2:
/// - 2–5 column dynamic `UICollectionViewFlowLayout` (2pt spacing, square cells)
/// - `UIPinchGestureRecognizer` zoom (`> 1.22` fewer columns / `< 0.82` more columns)
/// - Long-press to enter multi-select & select item
/// - Synchronous memory-cache hit + `RemoteImageLoader` thumbnail load + off-screen cancellation
/// - Star / private red dot / video duration / GIF / untagged / ordered multi-select blue circle overlays
/// - Automatic pagination trigger at `<= 15` items from bottom and scroll delta callback for immersive chrome.
public struct PhotoGridCollectionView: UIViewRepresentable {
    public let items: [PictureItem]
    public let columns: Int
    public let isMultiSelectMode: Bool
    public let selectionOrderMap: [String: Int]
    public let topInset: CGFloat
    public let bottomInset: CGFloat
    public let scrollToTopToken: UInt64
    public let remoteImageLoader: RemoteImageLoader?
    public let onTapItem: (Int) -> Void
    public let onLongPressItem: (Int) -> Void
    public let onPinchColumnChange: (Int) -> Void
    public let onReachEnd: () -> Void
    public let onScrollDelta: (CGFloat, CGFloat, Bool) -> Void
    public let onScrollIdle: (Bool) -> Void

    public init(
        items: [PictureItem],
        columns: Int,
        isMultiSelectMode: Bool,
        selectionOrderMap: [String: Int],
        topInset: CGFloat,
        bottomInset: CGFloat,
        scrollToTopToken: UInt64,
        remoteImageLoader: RemoteImageLoader?,
        onTapItem: @escaping (Int) -> Void,
        onLongPressItem: @escaping (Int) -> Void,
        onPinchColumnChange: @escaping (Int) -> Void,
        onReachEnd: @escaping () -> Void,
        onScrollDelta: @escaping (CGFloat, CGFloat, Bool) -> Void,
        onScrollIdle: @escaping (Bool) -> Void
    ) {
        self.items = items
        self.columns = columns
        self.isMultiSelectMode = isMultiSelectMode
        self.selectionOrderMap = selectionOrderMap
        self.topInset = topInset
        self.bottomInset = bottomInset
        self.scrollToTopToken = scrollToTopToken
        self.remoteImageLoader = remoteImageLoader
        self.onTapItem = onTapItem
        self.onLongPressItem = onLongPressItem
        self.onPinchColumnChange = onPinchColumnChange
        self.onReachEnd = onReachEnd
        self.onScrollDelta = onScrollDelta
        self.onScrollIdle = onScrollIdle
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    public func makeUIView(context: Context) -> PMPhotoGridUICollectionView {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .vertical
        layout.minimumInteritemSpacing = 2
        layout.minimumLineSpacing = 2
        layout.sectionInset = UIEdgeInsets(top: 2, left: 2, bottom: 2, right: 2)

        let collectionView = PMPhotoGridUICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.backgroundColor = .black
        collectionView.alwaysBounceVertical = true
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.showsVerticalScrollIndicator = true
        collectionView.indicatorStyle = .white
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.contentInset = UIEdgeInsets(top: topInset, left: 0, bottom: bottomInset, right: 0)
        collectionView.verticalScrollIndicatorInsets = UIEdgeInsets(top: topInset, left: 0, bottom: bottomInset, right: 0)
        collectionView.register(PhotoGridCell.self, forCellWithReuseIdentifier: PhotoGridCell.reuseIdentifier)
        collectionView.dataSource = context.coordinator
        collectionView.delegate = context.coordinator

        let pinchGesture = UIPinchGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handlePinch(_:))
        )
        pinchGesture.delegate = context.coordinator
        collectionView.addGestureRecognizer(pinchGesture)
        context.coordinator.pinchGesture = pinchGesture

        let longPressGesture = UILongPressGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleLongPress(_:))
        )
        longPressGesture.minimumPressDuration = 0.38
        longPressGesture.delegate = context.coordinator
        collectionView.addGestureRecognizer(longPressGesture)
        context.coordinator.longPressGesture = longPressGesture

        context.coordinator.collectionView = collectionView
        context.coordinator.lastScrollToTopToken = scrollToTopToken
        return collectionView
    }

    public func updateUIView(_ collectionView: PMPhotoGridUICollectionView, context: Context) {
        let coordinator = context.coordinator
        let previousItems = coordinator.items
        let previousColumns = coordinator.columns
        let previousMultiSelect = coordinator.isMultiSelectMode
        let previousSelection = coordinator.selectionOrderMap
        let previousTopInset = collectionView.contentInset.top
        let previousBottomInset = collectionView.contentInset.bottom

        coordinator.parent = self
        coordinator.items = items
        coordinator.columns = min(5, max(2, columns))
        coordinator.isMultiSelectMode = isMultiSelectMode
        coordinator.selectionOrderMap = selectionOrderMap
        coordinator.remoteImageLoader = remoteImageLoader

        // 1. Update insets without triggering false scroll deltas.
        let topChanged = abs(previousTopInset - topInset) > 0.5
        let bottomChanged = abs(previousBottomInset - bottomInset) > 0.5
        if topChanged || bottomChanged {
            let wasAtTop = collectionView.contentOffset.y <= -previousTopInset + 4
            coordinator.isAdjustingInsets = true
            let newInsets = UIEdgeInsets(top: topInset, left: 0, bottom: bottomInset, right: 0)
            collectionView.contentInset = newInsets
            collectionView.verticalScrollIndicatorInsets = newInsets
            if topChanged && wasAtTop {
                collectionView.setContentOffset(CGPoint(x: 0, y: -topInset), animated: false)
                coordinator.lastContentOffsetY = -topInset
            }
            coordinator.isAdjustingInsets = false
        }

        // 2. Efficient item diffing to preserve 120Hz scrolling and avoid thumbnail flashes.
        let itemChange = Self.classifyItemChange(from: previousItems, to: items)
        switch itemChange {
        case .unchanged:
            break
        case let .inPlaceMetadataChanged(indices):
            for index in indices {
                let indexPath = IndexPath(item: index, section: 0)
                if let cell = collectionView.cellForItem(at: indexPath) as? PhotoGridCell {
                    let item = items[index]
                    cell.configure(
                        item: item,
                        columns: coordinator.columns,
                        isMultiSelectMode: isMultiSelectMode,
                        selectionIndex: selectionOrderMap[item.uniqueKey],
                        remoteImageLoader: remoteImageLoader
                    )
                }
            }
        case let .appended(startIndex):
            let newIndexPaths = (startIndex..<items.count).map { IndexPath(item: $0, section: 0) }
            if !newIndexPaths.isEmpty {
                UIView.performWithoutAnimation {
                    collectionView.insertItems(at: newIndexPaths)
                }
            }
        case .fullReload:
            collectionView.reloadData()
        }

        // 3. Smooth animated layout update anchored to focal item when column count changes.
        if previousColumns != coordinator.columns {
            let wasAtTop = (collectionView.contentOffset.y + collectionView.contentInset.top) <= 4
            let anchorIndexPath: IndexPath? = {
                if let pending = coordinator.pendingPinchAnchorIndexPath,
                   pending.item < items.count {
                    return pending
                }
                let visibleMidY = collectionView.contentOffset.y
                    + collectionView.contentInset.top
                    + max(0, collectionView.bounds.height - collectionView.contentInset.top) * 0.35
                let probePoint = CGPoint(x: collectionView.bounds.midX, y: visibleMidY)
                if let hit = collectionView.indexPathForItem(at: probePoint), hit.item < items.count {
                    return hit
                }
                let sortedVisible = collectionView.indexPathsForVisibleItems.sorted()
                if !sortedVisible.isEmpty {
                    let mid = sortedVisible[sortedVisible.count / 2]
                    return mid.item < items.count ? mid : nil
                }
                return nil
            }()
            coordinator.pendingPinchAnchorIndexPath = nil

            if let layout = collectionView.collectionViewLayout as? UICollectionViewFlowLayout {
                coordinator.isAdjustingInsets = true
                UIView.animate(
                    withDuration: 0.22,
                    delay: 0,
                    usingSpringWithDamping: 0.88,
                    initialSpringVelocity: 0.4,
                    options: [.allowUserInteraction]
                ) {
                    layout.invalidateLayout()
                    collectionView.layoutIfNeeded()
                    if wasAtTop {
                        collectionView.setContentOffset(
                            CGPoint(x: 0, y: -collectionView.contentInset.top),
                            animated: false
                        )
                    } else if let anchor = anchorIndexPath, anchor.item < items.count {
                        collectionView.scrollToItem(at: anchor, at: .centeredVertically, animated: false)
                    }
                }
                coordinator.lastContentOffsetY = collectionView.contentOffset.y
                coordinator.isAdjustingInsets = false
            }
            for case let cell as PhotoGridCell in collectionView.visibleCells {
                if let indexPath = collectionView.indexPath(for: cell), indexPath.item < items.count {
                    let item = items[indexPath.item]
                    cell.updateOverlays(
                        item: item,
                        columns: coordinator.columns,
                        isMultiSelectMode: isMultiSelectMode,
                        selectionIndex: selectionOrderMap[item.uniqueKey]
                    )
                }
            }
        } else if previousMultiSelect != isMultiSelectMode || previousSelection != selectionOrderMap {
            // Instant 120Hz in-place badge update without reloading thumbnails.
            for case let cell as PhotoGridCell in collectionView.visibleCells {
                if let indexPath = collectionView.indexPath(for: cell), indexPath.item < items.count {
                    let item = items[indexPath.item]
                    cell.updateOverlays(
                        item: item,
                        columns: coordinator.columns,
                        isMultiSelectMode: isMultiSelectMode,
                        selectionIndex: selectionOrderMap[item.uniqueKey]
                    )
                }
            }
        }

        // 4. Scroll-to-top when a new album/search/sort/filter resets the dataset.
        if coordinator.lastScrollToTopToken != scrollToTopToken {
            coordinator.lastScrollToTopToken = scrollToTopToken
            coordinator.isAdjustingInsets = true
            let topOffset = CGPoint(x: 0, y: -collectionView.contentInset.top)
            collectionView.setContentOffset(topOffset, animated: false)
            coordinator.lastContentOffsetY = topOffset.y
            coordinator.isAdjustingInsets = false
        }
    }

    private enum ItemChangeKind {
        case unchanged
        case inPlaceMetadataChanged([Int])
        case appended(Int)
        case fullReload
    }

    private static func classifyItemChange(
        from oldItems: [PictureItem],
        to newItems: [PictureItem]
    ) -> ItemChangeKind {
        if oldItems.count == newItems.count {
            var changedMetadataIndices: [Int] = []
            for idx in 0..<oldItems.count {
                if oldItems[idx].uniqueKey != newItems[idx].uniqueKey {
                    return .fullReload
                }
                if oldItems[idx] != newItems[idx] {
                    changedMetadataIndices.append(idx)
                }
            }
            return changedMetadataIndices.isEmpty ? .unchanged : .inPlaceMetadataChanged(changedMetadataIndices)
        }

        if !oldItems.isEmpty && newItems.count > oldItems.count {
            var isStrictAppend = true
            for idx in 0..<oldItems.count where oldItems[idx].uniqueKey != newItems[idx].uniqueKey {
                isStrictAppend = false
                break
            }
            if isStrictAppend {
                return .appended(oldItems.count)
            }
        }
        return .fullReload
    }

    // MARK: - Coordinator

    @MainActor
    public final class Coordinator: NSObject,
        UICollectionViewDataSource,
        UICollectionViewDelegateFlowLayout,
        UIGestureRecognizerDelegate
    {
        var parent: PhotoGridCollectionView
        var items: [PictureItem]
        var columns: Int
        var isMultiSelectMode: Bool
        var selectionOrderMap: [String: Int]
        var remoteImageLoader: RemoteImageLoader?
        weak var collectionView: PMPhotoGridUICollectionView?
        weak var pinchGesture: UIPinchGestureRecognizer?
        weak var longPressGesture: UILongPressGestureRecognizer?

        var isAdjustingInsets = false
        var isPinching = false
        var pendingPinchAnchorIndexPath: IndexPath?
        var lastContentOffsetY: CGFloat = 0
        var lastScrollToTopToken: UInt64 = 0
        private var hasScaledInCurrentPinch = false

        init(parent: PhotoGridCollectionView) {
            self.parent = parent
            self.items = parent.items
            self.columns = min(5, max(2, parent.columns))
            self.isMultiSelectMode = parent.isMultiSelectMode
            self.selectionOrderMap = parent.selectionOrderMap
            self.remoteImageLoader = parent.remoteImageLoader
        }

        // MARK: DataSource

        public func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
            items.count
        }

        public func collectionView(
            _ collectionView: UICollectionView,
            cellForItemAt indexPath: IndexPath
        ) -> UICollectionViewCell {
            guard let cell = collectionView.dequeueReusableCell(
                withReuseIdentifier: PhotoGridCell.reuseIdentifier,
                for: indexPath
            ) as? PhotoGridCell else {
                return UICollectionViewCell()
            }
            guard indexPath.item < items.count else { return cell }
            let item = items[indexPath.item]
            cell.configure(
                item: item,
                columns: columns,
                isMultiSelectMode: isMultiSelectMode,
                selectionIndex: selectionOrderMap[item.uniqueKey],
                remoteImageLoader: remoteImageLoader
            )
            return cell
        }

        // MARK: Delegate & Layout

        public func collectionView(
            _ collectionView: UICollectionView,
            layout collectionViewLayout: UICollectionViewLayout,
            sizeForItemAt indexPath: IndexPath
        ) -> CGSize {
            let spacing: CGFloat = 2
            let horizontalInset: CGFloat = 4
            let colCount = CGFloat(max(2, min(5, columns)))
            let availableWidth = max(1, collectionView.bounds.width - horizontalInset - spacing * (colCount - 1))
            let side = max(48, floor(availableWidth / colCount))
            return CGSize(width: side, height: side)
        }

        public func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            guard indexPath.item < items.count else { return }
            parent.onTapItem(indexPath.item)
        }

        public func collectionView(
            _ collectionView: UICollectionView,
            willDisplay cell: UICollectionViewCell,
            forItemAt indexPath: IndexPath
        ) {
            if !items.isEmpty && indexPath.item >= items.count - 15 {
                parent.onReachEnd()
            }
        }

        public func collectionView(
            _ collectionView: UICollectionView,
            didEndDisplaying cell: UICollectionViewCell,
            forItemAt indexPath: IndexPath
        ) {
            if let photoCell = cell as? PhotoGridCell {
                photoCell.cancelImageLoad()
            }
        }

        // MARK: Scroll Tracking

        public func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            lastContentOffsetY = scrollView.contentOffset.y
        }

        public func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard !isAdjustingInsets && !isPinching else {
                lastContentOffsetY = scrollView.contentOffset.y
                return
            }
            let currentY = scrollView.contentOffset.y
            let topInset = scrollView.contentInset.top
            let effectiveOffsetY = currentY + topInset
            let isAtTop = effectiveOffsetY <= 2
            let dy = currentY - lastContentOffsetY
            lastContentOffsetY = currentY

            // Ignore rubber-band over-scroll above top or below bottom.
            let maxOffsetY = max(-topInset, scrollView.contentSize.height + scrollView.contentInset.bottom - scrollView.bounds.height)
            let isOverscrollingTop = currentY < -topInset
            let isOverscrollingBottom = currentY > maxOffsetY + 2

            if !isOverscrollingTop && !isOverscrollingBottom && abs(dy) > 0.25 {
                parent.onScrollDelta(dy, effectiveOffsetY, isAtTop)
            } else if isAtTop {
                parent.onScrollDelta(0, 0, true)
            }
        }

        public func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            let isAtTop = (scrollView.contentOffset.y + scrollView.contentInset.top) <= 2
            parent.onScrollIdle(isAtTop)
        }

        public func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate {
                let isAtTop = (scrollView.contentOffset.y + scrollView.contentInset.top) <= 2
                parent.onScrollIdle(isAtTop)
            }
        }

        // MARK: Pinch & Long-Press Gestures

        @objc func handlePinch(_ gesture: UIPinchGestureRecognizer) {
            switch gesture.state {
            case .began:
                isPinching = true
                hasScaledInCurrentPinch = false
                if let cv = collectionView {
                    let center = gesture.location(in: cv)
                    pendingPinchAnchorIndexPath = cv.indexPathForItem(at: center)
                    // Arrest any active scroll momentum immediately so pinch stays locked to the focal area.
                    cv.setContentOffset(cv.contentOffset, animated: false)
                    lastContentOffsetY = cv.contentOffset.y
                }
            case .changed:
                guard !hasScaledInCurrentPinch else { return }
                if pendingPinchAnchorIndexPath == nil, let cv = collectionView {
                    pendingPinchAnchorIndexPath = cv.indexPathForItem(at: gesture.location(in: cv))
                }
                if gesture.scale > 1.22 && columns > 2 {
                    hasScaledInCurrentPinch = true
                    parent.onPinchColumnChange(columns - 1)
                } else if gesture.scale < 0.82 && columns < 5 {
                    hasScaledInCurrentPinch = true
                    parent.onPinchColumnChange(columns + 1)
                }
            case .ended, .cancelled, .failed:
                hasScaledInCurrentPinch = false
                isPinching = false
                if let cv = collectionView {
                    lastContentOffsetY = cv.contentOffset.y
                }
            default:
                break
            }
        }

        @objc func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
            guard gesture.state == .began, let collectionView else { return }
            let location = gesture.location(in: collectionView)
            guard let indexPath = collectionView.indexPathForItem(at: location),
                  indexPath.item < items.count else {
                return
            }
            PMHaptics.medium()
            parent.onLongPressItem(indexPath.item)
        }

        public func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            _ = (gestureRecognizer, otherGestureRecognizer)
            // Never allow pinch-to-zoom and vertical scroll pan to compete simultaneously.
            return false
        }
    }
}

// MARK: - Bounds-Aware Collection View Subclass

public final class PMPhotoGridUICollectionView: UICollectionView {
    private var lastLaidOutWidth: CGFloat = 0

    public override func layoutSubviews() {
        super.layoutSubviews()
        if abs(bounds.width - lastLaidOutWidth) > 0.5 && bounds.width > 0 {
            lastLaidOutWidth = bounds.width
            collectionViewLayout.invalidateLayout()
        }
    }
}

// MARK: - Square Photo Grid Cell

@MainActor
private final class PhotoGridCell: UICollectionViewCell {
    static let reuseIdentifier = "PMPhotoGridCell"

    private let imageView = UIImageView()
    private let selectionScrimView = UIView()
    private let selectionBorderView = UIView()
    private let topLeftStack = UIStackView()
    private let privateDotView = UIView()
    private let starBadgeLabel = InsetPillLabel()
    private let mediaBadgeLabel = InsetPillLabel()
    private let untaggedBadgeLabel = InsetPillLabel()
    private let selectionBadgeLabel = UILabel()

    private var representedKey: String = ""
    private var loadTask: Task<Void, Never>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        cancelImageLoad()
        representedKey = ""
        imageView.image = nil
        selectionScrimView.isHidden = true
        selectionBorderView.isHidden = true
        privateDotView.isHidden = true
        starBadgeLabel.isHidden = true
        mediaBadgeLabel.isHidden = true
        untaggedBadgeLabel.isHidden = true
        selectionBadgeLabel.isHidden = true
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil {
            cancelImageLoad()
        }
    }

    func cancelImageLoad() {
        loadTask?.cancel()
        loadTask = nil
    }

    func configure(
        item: PictureItem,
        columns: Int,
        isMultiSelectMode: Bool,
        selectionIndex: Int?,
        remoteImageLoader: RemoteImageLoader?
    ) {
        updateOverlays(
            item: item,
            columns: columns,
            isMultiSelectMode: isMultiSelectMode,
            selectionIndex: selectionIndex
        )

        let nextKey = "\(item.uniqueKey)|\(item.thumbUrl)"
        if representedKey == nextKey && imageView.image != nil {
            return
        }

        cancelImageLoad()
        representedKey = nextKey

        let cacheKey = ViewerUtilities.thumbnailCacheKey(for: item)
        if let loader = remoteImageLoader,
           let cached = loader.cachedImage(cacheKey: cacheKey, category: .thumbnail) {
            imageView.image = cached
            return
        }

        imageView.image = nil
        let thumbURL = item.thumbUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !thumbURL.isEmpty, let loader = remoteImageLoader else { return }

        loadTask = Task { [weak self] in
            do {
                let decoded = try await loader.loadThumb(
                    url: thumbURL,
                    cacheKey: cacheKey,
                    maxPixelSize: 512
                )
                guard !Task.isCancelled, let self, self.representedKey == nextKey else { return }
                self.imageView.image = decoded
            } catch {
                // Keep dark cell surface silently on transient thumbnail errors.
            }
        }
    }

    func updateOverlays(
        item: PictureItem,
        columns: Int,
        isMultiSelectMode: Bool,
        selectionIndex: Int?
    ) {
        let compact = columns >= 4
        privateDotView.isHidden = !item.isPrivate
        starBadgeLabel.isHidden = !item.starred
        starBadgeLabel.font = .systemFont(ofSize: compact ? 9 : 10.5, weight: .bold)

        if item.isGif {
            mediaBadgeLabel.text = "GIF"
            mediaBadgeLabel.font = .systemFont(ofSize: compact ? 9 : 10.5, weight: .bold)
            mediaBadgeLabel.backgroundColor = UIColor(pmHex: 0x7C3AED, alpha: 0.82)
            mediaBadgeLabel.layer.borderWidth = 0
            mediaBadgeLabel.isHidden = false
        } else if item.isVideo {
            let duration = item.formatDuration()
            mediaBadgeLabel.text = duration.isEmpty ? "▶ 视频" : "▶ \(duration)"
            mediaBadgeLabel.font = .systemFont(ofSize: compact ? 9 : 10.5, weight: .bold)
            mediaBadgeLabel.backgroundColor = UIColor(pmHex: 0x0F172A, alpha: 0.82)
            mediaBadgeLabel.layer.borderColor = UIColor(pmHex: 0x38BDF8).cgColor
            mediaBadgeLabel.layer.borderWidth = 1
            mediaBadgeLabel.isHidden = false
        } else {
            mediaBadgeLabel.isHidden = true
        }

        let untagged = Self.isItemUntagged(item)
        untaggedBadgeLabel.isHidden = !untagged
        if untagged {
            untaggedBadgeLabel.text = columns >= 5 ? "🏷️" : "未标"
            untaggedBadgeLabel.font = .systemFont(ofSize: compact ? 8.5 : 9.5, weight: .bold)
        }

        let isSelected = selectionIndex != nil
        selectionScrimView.isHidden = !(isMultiSelectMode && isSelected)
        selectionBorderView.isHidden = !(isMultiSelectMode && isSelected)
        selectionBadgeLabel.isHidden = !isMultiSelectMode

        if isMultiSelectMode {
            if let selectionIndex {
                selectionBadgeLabel.text = "\(selectionIndex)"
                selectionBadgeLabel.backgroundColor = UIColor(pmHex: 0x0A84FF)
                selectionBadgeLabel.layer.borderColor = UIColor(pmHex: 0x7DD3FC).cgColor
            } else {
                selectionBadgeLabel.text = ""
                selectionBadgeLabel.backgroundColor = UIColor(pmHex: 0x0F172A, alpha: 0.62)
                selectionBadgeLabel.layer.borderColor = UIColor(pmHex: 0xE2E8F0).cgColor
            }
        }
    }

    private func setupViews() {
        contentView.backgroundColor = UIColor(pmHex: 0x111827)
        contentView.clipsToBounds = true

        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(imageView)

        selectionScrimView.backgroundColor = UIColor(pmHex: 0x0284C7, alpha: 0.33)
        selectionScrimView.isUserInteractionEnabled = false
        selectionScrimView.isHidden = true
        selectionScrimView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(selectionScrimView)

        selectionBorderView.backgroundColor = .clear
        selectionBorderView.layer.borderColor = UIColor(pmHex: 0x0A84FF).cgColor
        selectionBorderView.layer.borderWidth = 2
        selectionBorderView.isUserInteractionEnabled = false
        selectionBorderView.isHidden = true
        selectionBorderView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(selectionBorderView)

        topLeftStack.axis = .horizontal
        topLeftStack.alignment = .center
        topLeftStack.spacing = 4
        topLeftStack.isUserInteractionEnabled = false
        topLeftStack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(topLeftStack)

        privateDotView.backgroundColor = UIColor(pmHex: 0xFF453A)
        privateDotView.layer.cornerRadius = 4.5
        privateDotView.layer.borderColor = UIColor.white.cgColor
        privateDotView.layer.borderWidth = 1.2
        privateDotView.isHidden = true
        privateDotView.translatesAutoresizingMaskIntoConstraints = false
        topLeftStack.addArrangedSubview(privateDotView)

        starBadgeLabel.text = "⭐"
        starBadgeLabel.textInsets = UIEdgeInsets(top: 1, left: 4, bottom: 1, right: 4)
        starBadgeLabel.backgroundColor = UIColor(pmHex: 0x0F172A, alpha: 0.72)
        starBadgeLabel.layer.cornerRadius = 5
        starBadgeLabel.layer.borderColor = UIColor(pmHex: 0xF59E0B).cgColor
        starBadgeLabel.layer.borderWidth = 1
        starBadgeLabel.clipsToBounds = true
        starBadgeLabel.isHidden = true
        topLeftStack.addArrangedSubview(starBadgeLabel)

        mediaBadgeLabel.textColor = .white
        mediaBadgeLabel.textInsets = UIEdgeInsets(top: 1.5, left: 5, bottom: 1.5, right: 5)
        mediaBadgeLabel.layer.cornerRadius = 4
        mediaBadgeLabel.clipsToBounds = true
        mediaBadgeLabel.isUserInteractionEnabled = false
        mediaBadgeLabel.isHidden = true
        mediaBadgeLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(mediaBadgeLabel)

        untaggedBadgeLabel.text = "未标"
        untaggedBadgeLabel.textColor = UIColor(pmHex: 0xFDE68A)
        untaggedBadgeLabel.textInsets = UIEdgeInsets(top: 1.5, left: 4, bottom: 1.5, right: 4)
        untaggedBadgeLabel.backgroundColor = UIColor(pmHex: 0x1C1917, alpha: 0.84)
        untaggedBadgeLabel.layer.cornerRadius = 4
        untaggedBadgeLabel.layer.borderColor = UIColor(pmHex: 0xF59E0B, alpha: 0.75).cgColor
        untaggedBadgeLabel.layer.borderWidth = 0.8
        untaggedBadgeLabel.clipsToBounds = true
        untaggedBadgeLabel.isUserInteractionEnabled = false
        untaggedBadgeLabel.isHidden = true
        untaggedBadgeLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(untaggedBadgeLabel)

        selectionBadgeLabel.font = .systemFont(ofSize: 11.5, weight: .bold)
        selectionBadgeLabel.textColor = .white
        selectionBadgeLabel.textAlignment = .center
        selectionBadgeLabel.layer.cornerRadius = 12
        selectionBadgeLabel.layer.borderWidth = 1.5
        selectionBadgeLabel.clipsToBounds = true
        selectionBadgeLabel.isUserInteractionEnabled = false
        selectionBadgeLabel.isHidden = true
        selectionBadgeLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(selectionBadgeLabel)

        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: contentView.topAnchor),
            imageView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            imageView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            selectionScrimView.topAnchor.constraint(equalTo: contentView.topAnchor),
            selectionScrimView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            selectionScrimView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            selectionScrimView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            selectionBorderView.topAnchor.constraint(equalTo: contentView.topAnchor),
            selectionBorderView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            selectionBorderView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            selectionBorderView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            privateDotView.widthAnchor.constraint(equalToConstant: 9),
            privateDotView.heightAnchor.constraint(equalToConstant: 9),

            topLeftStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 4),
            topLeftStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 4),

            mediaBadgeLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 4),
            mediaBadgeLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -4),

            untaggedBadgeLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -4),
            untaggedBadgeLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -4),

            selectionBadgeLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 5),
            selectionBadgeLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -5),
            selectionBadgeLabel.widthAnchor.constraint(equalToConstant: 24),
            selectionBadgeLabel.heightAnchor.constraint(equalToConstant: 24),
        ])
    }

    /// Strictly aligns with backend `isItemUntagged` semantics in `services/picture-api/server.mjs`.
    private static func isItemUntagged(_ item: PictureItem) -> Bool {
        if !item.userTags.isEmpty { return false }
        let status = item.tagStatus.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hasStructured = !item.brand.isEmpty || !item.model.isEmpty || !item.kit.isEmpty || !item.parts.isEmpty
        if status == "pending" || status == "manual" || status == "disabled" || status == "failed" {
            return !hasStructured
        }
        return !hasStructured && item.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

private final class InsetPillLabel: UILabel {
    var textInsets = UIEdgeInsets(top: 1, left: 4, bottom: 1, right: 4)

    override func drawText(in rect: CGRect) {
        super.drawText(in: rect.inset(by: textInsets))
    }

    override var intrinsicContentSize: CGSize {
        let base = super.intrinsicContentSize
        return CGSize(
            width: base.width + textInsets.left + textInsets.right,
            height: base.height + textInsets.top + textInsets.bottom
        )
    }
}
