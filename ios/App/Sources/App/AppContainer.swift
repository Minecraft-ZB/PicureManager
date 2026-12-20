import Foundation
import PictureManagerCore

/// Centralized dependency container assembling all `PictureManagerCore` engines/stores and iOS native services.
///
/// Highlights:
/// - Resolves the shared App Group (`group.<bundleId>`) for D1-A Keyboard Extension sharing.
/// - Configures `KeychainStore` with the App Group access group while relying on `KeychainStore`'s
///   automatic `-34018` (`errSecMissingEntitlement`) safe fallback to app-private Keychain on unsigned builds.
/// - Synchronizes server URL & token changes across `AppPreferencesStore`, `APIClient` calls, and `RemoteImageLoader`.
@MainActor
public final class AppContainer: ObservableObject {
    public let bundleIdentifier: String
    public let appGroupIdentifier: String

    // MARK: - Core Storage & Credentials
    public let keychainStore: KeychainStore
    public let syncCacheStore: SyncCacheStore
    public let autoCleanLedgerStore: AutoCleanLedgerStore
    public let tempSendLedgerStore: TempSendLedgerStore
    public let imageHostStore: ImageHostStore
    public let preferencesStore: AppPreferencesStore
    public let diskMediaCache: DiskMediaCache

    // MARK: - Core Networking & Media Engines
    public let sessionFactory: URLSessionFactory
    public let apiClient: APIClient
    public let chunkUploader: ChunkUploader
    public let imageHostClient: ImageHostClient
    public let photoLibraryScanner: PhotoLibraryScanner
    public let autoCleanEngine: AutoCleanEngine
    public let localSyncEngine: LocalSyncEngine
    public let mediaDownloader: MediaDownloader

    // MARK: - iOS Native Services
    public let remoteImageLoader: RemoteImageLoader
    public let videoPlaybackCoordinator: VideoPlaybackCoordinator
    public let speechSearchController: SpeechSearchController
    public let weChatShareBridge: WeChatShareBridge
    public let appUpdateChecker: AppUpdateChecker
    public let backgroundSyncScheduler: BackgroundSyncScheduler

    #if DEBUG
    private var debugFallbackServerUrl: String = ""
    private var debugFallbackToken: String = ""
    #endif

    public init(bundleIdentifier: String? = Bundle.main.bundleIdentifier) {
        let resolvedBundleId: String
        if let raw = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            resolvedBundleId = raw
        } else {
            resolvedBundleId = AppGroupConstants.defaultBundleIdentifier
        }
        let resolvedGroupId = AppGroupConstants.appGroupIdentifier(bundleIdentifier: resolvedBundleId)

        self.bundleIdentifier = resolvedBundleId
        self.appGroupIdentifier = resolvedGroupId

        // Storage layer (Keychain automatically falls back on -34018 when unsigned).
        let keychain = KeychainStore(service: resolvedBundleId, accessGroup: resolvedGroupId)
        let syncCache = SyncCacheStore(appGroupIdentifier: resolvedGroupId)
        let autoCleanLedger = AutoCleanLedgerStore(appGroupIdentifier: resolvedGroupId)
        let tempSendLedger = TempSendLedgerStore(appGroupIdentifier: resolvedGroupId)
        let imageHostStore = ImageHostStore(appGroupIdentifier: resolvedGroupId, keychain: keychain)
        let preferences = AppPreferencesStore(
            appGroupIdentifier: resolvedGroupId,
            keychain: keychain,
            syncCacheStore: syncCache
        )
        let diskCache = DiskMediaCache.mainApp()

        // Network & media engines.
        let sessions = URLSessionFactory.shared
        let apiClient = APIClient(sessions: sessions)
        let chunkUploader = ChunkUploader(sessions: sessions)
        let imageHostClient = ImageHostClient()
        let scanner = PhotoLibraryScanner()
        let autoClean = AutoCleanEngine(
            preferences: preferences,
            syncCache: syncCache,
            ledger: autoCleanLedger,
            apiClient: apiClient,
            scanner: scanner,
            assetCleaner: scanner
        )
        let syncEngine = LocalSyncEngine(
            preferences: preferences,
            syncCache: syncCache,
            autoCleanLedger: autoCleanLedger,
            apiClient: apiClient,
            chunkUploader: chunkUploader,
            scanner: scanner,
            fileProvider: scanner,
            autoCleanEngine: autoClean
        )
        let downloader = MediaDownloader(
            preferences: preferences,
            scanner: scanner,
            photoSaver: PhotoKitOriginalSaver()
        )

        // Native iOS services.
        let imageLoader = RemoteImageLoader(
            apiClient: apiClient,
            diskCache: diskCache,
            credentialsProvider: { [preferences] in
                let url = await preferences.getServerUrl()
                let token = await preferences.getAPIToken()
                return (url, token)
            },
            memoryLimitBytes: MediaCacheBudget.mainAppMemoryLimitBytes
        )
        let shareBridge = WeChatShareBridge(
            apiClient: apiClient,
            preferences: preferences,
            tempSendLedger: tempSendLedger,
            remoteImageLoader: imageLoader
        )
        let updateChecker = AppUpdateChecker(session: sessions.standardSession)
        let bgScheduler = BackgroundSyncScheduler(
            preferences: preferences,
            localSyncEngine: syncEngine,
            photoLibraryScanner: scanner,
            autoCleanEngine: autoClean,
            autoCleanLedger: autoCleanLedger,
            bundleIdentifier: resolvedBundleId
        )

        self.keychainStore = keychain
        self.syncCacheStore = syncCache
        self.autoCleanLedgerStore = autoCleanLedger
        self.tempSendLedgerStore = tempSendLedger
        self.imageHostStore = imageHostStore
        self.preferencesStore = preferences
        self.diskMediaCache = diskCache
        self.sessionFactory = sessions
        self.apiClient = apiClient
        self.chunkUploader = chunkUploader
        self.imageHostClient = imageHostClient
        self.photoLibraryScanner = scanner
        self.autoCleanEngine = autoClean
        self.localSyncEngine = syncEngine
        self.mediaDownloader = downloader
        self.remoteImageLoader = imageLoader
        self.videoPlaybackCoordinator = .shared
        self.speechSearchController = SpeechSearchController()
        self.weChatShareBridge = shareBridge
        self.appUpdateChecker = updateChecker
        self.backgroundSyncScheduler = bgScheduler

        // Wire account-session-change hook so switching or logging out immediately purges media caches
        // and updates RemoteImageLoader credentials.
        Task {
            await preferences.setOnAccountSessionChanged { [preferences, diskCache, imageLoader] in
                await diskCache.clearMemoryCache()
                let url = await preferences.getServerUrl()
                let token = await preferences.getAPIToken()
                await imageLoader.updateCredentials(serverUrl: url, token: token)
            }
            await syncCredentialsFromPreferences()
        }
    }

    // MARK: - Credential Synchronization

    /// Reads the latest `serverUrl` and `apiToken` from `AppPreferencesStore` and refreshes `RemoteImageLoader`.
    public func syncCredentialsFromPreferences() async {
        let serverUrl = await preferencesStore.getServerUrl()
        let token = await preferencesStore.getAPIToken()
        await remoteImageLoader.updateCredentials(serverUrl: serverUrl, token: token)
    }

    /// Explicitly pushes updated server URL / token values into `RemoteImageLoader`.
    public func syncCredentials(serverUrl: String, token: String) async {
        #if DEBUG
        debugFallbackServerUrl = serverUrl
        debugFallbackToken = token
        #endif
        await remoteImageLoader.updateCredentials(serverUrl: serverUrl, token: token)
    }

    /// Returns the normalized `(serverUrl, token)` currently persisted in `AppPreferencesStore`.
    public func currentCredentials() async -> (serverUrl: String, token: String) {
        let serverUrl = await preferencesStore.getServerUrl()
        let token = await preferencesStore.getAPIToken()
        #if DEBUG
        let resolvedUrl = serverUrl.isEmpty ? debugFallbackServerUrl : serverUrl
        let resolvedToken = token.isEmpty ? debugFallbackToken : token
        return (resolvedUrl, resolvedToken)
        #else
        return (serverUrl, token)
        #endif
    }

    /// Builds a fresh `MediaStreamLoader` configured with the active server credentials for Range 206 playback.
    public func makeMediaStreamLoader(
        onStreamEvent: (@Sendable (MediaStreamEvent) -> Void)? = nil
    ) async -> MediaStreamLoader {
        let (_, token) = await currentCredentials()
        return MediaStreamLoader(token: token, onStreamEvent: onStreamEvent)
    }
}
