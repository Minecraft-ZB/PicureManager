package com.qubaobao.picturemanager

import android.content.Context
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.ColorDrawable
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.StateListDrawable
import android.text.InputType
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.view.animation.DecelerateInterpolator
import android.view.animation.OvershootInterpolator
import android.view.animation.PathInterpolator
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.TextView
import androidx.appcompat.app.AlertDialog

/**
 * Cupertino / Apple iOS 18 Dark Mode Design System & Tactile Motion Kit:
 * - Authentic OLED / deep graphite color tokens & 1px indented separators
 * - Elastic spring press animations + Taptic-style haptics
 * - Pure-Canvas AppleSwitchView with nested master/child grouped cards
 * - Unified dark modal cards (zero raw system AlertDialog chrome anywhere)
 */
object UiKit {

    object Colors {
        val BG_OLED = Color.parseColor("#000000")
        val BG_CANVAS = Color.parseColor("#0B0D12")
        val SURFACE_CARD = Color.parseColor("#16181F")
        val SURFACE_CARD_PRESSED = Color.parseColor("#21242E")
        val SURFACE_ELEVATED = Color.parseColor("#1C1F28")
        val SURFACE_INSET = Color.parseColor("#101218")
        val SURFACE_MODAL = Color.parseColor("#14161D")
        val STROKE_SUBTLE = Color.parseColor("#262936")
        val SEPARATOR = Color.parseColor("#2A2D39")

        val BLUE = Color.parseColor("#0A84FF")
        val BLUE_PRESSED = Color.parseColor("#0070E0")
        val GREEN = Color.parseColor("#30D158")
        val GREEN_PRESSED = Color.parseColor("#24B44B")
        val INDIGO = Color.parseColor("#5E5CE6")
        val PURPLE = Color.parseColor("#BF5AF2")
        val ORANGE = Color.parseColor("#FF9F0A")
        val RED = Color.parseColor("#FF453A")
        val RED_PRESSED = Color.parseColor("#D9382E")
        val TEAL = Color.parseColor("#64D2FF")

        val TEXT_PRIMARY = Color.parseColor("#FFFFFF")
        val TEXT_SECONDARY = Color.parseColor("#98989F")
        val TEXT_TERTIARY = Color.parseColor("#636366")
    }

    val APPLE_EASE_OUT = PathInterpolator(0.22f, 1f, 0.36f, 1f)
    val APPLE_SPRING = OvershootInterpolator(1.25f)
    private val PRESS_DOWN_INTERP = DecelerateInterpolator()

    fun dp(ctx: Context, v: Int): Int = (v * ctx.resources.displayMetrics.density).toInt()

    fun hapticTick(v: View?) {
        try {
            v?.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
        } catch (_: Exception) {
        }
    }

    fun hapticSelect(v: View?) {
        try {
            v?.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
        } catch (_: Exception) {
        }
    }

    /**
     * Attaches iOS-style elastic press-scale feedback without swallowing click or scroll events.
     */
    fun attachSpringPress(view: View, scaleDown: Float = 0.965f, dimAlpha: Float = 0.88f) {
        view.setOnTouchListener { v, ev ->
            when (ev.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    v.animate().cancel()
                    v.animate()
                        .scaleX(scaleDown)
                        .scaleY(scaleDown)
                        .alpha(dimAlpha)
                        .setDuration(85L)
                        .setInterpolator(PRESS_DOWN_INTERP)
                        .start()
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                    v.animate().cancel()
                    v.animate()
                        .scaleX(1f)
                        .scaleY(1f)
                        .alpha(1f)
                        .setDuration(220L)
                        .setInterpolator(APPLE_SPRING)
                        .start()
                }
            }
            false
        }
    }

    fun roundedBg(ctx: Context, fillColor: Int, strokeColor: Int = 0, radiusDp: Int = 14): GradientDrawable {
        return GradientDrawable().apply {
            setColor(fillColor)
            cornerRadius = dp(ctx, radiusDp).toFloat()
            if (strokeColor != 0) setStroke(dp(ctx, 1).coerceAtLeast(1), strokeColor)
        }
    }

    fun clickableBg(
        ctx: Context,
        normalColor: Int,
        pressedColor: Int,
        strokeColor: Int = 0,
        radiusDp: Int = 14,
    ): StateListDrawable {
        return StateListDrawable().apply {
            addState(intArrayOf(android.R.attr.state_pressed), roundedBg(ctx, pressedColor, strokeColor, radiusDp))
            addState(intArrayOf(), roundedBg(ctx, normalColor, strokeColor, radiusDp))
        }
    }

    fun createSectionHeader(ctx: Context, title: String): TextView {
        return TextView(ctx).apply {
            text = title
            textSize = 12.5f
            letterSpacing = 0.03f
            setTextColor(Colors.TEXT_SECONDARY)
            setTypeface(typeface, Typeface.BOLD)
            setPadding(dp(ctx, 14), dp(ctx, 4), dp(ctx, 14), dp(ctx, 7))
        }
    }

    fun createGroupedCard(ctx: Context, padH: Int = 16, padV: Int = 6): LinearLayout {
        return LinearLayout(ctx).apply {
            orientation = LinearLayout.VERTICAL
            background = roundedBg(ctx, Colors.SURFACE_CARD, Colors.STROKE_SUBTLE, 16)
            setPadding(dp(ctx, padH), dp(ctx, padV), dp(ctx, padH), dp(ctx, padV))
        }
    }

    /**
     * Indented Cupertino sub-group container for child switches nested under a master switch.
     */
    fun createNestedSubGroup(ctx: Context, accentColor: Int = Colors.BLUE): LinearLayout {
        val outer = LinearLayout(ctx).apply {
            orientation = LinearLayout.HORIZONTAL
            background = roundedBg(ctx, Colors.SURFACE_INSET, Colors.SEPARATOR, 13)
            setPadding(dp(ctx, 10), dp(ctx, 4), dp(ctx, 12), dp(ctx, 4))
        }
        val accentBar = View(ctx).apply {
            background = roundedBg(ctx, accentColor, 0, 2)
        }
        outer.addView(accentBar, LinearLayout.LayoutParams(dp(ctx, 3), LinearLayout.LayoutParams.MATCH_PARENT).apply {
            topMargin = dp(ctx, 8)
            bottomMargin = dp(ctx, 8)
            rightMargin = dp(ctx, 10)
        })
        return outer
    }

    fun createSwitchRow(
        ctx: Context,
        title: String,
        subtitle: String? = null,
        checked: Boolean,
        accentColor: Int = Colors.GREEN,
        isChild: Boolean = false,
        onToggle: (Boolean) -> Unit,
    ): Pair<LinearLayout, AppleSwitchView> {
        val row = LinearLayout(ctx).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(
                dp(ctx, if (isChild) 2 else 2),
                dp(ctx, if (isChild) 9 else 11),
                dp(ctx, 0),
                dp(ctx, if (isChild) 9 else 11)
            )
        }
        val textCol = LinearLayout(ctx).apply { orientation = LinearLayout.VERTICAL }
        textCol.addView(TextView(ctx).apply {
            text = title
            textSize = if (isChild) 13.5f else 14.5f
            setTextColor(if (isChild) Color.parseColor("#E5E5EA") else Colors.TEXT_PRIMARY)
            setTypeface(typeface, if (isChild) Typeface.NORMAL else Typeface.BOLD)
        })
        if (!subtitle.isNullOrBlank()) {
            textCol.addView(TextView(ctx).apply {
                text = subtitle
                textSize = 11.5f
                setTextColor(Colors.TEXT_SECONDARY)
                setLineSpacing(dp(ctx, 2).toFloat(), 1.0f)
                setPadding(0, dp(ctx, 2), 0, 0)
            })
        }
        val sw = AppleSwitchView(ctx, initialChecked = checked, onColor = accentColor).apply {
            contentDescription = title
        }
        sw.onCheckedChanged = { onToggle(it) }
        row.setOnClickListener { sw.toggle(notifyListener = true) }
        row.addView(textCol, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply {
            rightMargin = dp(ctx, 12)
        })
        row.addView(sw)
        return Pair(row, sw)
    }

    /**
     * Smoothly expands or collapses a nested container with subtle Apple opacity + glide transition.
     */
    fun setSectionExpanded(view: View, expanded: Boolean, animate: Boolean = true) {
        if (!animate) {
            view.animate().cancel()
            view.visibility = if (expanded) View.VISIBLE else View.GONE
            view.alpha = if (expanded) 1f else 0f
            view.translationY = 0f
            return
        }
        if (expanded) {
            if (view.visibility == View.VISIBLE && view.alpha >= 0.99f) return
            view.animate().cancel()
            view.visibility = View.VISIBLE
            view.alpha = 0f
            view.translationY = -dp(view.context, 6).toFloat()
            view.animate()
                .alpha(1f)
                .translationY(0f)
                .setDuration(200L)
                .setInterpolator(APPLE_EASE_OUT)
                .start()
        } else {
            if (view.visibility == View.GONE) return
            view.animate().cancel()
            view.animate()
                .alpha(0f)
                .translationY(-dp(view.context, 4).toFloat())
                .setDuration(140L)
                .setInterpolator(APPLE_EASE_OUT)
                .withEndAction {
                    view.visibility = View.GONE
                    view.translationY = 0f
                    view.alpha = 1f
                }
                .start()
        }
    }

    fun createHairlineDivider(ctx: Context, color: Int = Colors.SEPARATOR, insetStartDp: Int = 0): View {
        return View(ctx).apply {
            setBackgroundColor(color)
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                1
            ).apply {
                if (insetStartDp > 0) leftMargin = dp(ctx, insetStartDp)
            }
        }
    }

    fun createDarkInput(
        ctx: Context,
        hintText: String,
        preset: String = "",
        inputTypeFlags: Int = InputType.TYPE_CLASS_TEXT,
    ): EditText {
        return EditText(ctx).apply {
            hint = hintText
            setText(preset)
            isSingleLine = true
            inputType = inputTypeFlags
            textSize = 14.5f
            setTextColor(Colors.TEXT_PRIMARY)
            setHintTextColor(Colors.TEXT_TERTIARY)
            background = roundedBg(ctx, Colors.SURFACE_INSET, Colors.STROKE_SUBTLE, 12)
            setPadding(dp(ctx, 14), dp(ctx, 11), dp(ctx, 14), dp(ctx, 11))
            if (preset.isNotEmpty()) setSelection(preset.length)
        }
    }

    fun createSegmentedControl(
        ctx: Context,
        options: List<String>,
        initialSelected: Int = 0,
        onSelected: (Int) -> Unit,
    ): LinearLayout {
        var selected = initialSelected.coerceIn(0, (options.size - 1).coerceAtLeast(0))
        val container = LinearLayout(ctx).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            background = roundedBg(ctx, Colors.SURFACE_INSET, Colors.SEPARATOR, 11)
            setPadding(dp(ctx, 3), dp(ctx, 3), dp(ctx, 3), dp(ctx, 3))
        }
        val tabs = mutableListOf<TextView>()

        fun refresh() {
            tabs.forEachIndexed { idx, tv ->
                val active = idx == selected
                tv.setTextColor(if (active) Colors.TEXT_PRIMARY else Colors.TEXT_SECONDARY)
                tv.setTypeface(null, if (active) Typeface.BOLD else Typeface.NORMAL)
                tv.background = if (active) {
                    roundedBg(ctx, Color.parseColor("#2C303D"), Color.parseColor("#3E4354"), 8)
                } else {
                    null
                }
            }
        }

        options.forEachIndexed { idx, label ->
            val tv = TextView(ctx).apply {
                text = label
                textSize = 13f
                gravity = Gravity.CENTER
                setPadding(dp(ctx, 8), dp(ctx, 8), dp(ctx, 8), dp(ctx, 8))
                setOnClickListener {
                    if (selected != idx) {
                        selected = idx
                        hapticTick(this)
                        refresh()
                        onSelected(idx)
                    }
                }
            }
            tabs.add(tv)
            container.addView(tv, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        }
        refresh()
        return container
    }

    fun createButton(
        ctx: Context,
        label: String,
        normalHex: String,
        pressedHex: String,
        strokeHex: String? = null,
        textHex: String = "#FFFFFF",
        radiusDp: Int = 12,
        onClick: () -> Unit,
    ): TextView {
        return TextView(ctx).apply {
            text = label
            textSize = 14f
            setTextColor(Color.parseColor(textHex))
            setTypeface(typeface, Typeface.BOLD)
            gravity = Gravity.CENTER
            setPadding(dp(ctx, 12), dp(ctx, 11), dp(ctx, 12), dp(ctx, 11))
            background = clickableBg(
                ctx,
                Color.parseColor(normalHex),
                Color.parseColor(pressedHex),
                strokeHex?.let { Color.parseColor(it) } ?: 0,
                radiusDp
            )
            attachSpringPress(this, scaleDown = 0.965f, dimAlpha = 0.90f)
            setOnClickListener {
                hapticTick(this)
                onClick()
            }
        }
    }

    /**
     * Unified Apple Dark Card Modal with smooth spring entrance & zero raw system chrome.
     */
    fun showDarkCardDialog(
        ctx: Context,
        cardView: View,
        widthRatio: Float = 0.92f,
        cancelable: Boolean = true,
    ): AlertDialog {
        val dlg = AlertDialog.Builder(ctx)
            .setView(cardView)
            .setCancelable(cancelable)
            .create()
        dlg.show()
        dlg.window?.let { win ->
            win.setBackgroundDrawable(ColorDrawable(Color.TRANSPARENT))
            win.setDimAmount(0.62f)
            val dm = ctx.resources.displayMetrics
            win.setLayout(
                (dm.widthPixels * widthRatio).toInt(),
                ViewGroup.LayoutParams.WRAP_CONTENT
            )
            win.clearFlags(WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_ALT_FOCUSABLE_IM)
            win.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_STATE_ALWAYS_HIDDEN or WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE)
        }
        cardView.alpha = 0f
        cardView.scaleX = 0.94f
        cardView.scaleY = 0.94f
        cardView.translationY = dp(ctx, 18).toFloat()
        cardView.animate()
            .alpha(1f)
            .scaleX(1f)
            .scaleY(1f)
            .translationY(0f)
            .setDuration(230L)
            .setInterpolator(APPLE_EASE_OUT)
            .start()
        return dlg
    }

    fun showConfirmDialog(
        ctx: Context,
        title: String,
        message: String,
        confirmLabel: String = "确认",
        cancelLabel: String = "取消",
        destructive: Boolean = false,
        onCancel: (() -> Unit)? = null,
        onConfirm: () -> Unit,
    ): AlertDialog {
        val card = LinearLayout(ctx).apply {
            orientation = LinearLayout.VERTICAL
            background = roundedBg(ctx, Colors.SURFACE_MODAL, Colors.STROKE_SUBTLE, 20)
            setPadding(dp(ctx, 20), dp(ctx, 20), dp(ctx, 20), dp(ctx, 18))
        }
        card.addView(TextView(ctx).apply {
            text = title
            textSize = 17f
            setTextColor(Colors.TEXT_PRIMARY)
            setTypeface(typeface, Typeface.BOLD)
        })
        card.addView(TextView(ctx).apply {
            text = message
            textSize = 13.5f
            setTextColor(Colors.TEXT_SECONDARY)
            setLineSpacing(dp(ctx, 4).toFloat(), 1.0f)
            setPadding(0, dp(ctx, 8), 0, dp(ctx, 18))
        })
        var dlgRef: AlertDialog? = null
        var confirmed = false
        val row = LinearLayout(ctx).apply { orientation = LinearLayout.HORIZONTAL }
        val cancelBtn = createButton(ctx, cancelLabel, "#232632", "#2F3342", "#35394A", "#E5E5EA", 12) {
            dlgRef?.dismiss()
        }
        val okBtn = createButton(
            ctx,
            confirmLabel,
            if (destructive) "#FF453A" else "#0A84FF",
            if (destructive) "#D9382E" else "#0070E0",
            null,
            "#FFFFFF",
            12
        ) {
            confirmed = true
            dlgRef?.dismiss()
            onConfirm()
        }
        row.addView(cancelBtn, LinearLayout.LayoutParams(0, dp(ctx, 44), 1f).apply { rightMargin = dp(ctx, 10) })
        row.addView(okBtn, LinearLayout.LayoutParams(0, dp(ctx, 44), 1.15f))
        card.addView(row)
        val dlg = showDarkCardDialog(ctx, card, widthRatio = 0.88f)
        dlgRef = dlg
        if (onCancel != null) {
            dlg.setOnDismissListener {
                if (!confirmed) onCancel()
            }
        }
        return dlg
    }

    fun showInfoDialog(
        ctx: Context,
        title: String,
        rows: List<Pair<String, String>>,
        buttonLabel: String = "知道了",
    ): AlertDialog {
        val card = LinearLayout(ctx).apply {
            orientation = LinearLayout.VERTICAL
            background = roundedBg(ctx, Colors.SURFACE_MODAL, Colors.STROKE_SUBTLE, 20)
            setPadding(dp(ctx, 18), dp(ctx, 18), dp(ctx, 18), dp(ctx, 16))
        }
        card.addView(TextView(ctx).apply {
            text = title
            textSize = 17f
            setTextColor(Colors.TEXT_PRIMARY)
            setTypeface(typeface, Typeface.BOLD)
            setPadding(dp(ctx, 2), 0, dp(ctx, 2), dp(ctx, 12))
        })
        val group = createGroupedCard(ctx, padH = 14, padV = 4)
        rows.forEachIndexed { idx, (k, v) ->
            if (idx > 0) group.addView(createHairlineDivider(ctx))
            val r = LinearLayout(ctx).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.TOP
                setPadding(0, dp(ctx, 9), 0, dp(ctx, 9))
            }
            r.addView(TextView(ctx).apply {
                text = k
                textSize = 12.5f
                setTextColor(Colors.TEXT_SECONDARY)
            }, LinearLayout.LayoutParams(dp(ctx, 76), LinearLayout.LayoutParams.WRAP_CONTENT).apply {
                rightMargin = dp(ctx, 8)
            })
            r.addView(TextView(ctx).apply {
                text = v
                textSize = 13f
                setTextColor(Colors.TEXT_PRIMARY)
                setLineSpacing(dp(ctx, 2).toFloat(), 1.0f)
            }, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
            group.addView(r)
        }
        card.addView(group, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(ctx, 14) })
        var dlgRef: AlertDialog? = null
        val okBtn = createButton(ctx, buttonLabel, "#0A84FF", "#0070E0", null, "#FFFFFF", 12) {
            dlgRef?.dismiss()
        }
        card.addView(okBtn, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, dp(ctx, 44)))
        dlgRef = showDarkCardDialog(ctx, card, widthRatio = 0.90f)
        return dlgRef
    }

    fun showInputDialog(
        ctx: Context,
        title: String,
        subtitle: String? = null,
        hint: String,
        preset: String = "",
        inputType: Int = InputType.TYPE_CLASS_TEXT,
        unitSuffix: String? = null,
        confirmLabel: String = "保存",
        autoFocusKeyboard: Boolean = true,
        onConfirm: (String, AlertDialog) -> Unit,
    ): AlertDialog {
        val card = LinearLayout(ctx).apply {
            orientation = LinearLayout.VERTICAL
            background = roundedBg(ctx, Colors.SURFACE_MODAL, Colors.STROKE_SUBTLE, 20)
            setPadding(dp(ctx, 20), dp(ctx, 20), dp(ctx, 20), dp(ctx, 18))
        }
        card.addView(TextView(ctx).apply {
            text = title
            textSize = 17f
            setTextColor(Colors.TEXT_PRIMARY)
            setTypeface(typeface, Typeface.BOLD)
        })
        if (!subtitle.isNullOrBlank()) {
            card.addView(TextView(ctx).apply {
                text = subtitle
                textSize = 12.5f
                setTextColor(Colors.TEXT_SECONDARY)
                setLineSpacing(dp(ctx, 3).toFloat(), 1.0f)
                setPadding(0, dp(ctx, 6), 0, dp(ctx, 12))
            })
        } else {
            card.addView(View(ctx), LinearLayout.LayoutParams(1, dp(ctx, 12)))
        }
        val inputRow = LinearLayout(ctx).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        val et = createDarkInput(ctx, hint, preset, inputType)
        inputRow.addView(et, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        if (!unitSuffix.isNullOrBlank()) {
            inputRow.addView(TextView(ctx).apply {
                text = unitSuffix
                textSize = 14.5f
                setTextColor(Colors.TEXT_SECONDARY)
                setTypeface(typeface, Typeface.BOLD)
                setPadding(dp(ctx, 10), 0, dp(ctx, 2), 0)
            })
        }
        card.addView(inputRow, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(ctx, 16) })

        var dlgRef: AlertDialog? = null
        val btnRow = LinearLayout(ctx).apply { orientation = LinearLayout.HORIZONTAL }
        val cancelBtn = createButton(ctx, "取消", "#232632", "#2F3342", "#35394A", "#E5E5EA", 12) {
            dlgRef?.dismiss()
        }
        val saveBtn = createButton(ctx, confirmLabel, "#0A84FF", "#0070E0", null, "#FFFFFF", 12) {
            val d = dlgRef ?: return@createButton
            onConfirm(et.text?.toString()?.trim().orEmpty(), d)
        }
        btnRow.addView(cancelBtn, LinearLayout.LayoutParams(0, dp(ctx, 44), 1f).apply { rightMargin = dp(ctx, 10) })
        btnRow.addView(saveBtn, LinearLayout.LayoutParams(0, dp(ctx, 44), 1.2f))
        card.addView(btnRow)
        val dlg = showDarkCardDialog(ctx, card, widthRatio = 0.90f)
        dlgRef = dlg
        if (autoFocusKeyboard) {
            et.post {
                et.requestFocus()
                try {
                    val imm = ctx.getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager
                    imm?.showSoftInput(et, InputMethodManager.SHOW_IMPLICIT)
                } catch (_: Exception) {
                }
            }
        }
        return dlg
    }
}
