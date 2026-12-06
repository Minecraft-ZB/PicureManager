package com.qubaobao.picturemanager

import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.Typeface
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
    )

    fun show(
        ctx: Context,
        initialFolders: List<LocalFolderSummary>?,
        uploadTargetName: String,
        onSaved: (startSyncNow: Boolean) -> Unit,
    ): Handle {
        val draftFolders = LinkedHashSet(Prefs.getSyncFolders(ctx))
        val draftImgFormats = LinkedHashSet(Prefs.getSyncImageFormats(ctx))
        val draftVideoFormats = LinkedHashSet(Prefs.getSyncVideoFormats(ctx))
        var allowImages = Prefs.isSyncImagesEnabled(ctx)
        var allowGif = Prefs.isSyncGifEnabled(ctx)
        var allowVideo = Prefs.isSyncVideoEnabled(ctx)
        var autoSyncEnabled = Prefs.isAutoSyncEnabled(ctx)
        var wifiOnlyEnabled = Prefs.isWifiOnlySync(ctx)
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
            subtitle = "关闭即暂停同步；开启后可在下方按图片 / GIF / 视频独立控制",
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
            subtitle = "原画无损同步（单文件 ≤ 100MB），可细选格式",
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
            Prefs.setSyncImagesEnabled(ctx, allowImages)
            Prefs.setSyncGifEnabled(ctx, allowGif)
            Prefs.setSyncVideoEnabled(ctx, allowVideo)
            Prefs.setSyncImageFormats(ctx, draftImgFormats)
            Prefs.setSyncVideoFormats(ctx, draftVideoFormats)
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
        fun sortedList(): List<LocalFolderSummary> = currentFolders.sortedWith(Comparator { a, b ->
            val aSel = if (draftFolders.contains(a.name)) 1 else 0
            val bSel = if (draftFolders.contains(b.name)) 1 else 0
            if (aSel != bSel) bSel.compareTo(aSel) else b.totalCount.compareTo(a.totalCount)
        })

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

                val metaParts = mutableListOf<String>()
                if (f.imageCount > 0) metaParts.add("图 ${f.imageCount}" + if (!allowImages || draftImgFormats.isEmpty()) "(已排除)" else "")
                if (f.gifCount > 0) metaParts.add("GIF ${f.gifCount}" + if (!allowGif) "(已排除)" else "")
                if (f.videoCount > 0) metaParts.add("视频 ${f.videoCount}" + if (!allowVideo || draftVideoFormats.isEmpty()) "(已排除)" else "")
                metaParts.add(f.formatSize())

                infoCol.addView(TextView(ctx).apply {
                    text = metaParts.joinToString(" · ")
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

        return Handle(dlg) { fresh ->
            if (!dlg.isShowing) return@Handle
            val wasScanning = isScanningAlbums
            isScanningAlbums = false
            currentFolders = fresh
            renderAlbumList(fadeIn = wasScanning)
        }
    }
}
