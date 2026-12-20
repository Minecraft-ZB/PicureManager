import PictureManagerCore
import SwiftUI

/// Multi-image-host share link generator sheet (self-hosted + 8 external providers):
/// - Channel switcher powered by `ImageHostStore`, with `管理全部 ›` (`router.present(.imageHostManage)`)
///   and `＋ 添加` (`router.present(.imageHostProfileEditor(profile: nil))`) — zero cross-Feature view imports
/// - Self-hosted mode: private photo pre-check + `400 requirePrivateConfirm` double-confirm,
///   quality (`preview` / `original`), expiry (`永久` / `30天` / `7天`), dual route (`全球 HTTPS` / `源站直连`),
///   2x2 one-tap copy (`ShareLinkFormat`), single-item revoke
/// - External mode: auto-filters videos with notice, manual `🚀 开始上传`, failed retry,
///   dirty parameter detection -> `🔄 重新上传`, persists to `ImageHostStore`, 2x2 copy + remote/manual delete
public struct ImageHostShareSheet: View {
    public let items: [PictureItem]

    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var toastCenter: PMToastCenter

    @State private var profiles: [ImageHostProfile] = []
    @State private var selectedProfile: ImageHostProfile = .defaultSelfHosted

    @State private var selectedVariant: SelfHostedShareVariant = .preview
    @State private var selectedExpireDays: Int = 0
    @State private var useCnRoute: Bool = false

    // Self-hosted state
    @State private var selfShares: [SelfHostedShareRecord] = []
    @State private var selfLoading: Bool = false
    @State private var selfError: String?
    @State private var selfGlobalCdnConfigured: Bool = true
    @State private var selfPrivateConfirmed: Bool = false
    @State private var selfRequestSeq: UInt64 = 0
    @State private var showSelfPrivateConfirmAlert: Bool = false
    @State private var selfPrivateAlertMessage: String = ""
    @State private var showRevokeConfirmAlert: Bool = false

    // External host state
    @State private var externalRecords: [ExternalShareRecord] = []
    @State private var externalFailedItems: [(item: PictureItem, error: String)] = []
    @State private var isUploadingExternal: Bool = false
    @State private var externalUploadProgressText: String = ""
    @State private var externalParamsDirty: Bool = false
    @State private var externalPrivateConfirmed: Bool = false
    @State private var showExternalPrivateConfirmAlert: Bool = false
    @State private var pendingExternalUploadTargets: [PictureItem] = []
    @State private var pendingExternalAppendMode: Bool = false
    @State private var externalUploadTask: Task<Void, Never>?
    @State private var manualDeleteAlertURL: String?

    public init(items: [PictureItem]) {
        self.items = items
    }

    private enum ExpiryChoice: Int, CaseIterable, Hashable {
        case permanent = 0
        case thirtyDays = 30
        case sevenDays = 7

        var title: String {
            switch self {
            case .permanent: return "永久"
            case .thirtyDays: return "30天"
            case .sevenDays: return "7天"
            }
        }
    }

    private enum RouteChoice: Int, CaseIterable, Hashable {
        case globalHTTPS = 0
        case directCN = 1

        var title: String {
            switch self {
            case .globalHTTPS: return "🌐 全球 HTTPS"
            case .directCN: return "⚡ 源站直连"
            }
        }
    }

    private var isBatch: Bool {
        items.count > 1
    }

    private var isSelfHostedMode: Bool {
        selectedProfile.type == .selfHosted
    }

    private var hasPrivateItems: Bool {
        items.contains { $0.isPrivate }
    }

    private var uploadableImageItems: [PictureItem] {
        items.filter { !$0.isVideo }
    }

    private var filteredVideoCount: Int {
        items.count - uploadableImageItems.count
    }

    private var activeLinkCount: Int {
        isSelfHostedMode ? selfShares.count : externalRecords.count
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewerSheetHeader(
                title: isBatch ? "🔗 批量图床外链（\(items.count)）" : "🔗 图床外链",
                onClose: {
                    cancelExternalUpload()
                    router.dismissSheet()
                }
            ) {
                Button {
                    PMHaptics.selection()
                    router.present(.imageHostManage)
                } label: {
                    Text("管理全部 ›")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Color(hex: 0xA5B4FC))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color(hex: 0x1E1B3A))
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(PMColor.accentIndigo.opacity(0.7), lineWidth: 1)
                        )
                }
                .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))
            }

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    channelSelectorSection
                    parameterControlsSection

                    if isSelfHostedMode {
                        selfHostedBodySection
                    } else {
                        externalHostBodySection
                    }

                    if activeLinkCount > 0 {
                        copyGridSection
                    }
                }
                .padding(.bottom, 8)
            }

            footerRow
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(PMColor.bgModal.ignoresSafeArea())
        .task {
            await loadProfiles(triggerInitialFetch: true)
        }
        .onChange(of: appState.imageHostChangedToken) { _ in
            Task {
                await loadProfiles(triggerInitialFetch: false)
            }
        }
        .onDisappear {
            cancelExternalUpload()
        }
        .alert("确认公开私密图片", isPresented: $showSelfPrivateConfirmAlert) {
            Button("取消", role: .cancel) {}
            Button("确认公开并生成", role: .destructive) {
                selfPrivateConfirmed = true
                fetchSelfHostedShares()
            }
        } message: {
            Text(
                selfPrivateAlertMessage.isEmpty
                    ? "含私密照片，生成外链后拿到链接即可访问（可在「图床外链管理」随时撤销）。确认继续？"
                    : selfPrivateAlertMessage
            )
        }
        .alert("确认上传私密图片到外部图床", isPresented: $showExternalPrivateConfirmAlert) {
            Button("取消", role: .cancel) {
                pendingExternalUploadTargets = []
            }
            Button("确认上传", role: .destructive) {
                externalPrivateConfirmed = true
                let targets = pendingExternalUploadTargets
                let appendMode = pendingExternalAppendMode
                pendingExternalUploadTargets = []
                runExternalUpload(targets: targets, appendMode: appendMode)
            }
        } message: {
            Text("外链将上传至外部图床「\(selectedProfile.name)」，删图后不会自动撤回。确认继续？")
        }
        .alert(
            isSelfHostedMode ? "撤销此图床外链" : "删除此外部图床外链",
            isPresented: $showRevokeConfirmAlert
        ) {
            Button("取消", role: .cancel) {}
            Button(isSelfHostedMode ? "确认撤销" : "确认删除", role: .destructive) {
                performRevokeOrDeleteSingle()
            }
        } message: {
            Text(
                isSelfHostedMode
                    ? "撤销后外链立即失效停止访问，图库原图不会被删除。"
                    : "将尝试删除外部图床远端记录并从本地历史移除，图库原图不受影响。"
            )
        }
        .alert(
            "需手动访问删除页",
            isPresented: Binding(
                get: { manualDeleteAlertURL != nil },
                set: { shown in
                    if !shown { manualDeleteAlertURL = nil }
                }
            ),
            presenting: manualDeleteAlertURL
        ) { deleteURL in
            Button("复制删除链接并移出记录") {
                ViewerUtilities.copyToClipboard(deleteURL, label: "图床删除链接", toastCenter: toastCenter)
                removeFirstExternalRecordLocally()
            }
            Button("仅移出本地记录", role: .destructive) {
                removeFirstExternalRecordLocally()
            }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("当前外部图床（\(selectedProfile.type.shortLabel)）不支持 API 自动删除，请复制删除页链接在浏览器中删除。")
        }
    }

    // MARK: - Channel Selector

    private var channelSelectorSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("图床渠道")
                .font(PMFont.sectionHeader)
                .foregroundStyle(PMColor.textSecondary)

            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(profiles) { profile in
                            let isActive = profile.id == selectedProfile.id
                            Button {
                                PMHaptics.selection()
                                switchProfile(to: profile)
                            } label: {
                                Text(profile.name)
                                    .font(.system(size: 12.5, weight: isActive ? .bold : .medium))
                                    .foregroundStyle(isActive ? .white : PMColor.textSoftWhite)
                                    .lineLimit(1)
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 7)
                                    .background(
                                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                                            .fill(isActive ? PMColor.accentIndigo : PMColor.surfaceInset)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                                            .strokeBorder(
                                                isActive ? Color(hex: 0x818CF8) : PMColor.divider,
                                                lineWidth: 1
                                            )
                                    )
                            }
                            .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))
                        }
                    }
                }

                Button {
                    PMHaptics.selection()
                    router.present(.imageHostProfileEditor(profile: nil))
                } label: {
                    Text("＋ 添加")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Color(hex: 0x93C5FD))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(Color(hex: 0x172554))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(PMColor.accentBlue.opacity(0.65), lineWidth: 1)
                        )
                }
                .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))
            }

            Text(channelSubtitleText)
                .font(PMFont.caption)
                .foregroundStyle(PMColor.textSlate)
                .lineLimit(1)
        }
    }

    private var channelSubtitleText: String {
        if isSelfHostedMode {
            if !selectedProfile.endpoint.isEmpty {
                return "🌐 自建图床 · \(selectedProfile.subtitle())"
            }
            return selfGlobalCdnConfigured
                ? "🌐 全球 HTTPS · 附源站直连备用"
                : "⚡ 当前使用源站外链（未绑定独立 HTTPS 域名）"
        }
        return "\(selectedProfile.type.shortLabel) · \(selectedProfile.subtitle())"
    }

    // MARK: - Variant / Expiry / Route Controls

    private var parameterControlsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                Text("画质版本")
                    .font(PMFont.sectionHeader)
                    .foregroundStyle(PMColor.textSecondary)

                PMSegmentedControl(
                    options: SelfHostedShareVariant.allCases,
                    selection: Binding(
                        get: { selectedVariant },
                        set: { next in handleVariantChange(next) }
                    )
                ) { variant in
                    variant == .preview ? "高清预览" : "无损原图"
                }
            }

            if selectedProfile.type.supportsExpirationDays {
                VStack(alignment: .leading, spacing: 5) {
                    Text("链接有效期")
                        .font(PMFont.sectionHeader)
                        .foregroundStyle(PMColor.textSecondary)

                    PMSegmentedControl(
                        options: ExpiryChoice.allCases,
                        selection: Binding(
                            get: { ExpiryChoice(rawValue: selectedExpireDays) ?? .permanent },
                            set: { next in handleExpiryChange(next.rawValue) }
                        )
                    ) { choice in
                        choice.title
                    }
                }
            }

            if isSelfHostedMode {
                VStack(alignment: .leading, spacing: 5) {
                    Text("访问线路")
                        .font(PMFont.sectionHeader)
                        .foregroundStyle(PMColor.textSecondary)

                    PMSegmentedControl(
                        options: RouteChoice.allCases,
                        selection: Binding(
                            get: { useCnRoute ? .directCN : .globalHTTPS },
                            set: { next in useCnRoute = (next == .directCN) }
                        )
                    ) { route in
                        route.title
                    }
                }
            }
        }
    }

    // MARK: - Self-Hosted Body

    private var selfHostedBodySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if hasPrivateItems && !selfPrivateConfirmed {
                PMDarkCard(fillColor: Color(hex: 0x3B151B), borderColor: PMColor.accentRed.opacity(0.65)) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("⚠️ 含私密家庭照片 · 需二次确认")
                            .font(PMFont.rowTitleCompact)
                            .foregroundStyle(.white)
                        Text("生成公开外链后任何拿到链接的人均可查看，可随时在「图床外链管理」中撤销失效。")
                            .font(PMFont.caption)
                            .foregroundStyle(Color(hex: 0xFECACA))
                            .fixedSize(horizontal: false, vertical: true)
                        PMFilledButton("确认公开并生成外链", backgroundColor: PMColor.accentRed, height: 40) {
                            selfPrivateConfirmed = true
                            fetchSelfHostedShares()
                        }
                    }
                    .padding(.vertical, 4)
                }
            } else if selfLoading {
                HStack(spacing: 10) {
                    ProgressView()
                        .tint(PMColor.accentBlue)
                    Text("正在生成服务器图床外链...")
                        .font(PMFont.subtitle)
                        .foregroundStyle(Color(hex: 0x93C5FD))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(
                    RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                        .fill(PMColor.surfaceInset)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                        .strokeBorder(PMColor.divider, lineWidth: 1)
                )
            } else if let selfError {
                PMDarkCard(borderColor: PMColor.accentOrange.opacity(0.5)) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("⚠️ \(selfError)")
                            .font(PMFont.subtitle)
                            .foregroundStyle(PMColor.accentOrange)
                        PMFilledButton("🔄 重新生成", backgroundColor: PMColor.accentBlue, height: 40) {
                            fetchSelfHostedShares()
                        }
                    }
                    .padding(.vertical, 4)
                }
            } else if !selfShares.isEmpty {
                urlPreviewBox(
                    text: buildSelfPreviewLines(),
                    metaText: buildSelfMetaLine()
                )
            }
        }
    }

    // MARK: - External Host Body

    private var externalHostBodySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if filteredVideoCount > 0 {
                HStack(spacing: 6) {
                    Image(systemName: "film")
                        .font(.system(size: 13))
                        .foregroundStyle(PMColor.accentOrange)
                    Text(
                        uploadableImageItems.isEmpty
                            ? "所选 \(filteredVideoCount) 项均为视频，外部图床仅支持图片上传。"
                            : "已自动过滤 \(filteredVideoCount) 个视频（外部图床仅支持图片），可上传 \(uploadableImageItems.count) 张图片。"
                    )
                    .font(PMFont.caption)
                    .foregroundStyle(PMColor.accentOrange)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                        .fill(Color(hex: 0x2B1D0E))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                        .strokeBorder(PMColor.accentOrange.opacity(0.5), lineWidth: 1)
                )
            }

            if !uploadableImageItems.isEmpty {
                if isUploadingExternal {
                    HStack(spacing: 10) {
                        ProgressView()
                            .tint(PMColor.accentBlue)
                        Text(externalUploadProgressText.isEmpty ? "正在上传..." : externalUploadProgressText)
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Color(hex: 0x93C5FD))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(
                        RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                            .fill(PMColor.surfaceInset)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                            .strokeBorder(PMColor.divider, lineWidth: 1)
                    )
                }

                urlPreviewBox(
                    text: buildExternalPreviewText(),
                    metaText: buildExternalMetaLine()
                )

                if !isUploadingExternal {
                    let showPrimaryUpload = (externalRecords.isEmpty && externalFailedItems.isEmpty) || externalParamsDirty
                    let showRetry = !externalFailedItems.isEmpty

                    if showPrimaryUpload || showRetry {
                        HStack(spacing: 8) {
                            if showPrimaryUpload {
                                let title: String = {
                                    if externalParamsDirty {
                                        return "🔄 重新上传"
                                    }
                                    return uploadableImageItems.count > 1
                                        ? "🚀 开始上传（\(uploadableImageItems.count) 张）"
                                        : "🚀 开始上传"
                                }()
                                PMFilledButton(title, backgroundColor: PMColor.accentBlue, height: 42) {
                                    requestExternalUpload(targets: uploadableImageItems, appendMode: false)
                                }
                            }

                            if showRetry {
                                PMFilledButton(
                                    "🔄 重试失败（\(externalFailedItems.count)）",
                                    backgroundColor: PMColor.accentOrange,
                                    height: 42
                                ) {
                                    let failed = externalFailedItems.map(\.item)
                                    requestExternalUpload(targets: failed, appendMode: true)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func urlPreviewBox(text: String, metaText: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                guard activeLinkCount > 0 else { return }
                let output = buildFormattedLinks(as: .directUrl)
                let label = activeLinkCount > 1 ? "全部直链（\(activeLinkCount) 条）" : "图片直链"
                ViewerUtilities.copyToClipboard(output, label: label, toastCenter: toastCenter)
            } label: {
                Text(text)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color(hex: 0x93C5FD))
                    .lineLimit(isBatch ? 4 : 3)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                            .fill(PMColor.surfaceInset)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                            .strokeBorder(PMColor.divider, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)

            Text(metaText)
                .font(PMFont.caption)
                .foregroundStyle(PMColor.textSecondary)
                .lineLimit(2)
        }
    }

    // MARK: - 2x2 One-Tap Copy Grid

    private var copyGridSection: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                PMFilledButton(
                    "📋 复制直链",
                    backgroundColor: PMColor.accentBlue,
                    borderColor: PMColor.accentTeal.opacity(0.4),
                    height: 42
                ) {
                    copyFormatted(.directUrl)
                }

                PMFilledButton(
                    "📝 Markdown",
                    backgroundColor: PMColor.accentIndigo,
                    borderColor: Color(hex: 0x818CF8, opacity: 0.45),
                    height: 42
                ) {
                    copyFormatted(.markdown)
                }
            }

            HStack(spacing: 8) {
                PMFilledButton(
                    "🌐 HTML <img>",
                    backgroundColor: PMColor.secondaryButtonFill,
                    foregroundColor: PMColor.textSoftWhite,
                    borderColor: PMColor.secondaryButtonBorder,
                    height: 40
                ) {
                    copyFormatted(.html)
                }

                PMFilledButton(
                    "🏷️ BBCode",
                    backgroundColor: PMColor.secondaryButtonFill,
                    foregroundColor: PMColor.textSoftWhite,
                    borderColor: PMColor.secondaryButtonBorder,
                    height: 40
                ) {
                    copyFormatted(.bbcode)
                }
            }
        }
    }

    private var footerRow: some View {
        HStack(spacing: 8) {
            if !isBatch && activeLinkCount > 0 && !isUploadingExternal {
                PMFilledButton(
                    isSelfHostedMode ? "🗑️ 撤销外链" : "🗑️ 删除外链",
                    backgroundColor: Color(hex: 0x32161B),
                    foregroundColor: Color(hex: 0xFCA5A5),
                    borderColor: Color(hex: 0x991B1B),
                    height: 42
                ) {
                    showRevokeConfirmAlert = true
                }
            }

            PMFilledButton(
                "完成",
                backgroundColor: PMColor.secondaryButtonFill,
                foregroundColor: PMColor.textSoftWhite,
                borderColor: PMColor.secondaryButtonBorder,
                height: 42
            ) {
                cancelExternalUpload()
                router.dismissSheet()
            }
        }
    }

    // MARK: - State & Channel Transitions

    private func loadProfiles(triggerInitialFetch: Bool) async {
        let loaded = await container.imageHostStore.getProfiles()
        let active = await container.imageHostStore.getActiveProfile() ?? loaded.first ?? .defaultSelfHosted
        profiles = loaded.isEmpty ? [.defaultSelfHosted] : loaded

        let profileChanged = selectedProfile.id != active.id
        selectedProfile = active

        if triggerInitialFetch || profileChanged {
            applyChannelState()
        }
    }

    private func switchProfile(to profile: ImageHostProfile) {
        guard profile.id != selectedProfile.id else { return }
        selectedProfile = profile
        Task {
            await container.imageHostStore.setActiveProfileId(profile.id)
        }
        applyChannelState()
    }

    private func applyChannelState() {
        selfRequestSeq &+= 1
        cancelExternalUpload()

        selfShares = []
        selfError = nil
        selfLoading = false
        externalRecords = []
        externalFailedItems = []
        externalParamsDirty = false

        if isSelfHostedMode {
            if !hasPrivateItems || selfPrivateConfirmed {
                fetchSelfHostedShares()
            }
        }
    }

    private func handleVariantChange(_ next: SelfHostedShareVariant) {
        guard selectedVariant != next else { return }
        selectedVariant = next
        if isSelfHostedMode {
            if !hasPrivateItems || selfPrivateConfirmed {
                fetchSelfHostedShares()
            }
        } else {
            cancelExternalUpload()
            if !externalRecords.isEmpty || !externalFailedItems.isEmpty {
                externalParamsDirty = true
            }
        }
    }

    private func handleExpiryChange(_ nextDays: Int) {
        guard selectedExpireDays != nextDays else { return }
        selectedExpireDays = nextDays
        if isSelfHostedMode {
            if !hasPrivateItems || selfPrivateConfirmed {
                fetchSelfHostedShares()
            }
        } else {
            cancelExternalUpload()
            if !externalRecords.isEmpty || !externalFailedItems.isEmpty {
                externalParamsDirty = true
            }
        }
    }

    // MARK: - Self-Hosted Generation

    private func fetchSelfHostedShares() {
        guard isSelfHostedMode else { return }
        selfRequestSeq &+= 1
        let seq = selfRequestSeq
        let profileSnapshot = selectedProfile
        let variantSnapshot = selectedVariant
        let expireSnapshot = selectedExpireDays
        let confirmPrivateSnapshot = selfPrivateConfirmed

        selfLoading = true
        selfError = nil

        Task {
            let (defaultServerUrl, defaultToken) = await container.currentCredentials()
            let targetUrl = profileSnapshot.endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? defaultServerUrl
                : AppPreferencesSnapshot.normalizeServerURL(profileSnapshot.endpoint)
            let targetToken = profileSnapshot.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? defaultToken
                : profileSnapshot.token

            guard !targetUrl.isEmpty, !targetToken.isEmpty else {
                guard seq == selfRequestSeq else { return }
                selfLoading = false
                selfError = "请先配置服务器地址与访问口令"
                return
            }

            // Strictly serialize `item_id` via `ItemRefByItemId` for `/api/shares`.
            let refs = items
                .filter { !$0.libraryId.isEmpty && !$0.id.isEmpty }
                .map { ItemRefByItemId(libraryId: $0.libraryId, itemId: $0.id) }
            guard !refs.isEmpty else {
                guard seq == selfRequestSeq else { return }
                selfLoading = false
                selfError = "所选项目缺少图库标识"
                return
            }

            do {
                let response = try await container.apiClient.createPublicShares(
                    serverUrl: targetUrl,
                    token: targetToken,
                    items: refs,
                    variant: variantSnapshot,
                    expiresDays: expireSnapshot,
                    confirmPrivate: confirmPrivateSnapshot
                )
                guard seq == selfRequestSeq, isSelfHostedMode else { return }
                selfLoading = false
                selfShares = response.shares
                selfGlobalCdnConfigured = response.globalCdnConfigured
                if !response.shares.isEmpty {
                    NotificationCenter.default.post(name: .pmGalleryBatchActionDidComplete, object: nil)
                }
                if response.shares.isEmpty {
                    selfError = response.error.isEmpty ? "未能生成外链" : response.error
                }
            } catch let apiError as APIError {
                guard seq == selfRequestSeq, isSelfHostedMode else { return }
                selfLoading = false
                if case let .requirePrivateConfirm(msg) = apiError {
                    selfPrivateConfirmed = false
                    selfPrivateAlertMessage = msg
                    showSelfPrivateConfirmAlert = true
                } else {
                    selfError = apiError.localizedDescription
                }
            } catch {
                guard seq == selfRequestSeq, isSelfHostedMode else { return }
                selfLoading = false
                selfError = error.localizedDescription
            }
        }
    }

    // MARK: - External Upload

    private func requestExternalUpload(targets: [PictureItem], appendMode: Bool) {
        guard !targets.isEmpty, !isSelfHostedMode else { return }
        if targets.contains(where: \.isPrivate) && !externalPrivateConfirmed {
            pendingExternalUploadTargets = targets
            pendingExternalAppendMode = appendMode
            showExternalPrivateConfirmAlert = true
        } else {
            runExternalUpload(targets: targets, appendMode: appendMode)
        }
    }

    private func runExternalUpload(targets: [PictureItem], appendMode: Bool) {
        cancelExternalUpload()
        let profileSnapshot = selectedProfile
        let variantSnapshot = selectedVariant
        let expireSnapshot = profileSnapshot.type.supportsExpirationDays ? selectedExpireDays : 0

        if !appendMode {
            externalRecords = []
        }
        externalFailedItems = []
        externalParamsDirty = false
        isUploadingExternal = true
        externalUploadProgressText = "准备上传 1/\(targets.count)..."

        externalUploadTask = Task {
            let (serverUrl, token) = await container.currentCredentials()
            let total = targets.count

            for (idx, item) in targets.enumerated() {
                guard !Task.isCancelled else { break }
                externalUploadProgressText = "上传中 \(idx + 1)/\(total)..."

                let meta = resolveExternalUploadMeta(item: item, variant: variantSnapshot)
                guard !meta.relUrl.isEmpty else {
                    externalFailedItems.append((item: item, error: "图片地址为空"))
                    continue
                }

                let tempURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("pm_imghost_\(UUID().uuidString).\(meta.fileExt)")
                defer {
                    try? FileManager.default.removeItem(at: tempURL)
                }

                do {
                    _ = try await container.apiClient.downloadMediaToFile(
                        serverUrl: serverUrl,
                        token: token,
                        relativeOrAbsoluteUrl: meta.relUrl,
                        destinationURL: tempURL,
                        onProgress: nil
                    )
                    guard !Task.isCancelled else { break }

                    let result = await container.imageHostClient.uploadFile(
                        profile: profileSnapshot,
                        fileURL: tempURL,
                        fileName: meta.fileName,
                        mimeType: meta.mimeType,
                        title: item.displayTitle(),
                        libraryId: item.libraryId,
                        itemId: item.id,
                        isPrivate: item.isPrivate,
                        expiresDays: expireSnapshot
                    )
                    guard !Task.isCancelled else { break }

                    if result.ok && !result.url.isEmpty {
                        let baseRec = result.record ?? ExternalShareRecord(
                            id: "ext_\(Int64(Date().timeIntervalSince1970 * 1000))_\(String(item.id.prefix(8)))",
                            profileId: profileSnapshot.id,
                            profileName: profileSnapshot.name,
                            providerType: profileSnapshot.type.rawValue,
                            libraryId: item.libraryId,
                            itemId: item.id,
                            title: item.displayTitle(),
                            url: result.url,
                            markdown: result.markdown,
                            html: result.html,
                            bbcode: result.bbcode,
                            deleteUrl: result.deleteUrl,
                            deleteToken: result.deleteToken,
                            thumbUrl: item.thumbUrl,
                            isPrivate: item.isPrivate
                        )
                        let finalRec = ExternalShareRecord(
                            id: baseRec.id,
                            profileId: baseRec.profileId,
                            profileName: baseRec.profileName,
                            providerType: baseRec.providerType,
                            libraryId: baseRec.libraryId,
                            itemId: baseRec.itemId,
                            title: baseRec.title,
                            url: baseRec.url,
                            markdown: baseRec.markdown,
                            html: baseRec.html,
                            bbcode: baseRec.bbcode,
                            deleteUrl: baseRec.deleteUrl,
                            deleteToken: baseRec.deleteToken,
                            thumbUrl: item.thumbUrl.isEmpty ? baseRec.thumbUrl : item.thumbUrl,
                            isPrivate: baseRec.isPrivate,
                            createdAt: baseRec.createdAt
                        )

                        await container.imageHostStore.addExternalShare(finalRec)
                        appState.notifyImageHostsChanged()

                        externalRecords.removeAll { $0.itemId == item.id && $0.profileId == finalRec.profileId }
                        externalRecords.append(finalRec)
                    } else {
                        let err = result.error.isEmpty ? "上传失败" : result.error
                        externalFailedItems.append((item: item, error: err))
                    }
                } catch is CancellationError {
                    break
                } catch {
                    externalFailedItems.append((item: item, error: error.localizedDescription))
                }
            }

            isUploadingExternal = false
            externalUploadProgressText = ""
            if !externalRecords.isEmpty {
                NotificationCenter.default.post(name: .pmGalleryBatchActionDidComplete, object: nil)
            }
            if !externalRecords.isEmpty && externalFailedItems.isEmpty {
                PMHaptics.success()
            } else if !externalFailedItems.isEmpty {
                PMHaptics.warning()
            }
        }
    }

    private func cancelExternalUpload() {
        externalUploadTask?.cancel()
        externalUploadTask = nil
        isUploadingExternal = false
        externalUploadProgressText = ""
    }

    private func resolveExternalUploadMeta(
        item: PictureItem,
        variant: SelfHostedShareVariant
    ) -> (relUrl: String, fileName: String, fileExt: String, mimeType: String) {
        let wantOriginal = variant == .original || item.previewUrl.isEmpty || item.previewUrl == item.originalUrl
        let relUrl = wantOriginal
            ? (item.originalUrl.isEmpty ? item.previewUrl : item.originalUrl)
            : item.previewUrl

        let urlPath = relUrl.split(separator: "?").first.map(String.init) ?? relUrl
        let relExt = (urlPath as NSString).pathExtension.lowercased()
        let itemExt = item.ext.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let candidateExt = wantOriginal
            ? (!itemExt.isEmpty ? itemExt : (!relExt.isEmpty ? relExt : "jpg"))
            : (!relExt.isEmpty ? relExt : "jpg")

        let candidateName = wantOriginal
            ? (item.origName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "\(item.id).\(candidateExt)" : item.origName)
            : "preview.\(candidateExt)"
        let fallbackMime = wantOriginal && !item.mime.isEmpty ? item.mime : "image/jpeg"
        let mimeType = ImageHostClient.guessMimeType(fileName: candidateName, fallback: fallbackMime)
        let safeExtRaw = ImageHostClient.resolveSafeFileExt(fileName: candidateName, mimeType: mimeType)
        let safeExt = safeExtRaw.isEmpty ? candidateExt : safeExtRaw

        let stemRaw = (item.origName as NSString).deletingPathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeBase = String((stemRaw.isEmpty ? item.id : stemRaw).prefix(48))
        let uploadFileName = wantOriginal ? "\(safeBase).\(safeExt)" : "\(safeBase)_preview.\(safeExt)"
        return (relUrl, uploadFileName, safeExt, mimeType)
    }

    // MARK: - Revoke / Delete Single Share

    private func performRevokeOrDeleteSingle() {
        if isSelfHostedMode {
            guard let target = selfShares.first else { return }
            let profileSnapshot = selectedProfile
            Task {
                let (defaultServerUrl, defaultToken) = await container.currentCredentials()
                let targetUrl = profileSnapshot.endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? defaultServerUrl
                    : AppPreferencesSnapshot.normalizeServerURL(profileSnapshot.endpoint)
                let targetToken = profileSnapshot.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? defaultToken
                    : profileSnapshot.token
                do {
                    try await container.apiClient.revokePublicShare(
                        serverUrl: targetUrl,
                        token: targetToken,
                        shareCode: target.code
                    )
                    appState.notifyImageHostsChanged()
                    PMHaptics.success()
                    toastCenter.showSuccess("✅ 外链已撤销失效")
                    router.dismissSheet()
                } catch {
                    PMHaptics.error()
                    toastCenter.showError("撤销失败：\(error.localizedDescription)")
                }
            }
        } else {
            guard let record = externalRecords.first else { return }
            let profileSnapshot = selectedProfile
            Task {
                let deleteRes = await container.imageHostClient.deleteRemote(
                    profile: profileSnapshot,
                    record: record
                )
                if deleteRes.requiresManualDelete && !deleteRes.manualDeleteUrl.isEmpty {
                    manualDeleteAlertURL = deleteRes.manualDeleteUrl
                } else if deleteRes.ok {
                    await container.imageHostStore.removeExternalShare(id: record.id)
                    appState.notifyImageHostsChanged()
                    externalRecords.removeAll { $0.id == record.id }
                    externalParamsDirty = false
                    PMHaptics.success()
                    toastCenter.showSuccess("✅ 外链已从远端与本地删除")
                } else {
                    await container.imageHostStore.removeExternalShare(id: record.id)
                    appState.notifyImageHostsChanged()
                    externalRecords.removeAll { $0.id == record.id }
                    toastCenter.showWarning("远端删除失败（\(deleteRes.message)），已从本地记录移除")
                }
            }
        }
    }

    private func removeFirstExternalRecordLocally() {
        guard let record = externalRecords.first else { return }
        Task {
            await container.imageHostStore.removeExternalShare(id: record.id)
            appState.notifyImageHostsChanged()
            externalRecords.removeAll { $0.id == record.id }
            externalParamsDirty = false
        }
    }

    // MARK: - Formatting & Copying

    private func pickSelfURL(_ share: SelfHostedShareRecord) -> String {
        if useCnRoute && !share.cnUrl.isEmpty {
            return share.cnUrl
        }
        return share.url
    }

    private func buildFormattedLinks(as format: ShareLinkFormat) -> String {
        if isSelfHostedMode {
            return selfShares.map { share in
                let chosenURL = pickSelfURL(share)
                let title = share.title.isEmpty ? share.itemId : share.title
                return ShareLinkFormat.format(url: chosenURL, title: title, as: format)
            }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        }
        return externalRecords.map { record in
            ShareLinkFormat.format(url: record.url, title: record.title, as: format)
        }
        .filter { !$0.isEmpty }
        .joined(separator: "\n")
    }

    private func copyFormatted(_ format: ShareLinkFormat) {
        let text = buildFormattedLinks(as: format)
        ViewerUtilities.copyToClipboard(text, label: format.label, toastCenter: toastCenter)
    }

    private func buildSelfPreviewLines() -> String {
        if isBatch {
            let lines = selfShares.prefix(3).map { pickSelfURL($0) }
            let suffix = selfShares.count > 3 ? "\n… 等共 \(selfShares.count) 条（点此复制全部）" : ""
            return lines.joined(separator: "\n") + suffix
        }
        return selfShares.first.map { pickSelfURL($0) } ?? ""
    }

    private func buildSelfMetaLine() -> String {
        let routeLabel = useCnRoute ? "⚡ 源站直连" : "🌐 全球 HTTPS"
        let variantLabel = selectedVariant == .original ? "无损原图" : "高清预览"
        guard let first = selfShares.first else { return "\(routeLabel) · \(variantLabel)" }
        let exp = ViewerUtilities.formatShareExpiry(first.expiresAt)
        if isBatch {
            return "\(routeLabel) · \(variantLabel) · 共 \(selfShares.count) 条 · \(exp)"
        }
        let privTag = first.isPrivate ? " · 🔒私密" : ""
        return "\(routeLabel) · \(variantLabel) · 访问 \(first.hitCount) 次 · \(exp)\(privTag)"
    }

    private func buildExternalPreviewText() -> String {
        if !externalRecords.isEmpty {
            let lines = externalRecords.prefix(3).map(\.url)
            let suffix = externalRecords.count > 3 ? "\n… 等共 \(externalRecords.count) 条（点此复制全部）" : ""
            return lines.joined(separator: "\n") + suffix
        }
        if let firstFail = externalFailedItems.first {
            return "⚠️ \(firstFail.error)"
        }
        return "待上传至「\(selectedProfile.name)」（点击下方按钮开始上传）"
    }

    private func buildExternalMetaLine() -> String {
        let variantLabel = selectedVariant == .original ? "无损原图" : "高清预览"
        let expNote = selectedProfile.type.supportsExpirationDays
            ? (selectedExpireDays > 0 ? " · \(selectedExpireDays) 天" : " · 永久")
            : ""

        if externalRecords.isEmpty && externalFailedItems.isEmpty {
            return "\(selectedProfile.type.shortLabel) · \(variantLabel)\(expNote) · 待上传 \(uploadableImageItems.count) 张"
        }

        var parts = [selectedProfile.name]
        if !externalRecords.isEmpty {
            parts.append("成功 \(externalRecords.count) 张")
        }
        if !externalFailedItems.isEmpty {
            parts.append("失败 \(externalFailedItems.count) 张")
        }
        if externalParamsDirty {
            parts.append("参数已变更")
        }
        return parts.joined(separator: " · ")
    }
}
