import Foundation
import PictureManagerCore
import SwiftUI
import UIKit

/// Top-level 3-Tab navigation bar entries matching Android `MainActivity.kt`.
public enum RootTab: Int, CaseIterable, Identifiable, Sendable {
    case home = 0
    case gallery = 1
    case settings = 2

    public var id: Int { rawValue }

    public var emoji: String {
        switch self {
        case .home:
            return "🏠"
        case .gallery:
            return "🖼️"
        case .settings:
            return "⚙️"
        }
    }

    public var title: String {
        switch self {
        case .home:
            return "首页"
        case .gallery:
            return "图库"
        case .settings:
            return "设置"
        }
    }
}

/// Global `@MainActor` reactive application state shared across Home, Gallery, Viewer, Sync, and Settings.
@MainActor
public final class AppState: ObservableObject {
    public let container: AppContainer
    public let toastCenter: PMToastCenter

    // MARK: - Navigation & Immersive Dock State
    @Published public var activeTab: RootTab = .home
    @Published public var isDockHidden: Bool = false
    @Published public var isViewerOpen: Bool = false
    /// Incremented whenever leaving Gallery so Layer 2 restores its floating top chrome and resets transient state.
    @Published public var galleryResetChromeToken: UInt64 = 0

    // MARK: - Account, Server & Cloud Metadata
    @Published public var serverURL: String = ""
    @Published public var apiToken: String = ""
    @Published public var isConfigured: Bool = false
    @Published public var isLoggedIn: Bool = false
    @Published public var currentProfile: UserProfile?
    @Published public var stats: StatsResponse?
    @Published public var libraries: [LibraryInfo] = []
    @Published public var folders: [FolderItem] = []
    @Published public var quickTags: [QuickTagItem] = []
    @Published public var trashCount: Int = 0
    @Published public var preferences: AppPreferencesSnapshot = .default
    @Published public var isRefreshingAccount: Bool = false
    @Published public var lastAccountError: String?

    // MARK: - Sync, Cleanup, Temp Send, Update & Permissions
    @Published public var syncProgress: SyncProgress = .idle
    @Published public var tempSendCount: Int = 0
    @Published public var pendingCleanupCount: Int = 0
    @Published public var pendingCleanupBytes: Int64 = 0
    @Published public var lastCleanupOutcome: AutoCleanupOutcome?
    @Published public var availableUpdate: AppUpdateInfo?
    @Published public var permissionStatus: PermissionStatusSnapshot = .initial

    // MARK: - Cross-Feature Reactive Event Broadcasts
    @Published public var galleryReloadToken: UInt64 = 0
    @Published public var viewerMutatedItem: PictureItem?
    @Published public var deletedItemKeys: Set<String> = []
    @Published public var quickSearchAutoClearToken: UInt64 = 0
    @Published public var aiProfileChangedToken: UInt64 = 0
    @Published public var imageHostChangedToken: UInt64 = 0
    @Published public var libraryMutatedToken: UInt64 = 0

    private var didBootstrap = false
    private var syncProgressTask: Task<Void, Never>?
    private var autoCleanOutcomeTask: Task<Void, Never>?
    private var lastBackgroundedAt: Date?
    #if !PM_APP_STORE
    private var lastUpdateCheckAt: Date?
    #endif
    #if DEBUG
    private var debugUITestServerURLFallback: String?
    private var debugUITestTokenFallback: String?
    #endif

    public init(container: AppContainer, toastCenter: PMToastCenter = PMToastCenter()) {
        self.container = container
        self.toastCenter = toastCenter
    }

    deinit {
        syncProgressTask?.cancel()
        autoCleanOutcomeTask?.cancel()
    }

    // MARK: - Computed Capabilities & Role Guards

    /// True if the signed-in account holds private photo permission (from `/api/auth/me` or `/api/stats`).
    public var canAccessPrivate: Bool {
        if let profile = currentProfile {
            return profile.canAccessPrivate && !profile.isStaff
        }
        return stats?.canAccessPrivate ?? false
    }

    /// True if the account can access private photos AND at least one active private item exists (`/api/stats`).
    public var hasVisiblePrivateItems: Bool {
        guard let stats else { return false }
        return stats.canAccessPrivate && stats.privateActive > 0
    }

    /// True when authenticated with the read-only `PM_STAFF_TOKEN`.
    public var isStaff: Bool {
        currentProfile?.isStaff ?? (stats?.role.lowercased() == "staff")
    }

    /// Effective bottom Dock hidden state (`isDockHidden || isViewerOpen`).
    public var effectiveDockHidden: Bool {
        isDockHidden || isViewerOpen
    }

    /// True when the active account can manage local sync / destructive actions (configured & non-staff).
    public var canPerformWriteOperations: Bool {
        isConfigured && !isStaff
    }

    // MARK: - Bootstrap & Lifecycle

    /// One-time startup bootstrap invoked by `PictureManagerApp`.
    public func bootstrap() async {
        guard !didBootstrap else { return }
        didBootstrap = true

        #if DEBUG
        await applyDebugUITestEnvironmentIfPresent()
        #endif

        await reloadPreferences()
        await container.syncCredentials(serverUrl: serverURL, token: apiToken)
        container.weChatShareBridge.cleanupStaleShareStaging()
        startObservingSyncProgress()
        startObservingAutoCleanOutcomes()
        await container.backgroundSyncScheduler.handleAppStartup()

        await refreshLocalCounters(checkServerHealth: isConfigured)

        if isConfigured {
            await refreshAll()
        }

        #if !PM_APP_STORE
        // Silent GitHub Releases check (D5-A, never calls backend /api/app/download.apk).
        _ = await checkForUpdates(silent: true)
        #endif
    }

    /// Handles SwiftUI `scenePhase` transitions (D2-A timeout auto-clear, D6-A foreground sync, AVPlayer pause).
    public func handleScenePhaseChange(_ phase: ScenePhase) {
        switch phase {
        case .inactive:
            VideoPlaybackCoordinator.shared.pauseAll()
        case .background:
            VideoPlaybackCoordinator.shared.pauseAll()
            lastBackgroundedAt = Date()
            Task {
                await container.backgroundSyncScheduler.handleEnterBackground()
            }
        case .active:
            let elapsedBackground = lastBackgroundedAt.map { Date().timeIntervalSince($0) } ?? 0
            lastBackgroundedAt = nil

            Task {
                await reloadPreferences()

                // D2-A: Trigger QuickSearch auto-clear when returning after configured timeout.
                if preferences.autoClearSearchEnabled && preferences.autoClearOnTimeout {
                    let threshold = TimeInterval(preferences.autoClearSearchSeconds)
                    if elapsedBackground >= threshold {
                        quickSearchAutoClearToken &+= 1
                    }
                }

                await refreshLocalCounters(checkServerHealth: false)

                if isConfigured {
                    await refreshAuthAndStats()
                }

                // D6-A: Resume foreground observer & trigger incremental sync if auto-sync is enabled.
                await container.backgroundSyncScheduler.handleReturnToForeground()

                #if !PM_APP_STORE
                // Silent 6-hour periodic GitHub Releases check.
                if let lastCheck = lastUpdateCheckAt, Date().timeIntervalSince(lastCheck) < 6 * 3600 {
                    // Skip redundant check within 6 hours.
                } else {
                    _ = await checkForUpdates(silent: true)
                }
                #endif
            }
        @unknown default:
            break
        }
    }

    // MARK: - Tab & Chrome Coordination

    public func selectTab(_ tab: RootTab) {
        if activeTab != tab {
            PMHaptics.selection()
        }
        let previous = activeTab
        activeTab = tab

        // Switching back to Home or Settings always restores the bottom Dock and resets Gallery top chrome.
        if tab != .gallery {
            isDockHidden = false
            if previous == .gallery {
                galleryResetChromeToken &+= 1
            }
        }
    }

    public func setDockHidden(_ hidden: Bool) {
        guard activeTab == .gallery || !hidden else { return }
        if isDockHidden != hidden {
            isDockHidden = hidden
        }
    }

    public func setViewerOpen(_ open: Bool) {
        if isViewerOpen != open {
            isViewerOpen = open
        }
        if open {
            dismissKeyboard()
        } else {
            VideoPlaybackCoordinator.shared.stopAll()
        }
    }

    public func dismissKeyboard() {
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )
    }

    // MARK: - Cross-Feature Event Broadcast Helpers

    public func requestGalleryReload() {
        galleryReloadToken &+= 1
    }

    public func notifyItemMutated(_ item: PictureItem) {
        viewerMutatedItem = item
    }

    public func notifyItemsDeleted(uniqueKeys: [String]) {
        guard !uniqueKeys.isEmpty else { return }
        deletedItemKeys.formUnion(uniqueKeys)
        galleryReloadToken &+= 1
        Task {
            await refreshAuthAndStats()
        }
    }

    public func notifyAIProfilesChanged() {
        aiProfileChangedToken &+= 1
        Task {
            await reloadPreferences()
        }
    }

    public func notifyImageHostsChanged() {
        imageHostChangedToken &+= 1
    }

    public func notifyLibrariesMutated(_ updatedLibraries: [LibraryInfo]? = nil) {
        if let updatedLibraries {
            libraries = updatedLibraries
        }
        libraryMutatedToken &+= 1
        galleryReloadToken &+= 1
        if updatedLibraries == nil {
            Task {
                await refreshLibraries()
            }
        }
    }

    // MARK: - Preferences, Server Config & Auth Session

    public func reloadPreferences() async {
        let snapshot = await container.preferencesStore.loadSnapshot()
        preferences = snapshot
        #if DEBUG
        let resolvedServer = snapshot.normalizedServerUrl.isEmpty
            ? (debugUITestServerURLFallback ?? "")
            : snapshot.normalizedServerUrl
        let resolvedToken = snapshot.apiToken.isEmpty
            ? (debugUITestTokenFallback ?? "")
            : snapshot.apiToken
        serverURL = resolvedServer
        apiToken = resolvedToken
        isConfigured = resolvedServer.hasPrefix("http") && resolvedToken.count >= 8
        if !isConfigured {
            isLoggedIn = false
        }
        #else
        serverURL = snapshot.normalizedServerUrl
        apiToken = snapshot.apiToken
        isConfigured = snapshot.isConfigured
        if !snapshot.isConfigured {
            isLoggedIn = false
        }
        #endif
    }

    /// Saves updated server address (and optional token), purges stale cache/folders if server host changed,
    /// refreshes `RemoteImageLoader`, and reloads preferences.
    public func applyServerConfig(serverUrl: String, token: String?) async {
        let previousServerUrl = await container.preferencesStore.getServerUrl()
        let normalized = AppPreferencesSnapshot.normalizeServerURL(serverUrl)
        let serverChanged = !previousServerUrl.isEmpty
            && previousServerUrl.caseInsensitiveCompare(normalized) != .orderedSame

        await container.preferencesStore.setServerUrl(normalized)
        if let token {
            let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedToken.isEmpty {
                await container.preferencesStore.setAPIToken(trimmedToken)
            }
        }
        if serverChanged {
            await container.preferencesStore.setSelectedFolders([])
            await container.syncCacheStore.clearAll()
            await container.remoteImageLoader.clearMemoryCache()
            folders = []
            libraries = []
            quickTags = []
            stats = nil
            deletedItemKeys.removeAll()
            galleryReloadToken &+= 1
        }
        await reloadPreferences()
        await container.syncCredentials(serverUrl: serverURL, token: apiToken)
        await refreshLocalCounters(checkServerHealth: isConfigured)
    }

    /// Persists an authenticated email/register/bind-email session, purges caches, and refreshes all cloud data.
    /// Returns `true` when credentials were verified persisted and active.
    @discardableResult
    public func applyAuthResult(_ result: AuthResult, serverUrl: String? = nil) async -> Bool {
        if let serverUrl {
            let normalized = AppPreferencesSnapshot.normalizeServerURL(serverUrl)
            if !normalized.isEmpty {
                await container.preferencesStore.setServerUrl(normalized)
            }
        }
        let trimmedResultToken = result.token.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveToken = trimmedResultToken.isEmpty ? apiToken : trimmedResultToken
        await container.preferencesStore.saveAccountSession(
            token: effectiveToken,
            email: result.user.email,
            displayName: result.user.displayName,
            isOwner: result.user.isOwner
        )
        currentProfile = result.user
        trashCount = result.user.trashCount
        lastAccountError = nil
        deletedItemKeys.removeAll()

        await reloadPreferences()
        guard isConfigured else {
            isLoggedIn = false
            #if PM_APP_STORE
            lastAccountError = "登录凭据未能安全写入本地存储，请重试"
            #else
            lastAccountError = "登录凭据未能安全写入本地存储，请重试或检查签名权限"
            #endif
            return false
        }

        isLoggedIn = true
        await container.syncCredentials(serverUrl: serverURL, token: apiToken)
        galleryReloadToken &+= 1
        await refreshAll()
        return true
    }

    /// Persists a verified API token session (Branch 2 of `ServerConfigSheet`), purges caches,
    /// updates identity state immediately, and refreshes cloud libraries/folders/tags.
    @discardableResult
    public func applyTokenSession(
        serverUrl: String,
        token: String,
        profile: UserProfile,
        stats: StatsResponse
    ) async -> Bool {
        let normalized = AppPreferencesSnapshot.normalizeServerURL(serverUrl)
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized.hasPrefix("http"), trimmedToken.count >= 8 else {
            return false
        }

        await container.preferencesStore.setServerUrl(normalized)
        await container.preferencesStore.saveAccountSession(
            token: trimmedToken,
            email: profile.email,
            displayName: profile.displayName,
            isOwner: profile.isOwner
        )
        currentProfile = profile
        self.stats = stats
        trashCount = max(profile.trashCount, stats.trashCount)
        lastAccountError = nil
        deletedItemKeys.removeAll()

        await reloadPreferences()
        guard isConfigured else {
            isLoggedIn = false
            #if PM_APP_STORE
            lastAccountError = "访问口令未能安全写入本地存储，请重试"
            #else
            lastAccountError = "访问口令未能安全写入本地存储，请重试或检查签名权限"
            #endif
            return false
        }

        isLoggedIn = true
        await container.syncCredentials(serverUrl: serverURL, token: apiToken)
        galleryReloadToken &+= 1
        await refreshAll()
        return true
    }

    /// Logs out of the current session, wipes `selected_folders` + `SyncCacheStore` + media RAM caches.
    public func logout() async {
        let activeUrl = serverURL
        let activeTok = apiToken
        if !activeUrl.isEmpty && !activeTok.isEmpty {
            await container.apiClient.logout(serverUrl: activeUrl, token: activeTok)
        }
        await container.preferencesStore.clearAccountSession()
        await container.remoteImageLoader.clearMemoryCache()

        currentProfile = nil
        stats = nil
        libraries = []
        folders = []
        quickTags = []
        trashCount = 0
        isLoggedIn = false
        lastAccountError = nil
        deletedItemKeys.removeAll()
        #if DEBUG
        debugUITestServerURLFallback = nil
        debugUITestTokenFallback = nil
        #endif

        await reloadPreferences()
        await container.syncCredentials(serverUrl: serverURL, token: apiToken)
        galleryReloadToken &+= 1
        await refreshLocalCounters(checkServerHealth: false)
    }

    // MARK: - Cloud Data Refresh

    public func refreshAll() async {
        await reloadPreferences()
        guard isConfigured else {
            isLoggedIn = false
            return
        }
        await container.syncCredentials(serverUrl: serverURL, token: apiToken)

        async let authTask: Void = refreshAuthAndStats()
        async let libsTask: Void = refreshLibraries()
        async let foldersTask: Void = refreshFolders()
        async let tagsTask: Void = refreshQuickTags()
        async let localTask: Void = refreshLocalCounters(checkServerHealth: false)

        _ = await (authTask, libsTask, foldersTask, tagsTask, localTask)
    }

    public func refreshAuthAndStats() async {
        await reloadPreferences()
        guard isConfigured else {
            isLoggedIn = false
            currentProfile = nil
            stats = nil
            trashCount = 0
            return
        }

        isRefreshingAccount = true
        defer { isRefreshingAccount = false }

        let url = serverURL
        let tok = apiToken
        let client = container.apiClient

        async let meResult: Result<UserProfile, any Error> = {
            do {
                return .success(try await client.fetchMe(serverUrl: url, token: tok))
            } catch {
                return .failure(error)
            }
        }()

        async let statsResult: Result<StatsResponse, any Error> = {
            do {
                return .success(try await client.fetchStats(serverUrl: url, token: tok))
            } catch {
                return .failure(error)
            }
        }()

        let (meRes, statsRes) = await (meResult, statsResult)

        switch meRes {
        case let .success(profile):
            currentProfile = profile
            trashCount = profile.trashCount
            isLoggedIn = true
            lastAccountError = nil
            await container.preferencesStore.setUserEmail(profile.email)
            await container.preferencesStore.setUserDisplayName(profile.displayName)
            await container.preferencesStore.setIsOwner(profile.isOwner)
        case let .failure(error):
            if let apiErr = error as? APIError, case .unauthorized = apiErr {
                isLoggedIn = false
            }
            lastAccountError = error.localizedDescription
        }

        switch statsRes {
        case let .success(statsData):
            stats = statsData
            if currentProfile == nil {
                trashCount = statsData.trashCount
                isLoggedIn = true
            } else {
                trashCount = max(trashCount, statsData.trashCount)
            }
            lastAccountError = nil
        case let .failure(error):
            if lastAccountError == nil {
                lastAccountError = error.localizedDescription
            }
        }
    }

    public func refreshLibraries() async {
        guard isConfigured else {
            libraries = []
            return
        }
        do {
            let fetched = try await container.apiClient.fetchLibraries(
                serverUrl: serverURL,
                token: apiToken
            )
            libraries = fetched
        } catch {
            // Keep previously loaded libraries on transient network errors.
        }
    }

    public func refreshFolders(scope: SearchScope = .all, libraryId: String? = nil) async {
        guard isConfigured else {
            folders = []
            return
        }
        do {
            let fetched = try await container.apiClient.fetchFolders(
                serverUrl: serverURL,
                token: apiToken,
                scope: scope,
                libraryId: libraryId
            )
            folders = fetched
        } catch {
            // Keep previously loaded folders on transient network errors.
        }
    }

    public func refreshQuickTags() async {
        guard isConfigured else {
            quickTags = []
            return
        }
        do {
            let fetched = try await container.apiClient.listQuickTags(
                serverUrl: serverURL,
                token: apiToken
            )
            quickTags = fetched
        } catch {
            // Non-fatal.
        }
    }

    // MARK: - Local Counters, Temp Send Album & Auto-Clean

    public func refreshLocalCounters(checkServerHealth: Bool = false) async {
        let tempCount = await container.weChatShareBridge.tempSendCount()
        let ledgerSummary = await container.autoCleanLedgerStore.summary()
        let lastClean = await container.autoCleanEngine.lastOutcome()
        let perms = await container.backgroundSyncScheduler.inspectPermissions(
            apiClient: container.apiClient,
            checkServerHealth: checkServerHealth
        )

        tempSendCount = tempCount
        if let lastClean, !lastClean.readyAssetIdentifiers.isEmpty {
            pendingCleanupCount = lastClean.readyAssetIdentifiers.count
            pendingCleanupBytes = lastClean.readyTotalBytes
        } else {
            pendingCleanupCount = ledgerSummary.totalCount
            pendingCleanupBytes = ledgerSummary.totalBytes
        }
        lastCleanupOutcome = lastClean
        permissionStatus = perms
    }

    @discardableResult
    public func cleanupTempSendAlbum() async -> TempAlbumCleanupResult {
        let result = await container.weChatShareBridge.cleanupTempSendAlbum()
        tempSendCount = result.remainingCount
        if result.ok {
            toastCenter.showSuccess(result.message)
        } else {
            toastCenter.showWarning(result.message)
        }
        return result
    }

    // MARK: - Local Lossless Sync Actions

    public func startSync(ignoreWifiGuard: Bool = true) {
        Task {
            await container.localSyncEngine.startSync(ignoreWifiGuard: ignoreWifiGuard)
            await container.backgroundSyncScheduler.scheduleBackgroundSyncIfNeeded()
        }
    }

    public func stopSync() {
        Task {
            await container.localSyncEngine.cancelSync()
        }
    }

    // MARK: - GitHub Releases Update Check (D5-A)

    @discardableResult
    public func checkForUpdates(silent: Bool = true) async -> AppUpdateInfo {
        #if PM_APP_STORE
        _ = silent
        availableUpdate = nil
        return .none
        #else
        lastUpdateCheckAt = Date()
        do {
            let info = try await container.appUpdateChecker.checkLatestRelease()
            availableUpdate = info.available ? info : nil
            if !silent && !info.available {
                toastCenter.showSuccess("当前已是最新版本（\(AppGroupConstants.displayVersion)）")
            }
            return info
        } catch {
            if !silent {
                toastCenter.showError("检查更新失败：\(error.localizedDescription)")
            }
            return .none
        }
        #endif
    }

    #if DEBUG
    /// Optional Debug-only bootstrap injection for simulator UI tests against an isolated local test server.
    /// Completely compiled out of Release builds; never stores any hardcoded URL or credential.
    private func applyDebugUITestEnvironmentIfPresent() async {
        let env = ProcessInfo.processInfo.environment
        if let rawServer = env["PM_UI_TEST_SERVER_URL"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawServer.isEmpty {
            let normalized = AppPreferencesSnapshot.normalizeServerURL(rawServer)
            if !normalized.isEmpty {
                debugUITestServerURLFallback = normalized
                await container.preferencesStore.setServerUrl(normalized)
            }
        }
        if let rawToken = env["PM_UI_TEST_TOKEN"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawToken.isEmpty {
            debugUITestTokenFallback = rawToken
            await container.preferencesStore.setAPIToken(rawToken)
        }
    }
    #endif

    // MARK: - Sync Progress Stream Subscription

    private func startObservingSyncProgress() {
        syncProgressTask?.cancel()
        let engine = container.localSyncEngine
        syncProgressTask = Task { [weak self] in
            let stream = await engine.progressStream()
            for await progress in stream {
                guard !Task.isCancelled, let self else { break }
                let wasRunning = self.syncProgress.running
                self.syncProgress = progress

                if wasRunning && !progress.running {
                    if progress.uploadedCount > 0 {
                        await self.refreshAuthAndStats()
                        await self.refreshLibraries()
                        self.galleryReloadToken &+= 1
                    }
                    await self.refreshLocalCounters(checkServerHealth: false)
                }
            }
        }
    }

    private func startObservingAutoCleanOutcomes() {
        autoCleanOutcomeTask?.cancel()
        let engine = container.autoCleanEngine
        autoCleanOutcomeTask = Task { [weak self] in
            let stream = await engine.outcomeStream()
            for await outcome in stream {
                guard !Task.isCancelled, let self else { break }
                self.lastCleanupOutcome = outcome
                if !outcome.readyAssetIdentifiers.isEmpty {
                    self.pendingCleanupCount = outcome.readyAssetIdentifiers.count
                    self.pendingCleanupBytes = outcome.readyTotalBytes
                } else {
                    let ledgerSummary = await self.container.autoCleanLedgerStore.summary()
                    self.pendingCleanupCount = ledgerSummary.totalCount
                    self.pendingCleanupBytes = ledgerSummary.totalBytes
                }
            }
        }
    }
}
