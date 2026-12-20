import Foundation
import PictureManagerCore
import SwiftUI

/// Lightweight in-memory session cache so reopening the workbench within the same session
/// preserves the active query and respects both D2-A timeout auto-clear and the 5-minute private auto-reset.
@MainActor
private final class QuickSearchSessionCache {
    static let shared = QuickSearchSessionCache()

    var accountSignature: String = ""
    var lastQuery: String = ""
    var lastScope: SearchScope = .sample
    var privateActivatedAt: Date?
    var lastAutoClearToken: UInt64 = 0
    var lastClosedAt: Date?

    func resetForAccount(signature: String, autoClearToken: UInt64) {
        accountSignature = signature
        lastQuery = ""
        lastScope = .sample
        privateActivatedAt = nil
        lastAutoClearToken = autoClearToken
        lastClosedAt = nil
    }
}

/// `@MainActor` ViewModel powering `QuickSearchWorkbenchView` (D1-A workbench + D2-A timeout clear).
@MainActor
public final class QuickSearchViewModel: ObservableObject {
    public static let debounceNanoseconds: UInt64 = 220_000_000
    public static let pageSize: Int = 60
    public static let maxMultiSelectCount: Int = WeChatShareBridge.maxBatchCount
    public static let privateAutoResetSeconds: TimeInterval = 5 * 60

    // MARK: - Published State

    @Published public var query: String = ""
    @Published public private(set) var items: [PictureItem] = []
    @Published public private(set) var totalMatches: Int = 0
    @Published public private(set) var latencyMs: Int = 0
    @Published public private(set) var parsedNotes: [String] = []
    @Published public private(set) var residuals: [String] = []
    @Published public private(set) var activeFolders: [String] = []
    @Published public private(set) var selectedFolders: [String] = []
    @Published public private(set) var scope: SearchScope = .sample
    @Published public private(set) var isPrivateAutoResetActive: Bool = false

    @Published public private(set) var isLoading: Bool = false
    @Published public private(set) var isLoadingMore: Bool = false
    @Published public private(set) var hasLoadedOnce: Bool = false
    @Published public private(set) var errorMessage: String?

    @Published public var isMultiSelectMode: Bool = false
    @Published public private(set) var selectedKeysOrder: [String] = []
    @Published public private(set) var selectedItemMap: [String: PictureItem] = [:]

    @Published public private(set) var isQuickSavingToAlbum: Bool = false
    @Published public private(set) var quickSaveProgressText: String = ""
    @Published public private(set) var isBatchDeleting: Bool = false

    // MARK: - Private Coordination

    private weak var container: AppContainer?
    private weak var appState: AppState?
    private weak var toastCenter: PMToastCenter?

    private var isAttached = false
    private var lastProgrammaticQuery: String?
    private var searchGeneration: UInt64 = 0
    private var debounceTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private var privateResetTask: Task<Void, Never>?

    public init() {}

    deinit {
        debounceTask?.cancel()
        searchTask?.cancel()
        privateResetTask?.cancel()
    }

    // MARK: - Derived Read-Only Properties

    public var selectedItems: [PictureItem] {
        selectedKeysOrder.compactMap { selectedItemMap[$0] }
    }

    public var selectedCount: Int {
        selectedKeysOrder.count
    }

    public var hasSelection: Bool {
        !selectedKeysOrder.isEmpty
    }

    public var totalSelectedBytes: Int64 {
        selectedItems.reduce(0) { $0 + max(0, $1.sizeBytes) }
    }

    public var hasPrivateSelection: Bool {
        selectedItems.contains(where: \.isPrivate)
    }

    public var deletableSelectedItems: [PictureItem] {
        guard appState?.canPerformWriteOperations == true else { return [] }
        return selectedItems.filter { $0.canDelete && !$0.libraryId.isEmpty && !$0.id.isEmpty }
    }

    public var canBatchDeleteSelection: Bool {
        !deletableSelectedItems.isEmpty
    }

    public var canLoadMore: Bool {
        !isLoading && !isLoadingMore && items.count < totalMatches
    }

    public var scopeDisplayTitle: String {
        switch scope {
        case .sample:
            return "仅样品"
        case .all:
            return "全部"
        case .privateOnly:
            return "仅私密"
        }
    }

    public var folderButtonTitle: String {
        guard !selectedFolders.isEmpty else {
            return "📁 全部目录 ▾"
        }
        if selectedFolders.count == 1, let first = selectedFolders.first {
            let shortName = first.count > 6 ? "\(first.prefix(5))…" : first
            return "📁 \(shortName) ▾"
        }
        return "📁 \(selectedFolders.count) 目录 ▾"
    }

    public var effectiveRestrictedFolders: [String] {
        selectedFolders.isEmpty ? activeFolders : selectedFolders
    }

    public func selectionNumber(for item: PictureItem) -> Int? {
        guard let index = selectedKeysOrder.firstIndex(of: item.uniqueKey) else {
            return nil
        }
        return index + 1
    }

    public func isChipActive(_ chip: String) -> Bool {
        QuickChips.containsChip(chip, in: query)
    }

    // MARK: - Lifecycle & Environment Binding

    public func attachIfNeeded(
        container: AppContainer,
        appState: AppState,
        toastCenter: PMToastCenter
    ) async {
        self.container = container
        self.appState = appState
        self.toastCenter = toastCenter

        guard !isAttached else { return }
        isAttached = true

        let cache = QuickSearchSessionCache.shared
        let signature = "\(appState.serverURL)|\(appState.currentProfile?.userId ?? "")"
        let freshPrefs = await container.preferencesStore.loadSnapshot()

        var clearedByCollapseTimeout = false
        if !appState.isConfigured || cache.accountSignature != signature {
            cache.resetForAccount(signature: signature, autoClearToken: appState.quickSearchAutoClearToken)
        } else {
            if cache.lastAutoClearToken != appState.quickSearchAutoClearToken {
                cache.lastQuery = ""
                cache.lastAutoClearToken = appState.quickSearchAutoClearToken
            }
            if let closedAt = cache.lastClosedAt {
                cache.lastClosedAt = nil
                if freshPrefs.autoClearSearchEnabled
                    && freshPrefs.autoClearOnTimeout
                    && freshPrefs.autoClearSearchSeconds > 0
                    && !cache.lastQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && Date().timeIntervalSince(closedAt) >= TimeInterval(freshPrefs.autoClearSearchSeconds) {
                    cache.lastQuery = ""
                    clearedByCollapseTimeout = true
                }
            }
        }

        // Restore query without firing a spurious debounce before initial fetch.
        setQueryProgrammatically(cache.lastQuery)
        if clearedByCollapseTimeout {
            toastCenter.show("🧹 离开超时，已自动清空搜索框", style: .info)
        }

        // Restore scope while enforcing canAccessPrivate and 5-minute auto-reset expiry.
        if !appState.canAccessPrivate {
            scope = .sample
            cache.lastScope = .sample
            cache.privateActivatedAt = nil
            isPrivateAutoResetActive = false
        } else if cache.lastScope != .sample {
            if let activatedAt = cache.privateActivatedAt {
                let elapsed = Date().timeIntervalSince(activatedAt)
                if elapsed >= Self.privateAutoResetSeconds {
                    scope = .sample
                    cache.lastScope = .sample
                    cache.privateActivatedAt = nil
                    isPrivateAutoResetActive = false
                } else {
                    scope = cache.lastScope
                    schedulePrivateAutoReset(afterSeconds: max(1, Self.privateAutoResetSeconds - elapsed))
                }
            } else {
                scope = cache.lastScope
                cache.privateActivatedAt = Date()
                schedulePrivateAutoReset(afterSeconds: Self.privateAutoResetSeconds)
            }
        } else {
            scope = .sample
            isPrivateAutoResetActive = false
        }

        let persistedFolders = await container.preferencesStore.getSelectedFolders()
        selectedFolders = persistedFolders

        if appState.isConfigured {
            if appState.folders.isEmpty {
                Task {
                    await appState.refreshFolders(scope: self.scope)
                }
            }
            executeSearch(reset: true)
        }
    }

    public func handleReappearIfNeeded() {
        guard isAttached, let appState else { return }
        let cache = QuickSearchSessionCache.shared
        guard let closedAt = cache.lastClosedAt else { return }
        cache.lastClosedAt = nil

        let prefs = appState.preferences
        let elapsed = Date().timeIntervalSince(closedAt)
        if prefs.autoClearSearchEnabled
            && prefs.autoClearOnTimeout
            && prefs.autoClearSearchSeconds > 0
            && elapsed >= TimeInterval(prefs.autoClearSearchSeconds) {
            let hadQuery = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            cache.lastQuery = ""
            if hadQuery {
                setQueryProgrammatically("")
                triggerSearchImmediately()
                toastCenter?.show("🧹 离开超时，已自动清空搜索框", style: .info)
            }
        }
    }

    public func teardown() {
        QuickSearchSessionCache.shared.lastClosedAt = Date()
        debounceTask?.cancel()
        debounceTask = nil
        searchTask?.cancel()
        searchTask = nil
        privateResetTask?.cancel()
        privateResetTask = nil
        container?.speechSearchController.cancelListening()
    }

    // MARK: - Query Input & 220ms Debounce

    public func handleQueryEdited(_ newValue: String) {
        QuickSearchSessionCache.shared.lastQuery = newValue
        if lastProgrammaticQuery == newValue {
            lastProgrammaticQuery = nil
            return
        }
        lastProgrammaticQuery = nil
        scheduleDebouncedSearch()
    }

    public func scheduleDebouncedSearch() {
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.debounceNanoseconds)
            guard !Task.isCancelled, let self else { return }
            self.executeSearch(reset: true)
        }
    }

    public func triggerSearchImmediately() {
        debounceTask?.cancel()
        debounceTask = nil
        executeSearch(reset: true)
    }

    public func clearQuery(runSearch: Bool = true) {
        debounceTask?.cancel()
        debounceTask = nil
        QuickSearchSessionCache.shared.lastQuery = ""
        setQueryProgrammatically("")
        if runSearch {
            executeSearch(reset: true)
        }
    }

    public func toggleQuickChip(_ chip: String) {
        let updated = QuickChips.toggleChip(chip, in: query)
        QuickSearchSessionCache.shared.lastQuery = updated
        setQueryProgrammatically(updated)
        triggerSearchImmediately()
    }

    // MARK: - Voice Input Callbacks

    public func prepareForVoiceInput() {
        debounceTask?.cancel()
        debounceTask = nil
        QuickSearchSessionCache.shared.lastQuery = ""
        setQueryProgrammatically("")
    }

    public func applyVoicePartial(_ transcript: String) {
        let cleaned = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        QuickSearchSessionCache.shared.lastQuery = cleaned
        setQueryProgrammatically(cleaned)
    }

    public func applyVoiceFinal(_ transcript: String) {
        let cleaned = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        QuickSearchSessionCache.shared.lastQuery = cleaned
        setQueryProgrammatically(cleaned)
        triggerSearchImmediately()
    }

    // MARK: - Folder Filter & Private Scope (5-Minute Auto-Reset)

    public func applySelectedFolders(_ folders: [String]) {
        var seen = Set<String>()
        var cleaned: [String] = []
        for raw in folders {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, seen.insert(trimmed).inserted {
                cleaned.append(trimmed)
            }
        }
        selectedFolders = cleaned
        if let prefs = container?.preferencesStore {
            Task {
                await prefs.setSelectedFolders(cleaned)
            }
        }
        triggerSearchImmediately()
    }

    public func cyclePrivateScope() {
        guard appState?.canAccessPrivate == true else {
            enforcePrivateCapability(false)
            return
        }
        let next = scope.nextCycle()
        applyScope(next, notifyUser: true)
    }

    public func enforcePrivateCapability(_ allowed: Bool) {
        guard !allowed else { return }
        if scope != .sample {
            applyScope(.sample, notifyUser: false)
        } else {
            cancelPrivateAutoResetTimer()
        }
    }

    private func applyScope(_ newScope: SearchScope, notifyUser: Bool) {
        scope = newScope
        let cache = QuickSearchSessionCache.shared
        cache.lastScope = newScope

        if newScope == .sample {
            cache.privateActivatedAt = nil
            cancelPrivateAutoResetTimer()
            if notifyUser {
                toastCenter?.show("已切回「仅样品」模式", style: .info)
            }
        } else {
            cache.privateActivatedAt = Date()
            schedulePrivateAutoReset(afterSeconds: Self.privateAutoResetSeconds)
            if notifyUser {
                toastCenter?.showWarning("已切换为「\(scopeDisplayTitle)」· 5 分钟后自动复位为仅样品防误发")
            }
        }

        if let appState {
            Task {
                await appState.refreshFolders(scope: newScope)
            }
        }
        triggerSearchImmediately()
    }

    private func schedulePrivateAutoReset(afterSeconds seconds: TimeInterval) {
        privateResetTask?.cancel()
        isPrivateAutoResetActive = true
        let clampedSeconds = max(1, seconds)
        let nanos = UInt64(clampedSeconds * 1_000_000_000)

        privateResetTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled, let self else { return }
            self.performPrivateAutoReset()
        }
    }

    private func cancelPrivateAutoResetTimer() {
        privateResetTask?.cancel()
        privateResetTask = nil
        isPrivateAutoResetActive = false
    }

    private func performPrivateAutoReset() {
        guard scope != .sample else {
            cancelPrivateAutoResetTimer()
            return
        }
        scope = .sample
        let cache = QuickSearchSessionCache.shared
        cache.lastScope = .sample
        cache.privateActivatedAt = nil
        cancelPrivateAutoResetTimer()

        // Strip any selected private photos automatically when resetting to sample-only safety mode.
        let privateKeys = selectedKeysOrder.filter { key in
            selectedItemMap[key]?.isPrivate == true
        }
        if !privateKeys.isEmpty {
            let privateSet = Set(privateKeys)
            selectedKeysOrder.removeAll { privateSet.contains($0) }
            for key in privateKeys {
                selectedItemMap.removeValue(forKey: key)
            }
        }

        PMHaptics.warning()
        toastCenter?.showWarning("🔒 超过 5 分钟已自动复位为「仅样品」模式，防止误发私密照片")
        if let appState {
            Task {
                await appState.refreshFolders(scope: .sample)
            }
        }
        triggerSearchImmediately()
    }

    // MARK: - Multi-Select (1-9 Items) & Channel A Save

    public func toggleMultiSelectMode() {
        if isMultiSelectMode {
            clearSelection()
        } else {
            isMultiSelectMode = true
        }
    }

    public func toggleSelection(for item: PictureItem) {
        let key = item.uniqueKey
        if selectedItemMap[key] != nil {
            selectedItemMap.removeValue(forKey: key)
            selectedKeysOrder.removeAll { $0 == key }
            PMHaptics.light()
            return
        }
        if selectedKeysOrder.count >= Self.maxMultiSelectCount {
            PMHaptics.warning()
            toastCenter?.showWarning("一次最多同时选择 \(Self.maxMultiSelectCount) 张素材")
            return
        }
        selectedItemMap[key] = item
        selectedKeysOrder.append(key)
        isMultiSelectMode = true
        PMHaptics.selection()
    }

    public func enterMultiSelectAndSelect(_ item: PictureItem) {
        isMultiSelectMode = true
        if selectedItemMap[item.uniqueKey] == nil {
            toggleSelection(for: item)
        }
    }

    public func clearSelection() {
        selectedKeysOrder.removeAll()
        selectedItemMap.removeAll()
        isMultiSelectMode = false
    }

    public func performQuickSaveToAlbum() async {
        guard !isQuickSavingToAlbum,
              let container,
              let appState else {
            return
        }
        let batch = selectedItems
        guard !batch.isEmpty else { return }

        isQuickSavingToAlbum = true
        quickSaveProgressText = "准备原图 1/\(batch.count)..."
        defer {
            isQuickSavingToAlbum = false
            quickSaveProgressText = ""
        }

        let result = await container.weChatShareBridge.send(
            items: batch,
            via: .saveAlbumOriginal
        ) { [weak self] current, total in
            self?.quickSaveProgressText = "正在存入相册 \(current)/\(total)..."
        }

        await appState.refreshLocalCounters(checkServerHealth: false)

        if result.ok {
            PMHaptics.success()
            toastCenter?.showSuccess(result.message)
            clearSelection()
        } else {
            PMHaptics.error()
            toastCenter?.showError(result.error.isEmpty ? "存相册失败，请稍后重试" : result.error)
        }
    }

    public func performBatchDelete() async {
        guard !isBatchDeleting,
              let container,
              let appState else {
            return
        }
        if appState.isStaff {
            toastCenter?.showWarning("当前为客服只读模式，无法删除图片")
            return
        }
        guard appState.canPerformWriteOperations else {
            toastCenter?.showWarning("当前账号无删除权限")
            return
        }
        let targets = deletableSelectedItems
        guard !targets.isEmpty else {
            toastCenter?.showWarning("所选项目均为只读，无法删除")
            return
        }

        // Strictly serialize `item_id` via `ItemRefByItemId` for `POST /api/items/delete`.
        let refs = targets.map { ItemRefByItemId(libraryId: $0.libraryId, itemId: $0.id) }
        let deletedKeys = targets.map(\.uniqueKey)

        isBatchDeleting = true
        defer { isBatchDeleting = false }

        let credentials = await container.currentCredentials()
        guard !credentials.serverUrl.isEmpty, !credentials.token.isEmpty else {
            toastCenter?.showError("未配置服务器连接，无法删除")
            return
        }

        do {
            let result = try await container.apiClient.deleteItemsBatch(
                serverUrl: credentials.serverUrl,
                token: credentials.token,
                items: refs
            )
            guard result.ok || result.deleted > 0 else {
                let msg = result.error.isEmpty ? "删除失败" : result.error
                PMHaptics.error()
                toastCenter?.showError("删除失败：\(msg)")
                return
            }

            applyDeletedKeys(Set(deletedKeys))
            clearSelection()
            appState.notifyItemsDeleted(uniqueKeys: deletedKeys)
            Task {
                await appState.refreshLibraries()
            }
            PMHaptics.success()
            toastCenter?.showSuccess("🗑️ 已移入 \(result.retentionDays) 天回收站（\(result.deleted) 项）")
        } catch {
            PMHaptics.error()
            toastCenter?.showError("删除失败：\(error.localizedDescription)")
        }
    }

    // MARK: - Reactive Cross-Feature Event Synchronization

    public func handleAutoClearTokenChanged(_ newToken: UInt64) {
        let cache = QuickSearchSessionCache.shared
        guard cache.lastAutoClearToken != newToken else { return }
        cache.lastAutoClearToken = newToken
        container?.speechSearchController.cancelListening()

        let hadQuery = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        cache.lastQuery = ""
        if hadQuery {
            setQueryProgrammatically("")
            triggerSearchImmediately()
            toastCenter?.show("🧹 离开超时，已自动清空搜索框", style: .info)
        }
    }

    public func handleConfigurationChanged(isConfigured: Bool) {
        if isConfigured {
            if let appState {
                Task {
                    await appState.refreshFolders(scope: self.scope)
                }
            }
            triggerSearchImmediately()
        } else {
            items = []
            totalMatches = 0
            latencyMs = 0
            parsedNotes = []
            residuals = []
            activeFolders = []
            errorMessage = nil
            clearSelection()
        }
    }

    public func applyMutatedItem(_ updated: PictureItem) {
        let key = updated.uniqueKey
        if let idx = items.firstIndex(where: { $0.uniqueKey == key }) {
            items[idx] = updated
        }
        if selectedItemMap[key] != nil {
            selectedItemMap[key] = updated
        }
    }

    public func applyDeletedKeys(_ deletedKeys: Set<String>) {
        guard !deletedKeys.isEmpty else { return }
        let beforeCount = items.count
        items.removeAll { deletedKeys.contains($0.uniqueKey) }
        let removed = beforeCount - items.count
        if removed > 0 {
            totalMatches = max(items.count, totalMatches - removed)
        }

        selectedKeysOrder.removeAll { deletedKeys.contains($0) }
        for key in deletedKeys {
            selectedItemMap.removeValue(forKey: key)
        }
    }

    // MARK: - Network Search, Pull-to-Refresh & Infinite Pagination

    public func refreshResults() async {
        guard let container, let appState, appState.isConfigured else { return }

        debounceTask?.cancel()
        debounceTask = nil
        searchTask?.cancel()
        searchTask = nil
        searchGeneration &+= 1
        let generation = searchGeneration

        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let currentScope = appState.canAccessPrivate ? scope : .sample
        let currentFolders = selectedFolders
        let deletedSnapshot = appState.deletedItemKeys

        let credentials = await container.currentCredentials()
        guard !credentials.serverUrl.isEmpty, !credentials.token.isEmpty else { return }

        do {
            async let searchCall = container.apiClient.search(
                serverUrl: credentials.serverUrl,
                token: credentials.token,
                query: trimmedQuery,
                scope: currentScope,
                limit: Self.pageSize,
                offset: 0,
                mode: .query,
                folders: currentFolders,
                libraryId: nil,
                sort: .latest,
                filter: .all
            )
            async let foldersCall: Void = appState.refreshFolders(scope: currentScope)
            let (response, _) = try await (searchCall, foldersCall)

            guard !Task.isCancelled, searchGeneration == generation else { return }
            let latestDeleted = appState.deletedItemKeys.isEmpty ? deletedSnapshot : appState.deletedItemKeys
            applySearchResponse(response, reset: true, deletedKeys: latestDeleted)
        } catch is CancellationError {
            return
        } catch {
            guard searchGeneration == generation else { return }
            toastCenter?.showError("刷新失败：\(error.localizedDescription)")
        }
    }

    public func loadMoreIfNeeded(currentIndex: Int) {
        guard canLoadMore else { return }
        let thresholdIndex = max(0, items.count - 12)
        guard currentIndex >= thresholdIndex else { return }
        executeSearch(reset: false)
    }

    public func executeSearch(reset: Bool) {
        guard let container, let appState else { return }
        guard appState.isConfigured else {
            items = []
            totalMatches = 0
            latencyMs = 0
            parsedNotes = []
            residuals = []
            activeFolders = []
            isLoading = false
            isLoadingMore = false
            errorMessage = nil
            return
        }

        if reset {
            searchTask?.cancel()
            searchGeneration &+= 1
            isLoading = true
            isLoadingMore = false
            errorMessage = nil
        } else {
            guard !isLoading, !isLoadingMore, items.count < totalMatches else { return }
            isLoadingMore = true
        }

        let generation = searchGeneration
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let currentScope = appState.canAccessPrivate ? scope : .sample
        let currentFolders = selectedFolders
        let requestOffset = reset ? 0 : items.count
        let deletedSnapshot = appState.deletedItemKeys

        searchTask = Task { [weak self] in
            let credentials = await container.currentCredentials()
            guard !credentials.serverUrl.isEmpty, !credentials.token.isEmpty else {
                await MainActor.run {
                    guard let self, self.searchGeneration == generation else { return }
                    self.isLoading = false
                    self.isLoadingMore = false
                }
                return
            }

            do {
                let response = try await container.apiClient.search(
                    serverUrl: credentials.serverUrl,
                    token: credentials.token,
                    query: trimmedQuery,
                    scope: currentScope,
                    limit: Self.pageSize,
                    offset: requestOffset,
                    mode: .query,
                    folders: currentFolders,
                    libraryId: nil,
                    sort: .latest,
                    filter: .all
                )

                guard !Task.isCancelled else { return }

                await MainActor.run {
                    guard let self, self.searchGeneration == generation else { return }
                    let latestDeleted = self.appState?.deletedItemKeys ?? deletedSnapshot
                    self.applySearchResponse(
                        response,
                        reset: reset,
                        deletedKeys: latestDeleted
                    )
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, self.searchGeneration == generation else { return }
                    self.isLoading = false
                    self.isLoadingMore = false
                    self.hasLoadedOnce = true
                    if reset {
                        self.errorMessage = error.localizedDescription
                    } else {
                        self.toastCenter?.showError("加载更多失败：\(error.localizedDescription)")
                    }
                }
            }
        }
    }

    // MARK: - Private Helpers

    private func setQueryProgrammatically(_ value: String) {
        lastProgrammaticQuery = value
        if query != value {
            query = value
        }
    }

    private func applySearchResponse(
        _ response: SearchResponse,
        reset: Bool,
        deletedKeys: Set<String>
    ) {
        isLoading = false
        isLoadingMore = false
        hasLoadedOnce = true
        errorMessage = nil

        if reset {
            var seen = Set<String>()
            var deduped: [PictureItem] = []
            deduped.reserveCapacity(response.items.count)
            for item in response.items {
                let key = item.uniqueKey
                if !deletedKeys.contains(key), seen.insert(key).inserted {
                    deduped.append(item)
                }
            }
            items = deduped
            totalMatches = response.total
            latencyMs = response.latencyMs
            parsedNotes = response.parsedNotes
            residuals = response.residuals
            activeFolders = response.activeFolders
        } else {
            var seen = Set(items.map(\.uniqueKey))
            var appended: [PictureItem] = []
            for item in response.items {
                let key = item.uniqueKey
                if !deletedKeys.contains(key), seen.insert(key).inserted {
                    appended.append(item)
                }
            }
            items.append(contentsOf: appended)
            totalMatches = max(items.count, response.total)
        }
    }
}
