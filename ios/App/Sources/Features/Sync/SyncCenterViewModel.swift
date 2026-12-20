import Foundation
import Network
import Photos
@preconcurrency import PhotosUI
import PictureManagerCore
import SwiftUI
import UIKit

/// Thread-safe `NWPathMonitor` wrapper for Wi-Fi / wired-Ethernet detection under Swift 6 strict concurrency.
private final class SyncCenterNetworkObserver: @unchecked Sendable {
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.qubaobao.synccenter.network")
    private let lock = NSLock()
    private var started = false
    private var latestUnmetered = true

    func start(onChange: @escaping @Sendable (Bool) -> Void) {
        lock.lock()
        guard !started else {
            let snapshot = latestUnmetered
            lock.unlock()
            onChange(snapshot)
            return
        }
        started = true
        lock.unlock()

        monitor.pathUpdateHandler = { [weak self] path in
            let isUnmetered = path.status == .satisfied
                && (path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet))
            self?.lock.lock()
            self?.latestUnmetered = isUnmetered
            self?.lock.unlock()
            onChange(isUnmetered)
        }
        monitor.start(queue: queue)
    }

    func stop() {
        lock.lock()
        let wasStarted = started
        started = false
        lock.unlock()
        if wasStarted {
            monitor.cancel()
        }
    }

    deinit {
        monitor.cancel()
    }
}

/// `@MainActor` ViewModel driving `SyncCenterSheet`:
/// - PhotoKit permission handling (`.notDetermined` / `.limited` with `presentLimitedLibraryPicker` / `.denied`)
/// - Cloud upload-target library selection (`is_upload_target`)
/// - Local album whitelist scanning (`PhotoLibraryScanner.scanLocalFolders()`) & search filtering
/// - Auto-sync, Wi-Fi guard (with single-run mobile data confirmation), 3 media categories + 6 image / 4 video formats
/// - D3-A post-tagging cloud verification & single-prompt PhotoKit batch deletion into Recently Deleted
@MainActor
public final class SyncCenterViewModel: ObservableObject {
    public struct FormatOption: Identifiable, Hashable, Sendable {
        public let key: String
        public let label: String
        public var id: String { key }
    }

    public static let imageFormatOptions: [FormatOption] = [
        FormatOption(key: "jpg", label: "JPG"),
        FormatOption(key: "png", label: "PNG"),
        FormatOption(key: "webp", label: "WebP"),
        FormatOption(key: "heic", label: "HEIC"),
        FormatOption(key: "bmp", label: "BMP"),
        FormatOption(key: "avif", label: "AVIF"),
    ]

    public static let videoFormatOptions: [FormatOption] = [
        FormatOption(key: "mp4", label: "MP4"),
        FormatOption(key: "mov", label: "MOV"),
        FormatOption(key: "mkv", label: "MKV"),
        FormatOption(key: "webm", label: "WebM"),
    ]

    // MARK: - Permissions & Network

    @Published public var photoAuthState: PhotoLibraryAuthState = .notDetermined
    @Published public var isOnWifiOrEthernet: Bool = true
    @Published public var showWifiOverrideConfirm: Bool = false

    // MARK: - Cloud Upload Target Selection

    @Published public var updatingLibraryIds: Set<String> = []
    @Published public var isRefreshingLibraries: Bool = false

    // MARK: - Local Album Whitelist

    @Published public var scannedFolders: [LocalFolderSummary] = []
    @Published public var whitelistFolders: Set<String> = []
    @Published public var pinnedSavedFolders: Set<String> = []
    @Published public var albumSearchQuery: String = ""
    @Published public var onlySelectedAlbums: Bool = false
    @Published public var isScanningFolders: Bool = false
    @Published public var scanError: String = ""

    // MARK: - Sync Strategy & Format Filters

    @Published public var autoSyncEnabled: Bool = false
    @Published public var wifiOnlySync: Bool = true
    @Published public var allowImages: Bool = true
    @Published public var allowGif: Bool = true
    @Published public var allowVideo: Bool = true
    @Published public var selectedImageFormats: Set<String> = Set(MediaFormatSets.allImageFormats)
    @Published public var selectedVideoFormats: Set<String> = Set(MediaFormatSets.allVideoFormats)

    // MARK: - Post-Tagging Auto-Clean (D3-A)

    @Published public var autoCleanEnabled: Bool = false
    @Published public var autoCleanRequireCloudArchive: Bool = true
    @Published public var autoCleanIncludeManual: Bool = false
    @Published public var ledgerSummary: AutoCleanLedgerSummary = .empty
    @Published public var cleanupOutcome: AutoCleanupOutcome?
    @Published public var lastAutoCleanSummary: String = ""
    @Published public var isCheckingCleanup: Bool = false
    @Published public var isExecutingBatchClean: Bool = false

    private let networkObserver = SyncCenterNetworkObserver()
    private weak var container: AppContainer?
    private weak var appState: AppState?
    private weak var toastCenter: PMToastCenter?
    private var didBootstrap = false

    public init() {}

    deinit {
        networkObserver.stop()
    }

    // MARK: - Lifecycle & Bootstrap

    public func bindAndLoad(
        container: AppContainer,
        appState: AppState,
        toastCenter: PMToastCenter
    ) async {
        self.container = container
        self.appState = appState
        self.toastCenter = toastCenter

        if !didBootstrap {
            didBootstrap = true
            networkObserver.start { [weak self] isUnmetered in
                Task { @MainActor [weak self] in
                    self?.isOnWifiOrEthernet = isUnmetered
                }
            }
        }

        await loadPreferencesAndLocalState()

        if appState.isConfigured && appState.libraries.isEmpty {
            await refreshCloudLibraries()
        }

        if photoAuthState.isReadable {
            // Instant zero-flash seed from cached folders if present, then refresh via PhotoLibraryScanner.
            if let cached = await container.localSyncEngine.cachedFolders(), !cached.isEmpty {
                scannedFolders = cached
            }
            await scanLocalFolders(showSpinnerIfEmpty: scannedFolders.isEmpty)
        }
    }

    public func loadPreferencesAndLocalState() async {
        guard let container else { return }
        photoAuthState = container.photoLibraryScanner.authorizationStatus()

        let prefs = await container.preferencesStore.loadSnapshot()
        let savedWhitelist = prefs.syncWhitelistFolders.filter { !MediaFormatSets.isExcludedFolderName($0) }
        whitelistFolders = Set(savedWhitelist)
        pinnedSavedFolders.formUnion(savedWhitelist)
        autoSyncEnabled = prefs.autoSyncEnabled
        wifiOnlySync = prefs.wifiOnlySync
        allowImages = prefs.syncImagesEnabled
        allowGif = prefs.syncGifEnabled
        allowVideo = prefs.syncVideoEnabled
        selectedImageFormats = prefs.syncImageFormats
        selectedVideoFormats = prefs.syncVideoFormats
        autoCleanEnabled = prefs.autoCleanAfterTagEnabled
        autoCleanRequireCloudArchive = prefs.autoCleanRequireCloudArchive
        autoCleanIncludeManual = prefs.autoCleanIncludeManual
        lastAutoCleanSummary = prefs.lastAutoCleanSummary

        ledgerSummary = await container.autoCleanLedgerStore.summary()
        cleanupOutcome = await container.autoCleanEngine.lastOutcome()
    }

    // MARK: - PhotoKit Permissions

    public func requestPhotoPermission() async {
        guard let container, let appState, let toastCenter else { return }
        let newState = await container.photoLibraryScanner.requestReadWriteAuthorization()
        photoAuthState = newState
        if newState.isReadable {
            container.backgroundSyncScheduler.startForegroundPhotoObserverIfAuthorized()
            await appState.refreshLocalCounters(checkServerHealth: false)
            await scanLocalFolders(showSpinnerIfEmpty: true)
            toastCenter.showSuccess(
                newState == .authorized ? "✅ 已授予完整相册读写权限" : "已授予部分照片访问权限，可随时增选照片"
            )
        } else {
            toastCenter.showWarning("未授予相册权限，请前往系统设置开启照片访问")
        }
    }

    public func presentLimitedLibraryPicker() {
        guard let topVC = Self.topMostViewController() else {
            toastCenter?.showWarning("无法弹出系统照片选择器，请稍后重试")
            return
        }
        PMHaptics.selection()
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: topVC) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.photoAuthState = self.container?.photoLibraryScanner.authorizationStatus() ?? self.photoAuthState
                await self.scanLocalFolders(showSpinnerIfEmpty: false)
                await self.appState?.refreshLocalCounters(checkServerHealth: false)
            }
        }
    }

    public func openSystemSettings() {
        BackgroundSyncScheduler.openSystemSettings()
    }

    // MARK: - Cloud Upload Target Libraries

    public func writableLibraries(from libraries: [LibraryInfo]) -> [LibraryInfo] {
        libraries.filter { $0.canUpload || $0.canEditContent }
    }

    public func activeUploadTargets(from libraries: [LibraryInfo]) -> [LibraryInfo] {
        writableLibraries(from: libraries).filter(\.isUploadTarget)
    }

    public func refreshCloudLibraries() async {
        guard let appState, appState.isConfigured else { return }
        isRefreshingLibraries = true
        defer { isRefreshingLibraries = false }
        await appState.refreshLibraries()
    }

    public func toggleUploadTarget(library: LibraryInfo) async {
        guard let container, let appState, let toastCenter else { return }
        guard appState.canPerformWriteOperations else {
            toastCenter.showWarning("当前账号无权修改上传目标图库")
            return
        }
        guard !updatingLibraryIds.contains(library.id) else { return }

        updatingLibraryIds.insert(library.id)
        defer { updatingLibraryIds.remove(library.id) }

        let targetFlag = !library.isUploadTarget
        do {
            let updated = try await container.apiClient.updateLibrary(
                serverUrl: appState.serverURL,
                token: appState.apiToken,
                libraryId: library.id,
                request: UpdateLibraryRequest(isUploadTarget: targetFlag)
            )
            appState.notifyLibrariesMutated(updated)
            await appState.refreshAuthAndStats()
            PMHaptics.success()
            toastCenter.showSuccess(
                targetFlag
                    ? "✅ 已将「\(library.name)」设为上传目标"
                    : "已取消「\(library.name)」的上传目标"
            )
        } catch {
            PMHaptics.error()
            toastCenter.showError("更新上传目标失败：\(error.localizedDescription)")
        }
    }

    // MARK: - Local Album Scanning & Whitelist

    public func scanLocalFolders(showSpinnerIfEmpty: Bool = true) async {
        guard let container else { return }
        photoAuthState = container.photoLibraryScanner.authorizationStatus()
        guard photoAuthState.isReadable else {
            scannedFolders = []
            return
        }

        if showSpinnerIfEmpty || scannedFolders.isEmpty {
            isScanningFolders = true
        }
        scanError = ""
        defer { isScanningFolders = false }

        do {
            let fresh = try await container.photoLibraryScanner.scanLocalFolders()
            scannedFolders = fresh
        } catch {
            scanError = error.localizedDescription
        }
    }

    public var mergedSortedFolders: [LocalFolderSummary] {
        let existingNames = Set(scannedFolders.map(\.name))
        var merged = scannedFolders
        let savedMissing = whitelistFolders.union(pinnedSavedFolders)
        for name in savedMissing where !name.isEmpty && !existingNames.contains(name) && !MediaFormatSets.isExcludedFolderName(name) {
            merged.append(LocalFolderSummary(name: name))
        }
        return merged.sorted { lhs, rhs in
            let lSel = whitelistFolders.contains(lhs.name) ? 1 : 0
            let rSel = whitelistFolders.contains(rhs.name) ? 1 : 0
            if lSel != rSel {
                return lSel > rSel
            }
            if lhs.totalCount != rhs.totalCount {
                return lhs.totalCount > rhs.totalCount
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    public var filteredFolders: [LocalFolderSummary] {
        let q = albumSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return mergedSortedFolders.filter { folder in
            let matchQuery = q.isEmpty || folder.name.lowercased().contains(q)
            let matchSel = !onlySelectedAlbums || whitelistFolders.contains(folder.name)
            return matchQuery && matchSel
        }
    }

    public var estimatedSelectedItemCount: Int {
        mergedSortedFolders
            .filter { whitelistFolders.contains($0.name) }
            .reduce(0) { partial, folder in
                partial + matchingCount(for: folder)
            }
    }

    public func matchingCount(for folder: LocalFolderSummary) -> Int {
        var total = 0
        if allowImages && !selectedImageFormats.isEmpty { total += folder.imageCount }
        if allowGif { total += folder.gifCount }
        if allowVideo && !selectedVideoFormats.isEmpty { total += folder.videoCount }
        return total
    }

    public func folderMetaText(for folder: LocalFolderSummary) -> String {
        let isSelected = whitelistFolders.contains(folder.name)
        if folder.totalCount == 0 {
            return isSelected ? "0项 · 当前无图（等待新图自动同步）" : "0项 · 当前为空相册"
        }
        var parts: [String] = []
        if folder.imageCount > 0 {
            let suffix = (!allowImages || selectedImageFormats.isEmpty) ? "(已排除)" : ""
            parts.append("图 \(folder.imageCount)\(suffix)")
        }
        if folder.gifCount > 0 {
            let suffix = !allowGif ? "(已排除)" : ""
            parts.append("GIF \(folder.gifCount)\(suffix)")
        }
        if folder.videoCount > 0 {
            let suffix = (!allowVideo || selectedVideoFormats.isEmpty) ? "(已排除)" : ""
            parts.append("视频 \(folder.videoCount)\(suffix)")
        }
        parts.append(folder.formatSize())
        return parts.joined(separator: " · ")
    }

    public func toggleWhitelistFolder(_ name: String) {
        PMHaptics.selection()
        if whitelistFolders.contains(name) {
            whitelistFolders.remove(name)
        } else {
            whitelistFolders.insert(name)
            pinnedSavedFolders.insert(name)
        }
        Task { await persistAllSyncPreferences() }
    }

    public func clearWhitelist() {
        guard !whitelistFolders.isEmpty else { return }
        PMHaptics.light()
        whitelistFolders.removeAll()
        Task { await persistAllSyncPreferences() }
    }

    // MARK: - Media Types & Format Filters

    public var anyMediaTypeActive: Bool {
        allowImages || allowGif || allowVideo
    }

    public var hasEffectiveUploadMediaType: Bool {
        (allowImages && !selectedImageFormats.isEmpty)
            || allowGif
            || (allowVideo && !selectedVideoFormats.isEmpty)
    }

    public var mediaTypeBadgeText: String {
        var parts: [String] = []
        if allowImages && !selectedImageFormats.isEmpty {
            parts.append(
                selectedImageFormats.count == Self.imageFormatOptions.count
                    ? "图片"
                    : "图片(\(selectedImageFormats.count))"
            )
        }
        if allowGif {
            parts.append("GIF")
        }
        if allowVideo && !selectedVideoFormats.isEmpty {
            parts.append(
                selectedVideoFormats.count == Self.videoFormatOptions.count
                    ? "视频"
                    : "视频(\(selectedVideoFormats.count))"
            )
        }
        return parts.isEmpty ? "已暂停全部" : parts.joined(separator: " · ")
    }

    public func setMasterMediaTypeEnabled(_ enabled: Bool) {
        PMHaptics.selection()
        if !enabled {
            allowImages = false
            allowGif = false
            allowVideo = false
        } else if !allowImages && !allowGif && !allowVideo {
            allowImages = true
            allowGif = true
            allowVideo = true
            if selectedImageFormats.isEmpty {
                selectedImageFormats = Set(MediaFormatSets.allImageFormats)
            }
            if selectedVideoFormats.isEmpty {
                selectedVideoFormats = Set(MediaFormatSets.allVideoFormats)
            }
        }
        Task { await persistAllSyncPreferences() }
    }

    public func setAllowImages(_ enabled: Bool) {
        PMHaptics.selection()
        allowImages = enabled
        if enabled && selectedImageFormats.isEmpty {
            selectedImageFormats = Set(MediaFormatSets.allImageFormats)
        }
        Task { await persistAllSyncPreferences() }
    }

    public func setAllowGif(_ enabled: Bool) {
        PMHaptics.selection()
        allowGif = enabled
        Task { await persistAllSyncPreferences() }
    }

    public func setAllowVideo(_ enabled: Bool) {
        PMHaptics.selection()
        allowVideo = enabled
        if enabled && selectedVideoFormats.isEmpty {
            selectedVideoFormats = Set(MediaFormatSets.allVideoFormats)
        }
        Task { await persistAllSyncPreferences() }
    }

    public func toggleImageFormat(_ key: String) {
        PMHaptics.selection()
        if selectedImageFormats.contains(key) {
            selectedImageFormats.remove(key)
        } else {
            selectedImageFormats.insert(key)
        }
        if selectedImageFormats.isEmpty {
            allowImages = false
        }
        Task { await persistAllSyncPreferences() }
    }

    public func selectCommonImageFormats() {
        PMHaptics.selection()
        selectedImageFormats = Set(MediaFormatSets.commonImageFormats)
        allowImages = true
        Task { await persistAllSyncPreferences() }
    }

    public func selectAllImageFormats() {
        PMHaptics.selection()
        selectedImageFormats = Set(MediaFormatSets.allImageFormats)
        allowImages = true
        Task { await persistAllSyncPreferences() }
    }

    public func toggleVideoFormat(_ key: String) {
        PMHaptics.selection()
        if selectedVideoFormats.contains(key) {
            selectedVideoFormats.remove(key)
        } else {
            selectedVideoFormats.insert(key)
        }
        if selectedVideoFormats.isEmpty {
            allowVideo = false
        }
        Task { await persistAllSyncPreferences() }
    }

    public func persistAllSyncPreferences() async {
        guard let container, let appState else { return }
        let sortedWhitelist = Array(whitelistFolders).sorted()
        await container.preferencesStore.setSyncWhitelistFolders(sortedWhitelist)
        await container.preferencesStore.setAutoSyncEnabled(autoSyncEnabled)
        await container.preferencesStore.setWifiOnlySync(wifiOnlySync)
        await container.preferencesStore.setSyncImagesEnabled(allowImages)
        await container.preferencesStore.setSyncGifEnabled(allowGif)
        await container.preferencesStore.setSyncVideoEnabled(allowVideo)
        await container.preferencesStore.setSyncImageFormats(selectedImageFormats)
        await container.preferencesStore.setSyncVideoFormats(selectedVideoFormats)
        await container.preferencesStore.setAutoCleanAfterTagEnabled(autoCleanEnabled)
        await container.preferencesStore.setAutoCleanMode(.delete)
        await container.preferencesStore.setAutoCleanUseSystemTrash(true)
        await container.preferencesStore.setAutoCleanRequireCloudArchive(autoCleanRequireCloudArchive)
        await container.preferencesStore.setAutoCleanIncludeManual(autoCleanIncludeManual)

        await appState.reloadPreferences()
        await container.backgroundSyncScheduler.scheduleBackgroundSyncIfNeeded()
    }

    // MARK: - Live Sync Controls

    @discardableResult
    public func requestStartSync() async -> Bool {
        guard let appState, let toastCenter else { return false }

        guard appState.isConfigured else {
            PMHaptics.warning()
            toastCenter.showWarning("请先在「设置」配置并登录云端图库账号")
            return false
        }
        guard !appState.isStaff else {
            PMHaptics.warning()
            toastCenter.showWarning("客服只读账号不支持上传同步")
            return false
        }
        guard photoAuthState.isReadable else {
            PMHaptics.warning()
            toastCenter.showWarning("请先授予系统相册访问权限")
            return false
        }
        let targets = activeUploadTargets(from: appState.libraries)
        if targets.isEmpty {
            PMHaptics.warning()
            toastCenter.showWarning("请先在上方勾选至少 1 个云端上传目标图库")
            return false
        }
        guard hasEffectiveUploadMediaType else {
            PMHaptics.warning()
            toastCenter.showWarning("请至少开启 1 种上传文件类型（图片、GIF 或视频）")
            return false
        }
        guard !whitelistFolders.isEmpty else {
            PMHaptics.warning()
            toastCenter.showWarning("请先勾选至少 1 个本地相册白名单")
            return false
        }

        await persistAllSyncPreferences()

        if wifiOnlySync && !isOnWifiOrEthernet {
            PMHaptics.warning()
            showWifiOverrideConfirm = true
            return false
        }

        startSyncNow(ignoreWifiGuard: true)
        return true
    }

    public func startSyncNow(ignoreWifiGuard: Bool) {
        guard let appState else { return }
        PMHaptics.success()
        appState.startSync(ignoreWifiGuard: ignoreWifiGuard)
    }

    public func stopSync() {
        PMHaptics.warning()
        appState?.stopSync()
    }

    // MARK: - Post-Tagging Auto-Clean (D3-A)

    public var readyCleanCount: Int {
        cleanupOutcome?.readyAssetIdentifiers.count ?? 0
    }

    public var readyCleanBytes: Int64 {
        cleanupOutcome?.readyTotalBytes ?? 0
    }

    public func verifyCleanupEligible() async {
        guard let container, let appState, let toastCenter else { return }
        guard !isCheckingCleanup else { return }

        guard appState.isConfigured else {
            toastCenter.showWarning("请先配置并登录云端图库")
            return
        }
        guard photoAuthState.isReadable else {
            toastCenter.showWarning("请先授予系统相册权限")
            return
        }

        isCheckingCleanup = true
        defer { isCheckingCleanup = false }

        await persistAllSyncPreferences()
        let outcome = await container.autoCleanEngine.checkEligibleNow(backfillSyncedWhitelist: true)
        cleanupOutcome = outcome
        ledgerSummary = await container.autoCleanLedgerStore.summary()
        await appState.refreshLocalCounters(checkServerHealth: false)

        if !outcome.readyAssetIdentifiers.isEmpty {
            PMHaptics.success()
            toastCenter.showSuccess(outcome.summary)
        } else {
            toastCenter.show(outcome.summary)
        }
    }

    public func executeBatchCleanup() async {
        guard let container, let appState, let toastCenter else { return }
        guard !isExecutingBatchClean else { return }
        guard let outcome = cleanupOutcome, !outcome.readyAssetIdentifiers.isEmpty else {
            toastCenter.show("当前没有已核验就绪的可清理项，请先点「核验可清理项」")
            return
        }

        isExecutingBatchClean = true
        defer { isExecutingBatchClean = false }

        do {
            let result = try await container.autoCleanEngine.executeBatchDeleteForReadyAssets(
                assetIdentifiers: outcome.readyAssetIdentifiers,
                shas: outcome.readyShas
            )
            cleanupOutcome = result
            ledgerSummary = await container.autoCleanLedgerStore.summary()
            lastAutoCleanSummary = await container.preferencesStore.getLastAutoCleanSummary()
            await appState.refreshLocalCounters(checkServerHealth: false)
            await scanLocalFolders(showSpinnerIfEmpty: false)

            PMHaptics.success()
            toastCenter.showSuccess(result.summary)
        } catch {
            PMHaptics.warning()
            let nsErr = error as NSError
            if nsErr.domain == PHPhotosErrorDomain && nsErr.code == PHPhotosError.userCancelled.rawValue {
                toastCenter.showWarning("已取消本次清理，本地原图与账本均未变动")
            } else {
                toastCenter.showError("批量移入最近删除失败：\(error.localizedDescription)")
            }
        }
    }

    // MARK: - Helper

    private static func topMostViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }

        let keyWindow = scenes
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
            ?? scenes.flatMap(\.windows).first

        guard var top = keyWindow?.rootViewController else {
            return nil
        }
        while let presented = top.presentedViewController {
            top = presented
        }
        return top
    }
}
