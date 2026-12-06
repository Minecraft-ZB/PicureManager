package com.qubaobao.picturemanager

import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.ColorDrawable
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.StateListDrawable
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.TextView
import androidx.appcompat.app.AlertDialog
import androidx.appcompat.widget.SwitchCompat

/**
 * Shared dark-mode UI kit so dialogs, switches, inputs, and buttons stay visually consistent
 * across MainActivity, GalleryTabController, and SyncCenterDialog regardless of system DayNight mode.
 */
object UiKit {

    fun dp(ctx: Context, v: Int): Int = (v * ctx.resources.displayMetrics.density).toInt()

    fun roundedBg(ctx: Context, fillColor: Int, strokeColor: Int = 0, radiusDp: Int = 12): GradientDrawable {
        return GradientDrawable().apply {
            setColor(fillColor)
            cornerRadius = dp(ctx, radiusDp).toFloat()
            if (strokeColor != 0) setStroke(dp(ctx, 1), strokeColor)
        }
    }

    fun clickableBg(
        ctx: Context,
        normalColor: Int,
        pressedColor: Int,
        strokeColor: Int = 0,
        radiusDp: Int = 12,
    ): StateListDrawable {
        return StateListDrawable().apply {
            addState(intArrayOf(android.R.attr.state_pressed), roundedBg(ctx, pressedColor, strokeColor, radiusDp))
            addState(intArrayOf(), roundedBg(ctx, normalColor, strokeColor, radiusDp))
        }
    }

    fun createStyledSwitch(
        ctx: Context,
        checked: Boolean,
        accentColor: Int = Color.parseColor("#0EA5E9"),
    ): SwitchCompat {
        val states = arrayOf(
            intArrayOf(android.R.attr.state_checked),
            intArrayOf(),
        )
        val thumbColors = intArrayOf(
            Color.WHITE,
            Color.parseColor("#CBD5E1"),
        )
        val trackColors = intArrayOf(
            accentColor,
            Color.parseColor("#334155"),
        )
        return SwitchCompat(ctx).apply {
            isChecked = checked
            showText = false
            thumbTintList = ColorStateList(states, thumbColors)
            trackTintList = ColorStateList(states, trackColors)
        }
    }

    /**
     * Modern iOS/HyperOS-style settings row with title, optional subtitle, and right-aligned SwitchCompat.
     * Tapping anywhere on the row smoothly toggles the switch.
     */
    fun createSwitchRow(
        ctx: Context,
        title: String,
        subtitle: String? = null,
        checked: Boolean,
        accentColor: Int = Color.parseColor("#0EA5E9"),
        onToggle: (Boolean) -> Unit,
    ): Pair<LinearLayout, SwitchCompat> {
        val row = LinearLayout(ctx).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(ctx, 4), dp(ctx, 10), dp(ctx, 2), dp(ctx, 10))
        }
        val textCol = LinearLayout(ctx).apply { orientation = LinearLayout.VERTICAL }
        textCol.addView(TextView(ctx).apply {
            text = title
            textSize = 14f
            setTextColor(Color.parseColor("#F1F5F9"))
            setTypeface(typeface, Typeface.BOLD)
        })
        if (!subtitle.isNullOrBlank()) {
            textCol.addView(TextView(ctx).apply {
                text = subtitle
                textSize = 11.5f
                setTextColor(Color.parseColor("#94A3B8"))
                setPadding(0, dp(ctx, 2), 0, 0)
            })
        }
        val sw = createStyledSwitch(ctx, checked, accentColor)
        sw.setOnCheckedChangeListener { _, isChecked -> onToggle(isChecked) }
        row.setOnClickListener { sw.toggle() }
        row.addView(textCol, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply {
            rightMargin = dp(ctx, 10)
        })
        row.addView(sw)
        return Pair(row, sw)
    }

    fun createHairlineDivider(ctx: Context, color: Int = Color.parseColor("#1E293B")): View {
        return View(ctx).apply {
            setBackgroundColor(color)
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                dp(ctx, 1).coerceAtLeast(1)
            )
        }
    }

    fun createDarkInput(ctx: Context, hintText: String, preset: String = ""): EditText {
        return EditText(ctx).apply {
            hint = hintText
            setText(preset)
            isSingleLine = true
            textSize = 14f
            setTextColor(Color.parseColor("#F8FAFC"))
            setHintTextColor(Color.parseColor("#64748B"))
            background = roundedBg(ctx, Color.parseColor("#0A0E14"), Color.parseColor("#334155"), 10)
            setPadding(dp(ctx, 12), dp(ctx, 10), dp(ctx, 12), dp(ctx, 10))
        }
    }

    fun createButton(
        ctx: Context,
        label: String,
        normalHex: String,
        pressedHex: String,
        strokeHex: String? = null,
        textHex: String = "#FFFFFF",
        radiusDp: Int = 10,
        onClick: () -> Unit,
    ): TextView {
        return TextView(ctx).apply {
            text = label
            textSize = 13.5f
            setTextColor(Color.parseColor(textHex))
            setTypeface(typeface, Typeface.BOLD)
            gravity = Gravity.CENTER
            setPadding(dp(ctx, 12), dp(ctx, 10), dp(ctx, 12), dp(ctx, 10))
            background = clickableBg(
                ctx,
                Color.parseColor(normalHex),
                Color.parseColor(pressedHex),
                strokeHex?.let { Color.parseColor(it) } ?: 0,
                radiusDp
            )
            setOnClickListener { onClick() }
        }
    }

    /**
     * Wraps a custom dark rounded card view into a cohesive full-width modal AlertDialog with
     * transparent system chrome and clean keyboard handling.
     */
    fun showDarkCardDialog(
        ctx: Context,
        cardView: View,
        widthRatio: Float = 0.93f,
        cancelable: Boolean = true,
    ): AlertDialog {
        val dlg = AlertDialog.Builder(ctx)
            .setView(cardView)
            .setCancelable(cancelable)
            .create()
        dlg.show()
        dlg.window?.let { win ->
            win.setBackgroundDrawable(ColorDrawable(Color.TRANSPARENT))
            val dm = ctx.resources.displayMetrics
            win.setLayout(
                (dm.widthPixels * widthRatio).toInt(),
                ViewGroup.LayoutParams.WRAP_CONTENT
            )
            win.clearFlags(WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_ALT_FOCUSABLE_IM)
            win.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_STATE_ALWAYS_HIDDEN or WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE)
        }
        return dlg
    }
}
