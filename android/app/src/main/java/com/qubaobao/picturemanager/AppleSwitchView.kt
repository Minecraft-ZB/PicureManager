package com.qubaobao.picturemanager

import android.animation.ArgbEvaluator
import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.View
import android.view.accessibility.AccessibilityNodeInfo
import android.view.animation.PathInterpolator

/**
 * Authentic iOS 18-inspired switch built on pure Canvas:
 * - Exact 51dp x 31dp Cupertino capsule geometry
 * - Smooth spring-eased track color + thumb slide interpolation
 * - Authentic press-and-hold horizontal thumb stretch (+4dp)
 * - Soft ambient drop shadow beneath the pure-white circular thumb
 * - Built-in Taptic-style haptic tick & full Accessibility/UIAutomator checked state
 */
class AppleSwitchView(
    ctx: Context,
    initialChecked: Boolean = false,
    private val onColor: Int = Color.parseColor("#30D158"),
    private val offColor: Int = Color.parseColor("#39393D"),
) : View(ctx) {

    var onCheckedChanged: ((Boolean) -> Unit)? = null

    private var _checked: Boolean = initialChecked
    var isChecked: Boolean
        get() = _checked
        set(value) = setChecked(value, animate = true, notifyListener = false)

    private var progress: Float = if (initialChecked) 1f else 0f
    private var pressFraction: Float = 0f
    private var slideAnimator: ValueAnimator? = null
    private var pressAnimator: ValueAnimator? = null

    private val density = ctx.resources.displayMetrics.density
    private val widthPx = (51f * density).toInt()
    private val heightPx = (31f * density).toInt()
    private val trackRect = RectF()
    private val thumbRect = RectF()
    private val argbEval = ArgbEvaluator()
    private val easeCurve = PathInterpolator(0.22f, 1f, 0.36f, 1f)

    private val trackPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.FILL
    }
    private val borderPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = 0.75f * density
        color = Color.parseColor("#26FFFFFF")
    }
    private val thumbShadowPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.FILL
        color = Color.parseColor("#36000000")
    }
    private val thumbPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.FILL
        color = Color.WHITE
    }

    init {
        isClickable = true
        isFocusable = true
        setOnClickListener {
            toggle(notifyListener = true)
        }
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        setMeasuredDimension(widthPx, heightPx)
    }

    fun toggle(notifyListener: Boolean = true) {
        setChecked(!_checked, animate = true, notifyListener = notifyListener)
    }

    fun setChecked(checked: Boolean, animate: Boolean = true, notifyListener: Boolean = false) {
        val changed = _checked != checked
        _checked = checked
        if (changed && notifyListener) {
            try {
                performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
            } catch (_: Exception) {
            }
        }
        val target = if (checked) 1f else 0f
        slideAnimator?.cancel()
        if (animate && isAttachedToWindow) {
            slideAnimator = ValueAnimator.ofFloat(progress, target).apply {
                duration = 210L
                interpolator = easeCurve
                addUpdateListener {
                    progress = it.animatedValue as Float
                    invalidate()
                }
                start()
            }
        } else {
            progress = target
            invalidate()
        }
        if (changed && notifyListener) {
            onCheckedChanged?.invoke(checked)
        }
    }

    private fun animatePress(pressed: Boolean) {
        val target = if (pressed) 1f else 0f
        pressAnimator?.cancel()
        pressAnimator = ValueAnimator.ofFloat(pressFraction, target).apply {
            duration = if (pressed) 110L else 160L
            interpolator = easeCurve
            addUpdateListener {
                pressFraction = it.animatedValue as Float
                invalidate()
            }
            start()
        }
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> animatePress(true)
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> animatePress(false)
        }
        return super.onTouchEvent(event)
    }

    override fun onDraw(canvas: Canvas) {
        val w = width.toFloat()
        val h = height.toFloat()
        val r = h / 2f

        trackRect.set(0f, 0f, w, h)
        trackPaint.color = argbEval.evaluate(progress, offColor, onColor) as Int
        canvas.drawRoundRect(trackRect, r, r, trackPaint)
        if (progress < 0.98f) {
            borderPaint.alpha = ((1f - progress) * 34f).toInt().coerceIn(0, 34)
            canvas.drawRoundRect(trackRect, r, r, borderPaint)
        }

        val pad = 2f * density
        val thumbD = h - pad * 2f
        val stretch = 4.2f * density * pressFraction
        val thumbW = thumbD + stretch
        val travel = (w - pad * 2f - thumbW).coerceAtLeast(0f)
        val left = pad + travel * progress
        val thumbR = thumbD / 2f

        // Soft downward ambient shadow
        thumbRect.set(left, pad + 1.2f * density, left + thumbW, pad + thumbD + 1.2f * density)
        canvas.drawRoundRect(thumbRect, thumbR, thumbR, thumbShadowPaint)

        // Crisp pure-white thumb
        thumbRect.set(left, pad, left + thumbW, pad + thumbD)
        canvas.drawRoundRect(thumbRect, thumbR, thumbR, thumbPaint)
    }

    override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) {
        super.onInitializeAccessibilityNodeInfo(info)
        info.className = "android.widget.Switch"
        info.isCheckable = true
        info.isChecked = _checked
    }

    override fun onDetachedFromWindow() {
        slideAnimator?.cancel()
        pressAnimator?.cancel()
        super.onDetachedFromWindow()
    }
}
