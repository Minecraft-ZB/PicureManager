package com.qubaobao.picturemanager

import android.content.Context
import android.graphics.Color
import android.graphics.Typeface
import android.text.Editable
import android.text.TextUtils
import android.text.TextWatcher
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import androidx.appcompat.app.AlertDialog
import java.util.Locale

/**
 * Modern, sleek Dark-Mode Local Lossless Sync Center:
 * 1. SwitchCompat toggles for Auto-Upload and Wi-Fi Only
 * 2. Granular File Type & Format Filter (Static Images with JPG/PNG/WebP/HEIC/BMP/AVIF chips, GIF, Video)
 * 3. Live Album Search bar + "Only Selected" filter + per-album counts & size preview
 * 4. Inline Live SyncProgressCardView when a sync job is actively running
 */
object SyncCenterDialog {

    private data class FormatOption(val key: String, val label: String)

    private val IMAGE_FORMAT_OPTIONS = listOf(
        FormatOption("jpg", "JPG / JPEG"),
        FormatOption("png", "PNG"),
        FormatOption("webp", "WebP"),
        FormatOption("heic", "HEIC / HEIF"),
        FormatOption("bmp", "BMP"),
        FormatOption("avif", "AVIF"),
    )

    fun show(
        ctx: Context,
        folders: List<LocalFolderSummary>,
        uploadTargetName: String,
        onSaved: (startSyncNow: Boolean) -> Unit,
    ): AlertDialog {
        val draftFolders = LinkedHashSet(Prefs.getSyncFolders(ctx))
        val draftImgFormats = LinkedHashSet(Prefs.getSyncImageFormats(ctx))
        var allowImages = Prefs.isSyncImagesEnabled(ctx)
        var allowGif = Prefs.isSyncGifEnabled(ctx)
        var allowVideo = Prefs.isSyncVideoEnabled(ctx)
        var autoSyncEnabled = Prefs.isAutoSyncEnabled(ctx)
        var wifiOnlyEnabled = Prefs.isWifiOnlySync(ctx)
        var searchQuery = ""
        var onlySelectedMode = false

        val dm = ctx.resources.displayMetrics
        val maxBodyHeight = (dm.heightPixels * 0.64f).toInt().coerceAtLeast(UiKit.dp(ctx, 320))

        // Outer dark modal card (focusable so opening dialog does NOT auto-open keyboard!)
        val modalRoot = LinearLayout(ctx).apply {
            orientation = LinearLayout.VERTICAL
            background = UiKit.roundedBg(ctx, Color.parseColor("#0F1623"), Color.parseColor("#263348"), 18)
            isFocusable = true
            isFocusableInTouchMode = true
        }

        // ==================== Sticky Header ====================
        val header = LinearLayout(ctx).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(UiKit.dp(ctx, 18), UiKit.dp(ctx, 15), UiKit.dp(ctx, 14), UiKit.dp(ctx, 12))
        }
        val hdrCol = LinearLayout(ctx).apply { orientation = LinearLayout.VERTICAL }
        hdrCol.addView(TextView(ctx).apply {
            text = "📤 本地相册无损同步"
            textSize = 17.5f
            setTextColor(Color.parseColor("#F8FAFC"))
            setTypeface(typeface, Typeface.BOLD)
        })
        val hasTarget = uploadTargetName.isNotBlank() && !uploadTargetName.contains("未勾选")
        hdrCol.addView(TextView(ctx).apply {
            text = if (hasTarget) "上传目标：「$uploadTargetName」· 100% 原文件无损" else "⚠️ 尚未设置上传目标（请先在底部「图库」⚙中开启）"
            textSize = 11.5f
            setTextColor(if (hasTarget) Color.parseColor("#38BDF8") else Color.parseColor("#FBBF24"))
            setPadding(0, UiKit.dp(ctx, 3), 0, 0)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        })
        val closeBtn = TextView(ctx).apply {
            text = "✕"
            textSize = 15f
            setTextColor(Color.parseColor("#94A3B8"))
            gravity = Gravity.CENTER
            background = UiKit.clickableBg(ctx, Color.parseColor("#1E293B"), Color.parseColor("#334155"), 0, 16)
        }
        header.addView(hdrCol, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply {
            rightMargin = UiKit.dp(ctx, 8)
        })
        header.addView(closeBtn, LinearLayout.LayoutParams(UiKit.dp(ctx, 32), UiKit.dp(ctx, 32)))
        modalRoot.addView(header)
        modalRoot.addView(UiKit.createHairlineDivider(ctx))

        // ==================== Scrollable Content Body ====================
        val scrollBody = ScrollView(ctx).apply {
            isVerticalScrollBarEnabled = true
        }
        val bodyCol = LinearLayout(ctx).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(UiKit.dp(ctx, 14), UiKit.dp(ctx, 12), UiKit.dp(ctx, 14), UiKit.dp(ctx, 14))
        }

        // Optional Live Progress Card inside Dialog when sync is active
        val inlineProgressCard = SyncProgressCardView(ctx)
        if (LocalSyncManager.lastProgress.running) {
            inlineProgressCard.render(LocalSyncManager.lastProgress)
        }
        bodyCol.addView(inlineProgressCard, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = UiKit.dp(ctx, 10) })

        // ---------- Card 1: Auto Sync Switches ----------
        val ruleCard = LinearLayout(ctx).apply {
            orientation = LinearLayout.VERTICAL
            background = UiKit.roundedBg(ctx, Color.parseColor("#141B26"), Color.parseColor("#1F2A3C"), 14)
            setPadding(UiKit.dp(ctx, 14), UiKit.dp(ctx, 8), UiKit.dp(ctx, 14), UiKit.dp(ctx, 8))
        }
        ruleCard.addView(TextView(ctx).apply {
            text = "自动上传规则"
            textSize = 12f
            setTextColor(Color.parseColor("#7DD3FC"))
            setTypeface(typeface, Typeface.BOLD)
            setPadding(UiKit.dp(ctx, 2), UiKit.dp(ctx, 4), 0, UiKit.dp(ctx, 2))
        })
        val (autoRow, _) = UiKit.createSwitchRow(
            ctx = ctx,
            title = "新增本地文件自动上传",
            subtitle = "检测到所选相册有新照片、GIF 或视频后自动无损同步",
            checked = autoSyncEnabled,
            accentColor = Color.parseColor("#10B981"),
        ) { autoSyncEnabled = it }
        val (wifiRow, _) = UiKit.createSwitchRow(
            ctx = ctx,
            title = "仅在 Wi-Fi 下自动上传",
            subtitle = "推荐开启，避免后台自动同步消耗手机流量",
            checked = wifiOnlyEnabled,
            accentColor = Color.parseColor("#0EA5E9"),
        ) { wifiOnlyEnabled = it }
        ruleCard.addView(autoRow)
        ruleCard.addView(UiKit.createHairlineDivider(ctx))
        ruleCard.addView(wifiRow)
        bodyCol.addView(ruleCard, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = UiKit.dp(ctx, 12) })

        // ---------- Card 2: File Type & Format Filter ----------
        val fmtCard = LinearLayout(ctx).apply {
            orientation = LinearLayout.VERTICAL
            background = UiKit.roundedBg(ctx, Color.parseColor("#141B26"), Color.parseColor("#1F2A3C"), 14)
            setPadding(UiKit.dp(ctx, 14), UiKit.dp(ctx, 10), UiKit.dp(ctx, 14), UiKit.dp(ctx, 10))
        }
        val fmtHeaderRow = LinearLayout(ctx).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(UiKit.dp(ctx, 2), 0, UiKit.dp(ctx, 2), UiKit.dp(ctx, 4))
        }
        fmtHeaderRow.addView(TextView(ctx).apply {
            text = "上传文件类型与格式"
            textSize = 12f
            setTextColor(Color.parseColor("#7DD3FC"))
            setTypeface(typeface, Typeface.BOLD)
        }, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        val fmtSummaryBadge = TextView(ctx).apply {
            textSize = 11f
            setTypeface(typeface, Typeface.BOLD)
            setPadding(UiKit.dp(ctx, 8), UiKit.dp(ctx, 3), UiKit.dp(ctx, 8), UiKit.dp(ctx, 3))
        }
        fmtHeaderRow.addView(fmtSummaryBadge)
        fmtCard.addView(fmtHeaderRow)

        val imgChipsContainer = LinearLayout(ctx).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(UiKit.dp(ctx, 2), UiKit.dp(ctx, 2), UiKit.dp(ctx, 2), UiKit.dp(ctx, 8))
        }
        val chipViews = LinkedHashMap<String, TextView>()
        var refreshSummariesRef: (() -> Unit)? = null

        fun refreshFormatChipsUi() {
            imgChipsContainer.visibility = if (allowImages) View.VISIBLE else View.GONE
            for (opt in IMAGE_FORMAT_OPTIONS) {
                val tv = chipViews[opt.key] ?: continue
                val active = opt.key in draftImgFormats
                tv.text = if (active) "✓ ${opt.label}" else opt.label
                tv.setTextColor(if (active) Color.WHITE else Color.parseColor("#64748B"))
                tv.background = UiKit.clickableBg(
                    ctx,
                    if (active) Color.parseColor("#0369A1") else Color.parseColor("#0D131E"),
                    if (active) Color.parseColor("#0284C7") else Color.parseColor("#1E293B"),
                    if (active) Color.parseColor("#38BDF8") else Color.parseColor("#334155"),
                    10
                )
            }
            val parts = mutableListOf<String>()
            if (allowImages && draftImgFormats.isNotEmpty()) {
                parts.add(
                    if (draftImgFormats.size == IMAGE_FORMAT_OPTIONS.size) "图片(全部)"
                    else "图片(${draftImgFormats.size}种)"
                )
            }
            if (allowGif) parts.add("GIF")
            if (allowVideo) parts.add("视频")

            if (parts.isEmpty()) {
                fmtSummaryBadge.text = "⚠️ 未选任何格式"
                fmtSummaryBadge.setTextColor(Color.parseColor("#FDE68A"))
                fmtSummaryBadge.background = UiKit.roundedBg(ctx, Color.parseColor("#78350F"), Color.parseColor("#F59E0B"), 8)
            } else {
                fmtSummaryBadge.text = parts.joinToString(" · ")
                fmtSummaryBadge.setTextColor(Color.parseColor("#A7F3D0"))
                fmtSummaryBadge.background = UiKit.roundedBg(ctx, Color.parseColor("#064E3B"), Color.parseColor("#10B981"), 8)
            }
            refreshSummariesRef?.invoke()
        }

        val (imgSwitchRow, _) = UiKit.createSwitchRow(
            ctx = ctx,
            title = "🖼️ 静态图片",
            subtitle = "原图无损同步，可在下方细选允许的图片格式",
            checked = allowImages,
            accentColor = Color.parseColor("#0EA5E9"),
        ) {
            allowImages = it
            if (allowImages && draftImgFormats.isEmpty()) {
                draftImgFormats.addAll(Prefs.ALL_IMAGE_FORMATS)
            }
            refreshFormatChipsUi()
        }
        fmtCard.addView(imgSwitchRow)

        // Sub-format chips: 2 tidy rows of 3 equal pills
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
                    setOnClickListener {
                        if (opt.key in draftImgFormats) draftImgFormats.remove(opt.key)
                        else draftImgFormats.add(opt.key)
                        refreshFormatChipsUi()
                    }
                }
                chipViews[opt.key] = chip
                row.addView(chip, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply {
                    if (colIdx < 2) rightMargin = UiKit.dp(ctx, 6)
                })
            }
            imgChipsContainer.addView(row)
        }
        // Quick presets under chips
        val presetRow = LinearLayout(ctx).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.END
            setPadding(0, UiKit.dp(ctx, 6), 0, 0)
        }
        val commonPresetBtn = TextView(ctx).apply {
            text = "仅常用(JPG/PNG/HEIC)"
            textSize = 11f
            setTextColor(Color.parseColor("#94A3B8"))
            setPadding(UiKit.dp(ctx, 8), UiKit.dp(ctx, 3), UiKit.dp(ctx, 8), UiKit.dp(ctx, 3))
            setOnClickListener {
                draftImgFormats.clear()
                draftImgFormats.addAll(listOf("jpg", "png", "heic"))
                refreshFormatChipsUi()
            }
        }
        val allPresetBtn = TextView(ctx).apply {
            text = "全选图片格式"
            textSize = 11f
            setTextColor(Color.parseColor("#38BDF8"))
            setPadding(UiKit.dp(ctx, 8), UiKit.dp(ctx, 3), UiKit.dp(ctx, 4), UiKit.dp(ctx, 3))
            setOnClickListener {
                draftImgFormats.clear()
                draftImgFormats.addAll(Prefs.ALL_IMAGE_FORMATS)
                refreshFormatChipsUi()
            }
        }
        presetRow.addView(commonPresetBtn)
        presetRow.addView(allPresetBtn)
        imgChipsContainer.addView(presetRow)
        fmtCard.addView(imgChipsContainer)

        fmtCard.addView(UiKit.createHairlineDivider(ctx))
        val (gifSwitchRow, _) = UiKit.createSwitchRow(
            ctx = ctx,
            title = "🎞️ GIF 动图",
            subtitle = "完整保留动态表情与帧率，不转静态图",
            checked = allowGif,
            accentColor = Color.parseColor("#8B5CF6"),
        ) {
            allowGif = it
            refreshFormatChipsUi()
        }
        fmtCard.addView(gifSwitchRow)

        fmtCard.addView(UiKit.createHairlineDivider(ctx))
        val (vidSwitchRow, _) = UiKit.createSwitchRow(
            ctx = ctx,
            title = "🎬 视频文件",
            subtitle = "MP4 / MOV 等原画无损同步（单文件 ≤ 100MB）",
            checked = allowVideo,
            accentColor = Color.parseColor("#F59E0B"),
        ) {
            allowVideo = it
            refreshFormatChipsUi()
        }
        fmtCard.addView(vidSwitchRow)

        bodyCol.addView(fmtCard, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = UiKit.dp(ctx, 12) })

        // ---------- Card 3: Searchable Album Picker ----------
        val albumCard = LinearLayout(ctx).apply {
            orientation = LinearLayout.VERTICAL
            background = UiKit.roundedBg(ctx, Color.parseColor("#141B26"), Color.parseColor("#1F2A3C"), 14)
            setPadding(UiKit.dp(ctx, 14), UiKit.dp(ctx, 12), UiKit.dp(ctx, 14), UiKit.dp(ctx, 12))
        }

        val albumHdr = LinearLayout(ctx).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(UiKit.dp(ctx, 2), 0, UiKit.dp(ctx, 2), UiKit.dp(ctx, 8))
        }
        albumHdr.addView(TextView(ctx).apply {
            text = "📁 选择要同步的手机相册"
            textSize = 12.5f
            setTextColor(Color.parseColor("#7DD3FC"))
            setTypeface(typeface, Typeface.BOLD)
        }, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        val selectedSummaryTv = TextView(ctx).apply {
            textSize = 11.5f
            setTextColor(Color.parseColor("#34D399"))
            setTypeface(typeface, Typeface.BOLD)
        }
        albumHdr.addView(selectedSummaryTv)
        albumCard.addView(albumHdr)

        // Real-Time Album Search Bar
        val searchBox = LinearLayout(ctx).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            background = UiKit.roundedBg(ctx, Color.parseColor("#0A0E14"), Color.parseColor("#334155"), 12)
            setPadding(UiKit.dp(ctx, 12), UiKit.dp(ctx, 2), UiKit.dp(ctx, 6), UiKit.dp(ctx, 2))
        }
        val searchClearBtn = TextView(ctx).apply {
            text = "✕"
            textSize = 13f
            setTextColor(Color.parseColor("#94A3B8"))
            setPadding(UiKit.dp(ctx, 8), UiKit.dp(ctx, 6), UiKit.dp(ctx, 8), UiKit.dp(ctx, 6))
            visibility = View.GONE
        }
        val albumSearchEt = EditText(ctx).apply {
            hint = "🔍 搜索手机相册文件夹（如 Camera、WeiXin）..."
            textSize = 13f
            setTextColor(Color.WHITE)
            setHintTextColor(Color.parseColor("#64748B"))
            background = null
            isSingleLine = true
        }
        searchBox.addView(albumSearchEt, LinearLayout.LayoutParams(0, UiKit.dp(ctx, 38), 1f))
        searchBox.addView(searchClearBtn)
        albumCard.addView(searchBox, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = UiKit.dp(ctx, 8) })

        // Quick Filter Row ("只看已选" / "清空已选")
        val quickRow = LinearLayout(ctx).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, 0, 0, UiKit.dp(ctx, 8))
        }
        val onlySelBtn = TextView(ctx).apply {
            textSize = 11.5f
            setTypeface(typeface, Typeface.BOLD)
            setPadding(UiKit.dp(ctx, 10), UiKit.dp(ctx, 5), UiKit.dp(ctx, 10), UiKit.dp(ctx, 5))
        }
        val clearSelBtn = TextView(ctx).apply {
            text = "清空已选"
            textSize = 11.5f
            setTextColor(Color.parseColor("#94A3B8"))
            setPadding(UiKit.dp(ctx, 10), UiKit.dp(ctx, 5), UiKit.dp(ctx, 10), UiKit.dp(ctx, 5))
            background = UiKit.clickableBg(ctx, Color.parseColor("#0D131E"), Color.parseColor("#1E293B"), Color.parseColor("#334155"), 10)
        }
        val matchCountTv = TextView(ctx).apply {
            textSize = 11f
            setTextColor(Color.parseColor("#64748B"))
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

        // ==================== Sticky Action Footer ====================
        modalRoot.addView(UiKit.createHairlineDivider(ctx))
        val footer = LinearLayout(ctx).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(UiKit.dp(ctx, 14), UiKit.dp(ctx, 12), UiKit.dp(ctx, 14), UiKit.dp(ctx, 14))
        }
        var dlgRef: AlertDialog? = null

        fun persistPrefs(): Boolean {
            Prefs.setSyncFolders(ctx, draftFolders)
            Prefs.setAutoSyncEnabled(ctx, autoSyncEnabled)
            Prefs.setWifiOnlySync(ctx, wifiOnlyEnabled)
            Prefs.setSyncImagesEnabled(ctx, allowImages)
            Prefs.setSyncGifEnabled(ctx, allowGif)
            Prefs.setSyncVideoEnabled(ctx, allowVideo)
            Prefs.setSyncImageFormats(ctx, draftImgFormats)
            return true
        }

        val saveOnlyBtn = UiKit.createButton(
            ctx = ctx,
            label = "仅保存设置",
            normalHex = "#1E293B",
            pressedHex = "#334155",
            strokeHex = "#475569",
            textHex = "#E2E8F0",
            radiusDp = 12,
        ) {
            persistPrefs()
            dlgRef?.dismiss()
            onSaved(false)
        }
        val saveAndSyncBtn = UiKit.createButton(
            ctx = ctx,
            label = "🚀 保存并立即同步",
            normalHex = "#059669",
            pressedHex = "#047857",
            strokeHex = "#34D399",
            textHex = "#FFFFFF",
            radiusDp = 12,
        ) {
            val hasAnyType = (allowImages && draftImgFormats.isNotEmpty()) || allowGif || allowVideo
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
        footer.addView(saveOnlyBtn, LinearLayout.LayoutParams(0, UiKit.dp(ctx, 44), 0.9f).apply {
            rightMargin = UiKit.dp(ctx, 10)
        })
        footer.addView(saveAndSyncBtn, LinearLayout.LayoutParams(0, UiKit.dp(ctx, 44), 1.3f))
        modalRoot.addView(footer)

        // ==================== Reactive Album List Rendering ====================
        // Sort initially so already-selected albums appear right at the top
        val sortedFolders = folders.sortedWith(Comparator { a, b ->
            val aSel = if (draftFolders.contains(a.name)) 1 else 0
            val bSel = if (draftFolders.contains(b.name)) 1 else 0
            if (aSel != bSel) bSel.compareTo(aSel) else b.totalCount.compareTo(a.totalCount)
        })

        fun estimateFolderMatchingCount(f: LocalFolderSummary): Int {
            var total = 0
            if (allowImages && draftImgFormats.isNotEmpty()) total += f.imageCount
            if (allowGif) total += f.gifCount
            if (allowVideo) total += f.videoCount
            return total
        }

        fun updateSummaryHeader() {
            val selFolders = sortedFolders.filter { draftFolders.contains(it.name) }
            val estCount = selFolders.sumOf { estimateFolderMatchingCount(it) }
            selectedSummaryTv.text = if (draftFolders.isEmpty()) {
                "未选相册（共 ${sortedFolders.size} 个）"
            } else {
                "已选 ${draftFolders.size} 个 · 约 $estCount 项"
            }
            selectedSummaryTv.setTextColor(
                if (draftFolders.isEmpty()) Color.parseColor("#94A3B8") else Color.parseColor("#34D399")
            )
            onlySelBtn.text = if (onlySelectedMode) "✓ 只看已选(${draftFolders.size})" else "只看已选(${draftFolders.size})"
            onlySelBtn.setTextColor(if (onlySelectedMode) Color.WHITE else Color.parseColor("#CBD5E1"))
            onlySelBtn.background = UiKit.clickableBg(
                ctx,
                if (onlySelectedMode) Color.parseColor("#0284C7") else Color.parseColor("#0D131E"),
                Color.parseColor("#1E293B"),
                if (onlySelectedMode) Color.parseColor("#38BDF8") else Color.parseColor("#334155"),
                10
            )
        }

        fun renderAlbumList() {
            albumListContainer.removeAllViews()
            updateSummaryHeader()
            val q = searchQuery.trim().lowercase(Locale.US)
            val filtered = sortedFolders.filter { f ->
                val matchesQ = q.isEmpty() || f.name.lowercase(Locale.US).contains(q)
                val matchesSel = !onlySelectedMode || draftFolders.contains(f.name)
                matchesQ && matchesSel
            }
            matchCountTv.text = "显示 ${filtered.size} / ${sortedFolders.size} 个相册"

            if (filtered.isEmpty()) {
                albumListContainer.addView(TextView(ctx).apply {
                    text = when {
                        sortedFolders.isEmpty() -> "未扫描到可同步的本地相册文件夹\n请确认已授予照片/视频全部访问权限"
                        onlySelectedMode && draftFolders.isEmpty() -> "还没有勾选任何相册，点上方「只看已选」取消筛选"
                        else -> "未找到包含「$searchQuery」的相册"
                    }
                    textSize = 12.5f
                    setTextColor(Color.parseColor("#64748B"))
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
                        if (isSelected) Color.parseColor("#102238") else Color.parseColor("#0D131E"),
                        Color.parseColor("#1E293B"),
                        if (isSelected) Color.parseColor("#38BDF8") else Color.parseColor("#1E293B"),
                        12
                    )
                    setPadding(UiKit.dp(ctx, 12), UiKit.dp(ctx, 10), UiKit.dp(ctx, 12), UiKit.dp(ctx, 10))
                }
                val infoCol = LinearLayout(ctx).apply { orientation = LinearLayout.VERTICAL }
                infoCol.addView(TextView(ctx).apply {
                    text = f.name
                    textSize = 14f
                    setTextColor(if (isSelected) Color.WHITE else Color.parseColor("#E2E8F0"))
                    setTypeface(typeface, Typeface.BOLD)
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.END
                })

                val metaParts = mutableListOf<String>()
                if (f.imageCount > 0) metaParts.add("🖼️ ${f.imageCount}图" + if (!allowImages || draftImgFormats.isEmpty()) "(已排除)" else "")
                if (f.gifCount > 0) metaParts.add("🎞️ ${f.gifCount}GIF" + if (!allowGif) "(已排除)" else "")
                if (f.videoCount > 0) metaParts.add("🎬 ${f.videoCount}视频" + if (!allowVideo) "(已排除)" else "")
                metaParts.add(f.formatSize())

                infoCol.addView(TextView(ctx).apply {
                    text = metaParts.joinToString(" · ")
                    textSize = 11.5f
                    setTextColor(if (isSelected) Color.parseColor("#93C5FD") else Color.parseColor("#94A3B8"))
                    setPadding(0, UiKit.dp(ctx, 3), 0, 0)
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.END
                })

                val checkBadge = TextView(ctx).apply {
                    text = if (isSelected) "✓" else ""
                    textSize = 13f
                    setTextColor(Color.WHITE)
                    setTypeface(typeface, Typeface.BOLD)
                    gravity = Gravity.CENTER
                    background = UiKit.roundedBg(
                        ctx,
                        if (isSelected) Color.parseColor("#0284C7") else Color.parseColor("#0F172A"),
                        if (isSelected) Color.parseColor("#38BDF8") else Color.parseColor("#475569"),
                        12
                    )
                }

                row.addView(infoCol, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply {
                    rightMargin = UiKit.dp(ctx, 10)
                })
                row.addView(checkBadge, LinearLayout.LayoutParams(UiKit.dp(ctx, 24), UiKit.dp(ctx, 24)))
                row.setOnClickListener {
                    if (draftFolders.contains(f.name)) draftFolders.remove(f.name)
                    else draftFolders.add(f.name)
                    refreshSummariesRef?.invoke()
                }
                albumListContainer.addView(row, LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
                ).apply { bottomMargin = UiKit.dp(ctx, 7) })
            }
        }

        refreshSummariesRef = { renderAlbumList() }

        albumSearchEt.addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
            override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {
                searchQuery = s?.toString().orEmpty()
                searchClearBtn.visibility = if (searchQuery.isNotEmpty()) View.VISIBLE else View.GONE
                renderAlbumList()
            }
            override fun afterTextChanged(s: Editable?) {}
        })
        searchClearBtn.setOnClickListener {
            albumSearchEt.setText("")
        }
        onlySelBtn.setOnClickListener {
            onlySelectedMode = !onlySelectedMode
            renderAlbumList()
        }
        clearSelBtn.setOnClickListener {
            if (draftFolders.isNotEmpty()) {
                draftFolders.clear()
                renderAlbumList()
            }
        }

        refreshFormatChipsUi()

        val dlg = UiKit.showDarkCardDialog(ctx, modalRoot, widthRatio = 0.94f)
        dlgRef = dlg
        closeBtn.setOnClickListener { dlg.dismiss() }

        // Keep inline progress card synced if sync is actively running while dialog is open
        val prevListener = LocalSyncManager.progressListener
        LocalSyncManager.progressListener = { prog ->
            prevListener?.invoke(prog)
            inlineProgressCard.render(prog)
        }
        dlg.setOnDismissListener {
            LocalSyncManager.progressListener = prevListener
        }
        return dlg
    }
}
