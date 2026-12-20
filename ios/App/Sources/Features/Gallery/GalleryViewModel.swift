import Foundation
import PictureManagerCore
import SwiftUI

/// Centralized `@MainActor` state machine for Tab 1 (Gallery Layer 1 Cover Wall + Layer 2 Photo Grid).
@MainActor
public final class GalleryViewModel: ObservableObject {
    // MARK: - Layer Navigation
    @Published public var isBrowserOpen: Bool = false
    @Published public var activeLibrary: LibraryInfo?
    @Published public var isGlobalSearchMode: Bool = false

    // MARK: - Layer 1 State
    @Published public var globalSearchText: String = ""
    @Published public var isRefreshingLibraries: Bool = false
    @Published public var albumsErrorMessage: String?

    // MARK: - Layer 2 Search, Sort, Filter & Pagination
    @Published public var browserSearchText: String = ""
    @Published public var activeQuery: String = ""
    @Published public var activeSort: SortMode = .latest
    @Published public var activeFilter: FilterMode = .all
    @Published public var selectedFolders: Set<String> = []
    @Published public var cachedFolders: [FolderItem] = []
    @Published public var isLoadingFolders: Bool = false
    @Published public var showFolderPicker: Bool = false
    @Published public var showSortPicker: Bool = false

    @Published public var photoItems: [PictureItem] = []
    @Published public var totalMatches: Int = 0
    @Published public var lastLatencyMs: Int = 0
    @Published public var isLoadingPhotos: Bool = false
    @Published public var hasMorePhotos: Bool = false
    @Published public var photoErrorMessage: String?
    @Published public var scrollToTopToken: UInt64 = 0

    // MARK: - Grid Columns & Floating Chrome
    @Published public var gridColumns: Int = 3
    @Published public var isChromeHidden: Bool = false

    // MARK: - Multi-Select & Batch Delete
    @Published public var isMultiSelectMode: Bool = false
    @Published public var selectedOrder: [String] = []
    @Published public var isBatchDeleting: Bool = false

    // MARK: - AI Deep Search State
    @Published public var isAIResultMode: Bool = false
    @Published public var isAISearching: Bool = false
    @Published public var isAIBannerVisible: Bool = false
    @Published public var aiElapsedSeconds: Int = 0
    @Published public var aiBannerTitle: String = ""
    @Published public var aiBannerBody: String = ""
    @Published public var aiExpandedQueries: [String] = []
    @Published public var aiFallbackUsed: Bool = false
    @Published public var aiErrorMessage: String?
    @Published public var pendingAIRerunAfterProfileSwitch: Bool = false

    // MARK: - Private Coordination
    private var selectedItemsByKey: [String: PictureItem] = [:]
    private var loadRequestSeq: UInt64 = 0
    private var aiRequestSeq: UInt64 = 0
    private var currentLoadTask: Task<Void, Never>?
    private var currentAITask: Task<Void, Never>?
    private var aiStopwatchTask: Task<Void, Never>?
    private var scrollDeltaAccumulator: CGFloat = 0
    private var lastAppliedDeletedKeys: Set<String> = []
    private var skipNextReloadFromDeletion: Bool = false
    private var lastLoadedColumnsFromPrefs: Bool = false
    private var launchedBatchActionFromMultiSelect: Bool = false

    public static let pageSize: Int = 60
    public static let maxBatchImageHostCount: Int = 50
    public static let maxBatchWeChatCount: Int = 9

    public init() {}

    // MARK: - Derived Properties

    /// True whenever the bottom Dock must hide for immersive browsing or multi-select batch actions.
    public var shouldHideDock: Bool {
        isBrowserOpen && (isChromeHidden || isMultiSelectMode)
    }

    public var browserTitle: String {
        if isAIResultMode {
            if let lib = activeLibrary, !isGlobalSearchMode {
                return lib.name
            }
            return activeQuery.isEmpty ? "✨ AI 搜图" : "✨ AI 搜图：\(activeQuery)"
        }
        if let lib = activeLibrary, !isGlobalSearchMode {
            return lib.name
        }
        return activeQuery.isEmpty ? "全部已启用图库" : "搜索：\(activeQuery)"
    }

    public var browserSearchPlaceholder: String {
        if let lib = activeLibrary, !isGlobalSearchMode {
            return "在「\(lib.name)」中搜索..."
        }
        return "在全部已启用图库中搜索或点 ✨ AI..."
    }

    public var browserSubtitle: String {
        if isAISearching {
            return "✨ AI 深度搜图中..."
        }
        if isAIResultMode {
            if aiErrorMessage != nil {
                return "❌ AI 搜图失败"
            }
            let secText = lastLatencyMs >= 1000
                ? String(format: "%.1fs", Double(lastLatencyMs) / 1000.0)
                : "\(lastLatencyMs)ms"
            return "✨ AI 深搜 · 共 \(totalMatches) 项 (\(secText))"
        }
        if isLoadingPhotos && photoItems.isEmpty {
            return "正在加载..."
        }
        if let err = photoErrorMessage, photoItems.isEmpty {
            return "加载失败：\(err)"
        }
        var parts: [String] = []
        if lastLatencyMs > 0 {
            parts.append("共 \(totalMatches) 项 (\(lastLatencyMs)ms)")
        } else {
            parts.append("共 \(totalMatches) 项")
        }
        if activeSort != .latest {
            parts.append(activeSort.shortLabel)
        }
        if !selectedFolders.isEmpty {
            let sortedFolders = selectedFolders.sorted()
            let folderText = sortedFolders.count <= 2
                ? sortedFolders.joined(separator: "/")
                : "\(sortedFolders.count)个目录"
            parts.append(folderText)
        }
        return parts.joined(separator: " · ")
    }

    public var browserEmptyMessage: String {
        if isAISearching {
            return "✨ AI 正在理解「\(activeQuery)」并在图库中深度筛选..."
        }
        if isAIResultMode {
            if !aiBannerBody.isEmpty {
                return "AI 深度搜图暂未找到匹配图片\n\(aiBannerBody)"
            }
            return "AI 深度搜图暂未找到匹配图片"
        }
        if activeFilter != .all {
            return "当前筛选条件下暂无图片，点「全部」可查看所有媒体"
        }
        if !activeQuery.isEmpty || !selectedFolders.isEmpty {
            return "未找到匹配的图片，试试换个关键词，或点右上角「✨ AI」用自然语言深度搜图"
        }
        return "这个图库目前还是空的\n可以在「设置 → 本地相册无损同步」上传或从其它图库复制过来"
    }

    public var selectedItemsOrdered: [PictureItem] {
        selectedOrder.compactMap { selectedItemsByKey[$0] }
    }

    public var selectedDeletableItems: [PictureItem] {
        selectedItemsOrdered.filter { $0.canDelete && !$0.libraryId.isEmpty }
    }

    public var selectedTotalBytes: Int64 {
        selectedItemsOrdered.reduce(Int64(0)) { partial, item in
            partial + max(Int64(0), item.sizeBytes)
        }
    }

    public var isAllLoadedSelected: Bool {
        !photoItems.isEmpty && selectedOrder.count >= photoItems.count
    }

    public var selectionOrderMap: [String: Int] {
        var map: [String: Int] = [:]
        map.reserveCapacity(selectedOrder.count)
        for (idx, key) in selectedOrder.enumerated() {
            map[key] = idx + 1
        }
        return map
    }

    // MARK: - Initialization & Preferences

    public func loadPersistedGridColumnsIfNeeded(container: AppContainer) async {
        guard !lastLoadedColumnsFromPrefs else { return }
        lastLoadedColumnsFromPrefs = true
        let saved = await container.preferencesStore.getGalleryGridColumns()
        gridColumns = min(5, max(2, saved))
    }

    public func setGridColumns(
        _ newColumns: Int,
        container: AppContainer,
        toastCenter: PMToastCenter,
        showToast: Bool
    ) {
        let clamped = min(5, max(2, newColumns))
        guard clamped != gridColumns else { return }
        gridColumns = clamped
        PMHaptics.selection()
        Task {
            await container.preferencesStore.setGalleryGridColumns(clamped)
        }
        if showToast {
            toastCenter.show("预览视图已切换：\(Self.gridColumnModeLabel(for: clamped))", style: .info)
        }
    }

    public func cycleGridColumns(container: AppContainer, toastCenter: PMToastCenter) {
        let next: Int
        switch gridColumns {
        case 2:
            next = 3
        case 3:
            next = 4
        case 4:
            next = 5
        default:
            next = 2
        }
        setGridColumns(next, container: container, toastCenter: toastCenter, showToast: true)
    }

    public static func gridColumnModeLabel(for columns: Int) -> String {
        switch columns {
        case 2:
            return "2列·大图"
        case 3:
            return "3列·舒适"
        case 4:
            return "4列·紧凑"
        default:
            return "5列·总览"
        }
    }

    // MARK: - Layer 1 Refresh

    public func refreshLibraries(appState: AppState, showErrorToast: Bool = false) async {
        guard appState.isConfigured else {
            albumsErrorMessage = nil
            return
        }
        isRefreshingLibraries = true
        albumsErrorMessage = nil
        defer { isRefreshingLibraries = false }

        do {
            let fetched = try await appState.container.apiClient.fetchLibraries(
                serverUrl: appState.serverURL,
                token: appState.apiToken
            )
            appState.libraries = fetched
            syncActiveLibraryFromList(fetched, appState: appState)
            await appState.refreshAuthAndStats()
        } catch is CancellationError {
            return
        } catch {
            albumsErrorMessage = error.localizedDescription
            if showErrorToast {
                appState.toastCenter.showError("刷新图库失败：\(error.localizedDescription)")
            }
        }
    }

    // MARK: - Layer Transitions

    public func openAlbum(_ library: LibraryInfo, appState: AppState) {
        cancelRunningRequests()
        activeLibrary = library
        isGlobalSearchMode = false
        activeQuery = ""
        browserSearchText = ""
        activeSort = .latest
        activeFilter = .all
        selectedFolders.removeAll()
        cachedFolders = []
        showFolderPicker = false
        showSortPicker = false
        resetAIState()
        exitMultiSelect(appState: appState)
        setChromeHidden(false, appState: appState)
        photoItems = []
        totalMatches = 0
        lastLatencyMs = 0
        photoErrorMessage = nil

        appState.dismissKeyboard()
        withAnimation(PMAnimation.appleEaseOut(duration: 0.23)) {
            isBrowserOpen = true
        }
        syncDockState(appState: appState)
        loadPhotos(reset: true, appState: appState)
    }

    public func openGlobalSearch(query: String, appState: AppState) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        cancelRunningRequests()
        activeLibrary = nil
        isGlobalSearchMode = true
        activeQuery = trimmed
        browserSearchText = trimmed
        activeSort = .latest
        activeFilter = .all
        selectedFolders.removeAll()
        cachedFolders = []
        showFolderPicker = false
        showSortPicker = false
        resetAIState()
        exitMultiSelect(appState: appState)
        setChromeHidden(false, appState: appState)
        photoItems = []
        totalMatches = 0
        lastLatencyMs = 0
        photoErrorMessage = nil

        appState.dismissKeyboard()
        withAnimation(PMAnimation.appleEaseOut(duration: 0.23)) {
            isBrowserOpen = true
        }
        syncDockState(appState: appState)
        loadPhotos(reset: true, appState: appState)
    }

    public func openGlobalAISearch(query: String, appState: AppState, router: AppRouter) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            appState.toastCenter.showWarning("请输入抽象描述后再点「✨ AI」（长按可切方案）")
            return
        }
        cancelRunningRequests()
        activeLibrary = nil
        isGlobalSearchMode = true
        activeQuery = trimmed
        browserSearchText = trimmed
        activeSort = .latest
        activeFilter = .all
        selectedFolders.removeAll()
        cachedFolders = []
        showFolderPicker = false
        showSortPicker = false
        exitMultiSelect(appState: appState)
        setChromeHidden(false, appState: appState)
        photoItems = []
        totalMatches = 0
        lastLatencyMs = 0
        photoErrorMessage = nil

        appState.dismissKeyboard()
        withAnimation(PMAnimation.appleEaseOut(duration: 0.23)) {
            isBrowserOpen = true
        }
        syncDockState(appState: appState)
        runAIDeepSearch(query: trimmed, appState: appState, router: router)
    }

    public func handleBackFromBrowser(appState: AppState) {
        if isMultiSelectMode {
            exitMultiSelect(appState: appState)
            return
        }
        closeBrowser(appState: appState)
    }

    public func closeBrowser(appState: AppState) {
        cancelRunningRequests()
        showFolderPicker = false
        showSortPicker = false
        pendingAIRerunAfterProfileSwitch = false
        resetAIState()
        exitMultiSelect(appState: appState)
        isChromeHidden = false
        scrollDeltaAccumulator = 0
        appState.dismissKeyboard()

        withAnimation(PMAnimation.appleEaseOut(duration: 0.18)) {
            isBrowserOpen = false
        }
        appState.setDockHidden(false)
        Task {
            await appState.refreshLibraries()
        }
    }

    // MARK: - Search, Sort, Filter & Folders

    public func submitBrowserSearch(appState: AppState) {
        appState.dismissKeyboard()
        activeQuery = browserSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        loadPhotos(reset: true, appState: appState)
    }

    public func clearBrowserSearch(appState: AppState) {
        browserSearchText = ""
        if !activeQuery.isEmpty || isAIResultMode {
            activeQuery = ""
            loadPhotos(reset: true, appState: appState)
        }
    }

    public func selectSort(_ sort: SortMode, appState: AppState) {
        showSortPicker = false
        guard activeSort != sort else { return }
        activeSort = sort
        appState.toastCenter.show("已切换排序：\(sort.title)", style: .info)
        loadPhotos(reset: true, appState: appState)
    }

    public func toggleFilter(_ filter: FilterMode, appState: AppState) {
        let nextFilter: FilterMode = (activeFilter == filter && filter != .all) ? .all : filter
        guard activeFilter != nextFilter else { return }
        activeFilter = nextFilter
        loadPhotos(reset: true, appState: appState)
    }

    public func openFolderFilterPicker(appState: AppState) {
        guard appState.isConfigured else { return }
        if !cachedFolders.isEmpty {
            showFolderPicker = true
            return
        }
        guard !isLoadingFolders else { return }
        isLoadingFolders = true
        let libId = activeLibrary?.id
        let url = appState.serverURL
        let token = appState.apiToken
        let client = appState.container.apiClient

        Task {
            defer { isLoadingFolders = false }
            do {
                let fetched = try await client.fetchFolders(
                    serverUrl: url,
                    token: token,
                    scope: .all,
                    libraryId: libId
                )
                cachedFolders = fetched
                if fetched.isEmpty {
                    appState.toastCenter.show("当前图库暂无目录分类", style: .info)
                } else {
                    showFolderPicker = true
                }
            } catch is CancellationError {
                return
            } catch {
                appState.toastCenter.showError("获取目录失败：\(error.localizedDescription)")
            }
        }
    }

    public func applyFolderSelection(_ folders: Set<String>, appState: AppState) {
        selectedFolders = folders
        showFolderPicker = false
        loadPhotos(reset: true, appState: appState)
    }

    // MARK: - Regular Photo Pagination

    public func loadPhotos(reset: Bool, appState: AppState) {
        guard appState.isConfigured else { return }
        if isLoadingPhotos && !reset { return }
        if isAIResultMode && !reset { return }

        if reset {
            currentLoadTask?.cancel()
            currentAITask?.cancel()
            stopAIStopwatch()
            aiRequestSeq &+= 1
            isAIResultMode = false
            isAISearching = false
            isAIBannerVisible = false
            aiErrorMessage = nil
            aiExpandedQueries = []
            aiFallbackUsed = false
            photoErrorMessage = nil
            scrollDeltaAccumulator = 0
            if isChromeHidden {
                setChromeHidden(false, appState: appState)
            }
        }

        loadRequestSeq &+= 1
        let requestSeq = loadRequestSeq
        isLoadingPhotos = true

        let offset = reset ? 0 : photoItems.count
        let libId = activeLibrary?.id
        let querySnapshot = activeQuery
        let sortSnapshot = activeSort
        let filterSnapshot = activeFilter
        let foldersSnapshot = Array(selectedFolders).sorted()
        let url = appState.serverURL
        let token = appState.apiToken
        let client = appState.container.apiClient

        currentLoadTask = Task {
            do {
                // Inside single library or gallery browse, pass `.all` so private libraries display their items.
                let response = try await client.search(
                    serverUrl: url,
                    token: token,
                    query: querySnapshot,
                    scope: .all,
                    limit: Self.pageSize,
                    offset: offset,
                    mode: .query,
                    folders: foldersSnapshot,
                    libraryId: libId,
                    sort: sortSnapshot,
                    filter: filterSnapshot
                )
                guard !Task.isCancelled, requestSeq == loadRequestSeq else { return }

                isLoadingPhotos = false
                photoErrorMessage = nil
                lastLatencyMs = response.latencyMs

                if reset {
                    var seen = Set<String>()
                    var deduped: [PictureItem] = []
                    deduped.reserveCapacity(response.items.count)
                    for item in response.items where seen.insert(item.uniqueKey).inserted {
                        deduped.append(item)
                    }
                    photoItems = deduped
                    if !deduped.isEmpty {
                        scrollToTopToken &+= 1
                    }
                } else {
                    var existing = Set(photoItems.map(\.uniqueKey))
                    var appended = photoItems
                    for item in response.items where existing.insert(item.uniqueKey).inserted {
                        appended.append(item)
                    }
                    photoItems = appended
                }

                totalMatches = response.total
                hasMorePhotos = photoItems.count < response.total && !response.items.isEmpty
            } catch is CancellationError {
                return
            } catch {
                guard requestSeq == loadRequestSeq else { return }
                isLoadingPhotos = false
                photoErrorMessage = error.localizedDescription
                if reset && photoItems.isEmpty {
                    appState.toastCenter.showError("加载图片失败：\(error.localizedDescription)")
                }
            }
        }
    }

    public func loadNextPageIfNeeded(appState: AppState) {
        guard hasMorePhotos, !isLoadingPhotos, !isAIResultMode else { return }
        loadPhotos(reset: false, appState: appState)
    }

    // MARK: - AI Deep Search

    public func triggerAISearchFromBrowser(appState: AppState, router: AppRouter) {
        appState.dismissKeyboard()
        let cleanQuery = browserSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanQuery.isEmpty else {
            appState.toastCenter.showWarning("请输入抽象描述后再点「✨ AI」（长按可切方案）")
            return
        }
        runAIDeepSearch(query: cleanQuery, appState: appState, router: router)
    }

    public func openAIQuickSwitchFromBrowser(router: AppRouter) {
        pendingAIRerunAfterProfileSwitch = true
        router.present(.aiQuickSwitch)
    }

    public func runAIDeepSearch(query: String, appState: AppState, router: AppRouter) {
        guard appState.isConfigured else { return }
        let cleanQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanQuery.isEmpty else { return }

        currentLoadTask?.cancel()
        currentAITask?.cancel()
        stopAIStopwatch()

        let url = appState.serverURL
        let token = appState.apiToken
        let libId = activeLibrary?.id
        let foldersSnapshot = Array(selectedFolders).sorted()
        let prefsStore = appState.container.preferencesStore
        let client = appState.container.apiClient

        aiRequestSeq &+= 1
        let requestSeq = aiRequestSeq

        currentAITask = Task {
            let profile = await prefsStore.getActiveAIProfile()
            guard !Task.isCancelled, requestSeq == aiRequestSeq else { return }

            if profile.isCustomAPI &&
                (profile.apiUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                    profile.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                appState.toastCenter.showWarning("当前方案「\(profile.name)」未填 API 地址或密钥，请切换或前往设置填写")
                pendingAIRerunAfterProfileSwitch = true
                router.present(.aiQuickSwitch)
                return
            }

            activeQuery = cleanQuery
            browserSearchText = cleanQuery
            isAIResultMode = true
            isAISearching = true
            isLoadingPhotos = true
            hasMorePhotos = false
            photoErrorMessage = nil
            aiErrorMessage = nil
            aiFallbackUsed = false
            aiExpandedQueries = []
            aiBannerTitle = "✨ AI 正在思考 · \(profile.name)"
            isAIBannerVisible = true
            scrollDeltaAccumulator = 0
            if isChromeHidden {
                setChromeHidden(false, appState: appState)
            }
            startAIStopwatch(for: profile)

            do {
                let response = try await client.aiSearch(
                    serverUrl: url,
                    token: token,
                    query: cleanQuery,
                    profile: profile,
                    scope: .all,
                    folders: foldersSnapshot,
                    libraryId: libId,
                    limit: 24
                )
                guard !Task.isCancelled, requestSeq == aiRequestSeq else { return }

                stopAIStopwatch()
                isAISearching = false
                isLoadingPhotos = false

                var seen = Set<String>()
                var deduped: [PictureItem] = []
                for item in response.items where seen.insert(item.uniqueKey).inserted {
                    deduped.append(item)
                }
                photoItems = deduped
                totalMatches = response.total > 0 ? response.total : deduped.count
                lastLatencyMs = response.latencyMs
                hasMorePhotos = false

                let displayProfile = response.profileName.isEmpty ? profile.name : response.profileName
                let fallbackBadge = response.fallbackUsed ? " · 扩词回退" : ""
                let explanation = !response.explanation.isEmpty
                    ? response.explanation
                    : (!response.intentSummary.isEmpty ? response.intentSummary : "已完成 AI 深度语义筛选")

                aiFallbackUsed = response.fallbackUsed
                aiExpandedQueries = response.expandedQueries
                aiBannerTitle = "✨ AI 理解 · \(displayProfile)\(fallbackBadge)"
                aiBannerBody = explanation
                isAIBannerVisible = true

                if !deduped.isEmpty {
                    scrollToTopToken &+= 1
                }
            } catch is CancellationError {
                return
            } catch {
                guard requestSeq == aiRequestSeq else { return }
                stopAIStopwatch()
                isAISearching = false
                isLoadingPhotos = false
                let shortError = String(error.localizedDescription.prefix(80))
                aiErrorMessage = shortError
                aiBannerTitle = "❌ \(profile.name) 请求失败"
                aiBannerBody = "\(shortError)（点右侧「切换方案」可换用其他方案）"
                isAIBannerVisible = true
                appState.toastCenter.showError("AI 搜图失败：\(shortError)")
            }
        }
    }

    public func dismissAIBanner(appState: AppState) {
        currentAITask?.cancel()
        stopAIStopwatch()
        aiRequestSeq &+= 1
        isAISearching = false
        isAIBannerVisible = false
        aiErrorMessage = nil
        aiExpandedQueries = []
        aiFallbackUsed = false
        if isAIResultMode {
            isAIResultMode = false
            activeQuery = ""
            browserSearchText = ""
            loadPhotos(reset: true, appState: appState)
        }
    }

    private func startAIStopwatch(for profile: AISearchProfile) {
        stopAIStopwatch()
        let etaHint = profile.isCustomAPI ? "自定义 API 约 3~10 秒" : "免费通道约 15~35 秒"
        let startedAt = Date()
        aiElapsedSeconds = 0
        aiBannerBody = "正在理解抽象描述并精排图库 · 已思考 0s（\(etaHint)）"

        aiStopwatchTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, let self, self.isAISearching else { break }
                let elapsed = max(0, Int(Date().timeIntervalSince(startedAt)))
                self.aiElapsedSeconds = elapsed
                self.aiBannerBody = "正在理解抽象描述并精排图库 · 已思考 \(elapsed)s（\(etaHint)）"
            }
        }
    }

    private func stopAIStopwatch() {
        aiStopwatchTask?.cancel()
        aiStopwatchTask = nil
    }

    private func resetAIState() {
        stopAIStopwatch()
        isAIResultMode = false
        isAISearching = false
        isAIBannerVisible = false
        aiElapsedSeconds = 0
        aiBannerTitle = ""
        aiBannerBody = ""
        aiExpandedQueries = []
        aiFallbackUsed = false
        aiErrorMessage = nil
    }

    // MARK: - Immersive Chrome Scroll Coordination

    public func handleScrollDelta(
        dy: CGFloat,
        effectiveOffsetY: CGFloat,
        isAtTop: Bool,
        appState: AppState
    ) {
        guard isBrowserOpen else { return }

        if isMultiSelectMode {
            if isChromeHidden {
                setChromeHidden(false, appState: appState)
            }
            return
        }

        if isAtTop {
            scrollDeltaAccumulator = 0
            if isChromeHidden {
                setChromeHidden(false, appState: appState)
            }
            return
        }

        if dy > 0 {
            if scrollDeltaAccumulator < 0 { scrollDeltaAccumulator = 0 }
            scrollDeltaAccumulator += dy
            if !isChromeHidden && scrollDeltaAccumulator > 24 && effectiveOffsetY > 24 {
                setChromeHidden(true, appState: appState)
            }
        } else if dy < 0 {
            if scrollDeltaAccumulator > 0 { scrollDeltaAccumulator = 0 }
            scrollDeltaAccumulator += dy
            if isChromeHidden && scrollDeltaAccumulator < -20 {
                setChromeHidden(false, appState: appState)
            }
        }
    }

    public func handleScrollIdle(isAtTop: Bool, appState: AppState) {
        scrollDeltaAccumulator = 0
        if isAtTop && isChromeHidden {
            setChromeHidden(false, appState: appState)
        }
    }

    public func setChromeHidden(_ hidden: Bool, appState: AppState) {
        let targetHidden = hidden && isBrowserOpen && !isMultiSelectMode
        scrollDeltaAccumulator = 0
        if targetHidden {
            appState.dismissKeyboard()
        }
        if isChromeHidden != targetHidden {
            withAnimation(targetHidden ? PMAnimation.dockHide : PMAnimation.dockShow) {
                isChromeHidden = targetHidden
            }
        }
        syncDockState(appState: appState)
    }

    public func syncDockState(appState: AppState) {
        if appState.activeTab == .gallery {
            appState.setDockHidden(shouldHideDock)
        }
    }

    // MARK: - Multi-Select & Batch Actions

    public func enterMultiSelect(selecting initialItem: PictureItem? = nil, appState: AppState) {
        isMultiSelectMode = true
        if let initialItem {
            if selectedItemsByKey[initialItem.uniqueKey] == nil {
                selectedItemsByKey[initialItem.uniqueKey] = initialItem
                selectedOrder.append(initialItem.uniqueKey)
            }
        }
        setChromeHidden(false, appState: appState)
        syncDockState(appState: appState)
    }

    public func exitMultiSelect(appState: AppState) {
        isMultiSelectMode = false
        launchedBatchActionFromMultiSelect = false
        selectedOrder.removeAll()
        selectedItemsByKey.removeAll()
        syncDockState(appState: appState)
    }

    public func handleBatchActionCompleted(appState: AppState) {
        guard isMultiSelectMode else {
            launchedBatchActionFromMultiSelect = false
            return
        }
        exitMultiSelect(appState: appState)
    }

    public func clearPendingBatchActionFlagIfDismissed() {
        launchedBatchActionFromMultiSelect = false
    }

    public func toggleSelection(for item: PictureItem) {
        let key = item.uniqueKey
        if selectedItemsByKey[key] != nil {
            selectedItemsByKey.removeValue(forKey: key)
            selectedOrder.removeAll { $0 == key }
        } else {
            selectedItemsByKey[key] = item
            selectedOrder.append(key)
        }
        PMHaptics.selection()
    }

    public func toggleSelectAllLoaded() {
        PMHaptics.selection()
        if isAllLoadedSelected {
            selectedOrder.removeAll()
            selectedItemsByKey.removeAll()
        } else {
            var order: [String] = []
            var dict: [String: PictureItem] = [:]
            order.reserveCapacity(photoItems.count)
            dict.reserveCapacity(photoItems.count)
            for item in photoItems {
                let key = item.uniqueKey
                if dict[key] == nil {
                    dict[key] = item
                    order.append(key)
                }
            }
            selectedOrder = order
            selectedItemsByKey = dict
        }
    }

    public func performBatchDownload(appState: AppState, router: AppRouter) {
        let items = selectedItemsOrdered
        guard !items.isEmpty else {
            appState.toastCenter.showWarning("请先勾选至少 1 张图片或视频")
            return
        }
        launchedBatchActionFromMultiSelect = true
        router.present(.downloadAlbum(items: items))
    }

    public func performBatchImageHostShare(appState: AppState, router: AppRouter) {
        let items = selectedItemsOrdered
        guard !items.isEmpty else {
            appState.toastCenter.showWarning("请先勾选至少 1 张图片")
            return
        }
        guard items.count <= Self.maxBatchImageHostCount else {
            appState.toastCenter.showWarning("批量出外链最多支持 \(Self.maxBatchImageHostCount) 张，当前已选 \(items.count) 张")
            return
        }
        launchedBatchActionFromMultiSelect = true
        router.present(.imageHostShare(items: items))
    }

    public func performBatchWeChatSend(appState: AppState, router: AppRouter) {
        let items = selectedItemsOrdered
        guard !items.isEmpty else {
            appState.toastCenter.showWarning("请先勾选至少 1 张图片或视频")
            return
        }
        guard items.count <= Self.maxBatchWeChatCount else {
            appState.toastCenter.showWarning("批量发微信最多支持 \(Self.maxBatchWeChatCount) 张，当前已选 \(items.count) 张")
            return
        }
        launchedBatchActionFromMultiSelect = true
        router.present(.wechatSend(items: items))
    }

    public func performBatchTag(appState: AppState, router: AppRouter) {
        if appState.isStaff {
            appState.toastCenter.showWarning("当前为客服只读模式，无法批量打标")
            return
        }
        let items = selectedItemsOrdered
        guard !items.isEmpty else {
            appState.toastCenter.showWarning("请先勾选至少 1 张图片")
            return
        }
        launchedBatchActionFromMultiSelect = true
        router.present(.batchTag(items: items))
    }

    public func performBatchTransfer(action: TransferAction, appState: AppState, router: AppRouter) {
        if appState.isStaff {
            appState.toastCenter.showWarning("当前为客服只读模式，无法复制或移动图片")
            return
        }
        let items = selectedItemsOrdered
        guard !items.isEmpty else {
            appState.toastCenter.showWarning("请先勾选至少 1 张图片")
            return
        }
        launchedBatchActionFromMultiSelect = true
        router.present(.transfer(items: items, action: action))
    }

    public func performBatchDelete(appState: AppState) {
        guard !isBatchDeleting else { return }
        if appState.isStaff {
            appState.toastCenter.showWarning("当前为客服只读模式，无法删除图片")
            return
        }
        let targets = selectedDeletableItems
        guard !targets.isEmpty else {
            appState.toastCenter.showWarning("所选项目均为只读，无法删除")
            return
        }

        // Strictly serialize `item_id` via `ItemRefByItemId` for `POST /api/items/delete`.
        let refs = targets.map { ItemRefByItemId(item: $0) }
        let deletedKeys = targets.map(\.uniqueKey)
        let url = appState.serverURL
        let token = appState.apiToken
        let client = appState.container.apiClient

        isBatchDeleting = true
        appState.toastCenter.show("正在移入回收站...", style: .info)

        Task {
            defer { isBatchDeleting = false }
            do {
                let result = try await client.deleteItemsBatch(
                    serverUrl: url,
                    token: token,
                    items: refs
                )
                if result.deleted > 0 {
                    let removeSet = Set(deletedKeys)
                    lastAppliedDeletedKeys.formUnion(removeSet)
                    skipNextReloadFromDeletion = true
                    photoItems.removeAll { removeSet.contains($0.uniqueKey) }
                    totalMatches = max(photoItems.count, totalMatches - result.deleted)
                    cachedFolders = []
                    exitMultiSelect(appState: appState)
                    appState.toastCenter.showSuccess("✅ 已移入回收站（\(result.deleted) 项 · 保留\(result.retentionDays)天）")
                    appState.notifyItemsDeleted(uniqueKeys: deletedKeys)
                    await appState.refreshLibraries()
                } else {
                    let msg = result.error.isEmpty ? "删除失败" : result.error
                    appState.toastCenter.showError("删除失败：\(msg)")
                }
            } catch {
                appState.toastCenter.showError("删除失败：\(error.localizedDescription)")
            }
        }
    }

    // MARK: - AppState Reactive Token Handlers

    public func handleResetChromeToken(appState: AppState) {
        isChromeHidden = false
        scrollDeltaAccumulator = 0
        if appState.activeTab == .gallery {
            syncDockState(appState: appState)
        }
    }

    public func handleViewerMutatedItem(_ mutated: PictureItem?) {
        guard let mutated else { return }
        let key = mutated.uniqueKey
        if let index = photoItems.firstIndex(where: { $0.uniqueKey == key }) {
            photoItems[index] = mutated
        }
        if selectedItemsByKey[key] != nil {
            selectedItemsByKey[key] = mutated
        }
    }

    public func handleDeletedItemKeys(_ allDeletedKeys: Set<String>, appState: AppState? = nil) {
        lastAppliedDeletedKeys.formIntersection(allDeletedKeys)
        if allDeletedKeys.isEmpty {
            lastAppliedDeletedKeys.removeAll()
            return
        }
        let newlyDeleted = allDeletedKeys.subtracting(lastAppliedDeletedKeys)
        guard !newlyDeleted.isEmpty else { return }
        lastAppliedDeletedKeys.formUnion(newlyDeleted)
        skipNextReloadFromDeletion = true

        let beforeCount = photoItems.count
        photoItems.removeAll { newlyDeleted.contains($0.uniqueKey) }
        let removedCount = beforeCount - photoItems.count
        if removedCount > 0 {
            totalMatches = max(photoItems.count, totalMatches - removedCount)
            cachedFolders = []
        }

        let hadSelectedItems = !selectedOrder.isEmpty
        for key in newlyDeleted {
            selectedItemsByKey.removeValue(forKey: key)
        }
        selectedOrder.removeAll { newlyDeleted.contains($0) }

        if isMultiSelectMode && hadSelectedItems && selectedOrder.isEmpty, let appState {
            exitMultiSelect(appState: appState)
        }
    }

    public func handleLibraryMutated(appState: AppState) {
        syncActiveLibraryFromList(appState.libraries, appState: appState)
    }

    public func handleGalleryReloadToken(appState: AppState) {
        guard appState.isConfigured else {
            photoItems = []
            totalMatches = 0
            return
        }
        if isMultiSelectMode && launchedBatchActionFromMultiSelect {
            exitMultiSelect(appState: appState)
        }
        if skipNextReloadFromDeletion {
            skipNextReloadFromDeletion = false
            Task {
                await appState.refreshLibraries()
            }
            return
        }
        if isBrowserOpen && !isAIResultMode && !isAISearching {
            cachedFolders = []
            loadPhotos(reset: true, appState: appState)
        }
        Task {
            await appState.refreshLibraries()
        }
    }

    public func handleAIProfileChanged(appState: AppState, router: AppRouter) {
        guard pendingAIRerunAfterProfileSwitch else { return }
        pendingAIRerunAfterProfileSwitch = false
        guard isBrowserOpen else { return }
        let query = browserSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        runAIDeepSearch(query: query, appState: appState, router: router)
    }

    public func cancelRunningRequests() {
        currentLoadTask?.cancel()
        currentLoadTask = nil
        currentAITask?.cancel()
        currentAITask = nil
        stopAIStopwatch()
    }

    private func syncActiveLibraryFromList(_ libraries: [LibraryInfo], appState: AppState) {
        guard let current = activeLibrary else { return }
        if let updated = libraries.first(where: { $0.id == current.id }) {
            activeLibrary = updated
        } else if isBrowserOpen && !isGlobalSearchMode {
            closeBrowser(appState: appState)
        }
    }
}
