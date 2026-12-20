import PictureManagerCore
import SwiftUI

/// Full local album lossless sync & D3-A post-tagging auto-clean center sheet.
public struct SyncCenterSheet: View {
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var toastCenter: PMToastCenter

    @StateObject private var viewModel = SyncCenterViewModel()

    public init() {}

    private var activeTargets: [LibraryInfo] {
        viewModel.activeUploadTargets(from: appState.libraries)
    }

    private var headerSubtitle: (text: String, color: Color) {
        if !appState.isConfigured {
            return ("尚未登录云端图库，请先前往「设置」连接服务器", PMColor.accentOrange)
        }
        if appState.isStaff {
            return ("当前为客服只读模式，不支持上传本地相册", PMColor.accentOrange)
        }
        if activeTargets.isEmpty {
            return ("尚未勾选上传目标图库（请在下方勾选至少 1 个云端图库）", PMColor.accentOrange)
        }
        let names = activeTargets.map(\.name).joined(separator: "、")
        return ("上传至「\(names)」· 100% 原文件无损", PMColor.accentTeal)
    }

    public var body: some View {
        ScrollViewReader { scrollProxy in
            VStack(spacing: 0) {
                stickyHeader

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 14) {
                        Color.clear
                            .frame(height: 0)
                            .id("sync_top_anchor")
                        permissionStatusBanner
                        liveConsoleSection
                        uploadTargetLibraryCard
                        syncStrategyAndFormatsCard
                        localAlbumWhitelistCard
                        postTagAutoCleanCard
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                }

                stickyFooter(scrollProxy: scrollProxy)
            }
            .background(PMColor.bgModal.ignoresSafeArea())
            .task {
                await viewModel.bindAndLoad(
                    container: container,
                    appState: appState,
                    toastCenter: toastCenter
                )
            }
            .onChange(of: appState.syncProgress.running) { running in
                if running {
                    withAnimation(PMAnimation.appleEaseOut(duration: 0.25)) {
                        scrollProxy.scrollTo("sync_top_anchor", anchor: .top)
                    }
                } else {
                    Task {
                        await viewModel.loadPreferencesAndLocalState()
                    }
                }
            }
            .alert("当前非 Wi-Fi 网络", isPresented: $viewModel.showWifiOverrideConfirm) {
                Button("取消", role: .cancel) {}
                Button("忽略限制并立即同步") {
                    viewModel.startSyncNow(ignoreWifiGuard: true)
                    withAnimation(PMAnimation.appleEaseOut(duration: 0.25)) {
                        scrollProxy.scrollTo("sync_top_anchor", anchor: .top)
                    }
                }
            } message: {
                Text("你已开启「仅 Wi-Fi 同步」，当前设备正在使用移动网络。本次手动同步是否临时忽略 Wi-Fi 限制并立即无损上传？")
            }
        }
    }

    // MARK: - Sticky Header

    private var stickyHeader: some View {
        let subtitle = headerSubtitle
        return VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("📤 本地相册无损同步中心")
                        .font(PMFont.modalTitleLarge)
                        .foregroundStyle(PMColor.textPrimary)
                    Text(subtitle.text)
                        .font(PMFont.caption)
                        .foregroundStyle(subtitle.color)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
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
            .padding(.top, 16)
            .padding(.bottom, 12)

            PMGroupedDivider(insetLeading: 0)
        }
    }

    // MARK: - 1. PhotoKit Permission Status Banner

    @ViewBuilder
    private var permissionStatusBanner: some View {
        switch viewModel.photoAuthState {
        case .authorized:
            PMDarkCard(
                horizontalPadding: 14,
                verticalPadding: 10,
                cornerRadius: PMRadius.album,
                fillColor: Color(hex: 0x0E2419),
                borderColor: PMColor.accentGreen.opacity(0.5)
            ) {
                HStack(spacing: 10) {
                    Text("✓")
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(PMColor.accentGreen))

                    VStack(alignment: .leading, spacing: 2) {
                        Text("相册权限已就绪（完整访问）")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Color(hex: 0xA7F3D0))
                        Text("可无损读取全部白名单相册原图、GIF 与视频")
                            .font(PMFont.caption)
                            .foregroundStyle(PMColor.textSecondary)
                    }
                    Spacer(minLength: 0)

                    Button {
                        PMHaptics.selection()
                        Task { await viewModel.scanLocalFolders(showSpinnerIfEmpty: true) }
                    } label: {
                        Text(viewModel.isScanningFolders ? "扫描中…" : "🔄 重扫")
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundStyle(Color(hex: 0x93C5FD))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(Color(hex: 0x172554))
                            )
                    }
                    .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))
                    .disabled(viewModel.isScanningFolders)
                }
            }

        case .notDetermined:
            PMDarkCard(
                horizontalPadding: 14,
                verticalPadding: 12,
                cornerRadius: PMRadius.album,
                fillColor: Color(hex: 0x132036),
                borderColor: PMColor.accentBlue.opacity(0.65)
            ) {
                VStack(alignment: .leading, spacing: 9) {
                    Text("📸 尚未授予系统相册访问权限")
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(PMColor.textPrimary)
                    Text("授权后即可扫描手机相册并按白名单无损同步（默认白名单为空，绝不自动上传未勾选相册）。")
                        .font(PMFont.caption)
                        .foregroundStyle(PMColor.textSecondary)
                    PMFilledButton("授权访问系统相册", backgroundColor: PMColor.accentBlue, height: 40) {
                        Task { await viewModel.requestPhotoPermission() }
                    }
                }
            }

        case .limited:
            PMDarkCard(
                horizontalPadding: 14,
                verticalPadding: 12,
                cornerRadius: PMRadius.album,
                fillColor: Color(hex: 0x2B1E08),
                borderColor: PMColor.accentOrange.opacity(0.7)
            ) {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 6) {
                        Text("⚠️ 当前仅授权部分照片")
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundStyle(Color(hex: 0xFFD60A))
                        Spacer(minLength: 0)
                        PMBadge(
                            text: "受限访问",
                            foregroundColor: Color(hex: 0xFFD60A),
                            backgroundColor: PMColor.accentOrange.opacity(0.2),
                            borderColor: PMColor.accentOrange.opacity(0.5)
                        )
                    }
                    Text("仅能扫描和同步你已选中的照片。可点击「增选照片」补充更多照片，或前往系统设置改为「完全访问」。")
                        .font(PMFont.caption)
                        .foregroundStyle(Color(hex: 0xFDE68A))
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 8) {
                        PMFilledButton(
                            "➕ 增选可访问照片",
                            backgroundColor: PMColor.accentOrange,
                            foregroundColor: Color(hex: 0x0B0D12),
                            height: 38
                        ) {
                            viewModel.presentLimitedLibraryPicker()
                        }
                        PMFilledButton(
                            "前往系统设置",
                            backgroundColor: PMColor.secondaryButtonFill,
                            foregroundColor: PMColor.textSoftWhite,
                            borderColor: PMColor.secondaryButtonBorder,
                            height: 38
                        ) {
                            viewModel.openSystemSettings()
                        }
                        .frame(maxWidth: 122)
                    }
                }
            }

        case .denied, .restricted:
            PMDarkCard(
                horizontalPadding: 14,
                verticalPadding: 12,
                cornerRadius: PMRadius.album,
                fillColor: Color(hex: 0x331418),
                borderColor: PMColor.accentRed.opacity(0.7)
            ) {
                VStack(alignment: .leading, spacing: 9) {
                    Text("🚫 系统相册访问权限未开启")
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(Color(hex: 0xFCA5A5))
                    Text("请前往 iOS「设置 → 趣宝宝找图 → 照片」选择「完全访问」或「有限访问」，返回后即可扫描本地相册。")
                        .font(PMFont.caption)
                        .foregroundStyle(PMColor.textSoftWhite)
                        .fixedSize(horizontal: false, vertical: true)

                    PMFilledButton("前往系统设置开启权限", backgroundColor: PMColor.accentRed, height: 40) {
                        viewModel.openSystemSettings()
                    }
                }
            }
        }
    }

    // MARK: - 2. Live Sync Console

    private var liveConsoleSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SyncProgressCardView(
                progress: appState.syncProgress,
                alwaysVisible: true
            ) {
                viewModel.stopSync()
            }

            if !appState.syncProgress.running {
                PMFilledButton(
                    "🚀 立即同步",
                    backgroundColor: PMColor.accentBlue,
                    height: 44,
                    isDisabled: !appState.canPerformWriteOperations || !viewModel.photoAuthState.isReadable
                ) {
                    Task { _ = await viewModel.requestStartSync() }
                }
            }
        }
    }

    // MARK: - 3. Cloud Upload Target Library Selector

    private var uploadTargetLibraryCard: some View {
        let writable = viewModel.writableLibraries(from: appState.libraries)
        return PMDarkCard(horizontalPadding: 14, verticalPadding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text("☁️ 目标上传图库（is_upload_target）")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(PMColor.textSecondary)
                    Spacer(minLength: 0)

                    PMBadge(
                        text: activeTargets.isEmpty ? "未勾选" : "已选 \(activeTargets.count) 库",
                        foregroundColor: activeTargets.isEmpty ? Color(hex: 0xFFD60A) : Color(hex: 0xA7F3D0),
                        backgroundColor: activeTargets.isEmpty ? Color(hex: 0x3D2E0A) : Color(hex: 0x0D331E),
                        borderColor: activeTargets.isEmpty ? PMColor.accentOrange : PMColor.accentGreen
                    )

                    Button {
                        PMHaptics.light()
                        Task { await viewModel.refreshCloudLibraries() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(PMColor.accentBlue)
                    }
                    .buttonStyle(.plain)
                    .disabled(viewModel.isRefreshingLibraries)
                }

                if !appState.isConfigured {
                    Text("请先配置并登录云端服务器后选择上传目标图库。")
                        .font(PMFont.caption)
                        .foregroundStyle(PMColor.textTertiary)
                } else if appState.isStaff {
                    Text("客服只读账号无上传图库权限。")
                        .font(PMFont.caption)
                        .foregroundStyle(PMColor.accentOrange)
                } else if viewModel.isRefreshingLibraries && writable.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView()
                            .tint(PMColor.accentBlue)
                            .scaleEffect(0.85)
                        Text("正在加载云端图库列表...")
                            .font(PMFont.caption)
                            .foregroundStyle(PMColor.textSecondary)
                    }
                    .padding(.vertical, 8)
                } else if writable.isEmpty {
                    Text("暂无可写入的云端图库，请在「图库」页新建独立图库或向管理员申请可编辑权限。")
                        .font(PMFont.caption)
                        .foregroundStyle(PMColor.textTertiary)
                } else {
                    Text("轻点下方可写图库即可独立开启 / 关闭上传目标（支持多库同时接收同步）：")
                        .font(PMFont.caption)
                        .foregroundStyle(PMColor.textSecondary)

                    VStack(spacing: 7) {
                        ForEach(writable) { lib in
                            let isUpdating = viewModel.updatingLibraryIds.contains(lib.id)
                            Button {
                                PMHaptics.selection()
                                Task { await viewModel.toggleUploadTarget(library: lib) }
                            } label: {
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(lib.name)
                                                .font(.system(size: 13.5, weight: .bold))
                                                .foregroundStyle(lib.isUploadTarget ? .white : PMColor.textSoftWhite)
                                                .lineLimit(1)
                                            PMBadge(
                                                text: lib.resolvedTagProfile.shortBadgeLabel,
                                                foregroundColor: PMColor.textSlate,
                                                backgroundColor: PMColor.bgElevated,
                                                borderColor: PMColor.border
                                            )
                                        }
                                        Text("\(lib.itemCount) 项 · \(ByteFormatters.formatBytes(lib.usedBytes))")
                                            .font(PMFont.caption)
                                            .foregroundStyle(lib.isUploadTarget ? Color(hex: 0x8EC5FF) : PMColor.textSecondary)
                                    }

                                    Spacer(minLength: 0)

                                    if isUpdating {
                                        ProgressView()
                                            .tint(PMColor.accentBlue)
                                            .scaleEffect(0.8)
                                    } else {
                                        ZStack {
                                            Circle()
                                                .fill(lib.isUploadTarget ? PMColor.accentBlue : Color(hex: 0x181B24))
                                                .overlay(
                                                    Circle()
                                                        .strokeBorder(
                                                            lib.isUploadTarget ? Color(hex: 0x5AC8FA) : Color(hex: 0x48484A),
                                                            lineWidth: 1.5
                                                        )
                                                )
                                            if lib.isUploadTarget {
                                                Text("✓")
                                                    .font(.system(size: 12, weight: .bold))
                                                    .foregroundStyle(.white)
                                            }
                                        }
                                        .frame(width: 24, height: 24)
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .background(
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .fill(lib.isUploadTarget ? Color(hex: 0x11233A) : PMColor.surfaceInset)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .strokeBorder(lib.isUploadTarget ? PMColor.accentBlue : PMColor.divider, lineWidth: 1)
                                )
                            }
                            .buttonStyle(PMPressableButtonStyle(scaleDown: 0.985))
                            .disabled(isUpdating)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 4. Sync Strategy & Media Format Granularity

    private var syncStrategyAndFormatsCard: some View {
        VStack(spacing: 12) {
            // 4A: Auto-sync & Wi-Fi guard
            PMDarkCard(horizontalPadding: 14, verticalPadding: 10) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("自动上传策略")
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundStyle(PMColor.textSecondary)
                        Spacer(minLength: 0)
                        PMBadge(
                            text: viewModel.isOnWifiOrEthernet ? "📶 Wi-Fi 已连接" : "📡 移动网络",
                            foregroundColor: viewModel.isOnWifiOrEthernet ? Color(hex: 0xA7F3D0) : Color(hex: 0xFFD60A),
                            backgroundColor: viewModel.isOnWifiOrEthernet ? Color(hex: 0x0D331E) : Color(hex: 0x3D2E0A),
                            borderColor: viewModel.isOnWifiOrEthernet ? PMColor.accentGreen : PMColor.accentOrange
                        )
                    }

                    Toggle(isOn: Binding(
                        get: { viewModel.autoSyncEnabled },
                        set: { newVal in
                            PMHaptics.selection()
                            withAnimation(newVal ? PMAnimation.sectionExpand : PMAnimation.sectionCollapse) {
                                viewModel.autoSyncEnabled = newVal
                            }
                            Task { await viewModel.persistAllSyncPreferences() }
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("自动同步总开关")
                                .font(PMFont.rowTitleCompact)
                                .foregroundStyle(PMColor.textPrimary)
                            Text("前台新拍 3 秒防抖增量上传，回前台与系统后台任务自动补传")
                                .font(PMFont.caption)
                                .foregroundStyle(PMColor.textSecondary)
                        }
                    }
                    .tint(PMColor.accentGreen)

                    if viewModel.autoSyncEnabled {
                        PMNestedSubGroup(accentColor: PMColor.accentBlue) {
                            Toggle(isOn: Binding(
                                get: { viewModel.wifiOnlySync },
                                set: { newVal in
                                    PMHaptics.selection()
                                    viewModel.wifiOnlySync = newVal
                                    Task { await viewModel.persistAllSyncPreferences() }
                                }
                            )) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("仅 Wi-Fi 同步")
                                        .font(PMFont.childRowTitle)
                                        .foregroundStyle(PMColor.textPrimary)
                                    Text("移动网络下暂停自动同步，手动点击立即同步时将先弹单次确认")
                                        .font(PMFont.caption)
                                        .foregroundStyle(PMColor.textSecondary)
                                }
                            }
                            .tint(PMColor.accentBlue)
                            .padding(.vertical, 4)
                        }
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
            }

            // 4B: Media categories + 6 image formats + 4 video formats
            PMDarkCard(horizontalPadding: 14, verticalPadding: 10) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("上传文件类型与格式")
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundStyle(PMColor.textSecondary)
                        Spacer(minLength: 0)
                        let hasAny = viewModel.hasEffectiveUploadMediaType
                        PMBadge(
                            text: viewModel.mediaTypeBadgeText,
                            foregroundColor: hasAny ? Color(hex: 0xA7F3D0) : Color(hex: 0xFFD60A),
                            backgroundColor: hasAny ? Color(hex: 0x0D331E) : Color(hex: 0x3D2E0A),
                            borderColor: hasAny ? PMColor.accentGreen : PMColor.accentOrange
                        )
                    }

                    Toggle(isOn: Binding(
                        get: { viewModel.anyMediaTypeActive },
                        set: { newVal in
                            withAnimation(newVal ? PMAnimation.sectionExpand : PMAnimation.sectionCollapse) {
                                viewModel.setMasterMediaTypeEnabled(newVal)
                            }
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("启用媒体类型筛选")
                                .font(PMFont.rowTitleCompact)
                                .foregroundStyle(PMColor.textPrimary)
                            Text("关闭将暂停同步；开启后按静图、GIF 与视频独立控制")
                                .font(PMFont.caption)
                                .foregroundStyle(PMColor.textSecondary)
                        }
                    }
                    .tint(PMColor.accentBlue)

                    if viewModel.anyMediaTypeActive {
                        PMNestedSubGroup(accentColor: PMColor.accentBlue) {
                            VStack(alignment: .leading, spacing: 8) {
                                // Static Images + 6 formats + 仅常用 / 全选
                                Toggle(isOn: Binding(
                                    get: { viewModel.allowImages },
                                    set: { newVal in
                                        withAnimation(PMAnimation.sectionExpand) {
                                            viewModel.setAllowImages(newVal)
                                        }
                                    }
                                )) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("🖼️ 静态图片")
                                            .font(PMFont.childRowTitle)
                                            .foregroundStyle(PMColor.textPrimary)
                                        Text("原图无损同步（Live Photo 仅取主静图），可按格式细选")
                                            .font(PMFont.caption)
                                            .foregroundStyle(PMColor.textSecondary)
                                    }
                                }
                                .tint(PMColor.accentBlue)
                                .padding(.top, 4)

                                if viewModel.allowImages {
                                    let imgCols = Array(repeating: GridItem(.flexible(), spacing: 6), count: 3)
                                    LazyVGrid(columns: imgCols, spacing: 6) {
                                        ForEach(SyncCenterViewModel.imageFormatOptions) { opt in
                                            formatCapsule(
                                                label: opt.label,
                                                selected: viewModel.selectedImageFormats.contains(opt.key),
                                                activeFill: PMColor.accentBlue,
                                                activeBorder: Color(hex: 0x5AC8FA)
                                            ) {
                                                viewModel.toggleImageFormat(opt.key)
                                            }
                                        }
                                    }

                                    HStack(spacing: 12) {
                                        Spacer(minLength: 0)
                                        Button("仅常用 (JPG/PNG/HEIC)") {
                                            viewModel.selectCommonImageFormats()
                                        }
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(PMColor.textSecondary)

                                        Button("全选") {
                                            viewModel.selectAllImageFormats()
                                        }
                                        .font(.system(size: 11.5, weight: .bold))
                                        .foregroundStyle(PMColor.accentBlue)
                                    }
                                    .padding(.bottom, 2)
                                }

                                PMGroupedDivider(insetLeading: 0)

                                // GIF
                                Toggle(isOn: Binding(
                                    get: { viewModel.allowGif },
                                    set: { viewModel.setAllowGif($0) }
                                )) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("🎞️ GIF 动图")
                                            .font(PMFont.childRowTitle)
                                            .foregroundStyle(PMColor.textPrimary)
                                        Text("完整保留动态表情与原始帧率")
                                            .font(PMFont.caption)
                                            .foregroundStyle(PMColor.textSecondary)
                                    }
                                }
                                .tint(PMColor.accentPurple)

                                PMGroupedDivider(insetLeading: 0)

                                // Video + 4 formats
                                Toggle(isOn: Binding(
                                    get: { viewModel.allowVideo },
                                    set: { newVal in
                                        withAnimation(PMAnimation.sectionExpand) {
                                            viewModel.setAllowVideo(newVal)
                                        }
                                    }
                                )) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("🎬 视频文件")
                                            .font(PMFont.childRowTitle)
                                            .foregroundStyle(PMColor.textPrimary)
                                        Text("原画无损分片续传（最高 12GB），永不压缩转码")
                                            .font(PMFont.caption)
                                            .foregroundStyle(PMColor.textSecondary)
                                    }
                                }
                                .tint(PMColor.accentOrange)

                                if viewModel.allowVideo {
                                    let vidCols = Array(repeating: GridItem(.flexible(), spacing: 6), count: 4)
                                    LazyVGrid(columns: vidCols, spacing: 6) {
                                        ForEach(SyncCenterViewModel.videoFormatOptions) { opt in
                                            formatCapsule(
                                                label: opt.label,
                                                selected: viewModel.selectedVideoFormats.contains(opt.key),
                                                activeFill: Color(hex: 0xB45309),
                                                activeBorder: PMColor.accentOrange
                                            ) {
                                                viewModel.toggleVideoFormat(opt.key)
                                            }
                                        }
                                    }
                                    .padding(.bottom, 4)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
            }
        }
    }

    private func formatCapsule(
        label: String,
        selected: Bool,
        activeFill: Color,
        activeBorder: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            action()
        } label: {
            Text(selected ? "✓ \(label)" : label)
                .font(.system(size: 11.5, weight: .bold))
                .foregroundStyle(selected ? .white : PMColor.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
                .padding(.horizontal, 4)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(selected ? activeFill : Color(hex: 0x181B24))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(selected ? activeBorder : PMColor.divider, lineWidth: 1)
                )
        }
        .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))
    }

    // MARK: - 5. Local Album Whitelist Selector

    private var localAlbumWhitelistCard: some View {
        PMDarkCard(horizontalPadding: 14, verticalPadding: 12) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 8) {
                    Text("📁 本地相册白名单（默认空，仅传已勾选）")
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundStyle(PMColor.textSecondary)
                    Spacer(minLength: 0)
                    Text(
                        viewModel.whitelistFolders.isEmpty
                            ? "未选（共 \(viewModel.mergedSortedFolders.count) 个）"
                            : "已选 \(viewModel.whitelistFolders.count) 个 · 约 \(viewModel.estimatedSelectedItemCount) 项"
                    )
                    .font(.system(size: 11.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(viewModel.whitelistFolders.isEmpty ? PMColor.textSecondary : PMColor.accentGreen)
                }

                PMDarkTextField(
                    "🔍 搜索手机相册名称...",
                    text: $viewModel.albumSearchQuery,
                    submitLabel: .search,
                    showsClearButton: true
                )

                HStack(spacing: 8) {
                    PMFilterCapsule(
                        title: viewModel.onlySelectedAlbums
                            ? "✓ 只看已选(\(viewModel.whitelistFolders.count))"
                            : "只看已选(\(viewModel.whitelistFolders.count))",
                        isSelected: viewModel.onlySelectedAlbums,
                        activeColor: PMColor.accentBlue
                    ) {
                        viewModel.onlySelectedAlbums.toggle()
                    }

                    Button {
                        viewModel.clearWhitelist()
                    } label: {
                        Text("清空已选")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(PMColor.textSecondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(PMColor.surfaceInset)
                            )
                            .overlay(
                                Capsule(style: .continuous)
                                    .strokeBorder(PMColor.divider, lineWidth: 1)
                            )
                    }
                    .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))
                    .disabled(viewModel.whitelistFolders.isEmpty)
                    .opacity(viewModel.whitelistFolders.isEmpty ? 0.5 : 1.0)

                    Spacer(minLength: 0)

                    if !viewModel.isScanningFolders {
                        Text("\(viewModel.filteredFolders.count) / \(viewModel.mergedSortedFolders.count) 相册")
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(PMColor.textTertiary)
                    }
                }

                if !viewModel.photoAuthState.isReadable {
                    Text("授予相册权限后，此处将自动列出手机本地相册供白名单勾选。")
                        .font(PMFont.caption)
                        .foregroundStyle(PMColor.textTertiary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 20)
                } else if viewModel.isScanningFolders && viewModel.mergedSortedFolders.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView()
                            .tint(PMColor.accentBlue)
                        Text("正在扫描本地相册目录…")
                            .font(PMFont.subtitle)
                            .foregroundStyle(PMColor.textSecondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                } else if !viewModel.scanError.isEmpty && viewModel.mergedSortedFolders.isEmpty {
                    VStack(spacing: 8) {
                        Text("扫描相册失败：\(viewModel.scanError)")
                            .font(PMFont.caption)
                            .foregroundStyle(PMColor.accentOrange)
                        PMFilledButton("重新扫描", backgroundColor: PMColor.accentBlue, height: 36) {
                            Task { await viewModel.scanLocalFolders(showSpinnerIfEmpty: true) }
                        }
                        .frame(maxWidth: 140)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                } else if viewModel.filteredFolders.isEmpty {
                    let emptyMsg: String = {
                        if viewModel.mergedSortedFolders.isEmpty {
                            return "未扫描到可同步的本地相册（已自动排除 QuBaoBaoSend 临时发图相册）"
                        }
                        if viewModel.onlySelectedAlbums && viewModel.whitelistFolders.isEmpty {
                            return "尚未勾选任何相册，点上方「只看已选」取消筛选"
                        }
                        return "未找到包含「\(viewModel.albumSearchQuery)」的相册"
                    }()
                    Text(emptyMsg)
                        .font(PMFont.caption)
                        .foregroundStyle(PMColor.textTertiary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 20)
                } else {
                    VStack(spacing: 7) {
                        ForEach(viewModel.filteredFolders) { folder in
                            let isSelected = viewModel.whitelistFolders.contains(folder.name)
                            Button {
                                viewModel.toggleWhitelistFolder(folder.name)
                            } label: {
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(folder.name)
                                            .font(.system(size: 14, weight: .bold))
                                            .foregroundStyle(isSelected ? .white : PMColor.textSoftWhite)
                                            .lineLimit(1)
                                        Text(viewModel.folderMetaText(for: folder))
                                            .font(PMFont.caption)
                                            .foregroundStyle(isSelected ? Color(hex: 0x8EC5FF) : PMColor.textSecondary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                    ZStack {
                                        Circle()
                                            .fill(isSelected ? PMColor.accentBlue : Color(hex: 0x181B24))
                                            .overlay(
                                                Circle()
                                                    .strokeBorder(
                                                        isSelected ? Color(hex: 0x5AC8FA) : Color(hex: 0x48484A),
                                                        lineWidth: 1.5
                                                    )
                                            )
                                        if isSelected {
                                            Text("✓")
                                                .font(.system(size: 12, weight: .bold))
                                                .foregroundStyle(.white)
                                        }
                                    }
                                    .frame(width: 24, height: 24)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(
                                    RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                                        .fill(isSelected ? Color(hex: 0x11233A) : PMColor.surfaceInset)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                                        .strokeBorder(isSelected ? PMColor.accentBlue : PMColor.divider, lineWidth: 1)
                                )
                            }
                            .buttonStyle(PMPressableButtonStyle(scaleDown: 0.985))
                        }
                    }
                }
            }
        }
    }

    // MARK: - 6. Post-Tagging Auto-Clean Section (D3-A)

    private var postTagAutoCleanCard: some View {
        let readyCount = viewModel.readyCleanCount
        let readyBytes = viewModel.readyCleanBytes
        let pendingTag = viewModel.cleanupOutcome?.pendingTagCount ?? 0
        let pendingArchive = viewModel.cleanupOutcome?.pendingArchiveCount ?? 0

        return PMDarkCard(horizontalPadding: 14, verticalPadding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("🧹 上传打标后自动瘦身（D3-A）")
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundStyle(PMColor.textSecondary)
                    Spacer(minLength: 0)

                    let badgeText: String = {
                        if readyCount > 0 {
                            return "就绪 \(readyCount) 项"
                        }
                        return viewModel.autoCleanEnabled ? "已启用" : "已关闭"
                    }()
                    let badgeColor: Color = readyCount > 0
                        ? PMColor.accentOrange
                        : (viewModel.autoCleanEnabled ? PMColor.accentGreen : PMColor.textSecondary)

                    PMBadge(
                        text: badgeText,
                        foregroundColor: badgeColor,
                        backgroundColor: badgeColor.opacity(0.16),
                        borderColor: badgeColor.opacity(0.45)
                    )
                }

                Toggle(isOn: Binding(
                    get: { viewModel.autoCleanEnabled },
                    set: { newVal in
                        PMHaptics.selection()
                        withAnimation(newVal ? PMAnimation.sectionExpand : PMAnimation.sectionCollapse) {
                            viewModel.autoCleanEnabled = newVal
                        }
                        Task { await viewModel.persistAllSyncPreferences() }
                    }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("启用上传打标后自动瘦身")
                            .font(PMFont.rowTitleCompact)
                            .foregroundStyle(PMColor.textPrimary)
                        Text("仅处理已勾选白名单内云端校验入库且完成打标的原图，默认关闭")
                            .font(PMFont.caption)
                            .foregroundStyle(PMColor.textSecondary)
                    }
                }
                .tint(PMColor.accentOrange)

                if viewModel.autoCleanEnabled || readyCount > 0 || viewModel.ledgerSummary.totalCount > 0 {
                    PMNestedSubGroup(accentColor: PMColor.accentOrange) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("说明：受 iOS 系统保护不支持后台静默删图。核验通过的已上传资产会汇总为就绪清单，点击一键清理仅弹 1 次系统确认弹窗批量安全移入系统「最近删除」（30 天内可随时找回）。")
                                .font(PMFont.caption)
                                .foregroundStyle(PMColor.textSecondary)
                                .lineSpacing(2)
                                .fixedSize(horizontal: false, vertical: true)

                            Toggle(isOn: Binding(
                                get: { viewModel.autoCleanRequireCloudArchive },
                                set: { newVal in
                                    PMHaptics.selection()
                                    viewModel.autoCleanRequireCloudArchive = newVal
                                    Task { await viewModel.persistAllSyncPreferences() }
                                }
                            )) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("等待 20TB 云盘归档校验")
                                        .font(PMFont.childRowTitle)
                                        .foregroundStyle(PMColor.textPrimary)
                                    Text("除 AI 打标完成外，还须确认已校验归档至云盘（最安全）")
                                        .font(PMFont.caption)
                                        .foregroundStyle(PMColor.textSecondary)
                                }
                            }
                            .tint(PMColor.accentTeal)

                            PMGroupedDivider(insetLeading: 0)

                            Toggle(isOn: Binding(
                                get: { viewModel.autoCleanIncludeManual },
                                set: { newVal in
                                    PMHaptics.selection()
                                    viewModel.autoCleanIncludeManual = newVal
                                    Task { await viewModel.persistAllSyncPreferences() }
                                }
                            )) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("包含视频与手动库")
                                        .font(PMFont.childRowTitle)
                                        .foregroundStyle(PMColor.textPrimary)
                                    Text("关闭时仅核验已完成 AI 自动打标的图片，不自动处理视频")
                                        .font(PMFont.caption)
                                        .foregroundStyle(PMColor.textSecondary)
                                }
                            }
                            .tint(PMColor.accentOrange)

                            // Ready list & pending telemetry box
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 8) {
                                    cleanupStatTile(
                                        value: "\(readyCount) 项 · \(ByteFormatters.formatBytes(readyBytes))",
                                        label: "就绪可清理",
                                        accent: readyCount > 0 ? PMColor.accentOrange : PMColor.textSoftWhite
                                    )
                                    cleanupStatTile(
                                        value: "\(viewModel.ledgerSummary.totalCount) 项",
                                        label: "账本待核验",
                                        accent: PMColor.accentTeal
                                    )
                                }

                                HStack(spacing: 12) {
                                    Text("⏳ 待打标：\(pendingTag) 项")
                                        .font(PMFont.caption.monospacedDigit())
                                        .foregroundStyle(PMColor.textSecondary)
                                    Text("☁️ 待云盘归档：\(pendingArchive) 项")
                                        .font(PMFont.caption.monospacedDigit())
                                        .foregroundStyle(PMColor.textSecondary)
                                }

                                if let summary = viewModel.cleanupOutcome?.summary, !summary.isEmpty {
                                    Text(summary)
                                        .font(PMFont.caption)
                                        .foregroundStyle(readyCount > 0 ? Color(hex: 0xFFD60A) : PMColor.textSecondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                } else if !viewModel.lastAutoCleanSummary.isEmpty {
                                    Text("最近：\(viewModel.lastAutoCleanSummary)")
                                        .font(PMFont.caption)
                                        .foregroundStyle(PMColor.textTertiary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .padding(10)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(PMColor.bgCard)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(PMColor.divider, lineWidth: 1)
                            )

                            PMFilledButton(
                                viewModel.isCheckingCleanup ? "正在核验云端打标与归档状态..." : "🔍 核验可清理项",
                                backgroundColor: Color(hex: 0x1B2A44),
                                foregroundColor: Color(hex: 0x8EC5FF),
                                borderColor: PMColor.accentBlue,
                                height: 40,
                                isLoading: viewModel.isCheckingCleanup,
                                isDisabled: !appState.isConfigured || !viewModel.photoAuthState.isReadable
                            ) {
                                Task { await viewModel.verifyCleanupEligible() }
                            }

                            if readyCount > 0 {
                                PMFilledButton(
                                    "🗑️ 一键清理已核验项（\(readyCount) 项 · \(ByteFormatters.formatBytes(readyBytes)) · 移入系统最近删除）",
                                    backgroundColor: Color(hex: 0x3D2E0A),
                                    foregroundColor: Color(hex: 0xFFD60A),
                                    borderColor: PMColor.accentOrange,
                                    height: 44,
                                    isLoading: viewModel.isExecutingBatchClean
                                ) {
                                    Task { await viewModel.executeBatchCleanup() }
                                }
                            }
                        }
                        .padding(.vertical, 6)
                    }
                }
            }
        }
    }

    private func cleanupStatTile(value: String, label: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.system(size: 12.5, weight: .bold).monospacedDigit())
                .foregroundStyle(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(label)
                .font(PMFont.metricLabel)
                .foregroundStyle(PMColor.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(PMColor.surfaceInset)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(PMColor.divider, lineWidth: 1)
        )
    }

    // MARK: - Sticky Footer

    private func stickyFooter(scrollProxy: ScrollViewProxy) -> some View {
        VStack(spacing: 0) {
            PMGroupedDivider(insetLeading: 0)
            HStack(spacing: 10) {
                if appState.syncProgress.running {
                    HStack(spacing: 8) {
                        ProgressView()
                            .tint(PMColor.accentBlue)
                            .scaleEffect(0.85)
                        Text("同步进行中（\(appState.syncProgress.percent)%）· 可在顶部卡片停止")
                            .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(PMColor.accentTeal)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    PMFilledButton(
                        "关闭",
                        backgroundColor: PMColor.secondaryButtonFill,
                        foregroundColor: PMColor.textSoftWhite,
                        borderColor: PMColor.secondaryButtonBorder,
                        height: 44
                    ) {
                        router.dismissSheet()
                    }
                    .frame(maxWidth: 104)
                } else {
                    PMFilledButton(
                        "完成",
                        backgroundColor: PMColor.secondaryButtonFill,
                        foregroundColor: PMColor.textSoftWhite,
                        borderColor: PMColor.secondaryButtonBorder,
                        height: 44
                    ) {
                        Task {
                            await viewModel.persistAllSyncPreferences()
                            PMHaptics.success()
                            router.dismissSheet()
                        }
                    }
                    .frame(maxWidth: 112)

                    PMFilledButton(
                        "🚀 立即同步",
                        backgroundColor: PMColor.accentBlue,
                        height: 44,
                        isDisabled: !appState.canPerformWriteOperations || !viewModel.photoAuthState.isReadable
                    ) {
                        Task {
                            let started = await viewModel.requestStartSync()
                            if started {
                                withAnimation(PMAnimation.appleEaseOut(duration: 0.25)) {
                                    scrollProxy.scrollTo("sync_top_anchor", anchor: .top)
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }
}
