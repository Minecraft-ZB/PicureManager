import PictureManagerCore
import SwiftUI

private enum SharePermissionOption: String, CaseIterable, Hashable {
    case read = "read"
    case write = "write"

    var segmentTitle: String {
        switch self {
        case .read:
            return "只读浏览"
        case .write:
            return "可编辑（上传/整理）"
        }
    }
}

/// Collaborator sharing management sheet (`SheetRoute.libraryShares(library:)`).
/// Displays shared members (email + `read`/`write` badge), adds new collaborators by email & permission,
/// and revokes member permissions with two-step confirmation.
public struct LibrarySharesSheet: View {
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var toastCenter: PMToastCenter

    private let initialLibrary: LibraryInfo

    @State private var targetEmail: String = ""
    @State private var selectedPermission: SharePermissionOption = .read
    @State private var isSubmitting: Bool = false
    @State private var revokingUserId: String?

    public init(library: LibraryInfo) {
        self.initialLibrary = library
    }

    private var liveLibrary: LibraryInfo {
        appState.libraries.first(where: { $0.id == initialLibrary.id }) ?? initialLibrary
    }

    public var body: some View {
        VStack(spacing: 0) {
            sheetHeader
            PMGroupedDivider(insetLeading: 0)

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    addCollaboratorCard
                    sharedMembersSection
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
            }

            PMGroupedDivider(insetLeading: 0)

            PMFilledButton(
                "关闭",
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
    }

    // MARK: - Header

    private var sheetHeader: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("🔗 分享「\(liveLibrary.name)」")
                    .font(PMFont.modalTitleLarge)
                    .foregroundStyle(PMColor.textPrimary)
                    .lineLimit(1)
                Text("已分享 \(liveLibrary.shares.count) 位成员 · 支持随时调整或撤销")
                    .font(PMFont.caption)
                    .foregroundStyle(PMColor.textSecondary)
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

    // MARK: - Add Collaborator Form

    private var addCollaboratorCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            PMSectionHeader("添加共享成员")

            PMDarkCard {
                VStack(alignment: .leading, spacing: 12) {
                    PMDarkTextField(
                        "输入对方已注册的邮箱地址",
                        text: $targetEmail,
                        keyboardType: .emailAddress,
                        submitLabel: .done,
                        showsClearButton: true
                    ) {
                        performShare()
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("访问权限")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(PMColor.textSecondary)

                        PMSegmentedControl(
                            options: SharePermissionOption.allCases,
                            selection: $selectedPermission
                        ) { option in
                            option.segmentTitle
                        }
                    }

                    PMFilledButton(
                        "立即分享",
                        backgroundColor: Color(hex: 0x7C3AED),
                        borderColor: Color(hex: 0xA78BFA).opacity(0.6),
                        height: 44,
                        isLoading: isSubmitting,
                        isDisabled: targetEmail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ) {
                        performShare()
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    // MARK: - Existing Shared Members List

    private var sharedMembersSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            PMSectionHeader("已分享成员（\(liveLibrary.shares.count)）")

            if liveLibrary.shares.isEmpty {
                PMDarkCard {
                    VStack(spacing: 6) {
                        Text("暂无已分享成员")
                            .font(PMFont.rowTitleCompact)
                            .foregroundStyle(PMColor.textSoftWhite)
                        Text("在上方输入对方已注册邮箱并选择只读或可编辑权限即可共享本图库。")
                            .font(PMFont.caption)
                            .foregroundStyle(PMColor.textSecondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
                }
            } else {
                PMDarkCard(verticalPadding: 4) {
                    ForEach(Array(liveLibrary.shares.enumerated()), id: \.element.id) { index, share in
                        if index > 0 {
                            PMGroupedDivider(insetLeading: 0)
                        }
                        memberRow(share)
                    }
                }
            }
        }
    }

    private func memberRow(_ share: LibraryShare) -> some View {
        let isWrite = share.permission.lowercased() == "write"
        let isBusy = revokingUserId == share.userId

        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(share.email.isEmpty ? share.userId : share.email)
                        .font(PMFont.rowTitleCompact)
                        .foregroundStyle(PMColor.textPrimary)
                        .lineLimit(1)

                    PMBadge(
                        text: isWrite ? "可编辑 (write)" : "只读 (read)",
                        foregroundColor: .white,
                        backgroundColor: isWrite ? Color(hex: 0x7C3AED) : Color(hex: 0x334155)
                    )
                }

                if !share.displayName.isEmpty && share.displayName != share.email {
                    Text(share.displayName)
                        .font(PMFont.caption)
                        .foregroundStyle(PMColor.textSecondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 6)

            PMTwoStepConfirmButton(
                title: isBusy ? "移除中" : "移除",
                confirmTitle: "确认移除",
                variant: .compact,
                timeoutSeconds: 3.5,
                isDisabled: isBusy || isSubmitting
            ) {
                performRevoke(share: share)
            }
        }
        .padding(.vertical, 10)
    }

    // MARK: - API Calls

    private func performShare() {
        let email = targetEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !email.isEmpty else {
            toastCenter.showWarning("请输入对方邮箱地址")
            return
        }
        guard appState.isConfigured else { return }

        let url = appState.serverURL
        let token = appState.apiToken
        let libId = liveLibrary.id
        let permission = selectedPermission.rawValue
        let client = container.apiClient

        isSubmitting = true
        Task {
            defer { isSubmitting = false }
            do {
                let updated = try await client.shareLibrary(
                    serverUrl: url,
                    token: token,
                    libraryId: libId,
                    targetEmail: email,
                    permission: permission
                )
                targetEmail = ""
                appState.notifyLibrariesMutated(updated)
                toastCenter.showSuccess("✅ 已分享给 \(email)")
            } catch {
                toastCenter.showError("分享失败：\(error.localizedDescription)")
            }
        }
    }

    private func performRevoke(share: LibraryShare) {
        guard appState.isConfigured else { return }
        let url = appState.serverURL
        let token = appState.apiToken
        let libId = liveLibrary.id
        let client = container.apiClient

        revokingUserId = share.userId
        Task {
            defer { revokingUserId = nil }
            do {
                let updated = try await client.revokeLibraryShare(
                    serverUrl: url,
                    token: token,
                    libraryId: libId,
                    targetUserId: share.userId
                )
                appState.notifyLibrariesMutated(updated)
                toastCenter.showSuccess("已取消对 \(share.email) 的分享")
            } catch {
                toastCenter.showError("撤销失败：\(error.localizedDescription)")
            }
        }
    }
}
