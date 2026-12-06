package com.qubaobao.picturemanager

import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.Typeface
import android.text.TextUtils
import android.view.Gravity
import android.view.View
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.TextView

/**
 * Rich, live visual dashboard card for Local Lossless Sync:
 * Displays status title, big percentage, smooth ProgressBar, 3-column live telemetry
 * (pending file count, remaining/total byte size, real-time speed + ETA), active filename,
 * and an inline Stop button while syncing.
 */
class SyncProgressCardView(
    ctx: Context,
    private val onCancelClick: () -> Unit = { LocalSyncManager.cancelSync() },
) : LinearLayout(ctx) {

    private val titleTv: TextView
    private val percentTv: TextView
    private val stopBtn: TextView
    private val progressBar: ProgressBar
    private val metricsRow: LinearLayout
    private val pendingValTv: TextView
    private val sizeValTv: TextView
    private val speedValTv: TextView
    private val detailTv: TextView

    init {
        orientation = LinearLayout.VERTICAL
        background = UiKit.roundedBg(ctx, UiKit.Colors.SURFACE_CARD, UiKit.Colors.STROKE_SUBTLE, 16)
        setPadding(UiKit.dp(ctx, 14), UiKit.dp(ctx, 12), UiKit.dp(ctx, 14), UiKit.dp(ctx, 12))
        visibility = View.GONE

        // Row 1: Title + Percentage + Stop button
        val topRow = LinearLayout(ctx).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        titleTv = TextView(ctx).apply {
            textSize = 13.5f
            setTextColor(UiKit.Colors.TEXT_PRIMARY)
            setTypeface(typeface, Typeface.BOLD)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        percentTv = TextView(ctx).apply {
            textSize = 14f
            setTextColor(UiKit.Colors.BLUE)
            setTypeface(typeface, Typeface.BOLD)
            setPadding(UiKit.dp(ctx, 8), 0, UiKit.dp(ctx, 6), 0)
        }
        stopBtn = TextView(ctx).apply {
            text = "停止"
            textSize = 11.5f
            setTextColor(Color.WHITE)
            setTypeface(typeface, Typeface.BOLD)
            setPadding(UiKit.dp(ctx, 10), UiKit.dp(ctx, 4), UiKit.dp(ctx, 10), UiKit.dp(ctx, 4))
            background = UiKit.clickableBg(
                ctx,
                UiKit.Colors.RED,
                UiKit.Colors.RED_PRESSED,
                0,
                12
            )
            visibility = View.GONE
            UiKit.attachSpringPress(this, 0.94f)
            setOnClickListener {
                UiKit.hapticTick(this)
                onCancelClick()
            }
        }
        topRow.addView(titleTv, LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
        topRow.addView(percentTv)
        topRow.addView(stopBtn)
        addView(topRow)

        // Row 2: Styled horizontal ProgressBar
        progressBar = ProgressBar(ctx, null, android.R.attr.progressBarStyleHorizontal).apply {
            max = 100
            progress = 0
            progressTintList = ColorStateList.valueOf(UiKit.Colors.BLUE)
            progressBackgroundTintList = ColorStateList.valueOf(UiKit.Colors.SEPARATOR)
        }
        addView(progressBar, LayoutParams(LayoutParams.MATCH_PARENT, UiKit.dp(ctx, 7)).apply {
            topMargin = UiKit.dp(ctx, 8)
            bottomMargin = UiKit.dp(ctx, 10)
        })

        // Row 3: 3-Column Metrics Strip
        metricsRow = LinearLayout(ctx).apply {
            orientation = LinearLayout.HORIZONTAL
        }

        fun buildMetricTile(label: String): Pair<LinearLayout, TextView> {
            val box = LinearLayout(ctx).apply {
                orientation = LinearLayout.VERTICAL
                gravity = Gravity.CENTER_HORIZONTAL
                background = UiKit.roundedBg(ctx, UiKit.Colors.SURFACE_INSET, UiKit.Colors.SEPARATOR, 11)
                setPadding(UiKit.dp(ctx, 6), UiKit.dp(ctx, 7), UiKit.dp(ctx, 6), UiKit.dp(ctx, 7))
            }
            val valTv = TextView(ctx).apply {
                text = "-"
                textSize = 12.5f
                setTextColor(UiKit.Colors.TEXT_PRIMARY)
                setTypeface(typeface, Typeface.BOLD)
                maxLines = 1
                ellipsize = TextUtils.TruncateAt.END
                gravity = Gravity.CENTER
            }
            val lblTv = TextView(ctx).apply {
                text = label
                textSize = 10.5f
                setTextColor(UiKit.Colors.TEXT_SECONDARY)
                setPadding(0, UiKit.dp(ctx, 2), 0, 0)
                maxLines = 1
                gravity = Gravity.CENTER
            }
            box.addView(valTv)
            box.addView(lblTv)
            return Pair(box, valTv)
        }

        val (pendingTile, pVal) = buildMetricTile("待上传数量")
        val (sizeTile, sVal) = buildMetricTile("待传 / 总大小")
        val (speedTile, spVal) = buildMetricTile("实时速度")
        pendingValTv = pVal
        sizeValTv = sVal
        speedValTv = spVal

        metricsRow.addView(pendingTile, LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = UiKit.dp(ctx, 6) })
        metricsRow.addView(sizeTile, LayoutParams(0, LayoutParams.WRAP_CONTENT, 1.15f).apply { rightMargin = UiKit.dp(ctx, 6) })
        metricsRow.addView(speedTile, LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
        addView(metricsRow)

        // Row 4: Current file / summary footer line
        detailTv = TextView(ctx).apply {
            textSize = 11.5f
            setTextColor(Color.parseColor("#94A3B8"))
            maxLines = 2
            ellipsize = TextUtils.TruncateAt.MIDDLE
            setPadding(UiKit.dp(ctx, 2), UiKit.dp(ctx, 8), UiKit.dp(ctx, 2), 0)
        }
        addView(detailTv)
    }

    private fun formatEta(sec: Long): String {
        if (sec <= 0L) return ""
        return when {
            sec >= 3600L -> " · 约${sec / 3600L}时${(sec % 3600L) / 60L}分"
            sec >= 60L -> " · 约${sec / 60L}分${sec % 60L}秒"
            else -> " · 约${sec}秒"
        }
    }

    fun render(prog: SyncProgress) {
        if (!prog.running && prog.phase == "idle" && prog.message == "未同步") {
            visibility = View.GONE
            return
        }
        visibility = View.VISIBLE

        val accentColor = when {
            prog.running -> UiKit.Colors.BLUE
            prog.phase == "done" -> UiKit.Colors.GREEN
            prog.phase == "error" || prog.phase == "cancelled" -> UiKit.Colors.ORANGE
            else -> UiKit.Colors.BLUE
        }
        background = UiKit.roundedBg(context, UiKit.Colors.SURFACE_CARD, accentColor, 16)

        val libLabel = if (prog.targetLibName.isNotBlank()) "「${prog.targetLibName}」" else "云端图库"
        titleTv.text = when {
            prog.running && prog.phase == "scanning" -> "🔍 正在扫描本地相册..."
            prog.running && prog.phase == "checking" -> "⚡ 正在校验去重 → $libLabel"
            prog.running -> "🚀 正在无损上传 → $libLabel"
            prog.phase == "done" -> "✅ $libLabel 无损同步完成"
            prog.phase == "cancelled" -> "⏹ 同步已暂停"
            prog.phase == "error" -> "⚠️ 同步提示"
            else -> prog.message
        }

        val showMetrics = prog.totalFiles > 0 || prog.totalBytes > 0L
        if (prog.running && prog.phase == "scanning" && !showMetrics) {
            progressBar.isIndeterminate = true
            percentTv.text = "扫描中"
            percentTv.setTextColor(accentColor)
        } else {
            progressBar.isIndeterminate = false
            val pct = prog.percent
            progressBar.progress = pct
            progressBar.progressTintList = ColorStateList.valueOf(accentColor)
            percentTv.text = if (showMetrics || prog.phase == "done") "$pct%" else ""
            percentTv.setTextColor(accentColor)
        }

        stopBtn.visibility = if (prog.running) View.VISIBLE else View.GONE
        metricsRow.visibility = if (showMetrics) View.VISIBLE else View.GONE

        if (showMetrics) {
            pendingValTv.text = if (prog.running) {
                "剩 ${prog.pendingFiles} / ${prog.totalFiles} 个"
            } else {
                "已处理 ${prog.completedFiles}/${prog.totalFiles}"
            }
            sizeValTv.text = if (prog.running) {
                "${LocalSyncManager.formatBytes(prog.remainingBytes)} / ${LocalSyncManager.formatBytes(prog.totalBytes)}"
            } else {
                "共 ${LocalSyncManager.formatBytes(prog.totalBytes)}"
            }
            speedValTv.text = when {
                prog.running && prog.speedBytesPerSec > 0L -> LocalSyncManager.formatSpeed(prog.speedBytesPerSec)
                prog.running -> "校验中..."
                prog.speedBytesPerSec > 0L -> "均速 ${LocalSyncManager.formatSpeed(prog.speedBytesPerSec)}"
                else -> "极速秒传"
            }
            speedValTv.setTextColor(
                if (prog.running && prog.speedBytesPerSec > 0L) Color.parseColor("#34D399")
                else Color.parseColor("#F1F5F9")
            )
        }

        detailTv.text = when {
            prog.running && prog.currentFileName.isNotBlank() -> {
                val eta = formatEta(prog.etaSeconds)
                "当前：${prog.currentFileName} · 新增 ${prog.uploadedCount} · 跳过 ${prog.skippedCount}$eta"
            }
            else -> prog.message
        }
    }
}
