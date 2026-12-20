@preconcurrency import AVFoundation
import BackgroundTasks
import Foundation
import Photos
import PictureManagerCore
@preconcurrency import Speech
import UIKit

/// Real iOS permission & system readiness snapshot displayed on Home Tab 0 (Decision D6-A).
public struct PermissionStatusSnapshot: Sendable, Equatable {
    public let photoLibraryStatus: PhotoLibraryAuthState
    public let microphoneAuthorized: Bool
    public let microphoneNotDetermined: Bool
    public let speechAuthorized: Bool
    public let speechNotDetermined: Bool
    public let keyboardExtensionEnabled: Bool
    public let serverConfigured: Bool
    public let serverReachable: Bool?
    public let serverStatusSummary: String

    public init(
        photoLibraryStatus: PhotoLibraryAuthState = .notDetermined,
        microphoneAuthorized: Bool = false,
        microphoneNotDetermined: Bool = true,
        speechAuthorized: Bool = false,
        speechNotDetermined: Bool = true,
        keyboardExtensionEnabled: Bool = false,
        serverConfigured: Bool = false,
        serverReachable: Bool? = nil,
        serverStatusSummary: String = "未配置服务器"
    ) {
        self.photoLibraryStatus = photoLibraryStatus
        self.microphoneAuthorized = microphoneAuthorized
        self.microphoneNotDetermined = microphoneNotDetermined
        self.speechAuthorized = speechAuthorized
        self.speechNotDetermined = speechNotDetermined
        self.keyboardExtensionEnabled = keyboardExtensionEnabled
        self.serverConfigured = serverConfigured
        self.serverReachable = serverReachable
        self.serverStatusSummary = serverStatusSummary
    }

    public static let initial = PermissionStatusSnapshot()

    public var voiceFullyAuthorized: Bool {
        microphoneAuthorized && speechAuthorized
    }

    public var photoStatusSummary: String {
        switch photoLibraryStatus {
        case .authorized:
            return "已授完整相册权限，可无损同步与自选相册下载"
        case .limited:
            return "当前仅授权部分照片，点击可增选或升级为所有照片"
        case .notDetermined:
            return "尚未授权，点击授予相册读写权限"
        case .denied, .restricted:
            return "未授权，请前往系统设置开启照片访问"
        }
    }

    public var voiceStatusSummary: String {
        if voiceFullyAuthorized {
            return "麦克风与中文语音识别均已就绪"
        }
        if microphoneNotDetermined || speechNotDetermined {
            return "点击授权麦克风与语音识别以启用语音搜图"
        }
        return "未完整授权，可前往系统设置开启或使用键盘语音"
    }

    public var keyboardStatusSummary: String {
        if keyboardExtensionEnabled {
            return "「趣宝宝找图键盘」已启用，微信内点地球键可原地找图"
        }
        return "尚未启用，前往 设置 → 通用 → 键盘 添加并开启「允许完全访问」"
    }
}

/// Bridges `PHPhotoLibraryChangeObserver` callbacks safely onto the `@MainActor` scheduler.
private final class PhotoLibraryChangeObserverProxy: NSObject, PHPhotoLibraryChangeObserver, Sendable {
    private let onLibraryChanged: @Sendable () -> Void

    init(onLibraryChanged: @escaping @Sendable () -> Void) {
        self.onLibraryChanged = onLibraryChanged
    }

    func photoLibraryDidChange(_ changeInstance: PHChange) {
        onLibraryChanged()
    }
}

/// Thread-safe one-shot completion guard around `BGProcessingTask` for Swift 6 concurrency safety.
private final class BGTaskCompletionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var completed = false
    private let task: BGProcessingTask

    init(_ task: BGProcessingTask) {
        self.task = task
    }

    func finish(success: Bool) {
        lock.lock()
        let shouldFinish = !completed
        completed = true
        lock.unlock()
        if shouldFinish {
            task.setTaskCompleted(success: success)
        }
    }
}

/// Native iOS 3-layer sync scheduler & permission inspector (Decision D6-A):
/// 1. Foreground `PHPhotoLibraryChangeObserver` with 3-second debounce triggering incremental sync.
/// 2. Return-to-foreground automatic incremental sync hook.
/// 3. `BGProcessingTask` (`$(PRODUCT_BUNDLE_IDENTIFIER).sync`) registered once at launch and scheduled on demand.
@MainActor
public final class BackgroundSyncScheduler {
    public nonisolated static let photoChangeDebounceSeconds: TimeInterval = 3.0
    public nonisolated static let backgroundEarliestBeginInterval: TimeInterval = 15 * 60
    public nonisolated static let startupAutoCleanDelaySeconds: TimeInterval = 25.0

    public let taskIdentifier: String

    private let preferences: any PreferencesStoreProtocol
    private let localSyncEngine: LocalSyncEngine
    private let photoLibraryScanner: PhotoLibraryScanner
    private let autoCleanEngine: AutoCleanEngine?
    private let autoCleanLedger: (any AutoCleanLedgerProtocol)?

    private var didRegisterBGTask = false
    private var photoObserverProxy: PhotoLibraryChangeObserverProxy?
    private var debounceTask: Task<Void, Never>?

    public init(
        preferences: any PreferencesStoreProtocol,
        localSyncEngine: LocalSyncEngine,
        photoLibraryScanner: PhotoLibraryScanner,
        autoCleanEngine: AutoCleanEngine? = nil,
        autoCleanLedger: (any AutoCleanLedgerProtocol)? = nil,
        bundleIdentifier: String? = Bundle.main.bundleIdentifier
    ) {
        let resolvedBundleId: String
        if let raw = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            resolvedBundleId = raw
        } else {
            resolvedBundleId = AppGroupConstants.defaultBundleIdentifier
        }
        self.taskIdentifier = AppGroupConstants.backgroundSyncTaskIdentifier(bundleIdentifier: resolvedBundleId)
        self.preferences = preferences
        self.localSyncEngine = localSyncEngine
        self.photoLibraryScanner = photoLibraryScanner
        self.autoCleanEngine = autoCleanEngine
        self.autoCleanLedger = autoCleanLedger
    }

    deinit {
        debounceTask?.cancel()
        if let proxy = photoObserverProxy {
            PHPhotoLibrary.shared().unregisterChangeObserver(proxy)
        }
    }

    // MARK: - BGProcessingTask Registration & Scheduling

    /// Registers the `BGProcessingTask` handler once during app launch (`PictureManagerApp.init`).
    public func registerBackgroundTask() {
        guard !didRegisterBGTask else { return }
        didRegisterBGTask = true

        let engine = localSyncEngine
        let prefs = preferences
        let identifier = taskIdentifier

        Self.registerBackgroundProcessingHandler(
            taskIdentifier: identifier,
            preferences: prefs,
            localSyncEngine: engine
        )
    }

    /// Registers the `BGTaskScheduler` handler outside `@MainActor` isolation because passing `using: nil`
    /// invokes the launch handler on a background serial queue (which would trip Swift 6's MainActor assertion).
    private nonisolated static func registerBackgroundProcessingHandler(
        taskIdentifier: String,
        preferences: any PreferencesStoreProtocol,
        localSyncEngine: LocalSyncEngine
    ) {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskIdentifier, using: nil) { task in
            guard let processingTask = task as? BGProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Self.handleBackgroundProcessingTask(
                processingTask,
                taskIdentifier: taskIdentifier,
                preferences: preferences,
                localSyncEngine: localSyncEngine
            )
        }
    }

    /// Submits (or cancels) the `BGProcessingTaskRequest` according to user auto-sync preferences.
    public func scheduleBackgroundSyncIfNeeded() async {
        let snapshot = await preferences.loadSnapshot()
        let hasWhitelist = snapshot.syncWhitelistFolders.contains { !MediaFormatSets.isExcludedFolderName($0) }
        guard snapshot.isConfigured && snapshot.autoSyncEnabled && hasWhitelist else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: taskIdentifier)
            return
        }

        let request = BGProcessingTaskRequest(identifier: taskIdentifier)
        request.requiresNetworkConnectivity = true
        request.requiresExternalPower = false
        request.earliestBeginDate = Date(timeIntervalSinceNow: Self.backgroundEarliestBeginInterval)

        try? BGTaskScheduler.shared.submit(request)
    }

    // MARK: - Foreground PhotoKit 3-Second Debounce Observer

    /// Starts observing PhotoKit changes while in the foreground when photo permission is readable.
    public func startForegroundPhotoObserverIfAuthorized() {
        guard photoObserverProxy == nil else { return }
        guard photoLibraryScanner.authorizationStatus().isReadable else { return }

        let proxy = PhotoLibraryChangeObserverProxy { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleDebouncedIncrementalSync()
            }
        }
        photoObserverProxy = proxy
        PHPhotoLibrary.shared().register(proxy)
    }

    public func stopForegroundPhotoObserver() {
        debounceTask?.cancel()
        debounceTask = nil
        if let proxy = photoObserverProxy {
            PHPhotoLibrary.shared().unregisterChangeObserver(proxy)
            photoObserverProxy = nil
        }
    }

    /// Invoked once on app startup to start the foreground observer and trigger the 25s delayed AutoClean check.
    public func handleAppStartup() async {
        startForegroundPhotoObserverIfAuthorized()
        await scheduleDelayedAutoCleanIfNeeded()
    }

    /// Invoked whenever `scenePhase` becomes `.active`.
    public func handleReturnToForeground() async {
        startForegroundPhotoObserverIfAuthorized()
        await scheduleDelayedAutoCleanIfNeeded()

        let snapshot = await preferences.loadSnapshot()
        let hasWhitelist = snapshot.syncWhitelistFolders.contains { !MediaFormatSets.isExcludedFolderName($0) }
        guard snapshot.isConfigured && snapshot.autoSyncEnabled && hasWhitelist else { return }
        guard photoLibraryScanner.authorizationStatus().isReadable else { return }

        await localSyncEngine.startSync(ignoreWifiGuard: false)
    }

    /// Triggers a delayed (default 25s) AutoClean verification check whenever `autoCleanAfterTagEnabled`
    /// is enabled and pending cleanup receipts exist in the ledger.
    public func scheduleDelayedAutoCleanIfNeeded(
        delaySeconds: TimeInterval = BackgroundSyncScheduler.startupAutoCleanDelaySeconds
    ) async {
        guard let autoCleanEngine else { return }
        let snapshot = await preferences.loadSnapshot()
        guard snapshot.isConfigured && snapshot.autoCleanAfterTagEnabled else { return }
        guard photoLibraryScanner.authorizationStatus().isReadable else { return }

        let pendingCount: Int
        if let autoCleanLedger {
            pendingCount = await autoCleanLedger.count()
        } else {
            pendingCount = await autoCleanEngine.pendingReceiptCount()
        }
        guard pendingCount > 0 else { return }

        await autoCleanEngine.scheduleDelayedPoll(
            delaySeconds: delaySeconds,
            backfillSyncedWhitelist: false
        )
    }

    /// Invoked when `scenePhase` enters `.background`.
    public func handleEnterBackground() async {
        debounceTask?.cancel()
        debounceTask = nil
        await scheduleBackgroundSyncIfNeeded()
    }

    // MARK: - Real iOS Permission & Readiness Inspection

    public func inspectPermissions(
        apiClient: any APIClientProtocol,
        checkServerHealth: Bool = false
    ) async -> PermissionStatusSnapshot {
        let photoState = photoLibraryScanner.authorizationStatus()

        let micPermission = AVAudioSession.sharedInstance().recordPermission
        let micAuthorized = (micPermission == .granted)
        let micNotDetermined = (micPermission == .undetermined)

        let speechStatus = SFSpeechRecognizer.authorizationStatus()
        let speechAuthorized = (speechStatus == .authorized)
        let speechNotDetermined = (speechStatus == .notDetermined)

        let keyboardEnabled = Self.isCustomKeyboardEnabled()

        let snapshot = await preferences.loadSnapshot()
        let configured = snapshot.isConfigured
        let serverUrl = snapshot.normalizedServerUrl

        var reachable: Bool?
        var serverSummary: String
        if !configured {
            serverSummary = serverUrl.isEmpty ? "尚未配置服务器地址与账号" : "已填地址，请登录或配置访问口令"
        } else if checkServerHealth {
            do {
                let health = try await apiClient.checkHealth(serverUrl: serverUrl)
                reachable = (health.status.lowercased() == "ok" || !health.version.isEmpty)
                let verSuffix = health.version.isEmpty ? "" : " · \(health.version)"
                serverSummary = "已连接 \(Self.shortHost(serverUrl))\(verSuffix)"
            } catch {
                reachable = false
                serverSummary = "无法连接 \(Self.shortHost(serverUrl))：\(error.localizedDescription)"
            }
        } else {
            reachable = nil
            serverSummary = "已配置 \(Self.shortHost(serverUrl))"
        }

        return PermissionStatusSnapshot(
            photoLibraryStatus: photoState,
            microphoneAuthorized: micAuthorized,
            microphoneNotDetermined: micNotDetermined,
            speechAuthorized: speechAuthorized,
            speechNotDetermined: speechNotDetermined,
            keyboardExtensionEnabled: keyboardEnabled,
            serverConfigured: configured,
            serverReachable: reachable,
            serverStatusSummary: serverSummary
        )
    }

    /// Detects whether the bundled Custom Keyboard Extension (`*.keyboard`) is enabled in iOS Settings.
    public static func isCustomKeyboardEnabled(
        bundleIdentifier: String? = Bundle.main.bundleIdentifier
    ) -> Bool {
        guard let keyboards = UserDefaults.standard.object(forKey: "AppleKeyboards") as? [String] else {
            return false
        }
        let mainId = (bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? (bundleIdentifier ?? AppGroupConstants.defaultBundleIdentifier)
            : AppGroupConstants.defaultBundleIdentifier
        let expectedKeyboardId = "\(mainId).keyboard"
        let defaultKeyboardId = "\(AppGroupConstants.defaultBundleIdentifier).keyboard"

        return keyboards.contains { entry in
            entry.caseInsensitiveCompare(expectedKeyboardId) == .orderedSame
                || entry.caseInsensitiveCompare(defaultKeyboardId) == .orderedSame
                || entry.lowercased().hasSuffix(".picturemanager.keyboard")
        }
    }

    /// Opens the app's iOS System Settings page.
    public static func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    // MARK: - Private Helpers

    private func scheduleDebouncedIncrementalSync() {
        debounceTask?.cancel()
        let delayNanos = UInt64(Self.photoChangeDebounceSeconds * 1_000_000_000)
        debounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delayNanos)
            guard !Task.isCancelled, let self else { return }
            let snapshot = await self.preferences.loadSnapshot()
            let hasWhitelist = snapshot.syncWhitelistFolders.contains { !MediaFormatSets.isExcludedFolderName($0) }
            guard snapshot.isConfigured && snapshot.autoSyncEnabled && hasWhitelist else { return }
            await self.localSyncEngine.startSync(ignoreWifiGuard: false)
        }
    }

    private nonisolated static func handleBackgroundProcessingTask(
        _ task: BGProcessingTask,
        taskIdentifier: String,
        preferences: any PreferencesStoreProtocol,
        localSyncEngine: LocalSyncEngine
    ) {
        let completionBox = BGTaskCompletionBox(task)
        let workTask = Task {
            let snapshot = await preferences.loadSnapshot()
            let hasWhitelist = snapshot.syncWhitelistFolders.contains { !MediaFormatSets.isExcludedFolderName($0) }
            guard snapshot.isConfigured && snapshot.autoSyncEnabled && hasWhitelist else {
                completionBox.finish(success: true)
                return
            }

            await localSyncEngine.startSync(ignoreWifiGuard: false)
            await localSyncEngine.waitForCurrentSync()

            // Re-schedule the next background processing window.
            let nextRequest = BGProcessingTaskRequest(identifier: taskIdentifier)
            nextRequest.requiresNetworkConnectivity = true
            nextRequest.requiresExternalPower = false
            nextRequest.earliestBeginDate = Date(timeIntervalSinceNow: backgroundEarliestBeginInterval)
            try? BGTaskScheduler.shared.submit(nextRequest)

            let finalProgress = await localSyncEngine.currentProgress()
            completionBox.finish(success: finalProgress.phase != .error)
        }

        task.expirationHandler = {
            workTask.cancel()
            Task {
                await localSyncEngine.cancelSync()
                completionBox.finish(success: false)
            }
        }
    }

    private static func shortHost(_ rawUrl: String) -> String {
        if let url = URL(string: rawUrl), let host = url.host, !host.isEmpty {
            if let port = url.port {
                return "\(host):\(port)"
            }
            return host
        }
        return rawUrl
    }
}
