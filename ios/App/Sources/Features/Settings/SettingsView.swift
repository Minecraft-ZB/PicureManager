import PictureManagerCore
import SwiftUI

/// Tab 2: Cupertino Dark Mode Settings page covering account auth & quota, Keychain `-34018`
/// fallback notice, local sync & maintenance, D2-A timeout auto-clear, AI deep search profiles,
/// multi-image-host configuration, D5-A update check, and iOS usage tips.
public struct SettingsView: View {
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var toastCenter: PMToastCenter

    // MARK: - Local Reactive State

    @State private var isKeychainFallback = false
    @State private var isProtectedVaultFallback = false
    @State private var diskCacheStats = DiskMediaCacheStats()
    @State private var isClearingDiskCache = false
    @State private var isCleaningTempAlbum = false
    @State private var isResettingSendStats = false
    #if !PM_APP_STORE
    @State private var isCheckingUpdate = false
    #endif

    // D2-A Auto-Clear Settings
    @State private var autoClearEnabled = true
    @State private var autoClearSeconds = AutoClearTimeoutPreset.defaultSeconds
    @State private var showCustomTimeoutEditor = false
    @State private var customTimeoutText = ""

    // AI Profiles & Image Host Profiles
    @State private var aiProfiles: [AISearchProfile] = [.defaultBuiltin]
    @State private var activeAIProfileId: String = AISearchProfile.builtinGeminiWebId
    @State private var imageHostProfiles: [ImageHostProfile] = [.defaultSelfHosted]
    @State private var activeImageHostId: String = ImageHostProfile.defaultSelfHostedId

    // Confirmation Dialogs / Alerts
    @State private var showLogoutConfirm = false
    @State private var showResetStatsConfirm = false
    @State private var showClearCacheConfirm = false
    @State private var pendingDeleteAIProfile: AISearchProfile?
    @State private var pendingDeleteImageHost: ImageHostProfile?

    public init() {}

    public var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                headerSection
                accountSection
                maintenanceSection
                autoClearSection
                aiProfilesSection
                imageHostSection
                versionUpdateSection
                usageTipsSection
            }
            .padding(.horizontal, PMSpacing.pageHorizontal)
            .padding(.top, 12)
            .padding(.bottom, PMSpacing.dockHeight + 36)
        }
        .background(PMColor.bgCanvas.ignoresSafeArea())
        .refreshable {
            await refreshAllSettings(includeCloud: true)
        }
        .task {
            await refreshAllSettings(includeCloud: false)
        }
        .onChange(of: appState.aiProfileChangedToken) { _ in
            Task { await loadAIProfiles() }
        }
        .onChange(of: appState.imageHostChangedToken) { _ in
            Task { await loadImageHostProfiles() }
        }
        .onChange(of: appState.isConfigured) { _ in
            Task { await refreshLocalStatus() }
        }
        .onChange(of: appState.preferences) { newPrefs in
            syncAutoClearState(from: newPrefs)
        }
        .alert("退出 / 切换当前账号？", isPresented: $showLogoutConfirm) {
            Button("取消", role: .cancel) {}
            Button("确认退出", role: .destructive) {
                Task { await performLogout() }
            }
        } message: {
            Text("将清除本机登录令牌、已选目录筛选及本地同步去重缓存（不影响云端图库数据），退出后可切换其他邮箱或口令登录。")
        }
        .alert("重置发图频次统计", isPresented: $showResetStatsConfirm) {
            Button("取消", role: .cancel) {}
            Button("确认重置", role: .destructive) {
                Task { await performResetSendStats() }
            }
        } message: {
            Text("将清空全部图片的发送次数与近期常用加权（不影响原图、标签和 ⭐ 收藏置顶），确定重置吗？")
        }
        .alert("清空本地图片缓存", isPresented: $showClearCacheConfirm) {
            Button("取消", role: .cancel) {}
            Button("确认清空", role: .destructive) {
                Task { await performClearDiskCache() }
            }
        } message: {
            Text("将清空本地缩略图、2048px 预览图及临时发送缓存（当前占 \(ByteFormatters.formatBytes(diskCacheStats.diskBytes))），云端原图与手机相册均不受影响。")
        }
        .alert(
            "删除 AI 搜图方案",
            isPresented: Binding(
                get: { pendingDeleteAIProfile != nil },
                set: { if !$0 { pendingDeleteAIProfile = nil } }
            )
        ) {
            Button("取消", role: .cancel) {
                pendingDeleteAIProfile = nil
            }
            Button("删除", role: .destructive) {
                if let target = pendingDeleteAIProfile {
                    pendingDeleteAIProfile = nil
                    Task { await deleteAIProfile(target) }
                }
            }
        } message: {
            Text("确定删除「\(pendingDeleteAIProfile?.name ?? "")」吗？")
        }
        .alert(
            "删除图床配置",
            isPresented: Binding(
                get: { pendingDeleteImageHost != nil },
                set: { if !$0 { pendingDeleteImageHost = nil } }
            )
        ) {
            Button("取消", role: .cancel) {
                pendingDeleteImageHost = nil
            }
            Button("删除", role: .destructive) {
                if let target = pendingDeleteImageHost {
                    pendingDeleteImageHost = nil
                    Task { await deleteImageHost(target) }
                }
            }
        } message: {
            Text("确定删除「\(pendingDeleteImageHost?.name ?? "")」吗？已保存于 Keychain 的该图床凭据将一并清除。")
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("设置")
                .font(PMFont.pageTitle)
                .foregroundStyle(PMColor.textPrimary)
            Text("账号连接 · 本地同步 · AI 深搜方案 · 多图床管理")
                .font(PMFont.subtitle)
                .foregroundStyle(PMColor.textSecondary)
        }
        .padding(.top, 8)
    }

    // MARK: - Section 1: Account & Cloud Connection Card

    private var resolvedEmail: String {
        let profileEmail = appState.currentProfile?.email.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !profileEmail.isEmpty {
            return profileEmail
        }
        return appState.preferences.userEmail.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var resolvedIsOwner: Bool {
        appState.currentProfile?.isOwner ?? appState.preferences.userIsOwner
    }

    private var identityBadgeText: String {
        if !appState.isConfigured {
            return "未登录"
        }
        if appState.isStaff {
            return "🎧 客服只读口令"
        }
        if !resolvedEmail.isEmpty {
            return resolvedIsOwner ? "👑 主管理员邮箱" : "📧 邮箱账号"
        }
        return resolvedIsOwner ? "👑 管理员口令" : "🔑 口令登录"
    }

    private var identityBadgeColor: Color {
        if !appState.isConfigured {
            return PMColor.textSecondary
        }
        if appState.isStaff {
            return PMColor.accentOrange
        }
        if !resolvedEmail.isEmpty {
            return PMColor.accentGreen
        }
        return PMColor.accentTeal
    }

    private var accountSummaryText: String {
        if !appState.isConfigured {
            return "尚未登录独立图库账号（支持邮箱登录、邀请码注册或访问口令）"
        }
        let itemCountNote: String
        if let profile = appState.currentProfile {
            itemCountNote = " · \(profile.totalItems) 张"
        } else if let stats = appState.stats {
            itemCountNote = " · \(stats.totalActive) 张"
        } else {
            itemCountNote = ""
        }

        if appState.isStaff {
            return "当前为客服只读口令模式\(itemCountNote) · 已隔离私密相册与删改权限"
        }
        if resolvedEmail.isEmpty {
            if resolvedIsOwner {
                return "主管理员图库已连接\(itemCountNote) · 建议绑定邮箱免输长口令"
            }
            return "已通过访问口令连接图库\(itemCountNote)"
        }
        let rolePrefix = resolvedIsOwner ? "👑 主管理员" : "📁 独立图库"
        return "\(rolePrefix)：\(resolvedEmail)\(itemCountNote)"
    }

    private var accountSummaryColor: Color {
        if !appState.isConfigured {
            return PMColor.textSlate
        }
        if appState.isStaff {
            return PMColor.accentOrange
        }
        return resolvedEmail.isEmpty ? Color(hex: 0xFDE68A) : Color(hex: 0x6EE7B7)
    }

    private var connectionStatusLine: (text: String, color: Color) {
        if !appState.isConfigured {
            if appState.serverURL.isEmpty {
                return ("先填写服务器地址，再用邮箱登录或输入邀请码注册", PMColor.textSecondary)
            }
            return ("已保存地址：\(appState.serverURL) · 请点击邮箱登录或邀请码注册", PMColor.accentTeal)
        }
        if appState.isRefreshingAccount && appState.stats == nil {
            return ("正在同步云端图库与配额信息...", PMColor.accentBlue)
        }
        if let stats = appState.stats {
            let privNote: String
            if appState.isStaff {
                privNote = "（客服只读）"
            } else if stats.canAccessPrivate && stats.privateActive > 0 {
                privNote = "，私密 \(stats.privateActive) 张"
            } else {
                privNote = ""
            }
            let uploadNote = stats.uploadLibraryCount > 0
                ? " · 上传(\(stats.uploadLibraryCount)库)"
                : " · 未选上传库"
            let quotaNote: String
            if stats.quotaMaxBytes > 0 {
                let usedLabel = ByteFormatters.formatBytes(stats.usedBytes)
                let maxLabel = ByteFormatters.formatBytes(stats.quotaMaxBytes)
                quotaNote = " · 配额 \(usedLabel)/\(maxLabel)"
            } else if stats.quotaMaxItems > 0 {
                quotaNote = " · 配额 \(stats.totalActive)/\(stats.quotaMaxItems)项"
            } else {
                quotaNote = ""
            }
            return (
                "✅ 使用 \(stats.enabledLibraryCount)/\(stats.totalLibraryCount) 库（\(stats.sampleActive)张\(privNote)）\(uploadNote)\(quotaNote)",
                PMColor.accentGreen
            )
        }
        if let err = appState.lastAccountError, !err.isEmpty {
            return ("连接提示：\(err)", PMColor.accentOrange)
        }
        return ("已配置服务器：\(appState.serverURL)", PMColor.textSecondary)
    }

    private var accountSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            PMSectionHeader("账号与云端连接")

            PMDarkCard(horizontalPadding: 16, verticalPadding: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    // Header row: title + identity badge + server config entry
                    HStack(spacing: 8) {
                        Text("独立图库账号")
                            .font(PMFont.rowTitle)
                            .foregroundStyle(PMColor.textPrimary)

                        PMBadge(
                            text: identityBadgeText,
                            foregroundColor: identityBadgeColor,
                            backgroundColor: identityBadgeColor.opacity(0.16),
                            borderColor: identityBadgeColor.opacity(0.4)
                        )

                        Spacer(minLength: 0)

                        Button {
                            PMHaptics.selection()
                            router.present(.serverConfig)
                        } label: {
                            Text("服务器/口令 ›")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(PMColor.accentBlue)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .fill(PMColor.surfaceInset)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .strokeBorder(PMColor.divider, lineWidth: 1)
                                )
                        }
                        .buttonStyle(PMPressableButtonStyle(scaleDown: 0.95))
                    }

                    Text(accountSummaryText)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(accountSummaryColor)
                        .fixedSize(horizontal: false, vertical: true)

                    // Quota bar if quota information is present
                    if let quota = quotaProgressInfo {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("云端空间配额")
                                    .font(PMFont.caption)
                                    .foregroundStyle(PMColor.textSecondary)
                                Spacer(minLength: 0)
                                Text(quota.label)
                                    .font(PMFont.caption.monospacedDigit())
                                    .foregroundStyle(quota.fraction >= 0.9 ? PMColor.accentOrange : PMColor.textSoftWhite)
                            }
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule()
                                        .fill(PMColor.divider)
                                    Capsule()
                                        .fill(quota.fraction >= 0.9 ? PMColor.accentOrange : PMColor.accentBlue)
                                        .frame(width: max(4, geo.size.width * CGFloat(min(1.0, max(0.0, quota.fraction)))))
                                }
                            }
                            .frame(height: 5)
                        }
                        .padding(10)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(PMColor.surfaceInset)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(PMColor.divider, lineWidth: 1)
                        )
                    }

                    // Three-state action buttons
                    accountActionButtons

                    // Cloud connection & server status footer
                    let status = connectionStatusLine
                    HStack(alignment: .top, spacing: 6) {
                        Text(status.text)
                            .font(PMFont.caption)
                            .foregroundStyle(status.color)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        if appState.isRefreshingAccount {
                            ProgressView()
                                .tint(PMColor.accentBlue)
                                .scaleEffect(0.75)
                        }
                    }
                    .padding(.top, 2)
                }
            }

            if isKeychainFallback {
                keychainFallbackBanner
                    .padding(.top, 10)
            }
        }
    }

    private var quotaProgressInfo: (fraction: Double, label: String)? {
        let usedBytes = appState.stats?.usedBytes ?? appState.currentProfile?.usedBytes ?? 0
        let maxBytes = appState.stats?.quotaMaxBytes ?? appState.currentProfile?.quotaMaxBytes ?? 0
        if maxBytes > 0 {
            let ratio = Double(max(0, usedBytes)) / Double(maxBytes)
            let label = "\(ByteFormatters.formatBytes(usedBytes)) / \(ByteFormatters.formatBytes(maxBytes))"
            return (ratio, label)
        }
        let totalItems = appState.stats?.totalActive ?? appState.currentProfile?.totalItems ?? 0
        let maxItems = appState.stats?.quotaMaxItems ?? appState.currentProfile?.quotaMaxItems ?? 0
        if maxItems > 0 {
            let ratio = Double(max(0, totalItems)) / Double(maxItems)
            return (ratio, "\(totalItems) / \(maxItems) 项")
        }
        return nil
    }

    @ViewBuilder
    private var accountActionButtons: some View {
        if !appState.isConfigured {
            // State 1: Not logged in
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    PMFilledButton(
                        "📧 邮箱登录",
                        backgroundColor: Color(hex: 0x0284C7),
                        borderColor: Color(hex: 0x38BDF8),
                        height: 41
                    ) {
                        router.present(.authLogin)
                    }
                    PMFilledButton(
                        "✨ 邀请码注册",
                        backgroundColor: Color(hex: 0x059669),
                        borderColor: Color(hex: 0x34D399),
                        height: 41
                    ) {
                        router.present(.authRegister)
                    }
                }
                PMFilledButton(
                    "🔧 修改服务器地址 / 口令登录",
                    backgroundColor: PMColor.secondaryButtonFill,
                    foregroundColor: PMColor.textSoftWhite,
                    borderColor: PMColor.secondaryButtonBorder,
                    height: 38
                ) {
                    router.present(.serverConfig)
                }
            }
        } else if appState.isStaff {
            // Staff read-only token state
            HStack(spacing: 8) {
                PMFilledButton(
                    "🔧 服务器配置",
                    backgroundColor: PMColor.secondaryButtonFill,
                    foregroundColor: PMColor.textSoftWhite,
                    borderColor: PMColor.secondaryButtonBorder,
                    height: 41
                ) {
                    router.present(.serverConfig)
                }
                PMFilledButton(
                    "🔄 切换 / 退出",
                    backgroundColor: Color(hex: 0x334155),
                    borderColor: Color(hex: 0x64748B),
                    height: 41
                ) {
                    showLogoutConfirm = true
                }
            }
        } else if resolvedEmail.isEmpty {
            // State 2: Token login without bound email
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    PMFilledButton(
                        "📧 绑定主邮箱",
                        backgroundColor: Color(hex: 0x0284C7),
                        borderColor: Color(hex: 0x38BDF8),
                        height: 41
                    ) {
                        router.present(.authBindEmail)
                    }
                    if resolvedIsOwner {
                        PMFilledButton(
                            "🎟️ 生成邀请码",
                            backgroundColor: Color(hex: 0x7C3AED),
                            borderColor: Color(hex: 0xA78BFA),
                            height: 41
                        ) {
                            router.present(.inviteGenerator)
                        }
                    }
                }
                HStack(spacing: 8) {
                    PMFilledButton(
                        "🔧 服务器配置",
                        backgroundColor: PMColor.secondaryButtonFill,
                        foregroundColor: PMColor.textSoftWhite,
                        borderColor: PMColor.secondaryButtonBorder,
                        height: 38
                    ) {
                        router.present(.serverConfig)
                    }
                    PMFilledButton(
                        "🔄 切换 / 退出",
                        backgroundColor: Color(hex: 0x334155),
                        borderColor: Color(hex: 0x64748B),
                        height: 38
                    ) {
                        showLogoutConfirm = true
                    }
                }
            }
        } else {
            // State 3: Logged in with bound email
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    if resolvedIsOwner {
                        PMFilledButton(
                            "🎟️ 生成邀请码",
                            backgroundColor: Color(hex: 0x7C3AED),
                            borderColor: Color(hex: 0xA78BFA),
                            height: 41
                        ) {
                            router.present(.inviteGenerator)
                        }
                    }
                    PMFilledButton(
                        "📧 修改邮箱",
                        backgroundColor: Color(hex: 0x1D4ED8),
                        borderColor: Color(hex: 0x60A5FA),
                        height: 41
                    ) {
                        router.present(.authBindEmail)
                    }
                }
                HStack(spacing: 8) {
                    PMFilledButton(
                        "🔧 服务器配置",
                        backgroundColor: PMColor.secondaryButtonFill,
                        foregroundColor: PMColor.textSoftWhite,
                        borderColor: PMColor.secondaryButtonBorder,
                        height: 38
                    ) {
                        router.present(.serverConfig)
                    }
                    PMFilledButton(
                        "🔄 切换 / 退出",
                        backgroundColor: Color(hex: 0x334155),
                        borderColor: Color(hex: 0x64748B),
                        height: 38
                    ) {
                        showLogoutConfirm = true
                    }
                }
            }
        }
    }

    private var keychainFallbackBanner: some View {
        PMDarkCard(
            horizontalPadding: 14,
            verticalPadding: 12,
            cornerRadius: PMRadius.album,
            fillColor: Color(hex: 0x2B1E08),
            borderColor: PMColor.accentOrange.opacity(0.65)
        ) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    #if PM_APP_STORE
                    Text(
                        isProtectedVaultFallback
                            ? "⚠️ 本地安全存储保护模式"
                            : "⚠️ 键盘共享存储受限提示"
                    )
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Color(hex: 0xFFD60A))
                    #else
                    Text(
                        isProtectedVaultFallback
                            ? "⚠️ 本地加密保险库降级保护（Keychain -34018）"
                            : "⚠️ 键盘扩展共享凭据降级（Keychain -34018）"
                    )
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Color(hex: 0xFFD60A))
                    #endif
                }
                #if PM_APP_STORE
                Text(
                    isProtectedVaultFallback
                        ? "系统钥匙串访问暂不可用，登录凭据已自动切换至应用沙盒加密存储安全保存（主应用所有功能正常，重启不掉登录）。如需恢复系统钥匙串同步，请尝试重启设备或重新安装应用。"
                        : "系统共享存储访问暂不可用，账号凭据已安全保存至主应用私有钥匙串（主应用所有功能正常）。如需「趣宝宝找图键盘」自动共享登录状态，请确认已在系统设置中启用该键盘并开启「允许完全访问」。"
                )
                .font(PMFont.caption)
                .foregroundStyle(Color(hex: 0xFDE68A))
                .fixedSize(horizontal: false, vertical: true)
                #else
                Text(
                    isProtectedVaultFallback
                        ? "检测到当前未签名/免签环境缺少 Keychain 权限，登录凭据已自动切换至沙盒 AES-256-GCM 加密保险库安全持久化（主 App 所有功能正常，重启不掉登录）。如需原生共享 Keychain，请使用包含相同 App Group（\(container.appGroupIdentifier)）的证书签名。"
                        : "检测到当前签名缺少共享 Keychain / App Group 权限，账号凭据已安全回退至主 App 私有 Keychain（主 App 所有功能正常）。如需「趣宝宝找图键盘」在微信内自动共享登录状态，请使用包含相同 App Group（\(container.appGroupIdentifier)）的证书重新签名主 App 与键盘扩展。"
                )
                .font(PMFont.caption)
                .foregroundStyle(Color(hex: 0xFDE68A))
                .fixedSize(horizontal: false, vertical: true)
                #endif
            }
        }
    }

    // MARK: - Section 2: Library, Sync & Data Maintenance Card

    private var syncButtonTitle: String {
        let prefs = appState.preferences
        let whitelistCount = prefs.syncWhitelistFolders.filter { !MediaFormatSets.isExcludedFolderName($0) }.count
        var types: [String] = []
        if prefs.syncImagesEnabled && !prefs.syncImageFormats.isEmpty { types.append("图") }
        if prefs.syncGifEnabled { types.append("GIF") }
        if prefs.syncVideoEnabled && !prefs.syncVideoFormats.isEmpty { types.append("视频") }
        let typeTag = types.isEmpty ? "未选格式" : types.joined(separator: "/")

        if whitelistCount == 0 {
            return "🔄 本地相册同步中心（\(typeTag)）"
        }
        let modeTag = prefs.autoSyncEnabled ? "自动" : "手动"
        return "🔄 本地相册同步中心（\(whitelistCount)相册 · \(typeTag) · \(modeTag)）"
    }

    private var maintenanceSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            PMSectionHeader("图库、同步与数据维护")

            PMDarkCard(horizontalPadding: 14, verticalPadding: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    // 1. Local Album Sync Center
                    PMFilledButton(
                        syncButtonTitle,
                        backgroundColor: Color(hex: 0x0D7A5F),
                        borderColor: PMColor.accentGreen,
                        height: 46
                    ) {
                        router.present(.syncCenter)
                    }

                    // Inline live sync progress dashboard
                    SyncProgressCardView(progress: appState.syncProgress, alwaysVisible: false) {
                        appState.stopSync()
                    }

                    // 2. 30-day Trash (hidden for read-only staff role)
                    if !appState.isStaff {
                        let tc = appState.trashCount
                        PMFilledButton(
                            tc > 0 ? "🗑️ 30 天回收站 (\(tc))" : "🗑️ 30 天回收站 (0)",
                            backgroundColor: tc > 0 ? PMColor.trashAmberBg : PMColor.secondaryButtonFill,
                            foregroundColor: PMColor.textSoftWhite,
                            borderColor: tc > 0 ? PMColor.trashAmberBorder : PMColor.secondaryButtonBorder,
                            height: 44
                        ) {
                            if !appState.isConfigured {
                                toastCenter.showWarning("请先配置并登录账号后再查看回收站")
                            } else {
                                router.present(.trash)
                            }
                        }
                    }

                    // 3. Cleanup Temp Send Album (D4-A)
                    PMFilledButton(
                        "🧹 清理临时发图相册 (\(appState.tempSendCount))",
                        backgroundColor: appState.tempSendCount > 0 ? Color(hex: 0x16293B) : PMColor.secondaryButtonFill,
                        foregroundColor: appState.tempSendCount > 0 ? PMColor.accentTeal : PMColor.textSoftWhite,
                        borderColor: appState.tempSendCount > 0 ? PMColor.accentBlue.opacity(0.6) : PMColor.secondaryButtonBorder,
                        height: 44,
                        isLoading: isCleaningTempAlbum
                    ) {
                        Task { await performCleanupTempSendAlbum() }
                    }

                    // 4. Reset Send Frequency Stats
                    PMFilledButton(
                        "📊 重置发图频次统计",
                        backgroundColor: PMColor.secondaryButtonFill,
                        foregroundColor: PMColor.textSoftWhite,
                        borderColor: PMColor.secondaryButtonBorder,
                        height: 44,
                        isLoading: isResettingSendStats
                    ) {
                        if !appState.isConfigured {
                            toastCenter.showWarning("请先配置并登录服务器")
                        } else if appState.isStaff {
                            toastCenter.showWarning("当前为客服只读模式，无法重置统计")
                        } else {
                            showResetStatsConfirm = true
                        }
                    }

                    // 5. Clear Local Disk Media Cache
                    Button {
                        PMHaptics.selection()
                        if diskCacheStats.diskBytes == 0 && diskCacheStats.memoryBytes == 0 {
                            toastCenter.show("本地图片缓存当前已为空")
                        } else {
                            showClearCacheConfirm = true
                        }
                    } label: {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("🧹 清空本地图片缓存")
                                    .font(PMFont.button)
                                    .foregroundStyle(PMColor.textSoftWhite)
                                Text(diskCacheSubtitle)
                                    .font(PMFont.caption.monospacedDigit())
                                    .foregroundStyle(PMColor.textSecondary)
                            }
                            Spacer(minLength: 0)
                            if isClearingDiskCache {
                                ProgressView()
                                    .tint(PMColor.accentBlue)
                                    .scaleEffect(0.85)
                            } else {
                                Text(ByteFormatters.formatBytes(diskCacheStats.diskBytes))
                                    .font(.system(size: 12.5, weight: .bold).monospacedDigit())
                                    .foregroundStyle(diskCacheStats.diskBytes > 0 ? PMColor.accentTeal : PMColor.textMuted)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(
                            RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                                .fill(PMColor.secondaryButtonFill)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                                .strokeBorder(PMColor.secondaryButtonBorder, lineWidth: 1)
                        )
                    }
                    .buttonStyle(PMPressableButtonStyle())
                    .disabled(isClearingDiskCache)
                }
            }
        }
    }

    private var diskCacheSubtitle: String {
        let disk = ByteFormatters.formatBytes(diskCacheStats.diskBytes)
        let files = diskCacheStats.diskFileCount
        if files > 0 {
            return "磁盘缓存 \(disk)（\(files) 个文件）· 含缩略图与预览图"
        }
        return "磁盘缓存 0B · 一键释放本地缩略图与预览缓存"
    }

    // MARK: - Section 3: Auto-Clear Search Settings Card (D2-A)

    private var presetTimeoutValues: Set<Int> {
        Set([5, 10, 30, 60, 180])
    }

    private var isCustomTimeoutActive: Bool {
        !presetTimeoutValues.contains(autoClearSeconds)
    }

    private var autoClearSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            PMSectionHeader("搜图自动清空设置")

            PMDarkCard(horizontalPadding: 14, verticalPadding: 10) {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle(isOn: Binding(
                        get: { autoClearEnabled },
                        set: { newValue in
                            PMHaptics.selection()
                            withAnimation(newValue ? PMAnimation.sectionExpand : PMAnimation.sectionCollapse) {
                                autoClearEnabled = newValue
                                if !newValue {
                                    showCustomTimeoutEditor = false
                                }
                            }
                            Task { await persistAutoClearMaster(newValue) }
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("切后台 / 收起超时自动清空")
                                .font(PMFont.rowTitle)
                                .foregroundStyle(PMColor.textPrimary)
                            Text("离开 App 或收起工作台超过设定时长后，再次返回自动清框")
                                .font(PMFont.caption)
                                .foregroundStyle(PMColor.textSecondary)
                        }
                    }
                    .tint(PMColor.accentGreen)
                    .padding(.vertical, 4)

                    if autoClearEnabled {
                        PMNestedSubGroup(accentColor: PMColor.accentBlue) {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    Text("切后台 / 收起后保留时长")
                                        .font(.system(size: 12.5, weight: .bold))
                                        .foregroundStyle(PMColor.textSecondary)
                                    Spacer(minLength: 0)
                                    Text("当前：\(AutoClearTimeoutPreset.formatSeconds(autoClearSeconds))")
                                        .font(.system(size: 12, weight: .bold).monospacedDigit())
                                        .foregroundStyle(PMColor.accentBlue)
                                }

                                // 6-slot 3x2 timeout preset grid
                                let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 3)
                                LazyVGrid(columns: columns, spacing: 8) {
                                    ForEach(AutoClearTimeoutPreset.allCases) { preset in
                                        timeoutPresetButton(for: preset)
                                    }
                                }

                                if showCustomTimeoutEditor {
                                    customTimeoutInputRow
                                        .transition(.opacity.combined(with: .move(edge: .top)))
                                }
                            }
                            .padding(.vertical, 6)
                        }
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }

                    Text("说明：受 iOS 系统沙盒限制，不支持跨应用无障碍读取微信窗口或聊天标题；自动清框严格按切后台 / 收起时长触发。")
                        .font(PMFont.caption)
                        .foregroundStyle(PMColor.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }
            }
        }
    }

    private func timeoutPresetButton(for preset: AutoClearTimeoutPreset) -> some View {
        let isCustom = (preset == .custom)
        let isSelected = isCustom ? isCustomTimeoutActive : (autoClearSeconds == preset.rawValue)
        let title: String
        if isCustom {
            title = isCustomTimeoutActive ? "自定义 \(autoClearSeconds)s" : "自定义"
        } else {
            title = preset.label
        }

        let fillColor: Color
        let borderColor: Color
        let textColor: Color
        if isCustom {
            fillColor = isSelected ? Color(hex: 0x1D8F4E) : Color(hex: 0x142238)
            borderColor = isSelected ? PMColor.accentGreen : PMColor.accentBlue
            textColor = isSelected ? .white : PMColor.accentBlue
        } else {
            fillColor = isSelected ? PMColor.accentBlue : Color(hex: 0x1B1E28)
            borderColor = isSelected ? Color(hex: 0x5AC8FA) : PMColor.divider
            textColor = isSelected ? .white : Color(hex: 0xD1D1D6)
        }

        return Button {
            PMHaptics.selection()
            if isCustom {
                withAnimation(PMAnimation.sectionExpand) {
                    customTimeoutText = "\(autoClearSeconds)"
                    showCustomTimeoutEditor.toggle()
                }
            } else {
                withAnimation(PMAnimation.sectionCollapse) {
                    showCustomTimeoutEditor = false
                }
                autoClearSeconds = preset.rawValue
                Task { await persistAutoClearSeconds(preset.rawValue, label: preset.label) }
            }
        } label: {
            Text(title)
                .font(.system(size: 12.5, weight: (isSelected || isCustom) ? .bold : .regular))
                .foregroundStyle(textColor)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .padding(.horizontal, 6)
                .background(
                    RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                        .fill(fillColor)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                        .strokeBorder(borderColor, lineWidth: 1)
                )
        }
        .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))
    }

    private var customTimeoutInputRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("输入自定义秒数（\(AutoClearTimeoutPreset.minSeconds) ~ \(AutoClearTimeoutPreset.maxSeconds) 秒）")
                .font(PMFont.caption)
                .foregroundStyle(PMColor.textSecondary)

            HStack(spacing: 8) {
                PMDarkTextField(
                    "如 45",
                    text: $customTimeoutText,
                    keyboardType: .numberPad,
                    submitLabel: .done,
                    showsClearButton: true,
                    onSubmit: applyCustomTimeoutInput
                )

                Text("秒")
                    .font(PMFont.bodyMedium)
                    .foregroundStyle(PMColor.textSecondary)

                Button {
                    applyCustomTimeoutInput()
                } label: {
                    Text("保存")
                        .font(PMFont.buttonCompact)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .frame(height: 40)
                        .background(
                            RoundedRectangle(cornerRadius: PMRadius.input, style: .continuous)
                                .fill(PMColor.accentGreen)
                        )
                }
                .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(PMColor.bgCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(PMColor.accentBlue.opacity(0.45), lineWidth: 1)
        )
    }

    // MARK: - Section 4: AI Deep Search Profiles Card

    private var activeAIProfile: AISearchProfile {
        aiProfiles.first { $0.id == activeAIProfileId } ?? aiProfiles.first ?? .defaultBuiltin
    }

    private var aiProfilesSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            PMSectionHeader("✨ AI 深度搜图方案")

            PMDarkCard(horizontalPadding: 14, verticalPadding: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .center, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("自然语言兜底搜图")
                                .font(PMFont.rowTitle)
                                .foregroundStyle(PMColor.textPrimary)
                            Text("当前默认：\(activeAIProfile.name)")
                                .font(PMFont.caption)
                                .foregroundStyle(Color(hex: 0xA5B4FC))
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)

                        Button {
                            PMHaptics.selection()
                            router.present(.aiProfileEditor(profile: nil))
                        } label: {
                            Text("＋ 新增方案")
                                .font(.system(size: 12.5, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(Color(hex: 0x4F46E5))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(Color(hex: 0x818CF8), lineWidth: 1)
                                )
                        }
                        .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))
                    }

                    Text("支持方案一（自定义 OpenAI 兼容 API）与方案二（新加坡免费 Gemini Web），可命名保存多套，点击切换默认方案，左滑可删除（保底留 1 套）。")
                        .font(PMFont.caption)
                        .foregroundStyle(PMColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    VStack(spacing: 8) {
                        let canDelete = aiProfiles.count > 1
                        ForEach(aiProfiles) { profile in
                            let isSelected = profile.id == activeAIProfile.id
                            SettingsSwipeDeleteRow(canDelete: canDelete) {
                                pendingDeleteAIProfile = profile
                            } content: {
                                aiProfileRow(profile: profile, isSelected: isSelected)
                            }
                        }
                    }
                }
            }
        }
    }

    private func aiProfileRow(profile: AISearchProfile, isSelected: Bool) -> some View {
        HStack(spacing: 10) {
            Button {
                PMHaptics.selection()
                if !isSelected {
                    Task { await selectAIProfile(profile) }
                }
            } label: {
                HStack(spacing: 10) {
                    ZStack {
                        Circle()
                            .fill(isSelected ? Color(hex: 0x6366F1) : Color.clear)
                            .overlay(
                                Circle()
                                    .strokeBorder(
                                        isSelected ? Color(hex: 0xA5B4FC) : PMColor.textTertiary,
                                        lineWidth: 1.5
                                    )
                            )
                        if isSelected {
                            Text("✓")
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundStyle(.white)
                        }
                    }
                    .frame(width: 22, height: 22)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(profile.name)
                                .font(.system(size: 13.5, weight: .bold))
                                .foregroundStyle(isSelected ? .white : PMColor.textPrimary)
                                .lineLimit(1)

                            PMBadge(
                                text: profile.provider.badgeLabel,
                                foregroundColor: profile.isCustomAPI ? Color(hex: 0x93C5FD) : Color(hex: 0x6EE7B7),
                                backgroundColor: profile.isCustomAPI ? Color(hex: 0x172554) : Color(hex: 0x064E3B),
                                borderColor: profile.isCustomAPI ? Color(hex: 0x3B82F6) : Color(hex: 0x10B981)
                            )
                        }

                        Text(profile.subtitle())
                            .font(PMFont.caption)
                            .foregroundStyle(isSelected ? Color(hex: 0xC7D2FE) : PMColor.textSecondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                PMHaptics.selection()
                router.present(.aiProfileEditor(profile: profile))
            } label: {
                Text("编辑")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Color(hex: 0xE0E7FF))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color(hex: 0x252836))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(Color(hex: 0x3E445B), lineWidth: 1)
                    )
            }
            .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                .fill(isSelected ? Color(hex: 0x1D1B3A) : PMColor.surfaceInset)
        )
        .overlay(
            RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                .strokeBorder(isSelected ? Color(hex: 0x818CF8) : PMColor.divider, lineWidth: 1)
        )
        .contextMenu {
            Button("设为默认方案") {
                Task { await selectAIProfile(profile) }
            }
            Button("编辑方案") {
                router.present(.aiProfileEditor(profile: profile))
            }
            if aiProfiles.count > 1 {
                Button("删除方案", role: .destructive) {
                    pendingDeleteAIProfile = profile
                }
            }
        }
    }

    // MARK: - Section 5: Image Host Profiles & External Link Manager Card

    private var imageHostSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            PMSectionHeader("🌐 图床配置与外链管理")

            PMDarkCard(horizontalPadding: 14, verticalPadding: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .center, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("🌐 多图床引擎（支持 9 类渠道）")
                                .font(PMFont.rowTitle)
                                .foregroundStyle(PMColor.textPrimary)
                            Text("点击切换默认出链图床，凭据隔离存于 Keychain，左滑可删除自定义图床")
                                .font(PMFont.caption)
                                .foregroundStyle(PMColor.textSecondary)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 0)

                        Button {
                            PMHaptics.selection()
                            router.present(.imageHostProfileEditor(profile: nil))
                        } label: {
                            Text("＋ 添加")
                                .font(.system(size: 12.5, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(Color(hex: 0x4F46E5))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(Color(hex: 0x818CF8), lineWidth: 1)
                                )
                        }
                        .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))
                    }

                    if imageHostProfiles.isEmpty {
                        Text("未配置图床")
                            .font(PMFont.subtitle)
                            .foregroundStyle(PMColor.textTertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(
                                RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                                    .fill(PMColor.surfaceInset)
                            )
                    } else {
                        VStack(spacing: 8) {
                            ForEach(imageHostProfiles) { profile in
                                let isSelected = profile.id == activeImageHostId
                                let isBuiltIn = profile.id == ImageHostProfile.defaultSelfHostedId
                                let canDelete = !isBuiltIn && imageHostProfiles.count > 1

                                SettingsSwipeDeleteRow(canDelete: canDelete) {
                                    pendingDeleteImageHost = profile
                                } content: {
                                    imageHostRow(
                                        profile: profile,
                                        isSelected: isSelected,
                                        isBuiltIn: isBuiltIn
                                    )
                                }
                            }
                        }
                    }

                    PMFilledButton(
                        "🔗 图床外链管理",
                        backgroundColor: Color(hex: 0x1D1B38),
                        foregroundColor: Color(hex: 0xE0E7FF),
                        borderColor: Color(hex: 0x6366F1),
                        height: 44
                    ) {
                        router.present(.imageHostManage)
                    }
                }
            }
        }
    }

    private func imageHostRow(profile: ImageHostProfile, isSelected: Bool, isBuiltIn: Bool) -> some View {
        HStack(spacing: 10) {
            Button {
                PMHaptics.selection()
                if !isSelected {
                    Task { await selectImageHost(profile) }
                }
            } label: {
                HStack(spacing: 10) {
                    ZStack {
                        Circle()
                            .fill(isSelected ? Color(hex: 0x6366F1) : Color.clear)
                            .overlay(
                                Circle()
                                    .strokeBorder(
                                        isSelected ? Color(hex: 0xA5B4FC) : PMColor.textTertiary,
                                        lineWidth: 1.5
                                    )
                            )
                        if isSelected {
                            Text("✓")
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundStyle(.white)
                        }
                    }
                    .frame(width: 22, height: 22)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            Text(profile.name.isEmpty ? profile.type.label : profile.name)
                                .font(.system(size: 13.5, weight: .bold))
                                .foregroundStyle(isSelected ? .white : PMColor.textPrimary)
                                .lineLimit(1)

                            PMBadge(
                                text: profile.type.shortLabel,
                                foregroundColor: Color(hex: 0x93C5FD),
                                backgroundColor: Color(hex: 0x172554),
                                borderColor: Color(hex: 0x3B82F6)
                            )

                            if isBuiltIn {
                                PMBadge(
                                    text: "内置",
                                    foregroundColor: Color(hex: 0xCBD5E1),
                                    backgroundColor: Color(hex: 0x1E293B),
                                    borderColor: Color(hex: 0x475569)
                                )
                            }

                            if isSelected {
                                PMBadge(
                                    text: "默认",
                                    foregroundColor: Color(hex: 0x6EE7B7),
                                    backgroundColor: Color(hex: 0x064E3B),
                                    borderColor: Color(hex: 0x10B981)
                                )
                            }
                        }

                        Text(profile.subtitle().isEmpty ? profile.type.label : profile.subtitle())
                            .font(PMFont.caption)
                            .foregroundStyle(isSelected ? Color(hex: 0xC7D2FE) : PMColor.textSecondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                PMHaptics.selection()
                router.present(.imageHostProfileEditor(profile: profile))
            } label: {
                Text("编辑")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Color(hex: 0xE0E7FF))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color(hex: 0x252836))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(Color(hex: 0x3E445B), lineWidth: 1)
                    )
            }
            .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                .fill(isSelected ? Color(hex: 0x1D1B3A) : PMColor.surfaceInset)
        )
        .overlay(
            RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                .strokeBorder(isSelected ? Color(hex: 0x818CF8) : PMColor.divider, lineWidth: 1)
        )
        .contextMenu {
            Button("设为默认图床") {
                Task { await selectImageHost(profile) }
            }
            Button("编辑图床") {
                router.present(.imageHostProfileEditor(profile: profile))
            }
            if !isBuiltIn && imageHostProfiles.count > 1 {
                Button("删除图床", role: .destructive) {
                    pendingDeleteImageHost = profile
                }
            }
        }
    }

    // MARK: - Section 6: Version & Update Card (D5-A)

    private var versionUpdateSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            #if PM_APP_STORE
            PMSectionHeader("版本信息")
            #else
            PMSectionHeader("版本与更新")
            #endif

            PMDarkCard(horizontalPadding: 14, verticalPadding: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("趣宝宝找图 · iOS 原生版")
                                .font(PMFont.rowTitle)
                                .foregroundStyle(PMColor.textPrimary)
                            #if PM_APP_STORE
                            Text("当前版本：\(AppGroupConstants.displayVersion) (\(AppGroupConstants.buildNumber)) · App Store 版")
                                .font(PMFont.caption.monospacedDigit())
                                .foregroundStyle(PMColor.textSecondary)
                            #else
                            Text("当前版本：\(AppGroupConstants.displayVersion) (\(AppGroupConstants.buildNumber))")
                                .font(PMFont.caption.monospacedDigit())
                                .foregroundStyle(PMColor.textSecondary)
                            #endif
                        }
                        Spacer(minLength: 0)
                        PMBadge(
                            text: "Build \(AppGroupConstants.buildNumber)",
                            foregroundColor: PMColor.accentTeal,
                            backgroundColor: PMColor.accentBlue.opacity(0.16),
                            borderColor: PMColor.accentBlue.opacity(0.4)
                        )
                    }

                    #if !PM_APP_STORE
                    if let update = appState.availableUpdate, update.available {
                        Button {
                            PMHaptics.selection()
                            router.present(.updateRelease(info: update))
                        } label: {
                            HStack(spacing: 8) {
                                Text("🆕 发现新版本 \(update.latestVersion) · 查看更新并下载 .ipa")
                                    .font(PMFont.buttonCompact)
                                    .foregroundStyle(.white)
                                    .lineLimit(2)
                                Spacer(minLength: 0)
                                Text("›")
                                    .font(.system(size: 16, weight: .bold))
                                    .foregroundStyle(.white.opacity(0.85))
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(
                                RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                                    .fill(PMColor.accentGreen)
                            )
                        }
                        .buttonStyle(PMPressableButtonStyle(scaleDown: 0.97))
                    }

                    PMFilledButton(
                        "🔄 检查更新（\(AppGroupConstants.displayVersion)）",
                        backgroundColor: PMColor.secondaryButtonFill,
                        foregroundColor: Color(hex: 0xD1D1D6),
                        borderColor: PMColor.secondaryButtonBorder,
                        height: 44,
                        isLoading: isCheckingUpdate
                    ) {
                        Task { await performCheckUpdate() }
                    }
                    #endif
                }
            }
        }
    }

    // MARK: - Section 7: Usage Tips Card

    private var usageTipsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            PMSectionHeader("💡 使用贴士")

            PMDarkCard(horizontalPadding: 16, verticalPadding: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    tipRow(
                        index: "1.",
                        title: "微信原地找图键盘",
                        body: "前往系统「设置 → 通用 → 键盘 → 添加新键盘」启用「趣宝宝找图键盘」并开启「允许完全访问」，即可在微信聊天界面点地球键搜图、一键复制原图直接粘贴发送。"
                    )
                    PMGroupedDivider(insetLeading: 0)
                    tipRow(
                        index: "2.",
                        title: "手机相册原图下载与全图库平权",
                        body: "底部「图库」支持 2~5 列双指缩放、长按多选、跨图库无损复制/移动与 30 天回收站；原图下载可自选或新建系统相册（.mkv/.webm 自动无损存至「文件」App）。"
                    )
                    PMGroupedDivider(insetLeading: 0)
                    tipRow(
                        index: "3.",
                        title: "三通道发微信与安全隔离边界",
                        body: "支持「存相册发真原图（QuBaoBaoSend，可随时一键清理）」「快捷转发」「原文件无损转发」三通道，零外挂风控；遵循 iOS 沙盒隔离，不读取任何微信聊天内容，相册瘦身均经云端校验并移入系统「最近删除」（30 天可恢复）。"
                    )
                }
            }
        }
    }

    private func tipRow(index: String, title: String, body: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(index)
                .font(.system(size: 12.5, weight: .bold))
                .foregroundStyle(PMColor.accentTeal)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(PMColor.textSoftWhite)
                Text(body)
                    .font(.system(size: 12.5))
                    .foregroundStyle(PMColor.textSecondary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Actions & Data Loading

    private func refreshAllSettings(includeCloud: Bool) async {
        await appState.reloadPreferences()
        syncAutoClearState(from: appState.preferences)
        await refreshLocalStatus()
        await loadAIProfiles()
        await loadImageHostProfiles()
        if includeCloud && appState.isConfigured {
            await appState.refreshAll()
        } else {
            await appState.refreshLocalCounters(checkServerHealth: false)
        }
    }

    private func refreshLocalStatus() async {
        isKeychainFallback = await container.keychainStore.isUsingFallbackDefaultAccessGroup()
        isProtectedVaultFallback = await container.keychainStore.isUsingProtectedFileVaultFallback()
        diskCacheStats = await container.diskMediaCache.stats()
    }

    private func syncAutoClearState(from prefs: AppPreferencesSnapshot) {
        autoClearEnabled = prefs.autoClearSearchEnabled && prefs.autoClearOnTimeout
        autoClearSeconds = AutoClearTimeoutPreset.clampSeconds(prefs.autoClearSearchSeconds)
    }

    private func loadAIProfiles() async {
        let fetched = await container.preferencesStore.getAISearchProfiles()
        let activeId = await container.preferencesStore.getActiveAIProfileId()
        aiProfiles = fetched.isEmpty ? [.defaultBuiltin] : fetched
        activeAIProfileId = activeId
    }

    private func loadImageHostProfiles() async {
        let fetched = await container.imageHostStore.getProfiles()
        let activeId = await container.imageHostStore.getActiveProfileId()
        imageHostProfiles = fetched
        activeImageHostId = activeId
    }

    private func performLogout() async {
        await appState.logout()
        await refreshLocalStatus()
        toastCenter.show("已退出当前账号，可用其他邮箱登录或注册")
    }

    private func performCleanupTempSendAlbum() async {
        guard !isCleaningTempAlbum else { return }
        isCleaningTempAlbum = true
        defer { isCleaningTempAlbum = false }
        _ = await appState.cleanupTempSendAlbum()
    }

    private func performResetSendStats() async {
        guard !isResettingSendStats else { return }
        isResettingSendStats = true
        defer { isResettingSendStats = false }
        do {
            let count = try await container.apiClient.resetSendStats(
                serverUrl: appState.serverURL,
                token: appState.apiToken,
                item: nil
            )
            if count > 0 {
                toastCenter.showSuccess("✅ 已重置 \(count) 项发图频次统计")
            } else {
                toastCenter.show("当前暂无需要重置的发图统计")
            }
        } catch {
            toastCenter.showError("重置失败：\(error.localizedDescription)")
        }
    }

    private func performClearDiskCache() async {
        guard !isClearingDiskCache else { return }
        isClearingDiskCache = true
        defer { isClearingDiskCache = false }
        let freedBytes = diskCacheStats.diskBytes
        await container.diskMediaCache.clearAll()
        await container.remoteImageLoader.clearMemoryCache()
        diskCacheStats = await container.diskMediaCache.stats()
        toastCenter.showSuccess("✅ 已清空本地图片缓存（释放 \(ByteFormatters.formatBytes(freedBytes))）")
    }

    private func persistAutoClearMaster(_ enabled: Bool) async {
        await container.preferencesStore.setAutoClearSearchEnabled(enabled)
        await container.preferencesStore.setAutoClearOnTimeoutEnabled(enabled)
        await container.preferencesStore.setAutoClearOnChatSwitchEnabled(false)
        await appState.reloadPreferences()
    }

    private func persistAutoClearSeconds(_ seconds: Int, label: String) async {
        let clamped = AutoClearTimeoutPreset.clampSeconds(seconds)
        await container.preferencesStore.setAutoClearSearchSeconds(clamped)
        await appState.reloadPreferences()
        toastCenter.showSuccess("已设置切后台 / 收起 \(label) 后自动清空")
    }

    private func applyCustomTimeoutInput() {
        let trimmed = customTimeoutText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = Int(trimmed),
              parsed >= AutoClearTimeoutPreset.minSeconds,
              parsed <= AutoClearTimeoutPreset.maxSeconds else {
            PMHaptics.error()
            toastCenter.showWarning(
                "请输入 \(AutoClearTimeoutPreset.minSeconds) 到 \(AutoClearTimeoutPreset.maxSeconds) 之间的整数秒数"
            )
            return
        }
        PMHaptics.success()
        autoClearSeconds = parsed
        withAnimation(PMAnimation.sectionCollapse) {
            showCustomTimeoutEditor = false
        }
        appState.dismissKeyboard()
        let formatted = AutoClearTimeoutPreset.formatSeconds(parsed)
        Task { await persistAutoClearSeconds(parsed, label: formatted) }
    }

    private func selectAIProfile(_ profile: AISearchProfile) async {
        await container.preferencesStore.setActiveAIProfileId(profile.id)
        activeAIProfileId = profile.id
        appState.notifyAIProfilesChanged()
        toastCenter.showSuccess("✅ 已切换默认 AI 搜图方案：\(profile.name)")
    }

    private func deleteAIProfile(_ profile: AISearchProfile) async {
        let deleted = await container.preferencesStore.deleteAISearchProfile(id: profile.id)
        if deleted {
            await loadAIProfiles()
            appState.notifyAIProfilesChanged()
            toastCenter.showSuccess("已删除方案「\(profile.name)」")
        } else {
            toastCenter.showWarning("至少需要保留 1 套 AI 搜图方案")
        }
    }

    private func selectImageHost(_ profile: ImageHostProfile) async {
        await container.imageHostStore.setActiveProfileId(profile.id)
        activeImageHostId = profile.id
        appState.notifyImageHostsChanged()
        let label = profile.name.isEmpty ? profile.type.label : profile.name
        toastCenter.showSuccess("已切换默认图床：\(label)")
    }

    private func deleteImageHost(_ profile: ImageHostProfile) async {
        guard profile.id != ImageHostProfile.defaultSelfHostedId else {
            toastCenter.showWarning("内置当前服务器图床不可删除")
            return
        }
        _ = await container.imageHostStore.deleteProfile(id: profile.id)
        await loadImageHostProfiles()
        appState.notifyImageHostsChanged()
        toastCenter.showSuccess("已删除图床「\(profile.name)」")
    }

    #if !PM_APP_STORE
    private func performCheckUpdate() async {
        guard !isCheckingUpdate else { return }
        isCheckingUpdate = true
        defer { isCheckingUpdate = false }
        let info = await appState.checkForUpdates(silent: false)
        if info.available {
            router.present(.updateRelease(info: info))
        }
    }
    #endif
}

// MARK: - Lightweight ScrollView-Safe Left-Swipe Delete Wrapper

private struct SettingsSwipeDeleteRow<Content: View>: View {
    let canDelete: Bool
    let onDelete: () -> Void
    private let content: Content

    @State private var horizontalOffset: CGFloat = 0
    @State private var isRevealed = false

    private let revealWidth: CGFloat = 76

    init(
        canDelete: Bool,
        onDelete: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) {
        self.canDelete = canDelete
        self.onDelete = onDelete
        self.content = content()
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            if canDelete && (horizontalOffset < -2 || isRevealed) {
                Button {
                    PMHaptics.warning()
                    withAnimation(PMAnimation.appleEaseOut(duration: 0.18)) {
                        horizontalOffset = 0
                        isRevealed = false
                    }
                    onDelete()
                } label: {
                    Text("删除")
                        .font(PMFont.buttonCompact)
                        .foregroundStyle(.white)
                        .frame(width: revealWidth - 6)
                        .frame(maxHeight: .infinity)
                        .background(
                            RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                                .fill(PMColor.accentRed)
                        )
                }
                .buttonStyle(PMPressableButtonStyle(scaleDown: 0.95))
            }

            content
                .offset(x: horizontalOffset)
                .simultaneousGesture(swipeGesture)
        }
        .clipped()
    }

    private var swipeGesture: some Gesture {
        DragGesture(minimumDistance: 20, coordinateSpace: .local)
            .onChanged { value in
                guard canDelete else { return }
                let dx = value.translation.width
                let dy = value.translation.height
                guard abs(dx) > abs(dy) * 1.35 else { return }

                let base: CGFloat = isRevealed ? -revealWidth : 0
                let proposed = base + dx
                horizontalOffset = min(0, max(-revealWidth - 12, proposed))
            }
            .onEnded { value in
                guard canDelete else { return }
                let dx = value.translation.width
                let dy = value.translation.height
                guard abs(dx) > abs(dy) * 1.1 || isRevealed else {
                    withAnimation(PMAnimation.appleEaseOut(duration: 0.2)) {
                        horizontalOffset = isRevealed ? -revealWidth : 0
                    }
                    return
                }
                let shouldReveal = horizontalOffset < -(revealWidth * 0.48)
                withAnimation(PMAnimation.appleSpring) {
                    isRevealed = shouldReveal
                    horizontalOffset = shouldReveal ? -revealWidth : 0
                }
            }
    }
}
