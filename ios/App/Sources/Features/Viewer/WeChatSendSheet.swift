import PictureManagerCore
import SwiftUI

/// D4-A three-channel WeChat / system sharing sheet:
/// 1. `⚡ 存相册发真原图（含剪贴板）`: Losslessly saves 1–9 originals into `QuBaoBaoSend` Photos album
///    and copies a single non-video image losslessly to `UIPasteboard`
/// 2. `📤 快捷转发（系统分享）`: Downloads 1–9 originals and launches `UIActivityViewController`
/// 3. `📎 以原文件转发`: Preserves exact original filenames and shares via `UTType.data` document source
///
/// Automatically reports send stats via `WeChatShareBridge` (`ItemRefById`) and refreshes `appState.tempSendCount`.
public struct WeChatSendSheet: View {
    public let items: [PictureItem]

    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var toastCenter: PMToastCenter

    @State private var activeChannel: WeChatSendChannel?
    @State private var progressCurrent: Int = 0
    @State private var progressTotal: Int = 0
    @State private var lastResult: WeChatSendResult?

    public init(items: [PictureItem]) {
        self.items = items
    }

    private var effectiveBatch: [PictureItem] {
        Array(items.prefix(WeChatShareBridge.maxBatchCount))
    }

    private var totalBytes: Int64 {
        effectiveBatch.reduce(0) { $0 + max(0, $1.sizeBytes) }
    }

    private var hasPrivateItems: Bool {
        effectiveBatch.contains { $0.isPrivate }
    }

    private var hasColdItems: Bool {
        effectiveBatch.contains { !$0.hotPresent }
    }

    private var isSending: Bool {
        activeChannel != nil
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ViewerSheetHeader(
                title: "📤 发送到微信",
                subtitle: "系统直接转发图片会被微信压缩；如需 100% 真原图发给客户，推荐使用「存相册发真原图」或「以原文件转发」",
                onClose: { router.dismissSheet() }
            )

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    selectionSummaryCard

                    if hasPrivateItems {
                        HStack(spacing: 8) {
                            Text("⚠️ 包含私密家庭照片 · 请再次确认不是发给客户！")
                                .font(.system(size: 12.5, weight: .bold))
                                .foregroundStyle(.white)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                                .fill(Color(hex: 0x991B1B, opacity: 0.92))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                                .strokeBorder(Color(hex: 0xFCA5A5, opacity: 0.6), lineWidth: 1)
                        )
                    }

                    if isSending {
                        progressIndicatorCard
                    }

                    if let result = lastResult, !isSending {
                        resultBannerCard(result)
                    }

                    // Three D4-A Channel Buttons
                    VStack(spacing: 10) {
                        channelActionCard(
                            channel: .saveAlbumOriginal,
                            title: "⚡ 存相册发真原图（含剪贴板）",
                            badgeText: "推荐 · 不压缩",
                            subtitle: "无损写入「\(MediaFormatSets.tempSendAlbumName)」相册最新位置（单图同步无损写入剪贴板）→ 微信点 +→相册 勾原图发",
                            fillColor: PMColor.wechatGreenDark,
                            borderColor: PMColor.speedEmerald
                        )

                        channelActionCard(
                            channel: .quickForward,
                            title: "📤 快捷转发（系统分享）",
                            badgeText: "快捷预览",
                            subtitle: "下载 1–9 张原图/视频后直接拉起 iOS 系统分享，可转发至微信 / 企微 / 隔空投送",
                            fillColor: PMColor.secondaryButtonFill,
                            borderColor: PMColor.secondaryButtonBorder
                        )

                        channelActionCard(
                            channel: .originalFileForward,
                            title: "📎 以原文件转发",
                            badgeText: "零压缩文档",
                            subtitle: "保留原文件名以无损原字节文档拉起系统分享，彻底绕过微信图片压缩",
                            fillColor: Color(hex: 0x1E3A5F),
                            borderColor: PMColor.accentTeal
                        )
                    }
                }
                .padding(.bottom, 6)
            }

            PMFilledButton(
                lastResult?.ok == true ? "完成" : "取消",
                backgroundColor: PMColor.secondaryButtonFill,
                foregroundColor: PMColor.textSoftWhite,
                borderColor: PMColor.secondaryButtonBorder,
                height: 44,
                isDisabled: isSending
            ) {
                router.dismissSheet()
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(PMColor.bgModal.ignoresSafeArea())
        .interactiveDismissDisabled(isSending)
    }

    // MARK: - Cards

    private var selectionSummaryCard: some View {
        let videoCount = effectiveBatch.filter(\.isVideo).count
        let gifCount = effectiveBatch.filter(\.isGif).count
        let imageCount = effectiveBatch.count - videoCount - gifCount

        var breakdownParts: [String] = []
        if imageCount > 0 { breakdownParts.append("🖼️ \(imageCount) 图") }
        if gifCount > 0 { breakdownParts.append("🎞️ \(gifCount) GIF") }
        if videoCount > 0 { breakdownParts.append("🎬 \(videoCount) 视频") }
        let breakdown = breakdownParts.joined(separator: " · ")

        return PMDarkCard(horizontalPadding: 14, verticalPadding: 11, fillColor: PMColor.surfaceInset) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 8) {
                    Text("已选中 \(effectiveBatch.count) 项素材")
                        .font(PMFont.rowTitleCompact)
                        .foregroundStyle(PMColor.textPrimary)

                    if totalBytes > 0 {
                        PMBadge(
                            text: ByteFormatters.formatBytes(totalBytes),
                            foregroundColor: PMColor.accentTeal,
                            backgroundColor: Color(hex: 0x102235),
                            borderColor: PMColor.accentTeal.opacity(0.4)
                        )
                    }

                    Spacer(minLength: 0)

                    if appState.tempSendCount > 0 {
                        Text("临时相册 \(appState.tempSendCount) 项")
                            .font(PMFont.caption)
                            .foregroundStyle(PMColor.textSecondary)
                    }
                }

                if !breakdown.isEmpty {
                    Text(breakdown)
                        .font(PMFont.caption)
                        .foregroundStyle(PMColor.textSlate)
                }

                if items.count > WeChatShareBridge.maxBatchCount {
                    Text("单次发图上限 \(WeChatShareBridge.maxBatchCount) 项，本次将发送前 \(WeChatShareBridge.maxBatchCount) 项。")
                        .font(PMFont.caption)
                        .foregroundStyle(PMColor.accentOrange)
                }

                if hasColdItems {
                    Text("☁️ 包含云盘冷存素材，发送前会自动无损回源拉取，请稍候片刻。")
                        .font(PMFont.caption)
                        .foregroundStyle(PMColor.accentTeal)
                }
            }
        }
    }

    private var progressIndicatorCard: some View {
        let fraction: Double = progressTotal > 0
            ? min(1.0, max(0.0, Double(progressCurrent) / Double(progressTotal)))
            : 0
        let channelName = activeChannel?.title ?? "准备素材"

        return PMDarkCard(fillColor: Color(hex: 0x102235), borderColor: PMColor.accentBlue.opacity(0.55)) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    ProgressView()
                        .tint(PMColor.accentTeal)
                        .scaleEffect(0.85)
                    Text("\(channelName) · 正在处理 \(max(1, progressCurrent)) / \(max(1, progressTotal))")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(PMColor.textPrimary)
                        .lineLimit(1)
                }

                ProgressView(value: fraction)
                    .tint(PMColor.accentTeal)

                Text(hasColdItems ? "正在回源下载 100% 无损原件并写入..." : "正在下载原件并准备转发通道...")
                    .font(PMFont.caption)
                    .foregroundStyle(PMColor.textSlate)
            }
            .padding(.vertical, 4)
        }
    }

    private func resultBannerCard(_ result: WeChatSendResult) -> some View {
        PMDarkCard(
            fillColor: result.ok ? Color(hex: 0x0D2818) : Color(hex: 0x32161B),
            borderColor: result.ok ? PMColor.accentGreen.opacity(0.6) : PMColor.accentRed.opacity(0.6)
        ) {
            VStack(alignment: .leading, spacing: 4) {
                Text(result.ok ? result.message : "⚠️ \(result.error)")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(result.ok ? PMColor.textPrimary : Color(hex: 0xFECACA))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 2)
        }
    }

    private func channelActionCard(
        channel: WeChatSendChannel,
        title: String,
        badgeText: String,
        subtitle: String,
        fillColor: Color,
        borderColor: Color
    ) -> some View {
        let isChannelActive = activeChannel == channel
        return Button {
            PMHaptics.selection()
            triggerSend(via: channel)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.system(size: 14.5, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.88)

                    Spacer(minLength: 0)

                    if isChannelActive {
                        ProgressView()
                            .tint(.white)
                            .scaleEffect(0.8)
                    } else {
                        PMBadge(
                            text: badgeText,
                            foregroundColor: .white,
                            backgroundColor: Color.white.opacity(0.16)
                        )
                    }
                }

                Text(subtitle)
                    .font(PMFont.caption)
                    .foregroundStyle(Color(hex: 0xCBD5E1))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: PMRadius.album, style: .continuous)
                    .fill(fillColor.opacity(isSending && !isChannelActive ? 0.5 : 1.0))
            )
            .overlay(
                RoundedRectangle(cornerRadius: PMRadius.album, style: .continuous)
                    .strokeBorder(borderColor.opacity(0.75), lineWidth: 1)
            )
        }
        .buttonStyle(PMPressableButtonStyle(scaleDown: 0.97))
        .disabled(isSending || effectiveBatch.isEmpty)
    }

    // MARK: - Dispatch

    private func triggerSend(via channel: WeChatSendChannel) {
        guard !isSending, !effectiveBatch.isEmpty else { return }
        activeChannel = channel
        progressCurrent = 1
        progressTotal = effectiveBatch.count
        lastResult = nil

        Task {
            let result = await container.weChatShareBridge.send(
                items: effectiveBatch,
                via: channel
            ) { current, total in
                self.progressCurrent = current
                self.progressTotal = total
            }

            let updatedTempCount = await container.weChatShareBridge.tempSendCount()
            appState.tempSendCount = updatedTempCount
            activeChannel = nil
            lastResult = result

            if result.ok {
                NotificationCenter.default.post(name: .pmGalleryBatchActionDidComplete, object: nil)
                PMHaptics.success()
                toastCenter.showSuccess(result.message)
                // Channel A does not present a child UIActivityViewController on top of this sheet,
                // so we can dismiss cleanly right away; Channels B/C keep this sheet mounted underneath
                // the presented UIActivityViewController to prevent UIKit dismissal collision.
                if channel == .saveAlbumOriginal {
                    router.dismissSheet()
                }
            } else {
                PMHaptics.error()
                toastCenter.showError(result.error.isEmpty ? "发送失败" : result.error)
            }
        }
    }
}
