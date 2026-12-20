import Foundation
import PictureManagerCore
import SwiftUI
import UIKit

// MARK: - iOS 16 Native Multi-Line Wrapping Flow Layout

/// Native SwiftUI `Layout` (iOS 16.0+) that wraps tag pills and chips across multiple lines.
struct ViewerFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 6

    struct CacheData {
        var rows: [[(index: Int, size: CGSize)]] = []
        var totalHeight: CGFloat = 0
        var totalWidth: CGFloat = 0
    }

    func makeCache(subviews: Subviews) -> CacheData {
        _ = subviews
        return CacheData()
    }

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout CacheData
    ) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let computed = computeLayout(maxWidth: maxWidth, subviews: subviews)
        cache = computed
        let finalWidth = proposal.width ?? computed.totalWidth
        return CGSize(width: finalWidth, height: computed.totalHeight)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout CacheData
    ) {
        _ = proposal
        let layout = cache.rows.isEmpty
            ? computeLayout(maxWidth: bounds.width, subviews: subviews)
            : cache

        var cursorY = bounds.minY
        for row in layout.rows {
            var cursorX = bounds.minX
            var rowHeight: CGFloat = 0
            for entry in row {
                let subview = subviews[entry.index]
                let subProposal = ProposedViewSize(width: entry.size.width, height: entry.size.height)
                subview.place(
                    at: CGPoint(x: cursorX, y: cursorY),
                    anchor: .topLeading,
                    proposal: subProposal
                )
                cursorX += entry.size.width + horizontalSpacing
                rowHeight = max(rowHeight, entry.size.height)
            }
            cursorY += rowHeight + verticalSpacing
        }
    }

    private func computeLayout(maxWidth: CGFloat, subviews: Subviews) -> CacheData {
        var rows: [[(index: Int, size: CGSize)]] = []
        var currentRow: [(index: Int, size: CGSize)] = []
        var currentRowWidth: CGFloat = 0
        var currentRowHeight: CGFloat = 0
        var totalHeight: CGFloat = 0
        var widestRow: CGFloat = 0

        let effectiveMaxWidth = maxWidth.isFinite ? max(1, maxWidth) : CGFloat.greatestFiniteMagnitude

        for (index, subview) in subviews.enumerated() {
            let measured = subview.sizeThatFits(
                ProposedViewSize(width: effectiveMaxWidth, height: nil)
            )
            let itemWidth = min(measured.width, effectiveMaxWidth)
            let itemSize = CGSize(width: itemWidth, height: measured.height)

            let spacingNeeded = currentRow.isEmpty ? 0 : horizontalSpacing
            if !currentRow.isEmpty && (currentRowWidth + spacingNeeded + itemWidth) > effectiveMaxWidth {
                rows.append(currentRow)
                totalHeight += currentRowHeight + verticalSpacing
                widestRow = max(widestRow, currentRowWidth)
                currentRow = [(index, itemSize)]
                currentRowWidth = itemWidth
                currentRowHeight = itemSize.height
            } else {
                currentRow.append((index, itemSize))
                currentRowWidth += spacingNeeded + itemWidth
                currentRowHeight = max(currentRowHeight, itemSize.height)
            }
        }

        if !currentRow.isEmpty {
            rows.append(currentRow)
            totalHeight += currentRowHeight
            widestRow = max(widestRow, currentRowWidth)
        }

        return CacheData(rows: rows, totalHeight: totalHeight, totalWidth: widestRow)
    }
}

// MARK: - Unified Cupertino Dark Sheet Header

/// Consistent dark modal header used across all Viewer business sheets.
struct ViewerSheetHeader<TrailingContent: View>: View {
    let title: String
    let subtitle: String?
    let onClose: () -> Void
    private let trailing: TrailingContent

    init(
        title: String,
        subtitle: String? = nil,
        onClose: @escaping () -> Void,
        @ViewBuilder trailing: () -> TrailingContent
    ) {
        self.title = title
        self.subtitle = subtitle
        self.onClose = onClose
        self.trailing = trailing()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 8) {
                Text(title)
                    .font(PMFont.modalTitleLarge)
                    .foregroundStyle(PMColor.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                Spacer(minLength: 0)

                trailing

                Button {
                    PMHaptics.light()
                    onClose()
                } label: {
                    Text("✕")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(PMColor.textSecondary)
                        .frame(width: 30, height: 30)
                        .background(
                            Circle()
                                .fill(PMColor.bgElevated)
                        )
                        .overlay(
                            Circle()
                                .strokeBorder(PMColor.divider, lineWidth: 1)
                        )
                }
                .buttonStyle(PMPressableButtonStyle(scaleDown: 0.90))
                .accessibilityLabel("关闭")
            }

            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(PMFont.caption)
                    .foregroundStyle(PMColor.textSecondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

extension ViewerSheetHeader where TrailingContent == EmptyView {
    init(
        title: String,
        subtitle: String? = nil,
        onClose: @escaping () -> Void
    ) {
        self.init(title: title, subtitle: subtitle, onClose: onClose) {
            EmptyView()
        }
    }
}

// MARK: - Tag Parsing & Formatting Utilities

enum ViewerUtilities {
    static let bareExtensionNoise: Set<String> = [
        "jpg", "jpeg", "png", "webp", "heic", "heif", "bmp", "avif",
        "gif", "mp4", "mov", "mkv", "webm", "3gp", "m4v",
    ]

    /// Parses comma / Chinese comma / ideological comma / semicolon / whitespace delimited tags,
    /// preserving insertion order and removing duplicates (1:1 aligned with Android `parseTagsInput`).
    static func parseTagsInput(_ raw: String) -> [String] {
        let separators = CharacterSet(charactersIn: ",，、;； \n\t\r")
        var seen = Set<String>()
        var result: [String] = []
        for token in raw.components(separatedBy: separators) {
            let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            result.append(trimmed)
        }
        return result
    }

    /// Collects non-noise AI recognition tags from a `PictureItem` in stable display order.
    static func extractRawAITags(from item: PictureItem, includeBlocked: Bool = true) -> [String] {
        var seen = Set<String>()
        var result: [String] = []

        func appendIfValid(_ raw: String, filterExtensions: Bool) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != "未知" else { return }
            if filterExtensions && bareExtensionNoise.contains(trimmed.lowercased()) {
                return
            }
            if seen.insert(trimmed).inserted {
                result.append(trimmed)
            }
        }

        for scalar in [item.brand, item.model, item.year, item.kit, item.color] {
            appendIfValid(scalar, filterExtensions: false)
        }
        for part in item.parts {
            appendIfValid(part, filterExtensions: true)
        }
        for alias in item.aliases {
            appendIfValid(alias, filterExtensions: true)
        }
        if includeBlocked {
            for blocked in item.blockedTags {
                appendIfValid(blocked, filterExtensions: false)
            }
        }
        return result
    }

    /// Formats a Unix millisecond timestamp into a readable local date/time string.
    static func formatTimestampMs(_ ms: Int64) -> String {
        guard ms > 0 else { return "" }
        let date = Date(timeIntervalSince1970: Double(ms) / 1000.0)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }

    /// Formats a share link expiration timestamp (`expiresAtMs == 0` -> 永久有效).
    static func formatShareExpiry(_ expiresAtMs: Int64) -> String {
        guard expiresAtMs > 0 else { return "永久有效" }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let diffMs = expiresAtMs - nowMs
        if diffMs <= 0 {
            return "已过期"
        }
        let days = Int(ceil(Double(diffMs) / 86_400_000.0))
        if days <= 1 {
            let hours = max(1, Int(ceil(Double(diffMs) / 3_600_000.0)))
            return "剩余约 \(hours) 小时"
        }
        return "剩余 \(days) 天"
    }

    /// Formats playback seconds into `mm:ss` (or `h:mm:ss` for >= 1 hour).
    static func formatVideoClock(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds > 0 else { return "00:00" }
        let totalSeconds = Int(seconds.rounded(.down))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let secs = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }

    /// Resolves a relative API media URL against the configured server URL.
    static func resolveMediaURL(serverUrl: String, relativeOrAbsolute: String) -> URL? {
        let trimmed = relativeOrAbsolute.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
            return URL(string: trimmed)
        }
        let base = AppPreferencesSnapshot.normalizeServerURL(serverUrl)
        guard !base.isEmpty else { return nil }
        let path = trimmed.hasPrefix("/") ? trimmed : "/\(trimmed)"
        return URL(string: "\(base)\(path)")
    }

    /// Resolves human-readable tagging status string for `ItemDetailSheet`.
    static func describeTagStatus(_ status: String) -> String {
        switch status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "done":
            return "已完成打标"
        case "pending", "queued":
            return "排队待打标"
        case "processing", "running":
            return "AI 识别中"
        case "manual", "manual_only":
            return "仅手动打标"
        case "failed", "error":
            return "打标失败"
        case "skipped":
            return "已跳过"
        default:
            return status.isEmpty ? "未知" : status
        }
    }

    /// Resolves human-readable storage tier status string.
    static func describeStorageStatus(hotPresent: Bool, coldStatus: String) -> String {
        let cold = coldStatus.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if hotPresent {
            switch cold {
            case "archived", "synced", "backed_up", "both":
                return "⚡ 高速热盘 + ☁️ 云盘双备份（秒发）"
            default:
                return "⚡ 广州高速热盘（秒发）"
            }
        }
        return "☁️ 云盘冷存（发图/查看自动回源）"
    }

    /// Unified thumbnail cache key shared across QuickSearchWorkbench, Gallery grid, and Viewer.
    /// Uses `"t_\(item.uniqueKey)"` whenever `libraryId` is non-empty to prevent cross-library ID collisions,
    /// falling back to `"t_\(item.id)"` only when `libraryId` is empty.
    static func thumbnailCacheKey(for item: PictureItem) -> String {
        item.libraryId.isEmpty ? "t_\(item.id)" : "t_\(item.uniqueKey)"
    }

    /// Unified HD preview cache key preventing cross-library ID collisions.
    static func previewCacheKey(for item: PictureItem) -> String {
        item.libraryId.isEmpty ? "p_\(item.id)" : "p_\(item.uniqueKey)"
    }

    /// Copies text to system pasteboard with tactile feedback and toast confirmation.
    @MainActor
    static func copyToClipboard(
        _ text: String,
        label: String,
        toastCenter: PMToastCenter
    ) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else {
            toastCenter.showWarning("没有可复制的内容")
            return
        }
        UIPasteboard.general.string = clean
        PMHaptics.selection()
        toastCenter.showSuccess("已复制\(label)")
    }
}

extension Notification.Name {
    /// Broadcast by batch modal sheets (`BatchTagSheet`, `TransferSheet`, `DownloadAlbumSheet`,
    /// `ImageHostShareSheet`, `WeChatSendSheet`) when a batch operation completes so Gallery exits multi-select.
    static let pmGalleryBatchActionDidComplete = Notification.Name("com.qubaobao.gallery.batchActionDidComplete")
}
