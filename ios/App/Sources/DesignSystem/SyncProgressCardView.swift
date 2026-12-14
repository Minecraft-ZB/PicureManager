import PictureManagerCore
import SwiftUI

/// 1:1 Cupertino Dark Mode port of Android `SyncProgressCardView.kt`.
/// Shared between Home (Tab 0), Sync Center sheet, and Settings (Tab 2).
public struct SyncProgressCardView: View {
    public let progress: SyncProgress
    public var alwaysVisible: Bool
    public var onCancel: () -> Void

    @State private var indeterminatePhase: CGFloat = -0.35

    public init(
        progress: SyncProgress,
        alwaysVisible: Bool = false,
        onCancel: @escaping () -> Void
    ) {
        self.progress = progress
        self.alwaysVisible = alwaysVisible
        self.onCancel = onCancel
    }

    private var shouldShow: Bool {
        if alwaysVisible {
            return true
        }
        return progress.running || progress.phase != .idle || progress.message != "未同步"
    }

    private var accentColor: Color {
        if progress.running {
            return PMColor.accentBlue
        }
        switch progress.phase {
        case .done:
            return PMColor.accentGreen
        case .error, .cancelled:
            return PMColor.accentOrange
        default:
            return PMColor.accentBlue
        }
    }

    private var stageBadgeText: String {
        switch progress.phase {
        case .idle:
            return "就绪"
        case .scanning:
            return "扫描"
        case .checking:
            return "去重"
        case .uploading:
            return "上传中"
        case .done:
            return "已完成"
        case .cancelled:
            return "已暂停"
        case .error:
            return "提示"
        }
    }

    private var headerTitle: String {
        let trimmedLib = progress.targetLibName.trimmingCharacters(in: .whitespacesAndNewlines)
        let libLabel = trimmedLib.isEmpty ? "云端图库" : "「\(trimmedLib)」"
        if progress.running {
            switch progress.phase {
            case .scanning:
                return "🔍 正在扫描本地相册..."
            case .checking:
                return "⚡ 正在校验去重 → \(libLabel)"
            default:
                return "🚀 正在无损上传 → \(libLabel)"
            }
        }
        switch progress.phase {
        case .done:
            return "✅ \(libLabel) 无损同步完成"
        case .cancelled:
            return "⏹ 同步已暂停"
        case .error:
            return "⚠️ 同步提示"
        default:
            return progress.message
        }
    }

    private var showMetrics: Bool {
        progress.totalFiles > 0 || progress.totalBytes > 0
    }

    private var isIndeterminate: Bool {
        progress.running && progress.phase == .scanning && !showMetrics
    }

    private var percentLabel: String {
        if isIndeterminate {
            return "扫描中"
        }
        if showMetrics || progress.phase == .done {
            return "\(progress.percent)%"
        }
        return ""
    }

    private var pendingMetricValue: String {
        if progress.running {
            return "剩 \(progress.pendingFiles) / \(progress.totalFiles) 个"
        }
        return "已处理 \(progress.completedFiles)/\(progress.totalFiles)"
    }

    private var sizeMetricValue: String {
        if progress.running {
            let rem = ByteFormatters.formatBytes(progress.remainingBytes)
            let tot = ByteFormatters.formatBytes(progress.totalBytes)
            return "\(rem) / \(tot)"
        }
        return "共 \(ByteFormatters.formatBytes(progress.totalBytes))"
    }

    private var speedMetricValue: String {
        if progress.running && progress.speedBytesPerSec > 0 {
            return ByteFormatters.formatSpeed(progress.speedBytesPerSec)
        }
        if progress.running {
            return "校验中..."
        }
        if progress.speedBytesPerSec > 0 {
            return "均速 \(ByteFormatters.formatSpeed(progress.speedBytesPerSec))"
        }
        return "极速秒传"
    }

    private var speedMetricColor: Color {
        if progress.running && progress.speedBytesPerSec > 0 {
            return PMColor.speedEmerald
        }
        return Color(hex: 0xF1F5F9)
    }

    private var footerText: String {
        let trimmedFile = progress.currentFileName.trimmingCharacters(in: .whitespacesAndNewlines)
        if progress.running && !trimmedFile.isEmpty {
            let etaText = ByteFormatters.formatETA(progress.etaSeconds)
            let etaSuffix = etaText.isEmpty ? "" : " · \(etaText)"
            let failedSuffix = progress.failedCount > 0 ? " · 失败 \(progress.failedCount)" : ""
            return "当前：\(trimmedFile) · 新增 \(progress.uploadedCount) · 跳过 \(progress.skippedCount)\(failedSuffix)\(etaSuffix)"
        }
        if !progress.running && (progress.uploadedCount > 0 || progress.skippedCount > 0 || progress.failedCount > 0) {
            let failedSuffix = progress.failedCount > 0 ? " · 失败 \(progress.failedCount)" : ""
            if progress.message.contains("新增") || progress.message.contains("跳过") {
                return progress.message
            }
            return "\(progress.message)（新增 \(progress.uploadedCount) · 跳过 \(progress.skippedCount)\(failedSuffix)）"
        }
        return progress.message
    }

    public var body: some View {
        if shouldShow {
            VStack(alignment: .leading, spacing: 0) {
                // Row 1: Stage badge + Title + Percentage + Stop button
                HStack(spacing: 6) {
                    PMBadge(
                        text: stageBadgeText,
                        foregroundColor: accentColor,
                        backgroundColor: accentColor.opacity(0.16),
                        borderColor: accentColor.opacity(0.35)
                    )

                    Text(headerTitle)
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(PMColor.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if !percentLabel.isEmpty {
                        Text(percentLabel)
                            .font(.system(size: 14, weight: .bold).monospacedDigit())
                            .foregroundStyle(accentColor)
                            .padding(.leading, 4)
                    }

                    if progress.running {
                        Button {
                            PMHaptics.warning()
                            onCancel()
                        } label: {
                            Text("⏹ 停止")
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(PMColor.accentRed, in: RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous))
                        }
                        .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))
                    }
                }

                // Row 2: Styled horizontal progress bar
                progressBarView
                    .padding(.top, 9)
                    .padding(.bottom, 10)

                // Row 3: 3-column live telemetry metrics strip
                if showMetrics {
                    HStack(spacing: 6) {
                        metricTile(
                            value: pendingMetricValue,
                            label: "待上传数量",
                            valueColor: PMColor.textPrimary
                        )
                        metricTile(
                            value: sizeMetricValue,
                            label: "待传 / 总大小",
                            valueColor: PMColor.textPrimary
                        )
                        .layoutPriority(1)
                        metricTile(
                            value: speedMetricValue,
                            label: "实时速度",
                            valueColor: speedMetricColor
                        )
                    }
                }

                // Row 4: Current file / counts / ETA footer
                Text(footerText)
                    .font(PMFont.caption)
                    .foregroundStyle(PMColor.textSlate)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .padding(.top, 8)
                    .padding(.horizontal, 2)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: PMRadius.card, style: .continuous)
                    .fill(PMColor.bgCard)
            )
            .overlay(
                RoundedRectangle(cornerRadius: PMRadius.card, style: .continuous)
                    .strokeBorder(accentColor.opacity(0.85), lineWidth: 1)
            )
            .transition(.opacity.combined(with: .move(edge: .top)))
        }
    }

    private var progressBarView: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(PMColor.divider)

                if isIndeterminate {
                    Capsule()
                        .fill(accentColor)
                        .frame(width: width * 0.35)
                        .offset(x: indeterminatePhase * width)
                        .onAppear {
                            indeterminatePhase = -0.35
                            withAnimation(.easeInOut(duration: 1.05).repeatForever(autoreverses: false)) {
                                indeterminatePhase = 1.0
                            }
                        }
                } else {
                    let fraction = CGFloat(min(100, max(0, progress.percent))) / 100.0
                    Capsule()
                        .fill(accentColor)
                        .frame(width: max(fraction > 0 ? 6 : 0, width * fraction))
                        .animation(PMAnimation.appleEaseOut(duration: 0.22), value: progress.percent)
                }
            }
            .clipShape(Capsule())
        }
        .frame(height: 7)
    }

    private func metricTile(value: String, label: String, valueColor: Color) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(PMFont.metricValue.monospacedDigit())
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(label)
                .font(PMFont.metricLabel)
                .foregroundStyle(PMColor.textSecondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 6)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: PMRadius.segmentedOuter, style: .continuous)
                .fill(PMColor.surfaceInset)
        )
        .overlay(
            RoundedRectangle(cornerRadius: PMRadius.segmentedOuter, style: .continuous)
                .strokeBorder(PMColor.divider, lineWidth: 1)
        )
    }
}
