import Foundation
import PictureManagerCore
import UIKit
import UniformTypeIdentifiers

// MARK: - Cupertino Dark Mode Palette (Keyboard Extension Local Tokens)

private enum KeyboardPalette {
    static let canvas = UIColor(red: 11.0 / 255.0, green: 13.0 / 255.0, blue: 18.0 / 255.0, alpha: 1.0) // #0B0D12
    static let card = UIColor(red: 22.0 / 255.0, green: 24.0 / 255.0, blue: 31.0 / 255.0, alpha: 1.0) // #16181F
    static let modal = UIColor(red: 20.0 / 255.0, green: 22.0 / 255.0, blue: 29.0 / 255.0, alpha: 0.96) // #14161D
    static let input = UIColor(red: 26.0 / 255.0, green: 29.0 / 255.0, blue: 38.0 / 255.0, alpha: 1.0) // #1A1D26
    static let secondaryButton = UIColor(red: 35.0 / 255.0, green: 38.0 / 255.0, blue: 50.0 / 255.0, alpha: 1.0) // #232632
    static let border = UIColor(red: 38.0 / 255.0, green: 41.0 / 255.0, blue: 54.0 / 255.0, alpha: 1.0) // #262936
    static let borderStrong = UIColor(red: 53.0 / 255.0, green: 57.0 / 255.0, blue: 74.0 / 255.0, alpha: 1.0) // #35394A
    static let divider = UIColor(red: 30.0 / 255.0, green: 33.0 / 255.0, blue: 43.0 / 255.0, alpha: 1.0) // #1E212B

    static let accentBlue = UIColor(red: 10.0 / 255.0, green: 132.0 / 255.0, blue: 255.0 / 255.0, alpha: 1.0) // #0A84FF
    static let accentSky = UIColor(red: 56.0 / 255.0, green: 189.0 / 255.0, blue: 248.0 / 255.0, alpha: 1.0) // #38BDF8
    static let accentGreen = UIColor(red: 48.0 / 255.0, green: 209.0 / 255.0, blue: 88.0 / 255.0, alpha: 1.0) // #30D158
    static let accentOrange = UIColor(red: 255.0 / 255.0, green: 159.0 / 255.0, blue: 10.0 / 255.0, alpha: 1.0) // #FF9F0A
    static let accentRed = UIColor(red: 255.0 / 255.0, green: 69.0 / 255.0, blue: 58.0 / 255.0, alpha: 1.0) // #FF453A
    static let gifPurple = UIColor(red: 124.0 / 255.0, green: 58.0 / 255.0, blue: 237.0 / 255.0, alpha: 0.88) // #7C3AED

    static let textPrimary = UIColor.white
    static let textSoftWhite = UIColor(red: 229.0 / 255.0, green: 229.0 / 255.0, blue: 234.0 / 255.0, alpha: 1.0) // #E5E5EA
    static let textSecondary = UIColor(red: 152.0 / 255.0, green: 152.0 / 255.0, blue: 159.0 / 255.0, alpha: 1.0) // #98989F
}

// MARK: - Lightweight Dependency Bundle

private struct KeyboardDependencies: Sendable {
    let apiClient: APIClient
    let keychainStore: KeychainStore
    let preferencesStore: AppPreferencesStore
    let thumbnailLoader: KeyboardThumbnailLoader
    private let standardSession: URLSession
    private let transferSession: URLSession

    static func makeDefault() -> KeyboardDependencies {
        let mainBundleId = resolveMainBundleIdentifier()
        let appGroupId = AppGroupConstants.appGroupIdentifier(bundleIdentifier: mainBundleId)

        let keychain = KeychainStore(service: mainBundleId, accessGroup: appGroupId)
        let preferences = AppPreferencesStore(
            appGroupIdentifier: appGroupId,
            keychain: keychain
        )
        let diskCache = DiskMediaCache(
            directoryURL: StoragePaths.defaultCachesDirectory(appGroupIdentifier: appGroupId),
            memoryLimitBytes: 0,
            diskLimitBytes: MediaCacheBudget.keyboardExtensionDiskLimitBytes
        )

        let standardSession = URLSession(
            configuration: URLSessionFactory.makeConfiguration(
                requestTimeout: 25,
                resourceTimeout: 45
            ) { config in
                config.httpMaximumConnectionsPerHost = 3
            }
        )
        let transferSession = URLSession(
            configuration: URLSessionFactory.makeConfiguration(
                requestTimeout: 60,
                resourceTimeout: 120
            ) { config in
                config.httpMaximumConnectionsPerHost = 2
            }
        )
        let sessions = URLSessionFactory(
            standardSession: standardSession,
            aiSearchSession: standardSession,
            transferSession: transferSession,
            streamSession: transferSession,
            chunkCompleteSession: transferSession
        )
        let apiClient = APIClient(sessions: sessions)
        let thumbnailLoader = KeyboardThumbnailLoader(
            apiClient: apiClient,
            diskCache: diskCache
        )

        return KeyboardDependencies(
            apiClient: apiClient,
            keychainStore: keychain,
            preferencesStore: preferences,
            thumbnailLoader: thumbnailLoader,
            standardSession: standardSession,
            transferSession: transferSession
        )
    }

    func invalidateSessions() {
        standardSession.finishTasksAndInvalidate()
        transferSession.finishTasksAndInvalidate()
    }

    private static func resolveMainBundleIdentifier() -> String {
        let raw = (Bundle.main.bundleIdentifier ?? AppGroupConstants.defaultBundleIdentifier)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.hasSuffix(".keyboard") {
            let stripped = String(raw.dropLast(".keyboard".count))
            return stripped.isEmpty ? AppGroupConstants.defaultBundleIdentifier : stripped
        }
        return raw.isEmpty ? AppGroupConstants.defaultBundleIdentifier : raw
    }
}

// MARK: - Filter Picker Model

private enum KeyboardFilterTarget: Equatable {
    case all
    case library(id: String, name: String)
    case folders([String])

    var buttonTitle: String {
        switch self {
        case .all:
            return "📁 目录"
        case let .library(_, name):
            return "📚 \(name)"
        case let .folders(names):
            if names.count == 1, let first = names.first {
                return "📁 \(first)"
            }
            return names.isEmpty ? "📁 目录" : "📁 \(names.count)目录"
        }
    }

    var isActive: Bool {
        switch self {
        case .all:
            return false
        case .library:
            return true
        case let .folders(names):
            return !names.isEmpty
        }
    }

    var selectedFolderNames: [String] {
        if case let .folders(names) = self {
            return names
        }
        return []
    }
}

private enum FilterPickerRowKind: Equatable {
    case all
    case library(id: String, name: String)
    case folder(String)
}

private struct FilterPickerOption: Equatable {
    let kind: FilterPickerRowKind
    let title: String
    let countText: String
}

// MARK: - Custom Keyboard View Controller (D1-A + D2-A)

/// Pure UIKit Custom Keyboard Extension for in-WeChat quick photo search and one-tap clipboard copy.
///
/// Architectural invariants:
/// - Pure lightweight UIKit (zero SwiftUI / zero AVFoundation / zero Sync engine) to stay well below
///   the iOS 40–70 MB Keyboard Extension Jetsam cap.
/// - Strict D2-A privacy compliance: NEVER reads `UIPasteboard.general` on launch or timers; only reads
///   clipboard text when the user explicitly taps the `📋 粘贴搜图` button.
/// - Defaults to `SearchScope.sample` to prevent accidentally sending private family photos to clients.
/// - Strict `APPLICATION_EXTENSION_API_ONLY = YES` (zero `UIApplication` usage).
final class KeyboardViewController: UIInputViewController {
    private static let portraitHeight: CGFloat = 308
    private static let compactHeight: CGFloat = 256
    private static let pageSize: Int = 30
    private static let maxLoadedItems: Int = 180
    private static let chipDebounceNanoseconds: UInt64 = 200_000_000
    private static let maxOriginalCopyBytes: Int64 = 15 * 1024 * 1024
    private static let maxPastedQueryCharacters: Int = 120

    private let deps = KeyboardDependencies.makeDefault()

    // Session & Search State
    private var serverUrl: String = ""
    private var apiToken: String = ""
    private var isConfigured: Bool = false
    private var currentQuery: String = ""
    private var activeFilter: KeyboardFilterTarget = .all
    private var lastSyncedAppGroupFolders: [String]?
    private var folders: [FolderItem] = []
    private var libraries: [LibraryInfo] = []
    private var filterOptions: [FilterPickerOption] = []

    private var items: [PictureItem] = []
    private var totalCount: Int = 0
    private var isLoadingInitial: Bool = false
    private var isLoadingMore: Bool = false
    private var lastErrorMessage: String?
    private var searchGeneration: UInt64 = 0
    private var copyingItemKey: String?
    private var previewingItem: PictureItem?
    private var lastDisappearDate: Date?
    private var lastGridWidth: CGFloat = 0

    // Cancellable Async Tasks
    private var sessionTask: Task<Void, Never>?
    private var debounceTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private var metadataTask: Task<Void, Never>?
    private var copyTask: Task<Void, Never>?
    private var previewLoadTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?

    // Height Constraint
    private var keyboardHeightConstraint: NSLayoutConstraint?

    // Main Content Container (Visible when hasFullAccess && isConfigured)
    private let mainContainerView = UIView()
    private let topBarStack = UIStackView()
    private let globeButton = UIButton(type: .system)
    private let queryCapsuleButton = UIButton(type: .custom)
    private let queryLabel = UILabel()
    private let queryCountBadge = UILabel()
    private let pasteSearchButton = UIButton(type: .system)
    private let folderFilterButton = UIButton(type: .system)
    private let clearButton = UIButton(type: .system)

    private let chipsScrollView = UIScrollView()
    private let chipsStackView = UIStackView()
    private var chipButtons: [(chip: String, button: UIButton)] = []

    private let dividerView = UIView()
    private let gridLayout = UICollectionViewFlowLayout()
    private lazy var gridCollectionView = UICollectionView(frame: .zero, collectionViewLayout: gridLayout)

    private let gridStateStack = UIStackView()
    private let gridSpinner = UIActivityIndicatorView(style: .medium)
    private let gridStateLabel = UILabel()
    private let gridRetryButton = UIButton(type: .system)

    // Inline Folder/Library Dropdown Overlay
    private let filterBackdropView = UIView()
    private let filterCardView = UIView()
    private let filterHeaderLabel = UILabel()
    private let filterCloseButton = UIButton(type: .system)
    private let filterTableView = UITableView(frame: .zero, style: .plain)
    private var filterBackdropTapGesture: UITapGestureRecognizer?

    // Lightweight Long-Press Quick Preview Overlay (<= 480px transient decode)
    private let previewBackdropView = UIView()
    private let previewCardView = UIView()
    private let previewImageContainer = UIView()
    private let previewImageView = UIImageView()
    private let previewSpinner = UIActivityIndicatorView(style: .medium)
    private let previewMediaBadgeLabel = UILabel()
    private let previewTitleLabel = UILabel()
    private let previewMetaLabel = UILabel()
    private let previewTagsLabel = UILabel()
    private let previewCopyButton = UIButton(type: .system)
    private let previewCloseButton = UIButton(type: .system)
    private var previewBackdropTapGesture: UITapGestureRecognizer?

    // Gate Card (Used for !hasFullAccess and Unconfigured/Unauthenticated states)
    private let gateContainerView = UIView()
    private let gateCardView = UIView()
    private let gateTitleLabel = UILabel()
    private let gateMessageLabel = UILabel()
    private let gatePrivacyLabel = UILabel()
    private let gateGlobeButton = UIButton(type: .system)
    private let gateRefreshButton = UIButton(type: .system)

    // Top Floating Dark Toast
    private let toastContainerView = UIView()
    private let toastLabel = UILabel()

    deinit {
        deps.invalidateSessions()
    }

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = KeyboardPalette.canvas

        configureHeightConstraint()
        buildMainInterface()
        buildFilterDropdownOverlay()
        buildQuickPreviewOverlay()
        buildGateInterface()
        buildToastOverlay()
        updateInputModeSwitchKeyVisibility()
        applyCurrentVisualState()
        refreshAccessAndSession()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        updatePreferredHeightForTraitCollection()
        updateInputModeSwitchKeyVisibility()
        refreshAccessAndSession()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        lastDisappearDate = Date()
        dismissQuickPreview()
        cancelTransientWork(cancelSession: false)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateInputModeSwitchKeyVisibility()
        let width = gridCollectionView.bounds.width
        if width > 0, abs(width - lastGridWidth) > 0.5 {
            lastGridWidth = width
            gridLayout.invalidateLayout()
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateInputModeSwitchKeyVisibility()
        if previousTraitCollection?.verticalSizeClass != traitCollection.verticalSizeClass {
            updatePreferredHeightForTraitCollection()
        }
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        dismissQuickPreview()
        copyTask?.cancel()
        copyTask = nil
        copyingItemKey = nil

        for cell in gridCollectionView.visibleCells {
            if let photoCell = cell as? KeyboardPhotoCell {
                photoCell.cancelPendingLoad()
                photoCell.setCopying(false)
            }
        }

        // Purge the 8 MiB decoded NSCache synchronously on the main thread before Jetsam re-checks RAM.
        deps.thumbnailLoader.clearDecodedMemoryCacheImmediately()
        let loader = deps.thumbnailLoader
        Task {
            await loader.handleMemoryWarning()
        }
        showToast("内存紧张，已释放缩略图缓存", duration: 1.8)
    }

    // MARK: - Layout Setup

    private func configureHeightConstraint() {
        let initialHeight = traitCollection.verticalSizeClass == .compact ? Self.compactHeight : Self.portraitHeight
        let constraint = view.heightAnchor.constraint(equalToConstant: initialHeight)
        constraint.priority = UILayoutPriority(999)
        constraint.isActive = true
        keyboardHeightConstraint = constraint
    }

    private func updatePreferredHeightForTraitCollection() {
        let target = traitCollection.verticalSizeClass == .compact ? Self.compactHeight : Self.portraitHeight
        if keyboardHeightConstraint?.constant != target {
            keyboardHeightConstraint?.constant = target
        }
    }

    /// Respects `UIInputViewController.needsInputModeSwitchKey` so Face ID iPhones with a system bottom
    /// globe key do not display a duplicate globe button, while Home-button iPhones and iPads keep it visible.
    private func updateInputModeSwitchKeyVisibility() {
        let showGlobe = needsInputModeSwitchKey
        if globeButton.isHidden == showGlobe {
            globeButton.isHidden = !showGlobe
        }
        if gateGlobeButton.isHidden == showGlobe {
            gateGlobeButton.isHidden = !showGlobe
        }
    }

    private func buildMainInterface() {
        mainContainerView.translatesAutoresizingMaskIntoConstraints = false
        mainContainerView.backgroundColor = KeyboardPalette.canvas
        view.addSubview(mainContainerView)

        NSLayoutConstraint.activate([
            mainContainerView.topAnchor.constraint(equalTo: view.topAnchor),
            mainContainerView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            mainContainerView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            mainContainerView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        buildTopToolbar()
        buildQuickChipsBar()
        buildThumbnailGrid()
    }

    private func buildTopToolbar() {
        topBarStack.translatesAutoresizingMaskIntoConstraints = false
        topBarStack.axis = .horizontal
        topBarStack.alignment = .center
        topBarStack.distribution = .fill
        topBarStack.spacing = 6

        // 1. Globe button (switch input mode)
        styleToolbarButton(
            globeButton,
            title: "🌐",
            backgroundColor: KeyboardPalette.secondaryButton,
            borderColor: KeyboardPalette.borderStrong,
            textColor: KeyboardPalette.textPrimary,
            fontSize: 15
        )
        globeButton.accessibilityLabel = "切换键盘"
        globeButton.addTarget(self, action: #selector(handleGlobeTouchEvent(_:with:)), for: .allTouchEvents)
        globeButton.widthAnchor.constraint(equalToConstant: 34).isActive = true
        globeButton.heightAnchor.constraint(equalToConstant: 32).isActive = true

        // 2. Query capsule (accumulated keywords + hit count)
        queryCapsuleButton.translatesAutoresizingMaskIntoConstraints = false
        queryCapsuleButton.backgroundColor = KeyboardPalette.input
        queryCapsuleButton.layer.cornerRadius = 10
        queryCapsuleButton.layer.borderWidth = 0.75
        queryCapsuleButton.layer.borderColor = KeyboardPalette.border.cgColor
        queryCapsuleButton.addTarget(self, action: #selector(handleQueryCapsuleTap), for: .touchUpInside)
        queryCapsuleButton.setContentHuggingPriority(.defaultLow, for: .horizontal)
        queryCapsuleButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        queryCapsuleButton.heightAnchor.constraint(equalToConstant: 32).isActive = true

        queryLabel.translatesAutoresizingMaskIntoConstraints = false
        queryLabel.font = .systemFont(ofSize: 12, weight: .medium)
        queryLabel.textColor = KeyboardPalette.textSecondary
        queryLabel.lineBreakMode = .byTruncatingTail
        queryLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        queryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        queryCountBadge.translatesAutoresizingMaskIntoConstraints = false
        queryCountBadge.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        queryCountBadge.textColor = KeyboardPalette.accentSky
        queryCountBadge.textAlignment = .right
        queryCountBadge.setContentHuggingPriority(.required, for: .horizontal)
        queryCountBadge.setContentCompressionResistancePriority(.required, for: .horizontal)

        let capsuleStack = UIStackView(arrangedSubviews: [queryLabel, queryCountBadge])
        capsuleStack.translatesAutoresizingMaskIntoConstraints = false
        capsuleStack.axis = .horizontal
        capsuleStack.alignment = .center
        capsuleStack.spacing = 4
        capsuleStack.isUserInteractionEnabled = false
        queryCapsuleButton.addSubview(capsuleStack)

        NSLayoutConstraint.activate([
            capsuleStack.leadingAnchor.constraint(equalTo: queryCapsuleButton.leadingAnchor, constant: 8),
            capsuleStack.trailingAnchor.constraint(equalTo: queryCapsuleButton.trailingAnchor, constant: -8),
            capsuleStack.topAnchor.constraint(equalTo: queryCapsuleButton.topAnchor),
            capsuleStack.bottomAnchor.constraint(equalTo: queryCapsuleButton.bottomAnchor),
        ])

        // 3. Explicit paste-and-search button (D2-A strict: ONLY place reading UIPasteboard)
        styleToolbarButton(
            pasteSearchButton,
            title: "📋 粘贴搜图",
            backgroundColor: KeyboardPalette.accentBlue.withAlphaComponent(0.18),
            borderColor: KeyboardPalette.accentBlue.withAlphaComponent(0.55),
            textColor: KeyboardPalette.accentSky,
            fontSize: 11.5,
            horizontalPadding: 8
        )
        pasteSearchButton.addTarget(self, action: #selector(handlePasteSearchTap), for: .touchUpInside)
        pasteSearchButton.heightAnchor.constraint(equalToConstant: 32).isActive = true

        // 4. Folder/Library switcher capsule
        styleToolbarButton(
            folderFilterButton,
            title: KeyboardFilterTarget.all.buttonTitle,
            backgroundColor: KeyboardPalette.secondaryButton,
            borderColor: KeyboardPalette.borderStrong,
            textColor: KeyboardPalette.textSoftWhite,
            fontSize: 11.5,
            horizontalPadding: 8
        )
        folderFilterButton.titleLabel?.lineBreakMode = .byTruncatingTail
        folderFilterButton.addTarget(self, action: #selector(handleFolderFilterTap), for: .touchUpInside)
        folderFilterButton.heightAnchor.constraint(equalToConstant: 32).isActive = true
        folderFilterButton.widthAnchor.constraint(lessThanOrEqualToConstant: 86).isActive = true

        // 5. Clear button
        styleToolbarButton(
            clearButton,
            title: "× 清空",
            backgroundColor: KeyboardPalette.secondaryButton,
            borderColor: KeyboardPalette.borderStrong,
            textColor: KeyboardPalette.textSecondary,
            fontSize: 11.5,
            horizontalPadding: 7
        )
        clearButton.addTarget(self, action: #selector(handleClearTap), for: .touchUpInside)
        clearButton.heightAnchor.constraint(equalToConstant: 32).isActive = true

        topBarStack.addArrangedSubview(globeButton)
        topBarStack.addArrangedSubview(queryCapsuleButton)
        topBarStack.addArrangedSubview(pasteSearchButton)
        topBarStack.addArrangedSubview(folderFilterButton)
        topBarStack.addArrangedSubview(clearButton)

        mainContainerView.addSubview(topBarStack)
        NSLayoutConstraint.activate([
            topBarStack.topAnchor.constraint(equalTo: mainContainerView.topAnchor, constant: 6),
            topBarStack.leadingAnchor.constraint(equalTo: mainContainerView.leadingAnchor, constant: 8),
            topBarStack.trailingAnchor.constraint(equalTo: mainContainerView.trailingAnchor, constant: -8),
            topBarStack.heightAnchor.constraint(equalToConstant: 34),
        ])
    }

    private func buildQuickChipsBar() {
        chipsScrollView.translatesAutoresizingMaskIntoConstraints = false
        chipsScrollView.showsHorizontalScrollIndicator = false
        chipsScrollView.showsVerticalScrollIndicator = false
        chipsScrollView.alwaysBounceHorizontal = true
        chipsScrollView.alwaysBounceVertical = false
        chipsScrollView.contentInsetAdjustmentBehavior = .never
        chipsScrollView.contentInset = UIEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            chipsScrollView.topEdgeEffect.isHidden = true
            chipsScrollView.bottomEdgeEffect.isHidden = true
            chipsScrollView.leftEdgeEffect.isHidden = true
            chipsScrollView.rightEdgeEffect.isHidden = true
        }
        #endif

        chipsStackView.translatesAutoresizingMaskIntoConstraints = false
        chipsStackView.axis = .horizontal
        chipsStackView.alignment = .center
        chipsStackView.spacing = 6

        chipsScrollView.addSubview(chipsStackView)
        mainContainerView.addSubview(chipsScrollView)

        chipButtons.removeAll()
        for (index, chip) in QuickChips.defaults.enumerated() {
            let button = KeyboardChipButton(title: chip)
            button.translatesAutoresizingMaskIntoConstraints = false
            button.tag = index
            button.addTarget(self, action: #selector(handleQuickChipTap(_:)), for: .touchUpInside)
            chipsStackView.addArrangedSubview(button)
            chipButtons.append((chip: chip, button: button))
        }

        dividerView.translatesAutoresizingMaskIntoConstraints = false
        dividerView.backgroundColor = KeyboardPalette.divider
        mainContainerView.addSubview(dividerView)

        NSLayoutConstraint.activate([
            chipsScrollView.topAnchor.constraint(equalTo: topBarStack.bottomAnchor, constant: 5),
            chipsScrollView.leadingAnchor.constraint(equalTo: mainContainerView.leadingAnchor),
            chipsScrollView.trailingAnchor.constraint(equalTo: mainContainerView.trailingAnchor),
            chipsScrollView.heightAnchor.constraint(equalToConstant: 32),

            chipsStackView.topAnchor.constraint(equalTo: chipsScrollView.contentLayoutGuide.topAnchor),
            chipsStackView.bottomAnchor.constraint(equalTo: chipsScrollView.contentLayoutGuide.bottomAnchor),
            chipsStackView.leadingAnchor.constraint(equalTo: chipsScrollView.contentLayoutGuide.leadingAnchor),
            chipsStackView.trailingAnchor.constraint(equalTo: chipsScrollView.contentLayoutGuide.trailingAnchor),
            chipsStackView.heightAnchor.constraint(equalTo: chipsScrollView.frameLayoutGuide.heightAnchor),

            dividerView.topAnchor.constraint(equalTo: chipsScrollView.bottomAnchor, constant: 3),
            dividerView.leadingAnchor.constraint(equalTo: mainContainerView.leadingAnchor),
            dividerView.trailingAnchor.constraint(equalTo: mainContainerView.trailingAnchor),
            dividerView.heightAnchor.constraint(equalToConstant: 0.5),
        ])
    }

    private func buildThumbnailGrid() {
        gridLayout.scrollDirection = .vertical
        gridLayout.minimumInteritemSpacing = 4
        gridLayout.minimumLineSpacing = 4
        gridLayout.sectionInset = UIEdgeInsets(top: 6, left: 8, bottom: 8, right: 8)

        gridCollectionView.translatesAutoresizingMaskIntoConstraints = false
        gridCollectionView.backgroundColor = KeyboardPalette.canvas
        gridCollectionView.alwaysBounceVertical = true
        gridCollectionView.indicatorStyle = .white
        gridCollectionView.register(KeyboardPhotoCell.self, forCellWithReuseIdentifier: KeyboardPhotoCell.reuseIdentifier)
        gridCollectionView.dataSource = self
        gridCollectionView.delegate = self

        let longPressGesture = UILongPressGestureRecognizer(
            target: self,
            action: #selector(handleGridLongPress(_:))
        )
        longPressGesture.minimumPressDuration = 0.38
        gridCollectionView.addGestureRecognizer(longPressGesture)

        mainContainerView.addSubview(gridCollectionView)

        // Centered empty/loading/error state overlay over grid
        gridStateStack.translatesAutoresizingMaskIntoConstraints = false
        gridStateStack.axis = .vertical
        gridStateStack.alignment = .center
        gridStateStack.spacing = 8
        gridStateStack.isHidden = true

        gridSpinner.color = KeyboardPalette.accentBlue
        gridSpinner.hidesWhenStopped = true

        gridStateLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        gridStateLabel.textColor = KeyboardPalette.textSecondary
        gridStateLabel.textAlignment = .center
        gridStateLabel.numberOfLines = 2

        styleToolbarButton(
            gridRetryButton,
            title: "🔄 重新加载",
            backgroundColor: KeyboardPalette.secondaryButton,
            borderColor: KeyboardPalette.borderStrong,
            textColor: KeyboardPalette.textPrimary,
            fontSize: 12,
            horizontalPadding: 14
        )
        gridRetryButton.heightAnchor.constraint(equalToConstant: 30).isActive = true
        gridRetryButton.addTarget(self, action: #selector(handleRetryTap), for: .touchUpInside)

        gridStateStack.addArrangedSubview(gridSpinner)
        gridStateStack.addArrangedSubview(gridStateLabel)
        gridStateStack.addArrangedSubview(gridRetryButton)
        mainContainerView.addSubview(gridStateStack)

        NSLayoutConstraint.activate([
            gridCollectionView.topAnchor.constraint(equalTo: dividerView.bottomAnchor),
            gridCollectionView.leadingAnchor.constraint(equalTo: mainContainerView.leadingAnchor),
            gridCollectionView.trailingAnchor.constraint(equalTo: mainContainerView.trailingAnchor),
            gridCollectionView.bottomAnchor.constraint(equalTo: mainContainerView.bottomAnchor),

            gridStateStack.centerXAnchor.constraint(equalTo: gridCollectionView.centerXAnchor),
            gridStateStack.centerYAnchor.constraint(equalTo: gridCollectionView.centerYAnchor),
            gridStateStack.leadingAnchor.constraint(greaterThanOrEqualTo: mainContainerView.leadingAnchor, constant: 20),
            gridStateStack.trailingAnchor.constraint(lessThanOrEqualTo: mainContainerView.trailingAnchor, constant: -20),
        ])
    }

    private func buildFilterDropdownOverlay() {
        filterBackdropView.translatesAutoresizingMaskIntoConstraints = false
        filterBackdropView.backgroundColor = UIColor.black.withAlphaComponent(0.56)
        filterBackdropView.isHidden = true

        let dismissTap = UITapGestureRecognizer(target: self, action: #selector(handleFilterBackdropTap))
        dismissTap.cancelsTouchesInView = false
        dismissTap.delegate = self
        filterBackdropView.addGestureRecognizer(dismissTap)
        filterBackdropTapGesture = dismissTap

        filterCardView.translatesAutoresizingMaskIntoConstraints = false
        filterCardView.backgroundColor = KeyboardPalette.modal
        filterCardView.layer.cornerRadius = 14
        filterCardView.layer.borderWidth = 0.75
        filterCardView.layer.borderColor = KeyboardPalette.borderStrong.cgColor
        filterCardView.clipsToBounds = true

        let headerBar = UIView()
        headerBar.translatesAutoresizingMaskIntoConstraints = false
        headerBar.backgroundColor = KeyboardPalette.card

        filterHeaderLabel.translatesAutoresizingMaskIntoConstraints = false
        filterHeaderLabel.text = "筛选范围（图库单选 · 目录可多选）"
        filterHeaderLabel.font = .systemFont(ofSize: 12.5, weight: .bold)
        filterHeaderLabel.textColor = KeyboardPalette.textPrimary

        filterCloseButton.translatesAutoresizingMaskIntoConstraints = false
        filterCloseButton.setTitle("完成", for: .normal)
        filterCloseButton.setTitleColor(KeyboardPalette.accentBlue, for: .normal)
        filterCloseButton.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
        filterCloseButton.addTarget(self, action: #selector(handleFilterCloseTap), for: .touchUpInside)

        headerBar.addSubview(filterHeaderLabel)
        headerBar.addSubview(filterCloseButton)

        filterTableView.translatesAutoresizingMaskIntoConstraints = false
        filterTableView.backgroundColor = KeyboardPalette.modal
        filterTableView.separatorColor = KeyboardPalette.divider
        filterTableView.separatorInset = UIEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
        filterTableView.rowHeight = 40
        filterTableView.dataSource = self
        filterTableView.delegate = self
        filterTableView.register(KeyboardFilterCell.self, forCellReuseIdentifier: KeyboardFilterCell.reuseIdentifier)

        filterCardView.addSubview(headerBar)
        filterCardView.addSubview(filterTableView)
        filterBackdropView.addSubview(filterCardView)
        mainContainerView.addSubview(filterBackdropView)

        NSLayoutConstraint.activate([
            filterBackdropView.topAnchor.constraint(equalTo: topBarStack.bottomAnchor, constant: 4),
            filterBackdropView.leadingAnchor.constraint(equalTo: mainContainerView.leadingAnchor),
            filterBackdropView.trailingAnchor.constraint(equalTo: mainContainerView.trailingAnchor),
            filterBackdropView.bottomAnchor.constraint(equalTo: mainContainerView.bottomAnchor),

            filterCardView.topAnchor.constraint(equalTo: filterBackdropView.topAnchor, constant: 4),
            filterCardView.leadingAnchor.constraint(equalTo: filterBackdropView.leadingAnchor, constant: 10),
            filterCardView.trailingAnchor.constraint(equalTo: filterBackdropView.trailingAnchor, constant: -10),
            filterCardView.bottomAnchor.constraint(equalTo: filterBackdropView.bottomAnchor, constant: -8),

            headerBar.topAnchor.constraint(equalTo: filterCardView.topAnchor),
            headerBar.leadingAnchor.constraint(equalTo: filterCardView.leadingAnchor),
            headerBar.trailingAnchor.constraint(equalTo: filterCardView.trailingAnchor),
            headerBar.heightAnchor.constraint(equalToConstant: 34),

            filterHeaderLabel.leadingAnchor.constraint(equalTo: headerBar.leadingAnchor, constant: 12),
            filterHeaderLabel.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),

            filterCloseButton.trailingAnchor.constraint(equalTo: headerBar.trailingAnchor, constant: -12),
            filterCloseButton.centerYAnchor.constraint(equalTo: headerBar.centerYAnchor),

            filterTableView.topAnchor.constraint(equalTo: headerBar.bottomAnchor),
            filterTableView.leadingAnchor.constraint(equalTo: filterCardView.leadingAnchor),
            filterTableView.trailingAnchor.constraint(equalTo: filterCardView.trailingAnchor),
            filterTableView.bottomAnchor.constraint(equalTo: filterCardView.bottomAnchor),
        ])
    }

    private func buildQuickPreviewOverlay() {
        previewBackdropView.translatesAutoresizingMaskIntoConstraints = false
        previewBackdropView.backgroundColor = UIColor.black.withAlphaComponent(0.76)
        previewBackdropView.isHidden = true

        let dismissTap = UITapGestureRecognizer(target: self, action: #selector(handlePreviewBackdropTap))
        dismissTap.cancelsTouchesInView = false
        dismissTap.delegate = self
        previewBackdropView.addGestureRecognizer(dismissTap)
        previewBackdropTapGesture = dismissTap

        previewCardView.translatesAutoresizingMaskIntoConstraints = false
        previewCardView.backgroundColor = KeyboardPalette.modal
        previewCardView.layer.cornerRadius = 14
        previewCardView.layer.borderWidth = 1
        previewCardView.layer.borderColor = KeyboardPalette.borderStrong.cgColor
        previewCardView.clipsToBounds = true

        previewImageContainer.translatesAutoresizingMaskIntoConstraints = false
        previewImageContainer.backgroundColor = KeyboardPalette.canvas
        previewImageContainer.layer.cornerRadius = 10
        previewImageContainer.layer.borderWidth = 0.75
        previewImageContainer.layer.borderColor = KeyboardPalette.border.cgColor
        previewImageContainer.clipsToBounds = true

        previewImageView.translatesAutoresizingMaskIntoConstraints = false
        previewImageView.contentMode = .scaleAspectFit
        previewImageView.clipsToBounds = true
        previewImageView.backgroundColor = .clear

        previewSpinner.translatesAutoresizingMaskIntoConstraints = false
        previewSpinner.color = KeyboardPalette.accentSky
        previewSpinner.hidesWhenStopped = true

        previewMediaBadgeLabel.translatesAutoresizingMaskIntoConstraints = false
        previewMediaBadgeLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .bold)
        previewMediaBadgeLabel.textColor = .white
        previewMediaBadgeLabel.layer.cornerRadius = 5
        previewMediaBadgeLabel.clipsToBounds = true
        previewMediaBadgeLabel.isHidden = true

        previewImageContainer.addSubview(previewImageView)
        previewImageContainer.addSubview(previewSpinner)
        previewImageContainer.addSubview(previewMediaBadgeLabel)

        previewTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        previewTitleLabel.font = .systemFont(ofSize: 13, weight: .bold)
        previewTitleLabel.textColor = KeyboardPalette.textPrimary
        previewTitleLabel.numberOfLines = 2
        previewTitleLabel.lineBreakMode = .byTruncatingTail

        previewMetaLabel.translatesAutoresizingMaskIntoConstraints = false
        previewMetaLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        previewMetaLabel.textColor = KeyboardPalette.textSecondary
        previewMetaLabel.numberOfLines = 2
        previewMetaLabel.lineBreakMode = .byTruncatingTail

        previewTagsLabel.translatesAutoresizingMaskIntoConstraints = false
        previewTagsLabel.font = .systemFont(ofSize: 11, weight: .medium)
        previewTagsLabel.textColor = KeyboardPalette.accentSky
        previewTagsLabel.numberOfLines = 3
        previewTagsLabel.lineBreakMode = .byTruncatingTail

        styleToolbarButton(
            previewCopyButton,
            title: "📋 复制发图",
            backgroundColor: KeyboardPalette.accentBlue,
            borderColor: KeyboardPalette.accentSky.withAlphaComponent(0.6),
            textColor: KeyboardPalette.textPrimary,
            fontSize: 12.5,
            horizontalPadding: 10
        )
        previewCopyButton.heightAnchor.constraint(equalToConstant: 36).isActive = true
        previewCopyButton.addTarget(self, action: #selector(handlePreviewCopyTap), for: .touchUpInside)

        styleToolbarButton(
            previewCloseButton,
            title: "✕ 关闭",
            backgroundColor: KeyboardPalette.secondaryButton,
            borderColor: KeyboardPalette.borderStrong,
            textColor: KeyboardPalette.textSoftWhite,
            fontSize: 12,
            horizontalPadding: 10
        )
        previewCloseButton.heightAnchor.constraint(equalToConstant: 32).isActive = true
        previewCloseButton.addTarget(self, action: #selector(handlePreviewCloseTap), for: .touchUpInside)

        let infoStack = UIStackView(arrangedSubviews: [
            previewTitleLabel,
            previewMetaLabel,
            previewTagsLabel,
        ])
        infoStack.translatesAutoresizingMaskIntoConstraints = false
        infoStack.axis = .vertical
        infoStack.alignment = .fill
        infoStack.spacing = 4

        let actionStack = UIStackView(arrangedSubviews: [previewCopyButton, previewCloseButton])
        actionStack.translatesAutoresizingMaskIntoConstraints = false
        actionStack.axis = .vertical
        actionStack.alignment = .fill
        actionStack.spacing = 6

        let rightColumn = UIView()
        rightColumn.translatesAutoresizingMaskIntoConstraints = false
        rightColumn.addSubview(infoStack)
        rightColumn.addSubview(actionStack)

        previewCardView.addSubview(previewImageContainer)
        previewCardView.addSubview(rightColumn)
        previewBackdropView.addSubview(previewCardView)
        mainContainerView.addSubview(previewBackdropView)

        NSLayoutConstraint.activate([
            previewBackdropView.topAnchor.constraint(equalTo: mainContainerView.topAnchor),
            previewBackdropView.leadingAnchor.constraint(equalTo: mainContainerView.leadingAnchor),
            previewBackdropView.trailingAnchor.constraint(equalTo: mainContainerView.trailingAnchor),
            previewBackdropView.bottomAnchor.constraint(equalTo: mainContainerView.bottomAnchor),

            previewCardView.topAnchor.constraint(equalTo: previewBackdropView.topAnchor, constant: 10),
            previewCardView.leadingAnchor.constraint(equalTo: previewBackdropView.leadingAnchor, constant: 10),
            previewCardView.trailingAnchor.constraint(equalTo: previewBackdropView.trailingAnchor, constant: -10),
            previewCardView.bottomAnchor.constraint(equalTo: previewBackdropView.bottomAnchor, constant: -10),

            previewImageContainer.topAnchor.constraint(equalTo: previewCardView.topAnchor, constant: 10),
            previewImageContainer.leadingAnchor.constraint(equalTo: previewCardView.leadingAnchor, constant: 10),
            previewImageContainer.bottomAnchor.constraint(equalTo: previewCardView.bottomAnchor, constant: -10),
            previewImageContainer.widthAnchor.constraint(equalTo: previewCardView.widthAnchor, multiplier: 0.50),

            previewImageView.topAnchor.constraint(equalTo: previewImageContainer.topAnchor, constant: 2),
            previewImageView.leadingAnchor.constraint(equalTo: previewImageContainer.leadingAnchor, constant: 2),
            previewImageView.trailingAnchor.constraint(equalTo: previewImageContainer.trailingAnchor, constant: -2),
            previewImageView.bottomAnchor.constraint(equalTo: previewImageContainer.bottomAnchor, constant: -2),

            previewSpinner.centerXAnchor.constraint(equalTo: previewImageContainer.centerXAnchor),
            previewSpinner.centerYAnchor.constraint(equalTo: previewImageContainer.centerYAnchor),

            previewMediaBadgeLabel.leadingAnchor.constraint(equalTo: previewImageContainer.leadingAnchor, constant: 6),
            previewMediaBadgeLabel.bottomAnchor.constraint(equalTo: previewImageContainer.bottomAnchor, constant: -6),
            previewMediaBadgeLabel.heightAnchor.constraint(equalToConstant: 18),

            rightColumn.topAnchor.constraint(equalTo: previewCardView.topAnchor, constant: 10),
            rightColumn.leadingAnchor.constraint(equalTo: previewImageContainer.trailingAnchor, constant: 10),
            rightColumn.trailingAnchor.constraint(equalTo: previewCardView.trailingAnchor, constant: -10),
            rightColumn.bottomAnchor.constraint(equalTo: previewCardView.bottomAnchor, constant: -10),

            infoStack.topAnchor.constraint(equalTo: rightColumn.topAnchor),
            infoStack.leadingAnchor.constraint(equalTo: rightColumn.leadingAnchor),
            infoStack.trailingAnchor.constraint(equalTo: rightColumn.trailingAnchor),

            actionStack.leadingAnchor.constraint(equalTo: rightColumn.leadingAnchor),
            actionStack.trailingAnchor.constraint(equalTo: rightColumn.trailingAnchor),
            actionStack.bottomAnchor.constraint(equalTo: rightColumn.bottomAnchor),
            actionStack.topAnchor.constraint(greaterThanOrEqualTo: infoStack.bottomAnchor, constant: 8),
        ])
    }

    private func buildGateInterface() {
        gateContainerView.translatesAutoresizingMaskIntoConstraints = false
        gateContainerView.backgroundColor = KeyboardPalette.canvas
        gateContainerView.isHidden = true
        view.addSubview(gateContainerView)

        gateCardView.translatesAutoresizingMaskIntoConstraints = false
        gateCardView.backgroundColor = KeyboardPalette.card
        gateCardView.layer.cornerRadius = 16
        gateCardView.layer.borderWidth = 0.75
        gateCardView.layer.borderColor = KeyboardPalette.border.cgColor
        gateContainerView.addSubview(gateCardView)

        gateTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        gateTitleLabel.font = .systemFont(ofSize: 15, weight: .bold)
        gateTitleLabel.textColor = KeyboardPalette.textPrimary
        gateTitleLabel.textAlignment = .center
        gateTitleLabel.numberOfLines = 1

        gateMessageLabel.translatesAutoresizingMaskIntoConstraints = false
        gateMessageLabel.font = .systemFont(ofSize: 12.5, weight: .regular)
        gateMessageLabel.textColor = KeyboardPalette.textSoftWhite
        gateMessageLabel.textAlignment = .center
        gateMessageLabel.numberOfLines = 4

        gatePrivacyLabel.translatesAutoresizingMaskIntoConstraints = false
        gatePrivacyLabel.font = .systemFont(ofSize: 11, weight: .medium)
        gatePrivacyLabel.textColor = KeyboardPalette.textSecondary
        gatePrivacyLabel.textAlignment = .center
        gatePrivacyLabel.numberOfLines = 2

        styleToolbarButton(
            gateGlobeButton,
            title: "🌐 切换键盘",
            backgroundColor: KeyboardPalette.accentBlue,
            borderColor: KeyboardPalette.accentBlue,
            textColor: KeyboardPalette.textPrimary,
            fontSize: 13,
            horizontalPadding: 16
        )
        gateGlobeButton.layer.cornerRadius = 11
        gateGlobeButton.heightAnchor.constraint(equalToConstant: 36).isActive = true
        gateGlobeButton.addTarget(self, action: #selector(handleGlobeTouchEvent(_:with:)), for: .allTouchEvents)

        styleToolbarButton(
            gateRefreshButton,
            title: "🔄 重新检测",
            backgroundColor: KeyboardPalette.secondaryButton,
            borderColor: KeyboardPalette.borderStrong,
            textColor: KeyboardPalette.textSoftWhite,
            fontSize: 13,
            horizontalPadding: 14
        )
        gateRefreshButton.layer.cornerRadius = 11
        gateRefreshButton.heightAnchor.constraint(equalToConstant: 36).isActive = true
        gateRefreshButton.addTarget(self, action: #selector(handleGateRefreshTap), for: .touchUpInside)

        let buttonStack = UIStackView(arrangedSubviews: [gateGlobeButton, gateRefreshButton])
        buttonStack.translatesAutoresizingMaskIntoConstraints = false
        buttonStack.axis = .horizontal
        buttonStack.alignment = .center
        buttonStack.distribution = .fillEqually
        buttonStack.spacing = 10

        let contentStack = UIStackView(arrangedSubviews: [
            gateTitleLabel,
            gateMessageLabel,
            gatePrivacyLabel,
            buttonStack,
        ])
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.alignment = .fill
        contentStack.spacing = 10
        gateCardView.addSubview(contentStack)

        NSLayoutConstraint.activate([
            gateContainerView.topAnchor.constraint(equalTo: view.topAnchor),
            gateContainerView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            gateContainerView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            gateContainerView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            gateCardView.centerYAnchor.constraint(equalTo: gateContainerView.centerYAnchor),
            gateCardView.leadingAnchor.constraint(equalTo: gateContainerView.leadingAnchor, constant: 14),
            gateCardView.trailingAnchor.constraint(equalTo: gateContainerView.trailingAnchor, constant: -14),

            contentStack.topAnchor.constraint(equalTo: gateCardView.topAnchor, constant: 16),
            contentStack.leadingAnchor.constraint(equalTo: gateCardView.leadingAnchor, constant: 16),
            contentStack.trailingAnchor.constraint(equalTo: gateCardView.trailingAnchor, constant: -16),
            contentStack.bottomAnchor.constraint(equalTo: gateCardView.bottomAnchor, constant: -16),
        ])
    }

    private func buildToastOverlay() {
        toastContainerView.translatesAutoresizingMaskIntoConstraints = false
        toastContainerView.backgroundColor = KeyboardPalette.modal
        toastContainerView.layer.cornerRadius = 14
        toastContainerView.layer.borderWidth = 0.75
        toastContainerView.layer.borderColor = KeyboardPalette.borderStrong.cgColor
        toastContainerView.layer.shadowColor = UIColor.black.cgColor
        toastContainerView.layer.shadowOpacity = 0.45
        toastContainerView.layer.shadowRadius = 8
        toastContainerView.layer.shadowOffset = CGSize(width: 0, height: 3)
        toastContainerView.isUserInteractionEnabled = false
        toastContainerView.alpha = 0
        toastContainerView.isHidden = true

        toastLabel.translatesAutoresizingMaskIntoConstraints = false
        toastLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        toastLabel.textColor = KeyboardPalette.textPrimary
        toastLabel.textAlignment = .center
        toastLabel.numberOfLines = 2

        toastContainerView.addSubview(toastLabel)
        view.addSubview(toastContainerView)

        NSLayoutConstraint.activate([
            toastContainerView.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
            toastContainerView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            toastContainerView.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 12),
            toastContainerView.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -12),

            toastLabel.topAnchor.constraint(equalTo: toastContainerView.topAnchor, constant: 7),
            toastLabel.bottomAnchor.constraint(equalTo: toastContainerView.bottomAnchor, constant: -7),
            toastLabel.leadingAnchor.constraint(equalTo: toastContainerView.leadingAnchor, constant: 12),
            toastLabel.trailingAnchor.constraint(equalTo: toastContainerView.trailingAnchor, constant: -12),
        ])
    }

    private func styleToolbarButton(
        _ button: UIButton,
        title: String,
        backgroundColor: UIColor,
        borderColor: UIColor,
        textColor: UIColor,
        fontSize: CGFloat,
        horizontalPadding: CGFloat = 0
    ) {
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setTitle(title, for: .normal)
        button.setTitleColor(textColor, for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: fontSize, weight: .semibold)
        button.backgroundColor = backgroundColor
        button.layer.cornerRadius = 10
        button.layer.borderWidth = 0.75
        button.layer.borderColor = borderColor.cgColor
        button.clipsToBounds = true
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        if horizontalPadding > 0 {
            var config = UIButton.Configuration.plain()
            config.contentInsets = NSDirectionalEdgeInsets(
                top: 0,
                leading: horizontalPadding,
                bottom: 0,
                trailing: horizontalPadding
            )
            config.titleLineBreakMode = .byTruncatingTail
            config.baseForegroundColor = textColor
            var attributed = AttributedString(title)
            attributed.font = .systemFont(ofSize: fontSize, weight: .semibold)
            config.attributedTitle = attributed
            button.configuration = config
        }
    }

    private func updateButtonTitle(_ button: UIButton, title: String, color: UIColor, fontSize: CGFloat) {
        if var config = button.configuration {
            config.titleLineBreakMode = .byTruncatingTail
            config.baseForegroundColor = color
            var attributed = AttributedString(title)
            attributed.font = .systemFont(ofSize: fontSize, weight: .semibold)
            config.attributedTitle = attributed
            button.configuration = config
        } else {
            button.setTitle(title, for: .normal)
            button.setTitleColor(color, for: .normal)
        }
    }

    // MARK: - Access & App Group Session Loading

    private func refreshAccessAndSession() {
        guard hasFullAccess else {
            cancelTransientWork(cancelSession: true)
            showFullAccessGate()
            return
        }

        sessionTask?.cancel()
        sessionTask = Task { [weak self] in
            guard let self else { return }
            let snapshot = await deps.preferencesStore.loadSnapshot()
            let keychainFallback = await deps.keychainStore.isUsingFallbackDefaultAccessGroup()
            guard !Task.isCancelled else { return }

            let nextServer = snapshot.normalizedServerUrl
            let nextToken = snapshot.apiToken.trimmingCharacters(in: .whitespacesAndNewlines)
            let configured = snapshot.isConfigured

            // Respect D2-A timeout auto-clear if user returns after configured inactivity interval.
            if let disappearedAt = lastDisappearDate,
               snapshot.autoClearSearchEnabled,
               snapshot.autoClearOnTimeout,
               !currentQuery.isEmpty,
               Date().timeIntervalSince(disappearedAt) >= TimeInterval(snapshot.autoClearSearchSeconds) {
                currentQuery = ""
            }
            lastDisappearDate = nil

            let credentialsChanged = nextServer != serverUrl || nextToken != apiToken
            serverUrl = nextServer
            apiToken = nextToken
            isConfigured = configured

            // Synchronize folder filter with App Group `selectedFolders` written by Main App or previous session.
            let syncedFolders = snapshot.selectedFolders
            var folderFilterChanged = false
            if credentialsChanged || lastSyncedAppGroupFolders == nil {
                activeFilter = syncedFolders.isEmpty ? .all : .folders(syncedFolders)
                lastSyncedAppGroupFolders = syncedFolders
                folderFilterChanged = true
            } else if lastSyncedAppGroupFolders != syncedFolders {
                lastSyncedAppGroupFolders = syncedFolders
                if case .library = activeFilter {
                    // Preserve explicit single-library filter during this session unless credentials changed.
                } else {
                    activeFilter = syncedFolders.isEmpty ? .all : .folders(syncedFolders)
                    folderFilterChanged = true
                }
            }

            await deps.thumbnailLoader.updateCredentials(serverUrl: nextServer, token: nextToken)
            guard !Task.isCancelled else { return }

            guard configured else {
                showUnconfiguredGate(keychainFallback: keychainFallback)
                return
            }

            showMainKeyboard()
            applyCurrentVisualState()

            if credentialsChanged || folderFilterChanged || items.isEmpty {
                loadFoldersAndLibraries()
                scheduleSearch(immediate: true)
            }
        }
    }

    private func showFullAccessGate() {
        mainContainerView.isHidden = true
        gateContainerView.isHidden = false
        gateTitleLabel.text = "🔒 需要开启「允许完全访问」"
        gateMessageLabel.text = "请在「系统设置 → 通用 → 键盘 → 趣宝宝找图」中开启「允许完全访问」，方可访问云端图库与一键复制图片。"
        gatePrivacyLabel.text = "隐私保护：绝不静默读取剪贴板，仅在主动点击「粘贴搜图」时读取。"
        updateButtonTitle(
            gateRefreshButton,
            title: "🔄 重新检测",
            color: KeyboardPalette.textSoftWhite,
            fontSize: 13
        )
    }

    private func showUnconfiguredGate(keychainFallback: Bool) {
        mainContainerView.isHidden = true
        gateContainerView.isHidden = false
        gateTitleLabel.text = "🔑 请先在主 App 登录图库"
        if keychainFallback {
            gateMessageLabel.text = "请先打开「趣宝宝找图」主 App 配置服务器并登录账号。\n（当前签名未启用共享钥匙串，请确认主 App 与键盘共用 App Group）"
        } else {
            gateMessageLabel.text = "请先打开「趣宝宝找图」主 App 配置服务器地址并登录账号，登录态将自动同步到此键盘。"
        }
        gatePrivacyLabel.text = needsInputModeSwitchKey
            ? "完成登录后点击下方「刷新状态」，或点击「切换键盘」返回系统输入法。"
            : "完成登录后点击下方「刷新状态」，或使用左下角系统地球键切回输入法。"
        updateButtonTitle(
            gateRefreshButton,
            title: "🔄 刷新状态",
            color: KeyboardPalette.textSoftWhite,
            fontSize: 13
        )
    }

    private func showMainKeyboard() {
        gateContainerView.isHidden = true
        mainContainerView.isHidden = false
    }

    // MARK: - Visual State Updates

    private func applyCurrentVisualState() {
        updateQueryCapsuleUI()
        updateQuickChipsUI()
        updateFolderFilterButtonUI()
        updateClearButtonUI()
        updateGridEmptyStateUI()
    }

    private func updateQueryCapsuleUI() {
        let trimmed = currentQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            queryLabel.text = "点标签或粘贴搜图"
            queryLabel.textColor = KeyboardPalette.textSecondary
        } else {
            queryLabel.text = trimmed
            queryLabel.textColor = KeyboardPalette.textPrimary
        }

        if isLoadingInitial {
            queryCountBadge.text = "搜索中…"
            queryCountBadge.textColor = KeyboardPalette.accentSky
        } else if totalCount > 0 {
            queryCountBadge.text = "\(totalCount)张"
            queryCountBadge.textColor = KeyboardPalette.accentSky
        } else if !trimmed.isEmpty || activeFilter.isActive {
            queryCountBadge.text = "0张"
            queryCountBadge.textColor = KeyboardPalette.textSecondary
        } else {
            queryCountBadge.text = ""
        }
    }

    private func updateQuickChipsUI() {
        for entry in chipButtons {
            let active = QuickChips.containsChip(entry.chip, in: currentQuery)
            let button = entry.button
            if active {
                button.backgroundColor = KeyboardPalette.accentBlue
                button.layer.borderColor = KeyboardPalette.accentSky.cgColor
                updateButtonTitle(button, title: entry.chip, color: KeyboardPalette.textPrimary, fontSize: 12)
            } else {
                button.backgroundColor = KeyboardPalette.card
                button.layer.borderColor = KeyboardPalette.border.cgColor
                updateButtonTitle(button, title: entry.chip, color: KeyboardPalette.textSoftWhite, fontSize: 12)
            }
        }
    }

    private func updateFolderFilterButtonUI() {
        let active = activeFilter.isActive
        let bgColor = active
            ? KeyboardPalette.accentBlue.withAlphaComponent(0.22)
            : KeyboardPalette.secondaryButton
        let borderColor = active
            ? KeyboardPalette.accentBlue.withAlphaComponent(0.65)
            : KeyboardPalette.borderStrong
        let textColor = active ? KeyboardPalette.accentSky : KeyboardPalette.textSoftWhite

        folderFilterButton.backgroundColor = bgColor
        folderFilterButton.layer.borderColor = borderColor.cgColor
        updateButtonTitle(folderFilterButton, title: activeFilter.buttonTitle, color: textColor, fontSize: 11.5)
    }

    private func updateClearButtonUI() {
        let hasActiveCriteria = !currentQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || activeFilter.isActive
        let textColor = hasActiveCriteria ? KeyboardPalette.textPrimary : KeyboardPalette.textSecondary
        clearButton.alpha = hasActiveCriteria ? 1.0 : 0.68
        updateButtonTitle(clearButton, title: "× 清空", color: textColor, fontSize: 11.5)
    }

    private func updateGridEmptyStateUI() {
        if !items.isEmpty {
            gridStateStack.isHidden = true
            gridSpinner.stopAnimating()
            return
        }

        gridStateStack.isHidden = false
        if isLoadingInitial {
            gridSpinner.startAnimating()
            gridStateLabel.text = "正在加载云端图库…"
            gridRetryButton.isHidden = true
        } else if let errorText = lastErrorMessage, !errorText.isEmpty {
            gridSpinner.stopAnimating()
            gridStateLabel.text = errorText
            gridRetryButton.isHidden = false
        } else {
            gridSpinner.stopAnimating()
            gridStateLabel.text = "未找到匹配图片，试试切换标签或清空条件"
            gridRetryButton.isHidden = true
        }
    }

    private func rebuildFilterOptions() {
        var options: [FilterPickerOption] = [
            FilterPickerOption(kind: .all, title: "🌐 全部目录与图库", countText: ""),
        ]

        let visibleLibraries = libraries.filter {
            $0.enabled && $0.kind != "legacy_private" && $0.id != "lib_legacy_private"
        }
        for lib in visibleLibraries {
            options.append(
                FilterPickerOption(
                    kind: .library(id: lib.id, name: lib.name),
                    title: "📚 \(lib.name)",
                    countText: "\(lib.itemCount)张"
                )
            )
        }

        var seenFolderNames = Set<String>()
        for folder in folders where !folder.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let trimmed = folder.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if seenFolderNames.insert(trimmed).inserted {
                options.append(
                    FilterPickerOption(
                        kind: .folder(trimmed),
                        title: "📁 \(trimmed)",
                        countText: "\(folder.count)张"
                    )
                )
            }
        }
        // Keep any App Group persisted folder visible in the dropdown even if metadata is still loading.
        for saved in activeFilter.selectedFolderNames where seenFolderNames.insert(saved).inserted {
            options.append(
                FilterPickerOption(
                    kind: .folder(saved),
                    title: "📁 \(saved)",
                    countText: ""
                )
            )
        }

        filterOptions = options
        filterTableView.reloadData()
    }

    // MARK: - Actions

    @objc private func handleGlobeTouchEvent(_ sender: UIButton, with event: UIEvent?) {
        if let event {
            handleInputModeList(from: sender, with: event)
        } else {
            advanceToNextInputMode()
        }
    }

    @objc private func handleGateRefreshTap() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        refreshAccessAndSession()
    }

    @objc private func handleQueryCapsuleTap() {
        guard hasFullAccess, isConfigured else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        scheduleSearch(immediate: true)
    }

    /// Strict D2-A: The ONLY place in the Keyboard Extension that reads `UIPasteboard.general.string`.
    @objc private func handlePasteSearchTap() {
        guard hasFullAccess else {
            showFullAccessGate()
            return
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()

        let rawClipboard = UIPasteboard.general.string ?? ""
        let collapsed = rawClipboard
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let cleaned = String(collapsed.prefix(Self.maxPastedQueryCharacters))
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !cleaned.isEmpty else {
            showToast("剪贴板暂无文字，可点下方标签搜图", duration: 2.0)
            return
        }

        setFilterDropdownVisible(false)
        currentQuery = cleaned
        applyCurrentVisualState()
        scheduleSearch(immediate: true)
    }

    @objc private func handleFolderFilterTap() {
        guard hasFullAccess, isConfigured else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        if filterOptions.count <= 1 {
            loadFoldersAndLibraries()
        }
        setFilterDropdownVisible(filterBackdropView.isHidden)
    }

    @objc private func handleFilterBackdropTap() {
        setFilterDropdownVisible(false)
    }

    @objc private func handleFilterCloseTap() {
        setFilterDropdownVisible(false)
    }

    @objc private func handleClearTap() {
        let hadQuery = !currentQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hadFilter = activeFilter.isActive
        guard hadQuery || hadFilter else {
            showToast("当前已是全部图库，无需清空", duration: 1.5)
            return
        }

        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        setFilterDropdownVisible(false)
        dismissQuickPreview()

        currentQuery = ""
        if hadFilter {
            let hadFolderFilter = !activeFilter.selectedFolderNames.isEmpty
            activeFilter = .all
            if hadFolderFilter {
                persistSelectedFoldersToAppGroup([])
            }
        }

        applyCurrentVisualState()
        scheduleSearch(immediate: true)

        if hadQuery && hadFilter {
            showToast("已清空搜索词与筛选范围", duration: 1.8)
        } else if hadQuery {
            showToast("已清空搜索词", duration: 1.6)
        } else {
            showToast("已重置为全部目录", duration: 1.6)
        }
    }

    @objc private func handleGridLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        let location = gesture.location(in: gridCollectionView)
        guard let indexPath = gridCollectionView.indexPathForItem(at: location),
              indexPath.item >= 0,
              indexPath.item < items.count else {
            return
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        showQuickPreview(for: items[indexPath.item])
    }

    @objc private func handlePreviewBackdropTap() {
        dismissQuickPreview()
    }

    @objc private func handlePreviewCloseTap() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        dismissQuickPreview()
    }

    @objc private func handlePreviewCopyTap() {
        guard let item = previewingItem else { return }
        dismissQuickPreview()
        copyItemToPasteboard(item)
    }

    private func showQuickPreview(for item: PictureItem) {
        setFilterDropdownVisible(false)
        previewLoadTask?.cancel()
        previewLoadTask = nil
        previewingItem = item

        previewTitleLabel.text = item.displayTitle()

        var metaParts: [String] = []
        if item.width > 0 && item.height > 0 {
            metaParts.append("\(item.width)×\(item.height)")
        }
        let sizeStr = item.formatSize()
        if !sizeStr.isEmpty {
            metaParts.append(sizeStr)
        }
        let extStr = item.ext.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if !extStr.isEmpty {
            metaParts.append(extStr)
        }
        if !item.folder.isEmpty {
            metaParts.append("📁 \(item.folder)")
        }
        previewMetaLabel.text = metaParts.isEmpty ? "原画素材" : metaParts.joined(separator: " · ")

        let tagPreview = Self.buildPreviewTagsSummary(for: item)
        previewTagsLabel.text = tagPreview
        previewTagsLabel.isHidden = tagPreview.isEmpty

        if item.isVideo {
            let duration = item.formatDuration()
            previewMediaBadgeLabel.text = duration.isEmpty ? " ▶ 视频 " : " ▶ \(duration) "
            previewMediaBadgeLabel.backgroundColor = UIColor.black.withAlphaComponent(0.78)
            previewMediaBadgeLabel.isHidden = false
        } else if item.isGif {
            previewMediaBadgeLabel.text = " GIF "
            previewMediaBadgeLabel.backgroundColor = KeyboardPalette.gifPurple
            previewMediaBadgeLabel.isHidden = false
        } else if item.isPrivate {
            previewMediaBadgeLabel.text = " 私密 "
            previewMediaBadgeLabel.backgroundColor = KeyboardPalette.accentRed.withAlphaComponent(0.92)
            previewMediaBadgeLabel.isHidden = false
        } else {
            previewMediaBadgeLabel.isHidden = true
        }

        let cachedThumbKey = "kbd_thumb_\(item.uniqueKey)"
        let instantThumb = deps.thumbnailLoader.cachedImage(forKey: cachedThumbKey)
        previewImageView.image = instantThumb

        previewBackdropView.isHidden = false
        mainContainerView.bringSubviewToFront(previewBackdropView)
        view.bringSubviewToFront(toastContainerView)

        let targetURL = Self.resolveQuickPreviewURL(for: item)
        guard !targetURL.isEmpty else {
            previewSpinner.stopAnimating()
            return
        }

        if instantThumb == nil {
            previewSpinner.startAnimating()
        }
        let expectedKey = item.uniqueKey
        let loader = deps.thumbnailLoader
        previewLoadTask = Task { [weak self] in
            let image = await loader.loadQuickPreview(
                url: targetURL,
                maxPixelSize: KeyboardThumbnailLoader.maxQuickPreviewPixelSize
            )
            guard !Task.isCancelled, let self, self.previewingItem?.uniqueKey == expectedKey else {
                return
            }
            self.previewSpinner.stopAnimating()
            if let image {
                self.previewImageView.image = image
            }
        }
    }

    private func dismissQuickPreview() {
        previewLoadTask?.cancel()
        previewLoadTask = nil
        previewingItem = nil
        previewSpinner.stopAnimating()
        previewImageView.image = nil
        previewBackdropView.isHidden = true
    }

    private static func resolveQuickPreviewURL(for item: PictureItem) -> String {
        if item.isVideo {
            let hasDistinctImagePreview = item.hasPreview
                && !item.previewUrl.isEmpty
                && item.previewUrl != item.originalUrl
            return hasDistinctImagePreview ? item.previewUrl : item.thumbUrl
        }
        if !item.previewUrl.isEmpty && item.previewUrl != item.originalUrl {
            return item.previewUrl
        }
        return item.thumbUrl.isEmpty ? item.previewUrl : item.thumbUrl
    }

    private static func buildPreviewTagsSummary(for item: PictureItem) -> String {
        var seen = Set<String>()
        var tags: [String] = []
        let candidates = item.userTags + [item.brand, item.model, item.kit] + item.parts
        for raw in candidates {
            let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, clean != "未知", seen.insert(clean).inserted else { continue }
            tags.append("#\(clean)")
            if tags.count >= 6 { break }
        }
        return tags.joined(separator: " ")
    }

    private func persistSelectedFoldersToAppGroup(_ folders: [String]) {
        lastSyncedAppGroupFolders = folders
        let store = deps.preferencesStore
        Task {
            await store.setSelectedFolders(folders)
        }
    }

    @objc private func handleQuickChipTap(_ sender: UIButton) {
        let index = sender.tag
        guard index >= 0, index < QuickChips.defaults.count else { return }
        let chip = QuickChips.defaults[index]
        UISelectionFeedbackGenerator().selectionChanged()
        setFilterDropdownVisible(false)

        currentQuery = QuickChips.toggleChip(chip, in: currentQuery)
        applyCurrentVisualState()
        scheduleSearch(immediate: false)
    }

    @objc private func handleRetryTap() {
        guard hasFullAccess, isConfigured else {
            refreshAccessAndSession()
            return
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        scheduleSearch(immediate: true)
    }

    private func setFilterDropdownVisible(_ visible: Bool) {
        if visible {
            rebuildFilterOptions()
            filterBackdropView.isHidden = false
            mainContainerView.bringSubviewToFront(filterBackdropView)
            view.bringSubviewToFront(toastContainerView)
        } else {
            filterBackdropView.isHidden = true
        }
    }

    // MARK: - Networking (Folders, Libraries, Search & Pagination)

    private func loadFoldersAndLibraries() {
        guard isConfigured, !serverUrl.isEmpty, !apiToken.isEmpty else { return }
        metadataTask?.cancel()

        let currentServer = serverUrl
        let currentToken = apiToken
        let client = deps.apiClient

        metadataTask = Task { [weak self] in
            async let fetchedFolders: [FolderItem] = (try? await client.fetchFolders(
                serverUrl: currentServer,
                token: currentToken,
                scope: .sample,
                libraryId: nil
            )) ?? []
            async let fetchedLibraries: [LibraryInfo] = (try? await client.fetchLibraries(
                serverUrl: currentServer,
                token: currentToken
            )) ?? []

            let (folderList, libraryList) = await (fetchedFolders, fetchedLibraries)
            guard !Task.isCancelled, let self else { return }
            folders = folderList
            libraries = libraryList
            rebuildFilterOptions()
        }
    }

    private func scheduleSearch(immediate: Bool) {
        debounceTask?.cancel()
        searchTask?.cancel()

        if immediate {
            executeSearch(offset: 0, append: false)
            return
        }

        debounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.chipDebounceNanoseconds)
            guard !Task.isCancelled, let self else { return }
            executeSearch(offset: 0, append: false)
        }
    }

    private func executeSearch(offset: Int, append: Bool) {
        guard isConfigured, !serverUrl.isEmpty, !apiToken.isEmpty else { return }

        if append {
            guard !isLoadingMore, !isLoadingInitial, items.count < totalCount, items.count < Self.maxLoadedItems else {
                return
            }
            isLoadingMore = true
        } else {
            searchTask?.cancel()
            searchGeneration &+= 1
            isLoadingInitial = true
            isLoadingMore = false
            lastErrorMessage = nil
            let loader = deps.thumbnailLoader
            Task {
                await loader.cancelAll()
            }
            updateQueryCapsuleUI()
            updateGridEmptyStateUI()
        }

        let generation = searchGeneration
        let query = currentQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let selectedFolders: [String]
        let selectedLibraryId: String?
        switch activeFilter {
        case .all:
            selectedFolders = []
            selectedLibraryId = nil
        case let .folders(names):
            selectedFolders = names
            selectedLibraryId = nil
        case let .library(id, _):
            selectedFolders = []
            selectedLibraryId = id
        }

        let currentServer = serverUrl
        let currentToken = apiToken
        let client = deps.apiClient

        searchTask = Task { [weak self] in
            do {
                let response = try await client.search(
                    serverUrl: currentServer,
                    token: currentToken,
                    query: query,
                    scope: .sample,
                    limit: Self.pageSize,
                    offset: offset,
                    mode: .query,
                    folders: selectedFolders,
                    libraryId: selectedLibraryId,
                    sort: .latest,
                    filter: .all
                )
                guard !Task.isCancelled, let self, generation == searchGeneration else { return }

                isLoadingInitial = false
                isLoadingMore = false
                lastErrorMessage = nil
                totalCount = max(response.total, response.items.count)

                if append {
                    var seen = Set(items.map(\.uniqueKey))
                    var merged = items
                    for entry in response.items where seen.insert(entry.uniqueKey).inserted {
                        if merged.count >= Self.maxLoadedItems {
                            break
                        }
                        merged.append(entry)
                    }
                    items = merged
                } else {
                    items = Array(response.items.prefix(Self.maxLoadedItems))
                    if !items.isEmpty {
                        gridCollectionView.setContentOffset(.zero, animated: false)
                    }
                }

                gridCollectionView.reloadData()
                updateQueryCapsuleUI()
                updateGridEmptyStateUI()
            } catch {
                guard !Task.isCancelled, let self, generation == searchGeneration else { return }
                isLoadingInitial = false
                isLoadingMore = false

                if let apiError = error as? APIError, apiError.isCancelled {
                    return
                }
                let message = error.localizedDescription
                if !append {
                    items = []
                    totalCount = 0
                    lastErrorMessage = message
                    gridCollectionView.reloadData()
                } else {
                    showToast("加载更多失败：\(message)", duration: 2.0)
                }
                updateQueryCapsuleUI()
                updateGridEmptyStateUI()
            }
        }
    }

    // MARK: - One-Tap Copy Image to Pasteboard (OOM-Safe)

    private func copyItemToPasteboard(_ item: PictureItem) {
        guard hasFullAccess else {
            showFullAccessGate()
            return
        }
        guard isConfigured, !serverUrl.isEmpty, !apiToken.isEmpty else {
            refreshAccessAndSession()
            return
        }

        copyTask?.cancel()
        let previousKey = copyingItemKey
        copyingItemKey = item.uniqueKey
        refreshVisibleCopyingIndicators(affectedKeys: [previousKey, item.uniqueKey])
        UIImpactFeedbackGenerator(style: .light).impactOccurred()

        let currentServer = serverUrl
        let currentToken = apiToken
        let client = deps.apiClient

        copyTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if copyingItemKey == item.uniqueKey {
                    copyingItemKey = nil
                    refreshVisibleCopyingIndicators(affectedKeys: [item.uniqueKey])
                }
            }

            do {
                let outcome = try await Self.downloadAndCopyToPasteboard(
                    item: item,
                    serverUrl: currentServer,
                    token: currentToken,
                    apiClient: client
                )
                guard !Task.isCancelled else { return }

                UINotificationFeedbackGenerator().notificationOccurred(.success)
                if outcome.usedHDPreviewFallback {
                    showToast("✅ 已复制高清图，原视频/超大图请切主 App 发送", duration: 2.8)
                } else {
                    showToast("✅ 已复制图片，长按微信输入框粘贴发送", duration: 2.4)
                }

                // Silently report send statistics in background (`POST /api/items/record-send`).
                if !item.id.isEmpty, !item.libraryId.isEmpty {
                    let itemRef = ItemRefById(item: item)
                    Task.detached(priority: .utility) {
                        await client.recordItemsSent(
                            serverUrl: currentServer,
                            token: currentToken,
                            items: [itemRef]
                        )
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                if let apiError = error as? APIError, apiError.isCancelled {
                    return
                }
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                showToast("复制失败：\(error.localizedDescription)", duration: 2.4)
            }
        }
    }

    private struct PasteboardCopyOutcome: Sendable {
        let usedHDPreviewFallback: Bool
    }

    private static func downloadAndCopyToPasteboard(
        item: PictureItem,
        serverUrl: String,
        token: String,
        apiClient: APIClient
    ) async throws -> PasteboardCopyOutcome {
        let isOversizedOriginal = item.sizeBytes > maxOriginalCopyBytes
        let preferHDPreview = item.isVideo || isOversizedOriginal

        let targetURL: String
        let forceJPEGType: Bool

        if item.isVideo {
            // Never download large video files inside the keyboard extension; use poster preview/thumb.
            let hasDistinctImagePreview = item.hasPreview
                && !item.previewUrl.isEmpty
                && item.previewUrl != item.originalUrl
            targetURL = hasDistinctImagePreview ? item.previewUrl : item.thumbUrl
            forceJPEGType = true
        } else if isOversizedOriginal {
            // Prefer server-generated 2048px HD preview for > 15 MiB originals to avoid Jetsam OOM.
            let hasDistinctPreview = !item.previewUrl.isEmpty
                && (item.hasPreview || item.previewUrl != item.originalUrl)
            if hasDistinctPreview {
                targetURL = item.previewUrl
                forceJPEGType = true
            } else if !item.thumbUrl.isEmpty {
                targetURL = item.thumbUrl
                forceJPEGType = true
            } else {
                targetURL = item.originalUrl
                forceJPEGType = true
            }
        } else {
            if !item.originalUrl.isEmpty {
                targetURL = item.originalUrl
                forceJPEGType = false
            } else if !item.previewUrl.isEmpty {
                targetURL = item.previewUrl
                forceJPEGType = true
            } else {
                targetURL = item.thumbUrl
                forceJPEGType = true
            }
        }

        let cleanTargetURL = targetURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTargetURL.isEmpty else {
            throw APIError.invalidURL("图片地址为空")
        }

        // Stream directly to a temporary file on disk to avoid transient network buffer spikes.
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pm_keyboard_copy", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let tempFileURL = tempDir.appendingPathComponent("\(UUID().uuidString).tmp", isDirectory: false)
        defer {
            try? FileManager.default.removeItem(at: tempFileURL)
        }

        let downloadResult = try await apiClient.downloadMediaToFile(
            serverUrl: serverUrl,
            token: token,
            relativeOrAbsoluteUrl: cleanTargetURL,
            destinationURL: tempFileURL,
            onProgress: nil
        )
        try Task.checkCancellation()

        let fileSize = resolvedFileSize(at: tempFileURL)
        guard fileSize > 0 else {
            throw APIError.fileReadFailed("下载的图片数据为空")
        }

        // Extra runtime Jetsam guard: even if server reported sizeBytes == 0, never load > 15 MiB directly into RAM.
        if fileSize > maxOriginalCopyBytes {
            try await writeDownsampledPreviewToPasteboard(from: tempFileURL)
            return PasteboardCopyOutcome(usedHDPreviewFallback: true)
        }

        let utType: String
        if forceJPEGType {
            utType = UTType.jpeg.identifier
        } else {
            utType = resolvePasteboardUTType(
                ext: item.ext,
                mime: item.mime,
                responseContentType: downloadResult.contentType
            )
        }

        try await MainActor.run {
            try autoreleasepool {
                let data = try Data(contentsOf: tempFileURL, options: .mappedIfSafe)
                guard !data.isEmpty else {
                    throw APIError.fileReadFailed("读取图片缓存失败")
                }
                UIPasteboard.general.setData(data, forPasteboardType: utType)
            }
        }

        return PasteboardCopyOutcome(usedHDPreviewFallback: preferHDPreview)
    }

    private static func writeDownsampledPreviewToPasteboard(from fileURL: URL) async throws {
        try await MainActor.run {
            try autoreleasepool {
                guard let jpegData = ImageDownsampler.generatePreviewJPEG(
                    fromImageURL: fileURL,
                    maxPixelSize: ImageDownsampler.previewMaxPixelSize,
                    quality: ImageDownsampler.previewJPEGQuality,
                    minBytes: 1,
                    maxBytes: Int(maxOriginalCopyBytes)
                ) else {
                    throw APIError.fileReadFailed("超大图生成高清预览失败，请切主 App 发送")
                }
                UIPasteboard.general.setData(jpegData, forPasteboardType: UTType.jpeg.identifier)
            }
        }
    }

    private static func resolvedFileSize(at url: URL) -> Int64 {
        if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
           let size = values.fileSize {
            return Int64(size)
        }
        return 0
    }

    private static func resolvePasteboardUTType(
        ext: String,
        mime: String,
        responseContentType: String?
    ) -> String {
        let cleanExt = ext
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .lowercased()
        switch cleanExt {
        case "gif":
            return UTType.gif.identifier
        case "png":
            return UTType.png.identifier
        case "jpg", "jpeg":
            return UTType.jpeg.identifier
        case "webp":
            return UTType.webP.identifier
        case "heic", "heif":
            return UTType.heic.identifier
        default:
            break
        }
        if !cleanExt.isEmpty, let byExt = UTType(filenameExtension: cleanExt) {
            return byExt.identifier
        }
        let rawMime = (responseContentType ?? mime)
            .split(separator: ";")
            .first
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines).lowercased() } ?? ""
        if !rawMime.isEmpty, let byMime = UTType(mimeType: rawMime) {
            return byMime.identifier
        }
        return UTType.jpeg.identifier
    }

    private func refreshVisibleCopyingIndicators(affectedKeys: [String?]) {
        let keySet = Set(affectedKeys.compactMap { $0 })
        guard !keySet.isEmpty else { return }
        for indexPath in gridCollectionView.indexPathsForVisibleItems {
            guard indexPath.item >= 0, indexPath.item < items.count else { continue }
            let item = items[indexPath.item]
            if keySet.contains(item.uniqueKey),
               let cell = gridCollectionView.cellForItem(at: indexPath) as? KeyboardPhotoCell {
                cell.setCopying(copyingItemKey == item.uniqueKey)
            }
        }
    }

    // MARK: - Toast & Cancellation Helpers

    private func showToast(_ message: String, duration: TimeInterval) {
        toastTask?.cancel()
        toastLabel.text = message
        toastContainerView.isHidden = false
        view.bringSubviewToFront(toastContainerView)

        UIView.animate(withDuration: 0.18) {
            self.toastContainerView.alpha = 1.0
        }

        let sleepNanos = UInt64(max(0.5, duration) * 1_000_000_000)
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: sleepNanos)
            guard !Task.isCancelled, let self else { return }
            UIView.animate(withDuration: 0.2) {
                self.toastContainerView.alpha = 0
            } completion: { _ in
                if self.toastContainerView.alpha == 0 {
                    self.toastContainerView.isHidden = true
                }
            }
        }
    }

    private func cancelTransientWork(cancelSession: Bool) {
        if cancelSession {
            sessionTask?.cancel()
            sessionTask = nil
        }
        debounceTask?.cancel()
        debounceTask = nil
        searchTask?.cancel()
        searchTask = nil
        metadataTask?.cancel()
        metadataTask = nil
        copyTask?.cancel()
        copyTask = nil
        previewLoadTask?.cancel()
        previewLoadTask = nil
        toastTask?.cancel()
        toastTask = nil
        copyingItemKey = nil

        let loader = deps.thumbnailLoader
        Task {
            await loader.cancelAll()
        }
    }
}

// MARK: - UICollectionViewDataSource & Delegate (3-Column Grid)

extension KeyboardViewController: UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        items.count
    }

    func collectionView(
        _ collectionView: UICollectionView,
        cellForItemAt indexPath: IndexPath
    ) -> UICollectionViewCell {
        guard let cell = collectionView.dequeueReusableCell(
            withReuseIdentifier: KeyboardPhotoCell.reuseIdentifier,
            for: indexPath
        ) as? KeyboardPhotoCell else {
            return UICollectionViewCell()
        }

        guard indexPath.item >= 0, indexPath.item < items.count else {
            return cell
        }

        let item = items[indexPath.item]
        let isCopying = copyingItemKey == item.uniqueKey
        cell.configure(
            item: item,
            isCopying: isCopying,
            loader: deps.thumbnailLoader
        )

        // Trigger lightweight pagination near bottom of current page.
        if indexPath.item >= items.count - 9,
           items.count < totalCount,
           items.count < Self.maxLoadedItems,
           !isLoadingMore,
           !isLoadingInitial {
            executeSearch(offset: items.count, append: true)
        }

        return cell
    }

    func collectionView(
        _ collectionView: UICollectionView,
        didEndDisplaying cell: UICollectionViewCell,
        forItemAt indexPath: IndexPath
    ) {
        if let photoCell = cell as? KeyboardPhotoCell {
            photoCell.cancelPendingLoad()
        }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard indexPath.item >= 0, indexPath.item < items.count else { return }
        let item = items[indexPath.item]
        copyItemToPasteboard(item)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        layout collectionViewLayout: UICollectionViewLayout,
        sizeForItemAt indexPath: IndexPath
    ) -> CGSize {
        let columns: CGFloat = 3
        let inset = gridLayout.sectionInset.left + gridLayout.sectionInset.right
        let spacing = gridLayout.minimumInteritemSpacing * (columns - 1)
        let available = max(0, collectionView.bounds.width - inset - spacing)
        let side = floor(available / columns)
        return CGSize(width: max(44, side), height: max(44, side))
    }
}

// MARK: - UITableViewDataSource & Delegate (Inline Folder / Library Dropdown)

extension KeyboardViewController: UITableViewDataSource, UITableViewDelegate {
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        filterOptions.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let cell = tableView.dequeueReusableCell(
            withIdentifier: KeyboardFilterCell.reuseIdentifier,
            for: indexPath
        ) as? KeyboardFilterCell else {
            return UITableViewCell()
        }
        guard indexPath.row >= 0, indexPath.row < filterOptions.count else {
            return cell
        }

        let option = filterOptions[indexPath.row]
        let isSelected: Bool
        switch option.kind {
        case .all:
            isSelected = activeFilter == .all
        case let .library(id, _):
            if case let .library(activeId, _) = activeFilter {
                isSelected = (activeId == id)
            } else {
                isSelected = false
            }
        case let .folder(name):
            isSelected = activeFilter.selectedFolderNames.contains(name)
        }
        cell.configure(title: option.title, countText: option.countText, isSelected: isSelected)
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard indexPath.row >= 0, indexPath.row < filterOptions.count else { return }
        let option = filterOptions[indexPath.row]
        UISelectionFeedbackGenerator().selectionChanged()

        switch option.kind {
        case .all:
            activeFilter = .all
            persistSelectedFoldersToAppGroup([])
            setFilterDropdownVisible(false)
            applyCurrentVisualState()
            scheduleSearch(immediate: true)

        case let .library(id, name):
            activeFilter = .library(id: id, name: name)
            persistSelectedFoldersToAppGroup([])
            setFilterDropdownVisible(false)
            applyCurrentVisualState()
            scheduleSearch(immediate: true)

        case let .folder(name):
            var selectedSet = Set(activeFilter.selectedFolderNames)
            if selectedSet.contains(name) {
                selectedSet.remove(name)
            } else {
                selectedSet.insert(name)
            }
            let ordered = folders
                .map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { selectedSet.contains($0) }
            let extras = selectedSet.subtracting(ordered).sorted()
            let nextFolders = ordered + extras

            activeFilter = nextFolders.isEmpty ? .all : .folders(nextFolders)
            persistSelectedFoldersToAppGroup(nextFolders)
            filterTableView.reloadData()
            applyCurrentVisualState()
            scheduleSearch(immediate: true)
        }
    }
}

// MARK: - UIGestureRecognizerDelegate

extension KeyboardViewController: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === filterBackdropTapGesture {
            let location = touch.location(in: filterBackdropView)
            return !filterCardView.frame.contains(location)
        }
        if gestureRecognizer === previewBackdropTapGesture {
            let location = touch.location(in: previewBackdropView)
            return !previewCardView.frame.contains(location)
        }
        return true
    }
}

// MARK: - Crisp Quick Chip Button & Filter Cell (Zero iOS 27 Configuration Clipping)

private final class KeyboardChipButton: UIButton {
    private let horizontalPadding: CGFloat = 11
    private let fixedHeight: CGFloat = 28

    init(title: String) {
        super.init(frame: .zero)
        setTitle(title, for: .normal)
        titleLabel?.font = .systemFont(ofSize: 12.5, weight: .semibold)
        titleLabel?.lineBreakMode = .byTruncatingTail
        titleLabel?.textAlignment = .center
        layer.cornerRadius = fixedHeight / 2
        layer.borderWidth = 0.75
        clipsToBounds = true
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var intrinsicContentSize: CGSize {
        let base = super.intrinsicContentSize
        return CGSize(width: ceil(base.width) + horizontalPadding * 2, height: fixedHeight)
    }
}

private final class KeyboardFilterCell: UITableViewCell {
    static let reuseIdentifier = "KeyboardFilterCell"

    private let titleLabel = UILabel()
    private let countLabel = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(title: String, countText: String, isSelected: Bool) {
        titleLabel.text = title
        titleLabel.font = .systemFont(ofSize: 13.5, weight: isSelected ? .bold : .medium)
        titleLabel.textColor = isSelected ? KeyboardPalette.accentSky : KeyboardPalette.textSoftWhite

        countLabel.text = countText
        countLabel.isHidden = countText.isEmpty

        backgroundColor = isSelected
            ? KeyboardPalette.accentBlue.withAlphaComponent(0.14)
            : KeyboardPalette.modal
        contentView.backgroundColor = .clear
        tintColor = KeyboardPalette.accentBlue
        accessoryType = isSelected ? .checkmark : .none
        selectionStyle = .none
    }

    private func setupViews() {
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        countLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        countLabel.textColor = KeyboardPalette.textSecondary
        countLabel.textAlignment = .right
        countLabel.setContentHuggingPriority(.required, for: .horizontal)
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        contentView.addSubview(titleLabel)
        contentView.addSubview(countLabel)

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 14),
            titleLabel.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: countLabel.leadingAnchor, constant: -10),

            countLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14),
            countLabel.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])
    }
}

// MARK: - Lightweight 3-Column Thumbnail Cell

private final class KeyboardPhotoCell: UICollectionViewCell {
    static let reuseIdentifier = "KeyboardPhotoCell"

    private let imageView = UIImageView()
    private let starBadgeLabel = UILabel()
    private let privateBadgeLabel = UILabel()
    private let mediaBadgeLabel = UILabel()
    private let copyingVeilView = UIView()
    private let copyingSpinner = UIActivityIndicatorView(style: .medium)

    private var activeLoadToken: UUID?
    private var activeLoadTask: Task<Void, Never>?
    private weak var activeLoader: KeyboardThumbnailLoader?

    override var isHighlighted: Bool {
        didSet {
            UIView.animate(withDuration: 0.09, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                self.contentView.transform = self.isHighlighted
                    ? CGAffineTransform(scaleX: 0.96, y: 0.96)
                    : .identity
            }
        }
    }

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
        cancelPendingLoad()
        imageView.image = nil
        starBadgeLabel.isHidden = true
        privateBadgeLabel.isHidden = true
        mediaBadgeLabel.isHidden = true
        setCopying(false)
    }

    func configure(
        item: PictureItem,
        isCopying: Bool,
        loader: KeyboardThumbnailLoader
    ) {
        cancelPendingLoad()

        starBadgeLabel.isHidden = !item.starred
        privateBadgeLabel.isHidden = !item.isPrivate

        if item.isVideo {
            let duration = item.formatDuration()
            mediaBadgeLabel.text = duration.isEmpty ? " ▶ 视频 " : " ▶ \(duration) "
            mediaBadgeLabel.backgroundColor = UIColor.black.withAlphaComponent(0.75)
            mediaBadgeLabel.isHidden = false
        } else if item.isGif {
            mediaBadgeLabel.text = " GIF "
            mediaBadgeLabel.backgroundColor = KeyboardPalette.gifPurple
            mediaBadgeLabel.isHidden = false
        } else {
            mediaBadgeLabel.isHidden = true
        }

        setCopying(isCopying)

        let cacheKey = "kbd_thumb_\(item.uniqueKey)"
        if let cached = loader.cachedImage(forKey: cacheKey) {
            imageView.image = cached
            return
        }

        imageView.image = nil
        let thumbURL = item.thumbUrl.isEmpty ? item.previewUrl : item.thumbUrl
        guard !thumbURL.isEmpty else { return }

        let token = UUID()
        activeLoadToken = token
        activeLoader = loader

        activeLoadTask = Task { [weak self] in
            let decoded = await loader.loadThumbnail(
                token: token,
                url: thumbURL,
                cacheKey: cacheKey
            )
            guard !Task.isCancelled, let self, self.activeLoadToken == token else { return }
            self.imageView.image = decoded
        }
    }

    func cancelPendingLoad() {
        activeLoadTask?.cancel()
        activeLoadTask = nil
        if let token = activeLoadToken, let loader = activeLoader {
            activeLoadToken = nil
            Task {
                await loader.cancel(token: token)
            }
        } else {
            activeLoadToken = nil
        }
    }

    func setCopying(_ copying: Bool) {
        copyingVeilView.isHidden = !copying
        if copying {
            copyingSpinner.startAnimating()
        } else {
            copyingSpinner.stopAnimating()
        }
    }

    private func setupViews() {
        contentView.backgroundColor = KeyboardPalette.card
        contentView.layer.cornerRadius = 8
        contentView.layer.borderWidth = 0.5
        contentView.layer.borderColor = KeyboardPalette.border.cgColor
        contentView.clipsToBounds = true

        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.backgroundColor = KeyboardPalette.card

        starBadgeLabel.translatesAutoresizingMaskIntoConstraints = false
        starBadgeLabel.text = " ★ "
        starBadgeLabel.font = .systemFont(ofSize: 9.5, weight: .bold)
        starBadgeLabel.textColor = .black
        starBadgeLabel.backgroundColor = KeyboardPalette.accentOrange.withAlphaComponent(0.95)
        starBadgeLabel.layer.cornerRadius = 5
        starBadgeLabel.clipsToBounds = true
        starBadgeLabel.isHidden = true

        privateBadgeLabel.translatesAutoresizingMaskIntoConstraints = false
        privateBadgeLabel.text = " 私密 "
        privateBadgeLabel.font = .systemFont(ofSize: 9, weight: .bold)
        privateBadgeLabel.textColor = .white
        privateBadgeLabel.backgroundColor = KeyboardPalette.accentRed.withAlphaComponent(0.92)
        privateBadgeLabel.layer.cornerRadius = 5
        privateBadgeLabel.clipsToBounds = true
        privateBadgeLabel.isHidden = true

        mediaBadgeLabel.translatesAutoresizingMaskIntoConstraints = false
        mediaBadgeLabel.font = .monospacedDigitSystemFont(ofSize: 9.5, weight: .bold)
        mediaBadgeLabel.textColor = .white
        mediaBadgeLabel.layer.cornerRadius = 5
        mediaBadgeLabel.clipsToBounds = true
        mediaBadgeLabel.isHidden = true

        copyingVeilView.translatesAutoresizingMaskIntoConstraints = false
        copyingVeilView.backgroundColor = UIColor.black.withAlphaComponent(0.5)
        copyingVeilView.isHidden = true

        copyingSpinner.translatesAutoresizingMaskIntoConstraints = false
        copyingSpinner.color = .white
        copyingSpinner.hidesWhenStopped = true
        copyingVeilView.addSubview(copyingSpinner)

        contentView.addSubview(imageView)
        contentView.addSubview(starBadgeLabel)
        contentView.addSubview(privateBadgeLabel)
        contentView.addSubview(mediaBadgeLabel)
        contentView.addSubview(copyingVeilView)

        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: contentView.topAnchor),
            imageView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            imageView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            starBadgeLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 4),
            starBadgeLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 4),
            starBadgeLabel.heightAnchor.constraint(equalToConstant: 15),

            privateBadgeLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 4),
            privateBadgeLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -4),
            privateBadgeLabel.heightAnchor.constraint(equalToConstant: 15),

            mediaBadgeLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -4),
            mediaBadgeLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -4),
            mediaBadgeLabel.heightAnchor.constraint(equalToConstant: 16),

            copyingVeilView.topAnchor.constraint(equalTo: contentView.topAnchor),
            copyingVeilView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            copyingVeilView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            copyingVeilView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            copyingSpinner.centerXAnchor.constraint(equalTo: copyingVeilView.centerXAnchor),
            copyingSpinner.centerYAnchor.constraint(equalTo: copyingVeilView.centerYAnchor),
        ])
    }
}
