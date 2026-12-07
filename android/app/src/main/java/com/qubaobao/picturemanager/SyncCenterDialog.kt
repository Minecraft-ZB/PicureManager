package com.qubaobao.picturemanager

import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.Typeface
import android.net.Uri
import android.os.Build
import android.text.Editable
import android.text.TextUtils
import android.text.TextWatcher
import android.view.Gravity
import android.view.View
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import androidx.appcompat.app.AlertDialog
import java.util.Locale

/**
 * Cupertino Dark-Mode Local Lossless Sync Center:
 * - Instant zero-flash opening (renders inline dark loader if albums are still scanning, or instant cached list)
 * - Hierarchical Master + Indented Child switches:
 *     1. 自动上传总开关 -> 子项「仅在 Wi-Fi 下自动上传」
 *     2. 媒体类型总开关 -> 子项「静态图片 (+6格式)」「GIF 动图」「视频文件 (+4格式)」
 * - Live album search, "Only Selected" pill, per-album counts & size preview, inline live progress card
 */
object SyncCenterDialog {

    private data class FormatOption(val key: String, val label: String)

    private val IMAGE_FORMAT_OPTIONS = listOf(
        FormatOption("jpg", "JPG"),
        FormatOption("png", "PNG"),
        FormatOption("webp", "WebP"),
        FormatOption("heic", "HEIC"),
        FormatOption("bmp", "BMP"),
        FormatOption("avif", "AVIF"),
    )

    private val VIDEO_FORMAT_OPTIONS = listOf(
        FormatOption("mp4", "MP4"),
        FormatOption("mov", "MOV"),
        FormatOption("mkv", "MKV"),
        FormatOption("webm", "WebM"),
    )

    class Handle(
        val dialog: AlertDialog,
        val updateFolders: (List<LocalFolderSummary>) -> Unit,
        val refreshCleanupUi: () -> Unit = {},
    )

    fun show(
        ctx: Context,
        initialFolders: List<LocalFolderSummary>?,
        uploadTargetName: String,
        onRequestTrashUris: ((List<Uri>, () -> Unit) -> Unit)? = null,
        onSaved: (startSyncNow: Boolean) -> Unit,
    ): Handle {
        val draftFolders = LinkedHashSet(Prefs.getSyncFolders(ctx))
        val pinnedEmptyFolders = LinkedHashSet(draftFolders)
        val draftImgFormats = LinkedHashSet(Prefs.getSyncImageFormats(ctx))
        val draftVideoFormats = LinkedHashSet(Prefs.getSyncVideoFormats(ctx))
        var allowImages = Prefs.isSyncImagesEnabled(ctx)
        var allowGif = Prefs.isSyncGifEnabled(ctx)
        var allowVideo = Prefs.isSyncVideoEnabled(ctx)
        var autoSyncEnabled = Prefs.isAutoSyncEnabled(ctx)
        var wifiOnlyEnabled = Prefs.isWifiOnlySync(ctx)
        var autoCleanEnabled = Prefs.isAutoCleanAfterTagEnabled(ctx)
        var autoCleanMode = Prefs.getAutoCleanMode(ctx)
        var autoCleanRequireCloud = Prefs.isAutoCleanRequireCloudArchive(ctx)
        var autoCleanIncludeManual = Prefs.isAutoCleanIncludeManual(ctx)
        var autoCleanUseSystemTrash = Prefs.isAutoCleanUseSystemTrash(ctx)
        var searchQuery = ""
        var onlySelectedMode = false
        var isScanningAlbums = initialFolders == null
        var currentFolders: List<LocalFolderSummary> = initialFolders ?: emptyList()

        val dm = ctx.resources.displayMetrics
        val maxBodyHeight = (dm.heightPixels * 0.65f).toInt().coerceAtLeast(UiKit.dp(ctx, 320))

        // Outer Cupertino dark modal card
        val modalRoot = LinearLayout(ctx).apply {
            orientation = LinearLayout.VERTICAL
            background = UiKit.roundedBg(ctx, UiKit.Colors.SURFACE_MODAL, UiKit.Colors.STROKE_SUBTLE, 22)
            isFocusable = true
            isFocusableInTouchMode = true
        }

        // ==================== Sticky Header ====================
        val header = LinearLayout(ctx).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(UiKit.dp(ctx, 18), UiKit.dp(ctx, 16), UiKit.dp(ctx, 14), UiKit.dp(ctx, 12))
        }
        val hdrCol = LinearLayout(ctx).apply { orientation = LinearLayout.VERTICAL }
        hdrCol.addView(TextView(ctx).apply {
            text = "本地相册无损同步"
            textSize = 18f
            setTextColor(UiKit.Colors.TEXT_PRIMARY)
            setTypeface(typeface, Typeface.BOLD)
        })
        val hasTarget = uploadTargetName.isNotBlank() && !uploadTargetName.contains("未勾选")
        hdrCol.addView(TextView(ctx).apply {
            text = if (hasTarget) "上传至「$uploadTargetName」· 100% 原文件无损" else "尚未勾选上传目标（请在「图库」⚙中开启）"
            textSize = 12f
            setTextColor(if (hasTarget) UiKit.Colors.TEAL else UiKit.Colors.ORANGE)
            setPadding(0, UiKit.dp(ctx, 3), 0, 0)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        })
        val closeBtn = TextView(ctx).apply {
            text = "✕"
            textSize = 14f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
            gravity = Gravity.CENTER
            background = UiKit.clickableBg(ctx, Color.parseColor("#252834"), Color.parseColor("#35394A"), 0, 16)
            UiKit.attachSpringPress(this, 0.90f)
        }
        header.addView(hdrCol, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply {
            rightMargin = UiKit.dp(ctx, 8)
        })
        header.addView(closeBtn, LinearLayout.LayoutParams(UiKit.dp(ctx, 30), UiKit.dp(ctx, 30)))
        modalRoot.addView(header)
        modalRoot.addView(UiKit.createHairlineDivider(ctx))

        // ==================== Scrollable Body ====================
        val scrollBody = ScrollView(ctx).apply {
            isVerticalScrollBarEnabled = false
            overScrollMode = View.OVER_SCROLL_ALWAYS
        }
        val bodyCol = LinearLayout(ctx).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(UiKit.dp(ctx, 14), UiKit.dp(ctx, 12), UiKit.dp(ctx, 14), UiKit.dp(ctx, 14))
        }

        // Inline Live Progress Card
        val inlineProgressCard = SyncProgressCardView(ctx)
        if (LocalSyncManager.lastProgress.running) {
            inlineProgressCard.render(LocalSyncManager.lastProgress)
        }
        bodyCol.addView(inlineProgressCard, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = UiKit.dp(ctx, 10) })

        // ---------- Card 1: Auto Sync Master + Indented Child ----------
        val ruleCard = UiKit.createGroupedCard(ctx, padH = 14, padV = 8)
        ruleCard.addView(TextView(ctx).apply {
            text = "自动上传"
            textSize = 12f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
            setTypeface(typeface, Typeface.BOLD)
            setPadding(UiKit.dp(ctx, 2), UiKit.dp(ctx, 2), 0, UiKit.dp(ctx, 2))
        })

        val autoChildGroup = UiKit.createNestedSubGroup(ctx, UiKit.Colors.GREEN)
        val autoChildCol = LinearLayout(ctx).apply { orientation = LinearLayout.VERTICAL }
        val (wifiRow, _) = UiKit.createSwitchRow(
            ctx = ctx,
            title = "仅在 Wi-Fi 下自动上传",
            subtitle = "开启后移动网络不触发后台自动同步",
            checked = wifiOnlyEnabled,
            accentColor = UiKit.Colors.BLUE,
            isChild = true,
        ) { wifiOnlyEnabled = it }
        autoChildCol.addView(wifiRow)
        autoChildGroup.addView(autoChildCol, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        UiKit.setSectionExpanded(autoChildGroup, autoSyncEnabled, animate = false)

        val (autoRow, _) = UiKit.createSwitchRow(
            ctx = ctx,
            title = "新增本地文件自动上传",
            subtitle = "所选相册新增媒体时后台自动无损同步",
            checked = autoSyncEnabled,
            accentColor = UiKit.Colors.GREEN,
        ) { checked ->
            autoSyncEnabled = checked
            UiKit.setSectionExpanded(autoChildGroup, checked, animate = true)
        }
        ruleCard.addView(autoRow)
        ruleCard.addView(autoChildGroup, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { topMargin = UiKit.dp(ctx, 2); bottomMargin = UiKit.dp(ctx, 4) })

        bodyCol.addView(ruleCard, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = UiKit.dp(ctx, 12) })

        // ---------- Card 1.5: Post-Tagging Auto Clean / Hide Local Photos ----------
        val cleanCard = UiKit.createGroupedCard(ctx, padH = 14, padV = 8)
        val cleanHdrRow = LinearLayout(ctx).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(UiKit.dp(ctx, 2), UiKit.dp(ctx, 2), UiKit.dp(ctx, 2), UiKit.dp(ctx, 2))
        }
        cleanHdrRow.addView(TextView(ctx).apply {
            text = "云端打标后清理/隐藏本地"
            textSize = 12f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
            setTypeface(typeface, Typeface.BOLD)
        }, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        val cleanBadge = TextView(ctx).apply {
            textSize = 11f
            setTypeface(typeface, Typeface.BOLD)
            setPadding(UiKit.dp(ctx, 8), UiKit.dp(ctx, 3), UiKit.dp(ctx, 8), UiKit.dp(ctx, 3))
        }
        cleanHdrRow.addView(cleanBadge)
        cleanCard.addView(cleanHdrRow)

        val cleanChildGroup = UiKit.createNestedSubGroup(ctx, UiKit.Colors.ORANGE)
        val cleanChildCol = LinearLayout(ctx).apply { orientation = LinearLayout.VERTICAL }

        val modeHintTv = TextView(ctx).apply {
            textSize = 11.5f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
            setPadding(UiKit.dp(ctx, 2), UiKit.dp(ctx, 6), UiKit.dp(ctx, 2), UiKit.dp(ctx, 6))
        }

        val allFilesPermBtn = TextView(ctx).apply {
            text = "🛡️ 开启「所有文件访问」以支持后台静默隐藏/清除 ›"
            textSize = 12f
            setTextColor(Color.parseColor("#64D2FF"))
            setTypeface(typeface, Typeface.BOLD)
            setPadding(UiKit.dp(ctx, 10), UiKit.dp(ctx, 8), UiKit.dp(ctx, 10), UiKit.dp(ctx, 8))
            background = UiKit.clickableBg(
                ctx, Color.parseColor("#11233A"), Color.parseColor("#1A3556"), UiKit.Colors.BLUE, 10
            )
            UiKit.attachSpringPress(this, 0.97f)
            setOnClickListener {
                UiKit.hapticTick(it)
                LocalSyncManager.openAllFilesAccessSettings(ctx)
            }
        }

        val cleanStatusTv = TextView(ctx).apply {
            textSize = 11.5f
            setTextColor(UiKit.Colors.TEXT_TERTIARY)
            setPadding(UiKit.dp(ctx, 2), UiKit.dp(ctx, 6), UiKit.dp(ctx, 2), UiKit.dp(ctx, 4))
        }

        val cleanActionsRow = LinearLayout(ctx).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, UiKit.dp(ctx, 4), 0, UiKit.dp(ctx, 4))
        }
        val cleanTrashActionWrap = LinearLayout(ctx).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(0, UiKit.dp(ctx, 2), 0, UiKit.dp(ctx, 4))
            visibility = View.GONE
        }

        fun makeCleanMiniBtn(label: String, bgHex: String, strokeHex: String, textHex: String, onClick: () -> Unit): TextView {
            return TextView(ctx).apply {
                text = label
                textSize = 11.5f
                setTextColor(Color.parseColor(textHex))
                setTypeface(typeface, Typeface.BOLD)
                setPadding(UiKit.dp(ctx, 10), UiKit.dp(ctx, 6), UiKit.dp(ctx, 10), UiKit.dp(ctx, 6))
                background = UiKit.clickableBg(
                    ctx, Color.parseColor(bgHex), UiKit.Colors.SURFACE_CARD_PRESSED, Color.parseColor(strokeHex), 9
                )
                UiKit.attachSpringPress(this, 0.95f)
                setOnClickListener {
                    UiKit.hapticTick(it)
                    onClick()
                }
            }
        }

        var refreshCleanupCardUiRef: (() -> Unit)? = null
        var deleteConfirmedInSession = autoCleanMode == Prefs.AUTO_CLEAN_MODE_DELETE

        val modeSegmentContainer = LinearLayout(ctx).apply { orientation = LinearLayout.VERTICAL }
        fun rebuildModeSegment() {
            modeSegmentContainer.removeAllViews()
            val initIdx = if (autoCleanMode == Prefs.AUTO_CLEAN_MODE_DELETE) 1 else 0
            val seg = UiKit.createSegmentedControl(
                ctx = ctx,
                options = listOf("🙈 仅隐藏（相册隐身）", "🗑️ 彻底清除（释放空间）"),
                initialSelected = initIdx,
            ) { idx ->
                if (idx == 0) {
                    autoCleanMode = Prefs.AUTO_CLEAN_MODE_HIDE
                    refreshCleanupCardUiRef?.invoke()
                } else {
                    if (deleteConfirmedInSession) {
                        autoCleanMode = Prefs.AUTO_CLEAN_MODE_DELETE
                        refreshCleanupCardUiRef?.invoke()
                    } else {
                        UiKit.showConfirmDialog(
                            ctx = ctx,
                            title = "切换为「彻底清除」模式？",
                            message = "该模式会在云端校验原图落盘且 AI 打标完成后，直接删除手机本地原文件以释放空间（删除后仅云端保留）。\n\n如果希望先零风险试用，建议保持「仅隐藏」模式。",
                            confirmLabel = "确认使用彻底清除",
                            cancelLabel = "保持隐藏模式",
                            destructive = true,
                            onCancel = { rebuildModeSegment() },
                        ) {
                            deleteConfirmedInSession = true
                            autoCleanMode = Prefs.AUTO_CLEAN_MODE_DELETE
                            refreshCleanupCardUiRef?.invoke()
                        }
                    }
                }
            }
            modeSegmentContainer.addView(seg)
        }
        rebuildModeSegment()

        val (cloudGuardRow, _) = UiKit.createSwitchRow(
            ctx = ctx,
            title = "等待 20TB 云盘双备份后执行",
            subtitle = "开启后除 AI 打标完成外，还须确认已校验归档至 Google 云盘（最安全）",
            checked = autoCleanRequireCloud,
            accentColor = UiKit.Colors.TEAL,
            isChild = true,
        ) { autoCleanRequireCloud = it }

        val (includeManualRow, _) = UiKit.createSwitchRow(
            ctx = ctx,
            title = "同步处理视频与仅手动打标图库",
            subtitle = "关闭时仅清理已完成 AI 自动打标的图片，不自动动视频",
            checked = autoCleanIncludeManual,
            accentColor = UiKit.Colors.ORANGE,
            isChild = true,
        ) { autoCleanIncludeManual = it }

        val (useSystemTrashRow, _) = UiKit.createSwitchRow(
            ctx = ctx,
            title = "走系统回收站删除（联动小米相册）",
            subtitle = "开启后弹出系统一键移入回收站，可通知小米相册与云相册即时刷新",
            checked = autoCleanUseSystemTrash,
            accentColor = UiKit.Colors.BLUE,
            isChild = true,
        ) {
            autoCleanUseSystemTrash = it
            refreshCleanupCardUiRef?.invoke()
        }

        cleanChildCol.addView(modeSegmentContainer, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { topMargin = UiKit.dp(ctx, 6) })
        cleanChildCol.addView(modeHintTv)
        cleanChildCol.addView(useSystemTrashRow)
        cleanChildCol.addView(cloudGuardRow)
        cleanChildCol.addView(includeManualRow)
        cleanChildCol.addView(allFilesPermBtn, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { topMargin = UiKit.dp(ctx, 4) })
        cleanChildCol.addView(cleanStatusTv)
        cleanChildCol.addView(cleanActionsRow)
        cleanChildCol.addView(cleanTrashActionWrap)

        cleanChildGroup.addView(cleanChildCol, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        UiKit.setSectionExpanded(cleanChildGroup, autoCleanEnabled, animate = false)

        fun refreshCleanupCardUi() {
            val isDelete = autoCleanMode == Prefs.AUTO_CLEAN_MODE_DELETE
            if (!autoCleanEnabled) {
                cleanBadge.text = "已关闭"
                cleanBadge.setTextColor(UiKit.Colors.TEXT_SECONDARY)
                cleanBadge.background = UiKit.roundedBg(ctx, UiKit.Colors.SURFACE_INSET, UiKit.Colors.SEPARATOR, 8)
            } else if (isDelete) {
                cleanBadge.text = "打标后清除"
                cleanBadge.setTextColor(Color.parseColor("#FF9F9A"))
                cleanBadge.background = UiKit.roundedBg(ctx, Color.parseColor("#3D1518"), UiKit.Colors.RED, 8)
            } else {
                cleanBadge.text = "打标后隐藏"
                cleanBadge.setTextColor(Color.parseColor("#FFD60A"))
                cleanBadge.background = UiKit.roundedBg(ctx, Color.parseColor("#3D2E0A"), UiKit.Colors.ORANGE, 8)
            }

            useSystemTrashRow.visibility = if (isDelete && Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                View.VISIBLE
            } else {
                View.GONE
            }

            modeHintTv.text = if (isDelete) {
                "说明：确认云端原图落盘且打标完成后删除本地文件。若小米相册开启了该目录的云同步，建议打开下方「走系统回收站删除」或关闭该目录云同步。"
            } else {
                "说明：移入应用专属私密藏图区，系统相册与微信均不可扫描，随时可一键还原（卸载本应用前请先点「恢复相册」）。"
            }

            val needPerm = Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && !LocalSyncManager.hasAllFilesAccess()
            allFilesPermBtn.visibility = if (needPerm) View.VISIBLE else View.GONE

            val hiddenStats = LocalSyncManager.getHiddenMediaStats(ctx)
            val pendingCnt = LocalSyncManager.getPendingCleanupCount(ctx)
            val trashCnt = LocalSyncManager.lastPendingTrashUris.size
            val lastNote = Prefs.getLastAutoCleanSummary(ctx)
            val parts = mutableListOf<String>()
            parts.add("待核验 $pendingCnt 张")
            if (hiddenStats.count > 0) {
                parts.add("已隐藏 ${hiddenStats.count} 张 (${LocalSyncManager.formatBytes(hiddenStats.totalBytes)})")
            }
            if (trashCnt > 0) parts.add("待移回收站 $trashCnt 张")
            cleanStatusTv.text = if (lastNote.isNotBlank()) {
                "${parts.joinToString(" · ")}\n最近：$lastNote"
            } else {
                parts.joinToString(" · ")
            }

            cleanActionsRow.removeAllViews()
            val checkNowBtn = makeCleanMiniBtn("🔍 立即检查", "#1B2A44", "#0A84FF", "#8EC5FF") {
                // Persist current cleanup toggles first so check uses exact selected mode/guards
                Prefs.setAutoCleanAfterTagEnabled(ctx, autoCleanEnabled)
                Prefs.setAutoCleanMode(ctx, autoCleanMode)
                Prefs.setAutoCleanRequireCloudArchive(ctx, autoCleanRequireCloud)
                Prefs.setAutoCleanIncludeManual(ctx, autoCleanIncludeManual)
                Prefs.setAutoCleanUseSystemTrash(ctx, autoCleanUseSystemTrash)
                Prefs.setSyncFolders(ctx, draftFolders)
                Toast.makeText(ctx, "正在向云端核验已打标图片...", Toast.LENGTH_SHORT).show()
                LocalSyncManager.runAutoCleanupCheck(ctx, scanExistingSynced = true) { out ->
                    Toast.makeText(ctx, out.summary, Toast.LENGTH_LONG).show()
                    refreshCleanupCardUi()
                }
            }
            cleanActionsRow.addView(checkNowBtn, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { rightMargin = UiKit.dp(ctx, 8) })

            if (hiddenStats.count > 0) {
                val restoreBtn = makeCleanMiniBtn("↩️ 恢复相册", "#103220", "#30D158", "#A7F3D0") {
                    LocalSyncManager.restoreAllHiddenMedia(ctx) { restored, failed ->
                        val msg = if (failed == 0) "✅ 已恢复 $restored 张隐藏图片回原相册" else "已恢复 $restored 张，失败 $failed 张"
                        Toast.makeText(ctx, msg, Toast.LENGTH_LONG).show()
                        refreshCleanupCardUi()
                    }
                }
                val purgeBtn = makeCleanMiniBtn("🧹 清空隐藏", "#3D1518", "#FF453A", "#FF9F9A") {
                    UiKit.showConfirmDialog(
                        ctx = ctx,
                        title = "清空隐藏区释放空间？",
                        message = "将永久删除本地隐藏区内的 ${hiddenStats.count} 张照片（释放 ${LocalSyncManager.formatBytes(hiddenStats.totalBytes)}），云端副本不受影响。",
                        confirmLabel = "确认清空",
                        destructive = true,
                    ) {
                        LocalSyncManager.purgeAllHiddenMedia(ctx) { deleted, freed ->
                            Toast.makeText(ctx, "✅ 已清空 $deleted 张，释放 ${LocalSyncManager.formatBytes(freed)}", Toast.LENGTH_LONG).show()
                            refreshCleanupCardUi()
                        }
                    }
                }
                cleanActionsRow.addView(restoreBtn, LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT
                ).apply { rightMargin = UiKit.dp(ctx, 8) })
                cleanActionsRow.addView(purgeBtn)
            }

            cleanTrashActionWrap.removeAllViews()
            if (trashCnt > 0 && onRequestTrashUris != null) {
                cleanTrashActionWrap.visibility = View.VISIBLE
                val trashBatchBtn = makeCleanMiniBtn("🗑️ 一键移入系统回收站（$trashCnt 张 · 联动小米相册）", "#3D2E0A", "#FF9F0A", "#FFD60A") {
                    onRequestTrashUris(LocalSyncManager.lastPendingTrashUris) {
                        LocalSyncManager.markTrashRequestCompleted(ctx)
                        refreshCleanupCardUi()
                    }
                }.apply {
                    gravity = Gravity.CENTER
                }
                cleanTrashActionWrap.addView(trashBatchBtn, LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
                ))
            } else {
                cleanTrashActionWrap.visibility = View.GONE
            }
        }
        refreshCleanupCardUiRef = ::refreshCleanupCardUi

        val (cleanMasterRow, _) = UiKit.createSwitchRow(
            ctx = ctx,
            title = "🧹 上传并打标后自动清理本地",
            subtitle = "仅处理已勾选相册内校验入库且打标完成的原图，默认关闭",
            checked = autoCleanEnabled,
            accentColor = UiKit.Colors.ORANGE,
        ) { checked ->
            autoCleanEnabled = checked
            UiKit.setSectionExpanded(cleanChildGroup, checked, animate = true)
            refreshCleanupCardUi()
        }
        cleanCard.addView(cleanMasterRow)
        cleanCard.addView(cleanChildGroup, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { topMargin = UiKit.dp(ctx, 2); bottomMargin = UiKit.dp(ctx, 4) })
        refreshCleanupCardUi()

        bodyCol.addView(cleanCard, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = UiKit.dp(ctx, 12) })

        // ---------- Card 2: File Type Master + Indented Children + Sub-Format Chips ----------
        val fmtCard = UiKit.createGroupedCard(ctx, padH = 14, padV = 8)
        val fmtHeaderRow = LinearLayout(ctx).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(UiKit.dp(ctx, 2), UiKit.dp(ctx, 2), UiKit.dp(ctx, 2), UiKit.dp(ctx, 2))
        }
        fmtHeaderRow.addView(TextView(ctx).apply {
            text = "上传文件类型与格式"
            textSize = 12f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
            setTypeface(typeface, Typeface.BOLD)
        }, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        val fmtSummaryBadge = TextView(ctx).apply {
            textSize = 11f
            setTypeface(typeface, Typeface.BOLD)
            setPadding(UiKit.dp(ctx, 8), UiKit.dp(ctx, 3), UiKit.dp(ctx, 8), UiKit.dp(ctx, 3))
        }
        fmtHeaderRow.addView(fmtSummaryBadge)
        fmtCard.addView(fmtHeaderRow)

        val anyTypeInitially = allowImages || allowGif || allowVideo
        val fmtChildGroup = UiKit.createNestedSubGroup(ctx, UiKit.Colors.BLUE)
        val fmtChildCol = LinearLayout(ctx).apply { orientation = LinearLayout.VERTICAL }

        val imgChipsContainer = LinearLayout(ctx).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(UiKit.dp(ctx, 2), UiKit.dp(ctx, 2), UiKit.dp(ctx, 2), UiKit.dp(ctx, 6))
        }
        val vidChipsContainer = LinearLayout(ctx).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(UiKit.dp(ctx, 2), UiKit.dp(ctx, 2), UiKit.dp(ctx, 2), UiKit.dp(ctx, 6))
        }
        val imgChipViews = LinkedHashMap<String, TextView>()
        val vidChipViews = LinkedHashMap<String, TextView>()

        var refreshSummariesRef: (() -> Unit)? = null
        var masterTypeSwitch: AppleSwitchView? = null
        var imgChildSwitch: AppleSwitchView? = null
        var gifChildSwitch: AppleSwitchView? = null
        var vidChildSwitch: AppleSwitchView? = null

        fun refreshFormatChipsUi(animateContainers: Boolean = true) {
            val anyActive = allowImages || allowGif || allowVideo
            masterTypeSwitch?.let { m ->
                if (m.isChecked != anyActive) {
                    m.setChecked(anyActive, animate = animateContainers, notifyListener = false)
                }
            }
            UiKit.setSectionExpanded(fmtChildGroup, anyActive, animate = animateContainers)
            UiKit.setSectionExpanded(imgChipsContainer, allowImages, animate = animateContainers)
            UiKit.setSectionExpanded(vidChipsContainer, allowVideo, animate = animateContainers)

            for (opt in IMAGE_FORMAT_OPTIONS) {
                val tv = imgChipViews[opt.key] ?: continue
                val active = opt.key in draftImgFormats
                tv.text = if (active) "✓ ${opt.label}" else opt.label
                tv.setTextColor(if (active) Color.WHITE else UiKit.Colors.TEXT_SECONDARY)
                tv.background = UiKit.clickableBg(
                    ctx,
                    if (active) UiKit.Colors.BLUE else Color.parseColor("#181B24"),
                    if (active) UiKit.Colors.BLUE_PRESSED else Color.parseColor("#252834"),
                    if (active) Color.parseColor("#5AC8FA") else UiKit.Colors.SEPARATOR,
                    10
                )
            }
            for (opt in VIDEO_FORMAT_OPTIONS) {
                val tv = vidChipViews[opt.key] ?: continue
                val active = opt.key in draftVideoFormats
                tv.text = if (active) "✓ ${opt.label}" else opt.label
                tv.setTextColor(if (active) Color.WHITE else UiKit.Colors.TEXT_SECONDARY)
                tv.background = UiKit.clickableBg(
                    ctx,
                    if (active) Color.parseColor("#B45309") else Color.parseColor("#181B24"),
                    if (active) Color.parseColor("#92400E") else Color.parseColor("#252834"),
                    if (active) UiKit.Colors.ORANGE else UiKit.Colors.SEPARATOR,
                    10
                )
            }

            val parts = mutableListOf<String>()
            if (allowImages && draftImgFormats.isNotEmpty()) {
                parts.add(if (draftImgFormats.size == IMAGE_FORMAT_OPTIONS.size) "图片" else "图片(${draftImgFormats.size})")
            }
            if (allowGif) parts.add("GIF")
            if (allowVideo && draftVideoFormats.isNotEmpty()) {
                parts.add(if (draftVideoFormats.size == VIDEO_FORMAT_OPTIONS.size) "视频" else "视频(${draftVideoFormats.size})")
            }

            if (parts.isEmpty()) {
                fmtSummaryBadge.text = "已暂停全部"
                fmtSummaryBadge.setTextColor(Color.parseColor("#FFD60A"))
                fmtSummaryBadge.background = UiKit.roundedBg(ctx, Color.parseColor("#3D2E0A"), UiKit.Colors.ORANGE, 8)
            } else {
                fmtSummaryBadge.text = parts.joinToString(" · ")
                fmtSummaryBadge.setTextColor(Color.parseColor("#A7F3D0"))
                fmtSummaryBadge.background = UiKit.roundedBg(ctx, Color.parseColor("#0D331E"), UiKit.Colors.GREEN, 8)
            }
            refreshSummariesRef?.invoke()
        }

        val (masterRow, masterSw) = UiKit.createSwitchRow(
            ctx = ctx,
            title = "启用媒体类型筛选",
            subtitle = "关闭将暂停同步；开启后按图片、GIF 与视频独立控制",
            checked = anyTypeInitially,
            accentColor = UiKit.Colors.BLUE,
        ) { checked ->
            if (!checked) {
                allowImages = false
                allowGif = false
                allowVideo = false
                imgChildSwitch?.setChecked(false, animate = true, notifyListener = false)
                gifChildSwitch?.setChecked(false, animate = true, notifyListener = false)
                vidChildSwitch?.setChecked(false, animate = true, notifyListener = false)
            } else if (!allowImages && !allowGif && !allowVideo) {
                allowImages = true
                allowGif = true
                allowVideo = true
                if (draftImgFormats.isEmpty()) draftImgFormats.addAll(Prefs.ALL_IMAGE_FORMATS)
                if (draftVideoFormats.isEmpty()) draftVideoFormats.addAll(Prefs.ALL_VIDEO_FORMATS)
                imgChildSwitch?.setChecked(true, animate = true, notifyListener = false)
                gifChildSwitch?.setChecked(true, animate = true, notifyListener = false)
                vidChildSwitch?.setChecked(true, animate = true, notifyListener = false)
            }
            refreshFormatChipsUi(animateContainers = true)
        }
        masterTypeSwitch = masterSw
        fmtCard.addView(masterRow)

        // Child 1: Static Images + 6 formats
        val (imgSwitchRow, imgSw) = UiKit.createSwitchRow(
            ctx = ctx,
            title = "🖼️ 静态图片",
            subtitle = "原图无损同步，可按格式细选",
            checked = allowImages,
            accentColor = UiKit.Colors.BLUE,
            isChild = true,
        ) { checked ->
            allowImages = checked
            if (allowImages && draftImgFormats.isEmpty()) {
                draftImgFormats.addAll(Prefs.ALL_IMAGE_FORMATS)
            }
            refreshFormatChipsUi(animateContainers = true)
        }
        imgChildSwitch = imgSw
        fmtChildCol.addView(imgSwitchRow)

        for (rowIdx in 0..1) {
            val row = LinearLayout(ctx).apply {
                orientation = LinearLayout.HORIZONTAL
                setPadding(0, UiKit.dp(ctx, 4), 0, 0)
            }
            for (colIdx in 0..2) {
                val opt = IMAGE_FORMAT_OPTIONS[rowIdx * 3 + colIdx]
                val chip = TextView(ctx).apply {
                    textSize = 11.5f
                    setTypeface(typeface, Typeface.BOLD)
                    gravity = Gravity.CENTER
                    setPadding(UiKit.dp(ctx, 4), UiKit.dp(ctx, 7), UiKit.dp(ctx, 4), UiKit.dp(ctx, 7))
                    UiKit.attachSpringPress(this, 0.95f)
                    setOnClickListener {
                        UiKit.hapticTick(this)
                        if (opt.key in draftImgFormats) draftImgFormats.remove(opt.key)
                        else draftImgFormats.add(opt.key)
                        if (draftImgFormats.isEmpty()) {
                            allowImages = false
                            imgChildSwitch?.setChecked(false, animate = true, notifyListener = false)
                        }
                        refreshFormatChipsUi(animateContainers = true)
                    }
                }
                imgChipViews[opt.key] = chip
                row.addView(chip, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply {
                    if (colIdx < 2) rightMargin = UiKit.dp(ctx, 6)
                })
            }
            imgChipsContainer.addView(row)
        }
        val presetRow = LinearLayout(ctx).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.END
            setPadding(0, UiKit.dp(ctx, 6), 0, 0)
        }
        presetRow.addView(TextView(ctx).apply {
            text = "仅常用"
            textSize = 11f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
            setPadding(UiKit.dp(ctx, 8), UiKit.dp(ctx, 3), UiKit.dp(ctx, 8), UiKit.dp(ctx, 3))
            setOnClickListener {
                UiKit.hapticTick(this)
                draftImgFormats.clear()
                draftImgFormats.addAll(listOf("jpg", "png", "heic"))
                refreshFormatChipsUi(animateContainers = false)
            }
        })
        presetRow.addView(TextView(ctx).apply {
            text = "全选"
            textSize = 11f
            setTextColor(UiKit.Colors.BLUE)
            setTypeface(typeface, Typeface.BOLD)
            setPadding(UiKit.dp(ctx, 8), UiKit.dp(ctx, 3), UiKit.dp(ctx, 4), UiKit.dp(ctx, 3))
            setOnClickListener {
                UiKit.hapticTick(this)
                draftImgFormats.clear()
                draftImgFormats.addAll(Prefs.ALL_IMAGE_FORMATS)
                refreshFormatChipsUi(animateContainers = false)
            }
        })
        imgChipsContainer.addView(presetRow)
        fmtChildCol.addView(imgChipsContainer)

        // Child 2: GIF
        fmtChildCol.addView(UiKit.createHairlineDivider(ctx))
        val (gifSwitchRow, gifSw) = UiKit.createSwitchRow(
            ctx = ctx,
            title = "🎞️ GIF 动图",
            subtitle = "完整保留动态表情与原始帧率",
            checked = allowGif,
            accentColor = UiKit.Colors.PURPLE,
            isChild = true,
        ) { checked ->
            allowGif = checked
            refreshFormatChipsUi(animateContainers = true)
        }
        gifChildSwitch = gifSw
        fmtChildCol.addView(gifSwitchRow)

        // Child 3: Videos + 4 formats
        fmtChildCol.addView(UiKit.createHairlineDivider(ctx))
        val (vidSwitchRow, vidSw) = UiKit.createSwitchRow(
            ctx = ctx,
            title = "🎬 视频文件",
            subtitle = "原画无损同步（最高 12GB），可按格式细选",
            checked = allowVideo,
            accentColor = UiKit.Colors.ORANGE,
            isChild = true,
        ) { checked ->
            allowVideo = checked
            if (allowVideo && draftVideoFormats.isEmpty()) {
                draftVideoFormats.addAll(Prefs.ALL_VIDEO_FORMATS)
            }
            refreshFormatChipsUi(animateContainers = true)
        }
        vidChildSwitch = vidSw
        fmtChildCol.addView(vidSwitchRow)

        val vidRow = LinearLayout(ctx).apply {
            orientation = LinearLayout.HORIZONTAL
            setPadding(0, UiKit.dp(ctx, 4), 0, 0)
        }
        VIDEO_FORMAT_OPTIONS.forEachIndexed { idx, opt ->
            val chip = TextView(ctx).apply {
                textSize = 11.5f
                setTypeface(typeface, Typeface.BOLD)
                gravity = Gravity.CENTER
                setPadding(UiKit.dp(ctx, 4), UiKit.dp(ctx, 7), UiKit.dp(ctx, 4), UiKit.dp(ctx, 7))
                UiKit.attachSpringPress(this, 0.95f)
                setOnClickListener {
                    UiKit.hapticTick(this)
                    if (opt.key in draftVideoFormats) draftVideoFormats.remove(opt.key)
                    else draftVideoFormats.add(opt.key)
                    if (draftVideoFormats.isEmpty()) {
                        allowVideo = false
                        vidChildSwitch?.setChecked(false, animate = true, notifyListener = false)
                    }
                    refreshFormatChipsUi(animateContainers = true)
                }
            }
            vidChipViews[opt.key] = chip
            vidRow.addView(chip, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply {
                if (idx < VIDEO_FORMAT_OPTIONS.size - 1) rightMargin = UiKit.dp(ctx, 6)
            })
        }
        vidChipsContainer.addView(vidRow)
        fmtChildCol.addView(vidChipsContainer)

        fmtChildGroup.addView(fmtChildCol, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        fmtCard.addView(fmtChildGroup, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { topMargin = UiKit.dp(ctx, 2); bottomMargin = UiKit.dp(ctx, 4) })

        bodyCol.addView(fmtCard, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = UiKit.dp(ctx, 12) })

        // ---------- Card 3: Searchable Album Picker ----------
        val albumCard = UiKit.createGroupedCard(ctx, padH = 14, padV = 12)
        val albumHdr = LinearLayout(ctx).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(UiKit.dp(ctx, 2), 0, UiKit.dp(ctx, 2), UiKit.dp(ctx, 8))
        }
        albumHdr.addView(TextView(ctx).apply {
            text = "选择同步相册"
            textSize = 12.5f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
            setTypeface(typeface, Typeface.BOLD)
        }, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        val selectedSummaryTv = TextView(ctx).apply {
            textSize = 11.5f
            setTextColor(UiKit.Colors.GREEN)
            setTypeface(typeface, Typeface.BOLD)
        }
        albumHdr.addView(selectedSummaryTv)
        albumCard.addView(albumHdr)

        val searchBox = LinearLayout(ctx).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            background = UiKit.roundedBg(ctx, UiKit.Colors.SURFACE_INSET, UiKit.Colors.SEPARATOR, 12)
            setPadding(UiKit.dp(ctx, 12), UiKit.dp(ctx, 2), UiKit.dp(ctx, 6), UiKit.dp(ctx, 2))
        }
        val searchClearBtn = TextView(ctx).apply {
            text = "✕"
            textSize = 13f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
            setPadding(UiKit.dp(ctx, 8), UiKit.dp(ctx, 6), UiKit.dp(ctx, 8), UiKit.dp(ctx, 6))
            visibility = View.GONE
        }
        val albumSearchEt = EditText(ctx).apply {
            hint = "🔍 搜索手机相册（如 Camera、WeiXin）..."
            textSize = 13.5f
            setTextColor(UiKit.Colors.TEXT_PRIMARY)
            setHintTextColor(UiKit.Colors.TEXT_TERTIARY)
            background = null
            isSingleLine = true
        }
        searchBox.addView(albumSearchEt, LinearLayout.LayoutParams(0, UiKit.dp(ctx, 38), 1f))
        searchBox.addView(searchClearBtn)
        albumCard.addView(searchBox, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = UiKit.dp(ctx, 8) })

        val quickRow = LinearLayout(ctx).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, 0, 0, UiKit.dp(ctx, 8))
        }
        val onlySelBtn = TextView(ctx).apply {
            textSize = 11.5f
            setTypeface(typeface, Typeface.BOLD)
            setPadding(UiKit.dp(ctx, 10), UiKit.dp(ctx, 5), UiKit.dp(ctx, 10), UiKit.dp(ctx, 5))
            UiKit.attachSpringPress(this, 0.95f)
        }
        val clearSelBtn = TextView(ctx).apply {
            text = "清空已选"
            textSize = 11.5f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
            setPadding(UiKit.dp(ctx, 10), UiKit.dp(ctx, 5), UiKit.dp(ctx, 10), UiKit.dp(ctx, 5))
            background = UiKit.clickableBg(ctx, UiKit.Colors.SURFACE_INSET, UiKit.Colors.SURFACE_CARD_PRESSED, UiKit.Colors.SEPARATOR, 10)
            UiKit.attachSpringPress(this, 0.95f)
        }
        val matchCountTv = TextView(ctx).apply {
            textSize = 11f
            setTextColor(UiKit.Colors.TEXT_TERTIARY)
            gravity = Gravity.END
        }
        quickRow.addView(onlySelBtn, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { rightMargin = UiKit.dp(ctx, 8) })
        quickRow.addView(clearSelBtn)
        quickRow.addView(matchCountTv, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        albumCard.addView(quickRow)

        val albumListContainer = LinearLayout(ctx).apply { orientation = LinearLayout.VERTICAL }
        albumCard.addView(albumListContainer)

        bodyCol.addView(albumCard)
        scrollBody.addView(bodyCol)
        modalRoot.addView(scrollBody, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, maxBodyHeight
        ))

        // ==================== Sticky Footer ====================
        modalRoot.addView(UiKit.createHairlineDivider(ctx))
        val footer = LinearLayout(ctx).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(UiKit.dp(ctx, 14), UiKit.dp(ctx, 12), UiKit.dp(ctx, 14), UiKit.dp(ctx, 14))
        }
        var dlgRef: AlertDialog? = null

        fun persistPrefs() {
            Prefs.setSyncFolders(ctx, draftFolders)
            Prefs.setAutoSyncEnabled(ctx, autoSyncEnabled)
            Prefs.setWifiOnlySync(ctx, wifiOnlyEnabled)
            Prefs.setAutoCleanAfterTagEnabled(ctx, autoCleanEnabled)
            Prefs.setAutoCleanMode(ctx, autoCleanMode)
            Prefs.setAutoCleanRequireCloudArchive(ctx, autoCleanRequireCloud)
            Prefs.setAutoCleanIncludeManual(ctx, autoCleanIncludeManual)
            Prefs.setAutoCleanUseSystemTrash(ctx, autoCleanUseSystemTrash)
            Prefs.setSyncImagesEnabled(ctx, allowImages)
            Prefs.setSyncGifEnabled(ctx, allowGif)
            Prefs.setSyncVideoEnabled(ctx, allowVideo)
            Prefs.setSyncImageFormats(ctx, draftImgFormats)
            Prefs.setSyncVideoFormats(ctx, draftVideoFormats)
            if (autoCleanEnabled) {
                LocalSyncManager.scheduleCleanupPoll(ctx, delayMs = 15_000L)
            }
        }

        val saveOnlyBtn = UiKit.createButton(
            ctx = ctx,
            label = "仅保存",
            normalHex = "#232632",
            pressedHex = "#2F3342",
            strokeHex = "#35394A",
            textHex = "#E5E5EA",
            radiusDp = 12,
        ) {
            persistPrefs()
            dlgRef?.dismiss()
            onSaved(false)
        }
        val saveAndSyncBtn = UiKit.createButton(
            ctx = ctx,
            label = "保存并立即同步",
            normalHex = "#0A84FF",
            pressedHex = "#0070E0",
            strokeHex = null,
            textHex = "#FFFFFF",
            radiusDp = 12,
        ) {
            val hasAnyType = (allowImages && draftImgFormats.isNotEmpty()) ||
                allowGif ||
                (allowVideo && draftVideoFormats.isNotEmpty())
            if (!hasAnyType) {
                Toast.makeText(ctx, "请至少开启 1 种上传文件类型（图片、GIF 或视频）", Toast.LENGTH_LONG).show()
                return@createButton
            }
            if (draftFolders.isEmpty()) {
                Toast.makeText(ctx, "请先勾选至少 1 个手机相册文件夹", Toast.LENGTH_SHORT).show()
                return@createButton
            }
            persistPrefs()
            dlgRef?.dismiss()
            onSaved(true)
        }
        footer.addView(saveOnlyBtn, LinearLayout.LayoutParams(0, UiKit.dp(ctx, 44), 0.85f).apply {
            rightMargin = UiKit.dp(ctx, 10)
        })
        footer.addView(saveAndSyncBtn, LinearLayout.LayoutParams(0, UiKit.dp(ctx, 44), 1.35f))
        modalRoot.addView(footer)

        // ==================== Reactive Album List Rendering ====================
        fun sortedList(): List<LocalFolderSummary> {
            val existingNames = currentFolders.mapTo(HashSet()) { it.name }
            val merged = ArrayList<LocalFolderSummary>(currentFolders.size + pinnedEmptyFolders.size)
            merged.addAll(currentFolders)
            val missingSaved = LinkedHashSet<String>()
            missingSaved.addAll(draftFolders)
            missingSaved.addAll(pinnedEmptyFolders)
            for (savedName in missingSaved) {
                if (savedName.isNotBlank() && savedName !in existingNames) {
                    merged.add(LocalFolderSummary(savedName, 0, 0, 0, 0L))
                }
            }
            return merged.sortedWith(Comparator { a, b ->
                val aSel = if (draftFolders.contains(a.name)) 1 else 0
                val bSel = if (draftFolders.contains(b.name)) 1 else 0
                if (aSel != bSel) bSel.compareTo(aSel)
                else if (a.totalCount != b.totalCount) b.totalCount.compareTo(a.totalCount)
                else a.name.compareTo(b.name, ignoreCase = true)
            })
        }

        fun estimateFolderMatchingCount(f: LocalFolderSummary): Int {
            var total = 0
            if (allowImages && draftImgFormats.isNotEmpty()) total += f.imageCount
            if (allowGif) total += f.gifCount
            if (allowVideo && draftVideoFormats.isNotEmpty()) total += f.videoCount
            return total
        }

        fun renderAlbumList(fadeIn: Boolean = false) {
            albumListContainer.removeAllViews()

            onlySelBtn.text = if (onlySelectedMode) "✓ 只看已选(${draftFolders.size})" else "只看已选(${draftFolders.size})"
            onlySelBtn.setTextColor(if (onlySelectedMode) Color.WHITE else UiKit.Colors.TEXT_SECONDARY)
            onlySelBtn.background = UiKit.clickableBg(
                ctx,
                if (onlySelectedMode) UiKit.Colors.BLUE else UiKit.Colors.SURFACE_INSET,
                UiKit.Colors.SURFACE_CARD_PRESSED,
                if (onlySelectedMode) Color.parseColor("#5AC8FA") else UiKit.Colors.SEPARATOR,
                10
            )

            if (isScanningAlbums) {
                selectedSummaryTv.text = "扫描中…"
                selectedSummaryTv.setTextColor(UiKit.Colors.TEXT_SECONDARY)
                matchCountTv.text = ""
                val loadingRow = LinearLayout(ctx).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER
                    setPadding(UiKit.dp(ctx, 8), UiKit.dp(ctx, 22), UiKit.dp(ctx, 8), UiKit.dp(ctx, 22))
                }
                loadingRow.addView(ProgressBar(ctx).apply {
                    isIndeterminate = true
                    indeterminateTintList = ColorStateList.valueOf(UiKit.Colors.BLUE)
                }, LinearLayout.LayoutParams(UiKit.dp(ctx, 20), UiKit.dp(ctx, 20)).apply {
                    rightMargin = UiKit.dp(ctx, 10)
                })
                loadingRow.addView(TextView(ctx).apply {
                    text = "正在扫描本地相册目录…"
                    textSize = 13f
                    setTextColor(UiKit.Colors.TEXT_SECONDARY)
                })
                albumListContainer.addView(loadingRow)
                return
            }

            val sorted = sortedList()
            val selFolders = sorted.filter { draftFolders.contains(it.name) }
            val estCount = selFolders.sumOf { estimateFolderMatchingCount(it) }
            selectedSummaryTv.text = if (draftFolders.isEmpty()) {
                "未选相册（共 ${sorted.size} 个）"
            } else {
                "已选 ${draftFolders.size} 个 · 约 $estCount 项"
            }
            selectedSummaryTv.setTextColor(if (draftFolders.isEmpty()) UiKit.Colors.TEXT_SECONDARY else UiKit.Colors.GREEN)

            val q = searchQuery.trim().lowercase(Locale.US)
            val filtered = sorted.filter { f ->
                val matchesQ = q.isEmpty() || f.name.lowercase(Locale.US).contains(q)
                val matchesSel = !onlySelectedMode || draftFolders.contains(f.name)
                matchesQ && matchesSel
            }
            matchCountTv.text = "${filtered.size} / ${sorted.size} 相册"

            if (filtered.isEmpty()) {
                albumListContainer.addView(TextView(ctx).apply {
                    text = when {
                        sorted.isEmpty() -> "未扫描到可同步的本地相册文件夹\n请确认已授予照片/视频全部访问权限"
                        onlySelectedMode && draftFolders.isEmpty() -> "还没有勾选任何相册，点上方「只看已选」取消筛选"
                        else -> "未找到包含「$searchQuery」的相册"
                    }
                    textSize = 12.5f
                    setTextColor(UiKit.Colors.TEXT_TERTIARY)
                    gravity = Gravity.CENTER
                    setPadding(UiKit.dp(ctx, 8), UiKit.dp(ctx, 20), UiKit.dp(ctx, 8), UiKit.dp(ctx, 20))
                })
                return
            }

            for (f in filtered) {
                val isSelected = draftFolders.contains(f.name)
                val row = LinearLayout(ctx).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER_VERTICAL
                    background = UiKit.clickableBg(
                        ctx,
                        if (isSelected) Color.parseColor("#11233A") else UiKit.Colors.SURFACE_INSET,
                        UiKit.Colors.SURFACE_CARD_PRESSED,
                        if (isSelected) UiKit.Colors.BLUE else UiKit.Colors.SEPARATOR,
                        12
                    )
                    setPadding(UiKit.dp(ctx, 12), UiKit.dp(ctx, 10), UiKit.dp(ctx, 12), UiKit.dp(ctx, 10))
                    UiKit.attachSpringPress(this, 0.985f, 0.94f)
                }
                val infoCol = LinearLayout(ctx).apply { orientation = LinearLayout.VERTICAL }
                infoCol.addView(TextView(ctx).apply {
                    text = f.name
                    textSize = 14f
                    setTextColor(if (isSelected) Color.WHITE else Color.parseColor("#E5E5EA"))
                    setTypeface(typeface, Typeface.BOLD)
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.END
                })

                val metaText = if (f.totalCount == 0) {
                    if (isSelected) "0项 · 当前无图（等待新图自动同步）" else "0项 · 当前为空相册"
                } else {
                    val metaParts = mutableListOf<String>()
                    if (f.imageCount > 0) metaParts.add("图 ${f.imageCount}" + if (!allowImages || draftImgFormats.isEmpty()) "(已排除)" else "")
                    if (f.gifCount > 0) metaParts.add("GIF ${f.gifCount}" + if (!allowGif) "(已排除)" else "")
                    if (f.videoCount > 0) metaParts.add("视频 ${f.videoCount}" + if (!allowVideo || draftVideoFormats.isEmpty()) "(已排除)" else "")
                    metaParts.add(f.formatSize())
                    metaParts.joinToString(" · ")
                }

                infoCol.addView(TextView(ctx).apply {
                    text = metaText
                    textSize = 11.5f
                    setTextColor(if (isSelected) Color.parseColor("#8EC5FF") else UiKit.Colors.TEXT_SECONDARY)
                    setPadding(0, UiKit.dp(ctx, 2), 0, 0)
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.END
                })

                val checkBadge = TextView(ctx).apply {
                    text = if (isSelected) "✓" else ""
                    textSize = 12.5f
                    setTextColor(Color.WHITE)
                    setTypeface(typeface, Typeface.BOLD)
                    gravity = Gravity.CENTER
                    background = UiKit.roundedBg(
                        ctx,
                        if (isSelected) UiKit.Colors.BLUE else Color.parseColor("#181B24"),
                        if (isSelected) Color.parseColor("#5AC8FA") else Color.parseColor("#48484A"),
                        12
                    )
                }

                row.addView(infoCol, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply {
                    rightMargin = UiKit.dp(ctx, 10)
                })
                row.addView(checkBadge, LinearLayout.LayoutParams(UiKit.dp(ctx, 24), UiKit.dp(ctx, 24)))
                row.setOnClickListener {
                    UiKit.hapticTick(it)
                    if (draftFolders.contains(f.name)) draftFolders.remove(f.name)
                    else draftFolders.add(f.name)
                    renderAlbumList(fadeIn = false)
                }
                albumListContainer.addView(row, LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
                ).apply { bottomMargin = UiKit.dp(ctx, 7) })
            }

            if (fadeIn) {
                albumListContainer.alpha = 0f
                albumListContainer.animate()
                    .alpha(1f)
                    .setDuration(180L)
                    .setInterpolator(UiKit.APPLE_EASE_OUT)
                    .start()
            }
        }

        refreshSummariesRef = { renderAlbumList(fadeIn = false) }

        albumSearchEt.addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
            override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {
                searchQuery = s?.toString().orEmpty()
                searchClearBtn.visibility = if (searchQuery.isNotEmpty()) View.VISIBLE else View.GONE
                renderAlbumList(fadeIn = false)
            }
            override fun afterTextChanged(s: Editable?) {}
        })
        searchClearBtn.setOnClickListener {
            UiKit.hapticTick(it)
            albumSearchEt.setText("")
        }
        onlySelBtn.setOnClickListener {
            UiKit.hapticTick(it)
            onlySelectedMode = !onlySelectedMode
            renderAlbumList(fadeIn = false)
        }
        clearSelBtn.setOnClickListener {
            if (draftFolders.isNotEmpty()) {
                UiKit.hapticTick(it)
                draftFolders.clear()
                renderAlbumList(fadeIn = false)
            }
        }

        refreshFormatChipsUi(animateContainers = false)

        val dlg = UiKit.showDarkCardDialog(ctx, modalRoot, widthRatio = 0.94f)
        dlgRef = dlg
        closeBtn.setOnClickListener {
            UiKit.hapticTick(it)
            dlg.dismiss()
        }

        val prevListener = LocalSyncManager.progressListener
        LocalSyncManager.progressListener = { prog ->
            prevListener?.invoke(prog)
            inlineProgressCard.render(prog)
        }
        dlg.setOnDismissListener {
            LocalSyncManager.progressListener = prevListener
        }

        return Handle(
            dialog = dlg,
            updateFolders = { fresh ->
                if (!dlg.isShowing) return@Handle
                val wasScanning = isScanningAlbums
                isScanningAlbums = false
                currentFolders = fresh
                renderAlbumList(fadeIn = wasScanning)
                refreshCleanupCardUi()
            },
            refreshCleanupUi = {
                if (dlg.isShowing) refreshCleanupCardUi()
            },
        )
    }
}
