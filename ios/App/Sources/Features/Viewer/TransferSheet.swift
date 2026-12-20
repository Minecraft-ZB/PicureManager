import PictureManagerCore
import SwiftUI

/// Cross-library Copy / Move sheet (`POST /api/items/transfer`).
///
/// - Displays all libraries writable by the current account (excluding the single common source library)
/// - Copy supports multi-select target libraries; Move enforces single-select
/// - Strictly serializes items via `ItemRefByItemId` (`item_id`)
/// - Refreshes library counts & notifies deletion from source view on `.move`
public struct TransferSheet: View {
    public let items: [PictureItem]
    public let action: TransferAction

    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var toastCenter: PMToastCenter

    @State private var selectedLibraryIds: Set<String> = []
    @State private var isLoadingLibraries: Bool = false
    @State private var isTransferring: Bool = false

    public init(items: [PictureItem], action: TransferAction) {
        self.items = items
        self.action = action
    }

    private var isMove: Bool {
        action == .move
    }

    private var commonSourceLibraryId: String? {
        let distinct = Set(items.map(\.libraryId).filter { !$0.isEmpty })
        return distinct.count == 1 ? distinct.first : nil
    }

    private var writableTargetLibraries: [LibraryInfo] {
        let excludedId = commonSourceLibraryId ?? ""
        return appState.libraries.filter { lib in
            (lib.canUpload || lib.canEditContent) && lib.id != excludedId
        }
    }

    private var sheetTitle: String {
        if isMove {
            return "📦 移动 \(items.count) 项到图库"
        }
        return "📋 复制 \(items.count) 项到图库（可多选）"
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ViewerSheetHeader(
                title: sheetTitle,
                subtitle: isMove
                    ? "请选择 1 个可写入的目标图库，迁移后将从原图库移出"
                    : "可勾选 1 个或多个有写权限的目标图库，原图库文件保留不动",
                onClose: { router.dismissSheet() }
            )

            if isLoadingLibraries && writableTargetLibraries.isEmpty {
                VStack(spacing: 10) {
                    ProgressView()
                        .tint(PMColor.accentBlue)
                    Text("正在读取图库列表...")
                        .font(PMFont.caption)
                        .foregroundStyle(PMColor.textSecondary)
                }
                .frame(maxWidth: .infinity, minHeight: 160)
            } else if writableTargetLibraries.isEmpty {
                PMDarkCard {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("暂无其他可写入的目标图库")
                            .font(PMFont.rowTitle)
                            .foregroundStyle(PMColor.textPrimary)
                        Text("当前账号没有其他可上传/编辑的目标图库，请先前往「图库」页新建独立图库。")
                            .font(PMFont.subtitle)
                            .foregroundStyle(PMColor.textSecondary)
                    }
                    .padding(.vertical, 6)
                }
                Spacer(minLength: 0)
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 8) {
                        ForEach(writableTargetLibraries) { lib in
                            targetLibraryRow(lib)
                        }
                    }
                    .padding(.bottom, 6)
                }
            }

            HStack(spacing: 10) {
                PMFilledButton(
                    "取消",
                    backgroundColor: PMColor.secondaryButtonFill,
                    foregroundColor: PMColor.textSoftWhite,
                    borderColor: PMColor.secondaryButtonBorder,
                    height: 44
                ) {
                    router.dismissSheet()
                }

                PMFilledButton(
                    isMove ? "确认移动" : "确认复制",
                    backgroundColor: PMColor.accentBlue,
                    height: 44,
                    isLoading: isTransferring,
                    isDisabled: selectedLibraryIds.isEmpty || writableTargetLibraries.isEmpty
                ) {
                    performTransfer()
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(PMColor.bgModal.ignoresSafeArea())
        .task {
            await prepareLibraries()
        }
    }

    private func targetLibraryRow(_ lib: LibraryInfo) -> some View {
        let isSelected = selectedLibraryIds.contains(lib.id)
        return Button {
            PMHaptics.selection()
            if isMove {
                selectedLibraryIds = [lib.id]
            } else if isSelected {
                selectedLibraryIds.remove(lib.id)
            } else {
                selectedLibraryIds.insert(lib.id)
            }
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(lib.name)
                        .font(.system(size: 14.5, weight: isSelected ? .bold : .medium))
                        .foregroundStyle(isSelected ? PMColor.textPrimary : PMColor.textSoftWhite)
                        .lineLimit(1)

                    HStack(spacing: 6) {
                        Text("\(lib.itemCount) 张")
                            .font(PMFont.caption)
                            .foregroundStyle(isSelected ? PMColor.accentTeal : PMColor.textSecondary)

                        if !lib.isOwner {
                            PMBadge(
                                text: "共享可编辑",
                                foregroundColor: Color(hex: 0xDDD6FE),
                                backgroundColor: Color(hex: 0x3B1D60)
                            )
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Text(isSelected ? "✓" : "")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 24, height: 24)
                    .background(
                        Circle()
                            .fill(isSelected ? PMColor.accentBlue : PMColor.bgElevated)
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(
                                isSelected ? PMColor.accentTeal : PMColor.divider,
                                lineWidth: 1.2
                            )
                    )
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                    .fill(isSelected ? Color(hex: 0x11233A) : PMColor.surfaceInset)
            )
            .overlay(
                RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                    .strokeBorder(isSelected ? PMColor.accentBlue : PMColor.divider, lineWidth: 1)
            )
        }
        .buttonStyle(PMPressableButtonStyle(scaleDown: 0.98))
    }

    // MARK: - Data & Execution

    private func prepareLibraries() async {
        if appState.libraries.isEmpty {
            isLoadingLibraries = true
            await appState.refreshLibraries()
            isLoadingLibraries = false
        }
        if isMove && selectedLibraryIds.isEmpty, let first = writableTargetLibraries.first {
            selectedLibraryIds = [first.id]
        }
    }

    private func performTransfer() {
        let targetIds = writableTargetLibraries
            .map(\.id)
            .filter { selectedLibraryIds.contains($0) }
        guard !targetIds.isEmpty else {
            toastCenter.showWarning("请至少选择 1 个目标图库")
            return
        }

        // Strictly serialize `item_id` via `ItemRefByItemId` for `/api/items/transfer`.
        let refs = items
            .filter { !$0.libraryId.isEmpty && !$0.id.isEmpty }
            .map { ItemRefByItemId(libraryId: $0.libraryId, itemId: $0.id) }
        guard !refs.isEmpty else {
            toastCenter.showError("所选素材缺少图库标识，无法执行操作")
            return
        }

        isTransferring = true
        Task {
            defer { isTransferring = false }
            let (serverUrl, token) = await container.currentCredentials()
            do {
                let result = try await container.apiClient.transferItems(
                    serverUrl: serverUrl,
                    token: token,
                    action: action,
                    items: refs,
                    targetLibraryIds: targetIds
                )
                guard result.ok || result.transferred > 0 else {
                    let msg = result.error.isEmpty ? "操作失败" : result.error
                    toastCenter.showError(msg)
                    return
                }

                let names = result.targetLibraryNames.isEmpty
                    ? writableTargetLibraries
                        .filter { targetIds.contains($0.id) }
                        .map(\.name)
                        .joined(separator: "、")
                    : result.targetLibraryNames.joined(separator: "、")

                if isMove {
                    appState.notifyItemsDeleted(uniqueKeys: items.map(\.uniqueKey))
                } else {
                    appState.requestGalleryReload()
                }
                NotificationCenter.default.post(name: .pmGalleryBatchActionDidComplete, object: nil)

                async let libsTask: Void = appState.refreshLibraries()
                async let statsTask: Void = appState.refreshAuthAndStats()
                _ = await (libsTask, statsTask)

                PMHaptics.success()
                let verb = isMove ? "移动" : "复制"
                toastCenter.showSuccess("✅ 已\(verb) \(result.transferred) 项到「\(names)」")
                router.dismissSheet()
            } catch {
                PMHaptics.error()
                toastCenter.showError("操作失败：\(error.localizedDescription)")
            }
        }
    }
}
