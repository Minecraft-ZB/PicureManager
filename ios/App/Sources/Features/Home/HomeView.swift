import Photos
import PhotosUI
import PictureManagerCore
import SwiftUI
import UIKit

/// Tab 0 Home screen aligned 1:1 with Android `MainActivity` home layout & Cupertino Dark Mode
/// with iOS native capabilities (D1-A, D3-A, D4-A, D5-A, D6-A).
public struct HomeView: View {
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var toastCenter: PMToastCenter

    @State private var isCleaningTempAlbum = false
    @State private var isCheckingServerHealth = false
    @State private var showLimitedPhotoOptions = false

    public init() {}

    public var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                headerSection
                updateBannerSection
                cloudLibrarySummaryCard
                syncProgressSection
                quickRemindersSection
                permissionsSection
                primaryActionsSection
            }
            .padding(.horizontal, PMSpacing.pageHorizontal)
            .padding(.top, 14)
            .padding(.bottom, PMSpacing.dockHeight + 28)
        }
        .background(PMColor.bgCanvas.ignoresSafeArea())
        .refreshable {
            await handlePullToRefresh()
        }
        .onAppear {
            Task {
                await appState.refreshLocalCounters(checkServerHealth: false)
            }
        }
        .confirmationDialog(
            "相册当前为「部分访问」权限",
            isPresented: $showLimitedPhotoOptions,
            titleVisibility: .visible
        ) {
            Button("增选更多可访问照片") {
                presentLimitedLibraryPicker()
            }
            Button("前往系统设置改「所有照片」") {
                BackgroundSyncScheduler.openSystemSettings()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("完整同步手机相册或批量清理本地原图建议开启「所有照片」访问权限。")
        }
    }

    // MARK: - 1. Header & Account Status Capsule

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                Text("趣宝宝找图")
                    .font(PMFont.pageTitle)
                    .tracking(-0.5)
                    .foregroundStyle(PMColor.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                Spacer(minLength: 4)

                accountStatusCapsule
            }

            Text("极速找图工作台 · 手机相册图库 · 原图无损同步")
                .font(PMFont.subtitle)
                .foregroundStyle(PMColor.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.9)
        }
        .padding(.top, 4)
        .padding(.bottom, 2)
    }

    private var accountStatusCapsule: some View {
        let info = resolvedAccountCapsuleInfo
        return Button {
            PMHaptics.selection()
            if !appState.isConfigured || (!appState.isLoggedIn && appState.lastAccountError != nil) {
                router.present(.serverConfig)
            } else {
                appState.selectTab(.settings)
            }
        } label: {
            HStack(spacing: 6) {
                if appState.isRefreshingAccount {
                    ProgressView()
                        .tint(PMColor.accentBlue)
                        .scaleEffect(0.65)
                        .frame(width: 10, height: 10)
                } else {
                    Circle()
                        .fill(info.dotColor)
                        .frame(width: 7, height: 7)
                }

                Text(info.label)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(info.textColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .frame(maxWidth: 165)
            .background(
                Capsule(style: .continuous)
                    .fill(PMColor.bgCard)
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(info.borderColor, lineWidth: 1)
            )
        }
        .buttonStyle(PMPressableButtonStyle(scaleDown: 0.95))
    }

    private var resolvedAccountCapsuleInfo: (label: String, dotColor: Color, textColor: Color, borderColor: Color) {
        if !appState.isConfigured {
            return ("未连接服务器", PMColor.textMuted, PMColor.textSecondary, PMColor.border)
        }
        if appState.isRefreshingAccount && !appState.isLoggedIn {
            return ("连接验证中", PMColor.accentBlue, PMColor.accentTeal, PMColor.accentBlue.opacity(0.45))
        }
        if appState.isLoggedIn {
            if appState.isStaff {
                return ("客服只读", PMColor.accentIndigo, PMColor.textSoftWhite, PMColor.accentIndigo.opacity(0.55))
            }
            if let profile = appState.currentProfile {
                let display = profile.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
                let email = profile.email.trimmingCharacters(in: .whitespacesAndNewlines)
                if !display.isEmpty {
                    return (display, PMColor.accentGreen, PMColor.textSoftWhite, PMColor.accentGreen.opacity(0.45))
                }
                if !email.isEmpty {
                    return (email, PMColor.accentGreen, PMColor.textSoftWhite, PMColor.accentGreen.opacity(0.45))
                }
            }
            return ("已连接云端", PMColor.accentGreen, PMColor.textSoftWhite, PMColor.accentGreen.opacity(0.45))
        }
        if appState.lastAccountError != nil {
            return ("连接异常", PMColor.accentOrange, PMColor.accentOrange, PMColor.accentOrange.opacity(0.55))
        }
        return ("已配置待同步", PMColor.accentTeal, PMColor.textSoftWhite, PMColor.border)
    }

    // MARK: - 2. D5-A Green Update Banner

    @ViewBuilder
    private var updateBannerSection: some View {
        #if PM_APP_STORE
        EmptyView()
        #else
        if let update = appState.availableUpdate, update.available {
            let versionText = formattedVersion(update.latestVersion)
            let sizeSuffix = update.assetSizeBytes > 0
                ? " (\(ByteFormatters.formatBytes(update.assetSizeBytes)))"
                : ""

            Button {
                PMHaptics.selection()
                router.present(.updateRelease(info: update))
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("🆕 发现新版本 \(versionText)\(sizeSuffix) · 点此前往下载最新安装包")
                            .font(PMFont.buttonCompact)
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.leading)
                            .lineLimit(2)

                        let notes = update.releaseNotes.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !notes.isEmpty {
                            Text(notes.replacingOccurrences(of: "\n", with: " · "))
                                .font(PMFont.caption)
                                .foregroundStyle(Color.white.opacity(0.88))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }

                    Spacer(minLength: 4)

                    Text("›")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(Color.white.opacity(0.9))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(
                    RoundedRectangle(cornerRadius: PMRadius.album, style: .continuous)
                        .fill(PMColor.accentGreen)
                )
            }
            .buttonStyle(PMPressableButtonStyle(scaleDown: 0.97))
            .transition(.opacity.combined(with: .move(edge: .top)))
        }
        #endif
    }

    // MARK: - 3. Cloud Library Summary Card

    private var cloudLibrarySummaryCard: some View {
        let summary = librarySummaryMetrics
        return PMDarkCard(horizontalPadding: 16, verticalPadding: 14) {
            if appState.isConfigured {
                Button {
                    PMHaptics.selection()
                    appState.selectTab(.gallery)
                } label: {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .center, spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("🖼️ 云端图库（共 \(summary.totalLibraries) 个）")
                                    .font(.system(size: 15.5, weight: .bold))
                                    .foregroundStyle(PMColor.textPrimary)
                                    .lineLimit(1)

                                Text(summary.subtitle)
                                    .font(PMFont.subtitle)
                                    .foregroundStyle(PMColor.textSecondary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }

                            Spacer(minLength: 6)

                            Text("进入 ›")
                                .font(.system(size: 13.5, weight: .bold))
                                .foregroundStyle(PMColor.accentBlue)
                        }

                        HStack(spacing: 8) {
                            summaryMetricTile(
                                value: formattedItemCount(summary.totalItems),
                                label: "总图片量",
                                valueColor: PMColor.textPrimary
                            )
                            summaryMetricTile(
                                value: "\(summary.searchEnabledLibraries) 库",
                                label: "参与搜图",
                                valueColor: PMColor.accentGreen
                            )
                            summaryMetricTile(
                                value: "\(summary.uploadTargetLibraries) 库",
                                label: "上传目标",
                                valueColor: PMColor.accentTeal
                            )
                            summaryMetricTile(
                                value: "\(summary.trashCount) 项",
                                label: "回收站",
                                valueColor: summary.trashCount > 0 ? PMColor.accentOrange : PMColor.textSecondary
                            )
                        }

                        if let quotaLine = summary.quotaFooter {
                            HStack(spacing: 6) {
                                Text(quotaLine)
                                    .font(PMFont.caption)
                                    .foregroundStyle(PMColor.textSlate)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PMPressableButtonStyle(scaleDown: 0.985, dimOpacity: 0.93))
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .center, spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("🖼️ 我的云端图库")
                                .font(.system(size: 15.5, weight: .bold))
                                .foregroundStyle(PMColor.textPrimary)
                            Text("尚未连接服务器，请先前往「设置」登录账号或配置访问口令")
                                .font(PMFont.subtitle)
                                .foregroundStyle(PMColor.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 4)
                    }

                    HStack(spacing: 8) {
                        PMFilledButton(
                            "🔧 立即配置连接",
                            backgroundColor: PMColor.accentBlue,
                            height: 38
                        ) {
                            router.present(.serverConfig)
                        }

                        PMFilledButton(
                            "前往设置 ›",
                            backgroundColor: PMColor.secondaryButtonFill,
                            foregroundColor: PMColor.textSoftWhite,
                            borderColor: PMColor.secondaryButtonBorder,
                            height: 38
                        ) {
                            appState.selectTab(.settings)
                        }
                    }
                }
            }
        }
    }

    private func summaryMetricTile(value: String, label: String, valueColor: Color) -> some View {
        VStack(spacing: 3) {
            Text(value)
                .font(.system(size: 13.5, weight: .bold).monospacedDigit())
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            Text(label)
                .font(PMFont.metricLabel)
                .foregroundStyle(PMColor.textSecondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .padding(.horizontal, 4)
        .background(
            RoundedRectangle(cornerRadius: PMRadius.segmentedOuter, style: .continuous)
                .fill(PMColor.surfaceInset)
        )
        .overlay(
            RoundedRectangle(cornerRadius: PMRadius.segmentedOuter, style: .continuous)
                .strokeBorder(PMColor.divider, lineWidth: 1)
        )
    }

    private struct LibrarySummaryMetrics {
        let totalLibraries: Int
        let searchEnabledLibraries: Int
        let uploadTargetLibraries: Int
        let trashCount: Int
        let totalItems: Int
        let subtitle: String
        let quotaFooter: String?
    }

    private var librarySummaryMetrics: LibrarySummaryMetrics {
        let libs = appState.libraries
        let stats = appState.stats
        let profile = appState.currentProfile

        let totalLibs = !libs.isEmpty
            ? libs.count
            : max(stats?.totalLibraryCount ?? 0, profile?.totalLibraryCount ?? 0)
        let searchLibs = !libs.isEmpty
            ? libs.filter(\.enabled).count
            : max(stats?.enabledLibraryCount ?? 0, profile?.enabledLibraryCount ?? 0)
        let uploadLibs = !libs.isEmpty
            ? libs.filter(\.isUploadTarget).count
            : max(stats?.uploadLibraryCount ?? 0, profile?.uploadLibraryCount ?? 0)
        let trash = appState.trashCount
        let totalItems: Int
        if let stats {
            totalItems = stats.totalActive
        } else if let profile, profile.totalItems > 0 {
            totalItems = profile.totalItems
        } else {
            totalItems = libs.reduce(0) { $0 + $1.itemCount }
        }

        var parts = ["搜图 \(searchLibs) 库", "上传 \(uploadLibs) 库"]
        if trash > 0 {
            parts.append("回收站 \(trash) 项")
        } else {
            parts.append("共 \(formattedItemCount(totalItems)) 项")
        }

        let usedBytes = stats?.usedBytes ?? profile?.usedBytes ?? 0
        let maxBytes = stats?.quotaMaxBytes ?? profile?.quotaMaxBytes ?? 0
        var quotaParts: [String] = []
        if usedBytes > 0 || maxBytes > 0 {
            if maxBytes > 0 {
                quotaParts.append("空间 \(ByteFormatters.formatBytes(usedBytes)) / \(ByteFormatters.formatBytes(maxBytes))")
            } else {
                quotaParts.append("已用空间 \(ByteFormatters.formatBytes(usedBytes))")
            }
        }
        if appState.hasVisiblePrivateItems, let privCount = stats?.privateActive, privCount > 0 {
            quotaParts.append("含私密 \(privCount) 项")
        }
        if appState.isStaff {
            quotaParts.append("客服只读权限")
        }

        return LibrarySummaryMetrics(
            totalLibraries: totalLibs,
            searchEnabledLibraries: searchLibs,
            uploadTargetLibraries: uploadLibs,
            trashCount: trash,
            totalItems: totalItems,
            subtitle: parts.joined(separator: " · "),
            quotaFooter: quotaParts.isEmpty ? nil : quotaParts.joined(separator: " · ")
        )
    }

    // MARK: - 4. Inline Sync Progress Dashboard

    private var syncProgressSection: some View {
        SyncProgressCardView(progress: appState.syncProgress, alwaysVisible: false) {
            appState.stopSync()
        }
    }

    // MARK: - 5. On-Demand Quick Reminder Strips (D3-A & D4-A)

    @ViewBuilder
    private var quickRemindersSection: some View {
        if appState.pendingCleanupCount > 0 || appState.tempSendCount > 0 {
            VStack(spacing: 10) {
                if appState.pendingCleanupCount > 0 {
                    pendingCleanupReminderStrip
                }
                if appState.tempSendCount > 0 {
                    tempSendCleanupStrip
                }
            }
        }
    }

    private var pendingCleanupReminderStrip: some View {
        let sizeSuffix = appState.pendingCleanupBytes > 0
            ? " · 约 \(ByteFormatters.formatBytes(appState.pendingCleanupBytes))"
            : ""
        let isReadyBatch = !(appState.lastCleanupOutcome?.readyAssetIdentifiers.isEmpty ?? true)
        let titleText = isReadyBatch
            ? "✨ 就绪待释放本地原图（\(appState.pendingCleanupCount) 项\(sizeSuffix)）"
            : "🧹 有 \(appState.pendingCleanupCount) 项已同步原图待核验清理\(sizeSuffix)"
        let subtitleText = isReadyBatch
            ? "云端已打标归档 · 点此打开同步中心一键移入系统「最近删除」"
            : "前往本地同步中心核验云端打标状态并释放手机空间"

        return Button {
            PMHaptics.selection()
            router.present(.syncCenter)
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(titleText)
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(PMColor.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Text(subtitleText)
                        .font(PMFont.caption)
                        .foregroundStyle(PMColor.accentOrange.opacity(0.92))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }

                Spacer(minLength: 4)

                Text("去处理 ›")
                    .font(PMFont.buttonCompact)
                    .foregroundStyle(PMColor.accentOrange)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(
                RoundedRectangle(cornerRadius: PMRadius.album, style: .continuous)
                    .fill(PMColor.accentOrange.opacity(0.12))
            )
            .overlay(
                RoundedRectangle(cornerRadius: PMRadius.album, style: .continuous)
                    .strokeBorder(PMColor.accentOrange.opacity(0.45), lineWidth: 1)
            )
        }
        .buttonStyle(PMPressableButtonStyle(scaleDown: 0.98))
    }

    private var tempSendCleanupStrip: some View {
        Button {
            guard !isCleaningTempAlbum else { return }
            PMHaptics.selection()
            isCleaningTempAlbum = true
            Task {
                _ = await appState.cleanupTempSendAlbum()
                isCleaningTempAlbum = false
            }
        } label: {
            HStack(spacing: 10) {
                if isCleaningTempAlbum {
                    ProgressView()
                        .tint(PMColor.speedEmerald)
                        .scaleEffect(0.85)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("🧹 清理临时发图相册（\(appState.tempSendCount) 项）")
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(PMColor.textPrimary)
                        .lineLimit(1)

                    Text("单次系统弹窗清空「\(MediaFormatSets.tempSendAlbumName)」发图临时文件")
                        .font(PMFont.caption)
                        .foregroundStyle(PMColor.textSlate)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: 4)

                PMBadge(
                    text: isCleaningTempAlbum ? "清理中" : "一键清理",
                    foregroundColor: .white,
                    backgroundColor: PMColor.wechatGreenDark,
                    borderColor: PMColor.speedEmerald.opacity(0.5)
                )
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(
                RoundedRectangle(cornerRadius: PMRadius.album, style: .continuous)
                    .fill(PMColor.wechatGreenDark.opacity(0.24))
            )
            .overlay(
                RoundedRectangle(cornerRadius: PMRadius.album, style: .continuous)
                    .strokeBorder(PMColor.speedEmerald.opacity(0.45), lineWidth: 1)
            )
        }
        .buttonStyle(PMPressableButtonStyle(scaleDown: 0.98))
        .disabled(isCleaningTempAlbum)
    }

    // MARK: - 6. iOS Permissions & Runtime Status Grouped Card (D6-A)

    private var permissionsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            PMSectionHeader("系统权限与运行状态")

            PMDarkCard(horizontalPadding: 14, verticalPadding: 4) {
                photoPermissionRow
                PMGroupedDivider(insetLeading: PMSpacing.groupedDividerInset)
                voicePermissionRow
                PMGroupedDivider(insetLeading: PMSpacing.groupedDividerInset)
                keyboardExtensionRow
                PMGroupedDivider(insetLeading: PMSpacing.groupedDividerInset)
                serverConnectionRow
            }
        }
    }

    private enum StatusTone {
        case ok
        case warning
        case neutral

        var circleColor: Color {
            switch self {
            case .ok:
                return PMColor.accentGreen
            case .warning:
                return PMColor.accentOrange
            case .neutral:
                return PMColor.textMuted
            }
        }

        var symbol: String {
            switch self {
            case .ok:
                return "✓"
            case .warning:
                return "!"
            case .neutral:
                return "•"
            }
        }

        var badgeTextColor: Color {
            switch self {
            case .ok:
                return PMColor.accentGreen
            case .warning:
                return PMColor.accentOrange
            case .neutral:
                return PMColor.textSecondary
            }
        }

        var badgeFillColor: Color {
            switch self {
            case .ok:
                return PMColor.accentGreen.opacity(0.15)
            case .warning:
                return PMColor.accentOrange.opacity(0.16)
            case .neutral:
                return PMColor.bgElevated
            }
        }

        var badgeBorderColor: Color {
            switch self {
            case .ok:
                return PMColor.accentGreen.opacity(0.4)
            case .warning:
                return PMColor.accentOrange.opacity(0.45)
            case .neutral:
                return PMColor.border
            }
        }

        var subtitleColor: Color {
            switch self {
            case .ok:
                return PMColor.textSecondary
            case .warning:
                return PMColor.accentOrange.opacity(0.95)
            case .neutral:
                return PMColor.textSecondary
            }
        }
    }

    private var photoPermissionRow: some View {
        let status = appState.permissionStatus.photoLibraryStatus
        let tone: StatusTone
        let badge: String
        let subtitle: String

        switch status {
        case .authorized:
            tone = .ok
            badge = "完全访问"
            subtitle = "已授完整相册权限，支持无损同步与原图自选相册下载"
        case .limited:
            tone = .warning
            badge = "部分访问（可增选）"
            subtitle = "当前仅授权部分照片，点击增选照片或前往设置开启「所有照片」"
        case .notDetermined:
            tone = .warning
            badge = "未授权"
            subtitle = "点击申请相册读写权限，用于本地无损同步与下载原图"
        case .denied, .restricted:
            tone = .neutral
            badge = "未授权"
            subtitle = "相册访问已关闭，点击前往系统设置开启照片读写权限"
        }

        return statusRow(
            tone: tone,
            title: "相册读写权限",
            badgeText: badge,
            subtitle: subtitle
        ) {
            handlePhotoPermissionTap(status: status)
        }
    }

    private var voicePermissionRow: some View {
        let perms = appState.permissionStatus
        let tone: StatusTone
        let badge: String
        let subtitle: String

        if perms.voiceFullyAuthorized {
            tone = .ok
            badge = "已授权"
            subtitle = "麦克风与中文语音识别均已就绪，工作台可直接语音搜图"
        } else if perms.microphoneNotDetermined || perms.speechNotDetermined {
            tone = .warning
            badge = "待授权"
            subtitle = "点击申请麦克风与语音识别权限，启用极速语音搜图"
        } else {
            tone = .neutral
            badge = "未授权"
            subtitle = "语音权限未开启，点击前往系统设置授权或使用键盘自带语音"
        }

        return statusRow(
            tone: tone,
            title: "麦克风与语音识别",
            badgeText: badge,
            subtitle: subtitle
        ) {
            handleVoicePermissionTap(perms: perms)
        }
    }

    private var keyboardExtensionRow: some View {
        let enabled = appState.permissionStatus.keyboardExtensionEnabled
        let tone: StatusTone = enabled ? .ok : .neutral
        let badge = enabled ? "已启用" : "未启用"
        let subtitle = enabled
            ? "「趣宝宝找图键盘」已启用，在微信聊天页点地球键即可原地搜图发原图"
            : "系统设置 → 通用 → 键盘 → 添加趣宝宝找图并开启允许完全访问"

        return statusRow(
            tone: tone,
            title: "自定义搜图键盘",
            badgeText: badge,
            subtitle: subtitle
        ) {
            if enabled {
                toastCenter.showSuccess("搜图键盘已启用，在微信点地球键即可切至「趣宝宝找图」")
            } else {
                toastCenter.show(
                    "请前往 系统设置 → 通用 → 键盘 → 添加趣宝宝找图 并开启「允许完全访问」",
                    style: .info,
                    duration: 3.4
                )
                BackgroundSyncScheduler.openSystemSettings()
            }
        }
    }

    private var serverConnectionRow: some View {
        let perms = appState.permissionStatus
        let configured = perms.serverConfigured || appState.isConfigured
        let tone: StatusTone
        let badge: String
        let subtitle: String

        if !configured {
            tone = .neutral
            badge = "未连接"
            subtitle = "尚未配置服务器地址或访问口令，点击立即配置"
        } else if perms.serverReachable == false || (!appState.isLoggedIn && appState.lastAccountError != nil) {
            tone = .warning
            badge = "连接异常"
            subtitle = appState.lastAccountError ?? perms.serverStatusSummary
        } else if isCheckingServerHealth {
            tone = .ok
            badge = "检测中"
            subtitle = "正在检测云端服务器连通性..."
        } else {
            tone = .ok
            badge = "已连接"
            subtitle = perms.serverConfigured
                ? perms.serverStatusSummary
                : "已连接云端图库服务器，可随时同步与搜图"
        }

        return statusRow(
            tone: tone,
            title: "云端服务器连接",
            badgeText: badge,
            subtitle: subtitle
        ) {
            handleServerStatusTap()
        }
    }

    private func statusRow(
        tone: StatusTone,
        title: String,
        badgeText: String,
        subtitle: String,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            PMHaptics.selection()
            action()
        } label: {
            HStack(alignment: .center, spacing: 12) {
                Text(tone.symbol)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(tone.circleColor))

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(title)
                            .font(PMFont.rowTitleCompact)
                            .foregroundStyle(PMColor.textPrimary)
                            .lineLimit(1)

                        PMBadge(
                            text: badgeText,
                            foregroundColor: tone.badgeTextColor,
                            backgroundColor: tone.badgeFillColor,
                            borderColor: tone.badgeBorderColor
                        )
                    }

                    Text(subtitle)
                        .font(PMFont.caption)
                        .foregroundStyle(tone.subtitleColor)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 4)

                Text("›")
                    .font(.system(size: 20, weight: .regular))
                    .foregroundStyle(PMColor.textTertiary)
            }
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(PMPressableButtonStyle(scaleDown: 0.985, dimOpacity: 0.92))
    }

    // MARK: - 7. Primary Action Buttons Section

    private var primaryActionsSection: some View {
        VStack(spacing: 10) {
            Button {
                PMHaptics.medium()
                router.presentQuickSearchWorkbench()
            } label: {
                HStack(spacing: 8) {
                    Text("⚡ 打开极速找图工作台")
                        .font(.system(size: 15.5, weight: .bold))
                        .foregroundStyle(.white)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 52)
                .background(
                    RoundedRectangle(cornerRadius: PMRadius.album, style: .continuous)
                        .fill(PMColor.accentBlue)
                )
            }
            .buttonStyle(PMPressableButtonStyle(scaleDown: 0.97, dimOpacity: 0.90))

            HStack(spacing: 10) {
                secondaryEntryButton(title: "🔄 本地同步中心") {
                    router.present(.syncCenter)
                }

                secondaryEntryButton(title: "⚙️ 账号与设置") {
                    appState.selectTab(.settings)
                }
            }
        }
        .padding(.top, 2)
    }

    private func secondaryEntryButton(title: String, action: @escaping () -> Void) -> some View {
        Button {
            PMHaptics.selection()
            action()
        } label: {
            Text(title)
                .font(PMFont.buttonCompact)
                .foregroundStyle(PMColor.textSoftWhite)
                .lineLimit(1)
                .minimumScaleFactor(0.88)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(
                    RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                        .fill(PMColor.bgCard)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                        .strokeBorder(PMColor.border, lineWidth: 1)
                )
        }
        .buttonStyle(PMPressableButtonStyle(scaleDown: 0.96, dimOpacity: 0.90))
    }

    // MARK: - Actions & Native iOS Helpers

    private func handlePullToRefresh() async {
        PMHaptics.light()
        await appState.refreshAll()
        await appState.refreshLocalCounters(checkServerHealth: appState.isConfigured)
    }

    private func handlePhotoPermissionTap(status: PhotoLibraryAuthState) {
        switch status {
        case .notDetermined:
            Task {
                let updated = await container.photoLibraryScanner.requestReadWriteAuthorization()
                if updated.isReadable {
                    container.backgroundSyncScheduler.startForegroundPhotoObserverIfAuthorized()
                }
                await appState.refreshLocalCounters(checkServerHealth: false)
                switch updated {
                case .authorized:
                    toastCenter.showSuccess("已授完全相册访问权限")
                case .limited:
                    toastCenter.showWarning("当前仅授权部分照片，可再次点击增选更多照片")
                case .denied, .restricted, .notDetermined:
                    toastCenter.showWarning("未获得相册权限，可在系统设置中随时开启")
                }
            }
        case .limited:
            showLimitedPhotoOptions = true
        case .denied, .restricted:
            BackgroundSyncScheduler.openSystemSettings()
        case .authorized:
            toastCenter.showSuccess("相册读写权限已完全就绪")
        }
    }

    private func handleVoicePermissionTap(perms: PermissionStatusSnapshot) {
        if perms.voiceFullyAuthorized {
            toastCenter.showSuccess("麦克风与中文语音识别已就绪")
            return
        }
        if perms.microphoneNotDetermined || perms.speechNotDetermined {
            Task {
                let granted = await container.speechSearchController.requestPermissions()
                await appState.refreshLocalCounters(checkServerHealth: false)
                if granted {
                    toastCenter.showSuccess("麦克风与中文语音识别已授权")
                } else {
                    toastCenter.showWarning("语音权限未完整授权，可再次点击前往系统设置开启")
                }
            }
        } else {
            BackgroundSyncScheduler.openSystemSettings()
        }
    }

    private func handleServerStatusTap() {
        let perms = appState.permissionStatus
        let configured = perms.serverConfigured || appState.isConfigured
        if !configured || perms.serverReachable == false || !appState.isLoggedIn {
            router.present(.serverConfig)
            return
        }
        guard !isCheckingServerHealth else { return }
        isCheckingServerHealth = true
        Task {
            await appState.refreshLocalCounters(checkServerHealth: true)
            await appState.refreshAuthAndStats()
            isCheckingServerHealth = false
            if appState.permissionStatus.serverReachable == false {
                toastCenter.showWarning("服务器暂无法连接，请检查服务器配置")
                router.present(.serverConfig)
            } else {
                toastCenter.showSuccess("云端服务器连接正常")
            }
        }
    }

    private func presentLimitedLibraryPicker() {
        guard let presenter = Self.topMostViewController() else {
            BackgroundSyncScheduler.openSystemSettings()
            return
        }
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: presenter) { _ in
            Task { @MainActor in
                await appState.refreshLocalCounters(checkServerHealth: false)
            }
        }
    }

    #if !PM_APP_STORE
    private func formattedVersion(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            return trimmed
        }
        return "v\(trimmed)"
    }
    #endif

    private func formattedItemCount(_ count: Int) -> String {
        if count >= 10_000 {
            return String(format: "%.1fw", Double(count) / 10_000.0)
        }
        return "\(count)"
    }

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
