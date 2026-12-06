package com.qubaobao.picturemanager

import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.StateListDrawable
import android.media.MediaPlayer
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.SeekBar
import android.widget.TextView
import android.widget.VideoView
import java.io.File
import java.lang.ref.WeakReference
import java.util.Locale
import kotlin.math.abs

/**
 * Mature, polished video player view with glassmorphic transport bar:
 * - Center Play/Pause indicator + Bottom SeekBar scrubber + Elapsed/Total time
 * - Mute/Unmute toggle + Playback Speed selector (0.5x / 1.0x / 1.5x / 2.0x)
 * - Auto-hiding controls while playing (tap to toggle) + Loading spinner
 * - Silky downward pull-to-dismiss gesture matching InteractivePhotoView
 * - Process-wide single-active-player registry + monotonic session guard so
 *   off-screen, cached, or detached RecyclerView pages can NEVER leak audio/playback.
 */
class MediaVideoPlayerView(
    ctx: Context,
    bottomControlsOffsetDp: Int = 116,
) : FrameLayout(ctx) {

    companion object {
        private val activePlayers = mutableListOf<WeakReference<MediaVideoPlayerView>>()

        private fun registerActive(player: MediaVideoPlayerView) {
            synchronized(activePlayers) {
                val it = activePlayers.iterator()
                while (it.hasNext()) {
                    val ref = it.next().get()
                    if (ref == null) {
                        it.remove()
                    } else if (ref === player) {
                        return
                    }
                }
                activePlayers.add(WeakReference(player))
            }
        }

        private fun unregisterActive(player: MediaVideoPlayerView) {
            synchronized(activePlayers) {
                val it = activePlayers.iterator()
                while (it.hasNext()) {
                    val ref = it.next().get()
                    if (ref == null || ref === player) {
                        it.remove()
                    }
                }
            }
        }

        fun stopAllGlobal(except: MediaVideoPlayerView? = null) {
            val snapshot = synchronized(activePlayers) {
                val list = mutableListOf<MediaVideoPlayerView>()
                val it = activePlayers.iterator()
                while (it.hasNext()) {
                    val ref = it.next().get()
                    if (ref == null) {
                        it.remove()
                    } else if (ref !== except) {
                        list.add(ref)
                    }
                }
                list
            }
            for (p in snapshot) {
                p.stopAndReset()
            }
        }

        fun pauseAllGlobal(except: MediaVideoPlayerView? = null) {
            val snapshot = synchronized(activePlayers) {
                val list = mutableListOf<MediaVideoPlayerView>()
                val it = activePlayers.iterator()
                while (it.hasNext()) {
                    val ref = it.next().get()
                    if (ref == null) {
                        it.remove()
                    } else if (ref !== except) {
                        list.add(ref)
                    }
                }
                list
            }
            for (p in snapshot) {
                p.pausePlayback()
            }
        }
    }

    var onSwipeDownDismiss: (() -> Unit)? = null
    var onDismissDragProgress: ((Float) -> Unit)? = null

    private val mainHandler = Handler(Looper.getMainLooper())
    private val videoView: VideoView
    private val loadingBox: LinearLayout
    private val loadingText: TextView
    private val centerPlayBtn: TextView
    private val controlBar: LinearLayout
    private val playPauseBtn: TextView
    private val curTimeTv: TextView
    private val totalTimeTv: TextView
    private val seekBar: SeekBar
    private val muteBtn: TextView
    private val speedBtn: TextView

    private var mediaPlayer: MediaPlayer? = null
    private var isPrepared = false
    private var isSeeking = false
    private var isMuted = false
    private var speedIndex = 1 // 0=0.5x, 1=1.0x, 2=1.5x, 3=2.0x
    private val speedSteps = floatArrayOf(0.5f, 1.0f, 1.5f, 2.0f)
    private var controlsVisible = true
    private var durationMs = 0
    private var playSessionId = 0
    private var allowAutoPlay = false
    private var currentFile: File? = null
    private var currentStreamUrl: String? = null

    // Pull-down-to-dismiss state on video surface
    private val touchSlop = ViewConfiguration.get(ctx).scaledTouchSlop
    private val dismissThresholdPx = 135f * ctx.resources.displayMetrics.density
    private var downX = 0f
    private var downY = 0f
    private var isDismissDragging = false
    private var movedBeyondSlop = false

    init {
        tag = "qbb_video_player"
        setBackgroundColor(Color.BLACK)

        videoView = VideoView(ctx)
        addView(videoView, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT, Gravity.CENTER))

        // Gesture capture layer over video surface (tap to show/hide controls, swipe down to dismiss)
        val touchSurface = View(ctx).apply {
            setOnTouchListener { _, event -> handleSurfaceTouch(event) }
        }
        addView(touchSurface, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))

        // Loading indicator
        loadingBox = LinearLayout(ctx).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            background = roundedBg(Color.parseColor("#CC0F172A"), Color.parseColor("#334155"), 14)
            setPadding(dp(20), dp(14), dp(20), dp(14))
            visibility = View.GONE
        }
        loadingBox.addView(ProgressBar(ctx).apply {
            indeterminateTintList = ColorStateList.valueOf(Color.parseColor("#38BDF8"))
        }, LinearLayout.LayoutParams(dp(34), dp(34)))
        loadingText = TextView(ctx).apply {
            text = "正在缓冲原画视频..."
            textSize = 12.5f
            setTextColor(Color.parseColor("#E2E8F0"))
            setPadding(0, dp(8), 0, 0)
        }
        loadingBox.addView(loadingText)
        addView(loadingBox, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT, Gravity.CENTER))

        // Center frosted Play/Pause circle button
        centerPlayBtn = TextView(ctx).apply {
            text = "▶"
            textSize = 26f
            setTextColor(Color.WHITE)
            gravity = Gravity.CENTER
            background = clickableBg(Color.parseColor("#B30F172A"), Color.parseColor("#CC1E293B"), Color.parseColor("#94A3B8"), 34)
            visibility = View.GONE
            setOnClickListener { togglePlayPause() }
        }
        addView(centerPlayBtn, LayoutParams(dp(64), dp(64), Gravity.CENTER))

        // Bottom Frosted Control Bar (positioned cleanly above host action bar!)
        controlBar = LinearLayout(ctx).apply {
            orientation = LinearLayout.VERTICAL
            background = roundedBg(Color.parseColor("#D90B1220"), Color.parseColor("#334155"), 14)
            setPadding(dp(12), dp(8), dp(12), dp(8))
            visibility = View.GONE
        }

        // Row 1: Current time + SeekBar + Total time
        val seekRow = LinearLayout(ctx).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        curTimeTv = TextView(ctx).apply {
            text = "00:00"
            textSize = 11.5f
            setTextColor(Color.parseColor("#E2E8F0"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            minWidth = dp(40)
            gravity = Gravity.CENTER
        }
        seekBar = SeekBar(ctx).apply {
            progressTintList = ColorStateList.valueOf(Color.parseColor("#38BDF8"))
            thumbTintList = ColorStateList.valueOf(Color.WHITE)
            progressBackgroundTintList = ColorStateList.valueOf(Color.parseColor("#475569"))
            setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
                override fun onProgressChanged(sb: SeekBar?, progress: Int, fromUser: Boolean) {
                    if (fromUser) {
                        curTimeTv.text = formatTime(progress)
                    }
                }

                override fun onStartTrackingTouch(sb: SeekBar?) {
                    isSeeking = true
                    mainHandler.removeCallbacks(autoHideControls)
                }

                override fun onStopTrackingTouch(sb: SeekBar?) {
                    isSeeking = false
                    val pos = sb?.progress ?: 0
                    try {
                        videoView.seekTo(pos)
                    } catch (_: Exception) {
                    }
                    scheduleAutoHide()
                }
            })
        }
        totalTimeTv = TextView(ctx).apply {
            text = "00:00"
            textSize = 11.5f
            setTextColor(Color.parseColor("#94A3B8"))
            minWidth = dp(40)
            gravity = Gravity.CENTER
        }
        seekRow.addView(curTimeTv)
        seekRow.addView(seekBar, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        seekRow.addView(totalTimeTv)
        controlBar.addView(seekRow)

        // Row 2: Play/Pause + Spacer + Speed pill + Mute button
        val btnRow = LinearLayout(ctx).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(2), dp(4), dp(2), 0)
        }
        playPauseBtn = TextView(ctx).apply {
            text = "⏸ 暂停"
            textSize = 12.5f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(10), dp(5), dp(10), dp(5))
            background = clickableBg(Color.parseColor("#1E293B"), Color.parseColor("#334155"), Color.parseColor("#475569"), 10)
            setOnClickListener { togglePlayPause() }
        }
        speedBtn = TextView(ctx).apply {
            text = "1.0x"
            textSize = 12f
            setTextColor(Color.parseColor("#7DD3FC"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(10), dp(5), dp(10), dp(5))
            background = clickableBg(Color.parseColor("#1E293B"), Color.parseColor("#334155"), Color.parseColor("#334155"), 10)
            setOnClickListener { cycleSpeed() }
        }
        muteBtn = TextView(ctx).apply {
            text = "🔊 有声"
            textSize = 12f
            setTextColor(Color.parseColor("#E2E8F0"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(10), dp(5), dp(10), dp(5))
            background = clickableBg(Color.parseColor("#1E293B"), Color.parseColor("#334155"), Color.parseColor("#334155"), 10)
            setOnClickListener { toggleMute() }
        }
        btnRow.addView(playPauseBtn)
        btnRow.addView(View(ctx), LinearLayout.LayoutParams(0, 1, 1f))
        btnRow.addView(speedBtn, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { rightMargin = dp(8) })
        btnRow.addView(muteBtn)
        controlBar.addView(btnRow)

        addView(controlBar, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT, Gravity.BOTTOM).apply {
            setMargins(dp(12), 0, dp(12), dp(bottomControlsOffsetDp))
        })
    }

    private val progressUpdater = object : Runnable {
        override fun run() {
            if (isPrepared && !isSeeking) {
                try {
                    val cur = videoView.currentPosition.coerceAtLeast(0)
                    val dur = durationMs.coerceAtLeast(videoView.duration.coerceAtLeast(0))
                    if (dur > 0) {
                        durationMs = dur
                        seekBar.max = dur
                        seekBar.progress = cur.coerceAtMost(dur)
                        curTimeTv.text = formatTime(cur)
                        totalTimeTv.text = formatTime(dur)
                    }
                    syncPlayIcons()
                } catch (_: Exception) {
                }
            }
            if (visibility == View.VISIBLE && isPrepared) {
                mainHandler.postDelayed(this, 250L)
            }
        }
    }

    private val autoHideControls = Runnable {
        if (isPrepared && isPlayingSafe() && !isSeeking) {
            setControlsVisible(false)
        }
    }

    private fun dp(v: Int): Int = (v * resources.displayMetrics.density).toInt()

    private fun roundedBg(fillColor: Int, strokeColor: Int = 0, radiusDp: Int = 12): GradientDrawable {
        return GradientDrawable().apply {
            setColor(fillColor)
            cornerRadius = dp(radiusDp).toFloat()
            if (strokeColor != 0) setStroke(dp(1), strokeColor)
        }
    }

    private fun clickableBg(normalColor: Int, pressedColor: Int, strokeColor: Int = 0, radiusDp: Int = 12): StateListDrawable {
        return StateListDrawable().apply {
            addState(intArrayOf(android.R.attr.state_pressed), roundedBg(pressedColor, strokeColor, radiusDp))
            addState(intArrayOf(), roundedBg(normalColor, strokeColor, radiusDp))
        }
    }

    private fun formatTime(ms: Int): String {
        val totalSec = (ms / 1000).coerceAtLeast(0)
        val m = totalSec / 60
        val s = totalSec % 60
        return String.format(Locale.US, "%02d:%02d", m, s)
    }

    fun showLoading(msg: String = "正在缓冲原画视频...") {
        stopAndReset()
        loadingText.text = msg
        loadingBox.visibility = View.VISIBLE
        controlBar.visibility = View.GONE
        centerPlayBtn.visibility = View.GONE
    }

    fun hasLoadedFile(file: File): Boolean =
        currentFile?.absolutePath == file.absolutePath && (isPrepared || allowAutoPlay)

    fun hasLoadedStream(url: String): Boolean =
        currentStreamUrl == url && (isPrepared || allowAutoPlay)

    fun playRemoteStream(streamUrl: String, headers: Map<String, String>) {
        if (!isAttachedToWindow || visibility != View.VISIBLE) {
            stopAndReset()
            return
        }
        stopAllGlobal(except = this)
        stopAndReset()
        val session = ++playSessionId
        allowAutoPlay = true
        currentStreamUrl = streamUrl
        registerActive(this)

        loadingBox.visibility = View.VISIBLE
        loadingText.text = "正在云端缓冲原画视频..."
        videoView.setOnPreparedListener { mp ->
            if (session != playSessionId || !allowAutoPlay || !isAttachedToWindow || visibility != View.VISIBLE) {
                try { if (mp.isPlaying) mp.stop() } catch (_: Exception) {}
                try { videoView.stopPlayback(); videoView.setVideoURI(null) } catch (_: Exception) {}
                return@setOnPreparedListener
            }
            mediaPlayer = mp
            isPrepared = true
            mp.isLooping = true
            durationMs = mp.duration.coerceAtLeast(0)
            seekBar.max = durationMs.coerceAtLeast(1)
            totalTimeTv.text = formatTime(durationMs)
            curTimeTv.text = "00:00"
            applyAudioAndSpeed()
            loadingBox.visibility = View.GONE
            videoView.start()
            setControlsVisible(true)
            syncPlayIcons()
            mainHandler.removeCallbacks(progressUpdater)
            mainHandler.post(progressUpdater)
            scheduleAutoHide()
        }
        videoView.setOnErrorListener { _, _, _ ->
            if (session != playSessionId) return@setOnErrorListener true
            loadingBox.visibility = View.VISIBLE
            loadingText.text = "云端视频流加载失败，请检查网络或点发微信"
            true
        }
        videoView.setVideoURI(Uri.parse(streamUrl), headers)
    }

    fun playLocalFile(file: File) {
        if (!isAttachedToWindow || visibility != View.VISIBLE) {
            stopAndReset()
            return
        }
        stopAllGlobal(except = this)
        stopAndReset()
        val session = ++playSessionId
        allowAutoPlay = true
        currentFile = file
        registerActive(this)

        loadingBox.visibility = View.VISIBLE
        loadingText.text = "准备播放..."
        videoView.setOnPreparedListener { mp ->
            if (session != playSessionId || !allowAutoPlay || !isAttachedToWindow || visibility != View.VISIBLE) {
                try {
                    if (mp.isPlaying) mp.stop()
                } catch (_: Exception) {
                }
                try {
                    videoView.stopPlayback()
                    videoView.setVideoURI(null)
                } catch (_: Exception) {
                }
                return@setOnPreparedListener
            }
            mediaPlayer = mp
            isPrepared = true
            mp.isLooping = true
            durationMs = mp.duration.coerceAtLeast(0)
            seekBar.max = durationMs.coerceAtLeast(1)
            totalTimeTv.text = formatTime(durationMs)
            curTimeTv.text = "00:00"
            applyAudioAndSpeed()
            loadingBox.visibility = View.GONE
            videoView.start()
            setControlsVisible(true)
            syncPlayIcons()
            mainHandler.removeCallbacks(progressUpdater)
            mainHandler.post(progressUpdater)
            scheduleAutoHide()
        }
        videoView.setOnErrorListener { _, _, _ ->
            if (session != playSessionId) return@setOnErrorListener true
            loadingBox.visibility = View.VISIBLE
            loadingText.text = "视频解码失败，请尝试发微信或外部打开"
            true
        }
        videoView.setVideoURI(Uri.fromFile(file))
    }

    fun resumePlayback() {
        if (!isAttachedToWindow || visibility != View.VISIBLE) return
        stopAllGlobal(except = this)
        allowAutoPlay = true
        registerActive(this)
        if (isPrepared) {
            try {
                if (!videoView.isPlaying) {
                    videoView.start()
                }
                syncPlayIcons()
                mainHandler.removeCallbacks(progressUpdater)
                mainHandler.post(progressUpdater)
                scheduleAutoHide()
            } catch (_: Exception) {
            }
        }
    }

    fun pausePlayback() {
        allowAutoPlay = false
        mainHandler.removeCallbacks(progressUpdater)
        mainHandler.removeCallbacks(autoHideControls)
        try {
            if (isPrepared && videoView.isPlaying) {
                videoView.pause()
            }
        } catch (_: Exception) {
        }
        syncPlayIcons()
    }

    override fun onVisibilityChanged(changedView: View, visibility: Int) {
        super.onVisibilityChanged(changedView, visibility)
        if (visibility != View.VISIBLE) {
            pausePlayback()
        }
    }

    override fun onWindowVisibilityChanged(visibility: Int) {
        super.onWindowVisibilityChanged(visibility)
        if (visibility != View.VISIBLE) {
            pausePlayback()
        }
    }

    override fun onDetachedFromWindow() {
        stopAndReset()
        super.onDetachedFromWindow()
    }

    fun stopAndReset() {
        playSessionId++
        allowAutoPlay = false
        currentFile = null
        currentStreamUrl = null
        unregisterActive(this)
        mainHandler.removeCallbacks(progressUpdater)
        mainHandler.removeCallbacks(autoHideControls)
        isPrepared = false
        isSeeking = false
        durationMs = 0
        animate().cancel()
        translationY = 0f
        scaleX = 1f
        scaleY = 1f
        alpha = 1f
        try {
            videoView.setOnPreparedListener(null)
            videoView.setOnErrorListener(null)
            videoView.setOnCompletionListener(null)
        } catch (_: Exception) {
        }
        try {
            videoView.stopPlayback()
        } catch (_: Exception) {
        }
        try {
            videoView.setVideoURI(null)
        } catch (_: Exception) {
        }
        mediaPlayer = null
        loadingBox.visibility = View.GONE
        controlBar.visibility = View.GONE
        centerPlayBtn.visibility = View.GONE
    }

    private fun isPlayingSafe(): Boolean = try {
        isPrepared && videoView.isPlaying
    } catch (_: Exception) {
        false
    }

    private fun togglePlayPause() {
        if (!isPrepared) return
        try {
            if (videoView.isPlaying) {
                allowAutoPlay = false
                videoView.pause()
                setControlsVisible(true)
                mainHandler.removeCallbacks(progressUpdater)
                mainHandler.removeCallbacks(autoHideControls)
            } else {
                stopAllGlobal(except = this)
                allowAutoPlay = true
                registerActive(this)
                videoView.start()
                mainHandler.removeCallbacks(progressUpdater)
                mainHandler.post(progressUpdater)
                scheduleAutoHide()
            }
            syncPlayIcons()
        } catch (_: Exception) {
        }
    }

    private fun syncPlayIcons() {
        val playing = isPlayingSafe()
        playPauseBtn.text = if (playing) "⏸ 暂停" else "▶ 播放"
        centerPlayBtn.text = if (playing) "⏸" else "▶"
        if (!playing && isPrepared) {
            centerPlayBtn.visibility = View.VISIBLE
        }
    }

    private fun toggleMute() {
        isMuted = !isMuted
        applyAudioAndSpeed()
        muteBtn.text = if (isMuted) "🔇 静音" else "🔊 有声"
        scheduleAutoHide()
    }

    private fun cycleSpeed() {
        speedIndex = (speedIndex + 1) % speedSteps.size
        applyAudioAndSpeed()
        val spd = speedSteps[speedIndex]
        speedBtn.text = String.format(Locale.US, "%.1fx", spd)
        scheduleAutoHide()
    }

    private fun applyAudioAndSpeed() {
        val mp = mediaPlayer ?: return
        try {
            val vol = if (isMuted) 0f else 1f
            mp.setVolume(vol, vol)
        } catch (_: Exception) {
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            try {
                val spd = speedSteps[speedIndex]
                val wasPlaying = mp.isPlaying
                mp.playbackParams = mp.playbackParams.setSpeed(spd)
                if (!wasPlaying && mp.isPlaying) mp.pause()
            } catch (_: Exception) {
            }
        }
    }

    private fun setControlsVisible(show: Boolean) {
        controlsVisible = show
        controlBar.visibility = if (show && isPrepared) View.VISIBLE else View.GONE
        centerPlayBtn.visibility = if ((show || !isPlayingSafe()) && isPrepared) View.VISIBLE else View.GONE
    }

    private fun scheduleAutoHide() {
        mainHandler.removeCallbacks(autoHideControls)
        if (isPrepared && isPlayingSafe()) {
            mainHandler.postDelayed(autoHideControls, 3500L)
        }
    }

    private fun handleSurfaceTouch(event: MotionEvent): Boolean {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                downX = event.rawX
                downY = event.rawY
                isDismissDragging = false
                movedBeyondSlop = false
            }
            MotionEvent.ACTION_MOVE -> {
                val dx = event.rawX - downX
                val dy = event.rawY - downY
                if (abs(dx) > touchSlop || abs(dy) > touchSlop) movedBeyondSlop = true
                if (!isDismissDragging && onSwipeDownDismiss != null && dy > touchSlop * 1.2f && dy > abs(dx) * 1.3f) {
                    isDismissDragging = true
                    parent?.requestDisallowInterceptTouchEvent(true)
                }
                if (isDismissDragging) {
                    val dragY = dy.coerceAtLeast(0f)
                    val progress = (dragY / (dismissThresholdPx * 2.2f)).coerceIn(0f, 1f)
                    translationY = dragY
                    val s = 1f - progress * 0.24f
                    scaleX = s
                    scaleY = s
                    onDismissDragProgress?.invoke(progress)
                }
            }
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                if (isDismissDragging) {
                    isDismissDragging = false
                    parent?.requestDisallowInterceptTouchEvent(false)
                    if (event.actionMasked == MotionEvent.ACTION_UP && translationY >= dismissThresholdPx) {
                        stopAndReset()
                        onSwipeDownDismiss?.invoke()
                    } else {
                        animate().translationY(0f).scaleX(1f).scaleY(1f).setDuration(180).start()
                        onDismissDragProgress?.invoke(0f)
                    }
                } else if (event.actionMasked == MotionEvent.ACTION_UP && !movedBeyondSlop) {
                    if (isPrepared) {
                        setControlsVisible(!controlsVisible)
                        if (controlsVisible) scheduleAutoHide()
                    }
                }
            }
        }
        return true
    }
}
