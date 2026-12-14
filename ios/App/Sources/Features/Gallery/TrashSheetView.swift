import PictureManagerCore
import SwiftUI

/// 30-Day Recycle Bin modal sheet (`SheetRoute.trash`).
/// Lists deleted media with thumbnails, original library, size, and remaining retention days;
/// supports single/batch restore, single/empty permanent deletion with two-step confirmation,
/// and displays a friendly read-only prompt for `staff` accounts.
public struct TrashSheetView: View {
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var toastCenter: PMToastCenter

    @State private var retentionDays: Int = 30
    @State private var totalBytes: Int64 = 0
    @State private var items: [TrashItem] = []
    @State private var isLoading: Bool = true
    @State private var isMutatingAll: Bool = false
    @State private var busyTrashId: String?
    @State private var errorMessage: String?
    @State private var showEmptyTrashConfirm: Bool = false

    public init() {}

    public var body: some View {
        VStack(spacing: 0) {
            sheetHeader
            PMGroupedDivider(insetLeading: 0)

            Group {
                if appState.isStaff {
                    staffDeniedView
                } else if !appState.isConfigured {
                    unconfiguredView
                } else {
                    trashContentBody
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            PMGroupedDivider(insetLeading: 0)

            PMFilledButton(
                "完成",
                backgroundColor: PMColor.secondaryButtonFill,
                foregroundColor: PMColor.textPrimary,
                borderColor: PMColor.secondaryButtonBorder,
                height: 44
            ) {
                router.dismissSheet()
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
        .background(PMColor.bgModal.ignoresSafeArea())
        .task {
            if !appState.isStaff && appState.isConfigured {
                await reloadTrash()
            } else {
                isLoading = false
            }
        }
        .alert("确认清空回收站", isPresented: $showEmptyTrashConfirm) {
            Button("取消", role: .cancel) {}
            Button("确认清空", role: .destructive) {
                performEmptyTrash()
            }
        } message: {
            Text("将立即彻底清理回收站内全部 \(items.count) 项文件并释放空间，彻底清理后无法再恢复。")
        }
    }

    // MARK: - Header

    private var sheetHeader: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("🗑️ 回收站（保留 \(retentionDays) 天）")
                    .font(PMFont.modalTitleLarge)
                    .foregroundStyle(PMColor.textPrimary)
                Text(headerSubtitle)
                    .font(PMFont.caption)
                    .foregroundStyle(PMColor.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button {
                PMHaptics.light()
                router.dismissSheet()
            } label: {
                Text("✕")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(PMColor.textSecondary)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(PMColor.bgElevated))
            }
            .buttonStyle(PMPressableButtonStyle(scaleDown: 0.90))
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    private var headerSubtitle: String {
        if appState.isStaff {
            return "客服只读账号无权管理回收站"
        }
        if !appState.isConfigured {
            return "尚未登录云端图库账号"
        }
        if isLoading && items.isEmpty {
            return "正在加载回收站..."
        }
        if let errorMessage, items.isEmpty {
            return "加载失败：\(errorMessage)"
        }
        let sizeSuffix = totalBytes > 0 ? " · 占 \(ByteFormatters.formatBytes(totalBytes))" : ""
        return "保留 \(retentionDays) 天自动清理（当前 \(items.count) 项\(sizeSuffix)）"
    }

    // MARK: - Role & Config Guard Views

    private var staffDeniedView: some View {
        VStack(spacing: 14) {
            PMDarkCard {
                VStack(spacing: 10) {
                    Text("🔒 暂无回收站权限")
                        .font(PMFont.rowTitle)
                        .foregroundStyle(PMColor.accentOrange)
                    Text("当前为客服只读账号（staff），仅支持浏览与搜图，无法查看、恢复或清空回收站文件。如需操作，请前往「设置」切换管理员账号。")
                        .font(PMFont.subtitle)
                        .foregroundStyle(PMColor.textSecondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
            }
            Spacer(minLength: 0)
        }
        .padding(18)
    }

    private var unconfiguredView: some View {
        VStack(spacing: 14) {
            PMDarkCard {
                VStack(spacing: 10) {
                    Text("尚未连接图库账号")
                        .font(PMFont.rowTitle)
                        .foregroundStyle(PMColor.textPrimary)
                    Text("请先在「设置」中登录云端图库账号后再查看回收站。")
                        .font(PMFont.subtitle)
                        .foregroundStyle(PMColor.textSecondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
            }
            Spacer(minLength: 0)
        }
        .padding(18)
    }

    // MARK: - Main Content

    private var trashContentBody: some View {
        VStack(spacing: 0) {
            if !items.isEmpty {
                topBatchActionsBar
            }

            ScrollView(showsIndicators: false) {
                if isLoading && items.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView()
                            .tint(PMColor.accentBlue)
                        Text("正在加载回收站...")
                            .font(PMFont.body)
                            .foregroundStyle(PMColor.textSecondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 72)
                } else if let errorMessage, items.isEmpty {
                    VStack(spacing: 12) {
                        Text("加载回收站失败")
                            .font(PMFont.rowTitle)
                            .foregroundStyle(PMColor.accentRed)
                        Text(errorMessage)
                            .font(PMFont.caption)
                            .foregroundStyle(PMColor.textSecondary)
                            .multilineTextAlignment(.center)
                        PMFilledButton("重试", backgroundColor: PMColor.accentBlue, height: 40) {
                            Task {
                                await reloadTrash()
                            }
                        }
                        .frame(maxWidth: 140)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 60)
                    .padding(.horizontal, 24)
                } else if items.isEmpty {
                    VStack(spacing: 10) {
                        Text("✨ 回收站是空的")
                            .font(PMFont.rowTitle)
                            .foregroundStyle(PMColor.textPrimary)
                        Text("删除的图片、GIF 或视频会先保留 \(retentionDays) 天，\n期间随时可一键原样恢复。")
                            .font(PMFont.subtitle)
                            .foregroundStyle(PMColor.textSecondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 72)
                    .padding(.horizontal, 24)
                } else {
                    LazyVStack(spacing: 10) {
                        ForEach(items) { item in
                            trashItemRow(item)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
            }
            .refreshable {
                await reloadTrash()
            }
        }
    }

    private var topBatchActionsBar: some View {
        HStack(spacing: 10) {
            Button {
                PMHaptics.selection()
                performRestoreAll()
            } label: {
                HStack(spacing: 6) {
                    if isMutatingAll {
                        ProgressView()
                            .tint(.white)
                            .scaleEffect(0.75)
                    }
                    Text("↩️ 全部恢复 (\(items.count))")
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(PMColor.accentGreen)
                )
            }
            .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))
            .disabled(isMutatingAll || busyTrashId != nil)

            Button {
                PMHaptics.warning()
                showEmptyTrashConfirm = true
            } label: {
                Text("🧹 清空回收站")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(PMColor.accentRed)
                    )
            }
            .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))
            .disabled(isMutatingAll || busyTrashId != nil)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    private func trashItemRow(_ item: TrashItem) -> some View {
        let isItemBusy = busyTrashId == item.trashId || isMutatingAll
        let kindPrefix: String
        switch item.mediaKind {
        case "gif":
            kindPrefix = "[GIF] "
        case "video":
            kindPrefix = "[视频] "
        default:
            kindPrefix = ""
        }
        let baseTitle = !item.origName.isEmpty
            ? item.origName
            : (!item.summary.isEmpty ? item.summary : item.itemId)
        let sizeSuffix = item.sizeBytes > 0 ? " · \(ByteFormatters.formatBytes(item.sizeBytes))" : ""
        let libLabel = item.libraryName.isEmpty ? item.libraryId : item.libraryName

        return HStack(alignment: .center, spacing: 11) {
            PMAsyncImageView(
                url: item.thumbUrl,
                cacheKey: "tr_\(item.trashId)",
                tier: .thumbnail(maxPixelSize: 256),
                contentMode: .fill,
                placeholderColor: PMColor.surfaceInset
            )
            .frame(width: 58, height: 58)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(PMColor.divider, lineWidth: 1)
            )

            VStack(alignment: .leading, spacing: 4) {
                Text("\(kindPrefix)\(baseTitle)")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(PMColor.textPrimary)
                    .lineLimit(1)

                Text("原库：\(libLabel)\(sizeSuffix) · 剩余 \(item.daysLeft) 天")
                    .font(.system(size: 11.5))
                    .foregroundStyle(PMColor.accentOrange)
                    .lineLimit(1)

                HStack(spacing: 8) {
                    Button {
                        PMHaptics.selection()
                        performRestoreItem(item)
                    } label: {
                        Text(busyTrashId == item.trashId ? "恢复中..." : "↩️ 恢复")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 11)
                            .frame(height: 32)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(PMColor.accentGreen)
                            )
                    }
                    .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))
                    .disabled(isItemBusy)

                    PMTwoStepConfirmButton(
                        title: "彻底删除",
                        confirmTitle: "确认删除",
                        variant: .compact,
                        timeoutSeconds: 3.5,
                        isDisabled: isItemBusy
                    ) {
                        performPermanentlyDeleteItem(item)
                    }

                    Spacer(minLength: 0)
                }
                .padding(.top, 2)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: PMRadius.album, style: .continuous)
                .fill(PMColor.bgCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: PMRadius.album, style: .continuous)
                .strokeBorder(PMColor.border, lineWidth: 1)
        )
    }

    // MARK: - API Operations

    @MainActor
    private func reloadTrash() async {
        guard appState.isConfigured, !appState.isStaff else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let response = try await container.apiClient.fetchTrash(
                serverUrl: appState.serverURL,
                token: appState.apiToken
            )
            retentionDays = response.retentionDays
            totalBytes = response.totalBytes
            items = response.items
            appState.trashCount = response.total
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
            toastCenter.showError("刷新回收站失败：\(error.localizedDescription)")
        }
    }

    private func performRestoreAll() {
        guard !isMutatingAll, appState.isConfigured else { return }
        let url = appState.serverURL
        let token = appState.apiToken
        let client = container.apiClient
        let loader = container.remoteImageLoader

        isMutatingAll = true
        Task {
            defer { isMutatingAll = false }
            do {
                let count = try await client.restoreAllTrash(serverUrl: url, token: token)
                await loader.clearMemoryCache()
                appState.deletedItemKeys.removeAll()
                toastCenter.showSuccess("✅ 已恢复 \(count) 项到原仓库")
                await syncAfterMutation()
            } catch {
                toastCenter.showError("全部恢复失败：\(error.localizedDescription)")
            }
        }
    }

    private func performEmptyTrash() {
        guard !isMutatingAll, appState.isConfigured else { return }
        let url = appState.serverURL
        let token = appState.apiToken
        let client = container.apiClient

        isMutatingAll = true
        Task {
            defer { isMutatingAll = false }
            do {
                let count = try await client.emptyTrash(serverUrl: url, token: token)
                toastCenter.showSuccess("✅ 已彻底清理 \(count) 项")
                await syncAfterMutation()
            } catch {
                toastCenter.showError("清空回收站失败：\(error.localizedDescription)")
            }
        }
    }

    private func performRestoreItem(_ item: TrashItem) {
        guard busyTrashId == nil, appState.isConfigured else { return }
        let url = appState.serverURL
        let token = appState.apiToken
        let client = container.apiClient
        let loader = container.remoteImageLoader

        busyTrashId = item.trashId
        Task {
            defer { busyTrashId = nil }
            do {
                let result = try await client.restoreTrashItem(
                    serverUrl: url,
                    token: token,
                    trashId: item.trashId
                )
                await loader.clearMemoryCache()
                appState.deletedItemKeys.remove("\(item.libraryId)_\(item.itemId)")
                if !result.restoredLibraryId.isEmpty {
                    appState.deletedItemKeys.remove("\(result.restoredLibraryId)_\(item.itemId)")
                }
                let targetName = result.restoredLibraryName.isEmpty ? item.libraryName : result.restoredLibraryName
                toastCenter.showSuccess("✅ 已恢复到「\(targetName)」")
                await syncAfterMutation()
            } catch {
                toastCenter.showError("恢复失败：\(error.localizedDescription)")
            }
        }
    }

    private func performPermanentlyDeleteItem(_ item: TrashItem) {
        guard busyTrashId == nil, appState.isConfigured else { return }
        let url = appState.serverURL
        let token = appState.apiToken
        let client = container.apiClient

        busyTrashId = item.trashId
        Task {
            defer { busyTrashId = nil }
            do {
                _ = try await client.permanentlyDeleteTrashItem(
                    serverUrl: url,
                    token: token,
                    trashId: item.trashId
                )
                toastCenter.showSuccess("✅ 已彻底删除")
                await syncAfterMutation()
            } catch {
                toastCenter.showError("彻底删除失败：\(error.localizedDescription)")
            }
        }
    }

    @MainActor
    private func syncAfterMutation() async {
        await reloadTrash()
        await appState.refreshLibraries()
        await appState.refreshAuthAndStats()
        appState.requestGalleryReload()
    }
}
