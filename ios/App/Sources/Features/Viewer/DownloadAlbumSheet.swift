import PictureManagerCore
import SwiftUI

/// Lossless original download & custom Photos album picker sheet:
/// - Displays 5-tier sorted album targets from `MediaDownloader.discoverTargets()`
/// - Supports `✕` removal of user-created custom album shortcuts (never deletes user photos)
/// - Inline custom album creation normalized via `MediaDownloader.normalizeAlbumName(_:)`
/// - Real-time single/batch progress bar with cold-hydration indicator & cooperative cancellation
/// - Clear summary & one-tap share/export when `.filesApp` fallback is triggered (e.g. `.mkv` / `.webm`)
public struct DownloadAlbumSheet: View {
    public let items: [PictureItem]

    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var toastCenter: PMToastCenter

    @State private var targets: [LocalDownloadTarget] = []
    @State private var selectedTargetId: String = ""
    @State private var isScanningTargets: Bool = false

    @State private var showCreateAlbumBox: Bool = false
    @State private var newAlbumName: String = ""

    @State private var isDownloading: Bool = false
    @State private var progressUpdate: DownloadProgressUpdate?
    @State private var downloadTask: Task<Void, Never>?

    @State private var completionSummary: DownloadCompletionSummary?

    public init(items: [PictureItem]) {
        self.items = items
    }

    private struct DownloadCompletionSummary {
        let totalRequested: Int
        let succeededPhotoCount: Int
        let succeededFilesAppResults: [DownloadOneResult]
        let failedResults: [DownloadOneResult]
        let totalBytesWritten: Int64
        let wasCancelled: Bool
        let targetDisplayName: String

        var totalSucceeded: Int {
            succeededPhotoCount + succeededFilesAppResults.count
        }

        var filesAppURLs: [URL] {
            succeededFilesAppResults.compactMap(\.savedFileURL)
        }
    }

    private var selectedTarget: LocalDownloadTarget? {
        targets.first { $0.id == selectedTargetId } ?? targets.first
    }

    private var totalEstimatedBytes: Int64 {
        items.reduce(0) { $0 + max(0, $1.sizeBytes) }
    }

    private var hasUnsupportedPhotoKitVideos: Bool {
        items.contains { MediaDownloader.isPhotoKitUnsupportedContainer(ext: $0.ext, mimeType: $0.mime) }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ViewerSheetHeader(
                title: items.count > 1 ? "⬇️ 批量下载原图（\(items.count) 项）" : "⬇️ 下载原图到相册",
                subtitle: headerSubtitle,
                onClose: {
                    cancelActiveDownloadIfNeeded()
                    router.dismissSheet()
                }
            ) {
                if !isDownloading && completionSummary == nil {
                    Button {
                        PMHaptics.selection()
                        withAnimation(PMAnimation.appleEaseOut(duration: 0.20)) {
                            showCreateAlbumBox.toggle()
                        }
                    } label: {
                        Text(showCreateAlbumBox ? "收起" : "＋ 新建相册")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Color(hex: 0x93C5FD))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(Color(hex: 0x172554))
                            )
                            .overlay(
                                Capsule(style: .continuous)
                                    .strokeBorder(PMColor.accentBlue.opacity(0.6), lineWidth: 1)
                            )
                    }
                    .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))
                }
            }

            if let summary = completionSummary {
                resultSummaryView(summary)
            } else if isDownloading {
                activeDownloadProgressView
            } else {
                targetSelectionView
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(PMColor.bgModal.ignoresSafeArea())
        .interactiveDismissDisabled(isDownloading)
        .task {
            await loadDownloadTargets()
        }
        .onDisappear {
            cancelActiveDownloadIfNeeded()
        }
    }

    private var headerSubtitle: String {
        let sizeText = totalEstimatedBytes > 0 ? "约 \(ByteFormatters.formatBytes(totalEstimatedBytes))" : "100% 无损原件"
        return "共 \(items.count) 项 · \(sizeText) · 原字节流式无损写入"
    }

    // MARK: - Phase 1: Target Album Selection

    private var targetSelectionView: some View {
        VStack(alignment: .leading, spacing: 12) {
            if hasUnsupportedPhotoKitVideos {
                HStack(spacing: 8) {
                    Image(systemName: "folder.badge.gearshape")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(PMColor.accentTeal)
                    Text("检测到 MKV/WebM 视频：iOS 系统相册不支持该封装，将自动无损保存至「文件」App → Downloads 目录。")
                        .font(PMFont.caption)
                        .foregroundStyle(PMColor.textSoftWhite)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                        .fill(Color(hex: 0x102235))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                        .strokeBorder(PMColor.accentTeal.opacity(0.45), lineWidth: 1)
                )
            }

            if showCreateAlbumBox {
                inlineCreateAlbumCard
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            HStack {
                Text("选择保存目标相册")
                    .font(PMFont.sectionHeader)
                    .foregroundStyle(PMColor.textSecondary)
                Spacer(minLength: 0)
                if isScanningTargets {
                    HStack(spacing: 5) {
                        ProgressView()
                            .tint(PMColor.accentTeal)
                            .scaleEffect(0.75)
                        Text("扫描相册中...")
                            .font(PMFont.caption)
                            .foregroundStyle(PMColor.textMuted)
                    }
                }
            }

            ScrollView(showsIndicators: false) {
                VStack(spacing: 8) {
                    ForEach(targets) { target in
                        albumTargetRow(target)
                    }
                }
                .padding(.bottom, 6)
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
                    items.count > 1 ? "⬇️ 开始批量下载 (\(items.count))" : "⬇️ 开始下载原图",
                    backgroundColor: PMColor.accentBlue,
                    height: 44,
                    isDisabled: selectedTarget == nil || items.isEmpty
                ) {
                    startDownload()
                }
            }
        }
    }

    private var inlineCreateAlbumCard: some View {
        PMDarkCard(horizontalPadding: 12, verticalPadding: 10, fillColor: PMColor.surfaceInset) {
            VStack(alignment: .leading, spacing: 8) {
                Text("新建自定义下载相册")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(Color(hex: 0x93C5FD))

                HStack(spacing: 8) {
                    PMDarkTextField(
                        "输入相册名称（如：大G参考 / 客户实拍）",
                        text: $newAlbumName,
                        submitLabel: .done,
                        showsClearButton: true,
                        onSubmit: createCustomAlbum
                    )

                    Button {
                        PMHaptics.selection()
                        createCustomAlbum()
                    } label: {
                        Text("确定")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .frame(height: 42)
                            .background(
                                RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                                    .fill(PMColor.accentBlue)
                            )
                    }
                    .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))
                }
            }
        }
    }

    private func albumTargetRow(_ target: LocalDownloadTarget) -> some View {
        let isSelected = target.id == selectedTarget?.id
        return HStack(spacing: 8) {
            Button {
                PMHaptics.selection()
                selectedTargetId = target.id
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(target.displayName)
                                .font(.system(size: 14, weight: isSelected ? .bold : .medium))
                                .foregroundStyle(isSelected ? PMColor.textPrimary : PMColor.textSoftWhite)
                                .lineLimit(1)

                            if target.isLastUsed {
                                PMBadge(
                                    text: "上次使用",
                                    foregroundColor: .white,
                                    backgroundColor: PMColor.accentBlue
                                )
                            } else if target.isDefault {
                                PMBadge(
                                    text: "默认推荐",
                                    foregroundColor: .white,
                                    backgroundColor: PMColor.accentGreenPressed
                                )
                            } else if target.isCustom {
                                PMBadge(
                                    text: "自定义",
                                    foregroundColor: Color(hex: 0xF3E8FF),
                                    backgroundColor: Color(hex: 0x6D28D9)
                                )
                            }
                        }

                        Text(targetSubtitle(for: target))
                            .font(PMFont.caption)
                            .foregroundStyle(isSelected ? PMColor.accentTeal : PMColor.textSecondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Text(isSelected ? "✓" : "")
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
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
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if target.isCustom {
                Button {
                    PMHaptics.light()
                    removeCustomAlbum(target)
                } label: {
                    Text("✕")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(PMColor.textSecondary)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(PMColor.bgElevated))
                        .overlay(Circle().strokeBorder(PMColor.divider, lineWidth: 1))
                }
                .buttonStyle(PMPressableButtonStyle(scaleDown: 0.90))
                .accessibilityLabel("移除自定义相册快捷项")
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 11)
        .background(
            RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                .fill(isSelected ? Color(hex: 0x11233A) : PMColor.surfaceInset)
        )
        .overlay(
            RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                .strokeBorder(isSelected ? PMColor.accentBlue : PMColor.divider, lineWidth: 1)
        )
    }

    private func targetSubtitle(for target: LocalDownloadTarget) -> String {
        if target.isSystemRoot {
            return "直接写入系统相册「最近项目」"
        }
        if target.itemCount > 0 {
            return "系统相册 · 已有 \(target.itemCount) 项"
        }
        return "系统相册「\(target.relativePath)」"
    }

    // MARK: - Phase 2: Real-Time Download Progress

    private var activeDownloadProgressView: some View {
        let update = progressUpdate ?? DownloadProgressUpdate(
            currentIndex: 1,
            totalCount: max(1, items.count),
            currentFileName: items.first?.displayTitle() ?? "准备下载...",
            bytesWritten: 0,
            expectedBytes: items.first?.sizeBytes ?? 0,
            isColdHydrating: !(items.first?.hotPresent ?? true)
        )
        let currentFraction: Double = update.expectedBytes > 0
            ? min(1.0, max(0.0, Double(update.bytesWritten) / Double(update.expectedBytes)))
            : 0
        let overallFraction: Double = {
            let completed = Double(max(0, update.currentIndex - 1))
            let total = Double(max(1, update.totalCount))
            return min(1.0, max(0.0, (completed + currentFraction) / total))
        }()
        let overallPercent = Int((overallFraction * 100).rounded())

        return VStack(alignment: .leading, spacing: 14) {
            PMDarkCard {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("正在下载第 \(update.currentIndex) / \(update.totalCount) 项")
                            .font(PMFont.rowTitle)
                            .foregroundStyle(PMColor.textPrimary)
                        Spacer(minLength: 0)
                        Text("\(overallPercent)%")
                            .font(.system(size: 14, weight: .bold).monospacedDigit())
                            .foregroundStyle(PMColor.accentTeal)
                    }

                    if let target = selectedTarget {
                        Text("目标相册：\(target.displayName)")
                            .font(PMFont.caption)
                            .foregroundStyle(PMColor.textSecondary)
                    }

                    Text(update.currentFileName)
                        .font(PMFont.bodyMedium)
                        .foregroundStyle(PMColor.textSoftWhite)
                        .lineLimit(2)

                    if update.isColdHydrating {
                        HStack(spacing: 6) {
                            ProgressView()
                                .tint(PMColor.accentTeal)
                                .scaleEffect(0.75)
                            Text("☁️ 正在从云盘无损回源拉取原图...")
                                .font(PMFont.caption)
                                .foregroundStyle(PMColor.accentTeal)
                        }
                    }

                    ProgressView(value: overallFraction)
                        .tint(PMColor.accentBlue)

                    HStack {
                        Text(
                            update.expectedBytes > 0
                                ? "\(ByteFormatters.formatBytes(update.bytesWritten)) / \(ByteFormatters.formatBytes(update.expectedBytes))"
                                : ByteFormatters.formatBytes(update.bytesWritten)
                        )
                        .font(PMFont.caption.monospacedDigit())
                        .foregroundStyle(PMColor.textSecondary)
                        Spacer(minLength: 0)
                        Text("64 KiB 无损流式写入")
                            .font(PMFont.caption)
                            .foregroundStyle(PMColor.textMuted)
                    }
                }
                .padding(.vertical, 6)
            }

            Spacer(minLength: 0)

            PMFilledButton(
                "取消下载",
                backgroundColor: PMColor.accentRed,
                height: 44
            ) {
                cancelActiveDownloadIfNeeded()
            }
        }
    }

    // MARK: - Phase 3: Result Summary & Files App Export

    private func resultSummaryView(_ summary: DownloadCompletionSummary) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    PMDarkCard {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(summaryTitle(summary))
                                .font(PMFont.modalTitle)
                                .foregroundStyle(
                                    summary.failedResults.isEmpty && !summary.wasCancelled
                                        ? PMColor.accentGreen
                                        : PMColor.accentOrange
                                )

                            Text("成功：\(summary.totalSucceeded) / \(summary.totalRequested) 项 · 共 \(ByteFormatters.formatBytes(summary.totalBytesWritten))")
                                .font(PMFont.bodyMedium)
                                .foregroundStyle(PMColor.textSoftWhite)

                            if summary.succeededPhotoCount > 0 {
                                Text("📷 已无损存入系统相册「\(summary.targetDisplayName)」：\(summary.succeededPhotoCount) 项")
                                    .font(PMFont.caption)
                                    .foregroundStyle(PMColor.accentGreen)
                            }
                        }
                        .padding(.vertical, 4)
                    }

                    if !summary.succeededFilesAppResults.isEmpty {
                        let albumFolder = summary.succeededFilesAppResults.first?.savedAlbumName ?? MediaFormatSets.defaultDownloadAlbumName
                        PMDarkCard(fillColor: Color(hex: 0x102235), borderColor: PMColor.accentTeal.opacity(0.55)) {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("📁 已无损保存至「文件」App")
                                    .font(PMFont.rowTitle)
                                    .foregroundStyle(PMColor.accentTeal)

                                Text("由于 iOS 系统相册不支持该封装格式（如 .mkv / .webm），已将 \(summary.succeededFilesAppResults.count) 个原文件无损保存至：\n「文件」App → 我的 iPhone → 趣宝宝找图 → Downloads → \(albumFolder)")
                                    .font(PMFont.caption)
                                    .foregroundStyle(PMColor.textSoftWhite)
                                    .fixedSize(horizontal: false, vertical: true)

                                ForEach(Array(summary.succeededFilesAppResults.prefix(5).enumerated()), id: \.offset) { _, res in
                                    Text("• \(res.displayName)（\(ByteFormatters.formatBytes(res.bytesWritten))）")
                                        .font(PMFont.caption)
                                        .foregroundStyle(PMColor.textSlate)
                                        .lineLimit(1)
                                }

                                if !summary.filesAppURLs.isEmpty {
                                    PMFilledButton(
                                        "📤 一键分享 / 导出至第三方播放器",
                                        backgroundColor: PMColor.accentBlue,
                                        height: 42
                                    ) {
                                        let presented = container.weChatShareBridge.presentActivityController(
                                            activityItems: summary.filesAppURLs
                                        )
                                        if !presented {
                                            toastCenter.showError("无法拉起系统导出面板")
                                        }
                                    }
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }

                    if !summary.failedResults.isEmpty {
                        PMDarkCard(borderColor: PMColor.accentRed.opacity(0.5)) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("⚠️ 失败 \(summary.failedResults.count) 项")
                                    .font(PMFont.rowTitleCompact)
                                    .foregroundStyle(PMColor.accentRed)
                                ForEach(Array(summary.failedResults.prefix(6).enumerated()), id: \.offset) { _, fail in
                                    Text("• \(fail.error.isEmpty ? "下载或写入失败" : fail.error)")
                                        .font(PMFont.caption)
                                        .foregroundStyle(PMColor.textSecondary)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
            }

            PMFilledButton(
                "完成",
                backgroundColor: PMColor.secondaryButtonFill,
                borderColor: PMColor.secondaryButtonBorder,
                height: 44
            ) {
                router.dismissSheet()
            }
        }
    }

    private func summaryTitle(_ summary: DownloadCompletionSummary) -> String {
        if summary.wasCancelled {
            return "⏹ 下载已取消"
        }
        if summary.failedResults.isEmpty {
            return "✅ 原图无损下载完成"
        }
        if summary.totalSucceeded > 0 {
            return "⚠️ 部分下载完成"
        }
        return "❌ 下载失败"
    }

    // MARK: - Actions

    private func loadDownloadTargets() async {
        // Instant initial target before async PhotoKit album scan completes.
        let lastAlbum = await container.preferencesStore.getLastDownloadAlbum()
        let customAlbums = await container.preferencesStore.getCustomDownloadAlbums()
        if targets.isEmpty {
            let initial = MediaDownloader.buildDownloadTargets(
                lastUsedAlbum: lastAlbum,
                customAlbums: customAlbums,
                discoveredAlbums: []
            )
            targets = initial
            if selectedTargetId.isEmpty, let first = initial.first {
                selectedTargetId = first.id
            }
        }

        isScanningTargets = true
        let discovered = await container.mediaDownloader.discoverTargets()
        isScanningTargets = false
        targets = discovered

        if !discovered.contains(where: { $0.id == selectedTargetId }), let first = discovered.first {
            selectedTargetId = first.id
        }
    }

    private func createCustomAlbum() {
        let normalized = MediaDownloader.normalizeAlbumName(newAlbumName)
        guard !normalized.isEmpty, normalized != MediaDownloadTargetPlanner.systemRootRelativePath else {
            toastCenter.showWarning("请输入有效的相册名称（不可为隐藏或临时发送目录）")
            return
        }
        newAlbumName = ""
        withAnimation(PMAnimation.appleEaseOut(duration: 0.18)) {
            showCreateAlbumBox = false
        }

        Task {
            await container.preferencesStore.addCustomDownloadAlbum(normalized)
            await container.preferencesStore.setLastDownloadAlbum(normalized)
            await loadDownloadTargets()
            if let created = targets.first(where: {
                $0.relativePath.caseInsensitiveCompare(normalized) == .orderedSame
            }) {
                selectedTargetId = created.id
            }
            PMHaptics.success()
            toastCenter.showSuccess("已新建并选中相册「\(normalized)」")
        }
    }

    private func removeCustomAlbum(_ target: LocalDownloadTarget) {
        Task {
            await container.preferencesStore.removeCustomDownloadAlbum(target.relativePath)
            await loadDownloadTargets()
            toastCenter.show("已移出快捷相册（本地图片不受影响）")
        }
    }

    private func startDownload() {
        guard let target = selectedTarget, !items.isEmpty else { return }
        isDownloading = true
        completionSummary = nil
        progressUpdate = nil

        downloadTask?.cancel()
        downloadTask = Task {
            let (serverUrl, token) = await container.currentCredentials()
            await container.preferencesStore.setLastDownloadAlbum(target.relativePath)

            let results = await container.mediaDownloader.downloadBatch(
                items: items,
                to: target,
                serverUrl: serverUrl,
                token: token
            ) { update in
                Task { @MainActor in
                    self.progressUpdate = update
                }
            }

            let cancelled = results.contains { $0.cancelled } || Task.isCancelled
            let photoSucceeded = results.filter { $0.ok && $0.destinationKind == .photoLibrary }.count
            let filesAppResults = results.filter { $0.ok && $0.destinationKind == .filesApp }
            let failures = results.filter { !$0.ok && !$0.cancelled }
            let totalBytes = results.filter(\.ok).reduce(Int64(0)) { $0 + $1.bytesWritten }

            isDownloading = false
            downloadTask = nil

            let summary = DownloadCompletionSummary(
                totalRequested: items.count,
                succeededPhotoCount: photoSucceeded,
                succeededFilesAppResults: filesAppResults,
                failedResults: failures,
                totalBytesWritten: totalBytes,
                wasCancelled: cancelled,
                targetDisplayName: target.displayName
            )
            completionSummary = summary

            if !cancelled && summary.totalSucceeded > 0 {
                NotificationCenter.default.post(name: .pmGalleryBatchActionDidComplete, object: nil)
            }

            if !cancelled && failures.isEmpty && filesAppResults.isEmpty {
                PMHaptics.success()
                toastCenter.showSuccess(
                    summary.totalSucceeded == 1
                        ? "✅ 已无损保存到「\(target.displayName)」"
                        : "✅ 已无损下载 \(summary.totalSucceeded) 项到「\(target.displayName)」"
                )
            } else if cancelled {
                toastCenter.showWarning("已取消下载")
            } else if !filesAppResults.isEmpty {
                PMHaptics.success()
                toastCenter.showSuccess("已保存 \(filesAppResults.count) 个文件至「文件」App")
            } else {
                PMHaptics.warning()
            }
        }
    }

    private func cancelActiveDownloadIfNeeded() {
        downloadTask?.cancel()
        downloadTask = nil
    }
}
