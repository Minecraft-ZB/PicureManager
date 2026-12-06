package com.qubaobao.picturemanager

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Matrix
import android.view.GestureDetector
import android.view.MotionEvent
import android.view.ScaleGestureDetector
import android.view.VelocityTracker
import android.view.ViewConfiguration
import android.widget.ImageView
import kotlin.math.abs

/**
 * Apple Photos-grade interactive photo view shared by WeChat Floating Preview and In-App Gallery Viewer:
 * - Animated double-tap zoom (1.0x <-> 2.4x) smoothly centered on tap focal point
 * - Smooth pinch-to-zoom (1.0x .. 4.5x) with subtle rubber-band elasticity (0.86x .. 5.1x) & spring settle
 * - Bounded pan when zoomed; cleanly yields horizontal swipes to parent pager at 1.0x
 * - Silky pull-down-to-dismiss with Taptic threshold tick, progressive scale & backdrop fade
 */
class InteractivePhotoView(ctx: Context) : ImageView(ctx) {

    var onSwipeDownDismiss: (() -> Unit)? = null
    var onDismissDragProgress: ((Float) -> Unit)? = null
    var onSingleTap: (() -> Unit)? = null

    private val imgMatrix = Matrix()
    private val matrixValues = FloatArray(9)
    private var curScale = 1f
    private var baseScale = 1f
    private var lastX = 0f
    private var lastY = 0f
    private var downX = 0f
    private var downY = 0f
    private var isPanning = false
    private var isDismissDragging = false
    private var crossedDismissThreshold = false
    private var dismissing = false
    private var velocityTracker: VelocityTracker? = null
    private var zoomAnimator: ValueAnimator? = null

    private val touchSlop = ViewConfiguration.get(ctx).scaledTouchSlop
    private val dismissThresholdPx = 130f * ctx.resources.displayMetrics.density
    private val scaleDetector: ScaleGestureDetector
    private val gestureDetector: GestureDetector

    init {
        scaleType = ScaleType.FIT_CENTER
        scaleDetector = ScaleGestureDetector(ctx, object : ScaleGestureDetector.SimpleOnScaleGestureListener() {
            override fun onScaleBegin(detector: ScaleGestureDetector): Boolean {
                zoomAnimator?.cancel()
                if (isDismissDragging) cancelDismissDrag()
                if (scaleType != ScaleType.MATRIX) initBaseMatrix()
                return true
            }

            override fun onScale(d: ScaleGestureDetector): Boolean {
                val prev = curScale
                // Allow soft rubber-band overshoot (0.86x..5.1x) that springs back cleanly on release
                val rawNext = curScale * d.scaleFactor
                curScale = when {
                    rawNext < 1f -> (1f - (1f - rawNext) * 0.35f).coerceAtLeast(0.86f)
                    rawNext > 4.5f -> (4.5f + (rawNext - 4.5f) * 0.30f).coerceAtMost(5.1f)
                    else -> rawNext
                }
                if (scaleType != ScaleType.MATRIX) initBaseMatrix()
                val factor = curScale / prev
                imgMatrix.postScale(factor, factor, d.focusX, d.focusY)
                clampTranslation()
                imageMatrix = imgMatrix
                return true
            }

            override fun onScaleEnd(detector: ScaleGestureDetector) {
                when {
                    curScale <= 1.03f -> animateScaleTo(1f, detector.focusX, detector.focusY)
                    curScale > 4.5f -> animateScaleTo(4.5f, detector.focusX, detector.focusY)
                }
            }
        })

        gestureDetector = GestureDetector(ctx, object : GestureDetector.SimpleOnGestureListener() {
            override fun onDoubleTap(e: MotionEvent): Boolean {
                if (isDismissDragging) cancelDismissDrag()
                UiKit.hapticTick(this@InteractivePhotoView)
                if (curScale > 1.15f) {
                    animateScaleTo(1f, e.x, e.y)
                } else {
                    if (scaleType != ScaleType.MATRIX) initBaseMatrix()
                    animateScaleTo(2.4f, e.x, e.y)
                }
                return true
            }

            override fun onSingleTapConfirmed(e: MotionEvent): Boolean {
                onSingleTap?.invoke()
                return true
            }
        })
    }

    private fun animateScaleTo(targetScale: Float, focusX: Float, focusY: Float) {
        zoomAnimator?.cancel()
        if (drawable == null || width <= 0 || height <= 0) {
            if (targetScale <= 1.01f) resetZoom()
            return
        }
        if (scaleType != ScaleType.MATRIX) initBaseMatrix()
        val startScale = curScale
        var lastVal = startScale
        zoomAnimator = ValueAnimator.ofFloat(startScale, targetScale).apply {
            duration = 250L
            interpolator = UiKit.APPLE_EASE_OUT
            addUpdateListener { anim ->
                val v = anim.animatedValue as Float
                val factor = if (lastVal > 0f) v / lastVal else 1f
                lastVal = v
                curScale = v
                imgMatrix.postScale(factor, factor, focusX, focusY)
                clampTranslation()
                imageMatrix = imgMatrix
                if (anim.animatedFraction >= 1f && targetScale <= 1.01f) {
                    curScale = 1f
                    imgMatrix.reset()
                    scaleType = ScaleType.FIT_CENTER
                    parent?.requestDisallowInterceptTouchEvent(false)
                }
            }
            start()
        }
    }

    private fun initBaseMatrix() {
        val d = drawable ?: return
        val vw = width.toFloat()
        val vh = height.toFloat()
        val dw = d.intrinsicWidth.toFloat()
        val dh = d.intrinsicHeight.toFloat()
        if (vw <= 0f || vh <= 0f || dw <= 0f || dh <= 0f) return
        baseScale = minOf(vw / dw, vh / dh)
        val dx = (vw - dw * baseScale) / 2f
        val dy = (vh - dh * baseScale) / 2f
        imgMatrix.reset()
        imgMatrix.postScale(baseScale, baseScale)
        imgMatrix.postTranslate(dx, dy)
        scaleType = ScaleType.MATRIX
        imageMatrix = imgMatrix
    }

    private fun clampTranslation() {
        val d = drawable ?: return
        val vw = width.toFloat()
        val vh = height.toFloat()
        val dw = d.intrinsicWidth.toFloat()
        val dh = d.intrinsicHeight.toFloat()
        if (vw <= 0f || vh <= 0f || dw <= 0f || dh <= 0f) return

        imgMatrix.getValues(matrixValues)
        val scaleX = matrixValues[Matrix.MSCALE_X]
        val transX = matrixValues[Matrix.MTRANS_X]
        val transY = matrixValues[Matrix.MTRANS_Y]
        val scaledW = dw * scaleX
        val scaledH = dh * scaleX

        var fixX = 0f
        if (scaledW <= vw) {
            fixX = (vw - scaledW) / 2f - transX
        } else {
            if (transX > 0f) fixX = -transX
            else if (transX + scaledW < vw) fixX = vw - (transX + scaledW)
        }

        var fixY = 0f
        if (scaledH <= vh) {
            fixY = (vh - scaledH) / 2f - transY
        } else {
            if (transY > 0f) fixY = -transY
            else if (transY + scaledH < vh) fixY = vh - (transY + scaledH)
        }

        if (fixX != 0f || fixY != 0f) {
            imgMatrix.postTranslate(fixX, fixY)
        }
    }

    fun resetZoom() {
        zoomAnimator?.cancel()
        curScale = 1f
        isPanning = false
        isDismissDragging = false
        crossedDismissThreshold = false
        dismissing = false
        animate().cancel()
        translationY = 0f
        translationX = 0f
        scaleX = 1f
        scaleY = 1f
        alpha = 1f
        imgMatrix.reset()
        scaleType = ScaleType.FIT_CENTER
        parent?.requestDisallowInterceptTouchEvent(false)
        onDismissDragProgress?.invoke(0f)
    }

    private fun cancelDismissDrag() {
        isDismissDragging = false
        crossedDismissThreshold = false
        animate()
            .translationY(0f)
            .translationX(0f)
            .scaleX(1f)
            .scaleY(1f)
            .setDuration(240L)
            .setInterpolator(UiKit.APPLE_EASE_OUT)
            .start()
        onDismissDragProgress?.invoke(0f)
        parent?.requestDisallowInterceptTouchEvent(false)
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        if (dismissing) return true
        gestureDetector.onTouchEvent(event)
        scaleDetector.onTouchEvent(event)

        if (event.actionMasked == MotionEvent.ACTION_DOWN) {
            velocityTracker?.recycle()
            velocityTracker = VelocityTracker.obtain()
        }
        velocityTracker?.addMovement(event)

        val isMultiPointer = event.pointerCount >= 2 || scaleDetector.isInProgress
        if (isMultiPointer) {
            if (isDismissDragging) cancelDismissDrag()
            parent?.requestDisallowInterceptTouchEvent(true)
            return true
        }

        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                downX = event.rawX
                downY = event.rawY
                lastX = event.x
                lastY = event.y
                isPanning = curScale > 1.02f
                isDismissDragging = false
                crossedDismissThreshold = false
                parent?.requestDisallowInterceptTouchEvent(curScale > 1.02f)
            }

            MotionEvent.ACTION_MOVE -> {
                if (curScale > 1.02f) {
                    parent?.requestDisallowInterceptTouchEvent(true)
                    val dx = event.x - lastX
                    val dy = event.y - lastY
                    if (isPanning && (abs(dx) > 0.5f || abs(dy) > 0.5f)) {
                        imgMatrix.postTranslate(dx, dy)
                        clampTranslation()
                        imageMatrix = imgMatrix
                    }
                    lastX = event.x
                    lastY = event.y
                    isPanning = true
                } else if (onSwipeDownDismiss != null) {
                    val totalDx = event.rawX - downX
                    val totalDy = event.rawY - downY
                    if (!isDismissDragging && totalDy > touchSlop * 1.1f && totalDy > abs(totalDx) * 1.2f) {
                        isDismissDragging = true
                        parent?.requestDisallowInterceptTouchEvent(true)
                    }
                    if (isDismissDragging) {
                        val dragY = totalDy.coerceAtLeast(0f)
                        val nowCrossed = dragY >= dismissThresholdPx
                        if (nowCrossed && !crossedDismissThreshold) {
                            crossedDismissThreshold = true
                            UiKit.hapticTick(this)
                        } else if (!nowCrossed && crossedDismissThreshold) {
                            crossedDismissThreshold = false
                        }
                        val progress = (dragY / (dismissThresholdPx * 2.15f)).coerceIn(0f, 1f)
                        translationY = dragY
                        translationX = totalDx * 0.32f
                        val s = 1f - progress * 0.28f
                        scaleX = s
                        scaleY = s
                        onDismissDragProgress?.invoke(progress)
                    }
                }
            }

            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                velocityTracker?.computeCurrentVelocity(1000)
                val vy = velocityTracker?.yVelocity ?: 0f
                velocityTracker?.recycle()
                velocityTracker = null
                isPanning = false

                if (isDismissDragging) {
                    isDismissDragging = false
                    val shouldDismiss = event.actionMasked == MotionEvent.ACTION_UP &&
                        (translationY >= dismissThresholdPx || (translationY > touchSlop * 2 && vy > 1050f))
                    if (shouldDismiss) {
                        dismissing = true
                        val targetY = (height.takeIf { it > 0 } ?: 1200).toFloat()
                        animate()
                            .translationY(targetY * 0.45f)
                            .scaleX(0.62f)
                            .scaleY(0.62f)
                            .alpha(0f)
                            .setDuration(190L)
                            .setInterpolator(UiKit.APPLE_EASE_OUT)
                            .withEndAction {
                                dismissing = false
                                onSwipeDownDismiss?.invoke()
                            }
                            .start()
                        onDismissDragProgress?.invoke(1f)
                    } else {
                        cancelDismissDrag()
                    }
                } else if (curScale <= 1.02f) {
                    parent?.requestDisallowInterceptTouchEvent(false)
                }
            }
        }
        return true
    }

    override fun onDetachedFromWindow() {
        zoomAnimator?.cancel()
        super.onDetachedFromWindow()
    }
}
