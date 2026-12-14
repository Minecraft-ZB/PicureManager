import PictureManagerCore
import SwiftUI

/// Complete 13-item metadata inspector sheet with one-tap copy per field and copy-all summary.
public struct ItemDetailSheet: View {
    public let item: PictureItem

    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var toastCenter: PMToastCenter

    public init(item: PictureItem) {
        self.item = item
    }

    private struct DetailRow: Identifiable {
        let id: Int
        let label: String
        let value: String
        let accentColor: Color?
    }

    private var detailRows: [DetailRow] {
        let fileName = item.origName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? item.displayTitle()
            : item.origName

        let libName = item.libraryName.isEmpty
            ? (appState.libraries.first(where: { $0.id == item.libraryId })?.name ?? (item.libraryId.isEmpty ? "默认图库" : item.libraryId))
            : item.libraryName
        let folderName = item.folder.isEmpty ? "未分类" : item.folder
        let libraryDisplay = "\(libName) · 目录：\(folderName)"

        let resolutionDisplay = (item.width > 0 && item.height > 0)
            ? "\(item.width) × \(item.height) px"
            : "未知分辨率"

        let sizeDisplay = item.sizeBytes > 0
            ? "\(ByteFormatters.formatBytes(item.sizeBytes))（原件无损 · \(item.sizeBytes) B）"
            : "未知体积"

        let extUpper = item.ext.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let formatDisplay = "\(extUpper.isEmpty ? "-" : extUpper) · \(item.mime.isEmpty ? "-" : item.mime)（\(item.mediaKind)）"

        let durationDisplay: String
        if item.durationMs > 0 {
            let secs = Double(item.durationMs) / 1000.0
            durationDisplay = "\(item.formatDuration())（\(String(format: "%.1f", secs)) 秒）"
        } else {
            durationDisplay = item.isVideo ? "未知时长" : "静态媒体（无时长）"
        }

        let timeDisplay = buildTimeDisplay()
        let storageDisplay = ViewerUtilities.describeStorageStatus(
            hotPresent: item.hotPresent,
            coldStatus: item.coldStatus
        )
        let tagStatusDisplay = buildTagStatusDisplay()
        let starSendDisplay = buildStarAndSendDisplay()
        let carModDisplay = buildCarModMetadataDisplay()
        let summaryAndTagsDisplay = buildSummaryAndTagsDisplay()
        let identityDisplay = buildIdentityDisplay()

        return [
            DetailRow(id: 1, label: "文件名", value: fileName, accentColor: nil),
            DetailRow(id: 2, label: "所属图库", value: libraryDisplay, accentColor: nil),
            DetailRow(id: 3, label: "尺寸分辨率", value: resolutionDisplay, accentColor: nil),
            DetailRow(id: 4, label: "文件体积", value: sizeDisplay, accentColor: nil),
            DetailRow(id: 5, label: "格式 / MIME", value: formatDisplay, accentColor: nil),
            DetailRow(id: 6, label: "媒体时长", value: durationDisplay, accentColor: nil),
            DetailRow(id: 7, label: "拍摄 / 入库时间", value: timeDisplay, accentColor: nil),
            DetailRow(
                id: 8,
                label: "热 / 冷存储状态",
                value: storageDisplay,
                accentColor: item.hotPresent ? PMColor.accentGreen : PMColor.accentTeal
            ),
            DetailRow(id: 9, label: "打标状态", value: tagStatusDisplay, accentColor: nil),
            DetailRow(
                id: 10,
                label: "收藏 / 发送次数",
                value: starSendDisplay,
                accentColor: item.starred ? PMColor.accentOrange : nil
            ),
            DetailRow(id: 11, label: "品牌 / 车型 / 套件 / 部位 / 颜色", value: carModDisplay, accentColor: nil),
            DetailRow(id: 12, label: "摘要与标签", value: summaryAndTagsDisplay, accentColor: nil),
            DetailRow(id: 13, label: "SHA / ID 标识", value: identityDisplay, accentColor: PMColor.textSlate),
        ]
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ViewerSheetHeader(
                title: "ⓘ 媒体详情",
                subtitle: "轻点任意一行即可一键复制对应字段内容",
                onClose: { router.dismissSheet() }
            ) {
                Button {
                    copyAllDetails()
                } label: {
                    Text("📋 复制全部")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(PMColor.accentTeal)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            Capsule(style: .continuous)
                                .fill(PMColor.bgElevated)
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(PMColor.accentBlue.opacity(0.45), lineWidth: 1)
                        )
                }
                .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))
            }

            if item.isPrivate {
                HStack(spacing: 8) {
                    Text("🔒 私密家庭照片")
                        .font(PMFont.buttonCompact)
                        .foregroundStyle(.white)
                    Spacer(minLength: 0)
                    Text("请勿误发给客户")
                        .font(PMFont.caption)
                        .foregroundStyle(Color(hex: 0xFECACA))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                        .fill(Color(hex: 0x7F1D1D, opacity: 0.85))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: PMRadius.button, style: .continuous)
                        .strokeBorder(PMColor.accentRed.opacity(0.6), lineWidth: 1)
                )
            }

            ScrollView(showsIndicators: false) {
                PMDarkCard(horizontalPadding: 14, verticalPadding: 4) {
                    ForEach(Array(detailRows.enumerated()), id: \.element.id) { index, row in
                        if index > 0 {
                            PMGroupedDivider(insetLeading: 0)
                        }
                        detailRowView(row)
                    }
                }
                .padding(.bottom, 8)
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
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(PMColor.bgModal.ignoresSafeArea())
    }

    private func detailRowView(_ row: DetailRow) -> some View {
        Button {
            ViewerUtilities.copyToClipboard(row.value, label: "「\(row.label)」", toastCenter: toastCenter)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(row.label)
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(PMColor.textSecondary)

                    Text(row.value)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(row.accentColor ?? PMColor.textPrimary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: "doc.on.doc")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(PMColor.textMuted)
                    .padding(.top, 2)
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Field Formatters

    private func buildTimeDisplay() -> String {
        var segments: [String] = []
        if !item.cap.isEmpty {
            segments.append("记录：\(item.cap)")
        }
        if item.takenAtMs > 0 {
            segments.append("拍摄：\(ViewerUtilities.formatTimestampMs(item.takenAtMs))")
        }
        if item.uploadedAtMs > 0 {
            segments.append("入库：\(ViewerUtilities.formatTimestampMs(item.uploadedAtMs))")
        }
        return segments.isEmpty ? "未知时间" : segments.joined(separator: "\n")
    }

    private func buildTagStatusDisplay() -> String {
        let statusText = ViewerUtilities.describeTagStatus(item.tagStatus)
        if !item.tagProfile.isEmpty {
            let profileLabel = TagProfile.fromRaw(item.tagProfile).shortBadgeLabel
            return "\(statusText)（模板：\(profileLabel)）"
        }
        return statusText
    }

    private func buildStarAndSendDisplay() -> String {
        let starText = item.starred ? "⭐ 已收藏置顶" : "未收藏"
        var sendText = item.sendCount > 0 ? "已发送 \(item.sendCount) 次" : "尚未发送"
        if item.lastSentAtMs > 0 {
            sendText += "（最近：\(ViewerUtilities.formatTimestampMs(item.lastSentAtMs))）"
        }
        return "\(starText) · \(sendText)"
    }

    private func buildCarModMetadataDisplay() -> String {
        var lines: [String] = []
        let vehicle = [item.brand, item.model, item.year, item.kit]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != "未知" }
        if !vehicle.isEmpty {
            lines.append("车型/套件：\(vehicle.joined(separator: " · "))")
        }
        let validParts = item.parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        if !validParts.isEmpty {
            lines.append("部位：\(validParts.joined(separator: "、"))")
        }
        let cleanColor = item.color.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanColor.isEmpty && cleanColor != "未知" {
            lines.append("颜色：\(cleanColor)")
        }
        return lines.isEmpty ? "暂无结构化车型/部位识别信息" : lines.joined(separator: "\n")
    }

    private func buildSummaryAndTagsDisplay() -> String {
        var lines: [String] = []
        if !item.summary.isEmpty {
            lines.append("摘要：\(item.summary)")
        }
        if !item.userTags.isEmpty {
            lines.append("人工标签：\(item.userTags.joined(separator: " · "))")
        }
        if !item.blockedTags.isEmpty {
            lines.append("已屏蔽错词：\(item.blockedTags.joined(separator: " · "))")
        }
        if !item.aliases.isEmpty {
            lines.append("别名：\(item.aliases.prefix(12).joined(separator: " · "))")
        }
        if !item.ocrText.isEmpty {
            lines.append("文字 OCR：\(String(item.ocrText.prefix(120)))")
        }
        return lines.isEmpty ? "暂无摘要或人工标签" : lines.joined(separator: "\n")
    }

    private func buildIdentityDisplay() -> String {
        var lines: [String] = [
            "ID：\(item.id.isEmpty ? "-" : item.id)",
        ]
        if !item.libraryId.isEmpty {
            lines.append("库 ID：\(item.libraryId)")
        }
        if !item.dhash.isEmpty {
            lines.append("dHash：\(item.dhash)")
        }
        return lines.joined(separator: "\n")
    }

    private func copyAllDetails() {
        let fullText = detailRows
            .map { "\($0.label)：\($0.value)" }
            .joined(separator: "\n")
        ViewerUtilities.copyToClipboard(fullText, label: "全部媒体详情", toastCenter: toastCenter)
    }
}
