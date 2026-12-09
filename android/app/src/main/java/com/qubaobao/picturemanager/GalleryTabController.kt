package com.qubaobao.picturemanager

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.ImageDecoder
import android.graphics.Outline
import android.graphics.drawable.AnimatedImageDrawable
import android.graphics.drawable.Drawable
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.StateListDrawable
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.text.TextUtils
import android.view.Gravity
import android.view.MotionEvent
import android.view.ScaleGestureDetector
import android.view.View
import android.view.ViewGroup
import android.view.ViewOutlineProvider
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import androidx.appcompat.app.AlertDialog
import androidx.appcompat.app.AppCompatActivity
import androidx.recyclerview.widget.GridLayoutManager
import androidx.recyclerview.widget.LinearLayoutManager
import androidx.recyclerview.widget.PagerSnapHelper
import androidx.recyclerview.widget.RecyclerView
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

class GalleryTabController(
    private val activity: AppCompatActivity,
    private val onOpenTrash: () -> Unit,
    private val onDataMutated: () -> Unit,
    private val onImmersiveChanged: (Boolean) -> Unit,
) {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val ioPool = Executors.newSingleThreadExecutor()
    private val thumbPool = Executors.newFixedThreadPool(4)

    val rootView: FrameLayout = FrameLayout(activity).apply {
        setBackgroundColor(UiKit.Colors.BG_CANVAS)
    }

    // Layer 1: Album Cover Grid
    private lateinit var albumsLayer: LinearLayout
    private lateinit var albumsSubTitle: TextView
    private lateinit var trashPillBtn: TextView
    private lateinit var globalSearchInput: EditText
    private lateinit var albumsRecycler: RecyclerView
    private lateinit var albumsEmptyText: TextView
    private lateinit var albumAdapter: AlbumAdapter

    // Layer 2: Photo Grid Browser (single library OR global search)
    private lateinit var browserLayer: FrameLayout
    private lateinit var browserTopChrome: LinearLayout
    private var browserTopChromeH: Int = 0
    private var browserChromeHidden: Boolean = false
    private var browserScrollDyAccum: Int = 0
    private lateinit var browserTitle: TextView
    private lateinit var browserSubTitle: TextView
    private lateinit var browserSettingsBtn: TextView
    private lateinit var browserSelectBtn: TextView
    private lateinit var browserSearchInput: EditText
    private lateinit var browserFolderBtn: TextView
    private lateinit var browserSortBtn: TextView
    private lateinit var browserZoomBtn: TextView
    private lateinit var browserHintTv: TextView
    private lateinit var sortFilterRow: LinearLayout
    private lateinit var photosRecycler: RecyclerView
    private lateinit var browserEmptyText: TextView
    private lateinit var multiBar: LinearLayout
    private lateinit var multiCountTv: TextView
    private lateinit var multiDownloadBtn: TextView
    private lateinit var multiShareBtn: TextView
    private lateinit var multiDeleteBtn: TextView
    private lateinit var photoAdapter: PhotoGridAdapter
    private lateinit var photoGridLm: GridLayoutManager

    // Layer 3: Full-Screen Immersive Viewer
    private lateinit var viewerLayer: FrameLayout
    private lateinit var viewerPager: RecyclerView
    private lateinit var viewerTopOverlay: LinearLayout
    private lateinit var viewerBottomOverlay: LinearLayout
    private lateinit var viewerTitleTv: TextView
    private lateinit var viewerStarBtn: TextView
    private lateinit var viewerMetaTv: TextView
    private lateinit var viewerDownloadBtn: TextView
    private lateinit var viewerDeleteBtn: TextView
    private lateinit var viewerAdapter: ViewerPagerAdapter
    private val viewerSnapHelper = PagerSnapHelper()
    private var viewerChromeVisible: Boolean = true

    // State
    private var libraries: List<LibraryInfo> = emptyList()
    private var currentTrashCount: Int = 0
    private var activeLibrary: LibraryInfo? = null // null when browsing global search
    private var isGlobalSearchMode: Boolean = false
    private var gridCols: Int = Prefs.getGalleryGridColumns(activity)

    private var photoItems: MutableList<PictureItem> = mutableListOf()
    private var totalMatches: Int = 0
    private var isLoadingPhotos: Boolean = false
    private var hasMorePhotos: Boolean = false
    private data class SortOption(
        val key: String,
        val shortLabel: String,
        val title: String,
        val subtitle: String,
    )

    private val sortOptions = listOf(
        SortOption("latest", "最新", "拍摄时间 · 最新优先", "最新拍摄或入库的媒体排在最前（默认）"),
        SortOption("oldest", "最早", "拍摄时间 · 最早优先", "从最早的历史照片往后翻阅"),
        SortOption("uploaded", "上传", "上传时间 · 最新优先", "刚同步进图库的新图排在最前"),
        SortOption("size", "大→小", "文件大小 · 从大到小", "优先找出占用空间最大的原图或视频"),
        SortOption("size_asc", "小→大", "文件大小 · 从小到大", "优先找出小体积表情包或轻量图片"),
        SortOption("frequent", "常发", "发图频次 · 最常发优先", "平时微信最常发送的高频图排在最前"),
    )

    private var activeQuery: String = ""
    private var activeSort: String = "latest" // latest | oldest | uploaded | size | size_asc | frequent
    private var activeFilter: String = "all"  // all | starred | video | gif | untagged
    private var isAiResultMode: Boolean = false
    private var aiSearchSeq: Int = 0
    private lateinit var browserAiBtn: TextView
    private lateinit var browserAiBanner: LinearLayout
    private lateinit var browserAiSpinner: ProgressBar
    private lateinit var browserAiTitleTv: TextView
    private lateinit var browserAiBodyTv: TextView
    private var browserAiTicker: Runnable? = null
    private var browserAiStartMs: Long = 0L
    private var selectedFolders: LinkedHashSet<String> = LinkedHashSet()
    private var cachedFolders: List<FolderItem> = emptyList()
    private var multiSelectMode: Boolean = false
    private val selectedItems: LinkedHashMap<String, PictureItem> = LinkedHashMap()
    private var multiDeleteConfirmUntil: Long = 0L
    private var viewerDeleteConfirmUntil: Long = 0L
    private var viewerPosition: Int = 0

    init {
        buildAlbumsLayer()
        buildBrowserLayer()
        buildViewerLayer()
    }

    private fun dp(v: Int): Int = (v * activity.resources.displayMetrics.density).toInt()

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

    private fun hideKeyboard(view: View) {
        val imm = activity.getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager
        imm?.hideSoftInputFromWindow(view.windowToken, 0)
    }

    fun isViewerVisible(): Boolean = ::viewerLayer.isInitialized && viewerLayer.visibility == View.VISIBLE

    fun clearSearchFocusAndHideKeyboard() {
        if (::globalSearchInput.isInitialized) globalSearchInput.clearFocus()
        if (::browserSearchInput.isInitialized) browserSearchInput.clearFocus()
        val focusAnchor: View = when {
            isViewerVisible() -> viewerLayer
            ::browserLayer.isInitialized && browserLayer.visibility == View.VISIBLE -> browserLayer
            ::albumsLayer.isInitialized -> albumsLayer
            else -> rootView
        }
        focusAnchor.requestFocus()
        hideKeyboard(focusAnchor)
    }

    fun pauseActiveVideo() {
        MediaVideoPlayerView.pauseAllGlobal()
        if (!::viewerPager.isInitialized) return
        for (i in 0 until viewerPager.childCount) {
            val v = viewerPager.getChildAt(i)?.findViewWithTag<MediaVideoPlayerView>("qbb_video_player")
            v?.pausePlayback()
        }
    }

    private fun stopAllVisibleVideos() {
        MediaVideoPlayerView.stopAllGlobal()
        if (!::viewerPager.isInitialized) return
        for (i in 0 until viewerPager.childCount) {
            val child = viewerPager.getChildAt(i) ?: continue
            val vh = viewerPager.getChildViewHolder(child) as? ViewerPagerAdapter.VVH
            if (vh != null) {
                vh.video.stopAndReset()
                vh.video.visibility = View.GONE
                vh.img.visibility = View.VISIBLE
            } else {
                child.findViewWithTag<MediaVideoPlayerView>("qbb_video_player")?.stopAndReset()
            }
        }
    }

    private fun stopOtherVideos(activePos: Int) {
        var activeVideo: MediaVideoPlayerView? = null
        if (::viewerPager.isInitialized) {
            for (i in 0 until viewerPager.childCount) {
                val child = viewerPager.getChildAt(i) ?: continue
                val pos = viewerPager.getChildAdapterPosition(child)
                val vh = viewerPager.getChildViewHolder(child) as? ViewerPagerAdapter.VVH
                if (pos == activePos && pos in photoItems.indices && photoItems[pos].mediaKind == "video") {
                    activeVideo = vh?.video ?: child.findViewWithTag("qbb_video_player")
                } else {
                    if (vh != null) {
                        vh.video.stopAndReset()
                        vh.video.visibility = View.GONE
                        vh.img.visibility = View.VISIBLE
                    } else {
                        child.findViewWithTag<MediaVideoPlayerView>("qbb_video_player")?.stopAndReset()
                    }
                }
            }
        }
        MediaVideoPlayerView.stopAllGlobal(except = activeVideo)
    }

    private fun activateVideoForPosition(pos: Int) {
        if (!::viewerLayer.isInitialized || viewerLayer.visibility != View.VISIBLE) {
            MediaVideoPlayerView.stopAllGlobal()
            return
        }
        if (pos != viewerPosition || pos !in photoItems.indices) {
            return
        }
        val item = photoItems[pos]
        if (item.mediaKind != "video") {
            stopAllVisibleVideos()
            return
        }
        val vh = viewerPager.findViewHolderForAdapterPosition(pos) as? ViewerPagerAdapter.VVH
        if (vh == null) {
            stopOtherVideos(pos)
            return
        }
        stopOtherVideos(pos)
        val bindTag = "v_${item.id}_${item.libraryId}"
        if (vh.img.tag != bindTag) return

        val url = Prefs.getServerUrl(activity)
        val tok = Prefs.getApiToken(activity)
        val cachedFile = File(activity.cacheDir, "share/orig_${item.id}.${item.ext}")
        vh.img.visibility = View.GONE
        vh.video.visibility = View.VISIBLE
        // Huge videos (>100MB) or large cold-archived videos (>20MB) stream directly via HTTP Range 206!
        val useRemoteStream = (!cachedFile.exists() || cachedFile.length() <= 0L) &&
            (item.sizeBytes > 100L * 1024L * 1024L || (!item.hotPresent && item.sizeBytes > 20L * 1024L * 1024L))
        if (useRemoteStream) {
            val fullStreamUrl = "$url${item.originalUrl}"
            if (vh.video.hasLoadedStream(fullStreamUrl)) {
                vh.video.resumePlayback()
            } else {
                vh.video.playRemoteStream(fullStreamUrl, mapOf("X-API-Token" to tok))
            }
            return
        }
        if (cachedFile.exists() && cachedFile.length() > 0L && vh.video.hasLoadedFile(cachedFile)) {
            vh.video.resumePlayback()
            return
        }
        vh.video.showLoading(if (!item.hotPresent) "☁️ 正在从云端原图库拉取视频..." else "正在拉取原画视频...")
        thumbPool.execute {
            val file = ApiClient.ensureDiskFile(activity, url, tok, item.originalUrl, "share/orig_${item.id}.${item.ext}")
            mainHandler.post {
                if (viewerLayer.visibility != View.VISIBLE || viewerPosition != pos) {
                    vh.video.stopAndReset()
                    vh.video.visibility = View.GONE
                    vh.img.visibility = View.VISIBLE
                    return@post
                }
                if (vh.img.tag != bindTag || !vh.video.isAttachedToWindow) {
                    vh.video.stopAndReset()
                    return@post
                }
                if (file != null) {
                    vh.video.playLocalFile(file)
                } else {
                    vh.video.showLoading("拉取视频失败，请检查网络")
                }
            }
        }
    }

    private fun setBackgroundSearchFocusable(enabled: Boolean) {
        if (::globalSearchInput.isInitialized) {
            if (!enabled) globalSearchInput.clearFocus()
            globalSearchInput.isFocusable = enabled
            globalSearchInput.isFocusableInTouchMode = enabled
        }
        if (::browserSearchInput.isInitialized) {
            if (!enabled) browserSearchInput.clearFocus()
            browserSearchInput.isFocusable = enabled
            browserSearchInput.isFocusableInTouchMode = enabled
        }
    }

    private fun makePill(label: String, bgHex: String, textHex: String = "#FFFFFF", strokeHex: String? = null, onClick: () -> Unit): TextView {
        return TextView(activity).apply {
            text = label
            textSize = 12.5f
            setTextColor(Color.parseColor(textHex))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            gravity = Gravity.CENTER
            setPadding(dp(12), dp(7), dp(12), dp(7))
            background = clickableBg(
                Color.parseColor(bgHex),
                UiKit.Colors.SURFACE_CARD_PRESSED,
                strokeHex?.let { Color.parseColor(it) } ?: 0,
                18
            )
            UiKit.attachSpringPress(this, 0.94f)
            setOnClickListener {
                UiKit.hapticTick(this)
                onClick()
            }
        }
    }

    fun updateTrashBadge(count: Int) {
        currentTrashCount = count
        if (::trashPillBtn.isInitialized) {
            trashPillBtn.text = if (count > 0) "🗑️ 回收站($count)" else "🗑️ 回收站"
            trashPillBtn.background = if (count > 0) {
                clickableBg(Color.parseColor("#9A3412"), Color.parseColor("#7C2D12"), Color.parseColor("#FB923C"), 18)
            } else {
                clickableBg(Color.parseColor("#1E293B"), Color.parseColor("#334155"), Color.parseColor("#334155"), 18)
            }
        }
    }

    fun refreshLibraries(silent: Boolean = false) {
        val url = Prefs.getServerUrl(activity)
        val tok = Prefs.getApiToken(activity)
        if (url.isBlank() || tok.isBlank()) {
            albumsSubTitle.text = "请先在「我的」登录邮箱图库账号"
            albumsEmptyText.visibility = View.VISIBLE
            albumsEmptyText.text = "尚未连接图库账号\n请先点击底部「我的」登录或注册"
            return
        }
        if (!silent && libraries.isEmpty()) {
            albumsSubTitle.text = "正在加载图库封面..."
        }
        ioPool.execute {
            try {
                val libs = ApiClient.fetchLibraries(url, tok)
                mainHandler.post {
                    libraries = libs
                    // Keep activeLibrary metadata fresh if currently inside an album
                    activeLibrary?.let { cur ->
                        val updated = libs.find { it.id == cur.id }
                        if (updated != null) {
                            activeLibrary = updated
                            if (browserLayer.visibility == View.VISIBLE && !isGlobalSearchMode) {
                                browserTitle.text = updated.name
                            }
                        }
                    }
                    renderAlbumsSummary()
                    albumAdapter.notifyDataSetChanged()
                    albumsEmptyText.visibility = if (libs.isEmpty()) View.VISIBLE else View.GONE
                }
            } catch (e: Exception) {
                mainHandler.post {
                    albumsSubTitle.text = "加载失败：${e.message}"
                    if (!silent) {
                        Toast.makeText(activity, "刷新图库失败：${e.message}", Toast.LENGTH_SHORT).show()
                    }
                }
            }
        }
    }

    private fun renderAlbumsSummary() {
        val enabledCnt = libraries.count { it.enabled }
        val uploadCnt = libraries.count { it.isUploadTarget }
        albumsSubTitle.text = "${libraries.size} 个图库 · 搜图 $enabledCnt · 上传 $uploadCnt"
    }

    fun handleBackPressed(): Boolean {
        if (viewerLayer.visibility == View.VISIBLE) {
            closeViewer()
            return true
        }
        if (browserLayer.visibility == View.VISIBLE) {
            if (multiSelectMode) {
                exitMultiSelect()
                return true
            }
            closeBrowser()
            return true
        }
        return false
    }

    // ==================== Layer 1: Album Cover Grid ====================

    private fun buildAlbumsLayer() {
        albumsLayer = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(UiKit.Colors.BG_CANVAS)
            isFocusable = true
            isFocusableInTouchMode = true
        }

        // Top Header (iOS Large Title feel)
        val hdr = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(18), dp(18), dp(16), dp(10))
        }
        val titleCol = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
        titleCol.addView(TextView(activity).apply {
            text = "图库"
            textSize = 26f
            letterSpacing = -0.02f
            setTextColor(UiKit.Colors.TEXT_PRIMARY)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
        })
        albumsSubTitle = TextView(activity).apply {
            text = "点击任意图库即可浏览、搜图与管理"
            textSize = 12.5f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
            setPadding(0, dp(2), 0, 0)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        titleCol.addView(albumsSubTitle)
        hdr.addView(titleCol, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))

        trashPillBtn = makePill("🗑️ 回收站", "#1E212B", "#E5E5EA", "#2E3240") { onOpenTrash() }
        val newLibPill = makePill("＋ 新建", "#0A84FF", "#FFFFFF", null) { showCreateLibraryDialog() }
        hdr.addView(trashPillBtn, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { rightMargin = dp(8) })
        hdr.addView(newLibPill)
        albumsLayer.addView(hdr)

        // Inline Global Search Bar (Cupertino Search Pill)
        val searchBox = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            background = roundedBg(UiKit.Colors.SURFACE_CARD, UiKit.Colors.STROKE_SUBTLE, 14)
            setPadding(dp(14), dp(2), dp(6), dp(2))
        }
        globalSearchInput = EditText(activity).apply {
            hint = "🔍 搜关键词，或输入描述点 ✨ AI"
            textSize = 13.5f
            setTextColor(Color.WHITE)
            setHintTextColor(Color.parseColor("#64748B"))
            background = null
            setPadding(0, 0, dp(6), 0)
            isSingleLine = true
            imeOptions = EditorInfo.IME_ACTION_SEARCH
            setOnEditorActionListener { v, actionId, _ ->
                if (actionId == EditorInfo.IME_ACTION_SEARCH) {
                    val q = text.toString().trim()
                    hideKeyboard(v)
                    openGlobalSearch(q)
                    true
                } else false
            }
        }
        val goSearchBtn = TextView(activity).apply {
            text = "搜索"
            textSize = 12.5f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(11), dp(7), dp(11), dp(7))
            background = clickableBg(Color.parseColor("#0284C7"), Color.parseColor("#0369A1"), 0, 16)
            setOnClickListener {
                hideKeyboard(globalSearchInput)
                openGlobalSearch(globalSearchInput.text.toString().trim())
            }
        }
        val goAiSearchBtn = TextView(activity).apply {
            text = "✨ AI"
            textSize = 12.5f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(10), dp(7), dp(10), dp(7))
            background = clickableBg(
                Color.parseColor("#4F46E5"),
                Color.parseColor("#4338CA"),
                Color.parseColor("#818CF8"),
                16
            )
            UiKit.attachSpringPress(this, 0.94f)
            setOnClickListener {
                UiKit.hapticTick(this)
                hideKeyboard(globalSearchInput)
                val q = globalSearchInput.text.toString().trim()
                if (q.isBlank()) {
                    Toast.makeText(activity, "请输入抽象描述后再点「✨ AI」（长按可切方案）", Toast.LENGTH_SHORT).show()
                } else {
                    openGlobalAiSearch(q)
                }
            }
            setOnLongClickListener {
                UiKit.hapticTick(this)
                openAiProfileQuickPickerDialog()
                true
            }
        }
        searchBox.addView(globalSearchInput, LinearLayout.LayoutParams(0, dp(40), 1f))
        searchBox.addView(goSearchBtn, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { rightMargin = dp(5) })
        searchBox.addView(goAiSearchBtn)
        albumsLayer.addView(searchBox, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { setMargins(dp(14), 0, dp(14), dp(10)) })

        // Albums 2-Column RecyclerView
        val listFrame = FrameLayout(activity)
        albumAdapter = AlbumAdapter()
        albumsRecycler = RecyclerView(activity).apply {
            layoutManager = GridLayoutManager(activity, 2)
            adapter = albumAdapter
            setPadding(dp(10), dp(2), dp(10), dp(84))
            clipToPadding = false
        }
        albumsEmptyText = TextView(activity).apply {
            text = "暂无图片仓库，点击右上角「＋ 新建」创建一个吧"
            textSize = 14f
            setTextColor(Color.parseColor("#64748B"))
            gravity = Gravity.CENTER
            visibility = View.GONE
        }
        listFrame.addView(albumsRecycler, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT
        ))
        listFrame.addView(albumsEmptyText, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT
        ))
        albumsLayer.addView(listFrame, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f
        ))

        rootView.addView(albumsLayer, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT
        ))
    }

    private inner class AlbumAdapter : RecyclerView.Adapter<AlbumAdapter.AVH>() {
        inner class AVH(
            val card: LinearLayout,
            val singleImg: ImageView,
            val collageBox: LinearLayout,
            val collageImgs: List<ImageView>,
            val placeholderBox: LinearLayout,
            val badgesRow: LinearLayout,
            val settingsBtn: TextView,
            val countPill: TextView,
            val nameTv: TextView,
            val subTv: TextView,
        ) : RecyclerView.ViewHolder(card)

        override fun onCreateViewHolder(parent: ViewGroup, viewType: Int): AVH {
            val colW = (activity.resources.displayMetrics.widthPixels - dp(44)) / 2
            val card = LinearLayout(parent.context).apply {
                orientation = LinearLayout.VERTICAL
                layoutParams = RecyclerView.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT
                ).apply { setMargins(dp(6), dp(6), dp(6), dp(6)) }
                background = roundedBg(Color.parseColor("#141B26"), Color.parseColor("#1F2A3C"), 14)
            }

            // Square Cover Preview Box (clipped smoothly to rounded top!)
            val coverWrap = FrameLayout(parent.context).apply {
                setBackgroundColor(Color.parseColor("#0D131E"))
                outlineProvider = object : ViewOutlineProvider() {
                    override fun getOutline(view: View, outline: Outline) {
                        outline.setRoundRect(0, 0, view.width, view.height + dp(14), dp(14).toFloat())
                    }
                }
                clipToOutline = true
            }

            val singleImg = ImageView(parent.context).apply {
                scaleType = ImageView.ScaleType.CENTER_CROP
                visibility = View.GONE
            }
            coverWrap.addView(singleImg, FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT
            ))

            // 2x2 Collage for albums with >= 4 cover thumbnails
            val collageBox = LinearLayout(parent.context).apply {
                orientation = LinearLayout.VERTICAL
                visibility = View.GONE
                setBackgroundColor(Color.parseColor("#0A0E14"))
            }
            val collageImgs = mutableListOf<ImageView>()
            for (r in 0..1) {
                val row = LinearLayout(parent.context).apply { orientation = LinearLayout.HORIZONTAL }
                for (c in 0..1) {
                    val iv = ImageView(parent.context).apply {
                        scaleType = ImageView.ScaleType.CENTER_CROP
                        setBackgroundColor(Color.parseColor("#0D131E"))
                    }
                    collageImgs.add(iv)
                    row.addView(iv, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.MATCH_PARENT, 1f).apply {
                        if (c == 0) rightMargin = dp(1)
                    })
                }
                collageBox.addView(row, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f).apply {
                    if (r == 0) bottomMargin = dp(1)
                })
            }
            coverWrap.addView(collageBox, FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT
            ))

            // Empty Album Placeholder
            val placeholderBox = LinearLayout(parent.context).apply {
                orientation = LinearLayout.VERTICAL
                gravity = Gravity.CENTER
                visibility = View.GONE
            }
            placeholderBox.addView(TextView(parent.context).apply {
                text = "🖼️"
                textSize = 30f
                gravity = Gravity.CENTER
            })
            placeholderBox.addView(TextView(parent.context).apply {
                text = "空图库 · 点击进入"
                textSize = 11.5f
                setTextColor(Color.parseColor("#64748B"))
                gravity = Gravity.CENTER
                setPadding(0, dp(4), 0, 0)
            })
            coverWrap.addView(placeholderBox, FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT
            ))

            // Top-left active capability pills
            val badgesRow = LinearLayout(parent.context).apply {
                orientation = LinearLayout.HORIZONTAL
            }
            coverWrap.addView(badgesRow, FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT,
                Gravity.TOP or Gravity.START
            ).apply { setMargins(dp(7), dp(7), dp(42), 0) })

            // Top-right album settings button
            val settingsBtn = TextView(parent.context).apply {
                text = "⚙"
                textSize = 15f
                setTextColor(Color.WHITE)
                gravity = Gravity.CENTER
                background = clickableBg(Color.parseColor("#CC0F172A"), Color.parseColor("#334155"), Color.parseColor("#64748B"), 16)
            }
            coverWrap.addView(settingsBtn, FrameLayout.LayoutParams(
                dp(32), dp(32), Gravity.TOP or Gravity.END
            ).apply { setMargins(0, dp(7), dp(7), 0) })

            // Bottom-right count badge
            val countPill = TextView(parent.context).apply {
                textSize = 11.5f
                setTextColor(Color.parseColor("#F8FAFC"))
                setTypeface(typeface, android.graphics.Typeface.BOLD)
                setPadding(dp(8), dp(3), dp(8), dp(3))
                background = roundedBg(Color.parseColor("#BF0B1120"), Color.parseColor("#475569"), 10)
            }
            coverWrap.addView(countPill, FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT,
                Gravity.BOTTOM or Gravity.END
            ).apply { setMargins(0, 0, dp(7), dp(7)) })

            card.addView(coverWrap, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, colW))

            // Footer: Album Name + Status
            val footer = LinearLayout(parent.context).apply {
                orientation = LinearLayout.VERTICAL
                setPadding(dp(10), dp(9), dp(10), dp(10))
            }
            val nameTv = TextView(parent.context).apply {
                textSize = 14.5f
                setTextColor(Color.parseColor("#F1F5F9"))
                setTypeface(typeface, android.graphics.Typeface.BOLD)
                maxLines = 1
                ellipsize = TextUtils.TruncateAt.END
            }
            val subTv = TextView(parent.context).apply {
                textSize = 11.5f
                setTextColor(Color.parseColor("#94A3B8"))
                setPadding(0, dp(3), 0, 0)
                maxLines = 1
                ellipsize = TextUtils.TruncateAt.END
            }
            footer.addView(nameTv)
            footer.addView(subTv)
            card.addView(footer)

            return AVH(card, singleImg, collageBox, collageImgs, placeholderBox, badgesRow, settingsBtn, countPill, nameTv, subTv)
        }

        override fun getItemCount(): Int = libraries.size

        override fun onBindViewHolder(holder: AVH, position: Int) {
            val lib = libraries[position]
            val strokeColor = when {
                lib.enabled && lib.isUploadTarget -> Color.parseColor("#38BDF8")
                lib.enabled -> Color.parseColor("#10B981")
                lib.isUploadTarget -> Color.parseColor("#6366F1")
                else -> Color.parseColor("#1F2A3C")
            }
            holder.card.background = roundedBg(Color.parseColor("#141B26"), strokeColor, 14)

            holder.nameTv.text = lib.name
            holder.countPill.text = "${lib.itemCount}张"

            val metaParts = mutableListOf<String>()
            if (!lib.isOwner) {
                metaParts.add("共享自 ${lib.ownerEmail.substringBefore("@")}")
            } else if (lib.shares.isNotEmpty()) {
                metaParts.add("已分享${lib.shares.size}人")
            }
            if (!lib.shareable) metaParts.add("🔒禁分享")
            metaParts.add(tagProfileShortLabel(lib.tagProfile))
            if (!lib.autoSuggestEnabled) metaParts.add("联想关")
            if (!lib.enabled && !lib.isUploadTarget) metaParts.add("未勾选搜图/上传")
            holder.subTv.text = metaParts.joinToString(" · ")

            // Top-left crisp badges
            holder.badgesRow.removeAllViews()
            fun addTinyBadge(txt: String, bgHex: String) {
                holder.badgesRow.addView(TextView(activity).apply {
                    text = txt
                    textSize = 10f
                    setTextColor(Color.WHITE)
                    setTypeface(typeface, android.graphics.Typeface.BOLD)
                    setPadding(dp(6), dp(2), dp(6), dp(2))
                    background = roundedBg(Color.parseColor(bgHex), 0, 6)
                }, LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT
                ).apply { rightMargin = dp(4) })
            }
            if (lib.enabled) addTinyBadge("搜图", "#CC059669")
            if (lib.isUploadTarget) addTinyBadge("上传", "#CC0284C7")

            // Cover Preview Rendering (0 -> placeholder, 1..3 -> single full-bleed, 4 -> 2x2 collage)
            val covers = lib.coverUrls
            val url = Prefs.getServerUrl(activity)
            val tok = Prefs.getApiToken(activity)
            if (covers.isEmpty()) {
                holder.singleImg.visibility = View.GONE
                holder.collageBox.visibility = View.GONE
                holder.placeholderBox.visibility = View.VISIBLE
            } else if (covers.size < 4) {
                holder.placeholderBox.visibility = View.GONE
                holder.collageBox.visibility = View.GONE
                holder.singleImg.visibility = View.VISIBLE
                bindThumbAsync(holder.singleImg, url, tok, covers[0], "cov_${lib.id}_0_${covers[0].hashCode()}")
            } else {
                holder.placeholderBox.visibility = View.GONE
                holder.singleImg.visibility = View.GONE
                holder.collageBox.visibility = View.VISIBLE
                for (i in 0..3) {
                    bindThumbAsync(holder.collageImgs[i], url, tok, covers[i], "cov_${lib.id}_${i}_${covers[i].hashCode()}")
                }
            }

            UiKit.attachSpringPress(holder.card, scaleDown = 0.97f, dimAlpha = 0.92f)
            holder.card.setOnClickListener {
                UiKit.hapticTick(it)
                openAlbum(lib)
            }
            holder.settingsBtn.setOnClickListener {
                UiKit.hapticTick(it)
                showAlbumSettingsDialog(lib)
            }
        }
    }

    private fun bindThumbAsync(iv: ImageView, url: String, tok: String, relUrl: String, cacheKey: String) {
        iv.tag = cacheKey
        val cached = ApiClient.getCachedBitmap(cacheKey)
        if (cached != null) {
            iv.setImageBitmap(cached)
            return
        }
        iv.setImageBitmap(null)
        thumbPool.execute {
            val bmp = ApiClient.loadBitmap(activity, url, tok, relUrl, cacheKey, "thumbs")
            if (bmp != null) {
                mainHandler.post {
                    if (iv.tag == cacheKey) {
                        iv.setImageBitmap(bmp)
                    }
                }
            }
        }
    }

    // ==================== Layer 2: Native Photo Grid Browser ====================

    fun isImmersiveNow(): Boolean {
        val viewerOpen = ::viewerLayer.isInitialized && viewerLayer.visibility == View.VISIBLE
        val browserOpen = ::browserLayer.isInitialized && browserLayer.visibility == View.VISIBLE
        return viewerOpen || (browserOpen && (browserChromeHidden || multiSelectMode))
    }

    fun resetBrowserChrome(animate: Boolean = false) {
        if (::browserTopChrome.isInitialized) {
            setBrowserChromeHidden(false, animate = animate)
        }
    }

    private fun syncHostImmersiveState() {
        onImmersiveChanged(isImmersiveNow())
    }

    private fun setBrowserChromeHidden(hidden: Boolean, animate: Boolean = true) {
        if (!::browserTopChrome.isInitialized) return
        val targetHidden = hidden && !multiSelectMode && ::browserLayer.isInitialized && browserLayer.visibility == View.VISIBLE
        if (browserChromeHidden == targetHidden && (
            (targetHidden && browserTopChrome.visibility == View.GONE) ||
            (!targetHidden && browserTopChrome.visibility == View.VISIBLE && browserTopChrome.translationY == 0f)
        )) {
            syncHostImmersiveState()
            return
        }
        browserChromeHidden = targetHidden
        browserScrollDyAccum = 0
        browserTopChrome.animate().cancel()
        val slideH = (browserTopChrome.height.takeIf { it > 0 } ?: browserTopChromeH.takeIf { it > 0 } ?: dp(170)).toFloat()
        if (targetHidden) {
            clearSearchFocusAndHideKeyboard()
            if (!animate) {
                browserTopChrome.translationY = -slideH
                browserTopChrome.alpha = 0f
                browserTopChrome.visibility = View.GONE
            } else {
                browserTopChrome.animate()
                    .translationY(-slideH)
                    .alpha(0f)
                    .setDuration(190L)
                    .setInterpolator(UiKit.APPLE_EASE_OUT)
                    .withEndAction {
                        if (browserChromeHidden) browserTopChrome.visibility = View.GONE
                    }
                    .start()
            }
        } else {
            val wasGone = browserTopChrome.visibility != View.VISIBLE
            browserTopChrome.visibility = View.VISIBLE
            if (!animate) {
                browserTopChrome.translationY = 0f
                browserTopChrome.alpha = 1f
            } else {
                if (wasGone) {
                    browserTopChrome.translationY = -slideH
                    browserTopChrome.alpha = 0f
                }
                browserTopChrome.animate()
                    .translationY(0f)
                    .alpha(1f)
                    .setDuration(200L)
                    .setInterpolator(UiKit.APPLE_EASE_OUT)
                    .start()
            }
        }
        syncHostImmersiveState()
    }

    private fun buildBrowserLayer() {
        browserLayer = FrameLayout(activity).apply {
            setBackgroundColor(UiKit.Colors.BG_OLED)
            visibility = View.GONE
            isFocusable = true
            isFocusableInTouchMode = true
        }

        // Photo Wall RecyclerView (Full-bleed under translucent top chrome & bottom dock for jitter-free scroll-hide!)
        val gridWrap = FrameLayout(activity)
        photoGridLm = GridLayoutManager(activity, gridCols)
        photoAdapter = PhotoGridAdapter()
        photosRecycler = RecyclerView(activity).apply {
            layoutManager = photoGridLm
            adapter = photoAdapter
            setPadding(dp(2), dp(164), dp(2), dp(86))
            clipToPadding = false
            itemAnimator = null
            addOnScrollListener(object : RecyclerView.OnScrollListener() {
                override fun onScrolled(rv: RecyclerView, dx: Int, dy: Int) {
                    if (dy > 0 && hasMorePhotos && !isLoadingPhotos) {
                        val lastVisible = photoGridLm.findLastVisibleItemPosition()
                        if (lastVisible >= photoItems.size - 15) {
                            loadPhotos(reset = false)
                        }
                    }
                    if (dy > 0) {
                        if (browserScrollDyAccum < 0) browserScrollDyAccum = 0
                        browserScrollDyAccum += dy
                        if (!browserChromeHidden && !multiSelectMode &&
                            browserScrollDyAccum > dp(24) &&
                            rv.computeVerticalScrollOffset() > dp(24)
                        ) {
                            setBrowserChromeHidden(true, animate = true)
                        }
                    } else if (dy < 0) {
                        if (browserScrollDyAccum > 0) browserScrollDyAccum = 0
                        browserScrollDyAccum += dy
                        if (browserChromeHidden && (browserScrollDyAccum < -dp(20) || !rv.canScrollVertically(-1))) {
                            setBrowserChromeHidden(false, animate = true)
                        }
                    }
                }

                override fun onScrollStateChanged(rv: RecyclerView, newState: Int) {
                    if (newState == RecyclerView.SCROLL_STATE_IDLE) {
                        browserScrollDyAccum = 0
                        if (browserChromeHidden && !rv.canScrollVertically(-1)) {
                            setBrowserChromeHidden(false, animate = true)
                        }
                    }
                }
            })
        }

        // Pinch-to-Zoom on the Photo Grid (exactly like MIUI Gallery / Google Photos!)
        var scaleAccumulator = 1.0f
        var scaledThisGesture = false
        val pinchDetector = ScaleGestureDetector(activity, object : ScaleGestureDetector.SimpleOnScaleGestureListener() {
            override fun onScaleBegin(detector: ScaleGestureDetector): Boolean {
                scaleAccumulator = 1.0f
                scaledThisGesture = false
                return true
            }

            override fun onScale(detector: ScaleGestureDetector): Boolean {
                scaleAccumulator *= detector.scaleFactor
                if (!scaledThisGesture) {
                    if (scaleAccumulator > 1.22f && gridCols > 2) {
                        scaledThisGesture = true
                        applyGridColumns(gridCols - 1, showToast = true)
                    } else if (scaleAccumulator < 0.82f && gridCols < 5) {
                        scaledThisGesture = true
                        applyGridColumns(gridCols + 1, showToast = true)
                    }
                }
                return true
            }
        })
        photosRecycler.addOnItemTouchListener(object : RecyclerView.SimpleOnItemTouchListener() {
            override fun onInterceptTouchEvent(rv: RecyclerView, e: MotionEvent): Boolean {
                if (e.pointerCount >= 2 || pinchDetector.isInProgress) {
                    pinchDetector.onTouchEvent(e)
                    return e.pointerCount >= 2
                }
                return false
            }

            override fun onTouchEvent(rv: RecyclerView, e: MotionEvent) {
                pinchDetector.onTouchEvent(e)
            }
        })

        browserEmptyText = TextView(activity).apply {
            text = "这里还没有图片"
            textSize = 14f
            setTextColor(Color.parseColor("#64748B"))
            gravity = Gravity.CENTER
            visibility = View.GONE
        }
        gridWrap.addView(photosRecycler, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT
        ))
        gridWrap.addView(browserEmptyText, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT
        ))
        browserLayer.addView(gridWrap, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT
        ))

        // Top Floating Chrome (TopBar + Search/Sort/Filter Toolbar, slides away on upward swipe)
        browserTopChrome = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(Color.parseColor("#F20D131E"))
            elevation = dp(6).toFloat()
            addOnLayoutChangeListener { v, _, _, _, _, _, _, _, _ ->
                val h = v.height
                if (h > 0 && h != browserTopChromeH) {
                    val wasAtTop = !photosRecycler.canScrollVertically(-1)
                    browserTopChromeH = h
                    photosRecycler.setPadding(dp(2), h + dp(2), dp(2), dp(86))
                    if (wasAtTop && photoItems.isNotEmpty()) {
                        photoGridLm.scrollToPositionWithOffset(0, 0)
                    }
                }
            }
        }

        // Top Navigation Header (Cupertino Translucent Nav Bar)
        val topBar = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setBackgroundColor(Color.parseColor("#F2141720"))
            setPadding(dp(8), dp(10), dp(12), dp(8))
        }
        val backBtn = TextView(activity).apply {
            text = "‹ 返回"
            textSize = 15.5f
            setTextColor(UiKit.Colors.BLUE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(8), dp(8), dp(12), dp(8))
            UiKit.attachSpringPress(this, 0.93f)
            setOnClickListener {
                UiKit.hapticTick(this)
                handleBackPressed()
            }
        }
        val titleCol = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
        browserTitle = TextView(activity).apply {
            textSize = 16.5f
            setTextColor(Color.parseColor("#F8FAFC"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        browserSubTitle = TextView(activity).apply {
            textSize = 11.5f
            setTextColor(Color.parseColor("#94A3B8"))
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        titleCol.addView(browserTitle)
        titleCol.addView(browserSubTitle)

        browserSettingsBtn = makePill("⚙ 设置", "#1E293B", "#E2E8F0", "#334155") {
            activeLibrary?.let { showAlbumSettingsDialog(it) }
        }
        browserSelectBtn = makePill("多选", "#1E293B", "#38BDF8", "#334155") {
            if (multiSelectMode) exitMultiSelect() else enterMultiSelect()
        }

        topBar.addView(backBtn)
        topBar.addView(titleCol, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        topBar.addView(browserSettingsBtn, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { rightMargin = dp(6) })
        topBar.addView(browserSelectBtn)
        browserTopChrome.addView(topBar)

        // Search + Folder / Independent Sort / Grid Zoom + Pure Filter Toolbar
        val toolBar = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(Color.TRANSPARENT)
            setPadding(dp(12), dp(6), dp(12), dp(8))
        }
        val searchRow = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            background = roundedBg(Color.parseColor("#141B26"), Color.parseColor("#263348"), 20)
            setPadding(dp(12), dp(2), dp(6), dp(2))
        }
        browserSearchInput = EditText(activity).apply {
            hint = "搜索当前图库（车型、文件名、目录）..."
            textSize = 13.5f
            setTextColor(Color.WHITE)
            setHintTextColor(Color.parseColor("#64748B"))
            background = null
            isSingleLine = true
            imeOptions = EditorInfo.IME_ACTION_SEARCH
            setOnEditorActionListener { v, actionId, _ ->
                if (actionId == EditorInfo.IME_ACTION_SEARCH) {
                    hideKeyboard(v)
                    activeQuery = text.toString().trim()
                    loadPhotos(reset = true)
                    true
                } else false
            }
        }
        val clearSearchBtn = TextView(activity).apply {
            text = "✕"
            textSize = 13f
            setTextColor(Color.parseColor("#94A3B8"))
            setPadding(dp(8), dp(6), dp(8), dp(6))
            setOnClickListener {
                browserSearchInput.setText("")
                if (activeQuery.isNotEmpty()) {
                    activeQuery = ""
                    loadPhotos(reset = true)
                }
            }
        }
        val doSearchBtn = TextView(activity).apply {
            text = "搜"
            textSize = 12.5f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(11), dp(6), dp(11), dp(6))
            background = clickableBg(Color.parseColor("#0284C7"), Color.parseColor("#0369A1"), 0, 14)
            setOnClickListener {
                hideKeyboard(browserSearchInput)
                activeQuery = browserSearchInput.text.toString().trim()
                loadPhotos(reset = true)
            }
        }
        browserAiBtn = TextView(activity).apply {
            text = "✨ AI"
            textSize = 12f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(9), dp(6), dp(9), dp(6))
            background = clickableBg(
                Color.parseColor("#4F46E5"),
                Color.parseColor("#4338CA"),
                Color.parseColor("#818CF8"),
                14
            )
            UiKit.attachSpringPress(this, 0.94f)
            setOnClickListener {
                UiKit.hapticTick(this)
                hideKeyboard(browserSearchInput)
                val q = browserSearchInput.text.toString().trim()
                if (q.isBlank()) {
                    Toast.makeText(activity, "请输入抽象描述后再点「✨ AI」（长按可切方案）", Toast.LENGTH_SHORT).show()
                } else {
                    runAiDeepSearchInBrowser(q)
                }
            }
            setOnLongClickListener {
                UiKit.hapticTick(this)
                openAiProfileQuickPickerDialog {
                    val q = browserSearchInput.text.toString().trim()
                    if (q.isNotBlank()) runAiDeepSearchInBrowser(q)
                }
                true
            }
        }
        searchRow.addView(browserSearchInput, LinearLayout.LayoutParams(0, dp(36), 1f))
        searchRow.addView(clearSearchBtn)
        searchRow.addView(doSearchBtn, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { rightMargin = dp(5) })
        searchRow.addView(browserAiBtn)
        toolBar.addView(searchRow)

        // Row 2: Folder Filter + Independent Sort Dropdown + Grid Columns Control
        val filterRow = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, dp(7), 0, 0)
        }
        browserFolderBtn = makePill("📁 目录 ▾", "#1E293B", "#E2E8F0", "#334155") { openFolderFilterDialog() }
        browserSortBtn = makePill("⇅ 最新 ▾", "#1E293B", "#E2E8F0", "#334155") { openSortPickerDialog() }
        browserZoomBtn = makePill(formatZoomLabel(gridCols), "#1E293B", "#7DD3FC", "#334155") {
            val next = when (gridCols) {
                2 -> 3
                3 -> 4
                4 -> 5
                else -> 2
            }
            applyGridColumns(next, showToast = true)
        }
        browserHintTv = TextView(activity).apply {
            text = "捏合缩放"
            textSize = 11f
            setTextColor(Color.parseColor("#64748B"))
            gravity = Gravity.END
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        filterRow.addView(browserFolderBtn, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { rightMargin = dp(6) })
        filterRow.addView(browserSortBtn, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { rightMargin = dp(6) })
        filterRow.addView(browserZoomBtn, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { rightMargin = dp(6) })
        filterRow.addView(browserHintTv, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        toolBar.addView(filterRow)

        // Row 3: Pure Decoupled Filter Pill Bar (全部 / ⭐ 收藏 / 🎬 视频 / 🎞️ GIF / 🏷️ 未打标)
        sortFilterRow = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, dp(7), 0, dp(2))
        }
        val sortFilterScroll = HorizontalScrollView(activity).apply {
            isHorizontalScrollBarEnabled = false
            overScrollMode = View.OVER_SCROLL_NEVER
            addView(sortFilterRow)
        }
        updateSortBtnUi()
        renderSortFilterPills()
        toolBar.addView(sortFilterScroll)

        // Row 4 (Collapsible): Polished Indigo AI Deep Search Status / Explanation Banner
        browserAiBanner = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            background = roundedBg(Color.parseColor("#181B38"), Color.parseColor("#4F46E5"), 12)
            setPadding(dp(11), dp(8), dp(10), dp(8))
            visibility = View.GONE
        }
        val aiBanHdr = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, 0, 0, dp(4))
        }
        browserAiSpinner = ProgressBar(activity).apply {
            isIndeterminate = true
            indeterminateTintList = ColorStateList.valueOf(Color.parseColor("#818CF8"))
            visibility = View.GONE
        }
        browserAiTitleTv = TextView(activity).apply {
            textSize = 11.5f
            setTextColor(Color.parseColor("#A5B4FC"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        val aiBanSwitch = TextView(activity).apply {
            text = "切换方案 ▾"
            textSize = 11f
            setTextColor(Color.parseColor("#E0E7FF"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(8), dp(3), dp(8), dp(3))
            background = clickableBg(Color.parseColor("#2A2E5C"), Color.parseColor("#373C75"), Color.parseColor("#6366F1"), 9)
            UiKit.attachSpringPress(this, 0.94f)
            setOnClickListener {
                UiKit.hapticTick(this)
                openAiProfileQuickPickerDialog {
                    val q = browserSearchInput.text.toString().trim()
                    if (q.isNotBlank()) runAiDeepSearchInBrowser(q)
                }
            }
        }
        val aiBanClose = TextView(activity).apply {
            text = "✕"
            textSize = 12f
            setTextColor(Color.parseColor("#94A3B8"))
            setPadding(dp(7), dp(2), dp(4), dp(2))
            setOnClickListener {
                stopBrowserAiTicker()
                browserAiBanner.visibility = View.GONE
                if (isAiResultMode) {
                    activeQuery = ""
                    browserSearchInput.setText("")
                    loadPhotos(reset = true)
                }
            }
        }
        aiBanHdr.addView(browserAiSpinner, LinearLayout.LayoutParams(dp(15), dp(15)).apply { rightMargin = dp(6) })
        aiBanHdr.addView(browserAiTitleTv, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(6) })
        aiBanHdr.addView(aiBanSwitch, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply { rightMargin = dp(4) })
        aiBanHdr.addView(aiBanClose)
        browserAiBodyTv = TextView(activity).apply {
            textSize = 12.5f
            setTextColor(Color.parseColor("#EEF2FF"))
            maxLines = 3
            ellipsize = TextUtils.TruncateAt.END
            setLineSpacing(dp(2).toFloat(), 1.0f)
        }
        browserAiBanner.addView(aiBanHdr)
        browserAiBanner.addView(browserAiBodyTv)
        toolBar.addView(browserAiBanner, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { topMargin = dp(8) })

        browserTopChrome.addView(toolBar)
        browserTopChrome.addView(View(activity).apply { setBackgroundColor(Color.parseColor("#243045")) },
            LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 1))
        browserLayer.addView(browserTopChrome, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.WRAP_CONTENT,
            Gravity.TOP
        ))

        // Multi-Select Batch Action Bottom Bar (Batch Original Download + Tag / Copy / Move / Delete)
        multiBar = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(Color.parseColor("#F50E1320"))
            elevation = dp(10).toFloat()
            setPadding(dp(12), dp(8), dp(12), dp(12))
            visibility = View.GONE
        }
        val mTop = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, 0, 0, dp(8))
        }
        multiCountTv = TextView(activity).apply {
            textSize = 13f
            setTextColor(Color.parseColor("#E2E8F0"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
        }
        val selectAllBtn = TextView(activity).apply {
            text = "全选已加载"
            textSize = 12.5f
            setTextColor(Color.parseColor("#38BDF8"))
            setPadding(dp(10), dp(4), dp(10), dp(4))
            setOnClickListener {
                if (selectedItems.size >= photoItems.size && photoItems.isNotEmpty()) {
                    selectedItems.clear()
                } else {
                    for (it in photoItems) selectedItems[it.id] = it
                }
                updateMultiBarUi()
                photoAdapter.notifyDataSetChanged()
            }
        }
        mTop.addView(multiCountTv, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        mTop.addView(selectAllBtn)
        multiBar.addView(mTop)

        // Hero Row 1: Paired Batch Lossless Download + Batch Public Image Host Link
        val mHeroRow = LinearLayout(activity).apply { orientation = LinearLayout.HORIZONTAL }
        multiDownloadBtn = makeHeroActionChip("⬇️ 批量下载", "#0A84FF", "#0070E0", "#5AC8FA") {
            val items = selectedItems.values.toList()
            if (items.isEmpty()) Toast.makeText(activity, "请先勾选至少 1 张图片或视频", Toast.LENGTH_SHORT).show()
            else openDownloadAlbumPickerDialog(items)
        }
        multiShareBtn = makeHeroActionChip("🔗 批量出外链", "#6366F1", "#4F46E5", "#A5B4FC") {
            val items = selectedItems.values.toList()
            if (items.isEmpty()) Toast.makeText(activity, "请先勾选至少 1 张图片", Toast.LENGTH_SHORT).show()
            else openPublicShareDialog(items)
        }
        mHeroRow.addView(multiDownloadBtn, LinearLayout.LayoutParams(0, dp(42), 1f).apply { rightMargin = dp(8) })
        mHeroRow.addView(multiShareBtn, LinearLayout.LayoutParams(0, dp(42), 1f))
        multiBar.addView(mHeroRow, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(7) })

        // Secondary Row 2: 4 Clean Glass Management Chips
        val mBtns = LinearLayout(activity).apply { orientation = LinearLayout.HORIZONTAL }
        val tagBatchBtn = makeSubtleActionChip("🏷️ 打标", "#221D3A", "#2E274F", "#6D28D9", "#DDD6FE") {
            val items = selectedItems.values.toList()
            if (items.isEmpty()) Toast.makeText(activity, "请先勾选至少 1 张图片", Toast.LENGTH_SHORT).show()
            else showBatchTagDialog(items)
        }
        val copyBtn = makeSubtleActionChip("📋 复制", "#152236", "#1E3250", "#2563EB", "#BFDBFE") {
            val items = selectedItems.values.toList()
            if (items.isEmpty()) Toast.makeText(activity, "请先勾选至少 1 张图片", Toast.LENGTH_SHORT).show()
            else openTransferTargetDialog("copy", items)
        }
        val moveBtn = makeSubtleActionChip("📦 移动", "#1B1E3B", "#272B54", "#4F46E5", "#C7D2FE") {
            val items = selectedItems.values.toList()
            if (items.isEmpty()) Toast.makeText(activity, "请先勾选至少 1 张图片", Toast.LENGTH_SHORT).show()
            else openTransferTargetDialog("move", items)
        }
        multiDeleteBtn = makeSubtleActionChip("🗑️ 删除", "#32161B", "#4B1D24", "#991B1B", "#FCA5A5") {
            val items = selectedItems.values.filter { it.canDelete && it.libraryId.isNotBlank() }
            if (items.isEmpty()) {
                Toast.makeText(activity, "所选项目均为只读，无法删除", Toast.LENGTH_SHORT).show()
                return@makeSubtleActionChip
            }
            val now = System.currentTimeMillis()
            if (now > multiDeleteConfirmUntil) {
                multiDeleteConfirmUntil = now + 3500L
                multiDeleteBtn.text = "确认删(${items.size})?"
                multiDeleteBtn.setTextColor(Color.WHITE)
                multiDeleteBtn.background = clickableBg(Color.parseColor("#DC2626"), Color.parseColor("#B91C1C"), Color.parseColor("#FCA5A5"), 11)
                Toast.makeText(activity, "再点一次移入回收站（保留30天，可随时恢复）", Toast.LENGTH_SHORT).show()
                mainHandler.postDelayed({
                    if (System.currentTimeMillis() >= multiDeleteConfirmUntil) updateMultiBarUi()
                }, 3600L)
            } else {
                multiDeleteConfirmUntil = 0L
                performBatchDelete(items)
            }
        }
        mBtns.addView(tagBatchBtn, LinearLayout.LayoutParams(0, dp(38), 1f).apply { rightMargin = dp(6) })
        mBtns.addView(copyBtn, LinearLayout.LayoutParams(0, dp(38), 1f).apply { rightMargin = dp(6) })
        mBtns.addView(moveBtn, LinearLayout.LayoutParams(0, dp(38), 1f).apply { rightMargin = dp(6) })
        mBtns.addView(multiDeleteBtn, LinearLayout.LayoutParams(0, dp(38), 1f))
        multiBar.addView(mBtns)
        browserLayer.addView(multiBar, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.WRAP_CONTENT,
            Gravity.BOTTOM
        ))

        rootView.addView(browserLayer, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT
        ))
    }

    private fun makeHeroActionChip(label: String, normalHex: String, pressedHex: String, strokeHex: String, onClick: () -> Unit): TextView {
        return TextView(activity).apply {
            text = label
            textSize = 13.5f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            gravity = Gravity.CENTER
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            setPadding(dp(8), 0, dp(8), 0)
            background = clickableBg(Color.parseColor(normalHex), Color.parseColor(pressedHex), Color.parseColor(strokeHex), 12)
            UiKit.attachSpringPress(this, 0.95f)
            setOnClickListener {
                UiKit.hapticTick(this)
                onClick()
            }
        }
    }

    private fun makeSubtleActionChip(
        label: String,
        normalHex: String,
        pressedHex: String,
        strokeHex: String,
        textHex: String,
        onClick: () -> Unit,
    ): TextView {
        return TextView(activity).apply {
            text = label
            textSize = 12.5f
            setTextColor(Color.parseColor(textHex))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            gravity = Gravity.CENTER
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            background = clickableBg(Color.parseColor(normalHex), Color.parseColor(pressedHex), Color.parseColor(strokeHex), 11)
            UiKit.attachSpringPress(this, 0.95f)
            setOnClickListener {
                UiKit.hapticTick(this)
                onClick()
            }
        }
    }

    private fun makeActionChip(label: String, normalHex: String, pressedHex: String, onClick: () -> Unit): TextView {
        return TextView(activity).apply {
            text = label
            textSize = 13f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            gravity = Gravity.CENTER
            background = clickableBg(Color.parseColor(normalHex), Color.parseColor(pressedHex), 0, 12)
            UiKit.attachSpringPress(this, 0.95f)
            setOnClickListener {
                UiKit.hapticTick(this)
                onClick()
            }
        }
    }

    private fun formatZoomLabel(cols: Int): String = "⊞ ${cols}列"

    private fun formatZoomToastLabel(cols: Int): String = when (cols) {
        2 -> "2列·大图"
        3 -> "3列·舒适"
        4 -> "4列·紧凑"
        else -> "5列·总览"
    }

    private fun applyGridColumns(newCols: Int, showToast: Boolean) {
        val clamped = newCols.coerceIn(2, 5)
        if (clamped == gridCols) return
        gridCols = clamped
        Prefs.setGalleryGridColumns(activity, clamped)
        photoGridLm.spanCount = clamped
        browserZoomBtn.text = formatZoomLabel(clamped)
        UiKit.hapticTick(photosRecycler)
        // Re-bind pool cleanly so square cell heights recalculate smoothly
        photosRecycler.recycledViewPool.clear()
        photoAdapter.notifyDataSetChanged()
        if (showToast) {
            Toast.makeText(activity, "预览视图已切换：${formatZoomToastLabel(clamped)}", Toast.LENGTH_SHORT).show()
        }
    }

    private fun animatePushBrowser() {
        val w = (rootView.width.takeIf { it > 0 } ?: activity.resources.displayMetrics.widthPixels).toFloat()
        browserLayer.animate().cancel()
        browserLayer.visibility = View.VISIBLE
        browserLayer.translationX = w * 0.22f
        browserLayer.alpha = 0.65f
        setBrowserChromeHidden(false, animate = false)
        browserLayer.animate()
            .translationX(0f)
            .alpha(1f)
            .setDuration(230L)
            .setInterpolator(UiKit.APPLE_EASE_OUT)
            .withEndAction { albumsLayer.visibility = View.GONE }
            .start()
    }

    private fun openAlbum(lib: LibraryInfo) {
        activeLibrary = lib
        isGlobalSearchMode = false
        activeQuery = ""
        activeSort = "latest"
        activeFilter = "all"
        selectedFolders.clear()
        cachedFolders = emptyList()
        browserSearchInput.setText("")
        browserSearchInput.hint = "在「${lib.name}」中搜索..."
        browserTitle.text = lib.name
        browserSubTitle.text = "正在加载..."
        browserSettingsBtn.visibility = View.VISIBLE
        updateFolderBtnUi()
        updateSortBtnUi()
        renderSortFilterPills()
        exitMultiSelect()

        animatePushBrowser()
        clearSearchFocusAndHideKeyboard()
        loadPhotos(reset = true)
    }

    private fun openGlobalSearch(query: String) {
        activeLibrary = null
        isGlobalSearchMode = true
        activeQuery = query
        activeSort = "latest"
        activeFilter = "all"
        selectedFolders.clear()
        cachedFolders = emptyList()
        browserSearchInput.setText(query)
        browserSearchInput.hint = "在全部已启用图库中搜索..."
        browserTitle.text = if (query.isBlank()) "全部已启用图库" else "搜索：$query"
        browserSubTitle.text = "正在搜索..."
        browserSettingsBtn.visibility = View.GONE
        updateFolderBtnUi()
        updateSortBtnUi()
        renderSortFilterPills()
        exitMultiSelect()

        animatePushBrowser()
        clearSearchFocusAndHideKeyboard()
        loadPhotos(reset = true)
    }

    private fun openGlobalAiSearch(query: String) {
        activeLibrary = null
        isGlobalSearchMode = true
        activeQuery = query
        activeSort = "latest"
        activeFilter = "all"
        selectedFolders.clear()
        cachedFolders = emptyList()
        browserSearchInput.setText(query)
        browserSearchInput.hint = "在全部已启用图库中搜索或用 ✨ AI 深度搜图..."
        browserTitle.text = "✨ AI 搜图：$query"
        browserSettingsBtn.visibility = View.GONE
        updateFolderBtnUi()
        updateSortBtnUi()
        renderSortFilterPills()
        exitMultiSelect()

        animatePushBrowser()
        clearSearchFocusAndHideKeyboard()
        runAiDeepSearchInBrowser(query)
    }

    private fun openAiProfileQuickPickerDialog(afterPick: (() -> Unit)? = null) {
        val profiles = Prefs.getAiSearchProfiles(activity)
        val active = Prefs.getActiveAiSearchProfile(activity)
        val card = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            background = UiKit.roundedBg(activity, UiKit.Colors.SURFACE_MODAL, UiKit.Colors.STROKE_SUBTLE, 20)
            setPadding(dp(18), dp(18), dp(18), dp(14))
        }
        card.addView(TextView(activity).apply {
            text = "✨ 切换 AI 深度搜图方案"
            textSize = 17f
            setTextColor(UiKit.Colors.TEXT_PRIMARY)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(2), 0, dp(2), dp(4))
        })
        card.addView(TextView(activity).apply {
            text = "可在「设置 → AI 深度搜图方案」中新增或编辑自定义 API 与免费方案"
            textSize = 12f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
            setPadding(dp(2), 0, dp(2), dp(12))
        })

        var dlgRef: AlertDialog? = null
        for (p in profiles) {
            val selected = p.id == active.id
            val row = LinearLayout(activity).apply {
                orientation = LinearLayout.VERTICAL
                setPadding(dp(13), dp(10), dp(13), dp(10))
                background = UiKit.clickableBg(
                    activity,
                    if (selected) Color.parseColor("#1D1B3A") else UiKit.Colors.SURFACE_INSET,
                    UiKit.Colors.SURFACE_CARD_PRESSED,
                    if (selected) Color.parseColor("#818CF8") else UiKit.Colors.SEPARATOR,
                    12
                )
                UiKit.attachSpringPress(this, 0.98f)
                setOnClickListener {
                    UiKit.hapticTick(this)
                    Prefs.setActiveAiSearchProfileId(activity, p.id)
                    dlgRef?.dismiss()
                    Toast.makeText(activity, "✅ 已切换 AI 方案：${p.name}", Toast.LENGTH_SHORT).show()
                    afterPick?.invoke()
                }
            }
            row.addView(TextView(activity).apply {
                text = if (selected) "✓ ${p.name}" else p.name
                textSize = 14f
                setTextColor(if (selected) Color.WHITE else UiKit.Colors.TEXT_PRIMARY)
                setTypeface(typeface, android.graphics.Typeface.BOLD)
            })
            row.addView(TextView(activity).apply {
                text = p.subtitle()
                textSize = 11.5f
                setTextColor(if (selected) Color.parseColor("#C7D2FE") else UiKit.Colors.TEXT_SECONDARY)
                setPadding(0, dp(3), 0, 0)
            })
            card.addView(row, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { bottomMargin = dp(8) })
        }
        dlgRef = UiKit.showDarkCardDialog(activity, card, widthRatio = 0.88f)
    }

    private fun stopBrowserAiTicker() {
        browserAiTicker?.let { mainHandler.removeCallbacks(it) }
        browserAiTicker = null
    }

    private fun startBrowserAiTicker(profile: AiSearchProfile) {
        stopBrowserAiTicker()
        browserAiStartMs = System.currentTimeMillis()
        val eta = if (profile.isCustomApi()) "自定义 API 约 3~10 秒" else "免费通道约 15~35 秒"
        val tick = object : Runnable {
            override fun run() {
                if (!::browserAiBanner.isInitialized || browserAiBanner.visibility != View.VISIBLE || browserAiSpinner.visibility != View.VISIBLE) return
                val sec = ((System.currentTimeMillis() - browserAiStartMs) / 1000L).coerceAtLeast(0L)
                browserAiBodyTv.text = "正在理解抽象描述并精排图库 · 已思考 ${sec}s（$eta）"
                mainHandler.postDelayed(this, 1000L)
            }
        }
        browserAiTicker = tick
        tick.run()
    }

    private fun runAiDeepSearchInBrowser(query: String) {
        val url = Prefs.getServerUrl(activity)
        val tok = Prefs.getApiToken(activity)
        if (url.isBlank() || tok.isBlank()) return
        val cleanQ = query.trim()
        if (cleanQ.isEmpty()) return
        val profile = Prefs.getActiveAiSearchProfile(activity)
        if (profile.isCustomApi() && (profile.apiUrl.isBlank() || profile.apiKey.isBlank())) {
            Toast.makeText(activity, "当前方案「${profile.name}」未填 API 地址或密钥，请切换或前往设置填写", Toast.LENGTH_LONG).show()
            openAiProfileQuickPickerDialog { runAiDeepSearchInBrowser(cleanQ) }
            return
        }
        activeQuery = cleanQ
        isAiResultMode = true
        isLoadingPhotos = true
        hasMorePhotos = false
        val seq = ++aiSearchSeq
        val libId = activeLibrary?.id ?: ""
        val foldersSnap = selectedFolders.toList()
        if (isGlobalSearchMode) {
            browserTitle.text = "✨ AI 搜图：$cleanQ"
        }
        browserSubTitle.text = "✨ AI 深度搜图中..."
        if (::browserAiBtn.isInitialized) browserAiBtn.text = "✨ …"
        if (::browserAiBanner.isInitialized) {
            browserAiTitleTv.text = "✨ AI 正在思考 · ${profile.name}"
            browserAiSpinner.visibility = View.VISIBLE
            browserAiBanner.visibility = View.VISIBLE
            startBrowserAiTicker(profile)
        }
        if (photoItems.isEmpty()) {
            browserEmptyText.visibility = View.VISIBLE
            browserEmptyText.text = "✨ AI 正在理解「$cleanQ」并在图库中深度筛选..."
        }
        browserScrollDyAccum = 0
        if (browserChromeHidden) setBrowserChromeHidden(false, animate = true)

        Thread {
            try {
                val res = ApiClient.aiSearch(
                    serverUrl = url,
                    token = tok,
                    query = cleanQ,
                    profile = profile,
                    scope = "all",
                    folders = foldersSnap,
                    libraryId = libId,
                    limit = 24,
                )
                mainHandler.post {
                    if (seq != aiSearchSeq) return@post
                    stopBrowserAiTicker()
                    isLoadingPhotos = false
                    if (::browserAiBtn.isInitialized) browserAiBtn.text = "✨ AI"
                    photoItems.clear()
                    photoItems.addAll(res.items)
                    totalMatches = res.items.size
                    hasMorePhotos = false
                    val secText = if (res.latencyMs >= 1000) String.format("%.1fs", res.latencyMs / 1000.0) else "${res.latencyMs}ms"
                    val exp = res.explanation.ifBlank { res.intentSummary }.ifBlank { "已完成 AI 深度语义筛选" }
                    val fbTag = if (res.fallbackUsed) " · 扩词回退" else ""
                    browserSubTitle.text = "✨ AI 深搜 · 共 ${res.total} 项 ($secText)"
                    if (::browserAiBanner.isInitialized) {
                        browserAiSpinner.visibility = View.GONE
                        browserAiTitleTv.text = "✨ AI 理解 · ${res.profileName}$fbTag"
                        browserAiBodyTv.text = exp
                        browserAiBanner.visibility = View.VISIBLE
                    }
                    browserEmptyText.visibility = if (photoItems.isEmpty()) View.VISIBLE else View.GONE
                    browserEmptyText.text = "AI 深度搜图暂未找到匹配图片\n$exp"
                    photoAdapter.notifyDataSetChanged()
                    if (photoItems.isNotEmpty()) {
                        photoGridLm.scrollToPositionWithOffset(0, 0)
                    }
                }
            } catch (e: Exception) {
                mainHandler.post {
                    if (seq != aiSearchSeq) return@post
                    stopBrowserAiTicker()
                    isLoadingPhotos = false
                    if (::browserAiBtn.isInitialized) browserAiBtn.text = "✨ AI"
                    val err = e.message?.take(60) ?: "请求异常"
                    browserSubTitle.text = "❌ AI 搜图失败"
                    if (::browserAiBanner.isInitialized) {
                        browserAiSpinner.visibility = View.GONE
                        browserAiTitleTv.text = "❌ ${profile.name} 请求失败"
                        browserAiBodyTv.text = "$err（点右侧「切换方案」可换用其他方案）"
                        browserAiBanner.visibility = View.VISIBLE
                    }
                    Toast.makeText(activity, "AI 搜图失败：$err", Toast.LENGTH_LONG).show()
                }
            }
        }.start()
    }

    private fun currentSortOption(): SortOption {
        return sortOptions.firstOrNull { it.key == activeSort } ?: sortOptions.first()
    }

    private fun updateSortBtnUi() {
        if (!::browserSortBtn.isInitialized) return
        val opt = currentSortOption()
        browserSortBtn.text = "⇅ ${opt.shortLabel} ▾"
        if (activeSort == "latest") {
            browserSortBtn.setTextColor(Color.parseColor("#E2E8F0"))
            browserSortBtn.background = clickableBg(
                Color.parseColor("#1E293B"),
                Color.parseColor("#334155"),
                Color.parseColor("#334155"),
                18
            )
        } else {
            browserSortBtn.setTextColor(Color.WHITE)
            browserSortBtn.background = clickableBg(
                Color.parseColor("#1D4ED8"),
                Color.parseColor("#1E40AF"),
                Color.parseColor("#60A5FA"),
                18
            )
        }
    }

    private fun openSortPickerDialog() {
        val card = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            background = UiKit.roundedBg(activity, UiKit.Colors.SURFACE_MODAL, UiKit.Colors.STROKE_SUBTLE, 20)
            setPadding(dp(18), dp(18), dp(18), dp(14))
        }
        card.addView(TextView(activity).apply {
            text = "排序方式"
            textSize = 17.5f
            setTextColor(UiKit.Colors.TEXT_PRIMARY)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(2), 0, dp(2), dp(4))
        })
        card.addView(TextView(activity).apply {
            text = "排序与下方「收藏 / 视频 / GIF / 未打标」筛选相互独立，可自由组合"
            textSize = 12f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
            setPadding(dp(2), 0, dp(2), dp(12))
        })

        var dlgRef: AlertDialog? = null
        for (opt in sortOptions) {
            val selected = opt.key == activeSort
            val row = LinearLayout(activity).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                background = UiKit.clickableBg(
                    activity,
                    if (selected) Color.parseColor("#11233A") else UiKit.Colors.SURFACE_INSET,
                    UiKit.Colors.SURFACE_CARD_PRESSED,
                    if (selected) UiKit.Colors.BLUE else UiKit.Colors.SEPARATOR,
                    13
                )
                setPadding(dp(14), dp(11), dp(14), dp(11))
                UiKit.attachSpringPress(this, 0.98f)
                setOnClickListener {
                    UiKit.hapticTick(this)
                    dlgRef?.dismiss()
                    if (activeSort != opt.key) {
                        activeSort = opt.key
                        updateSortBtnUi()
                        loadPhotos(reset = true)
                        Toast.makeText(activity, "已切换排序：${opt.title}", Toast.LENGTH_SHORT).show()
                    }
                }
            }
            val txtCol = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
            txtCol.addView(TextView(activity).apply {
                text = opt.title
                textSize = 14f
                setTextColor(if (selected) Color.WHITE else UiKit.Colors.TEXT_PRIMARY)
                setTypeface(typeface, android.graphics.Typeface.BOLD)
            })
            txtCol.addView(TextView(activity).apply {
                text = opt.subtitle
                textSize = 11.5f
                setTextColor(if (selected) Color.parseColor("#93C5FD") else UiKit.Colors.TEXT_SECONDARY)
                setPadding(0, dp(2), 0, 0)
            })
            row.addView(txtCol, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
            if (selected) {
                row.addView(TextView(activity).apply {
                    text = "✓"
                    textSize = 16f
                    setTextColor(UiKit.Colors.BLUE)
                    setTypeface(typeface, android.graphics.Typeface.BOLD)
                    setPadding(dp(10), 0, 0, 0)
                })
            }
            card.addView(row, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { bottomMargin = dp(8) })
        }

        val cancelBtn = UiKit.createButton(activity, "取消", "#262A38", "#323748", "#3B4054", "#E5E5EA", 12) {
            dlgRef?.dismiss()
        }
        card.addView(cancelBtn, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, dp(42)
        ).apply { topMargin = dp(4) })

        dlgRef = UiKit.showDarkCardDialog(activity, card)
    }

    private fun renderSortFilterPills() {
        if (!::sortFilterRow.isInitialized) return
        sortFilterRow.removeAllViews()
        data class FilterPillSpec(val label: String, val filter: String)
        val specs = listOf(
            FilterPillSpec("全部", "all"),
            FilterPillSpec("⭐ 收藏", "starred"),
            FilterPillSpec("🎬 视频", "video"),
            FilterPillSpec("🎞️ GIF", "gif"),
            FilterPillSpec("🏷️ 未打标", "untagged"),
        )
        for (spec in specs) {
            val selected = activeFilter == spec.filter
            val tv = TextView(activity).apply {
                text = spec.label
                textSize = 12f
                setTextColor(if (selected) Color.WHITE else Color.parseColor("#CBD5E1"))
                setTypeface(typeface, if (selected) android.graphics.Typeface.BOLD else android.graphics.Typeface.NORMAL)
                setPadding(dp(11), dp(5), dp(11), dp(5))
                background = clickableBg(
                    if (selected) UiKit.Colors.BLUE else Color.parseColor("#182030"),
                    if (selected) UiKit.Colors.BLUE_PRESSED else Color.parseColor("#243045"),
                    if (selected) Color.parseColor("#60A5FA") else Color.parseColor("#2A364B"),
                    15
                )
                UiKit.attachSpringPress(this, 0.94f)
                setOnClickListener {
                    UiKit.hapticTick(this)
                    val nextFilter = if (selected && spec.filter != "all") "all" else spec.filter
                    if (activeFilter == nextFilter) return@setOnClickListener
                    activeFilter = nextFilter
                    renderSortFilterPills()
                    loadPhotos(reset = true)
                }
            }
            sortFilterRow.addView(
                tv,
                LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.WRAP_CONTENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT
                ).apply { rightMargin = dp(6) }
            )
        }
    }

    private fun closeBrowser() {
        stopBrowserAiTicker()
        if (::browserAiBanner.isInitialized) browserAiBanner.visibility = View.GONE
        exitMultiSelect()
        setBrowserChromeHidden(false, animate = false)
        albumsLayer.visibility = View.VISIBLE
        val w = (rootView.width.takeIf { it > 0 } ?: activity.resources.displayMetrics.widthPixels).toFloat()
        browserLayer.animate().cancel()
        browserLayer.animate()
            .translationX(w * 0.20f)
            .alpha(0f)
            .setDuration(180L)
            .setInterpolator(UiKit.APPLE_EASE_OUT)
            .withEndAction {
                browserLayer.visibility = View.GONE
                browserLayer.translationX = 0f
                browserLayer.alpha = 1f
                syncHostImmersiveState()
            }
            .start()
        onImmersiveChanged(false)
        clearSearchFocusAndHideKeyboard()
        refreshLibraries(silent = true)
    }

    private fun enterMultiSelect() {
        multiSelectMode = true
        selectedItems.clear()
        browserSelectBtn.text = "完成"
        setBrowserChromeHidden(false, animate = true)
        multiBar.visibility = View.VISIBLE
        syncHostImmersiveState()
        updateMultiBarUi()
        photoAdapter.notifyDataSetChanged()
    }

    private fun exitMultiSelect() {
        multiSelectMode = false
        selectedItems.clear()
        multiDeleteConfirmUntil = 0L
        browserSelectBtn.text = "多选"
        multiBar.visibility = View.GONE
        syncHostImmersiveState()
        photoAdapter.notifyDataSetChanged()
    }

    private fun updateMultiBarUi() {
        val n = selectedItems.size
        val totalSz = selectedItems.values.sumOf { it.sizeBytes.coerceAtLeast(0L) }
        val szStr = MediaDownloader.formatBytes(totalSz).let { if (it.isNotBlank()) " · 约 $it" else "" }
        multiCountTv.text = "已选择 $n 项$szStr"
        if (::multiDownloadBtn.isInitialized) {
            multiDownloadBtn.text = if (n > 0) "⬇️ 下载原图 ($n)" else "⬇️ 批量下载"
        }
        if (::multiShareBtn.isInitialized) {
            multiShareBtn.text = if (n > 0) "🔗 出外链 ($n)" else "🔗 批量出外链"
        }
        multiDeleteBtn.text = if (n > 0) "🗑️ 删除($n)" else "🗑️ 删除"
        multiDeleteBtn.setTextColor(Color.parseColor("#FCA5A5"))
        multiDeleteBtn.background = clickableBg(Color.parseColor("#32161B"), Color.parseColor("#4B1D24"), Color.parseColor("#991B1B"), 11)
    }

    private fun updateFolderBtnUi() {
        if (selectedFolders.isEmpty()) {
            browserFolderBtn.text = "📁 目录 ▾"
            browserFolderBtn.background = clickableBg(Color.parseColor("#1E293B"), Color.parseColor("#334155"), Color.parseColor("#334155"), 18)
        } else {
            browserFolderBtn.text = "📁 ${selectedFolders.size}目录 ▾"
            browserFolderBtn.background = clickableBg(Color.parseColor("#065F46"), Color.parseColor("#047857"), Color.parseColor("#34D399"), 18)
        }
    }

    private fun loadPhotos(reset: Boolean) {
        val url = Prefs.getServerUrl(activity)
        val tok = Prefs.getApiToken(activity)
        if (url.isBlank() || tok.isBlank()) return
        if (isLoadingPhotos && !reset) return
        if (isAiResultMode && !reset) return
        if (reset) {
            isAiResultMode = false
            aiSearchSeq++
            stopBrowserAiTicker()
            if (::browserAiBanner.isInitialized) browserAiBanner.visibility = View.GONE
            if (::browserAiBtn.isInitialized) browserAiBtn.text = "✨ AI"
        }
        isLoadingPhotos = true
        val offset = if (reset) 0 else photoItems.size
        val libId = activeLibrary?.id ?: ""
        val q = activeQuery
        val sortSnap = if (q.isNotBlank() && activeSort == "latest") "" else activeSort
        val filterSnap = activeFilter
        val foldersSnapshot = selectedFolders.toList()
        if (reset) {
            browserSubTitle.text = "正在加载..."
            browserScrollDyAccum = 0
            if (browserChromeHidden) {
                setBrowserChromeHidden(false, animate = true)
            }
        }
        ioPool.execute {
            try {
                // Inside a specific album, always pass scope="all" so family/private library shows all its photos!
                val scope = "all"
                val resp = ApiClient.search(
                    serverUrl = url,
                    token = tok,
                    query = q,
                    scope = scope,
                    limit = 60,
                    offset = offset,
                    folders = foldersSnapshot,
                    libraryId = libId,
                    sort = sortSnap,
                    filter = filterSnap,
                )
                mainHandler.post {
                    isLoadingPhotos = false
                    if (reset) {
                        photoItems.clear()
                    }
                    val existingIds = photoItems.mapTo(HashSet()) { "${it.libraryId}_${it.id}" }
                    for (it in resp.items) {
                        val k = "${it.libraryId}_${it.id}"
                        if (existingIds.add(k)) photoItems.add(it)
                    }
                    totalMatches = resp.total
                    hasMorePhotos = photoItems.size < resp.total && resp.items.isNotEmpty()
                    val sortNote = if (activeSort != "latest") " · ${currentSortOption().shortLabel}" else ""
                    val folderNote = if (foldersSnapshot.isNotEmpty()) " · ${foldersSnapshot.joinToString("/")}" else ""
                    browserSubTitle.text = "共 ${resp.total} 项 (${resp.latencyMs}ms)$sortNote$folderNote"
                    browserEmptyText.visibility = if (photoItems.isEmpty()) View.VISIBLE else View.GONE
                    browserEmptyText.text = when {
                        filterSnap != "all" -> "当前筛选条件下暂无图片，点「全部」可查看所有媒体"
                        q.isNotBlank() || foldersSnapshot.isNotEmpty() -> "未找到匹配的图片，试试换个关键词，或点右上角「✨ AI」用自然语言深度搜图"
                        else -> "这个图库目前还是空的\n可以在「我的 → 本地无损同步」上传或从其它图库复制过来"
                    }
                    photoAdapter.notifyDataSetChanged()
                    if (reset && photoItems.isNotEmpty()) {
                        photoGridLm.scrollToPositionWithOffset(0, 0)
                    }
                }
            } catch (e: Exception) {
                mainHandler.post {
                    isLoadingPhotos = false
                    browserSubTitle.text = "加载失败：${e.message}"
                }
            }
        }
    }

    private fun openFolderFilterDialog() {
        val url = Prefs.getServerUrl(activity)
        val tok = Prefs.getApiToken(activity)
        val libId = activeLibrary?.id ?: ""
        ioPool.execute {
            try {
                val folders = if (cachedFolders.isNotEmpty()) cachedFolders else ApiClient.fetchFolders(url, tok, "all", libId)
                cachedFolders = folders
                mainHandler.post {
                    if (folders.isEmpty()) {
                        Toast.makeText(activity, "当前图库暂无目录分类", Toast.LENGTH_SHORT).show()
                        return@post
                    }
                    val draft = LinkedHashSet(selectedFolders)
                    val card = LinearLayout(activity).apply {
                        orientation = LinearLayout.VERTICAL
                        background = UiKit.roundedBg(activity, UiKit.Colors.SURFACE_MODAL, UiKit.Colors.STROKE_SUBTLE, 20)
                        setPadding(dp(18), dp(18), dp(18), dp(16))
                    }
                    card.addView(TextView(activity).apply {
                        text = "限定目录筛选"
                        textSize = 17f
                        setTextColor(UiKit.Colors.TEXT_PRIMARY)
                        setTypeface(typeface, android.graphics.Typeface.BOLD)
                        setPadding(dp(2), 0, dp(2), dp(10))
                    })
                    val listCol = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
                    val scroll = ScrollView(activity).apply {
                        isVerticalScrollBarEnabled = false
                        addView(listCol)
                    }
                    var dlgRef: AlertDialog? = null

                    fun renderRows() {
                        listCol.removeAllViews()
                        for (f in folders) {
                            val checked = draft.contains(f.name)
                            val row = LinearLayout(activity).apply {
                                orientation = LinearLayout.HORIZONTAL
                                gravity = Gravity.CENTER_VERTICAL
                                background = UiKit.clickableBg(
                                    activity,
                                    if (checked) Color.parseColor("#11233A") else UiKit.Colors.SURFACE_INSET,
                                    UiKit.Colors.SURFACE_CARD_PRESSED,
                                    if (checked) UiKit.Colors.BLUE else UiKit.Colors.SEPARATOR,
                                    12
                                )
                                setPadding(dp(12), dp(10), dp(12), dp(10))
                                setOnClickListener {
                                    UiKit.hapticTick(this)
                                    if (draft.contains(f.name)) draft.remove(f.name) else draft.add(f.name)
                                    renderRows()
                                }
                            }
                            row.addView(TextView(activity).apply {
                                text = f.name
                                textSize = 14f
                                setTextColor(if (checked) Color.WHITE else Color.parseColor("#E5E5EA"))
                                setTypeface(typeface, if (checked) android.graphics.Typeface.BOLD else android.graphics.Typeface.NORMAL)
                                maxLines = 1
                                ellipsize = TextUtils.TruncateAt.END
                            }, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(8) })
                            row.addView(TextView(activity).apply {
                                text = "${f.count}张"
                                textSize = 12f
                                setTextColor(if (checked) UiKit.Colors.TEAL else UiKit.Colors.TEXT_SECONDARY)
                            }, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply { rightMargin = dp(10) })
                            row.addView(TextView(activity).apply {
                                text = if (checked) "✓" else ""
                                textSize = 12.5f
                                setTextColor(Color.WHITE)
                                setTypeface(typeface, android.graphics.Typeface.BOLD)
                                gravity = Gravity.CENTER
                                background = UiKit.roundedBg(
                                    activity,
                                    if (checked) UiKit.Colors.BLUE else Color.parseColor("#181B24"),
                                    if (checked) Color.parseColor("#5AC8FA") else Color.parseColor("#48484A"),
                                    11
                                )
                            }, LinearLayout.LayoutParams(dp(22), dp(22)))
                            listCol.addView(row, LinearLayout.LayoutParams(
                                LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
                            ).apply { bottomMargin = dp(7) })
                        }
                    }
                    renderRows()

                    val maxH = (activity.resources.displayMetrics.heightPixels * 0.45f).toInt().coerceAtLeast(dp(220))
                    card.addView(scroll, LinearLayout.LayoutParams(
                        LinearLayout.LayoutParams.MATCH_PARENT,
                        if (folders.size > 6) maxH else LinearLayout.LayoutParams.WRAP_CONTENT
                    ).apply { bottomMargin = dp(12) })

                    val btnRow = LinearLayout(activity).apply { orientation = LinearLayout.HORIZONTAL }
                    val resetBtn = UiKit.createButton(activity, "全部目录", "#232632", "#2F3342", "#35394A", "#E5E5EA", 12) {
                        selectedFolders.clear()
                        updateFolderBtnUi()
                        dlgRef?.dismiss()
                        loadPhotos(reset = true)
                    }
                    val okBtn = UiKit.createButton(activity, "确定筛选", "#0A84FF", "#0070E0", null, "#FFFFFF", 12) {
                        selectedFolders = draft
                        updateFolderBtnUi()
                        dlgRef?.dismiss()
                        loadPhotos(reset = true)
                    }
                    btnRow.addView(resetBtn, LinearLayout.LayoutParams(0, dp(44), 0.9f).apply { rightMargin = dp(10) })
                    btnRow.addView(okBtn, LinearLayout.LayoutParams(0, dp(44), 1.25f))
                    card.addView(btnRow)
                    dlgRef = UiKit.showDarkCardDialog(activity, card)
                }
            } catch (e: Exception) {
                mainHandler.post { Toast.makeText(activity, "获取目录失败：${e.message}", Toast.LENGTH_SHORT).show() }
            }
        }
    }

    private inner class PhotoGridAdapter : RecyclerView.Adapter<PhotoGridAdapter.PVH>() {
        inner class PVH(
            val box: FrameLayout,
            val img: ImageView,
            val starBadge: TextView,
            val mediaBadge: TextView,
            val checkMark: TextView,
            val scrim: View,
        ) : RecyclerView.ViewHolder(box)

        override fun onCreateViewHolder(parent: ViewGroup, viewType: Int): PVH {
            val screenW = activity.resources.displayMetrics.widthPixels
            val cellSize = ((screenW - dp(4)) / gridCols).coerceAtLeast(dp(64))
            val box = FrameLayout(parent.context).apply {
                layoutParams = RecyclerView.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    cellSize
                ).apply { setMargins(dp(1), dp(1), dp(1), dp(1)) }
                setBackgroundColor(Color.parseColor("#111827"))
            }
            val img = ImageView(parent.context).apply {
                scaleType = ImageView.ScaleType.CENTER_CROP
            }
            box.addView(img, FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT
            ))

            val scrim = View(parent.context).apply {
                setBackgroundColor(Color.parseColor("#550284C7"))
                visibility = View.GONE
            }
            box.addView(scrim, FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT
            ))

            val starBadge = TextView(parent.context).apply {
                text = "⭐"
                textSize = if (gridCols >= 4) 9.5f else 11f
                setPadding(dp(4), dp(1), dp(4), dp(1))
                background = roundedBg(Color.parseColor("#B30F172A"), Color.parseColor("#F59E0B"), 6)
                visibility = View.GONE
            }
            box.addView(starBadge, FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT,
                Gravity.TOP or Gravity.START
            ).apply { setMargins(dp(4), dp(4), 0, 0) })

            val mediaBadge = TextView(parent.context).apply {
                textSize = if (gridCols >= 4) 9f else 10.5f
                setTextColor(Color.WHITE)
                setTypeface(typeface, android.graphics.Typeface.BOLD)
                setPadding(dp(5), dp(1), dp(5), dp(1))
                visibility = View.GONE
            }
            box.addView(mediaBadge, FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT,
                Gravity.BOTTOM or Gravity.START
            ).apply { setMargins(dp(4), 0, 0, dp(4)) })

            val checkMark = TextView(parent.context).apply {
                textSize = 11.5f
                setTextColor(Color.WHITE)
                setTypeface(typeface, android.graphics.Typeface.BOLD)
                gravity = Gravity.CENTER
                visibility = View.GONE
            }
            box.addView(checkMark, FrameLayout.LayoutParams(
                dp(24), dp(24), Gravity.TOP or Gravity.END
            ).apply { setMargins(0, dp(5), dp(5), 0) })

            return PVH(box, img, starBadge, mediaBadge, checkMark, scrim)
        }

        override fun getItemCount(): Int = photoItems.size

        override fun onBindViewHolder(holder: PVH, position: Int) {
            val item = photoItems[position]
            val targetH = ((activity.resources.displayMetrics.widthPixels - dp(4)) / gridCols).coerceAtLeast(dp(64))
            if (holder.box.layoutParams.height != targetH) {
                holder.box.layoutParams = (holder.box.layoutParams as RecyclerView.LayoutParams).apply {
                    height = targetH
                }
            }
            holder.starBadge.visibility = if (item.starred) View.VISIBLE else View.GONE

            when (item.mediaKind) {
                "gif" -> {
                    holder.mediaBadge.text = "GIF"
                    holder.mediaBadge.background = roundedBg(Color.parseColor("#CC7C3AED"), 0, 4)
                    holder.mediaBadge.visibility = View.VISIBLE
                }
                "video" -> {
                    val d = item.formatDuration()
                    holder.mediaBadge.text = if (d.isNotBlank()) "▶ $d" else "▶ 视频"
                    holder.mediaBadge.background = roundedBg(Color.parseColor("#CC0F172A"), Color.parseColor("#38BDF8"), 4)
                    holder.mediaBadge.visibility = View.VISIBLE
                }
                else -> holder.mediaBadge.visibility = View.GONE
            }

            val isSel = selectedItems.containsKey(item.id)
            holder.checkMark.visibility = if (multiSelectMode) View.VISIBLE else View.GONE
            holder.scrim.visibility = if (multiSelectMode && isSel) View.VISIBLE else View.GONE
            if (multiSelectMode) {
                holder.checkMark.text = if (isSel) "✓" else ""
                holder.checkMark.background = roundedBg(
                    if (isSel) Color.parseColor("#0284C7") else Color.parseColor("#990F172A"),
                    if (isSel) Color.parseColor("#7DD3FC") else Color.parseColor("#E2E8F0"),
                    12
                )
            }

            val url = Prefs.getServerUrl(activity)
            val tok = Prefs.getApiToken(activity)
            bindThumbAsync(holder.img, url, tok, item.thumbUrl, "t_${item.id}")

            holder.box.setOnClickListener {
                val pos = holder.bindingAdapterPosition
                if (pos !in photoItems.indices) return@setOnClickListener
                if (multiSelectMode) {
                    val clicked = photoItems[pos]
                    if (selectedItems.containsKey(clicked.id)) selectedItems.remove(clicked.id)
                    else selectedItems[clicked.id] = clicked
                    updateMultiBarUi()
                    notifyItemChanged(pos)
                } else {
                    openViewer(pos)
                }
            }

            holder.box.setOnLongClickListener {
                val pos = holder.bindingAdapterPosition
                if (pos !in photoItems.indices) return@setOnLongClickListener true
                if (!multiSelectMode) {
                    enterMultiSelect()
                }
                val clicked = photoItems[pos]
                selectedItems[clicked.id] = clicked
                updateMultiBarUi()
                notifyDataSetChanged()
                true
            }
        }
    }

    // ==================== Layer 3: Full-Screen Immersive Viewer ====================

    private fun buildViewerLayer() {
        viewerLayer = FrameLayout(activity).apply {
            setBackgroundColor(Color.BLACK)
            visibility = View.GONE
            isFocusable = true
            isFocusableInTouchMode = true
        }

        viewerAdapter = ViewerPagerAdapter()
        viewerPager = RecyclerView(activity).apply {
            layoutManager = LinearLayoutManager(activity, RecyclerView.HORIZONTAL, false)
            adapter = viewerAdapter
            addOnScrollListener(object : RecyclerView.OnScrollListener() {
                private fun currentSnappedPos(rv: RecyclerView): Int {
                    val lm = rv.layoutManager as LinearLayoutManager
                    val snapView = viewerSnapHelper.findSnapView(lm)
                    return if (snapView != null) lm.getPosition(snapView) else lm.findFirstVisibleItemPosition()
                }

                override fun onScrolled(rv: RecyclerView, dx: Int, dy: Int) {
                    if (dx == 0) return
                    val pos = currentSnappedPos(rv)
                    if (pos in photoItems.indices && pos != viewerPosition) {
                        viewerPosition = pos
                        stopOtherVideos(pos)
                        updateViewerOverlay()
                    }
                }

                override fun onScrollStateChanged(rv: RecyclerView, newState: Int) {
                    if (newState == RecyclerView.SCROLL_STATE_DRAGGING) {
                        // Immediately pause any playing video as soon as user starts swiping away
                        MediaVideoPlayerView.pauseAllGlobal()
                        return
                    }
                    if (newState == RecyclerView.SCROLL_STATE_IDLE) {
                        val pos = currentSnappedPos(rv)
                        if (pos in photoItems.indices) {
                            viewerPosition = pos
                            stopOtherVideos(pos)
                            updateViewerOverlay()
                            activateVideoForPosition(pos)
                        }
                    }
                }
            })
        }
        viewerSnapHelper.attachToRecyclerView(viewerPager)
        viewerLayer.addView(viewerPager, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT
        ))

        // Top Overlay Bar
        viewerTopOverlay = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setBackgroundColor(Color.parseColor("#CC070B12"))
            setPadding(dp(8), dp(12), dp(12), dp(10))
        }
        val closeBtn = TextView(activity).apply {
            text = "‹ 返回"
            textSize = 15f
            setTextColor(UiKit.Colors.BLUE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(10), dp(8), dp(12), dp(8))
            UiKit.attachSpringPress(this, 0.92f)
            setOnClickListener {
                UiKit.hapticTick(this)
                closeViewer()
            }
        }
        viewerTitleTv = TextView(activity).apply {
            textSize = 14f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        viewerStarBtn = makePill("☆ 收藏", "#1E293B", "#CBD5E1", "#334155") { toggleStarForViewerItem() }
        val infoBtn = makePill("ⓘ 详情", "#1E293B", "#93C5FD", "#334155") { showCurrentItemInfo() }
        viewerTopOverlay.addView(closeBtn)
        viewerTopOverlay.addView(viewerTitleTv, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        viewerTopOverlay.addView(viewerStarBtn, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { rightMargin = dp(6) })
        viewerTopOverlay.addView(infoBtn)
        viewerLayer.addView(viewerTopOverlay, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.WRAP_CONTENT, Gravity.TOP
        ))

        // Bottom Action Bar (Two-Row Cupertino Dock: Hero Primary Actions + Clean Management Chips)
        viewerBottomOverlay = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(Color.parseColor("#EB0A0F1C"))
            setPadding(dp(12), dp(8), dp(12), dp(14))
        }
        viewerMetaTv = TextView(activity).apply {
            textSize = 12f
            setTextColor(Color.parseColor("#CBD5E1"))
            maxLines = 2
            ellipsize = TextUtils.TruncateAt.END
            setPadding(dp(4), 0, dp(4), dp(9))
        }
        viewerBottomOverlay.addView(viewerMetaTv)

        // Hero Row 1: Save Lossless Original + Global Image Host Link + Send to WeChat
        val heroRow = LinearLayout(activity).apply { orientation = LinearLayout.HORIZONTAL }
        viewerDownloadBtn = makeHeroActionChip("⬇️ 原图", "#0A84FF", "#0070E0", "#5AC8FA") {
            currentViewerItem()?.let { openDownloadAlbumPickerDialog(listOf(it)) }
        }
        val vPublicHost = makeHeroActionChip("🔗 图床外链", "#6366F1", "#4F46E5", "#A5B4FC") {
            currentViewerItem()?.let { openPublicShareDialog(listOf(it)) }
        }
        val vWeChat = makeHeroActionChip("📤 发微信", "#059669", "#047857", "#34D399") {
            currentViewerItem()?.let { sendItemToWeChat(it) }
        }
        heroRow.addView(viewerDownloadBtn, LinearLayout.LayoutParams(0, dp(44), 1f).apply { rightMargin = dp(7) })
        heroRow.addView(vPublicHost, LinearLayout.LayoutParams(0, dp(44), 1.08f).apply { rightMargin = dp(7) })
        heroRow.addView(vWeChat, LinearLayout.LayoutParams(0, dp(44), 1f))
        viewerBottomOverlay.addView(heroRow, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(7) })

        // Secondary Row 2: Tag / Copy / Move / Delete
        val actRow = LinearLayout(activity).apply { orientation = LinearLayout.HORIZONTAL }
        val vTag = makeSubtleActionChip("🏷️ 标签", "#221D3A", "#2E274F", "#6D28D9", "#DDD6FE") {
            currentViewerItem()?.let { showItemTagEditorDialog(it) }
        }
        val vCopy = makeSubtleActionChip("📋 复制", "#152236", "#1E3250", "#2563EB", "#BFDBFE") {
            currentViewerItem()?.let { openTransferTargetDialog("copy", listOf(it)) }
        }
        val vMove = makeSubtleActionChip("📦 移动", "#1B1E3B", "#272B54", "#4F46E5", "#C7D2FE") {
            currentViewerItem()?.let { openTransferTargetDialog("move", listOf(it)) }
        }
        viewerDeleteBtn = makeSubtleActionChip("🗑️ 删除", "#32161B", "#4B1D24", "#991B1B", "#FCA5A5") {
            val item = currentViewerItem() ?: return@makeSubtleActionChip
            if (!item.canDelete || item.libraryId.isBlank()) {
                Toast.makeText(activity, "只读共享项目无法删除", Toast.LENGTH_SHORT).show()
                return@makeSubtleActionChip
            }
            val now = System.currentTimeMillis()
            if (now > viewerDeleteConfirmUntil) {
                viewerDeleteConfirmUntil = now + 3500L
                viewerDeleteBtn.text = "确认删?"
                viewerDeleteBtn.setTextColor(Color.WHITE)
                viewerDeleteBtn.background = clickableBg(Color.parseColor("#DC2626"), Color.parseColor("#B91C1C"), Color.parseColor("#FCA5A5"), 11)
                Toast.makeText(activity, "再点一次移入回收站（保留30天，可随时恢复）", Toast.LENGTH_SHORT).show()
                mainHandler.postDelayed({
                    if (System.currentTimeMillis() >= viewerDeleteConfirmUntil) updateViewerOverlay()
                }, 3600L)
            } else {
                viewerDeleteConfirmUntil = 0L
                performSingleDeleteFromViewer(item)
            }
        }
        actRow.addView(vTag, LinearLayout.LayoutParams(0, dp(38), 1f).apply { rightMargin = dp(6) })
        actRow.addView(vCopy, LinearLayout.LayoutParams(0, dp(38), 1f).apply { rightMargin = dp(6) })
        actRow.addView(vMove, LinearLayout.LayoutParams(0, dp(38), 1f).apply { rightMargin = dp(6) })
        actRow.addView(viewerDeleteBtn, LinearLayout.LayoutParams(0, dp(38), 1f))
        viewerBottomOverlay.addView(actRow)

        viewerLayer.addView(viewerBottomOverlay, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.WRAP_CONTENT, Gravity.BOTTOM
        ))

        rootView.addView(viewerLayer, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT
        ))
    }

    private fun applyViewerDismissProgress(progress: Float) {
        val clamped = progress.coerceIn(0f, 1f)
        val bgAlpha = ((1f - clamped * 0.85f) * 255f).toInt().coerceIn(25, 255)
        viewerLayer.setBackgroundColor(Color.argb(bgAlpha, 0, 0, 0))
        val chromeAlpha = if (viewerChromeVisible) (1f - clamped * 1.4f).coerceIn(0f, 1f) else 0f
        viewerTopOverlay.alpha = chromeAlpha
        viewerBottomOverlay.alpha = chromeAlpha
    }

    private fun toggleViewerChrome() {
        viewerChromeVisible = !viewerChromeVisible
        val targetAlpha = if (viewerChromeVisible) 1f else 0f
        val targetVis = if (viewerChromeVisible) View.VISIBLE else View.GONE
        if (viewerChromeVisible) {
            viewerTopOverlay.visibility = View.VISIBLE
            viewerBottomOverlay.visibility = View.VISIBLE
        }
        viewerTopOverlay.animate().alpha(targetAlpha).setDuration(160).withEndAction {
            viewerTopOverlay.visibility = targetVis
        }.start()
        viewerBottomOverlay.animate().alpha(targetAlpha).setDuration(160).withEndAction {
            viewerBottomOverlay.visibility = targetVis
        }.start()
    }

    private fun currentViewerItem(): PictureItem? =
        if (viewerPosition in photoItems.indices) photoItems[viewerPosition] else null

    private fun openViewer(pos: Int) {
        if (pos !in photoItems.indices) return
        viewerPosition = pos
        viewerDeleteConfirmUntil = 0L
        viewerChromeVisible = true
        viewerLayer.setBackgroundColor(Color.BLACK)
        viewerTopOverlay.visibility = View.VISIBLE
        viewerBottomOverlay.visibility = View.VISIBLE
        viewerTopOverlay.alpha = 1f
        viewerBottomOverlay.alpha = 1f

        // Lock background search EditTexts non-focusable so returning from other apps NEVER pops up IME!
        setBackgroundSearchFocusable(false)
        clearSearchFocusAndHideKeyboard()

        stopAllVisibleVideos()
        viewerAdapter.notifyDataSetChanged()
        viewerPager.scrollToPosition(pos)
        viewerLayer.animate().cancel()
        viewerLayer.visibility = View.VISIBLE
        viewerLayer.alpha = 0f
        viewerLayer.scaleX = 0.94f
        viewerLayer.scaleY = 0.94f
        viewerLayer.animate()
            .alpha(1f)
            .scaleX(1f)
            .scaleY(1f)
            .setDuration(200L)
            .setInterpolator(UiKit.APPLE_EASE_OUT)
            .start()
        viewerLayer.requestFocus()
        hideKeyboard(viewerLayer)
        syncHostImmersiveState()
        updateViewerOverlay()
        viewerPager.post {
            if (viewerLayer.visibility == View.VISIBLE && viewerPosition == pos) {
                activateVideoForPosition(pos)
            }
        }
    }

    private fun closeViewer() {
        stopAllVisibleVideos()
        viewerLayer.animate().cancel()
        viewerLayer.animate()
            .alpha(0f)
            .scaleX(0.95f)
            .scaleY(0.95f)
            .setDuration(150L)
            .setInterpolator(UiKit.APPLE_EASE_OUT)
            .withEndAction {
                viewerLayer.visibility = View.GONE
                viewerLayer.alpha = 1f
                viewerLayer.scaleX = 1f
                viewerLayer.scaleY = 1f
                viewerLayer.setBackgroundColor(Color.BLACK)
                setBackgroundSearchFocusable(true)
                clearSearchFocusAndHideKeyboard()
                syncHostImmersiveState()
            }
            .start()
    }

    private fun updateViewerOverlay() {
        val item = currentViewerItem() ?: return
        viewerDeleteConfirmUntil = 0L
        val kindTag = when (item.mediaKind) {
            "gif" -> "[GIF] "
            "video" -> "[视频] "
            else -> ""
        }
        viewerTitleTv.text = "(${viewerPosition + 1}/${photoItems.size}) $kindTag${item.displayTitle()}"
        val sizeStr = item.formatSize().let { if (it.isNotBlank()) " · $it" else "" }
        val libStr = item.libraryName.ifBlank { activeLibrary?.name ?: "图库" }
        val dirStr = item.folder.ifBlank { "未分类" }
        val hintStr = if (item.mediaKind == "video") {
            "进度条拖动 / 倍速 / 静音 / 下滑退出"
        } else {
            "双指缩放 / 双击放大 / 下滑退出 / 左右切图"
        }
        viewerMetaTv.text = "图库：$libStr · 目录：$dirStr · ${item.ext.uppercase(Locale.US)}$sizeStr（$hintStr）"
        updateViewerStarBtnUi(item.starred)
        if (::viewerDownloadBtn.isInitialized) {
            viewerDownloadBtn.text = when (item.mediaKind) {
                "video" -> "⬇️ 原视频"
                "gif" -> "⬇️ 原 GIF"
                else -> "⬇️ 原图"
            }
        }
        viewerDeleteBtn.visibility = if (item.canDelete && item.libraryId.isNotBlank()) View.VISIBLE else View.GONE
        viewerDeleteBtn.text = "🗑️ 删除"
        viewerDeleteBtn.setTextColor(Color.parseColor("#FCA5A5"))
        viewerDeleteBtn.background = clickableBg(Color.parseColor("#32161B"), Color.parseColor("#4B1D24"), Color.parseColor("#991B1B"), 11)
    }

    private fun updateViewerStarBtnUi(starred: Boolean) {
        if (!::viewerStarBtn.isInitialized) return
        if (starred) {
            viewerStarBtn.text = "⭐ 已收藏"
            viewerStarBtn.setTextColor(Color.parseColor("#FDE68A"))
            viewerStarBtn.background = clickableBg(Color.parseColor("#78350F"), Color.parseColor("#92400E"), Color.parseColor("#F59E0B"), 18)
        } else {
            viewerStarBtn.text = "☆ 收藏"
            viewerStarBtn.setTextColor(Color.parseColor("#CBD5E1"))
            viewerStarBtn.background = clickableBg(Color.parseColor("#1E293B"), Color.parseColor("#334155"), Color.parseColor("#334155"), 18)
        }
    }

    private fun toggleStarForViewerItem() {
        val pos = viewerPosition
        if (pos !in photoItems.indices) return
        val item = photoItems[pos]
        if (item.libraryId.isBlank()) return
        val nextStar = !item.starred
        photoItems[pos] = item.copy(starred = nextStar)
        updateViewerStarBtnUi(nextStar)
        photoAdapter.notifyItemChanged(pos)

        val url = Prefs.getServerUrl(activity)
        val tok = Prefs.getApiToken(activity)
        ioPool.execute {
            val (ok, err) = try {
                ApiClient.setItemStarred(url, tok, item.libraryId, item.id, nextStar)
            } catch (e: Exception) {
                Pair(false, e.message ?: "网络异常")
            }
            mainHandler.post {
                if (ok) {
                    Toast.makeText(
                        activity,
                        if (nextStar) "⭐ 已收藏置顶（微信搜图优先展示）" else "已取消收藏",
                        Toast.LENGTH_SHORT
                    ).show()
                } else {
                    val curIdx = photoItems.indexOfFirst { it.id == item.id && it.libraryId == item.libraryId }
                    if (curIdx >= 0) {
                        photoItems[curIdx] = photoItems[curIdx].copy(starred = item.starred)
                        photoAdapter.notifyItemChanged(curIdx)
                        if (curIdx == viewerPosition) updateViewerStarBtnUi(item.starred)
                    }
                    Toast.makeText(activity, err.ifBlank { "收藏操作失败" }, Toast.LENGTH_SHORT).show()
                }
            }
        }
    }

    private fun showCurrentItemInfo() {
        val item = currentViewerItem() ?: return
        val rows = mutableListOf<Pair<String, String>>()
        rows.add("所属图库" to item.libraryName.ifBlank { activeLibrary?.name ?: "-" })
        rows.add("所在目录" to item.folder.ifBlank { "未分类" })
        if (item.origName.isNotBlank()) rows.add("原文件名" to item.origName)
        rows.add("格式类型" to "${item.ext.uppercase(Locale.US)}（${item.mediaKind}）")
        if (item.sizeBytes > 0L) rows.add("文件大小" to "${item.formatSize()}（原图无损）")
        rows.add("原件位置" to if (item.hotPresent) "⚡ 广州高速热盘（秒发）" else "☁️ Google云盘冷存（发图自动回源）")
        if (item.width > 0 && item.height > 0) rows.add("分辨率" to "${item.width} × ${item.height}")
        if (item.cap.isNotBlank()) rows.add("拍摄/入库" to item.cap)
        if (item.starred) rows.add("收藏置顶" to "⭐ 已收藏（搜索优先置顶）")
        if (item.sendCount > 0) rows.add("发图频次" to "已发送 ${item.sendCount} 次")
        if (item.userTags.isNotEmpty()) rows.add("人工标签" to item.userTags.joinToString(" · "))
        if (item.blockedTags.isNotEmpty()) rows.add("已屏蔽错词" to item.blockedTags.joinToString(" · "))
        if (item.summary.isNotBlank()) rows.add("图片摘要" to item.summary)
        UiKit.showInfoDialog(activity, "媒体详情", rows, buttonLabel = "完成")
    }

    private fun sendItemToWeChat(item: PictureItem) {
        val card = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            background = UiKit.roundedBg(activity, UiKit.Colors.SURFACE_MODAL, UiKit.Colors.STROKE_SUBTLE, 20)
            setPadding(dp(18), dp(16), dp(18), dp(16))
        }
        card.addView(TextView(activity).apply {
            text = "发送到微信（选择画质方式）"
            textSize = 17f
            setTextColor(UiKit.Colors.TEXT_PRIMARY)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
        })
        card.addView(TextView(activity).apply {
            text = "微信外部直接转发图片会强制压缩；如需发 100% 真原图，推荐使用前两种方式"
            textSize = 12f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
            setPadding(0, dp(4), 0, dp(12))
        })

        var dlgRef: AlertDialog? = null

        fun addSendOption(title: String, sub: String, bgHex: String, pressedHex: String, strokeHex: String, onClick: () -> Unit) {
            val box = LinearLayout(activity).apply {
                orientation = LinearLayout.VERTICAL
                background = UiKit.clickableBg(activity, Color.parseColor(bgHex), Color.parseColor(pressedHex), Color.parseColor(strokeHex), 14)
                setPadding(dp(14), dp(11), dp(14), dp(11))
                UiKit.attachSpringPress(this, 0.97f)
                setOnClickListener {
                    UiKit.hapticTick(this)
                    dlgRef?.dismiss()
                    onClick()
                }
            }
            box.addView(TextView(activity).apply {
                text = title
                textSize = 14f
                setTextColor(Color.WHITE)
                setTypeface(typeface, android.graphics.Typeface.BOLD)
            })
            box.addView(TextView(activity).apply {
                text = sub
                textSize = 11.5f
                setTextColor(Color.parseColor("#CBD5E1"))
                setPadding(0, dp(3), 0, 0)
            })
            card.addView(box, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { bottomMargin = dp(8) })
        }

        addSendOption(
            "⚡ 存相册发真原图（推荐 · 图片气泡不压缩）",
            "无损原图落入相册第一张（90秒自动清空）→ 微信「+ → 相册」勾选「原图」发出",
            "#065F46", "#047857", "#34D399"
        ) { performGalleryOriginalSend(item, mode = "gallery_bubble") }

        addSendOption(
            "📎 以原文件直接转发微信（100% 零压缩）",
            "直达微信选人界面，原字节无损发送，聊天里显示为高清文件卡片",
            "#1E3A5F", "#1D4ED8", "#38BDF8"
        ) { performGalleryOriginalSend(item, mode = "file_forward") }

        addSendOption(
            "📤 快捷转发图片给微信（微信会自动压缩）",
            "一键直达微信好友列表，适合快速发预览图",
            "#1E293B", "#334155", "#475569"
        ) { performGalleryOriginalSend(item, mode = "image_forward") }

        val cancelBtn = UiKit.createButton(activity, "取消", "#232632", "#2F3342", "#35394A", "#CBD5E1", 12) {
            dlgRef?.dismiss()
        }
        card.addView(cancelBtn, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, dp(42)
        ).apply { topMargin = dp(4) })

        dlgRef = UiKit.showDarkCardDialog(activity, card)
    }

    private fun performGalleryOriginalSend(item: PictureItem, mode: String) {
        val url = Prefs.getServerUrl(activity)
        val tok = Prefs.getApiToken(activity)
        val pullHint = if (!item.hotPresent) "☁️ 正在从 Google 云盘拉取 100% 无损原图..." else "正在准备 100% 无损原图..."
        Toast.makeText(activity, pullHint, Toast.LENGTH_SHORT).show()
        ioPool.execute {
            val file = ApiClient.ensureDiskFile(activity, url, tok, item.originalUrl, "share/orig_${item.id}.${item.ext}")
            if (file == null) {
                mainHandler.post { Toast.makeText(activity, "拉取原图失败，请检查网络", Toast.LENGTH_SHORT).show() }
                return@execute
            }
            if (mode == "gallery_bubble") {
                WeChatSender.cleanupExpiredTempGallery(activity)
                val saved = WeChatSender.saveToLatestGallery(
                    activity, file, item.id,
                    mimeType = item.mime, ext = item.ext, mediaKind = item.mediaKind
                )
                if (saved && item.libraryId.isNotBlank()) {
                    ApiClient.recordItemsSent(url, tok, listOf(item.libraryId to item.id))
                }
                mainHandler.post {
                    if (saved) {
                        if (item.mediaKind != "video") WeChatSender.copyImageUriToClipboard(activity, file)
                        val appCtx = activity.applicationContext
                        mainHandler.postDelayed({
                            ioPool.execute { WeChatSender.cleanupExpiredTempGallery(appCtx) }
                        }, WeChatSender.TEMP_GALLERY_TTL_MS + 2000L)
                        Toast.makeText(
                            activity,
                            "✅ 已存无损原图到相册首张！打开微信「+ → 相册」勾「原图」发（90秒自动清空）",
                            Toast.LENGTH_LONG
                        ).show()
                    } else {
                        Toast.makeText(activity, "保存相册失败，请检查相册权限", Toast.LENGTH_SHORT).show()
                    }
                }
                return@execute
            }
            mainHandler.post {
                val ok = if (mode == "file_forward") {
                    WeChatSender.shareMediaAsFileToWeChat(activity, file, preferWeChat = true)
                } else {
                    WeChatSender.shareMediaToWeChat(activity, listOf(file), listOf(item.mime), preferWeChat = true)
                }
                if (ok) {
                    if (item.libraryId.isNotBlank()) {
                        ioPool.execute { ApiClient.recordItemsSent(url, tok, listOf(item.libraryId to item.id)) }
                    }
                } else {
                    Toast.makeText(activity, "拉起微信分享失败", Toast.LENGTH_SHORT).show()
                }
            }
        }
    }

    private inner class ViewerPagerAdapter : RecyclerView.Adapter<ViewerPagerAdapter.VVH>() {
        inner class VVH(
            val container: FrameLayout,
            val img: InteractivePhotoView,
            val video: MediaVideoPlayerView,
            var animDrawable: Drawable? = null,
        ) : RecyclerView.ViewHolder(container)

        override fun onCreateViewHolder(parent: ViewGroup, viewType: Int): VVH {
            val box = FrameLayout(parent.context).apply {
                layoutParams = RecyclerView.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.MATCH_PARENT
                )
                setBackgroundColor(Color.TRANSPARENT)
            }
            val img = InteractivePhotoView(parent.context).apply {
                onSwipeDownDismiss = { closeViewer() }
                onDismissDragProgress = { p -> applyViewerDismissProgress(p) }
                onSingleTap = { toggleViewerChrome() }
            }
            val video = MediaVideoPlayerView(parent.context, bottomControlsOffsetDp = 120).apply {
                visibility = View.GONE
                onSwipeDownDismiss = { closeViewer() }
                onDismissDragProgress = { p -> applyViewerDismissProgress(p) }
            }
            box.addView(img, FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT
            ))
            box.addView(video, FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT
            ))
            return VVH(box, img, video)
        }

        override fun getItemCount(): Int = photoItems.size

        override fun onViewDetachedFromWindow(holder: VVH) {
            super.onViewDetachedFromWindow(holder)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                (holder.animDrawable as? AnimatedImageDrawable)?.stop()
            }
            holder.video.stopAndReset()
            holder.video.visibility = View.GONE
            holder.img.visibility = View.VISIBLE
        }

        override fun onViewRecycled(holder: VVH) {
            super.onViewRecycled(holder)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                (holder.animDrawable as? AnimatedImageDrawable)?.stop()
            }
            holder.animDrawable = null
            holder.video.stopAndReset()
            holder.video.visibility = View.GONE
            holder.img.visibility = View.VISIBLE
            holder.img.resetZoom()
        }

        override fun onBindViewHolder(holder: VVH, position: Int) {
            val item = photoItems[position]
            val url = Prefs.getServerUrl(activity)
            val tok = Prefs.getApiToken(activity)
            val bindTag = "v_${item.id}_${item.libraryId}"
            holder.img.tag = bindTag
            holder.img.resetZoom()
            holder.video.stopAndReset()
            holder.video.visibility = View.GONE
            holder.img.visibility = View.VISIBLE
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                (holder.animDrawable as? AnimatedImageDrawable)?.stop()
            }
            holder.animDrawable = null

            // Instant thumbnail placeholder while lossless original streams in
            ApiClient.getCachedBitmap("t_${item.id}")?.let { holder.img.setImageBitmap(it) }

            if (item.mediaKind == "video") {
                // Never auto-play inside onBindViewHolder (RecyclerView prefetches adjacent pages!).
                // Cover thumbnail stays crisp during swipe; playback starts ONLY when settled on this page.
                if (ApiClient.getCachedBitmap("t_${item.id}") == null && item.thumbUrl.isNotBlank()) {
                    thumbPool.execute {
                        val bmp = ApiClient.loadBitmap(activity, url, tok, item.thumbUrl, "t_${item.id}", "thumbs")
                        if (bmp != null) {
                            mainHandler.post {
                                if (holder.img.tag == bindTag && holder.img.visibility == View.VISIBLE) {
                                    holder.img.setImageBitmap(bmp)
                                }
                            }
                        }
                    }
                }
                return
            }

            if (item.mediaKind == "gif" && Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                thumbPool.execute {
                    val file = ApiClient.ensureDiskFile(activity, url, tok, item.originalUrl, "share/orig_${item.id}.${item.ext}")
                    if (file != null) {
                        val d = try { ImageDecoder.decodeDrawable(ImageDecoder.createSource(file)) } catch (_: Exception) { null }
                        mainHandler.post {
                            if (holder.img.tag != bindTag || d == null) return@post
                            holder.img.setImageDrawable(d)
                            if (d is AnimatedImageDrawable) {
                                holder.animDrawable = d
                                d.start()
                            }
                        }
                    }
                }
                return
            }

            // Full-screen preview uses always-hot 2048px compressed HD previewUrl (120Hz instant swipe);
            // Send to WeChat / Download ALWAYS uses 100% lossless originalUrl!
            thumbPool.execute {
                val previewTarget = item.previewUrl.ifBlank { item.originalUrl }
                val hd = ApiClient.loadBitmap(activity, url, tok, previewTarget, "p_${item.id}", "previews")
                if (hd != null) {
                    mainHandler.post {
                        if (holder.img.tag == bindTag) {
                            holder.img.setImageBitmap(hd)
                        }
                    }
                }
            }
        }
    }

    // ==================== Lossless Original Download (Custom Local Album / Folder Picker) ====================

    private fun openDownloadAlbumPickerDialog(items: List<PictureItem>) {
        if (items.isEmpty()) return
        val serverUrl = Prefs.getServerUrl(activity)
        val token = Prefs.getApiToken(activity)
        if (serverUrl.isBlank() || token.isBlank()) {
            Toast.makeText(activity, "请先配置并登录图库服务器", Toast.LENGTH_SHORT).show()
            return
        }

        var selectedRelPath = Prefs.getLastDownloadRelPath(activity)
        var allTargets = mutableListOf(
            LocalDownloadTarget(
                displayName = MediaDownloader.friendlyAlbumName(selectedRelPath),
                relativePath = selectedRelPath,
                itemCount = 0,
                isLastUsed = true,
                isDefault = selectedRelPath.equals(Prefs.DEFAULT_DOWNLOAD_REL_PATH, ignoreCase = true),
            )
        )
        var customRoot = "Pictures"

        val totalSize = items.sumOf { it.sizeBytes.coerceAtLeast(0L) }
        val sizeStr = MediaDownloader.formatBytes(totalSize)
        val hasCold = items.any { !it.hotPresent }
        val subtitleText = buildString {
            append(if (items.size == 1) "100% 无损原件" else "共 ${items.size} 项无损原件")
            if (sizeStr.isNotBlank()) append(" · 约 $sizeStr")
            if (hasCold) append(" · 含云盘冷归档原图将自动回源")
        }

        val card = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            background = UiKit.roundedBg(activity, UiKit.Colors.SURFACE_MODAL, UiKit.Colors.STROKE_SUBTLE, 20)
            setPadding(dp(18), dp(18), dp(18), dp(16))
        }

        // Header
        val hdrRow = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(2), 0, dp(2), dp(4))
        }
        hdrRow.addView(TextView(activity).apply {
            text = if (items.size == 1) "⬇️ 保存原图到本地" else "⬇️ 批量保存 ${items.size} 项原图"
            textSize = 17.5f
            setTextColor(UiKit.Colors.TEXT_PRIMARY)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(8) })

        val newFolderToggleBtn = TextView(activity).apply {
            text = "＋ 新建相册"
            textSize = 12f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(10), dp(5), dp(10), dp(5))
            background = UiKit.clickableBg(
                activity,
                Color.parseColor("#1D4ED8"),
                Color.parseColor("#1E40AF"),
                Color.parseColor("#60A5FA"),
                10
            )
            UiKit.attachSpringPress(this, 0.94f)
        }
        hdrRow.addView(newFolderToggleBtn)
        card.addView(hdrRow)

        card.addView(TextView(activity).apply {
            text = subtitleText
            textSize = 12f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
            setPadding(dp(2), 0, dp(2), dp(10))
        })

        // Expandable Inline Custom Folder Creator
        val creatorBox = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            background = UiKit.roundedBg(activity, UiKit.Colors.SURFACE_INSET, Color.parseColor("#3B82F6"), 13)
            setPadding(dp(12), dp(10), dp(12), dp(10))
            visibility = View.GONE
        }
        val rootSeg = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            background = UiKit.roundedBg(activity, Color.parseColor("#12151E"), UiKit.Colors.SEPARATOR, 10)
            setPadding(dp(3), dp(3), dp(3), dp(3))
        }
        val rootPicTab = TextView(activity).apply {
            text = "Pictures/（相册推荐）"
            textSize = 11.5f
            gravity = Gravity.CENTER
            setPadding(dp(6), dp(6), dp(6), dp(6))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
        }
        val rootDcimTab = TextView(activity).apply {
            text = "DCIM/（相机目录）"
            textSize = 11.5f
            gravity = Gravity.CENTER
            setPadding(dp(6), dp(6), dp(6), dp(6))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
        }
        rootSeg.addView(rootPicTab, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(3) })
        rootSeg.addView(rootDcimTab, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        creatorBox.addView(rootSeg, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(8) })

        fun renderRootTabs() {
            val isPic = customRoot == "Pictures"
            rootPicTab.setTextColor(if (isPic) Color.WHITE else UiKit.Colors.TEXT_SECONDARY)
            rootPicTab.background = if (isPic) UiKit.roundedBg(activity, UiKit.Colors.BLUE, Color.parseColor("#5AC8FA"), 8) else null
            rootDcimTab.setTextColor(if (!isPic) Color.WHITE else UiKit.Colors.TEXT_SECONDARY)
            rootDcimTab.background = if (!isPic) UiKit.roundedBg(activity, UiKit.Colors.BLUE, Color.parseColor("#5AC8FA"), 8) else null
        }
        rootPicTab.setOnClickListener { UiKit.hapticTick(it); customRoot = "Pictures"; renderRootTabs() }
        rootDcimTab.setOnClickListener { UiKit.hapticTick(it); customRoot = "DCIM"; renderRootTabs() }
        renderRootTabs()

        val createInputRow = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        val customNameEt = UiKit.createDarkInput(activity, "新相册名（如：大G参考）")
        val createConfirmBtn = TextView(activity).apply {
            text = "确定"
            textSize = 12.5f
            setTextColor(Color.WHITE)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            gravity = Gravity.CENTER
            setPadding(dp(12), dp(9), dp(12), dp(9))
            background = UiKit.clickableBg(activity, UiKit.Colors.GREEN, Color.parseColor("#1D8F4E"), 0, 10)
            UiKit.attachSpringPress(this, 0.94f)
        }
        createInputRow.addView(customNameEt, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(7) })
        createInputRow.addView(createConfirmBtn)
        creatorBox.addView(createInputRow)
        card.addView(creatorBox, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(10) })

        // Selected Destination Summary Pill
        val chosenSummaryTv = TextView(activity).apply {
            textSize = 12f
            setTextColor(Color.parseColor("#7DD3FC"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(10), dp(6), dp(10), dp(6))
            background = UiKit.roundedBg(activity, Color.parseColor("#0F233A"), Color.parseColor("#1D4ED8"), 10)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.MIDDLE
        }
        card.addView(chosenSummaryTv, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(10) })

        // Scrollable Local Albums List (bounded max height so action buttons never push off-screen!)
        val listScroll = ScrollView(activity).apply { isVerticalScrollBarEnabled = false }
        val listCol = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
        listScroll.addView(listCol)
        val listScrollLp = LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, dp(250)
        ).apply { bottomMargin = dp(12) }
        card.addView(listScroll, listScrollLp)

        fun updateChosenSummary() {
            val friendly = MediaDownloader.friendlyAlbumName(selectedRelPath)
            val leaf = selectedRelPath.substringAfterLast('/')
            chosenSummaryTv.text = if (friendly.equals(leaf, ignoreCase = true) || friendly.startsWith(leaf, ignoreCase = true)) {
                "📁 保存至：$selectedRelPath"
            } else {
                "📁 保存至：$friendly · $selectedRelPath"
            }
        }

        fun renderTargets() {
            updateChosenSummary()
            listCol.removeAllViews()
            for (t in allTargets) {
                val active = t.relativePath.equals(selectedRelPath, ignoreCase = true)
                val row = LinearLayout(activity).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER_VERTICAL
                    background = UiKit.clickableBg(
                        activity,
                        if (active) Color.parseColor("#11233A") else UiKit.Colors.SURFACE_INSET,
                        UiKit.Colors.SURFACE_CARD_PRESSED,
                        if (active) UiKit.Colors.BLUE else UiKit.Colors.SEPARATOR,
                        12
                    )
                    setPadding(dp(12), dp(10), dp(12), dp(10))
                    UiKit.attachSpringPress(this, 0.98f)
                    setOnClickListener {
                        UiKit.hapticTick(this)
                        selectedRelPath = t.relativePath
                        renderTargets()
                    }
                }

                val radio = TextView(activity).apply {
                    text = if (active) "✓" else ""
                    textSize = 12f
                    setTextColor(Color.WHITE)
                    setTypeface(typeface, android.graphics.Typeface.BOLD)
                    gravity = Gravity.CENTER
                    background = UiKit.roundedBg(
                        activity,
                        if (active) UiKit.Colors.BLUE else Color.TRANSPARENT,
                        if (active) Color.parseColor("#5AC8FA") else UiKit.Colors.TEXT_TERTIARY,
                        11
                    )
                }
                row.addView(radio, LinearLayout.LayoutParams(dp(22), dp(22)).apply { rightMargin = dp(10) })

                val infoCol = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
                val titleLine = LinearLayout(activity).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER_VERTICAL
                }
                titleLine.addView(TextView(activity).apply {
                    text = t.displayName
                    textSize = 13.5f
                    setTextColor(if (active) Color.WHITE else UiKit.Colors.TEXT_PRIMARY)
                    setTypeface(typeface, android.graphics.Typeface.BOLD)
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.END
                }, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(6) })

                val badgeSpec: Triple<String, String, String>? = when {
                    t.isLastUsed -> Triple("上次使用", "#172554", "#60A5FA")
                    t.isCustom -> Triple("自定义", "#2E1065", "#C4B5FD")
                    t.isDefault -> Triple("默认推荐", "#064E3B", "#6EE7B7")
                    else -> null
                }
                if (badgeSpec != null) {
                    titleLine.addView(TextView(activity).apply {
                        text = badgeSpec.first
                        textSize = 10f
                        setTextColor(Color.parseColor(badgeSpec.third))
                        setTypeface(typeface, android.graphics.Typeface.BOLD)
                        setPadding(dp(6), dp(2), dp(6), dp(2))
                        background = UiKit.roundedBg(activity, Color.parseColor(badgeSpec.second), Color.parseColor(badgeSpec.third), 7)
                    })
                }
                infoCol.addView(titleLine)

                val subStr = if (t.itemCount > 0) "${t.relativePath} · 已有 ${t.itemCount} 项" else t.relativePath
                infoCol.addView(TextView(activity).apply {
                    text = subStr
                    textSize = 11.5f
                    setTextColor(if (active) Color.parseColor("#93C5FD") else UiKit.Colors.TEXT_SECONDARY)
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.MIDDLE
                    setPadding(0, dp(2), 0, 0)
                })
                row.addView(infoCol, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))

                if (t.isCustom && !t.isDefault) {
                    val removeShortcutBtn = TextView(activity).apply {
                        text = "✕"
                        textSize = 12f
                        setTextColor(UiKit.Colors.TEXT_TERTIARY)
                        setPadding(dp(8), dp(6), dp(4), dp(6))
                        setOnClickListener {
                            UiKit.hapticTick(this)
                            Prefs.removeCustomDownloadDir(activity, t.relativePath)
                            allTargets.removeAll { it.relativePath.equals(t.relativePath, ignoreCase = true) }
                            if (selectedRelPath.equals(t.relativePath, ignoreCase = true)) {
                                selectedRelPath = allTargets.firstOrNull()?.relativePath ?: Prefs.DEFAULT_DOWNLOAD_REL_PATH
                            }
                            renderTargets()
                            Toast.makeText(activity, "已从列表移除快捷相册（不删除本地照片）", Toast.LENGTH_SHORT).show()
                        }
                    }
                    row.addView(removeShortcutBtn)
                }

                listCol.addView(row, LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
                ).apply { bottomMargin = dp(7) })
            }
            if (!LocalSyncManager.hasMediaPermissions(activity)) {
                listCol.addView(TextView(activity).apply {
                    text = "提示：开启相册读取权限后，可自动扫描并列出手机现有全部相册；当前也可直接保存或点右上角「＋ 新建相册」。"
                    textSize = 11f
                    setTextColor(UiKit.Colors.TEXT_TERTIARY)
                    setLineSpacing(dp(2).toFloat(), 1.0f)
                    setPadding(dp(4), dp(4), dp(4), dp(4))
                })
            }
        }
        renderTargets()

        newFolderToggleBtn.setOnClickListener {
            UiKit.hapticTick(it)
            val show = creatorBox.visibility != View.VISIBLE
            UiKit.setSectionExpanded(creatorBox, show, animate = true)
            newFolderToggleBtn.text = if (show) "收起新建" else "＋ 新建相册"
            listScrollLp.height = if (show) dp(175) else dp(250)
            listScroll.layoutParams = listScrollLp
            if (show) customNameEt.requestFocus() else hideKeyboard(customNameEt)
        }

        createConfirmBtn.setOnClickListener {
            UiKit.hapticTick(it)
            val raw = customNameEt.text.toString().trim()
            val normalized = MediaDownloader.normalizeTargetRelPath(raw, defaultRoot = customRoot)
            if (normalized.isBlank()) {
                Toast.makeText(activity, "请输入有效的相册或文件夹名称", Toast.LENGTH_SHORT).show()
                return@setOnClickListener
            }
            hideKeyboard(customNameEt)
            Prefs.addCustomDownloadDir(activity, normalized)
            selectedRelPath = normalized
            val existsIdx = allTargets.indexOfFirst { it.relativePath.equals(normalized, ignoreCase = true) }
            if (existsIdx < 0) {
                allTargets.add(
                    0,
                    LocalDownloadTarget(
                        displayName = MediaDownloader.friendlyAlbumName(normalized),
                        relativePath = normalized,
                        itemCount = 0,
                        isCustom = true,
                    )
                )
            }
            customNameEt.setText("")
            UiKit.setSectionExpanded(creatorBox, false, animate = true)
            newFolderToggleBtn.text = "＋ 新建相册"
            listScrollLp.height = dp(250)
            listScroll.layoutParams = listScrollLp
            renderTargets()
            listScroll.smoothScrollTo(0, 0)
            Toast.makeText(activity, "✅ 已选中新相册：${MediaDownloader.friendlyAlbumName(normalized)}", Toast.LENGTH_SHORT).show()
        }

        // Bottom Confirm Row
        var dlgRef: AlertDialog? = null
        val btnRow = LinearLayout(activity).apply { orientation = LinearLayout.HORIZONTAL }
        val cancelBtn = UiKit.createButton(activity, "取消", "#232632", "#2F3342", "#35394A", "#E5E5EA", 12) {
            dlgRef?.dismiss()
        }
        val saveBtn = UiKit.createButton(
            activity,
            if (items.size == 1) "⬇️ 立即保存原图" else "⬇️ 保存 ${items.size} 项原图",
            "#0A84FF", "#0070E0", "#5AC8FA", "#FFFFFF", 12
        ) {
            val chosenPath = selectedRelPath
            Prefs.setLastDownloadRelPath(activity, chosenPath)
            dlgRef?.dismiss()
            startDownloadWithProgressDialog(items, chosenPath)
        }
        btnRow.addView(cancelBtn, LinearLayout.LayoutParams(0, dp(44), 0.85f).apply { rightMargin = dp(10) })
        btnRow.addView(saveBtn, LinearLayout.LayoutParams(0, dp(44), 1.45f))
        card.addView(btnRow)

        dlgRef = UiKit.showDarkCardDialog(activity, card, widthRatio = 0.92f)

        // Scan real local phone albums asynchronously so modal pops open instantaneously!
        ioPool.execute {
            val scanned = MediaDownloader.discoverLocalAlbumTargets(activity)
            mainHandler.post {
                if (dlgRef?.isShowing != true) return@post
                allTargets = scanned.toMutableList()
                if (allTargets.none { it.relativePath.equals(selectedRelPath, ignoreCase = true) }) {
                    allTargets.add(
                        0,
                        LocalDownloadTarget(
                            displayName = MediaDownloader.friendlyAlbumName(selectedRelPath),
                            relativePath = selectedRelPath,
                            isCustom = true,
                        )
                    )
                }
                renderTargets()
            }
        }
    }

    private fun startDownloadWithProgressDialog(items: List<PictureItem>, targetRelPath: String) {
        val serverUrl = Prefs.getServerUrl(activity)
        val token = Prefs.getApiToken(activity)
        val cancelled = AtomicBoolean(false)
        val friendlyTarget = MediaDownloader.friendlyAlbumName(targetRelPath)

        val card = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            background = UiKit.roundedBg(activity, UiKit.Colors.SURFACE_MODAL, UiKit.Colors.STROKE_SUBTLE, 20)
            setPadding(dp(20), dp(20), dp(20), dp(18))
        }
        card.addView(TextView(activity).apply {
            text = if (items.size == 1) "⬇️ 正在下载无损原图" else "⬇️ 正在批量下载原图"
            textSize = 17f
            setTextColor(UiKit.Colors.TEXT_PRIMARY)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(0, 0, 0, dp(6))
        })
        card.addView(TextView(activity).apply {
            text = "📁 保存至：$friendlyTarget（$targetRelPath）"
            textSize = 12f
            setTextColor(Color.parseColor("#7DD3FC"))
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.MIDDLE
            setPadding(0, 0, 0, dp(12))
        })

        val statusTv = TextView(activity).apply {
            text = "正在连接服务器拉取第 1 / ${items.size} 项..."
            textSize = 13f
            setTextColor(Color.parseColor("#E2E8F0"))
            maxLines = 2
            ellipsize = TextUtils.TruncateAt.END
            setPadding(0, 0, 0, dp(10))
        }
        card.addView(statusTv)

        val progressBar = ProgressBar(activity, null, android.R.attr.progressBarStyleHorizontal).apply {
            max = 1000
            progress = 0
            isIndeterminate = items.size == 1 && items[0].sizeBytes <= 0L
            progressTintList = ColorStateList.valueOf(UiKit.Colors.BLUE)
            progressBackgroundTintList = ColorStateList.valueOf(Color.parseColor("#263044"))
        }
        card.addView(progressBar, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, dp(10)
        ).apply { bottomMargin = dp(8) })

        val detailTv = TextView(activity).apply {
            text = "准备中..."
            textSize = 11.5f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
            setPadding(0, 0, 0, dp(14))
        }
        card.addView(detailTv)

        var dlgRef: AlertDialog? = null
        val cancelBtn = UiKit.createButton(activity, "取消下载", "#25293A", "#353A50", "#475569", "#E5E5EA", 12) {
            cancelled.set(true)
            statusTv.text = "正在取消并清理临时文件..."
        }
        card.addView(cancelBtn, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, dp(42)))

        dlgRef = UiKit.showDarkCardDialog(activity, card, widthRatio = 0.88f, cancelable = false)

        Thread {
            var okCount = 0
            var failCount = 0
            var totalSavedBytes = 0L
            var lastSavedRel = targetRelPath
            var lastError = ""
            var lastSavedName = ""

            for ((idx, item) in items.withIndex()) {
                if (cancelled.get()) break
                val itemLabel = item.origName.ifBlank { item.displayTitle() }
                mainHandler.post {
                    statusTv.text = "第 ${idx + 1} / ${items.size} 项 · $itemLabel"
                    if (!item.hotPresent) {
                        detailTv.text = "正在从云盘无损回源拉取原图..."
                    }
                }
                var lastUiTick = 0L
                val res = MediaDownloader.downloadOriginalToAlbum(
                    ctx = activity,
                    serverUrl = serverUrl,
                    token = token,
                    item = item,
                    targetRelPath = targetRelPath,
                    onBytesProgress = { dl, tot ->
                        val now = System.currentTimeMillis()
                        if (now - lastUiTick >= 90L || (tot > 0L && dl >= tot)) {
                            lastUiTick = now
                            val frac = if (tot > 0L) (dl.toDouble() / tot.toDouble()).coerceIn(0.0, 1.0) else 0.5
                            val overall = ((idx.toDouble() + frac) / items.size.toDouble() * 1000.0).toInt().coerceIn(0, 1000)
                            val dlText = MediaDownloader.formatBytes(dl).ifBlank { "${dl}B" }
                            val totText = MediaDownloader.formatBytes(tot)
                            mainHandler.post {
                                progressBar.isIndeterminate = false
                                progressBar.progress = overall
                                detailTv.text = if (totText.isNotBlank()) {
                                    "$dlText / $totText · ${(overall / 10)}%"
                                } else {
                                    "已下载 $dlText · ${(overall / 10)}%"
                                }
                            }
                        }
                    },
                    isCancelled = { cancelled.get() },
                )
                if (res.cancelled) break
                if (res.ok) {
                    okCount++
                    totalSavedBytes += res.bytesWritten
                    if (res.savedRelPath.isNotBlank()) lastSavedRel = res.savedRelPath
                    lastSavedName = res.displayName
                } else {
                    failCount++
                    lastError = res.error
                }
            }

            mainHandler.post {
                try { dlgRef?.dismiss() } catch (_: Exception) {}
                val bytesLabel = MediaDownloader.formatBytes(totalSavedBytes)
                val savedAlbumLabel = MediaDownloader.friendlyAlbumName(lastSavedRel)
                when {
                    cancelled.get() -> {
                        val note = if (okCount > 0) "已取消，此前已完成 $okCount 项（存于 $savedAlbumLabel）" else "已取消下载"
                        Toast.makeText(activity, note, Toast.LENGTH_LONG).show()
                    }
                    failCount == 0 && okCount == 1 -> {
                        Toast.makeText(
                            activity,
                            "✅ 原图已保存到「$savedAlbumLabel」（$lastSavedName · $bytesLabel）",
                            Toast.LENGTH_LONG
                        ).show()
                    }
                    failCount == 0 && okCount > 1 -> {
                        Toast.makeText(
                            activity,
                            "✅ 已保存 $okCount 项原图到「$savedAlbumLabel」（共 $bytesLabel）",
                            Toast.LENGTH_LONG
                        ).show()
                        if (multiSelectMode) exitMultiSelect()
                    }
                    okCount > 0 && failCount > 0 -> {
                        UiKit.showInfoDialog(
                            ctx = activity,
                            title = "下载完成（部分失败）",
                            rows = listOf(
                                "成功保存" to "$okCount 项（共 $bytesLabel）",
                                "保存目录" to "$savedAlbumLabel（$lastSavedRel）",
                                "失败数量" to "$failCount 项",
                                "失败原因" to lastError.ifBlank { "网络或权限异常" },
                            ),
                            buttonLabel = "知道了",
                        )
                        if (multiSelectMode) exitMultiSelect()
                    }
                    else -> {
                        Toast.makeText(activity, "❌ 下载失败：${lastError.ifBlank { "未知错误" }}", Toast.LENGTH_LONG).show()
                    }
                }
            }
        }.start()
    }

    // ==================== Cross-Library Copy / Move + Delete ====================

    private fun openTransferTargetDialog(action: String, items: List<PictureItem>) {
        val url = Prefs.getServerUrl(activity)
        val tok = Prefs.getApiToken(activity)
        val isMove = action == "move"
        val curLibId = activeLibrary?.id ?: ""
        val writableLibs = libraries.filter { it.canUpload && it.id != curLibId }
        if (writableLibs.isEmpty()) {
            Toast.makeText(activity, "没有其他可选目标图库，请先新建一个图库", Toast.LENGTH_LONG).show()
            return
        }

        val chosen = LinkedHashSet<String>()
        if (isMove) chosen.add(writableLibs[0].id)
        val title = if (isMove) "移动 ${items.size} 项到图库" else "复制 ${items.size} 项到图库（可多选）"

        val card = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            background = UiKit.roundedBg(activity, UiKit.Colors.SURFACE_MODAL, UiKit.Colors.STROKE_SUBTLE, 20)
            setPadding(dp(18), dp(18), dp(18), dp(16))
        }
        card.addView(TextView(activity).apply {
            text = title
            textSize = 17f
            setTextColor(UiKit.Colors.TEXT_PRIMARY)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(2), 0, dp(2), dp(10))
        })

        val listCol = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
        fun renderTargets() {
            listCol.removeAllViews()
            for (lib in writableLibs) {
                val active = chosen.contains(lib.id)
                val row = LinearLayout(activity).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER_VERTICAL
                    background = UiKit.clickableBg(
                        activity,
                        if (active) Color.parseColor("#11233A") else UiKit.Colors.SURFACE_INSET,
                        UiKit.Colors.SURFACE_CARD_PRESSED,
                        if (active) UiKit.Colors.BLUE else UiKit.Colors.SEPARATOR,
                        12
                    )
                    setPadding(dp(12), dp(11), dp(12), dp(11))
                    setOnClickListener {
                        UiKit.hapticTick(this)
                        if (isMove) {
                            chosen.clear()
                            chosen.add(lib.id)
                        } else {
                            if (chosen.contains(lib.id)) chosen.remove(lib.id) else chosen.add(lib.id)
                        }
                        renderTargets()
                    }
                }
                row.addView(TextView(activity).apply {
                    text = lib.name
                    textSize = 14f
                    setTextColor(if (active) Color.WHITE else Color.parseColor("#E5E5EA"))
                    setTypeface(typeface, if (active) android.graphics.Typeface.BOLD else android.graphics.Typeface.NORMAL)
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.END
                }, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(8) })
                row.addView(TextView(activity).apply {
                    text = "${lib.itemCount}张"
                    textSize = 12f
                    setTextColor(if (active) UiKit.Colors.TEAL else UiKit.Colors.TEXT_SECONDARY)
                }, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply { rightMargin = dp(10) })
                row.addView(TextView(activity).apply {
                    text = if (active) "✓" else ""
                    textSize = 12.5f
                    setTextColor(Color.WHITE)
                    setTypeface(typeface, android.graphics.Typeface.BOLD)
                    gravity = Gravity.CENTER
                    background = UiKit.roundedBg(
                        activity,
                        if (active) UiKit.Colors.BLUE else Color.parseColor("#181B24"),
                        if (active) Color.parseColor("#5AC8FA") else Color.parseColor("#48484A"),
                        11
                    )
                }, LinearLayout.LayoutParams(dp(22), dp(22)))
                listCol.addView(row, LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
                ).apply { bottomMargin = dp(7) })
            }
        }
        renderTargets()
        card.addView(listCol, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(12) })

        var dlgRef: AlertDialog? = null
        val btnRow = LinearLayout(activity).apply { orientation = LinearLayout.HORIZONTAL }
        val cancelBtn = UiKit.createButton(activity, "取消", "#232632", "#2F3342", "#35394A", "#E5E5EA", 12) {
            dlgRef?.dismiss()
        }
        val confirmBtn = UiKit.createButton(activity, if (isMove) "确认移动" else "确认复制", "#0A84FF", "#0070E0", null, "#FFFFFF", 12) {
            if (chosen.isEmpty()) {
                Toast.makeText(activity, "请至少选择 1 个目标图库", Toast.LENGTH_SHORT).show()
                return@createButton
            }
            val targetIds = chosen.toList()
            val pairs = items.map { Pair(it.libraryId.ifBlank { curLibId }, it.id) }
            dlgRef?.dismiss()
            Toast.makeText(activity, if (isMove) "正在迁移 ${pairs.size} 项..." else "正在复制 ${pairs.size} 项...", Toast.LENGTH_SHORT).show()
            ioPool.execute {
                try {
                    val res = ApiClient.transferItems(url, tok, action, pairs, targetIds)
                    mainHandler.post {
                        val targetNames = res.targetNames.joinToString("、")
                        if (res.ok) {
                            val msg = if (isMove) {
                                "✅ 已移动 ${res.transferred} 项到「$targetNames」"
                            } else {
                                "✅ 已复制 ${res.transferred} 项到「$targetNames」"
                            }
                            Toast.makeText(activity, msg, Toast.LENGTH_SHORT).show()
                            if (isMove) {
                                val movedIds = items.mapTo(HashSet()) { it.id }
                                photoItems.removeAll { movedIds.contains(it.id) }
                                totalMatches = (totalMatches - res.transferred).coerceAtLeast(photoItems.size)
                                cachedFolders = emptyList()
                                photoAdapter.notifyDataSetChanged()
                                browserSubTitle.text = "共 ${totalMatches} 项"
                                browserEmptyText.visibility = if (photoItems.isEmpty()) View.VISIBLE else View.GONE
                                if (viewerLayer.visibility == View.VISIBLE) {
                                    if (photoItems.isEmpty()) {
                                        closeViewer()
                                    } else {
                                        viewerPosition = viewerPosition.coerceIn(0, photoItems.lastIndex)
                                        viewerAdapter.notifyDataSetChanged()
                                        viewerPager.scrollToPosition(viewerPosition)
                                        updateViewerOverlay()
                                    }
                                }
                            }
                            exitMultiSelect()
                            refreshLibraries(silent = true)
                            onDataMutated()
                        } else {
                            Toast.makeText(activity, "操作失败：${res.error}", Toast.LENGTH_LONG).show()
                        }
                    }
                } catch (e: Exception) {
                    mainHandler.post { Toast.makeText(activity, "操作失败：${e.message}", Toast.LENGTH_LONG).show() }
                }
            }
        }
        btnRow.addView(cancelBtn, LinearLayout.LayoutParams(0, dp(44), 0.9f).apply { rightMargin = dp(10) })
        btnRow.addView(confirmBtn, LinearLayout.LayoutParams(0, dp(44), 1.3f))
        card.addView(btnRow)
        dlgRef = UiKit.showDarkCardDialog(activity, card)
    }

    private fun performBatchDelete(targets: List<PictureItem>) {
        val url = Prefs.getServerUrl(activity)
        val tok = Prefs.getApiToken(activity)
        val pairs = targets.map { Pair(it.libraryId, it.id) }
        Toast.makeText(activity, "正在移入回收站...", Toast.LENGTH_SHORT).show()
        ioPool.execute {
            try {
                val (cnt, err) = ApiClient.deleteItemsBatch(url, tok, pairs)
                mainHandler.post {
                    if (cnt > 0) {
                        val rm = targets.mapTo(HashSet()) { it.id }
                        photoItems.removeAll { rm.contains(it.id) }
                        totalMatches = (totalMatches - cnt).coerceAtLeast(photoItems.size)
                        cachedFolders = emptyList()
                        exitMultiSelect()
                        browserSubTitle.text = "共 ${totalMatches} 项"
                        browserEmptyText.visibility = if (photoItems.isEmpty()) View.VISIBLE else View.GONE
                        Toast.makeText(activity, "✅ 已移入回收站（$cnt 项 · 保留30天）", Toast.LENGTH_SHORT).show()
                        refreshLibraries(silent = true)
                        onDataMutated()
                    } else {
                        Toast.makeText(activity, "删除失败：$err", Toast.LENGTH_LONG).show()
                    }
                }
            } catch (e: Exception) {
                mainHandler.post { Toast.makeText(activity, "删除失败：${e.message}", Toast.LENGTH_LONG).show() }
            }
        }
    }

    private fun performSingleDeleteFromViewer(item: PictureItem) {
        val url = Prefs.getServerUrl(activity)
        val tok = Prefs.getApiToken(activity)
        viewerDeleteBtn.text = "删除中..."
        ioPool.execute {
            try {
                ApiClient.deleteSingleItem(url, tok, item.libraryId, item.id)
                mainHandler.post {
                    val idx = photoItems.indexOfFirst { it.id == item.id && it.libraryId == item.libraryId }
                    if (idx >= 0) photoItems.removeAt(idx)
                    totalMatches = (totalMatches - 1).coerceAtLeast(photoItems.size)
                    cachedFolders = emptyList()
                    photoAdapter.notifyDataSetChanged()
                    browserSubTitle.text = "共 ${totalMatches} 项"
                    browserEmptyText.visibility = if (photoItems.isEmpty()) View.VISIBLE else View.GONE
                    Toast.makeText(activity, "✅ 已移入回收站（保留30天，可随时恢复）", Toast.LENGTH_SHORT).show()
                    if (photoItems.isEmpty()) {
                        closeViewer()
                    } else {
                        stopAllVisibleVideos()
                        viewerPosition = viewerPosition.coerceIn(0, photoItems.lastIndex)
                        viewerAdapter.notifyDataSetChanged()
                        viewerPager.scrollToPosition(viewerPosition)
                        updateViewerOverlay()
                        val nextPos = viewerPosition
                        viewerPager.post {
                            if (viewerLayer.visibility == View.VISIBLE && viewerPosition == nextPos) {
                                activateVideoForPosition(nextPos)
                            }
                        }
                    }
                    refreshLibraries(silent = true)
                    onDataMutated()
                }
            } catch (e: Exception) {
                mainHandler.post {
                    updateViewerOverlay()
                    Toast.makeText(activity, "删除失败：${e.message}", Toast.LENGTH_LONG).show()
                }
            }
        }
    }

    // ==================== Stage 2: Tag Profiles, Manual/Batch Tag Editor & Quick-Tag Chips ====================

    private val tagProfileCodes = listOf("car_mod", "meme", "universal", "manual_only")
    private val tagProfileLabels = listOf("豪车改装", "表情包", "通用", "仅手动")

    private fun tagProfileShortLabel(profile: String): String = when (profile) {
        "car_mod" -> "豪车模板"
        "meme" -> "表情模板"
        "manual_only" -> "仅手动"
        else -> "通用模板"
    }

    private fun tagProfileIndex(profile: String): Int {
        val idx = tagProfileCodes.indexOf(profile)
        return if (idx >= 0) idx else 2
    }

    private fun parseTagsInput(raw: String): List<String> {
        return raw.split(',', '，', '、', ';', '；', ' ', '\n', '\t')
            .map { it.trim() }
            .filter { it.isNotEmpty() }
            .distinct()
    }

    private fun populateWrappingChips(
        container: LinearLayout,
        chips: List<View>,
        emptyHint: String,
        maxPerRowChars: Int = 18,
    ) {
        container.removeAllViews()
        if (chips.isEmpty()) {
            container.addView(TextView(activity).apply {
                text = emptyHint
                textSize = 12f
                setTextColor(UiKit.Colors.TEXT_TERTIARY)
                setPadding(dp(2), dp(4), dp(2), dp(4))
            })
            return
        }
        var row = LinearLayout(activity).apply { orientation = LinearLayout.HORIZONTAL }
        var rowChars = 0
        for (v in chips) {
            val labelLen = ((v as? TextView)?.text?.length ?: 4).coerceAtLeast(3) + 2
            if (row.childCount > 0 && rowChars + labelLen > maxPerRowChars) {
                container.addView(row, LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
                ).apply { bottomMargin = dp(6) })
                row = LinearLayout(activity).apply { orientation = LinearLayout.HORIZONTAL }
                rowChars = 0
            }
            row.addView(v, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { rightMargin = dp(6) })
            rowChars += labelLen
        }
        if (row.childCount > 0) {
            container.addView(row)
        }
    }

    private fun makeTagChipView(
        label: String,
        bgHex: String,
        strokeHex: String,
        textHex: String,
        strikethrough: Boolean = false,
        onClick: () -> Unit,
        onLongClick: (() -> Unit)? = null,
    ): TextView {
        return TextView(activity).apply {
            text = label
            textSize = 12.5f
            setTextColor(Color.parseColor(textHex))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            if (strikethrough) {
                paintFlags = paintFlags or android.graphics.Paint.STRIKE_THRU_TEXT_FLAG
            }
            setPadding(dp(11), dp(6), dp(11), dp(6))
            background = UiKit.roundedBg(activity, Color.parseColor(bgHex), Color.parseColor(strokeHex), 16)
            UiKit.attachSpringPress(this, 0.94f)
            setOnClickListener {
                UiKit.hapticTick(this)
                onClick()
            }
            if (onLongClick != null) {
                setOnLongClickListener {
                    UiKit.hapticSelect(this)
                    onLongClick()
                    true
                }
            }
        }
    }

    private fun showItemTagEditorDialog(item: PictureItem) {
        val url = Prefs.getServerUrl(activity)
        val tok = Prefs.getApiToken(activity)
        val libId = item.libraryId.ifBlank { activeLibrary?.id ?: "" }
        if (url.isBlank() || tok.isBlank() || libId.isBlank()) {
            Toast.makeText(activity, "缺少图库信息，无法编辑标签", Toast.LENGTH_SHORT).show()
            return
        }

        val workingUserTags = LinkedHashSet(item.userTags)
        val workingBlocked = LinkedHashSet(item.blockedTags)
        val bareExtNoise = setOf("jpg", "jpeg", "png", "webp", "heic", "heif", "bmp", "gif", "mp4", "mov", "mkv", "webm")
        val rawAiTags = LinkedHashSet<String>().apply {
            for (v in listOf(item.brand, item.model, item.year, item.kit, item.color)) {
                val t = v.trim()
                if (t.isNotBlank() && t != "未知") add(t)
            }
            for (p in item.parts) {
                val t = p.trim()
                if (t.isNotBlank() && t.lowercase(Locale.US) !in bareExtNoise) add(t)
            }
            for (a in item.aliases) {
                val t = a.trim()
                if (t.isNotBlank() && t.lowercase(Locale.US) !in bareExtNoise) add(t)
            }
            for (b in item.blockedTags) {
                val t = b.trim()
                if (t.isNotBlank()) add(t)
            }
        }
        var quickTags: List<QuickTagItem> = emptyList()

        val modal = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            background = UiKit.roundedBg(activity, UiKit.Colors.SURFACE_MODAL, UiKit.Colors.STROKE_SUBTLE, 20)
            setPadding(dp(18), dp(16), dp(18), dp(16))
        }
        modal.addView(TextView(activity).apply {
            text = "🏷️ 编辑标签"
            textSize = 17f
            setTextColor(UiKit.Colors.TEXT_PRIMARY)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
        })
        modal.addView(TextView(activity).apply {
            text = "人工标签搜索权重最高，AI 重跑永不覆盖；轻点 AI 标签可屏蔽错词"
            textSize = 11.5f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
            setPadding(0, dp(3), 0, dp(10))
        })

        val scroll = ScrollView(activity).apply {
            isVerticalScrollBarEnabled = false
        }
        val body = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
        scroll.addView(body)

        // Section 1: User tags
        body.addView(TextView(activity).apply {
            text = "人工标签（点 × 移除）"
            textSize = 12.5f
            setTextColor(Color.parseColor("#93C5FD"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(0, dp(2), 0, dp(6))
        })
        val userChipsBox = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
        body.addView(userChipsBox, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(8) })

        val addRow = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        val tagInput = UiKit.createDarkInput(activity, "输入标签（空格/逗号可填多个）")
        val addBtn = UiKit.createButton(activity, "+添加", "#0A84FF", "#0070E0", null, "#FFFFFF", 10) {}
        val saveQuickBtn = UiKit.createButton(activity, "⭐常用", "#232632", "#2F3342", "#3A3F52", "#FCD34D", 10) {}
        addRow.addView(tagInput, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(6) })
        addRow.addView(addBtn, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, dp(40)).apply { rightMargin = dp(5) })
        addRow.addView(saveQuickBtn, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, dp(40)))
        body.addView(addRow, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(12) })

        // Section 2: Quick-tag chips
        body.addView(TextView(activity).apply {
            text = "⭐ 常用快捷标签（轻点贴标 · 长按删常用）"
            textSize = 12.5f
            setTextColor(Color.parseColor("#FCD34D"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(0, dp(2), 0, dp(6))
        })
        val quickChipsBox = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
        body.addView(quickChipsBox, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(12) })

        // Section 3: AI tags (tap to block)
        body.addView(TextView(activity).apply {
            text = "🤖 AI 识别标签（轻点屏蔽错词）"
            textSize = 12.5f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(0, dp(2), 0, dp(6))
        })
        val aiChipsBox = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
        body.addView(aiChipsBox, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(10) })

        // Section 4: Blocked tags (tap to restore)
        val blockedHdr = TextView(activity).apply {
            text = "🚫 已屏蔽错词（轻点撤销屏蔽）"
            textSize = 12.5f
            setTextColor(Color.parseColor("#FCA5A5"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(0, dp(2), 0, dp(6))
        }
        val blockedChipsBox = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
        body.addView(blockedHdr)
        body.addView(blockedChipsBox, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(12) })

        // Section 5: Summary edit
        body.addView(TextView(activity).apply {
            text = "一句话摘要（可选修改）"
            textSize = 12.5f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(0, dp(2), 0, dp(6))
        })
        val summaryInput = UiKit.createDarkInput(activity, "输入便于搜索的中文描述", item.summary)
        body.addView(summaryInput, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(6) })

        fun renderAllChips() {
            val uViews = workingUserTags.map { t ->
                makeTagChipView("$t  ×", "#123055", "#0A84FF", "#E0F2FE", onClick = {
                    workingUserTags.remove(t)
                    renderAllChips()
                })
            }
            populateWrappingChips(userChipsBox, uViews, "暂无人工标签，输入或点下方快捷胶囊即可添加")

            val qViews = quickTags.map { qt ->
                val active = workingUserTags.contains(qt.tag)
                makeTagChipView(
                    label = if (active) "✓ ${qt.tag}" else "+ ${qt.tag}",
                    bgHex = if (active) "#164E63" else "#1C212E",
                    strokeHex = if (active) "#38BDF8" else "#334155",
                    textHex = if (active) "#E0F2FE" else "#CBD5E1",
                    onClick = {
                        if (active) workingUserTags.remove(qt.tag) else workingUserTags.add(qt.tag)
                        renderAllChips()
                    },
                    onLongClick = {
                        UiKit.showConfirmDialog(
                            activity,
                            "删除常用标签",
                            "确定从快捷词库中删除「${qt.tag}」吗？（不会影响已贴在图片上的标签）",
                            confirmLabel = "删除",
                            destructive = true,
                        ) {
                            ioPool.execute {
                                val next = ApiClient.deleteQuickTag(url, tok, qt.tag)
                                if (next != null) {
                                    mainHandler.post {
                                        quickTags = next
                                        renderAllChips()
                                    }
                                }
                            }
                        }
                    }
                )
            }
            populateWrappingChips(quickChipsBox, qViews, "还没有常用快捷标签，输入词点「⭐常用」即可沉淀")

            val activeAi = rawAiTags.filter { !workingBlocked.contains(it) }.take(18)
            val aiViews = activeAi.map { t ->
                makeTagChipView(t, "#181C26", "#2C3244", "#CBD5E1", onClick = {
                    workingBlocked.add(t)
                    renderAllChips()
                })
            }
            populateWrappingChips(aiChipsBox, aiViews, "暂无 AI 标签（视频仅支持人工打标）")

            blockedHdr.visibility = if (workingBlocked.isEmpty()) View.GONE else View.VISIBLE
            blockedChipsBox.visibility = if (workingBlocked.isEmpty()) View.GONE else View.VISIBLE
            val blkViews = workingBlocked.map { t ->
                makeTagChipView("$t  ↺", "#3B151B", "#EF4444", "#FECACA", strikethrough = true, onClick = {
                    workingBlocked.remove(t)
                    renderAllChips()
                })
            }
            populateWrappingChips(blockedChipsBox, blkViews, "")
        }

        addBtn.setOnClickListener {
            UiKit.hapticTick(addBtn)
            val parsed = parseTagsInput(tagInput.text.toString())
            if (parsed.isEmpty()) {
                Toast.makeText(activity, "请输入标签词", Toast.LENGTH_SHORT).show()
                return@setOnClickListener
            }
            for (t in parsed) {
                workingUserTags.add(t)
                workingBlocked.remove(t)
            }
            tagInput.setText("")
            renderAllChips()
        }

        saveQuickBtn.setOnClickListener {
            UiKit.hapticTick(saveQuickBtn)
            val parsed = parseTagsInput(tagInput.text.toString())
            if (parsed.isEmpty()) {
                Toast.makeText(activity, "请先在输入框填写要存为常用的词", Toast.LENGTH_SHORT).show()
                return@setOnClickListener
            }
            for (t in parsed) {
                workingUserTags.add(t)
                workingBlocked.remove(t)
            }
            tagInput.setText("")
            renderAllChips()
            ioPool.execute {
                var latest: List<QuickTagItem>? = null
                for (t in parsed) {
                    latest = ApiClient.addQuickTag(url, tok, t) ?: latest
                }
                mainHandler.post {
                    if (latest != null) {
                        quickTags = latest
                        renderAllChips()
                        Toast.makeText(activity, "⭐ 已加入常用快捷词库", Toast.LENGTH_SHORT).show()
                    }
                }
            }
        }

        renderAllChips()
        ioPool.execute {
            val loaded = ApiClient.listQuickTags(url, tok)
            mainHandler.post {
                quickTags = loaded
                renderAllChips()
            }
        }

        val maxScrollH = (activity.resources.displayMetrics.heightPixels * 0.56f).toInt()
        modal.addView(scroll, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, maxScrollH
        ).apply { bottomMargin = dp(12) })

        var dlgRef: AlertDialog? = null
        val btnRow = LinearLayout(activity).apply { orientation = LinearLayout.HORIZONTAL }
        val cancelBtn = UiKit.createButton(activity, "取消", "#232632", "#2F3342", "#35394A", "#E5E5EA", 12) {
            dlgRef?.dismiss()
        }
        val saveBtn = UiKit.createButton(activity, "保存标签", "#0A84FF", "#0070E0", null, "#FFFFFF", 12) {
            // Also include any unsubmitted text left in tagInput
            for (t in parseTagsInput(tagInput.text.toString())) {
                workingUserTags.add(t)
                workingBlocked.remove(t)
            }
            val newSummary = summaryInput.text.toString().trim()
            dlgRef?.dismiss()
            ioPool.execute {
                val res = ApiClient.updateItemTags(
                    serverUrl = url,
                    token = tok,
                    libraryId = libId,
                    itemId = item.id,
                    userTags = workingUserTags.toList(),
                    blockedTags = workingBlocked.toList(),
                    summary = newSummary,
                )
                mainHandler.post {
                    if (res.ok) {
                        val idx = photoItems.indexOfFirst { it.id == item.id && it.libraryId == item.libraryId }
                        if (idx >= 0) {
                            photoItems[idx] = photoItems[idx].copy(
                                userTags = res.userTags,
                                blockedTags = res.blockedTags,
                                parts = if (res.parts.isNotEmpty()) res.parts else photoItems[idx].parts,
                                aliases = res.aliases,
                                summary = res.summary.ifBlank { newSummary },
                            )
                        }
                        updateViewerOverlay()
                        photoAdapter.notifyDataSetChanged()
                        onDataMutated()
                        Toast.makeText(activity, "✅ 标签已保存，搜索立即生效", Toast.LENGTH_SHORT).show()
                    } else {
                        Toast.makeText(activity, "保存失败：${res.error}", Toast.LENGTH_LONG).show()
                    }
                }
            }
        }
        btnRow.addView(cancelBtn, LinearLayout.LayoutParams(0, dp(44), 0.9f).apply { rightMargin = dp(10) })
        btnRow.addView(saveBtn, LinearLayout.LayoutParams(0, dp(44), 1.3f))
        modal.addView(btnRow)

        dlgRef = UiKit.showDarkCardDialog(activity, modal)
    }

    private fun showBatchTagDialog(items: List<PictureItem>) {
        val url = Prefs.getServerUrl(activity)
        val tok = Prefs.getApiToken(activity)
        val targets = items.mapNotNull { it ->
            val lid = it.libraryId.ifBlank { activeLibrary?.id ?: "" }
            if (lid.isNotBlank()) Pair(lid, it.id) else null
        }
        if (url.isBlank() || tok.isBlank() || targets.isEmpty()) {
            Toast.makeText(activity, "所选项目缺少图库信息", Toast.LENGTH_SHORT).show()
            return
        }

        val pickedQuick = LinkedHashSet<String>()
        var quickTags: List<QuickTagItem> = emptyList()

        val modal = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            background = UiKit.roundedBg(activity, UiKit.Colors.SURFACE_MODAL, UiKit.Colors.STROKE_SUBTLE, 20)
            setPadding(dp(18), dp(16), dp(18), dp(16))
        }
        modal.addView(TextView(activity).apply {
            text = "🏷️ 批量打标（已选 ${targets.size} 项）"
            textSize = 17f
            setTextColor(UiKit.Colors.TEXT_PRIMARY)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
        })
        modal.addView(TextView(activity).apply {
            text = "批量添加的人工标签权重最高，重跑 AI 不会覆盖"
            textSize = 11.5f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
            setPadding(0, dp(3), 0, dp(12))
        })

        val addInput = UiKit.createDarkInput(activity, "批量新增标签（空格/逗号分隔，如：新款 客户案例）")
        modal.addView(addInput, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(10) })

        modal.addView(TextView(activity).apply {
            text = "⭐ 点选常用快捷标签（可多选）"
            textSize = 12.5f
            setTextColor(Color.parseColor("#FCD34D"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(0, dp(2), 0, dp(6))
        })
        val quickBox = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
        modal.addView(quickBox, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(12) })

        val blockInput = UiKit.createDarkInput(activity, "可选：批量屏蔽 AI 错词（空格/逗号分隔）")
        modal.addView(blockInput, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(14) })

        fun renderQuick() {
            val views = quickTags.map { qt ->
                val active = pickedQuick.contains(qt.tag)
                makeTagChipView(
                    label = if (active) "✓ ${qt.tag}" else "+ ${qt.tag}",
                    bgHex = if (active) "#164E63" else "#1C212E",
                    strokeHex = if (active) "#38BDF8" else "#334155",
                    textHex = if (active) "#E0F2FE" else "#CBD5E1",
                    onClick = {
                        if (active) pickedQuick.remove(qt.tag) else pickedQuick.add(qt.tag)
                        renderQuick()
                    }
                )
            }
            populateWrappingChips(quickBox, views, "暂无常用快捷标签（可在单图标签页点「⭐常用」沉淀）")
        }
        renderQuick()

        ioPool.execute {
            val loaded = ApiClient.listQuickTags(url, tok)
            mainHandler.post {
                quickTags = loaded
                renderQuick()
            }
        }

        var dlgRef: AlertDialog? = null
        val btnRow = LinearLayout(activity).apply { orientation = LinearLayout.HORIZONTAL }
        val cancelBtn = UiKit.createButton(activity, "取消", "#232632", "#2F3342", "#35394A", "#E5E5EA", 12) {
            dlgRef?.dismiss()
        }
        val applyBtn = UiKit.createButton(activity, "批量应用", "#7C3AED", "#6D28D9", null, "#FFFFFF", 12) {
            val addList = (pickedQuick.toList() + parseTagsInput(addInput.text.toString())).distinct()
            val blockList = parseTagsInput(blockInput.text.toString())
            if (addList.isEmpty() && blockList.isEmpty()) {
                Toast.makeText(activity, "请先选择或输入至少一个标签", Toast.LENGTH_SHORT).show()
                return@createButton
            }
            dlgRef?.dismiss()
            ioPool.execute {
                try {
                    val (updated, _) = ApiClient.batchUpdateTags(
                        serverUrl = url,
                        token = tok,
                        items = targets,
                        addUserTags = addList,
                        addBlockedTags = blockList,
                    )
                    mainHandler.post {
                        exitMultiSelect()
                        loadPhotos(reset = true)
                        onDataMutated()
                        Toast.makeText(activity, "✅ 已为 $updated 项批量更新标签", Toast.LENGTH_SHORT).show()
                    }
                } catch (e: Exception) {
                    mainHandler.post { Toast.makeText(activity, "批量打标失败：${e.message}", Toast.LENGTH_LONG).show() }
                }
            }
        }
        btnRow.addView(cancelBtn, LinearLayout.LayoutParams(0, dp(44), 0.9f).apply { rightMargin = dp(10) })
        btnRow.addView(applyBtn, LinearLayout.LayoutParams(0, dp(44), 1.3f))
        modal.addView(btnRow)

        dlgRef = UiKit.showDarkCardDialog(activity, modal)
    }

    // ==================== Equal-Rights Album Settings & Create Dialogs (Cupertino AppleSwitchView UI) ====================

    private fun showCreateLibraryDialog() {
        val url = Prefs.getServerUrl(activity)
        val tok = Prefs.getApiToken(activity)
        if (url.isBlank() || tok.isBlank()) {
            Toast.makeText(activity, "请先登录邮箱账号", Toast.LENGTH_SHORT).show()
            return
        }

        var useEnabled = true
        var uploadEnabled = true
        var shareEnabled = true
        var selectedProfile = "universal"
        var autoSuggestEnabled = true

        val modal = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            background = UiKit.roundedBg(activity, Color.parseColor("#0F1623"), Color.parseColor("#263348"), 18)
            setPadding(dp(18), dp(16), dp(18), dp(16))
        }
        modal.addView(TextView(activity).apply {
            text = "➕ 新建独立图库"
            textSize = 17f
            setTextColor(Color.parseColor("#F8FAFC"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(0, 0, 0, dp(12))
        })

        val nameEt = UiKit.createDarkInput(activity, "输入图库名称（如：2026新款样品）")
        modal.addView(nameEt, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(12) })

        val card = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            background = UiKit.roundedBg(activity, Color.parseColor("#141B26"), Color.parseColor("#1F2A3C"), 14)
            setPadding(dp(12), dp(4), dp(12), dp(8))
        }
        val (r1, _) = UiKit.createSwitchRow(activity, "🔍 用作搜图仓库", "参与悬浮球与全局搜图", true, Color.parseColor("#10B981")) { useEnabled = it }
        val (r2, _) = UiKit.createSwitchRow(activity, "📤 用作上传目标", "接收手机无损同步的原图", true, Color.parseColor("#0EA5E9")) { uploadEnabled = it }
        val (r3, _) = UiKit.createSwitchRow(activity, "💬 微信边打字自动联想", "关闭后仅支持手动搜索，聊天打字不自动弹出", true, UiKit.Colors.ORANGE) { autoSuggestEnabled = it }
        val (r4, _) = UiKit.createSwitchRow(activity, "🔓 允许分享给其他账号", "可按账号分享只读或编辑权限", true, Color.parseColor("#8B5CF6")) { shareEnabled = it }
        card.addView(r1)
        card.addView(UiKit.createHairlineDivider(activity))
        card.addView(r2)
        card.addView(UiKit.createHairlineDivider(activity))
        card.addView(r3)
        card.addView(UiKit.createHairlineDivider(activity))
        card.addView(r4)
        card.addView(UiKit.createHairlineDivider(activity))

        card.addView(TextView(activity).apply {
            text = "🤖 图片打标模板（视频始终仅手动）"
            textSize = 13f
            setTextColor(UiKit.Colors.TEXT_PRIMARY)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(2), dp(10), dp(2), dp(6))
        })
        val profileSeg = UiKit.createSegmentedControl(activity, tagProfileLabels, tagProfileIndex(selectedProfile)) { idx ->
            selectedProfile = tagProfileCodes.getOrElse(idx) { "universal" }
        }
        card.addView(profileSeg, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(4) })

        modal.addView(card, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(14) })

        var dlgRef: AlertDialog? = null
        val btnRow = LinearLayout(activity).apply { orientation = LinearLayout.HORIZONTAL }
        val cancelBtn = UiKit.createButton(activity, "取消", "#1E293B", "#334155", "#475569", "#CBD5E1", 12) {
            dlgRef?.dismiss()
        }
        val createBtn = UiKit.createButton(activity, "立即创建", "#0284C7", "#0369A1", "#38BDF8", "#FFFFFF", 12) {
            val name = nameEt.text.toString().trim()
            if (name.isEmpty()) {
                Toast.makeText(activity, "请输入图库名称", Toast.LENGTH_SHORT).show()
                return@createButton
            }
            dlgRef?.dismiss()
            ioPool.execute {
                try {
                    val updated = ApiClient.createLibrary(
                        url, tok, name,
                        enabled = useEnabled,
                        isUploadTarget = uploadEnabled,
                        shareable = shareEnabled,
                        aiAutoClassify = selectedProfile != "manual_only",
                        tagProfile = selectedProfile,
                        autoSuggestEnabled = autoSuggestEnabled,
                    )
                    mainHandler.post {
                        libraries = updated
                        renderAlbumsSummary()
                        albumAdapter.notifyDataSetChanged()
                        albumsEmptyText.visibility = View.GONE
                        onDataMutated()
                        Toast.makeText(activity, "✅ 已新建图库「$name」", Toast.LENGTH_SHORT).show()
                    }
                } catch (e: Exception) {
                    mainHandler.post { Toast.makeText(activity, "创建失败：${e.message}", Toast.LENGTH_LONG).show() }
                }
            }
        }
        btnRow.addView(cancelBtn, LinearLayout.LayoutParams(0, dp(44), 0.9f).apply { rightMargin = dp(10) })
        btnRow.addView(createBtn, LinearLayout.LayoutParams(0, dp(44), 1.3f))
        modal.addView(btnRow)

        dlgRef = UiKit.showDarkCardDialog(activity, modal)
    }

    private fun showAlbumSettingsDialog(initialLib: LibraryInfo) {
        val url = Prefs.getServerUrl(activity)
        val tok = Prefs.getApiToken(activity)

        val modal = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            background = UiKit.roundedBg(activity, Color.parseColor("#0F1623"), Color.parseColor("#263348"), 18)
            setPadding(dp(18), dp(16), dp(18), dp(16))
        }
        val hdrRow = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, 0, 0, dp(6))
        }
        val titleTv = TextView(activity).apply {
            text = "⚙ ${initialLib.name}"
            textSize = 17f
            setTextColor(Color.parseColor("#F8FAFC"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        val closeX = TextView(activity).apply {
            text = "✕"
            textSize = 15f
            setTextColor(Color.parseColor("#94A3B8"))
            gravity = Gravity.CENTER
            background = UiKit.clickableBg(activity, Color.parseColor("#1E293B"), Color.parseColor("#334155"), 0, 16)
        }
        hdrRow.addView(titleTv, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(8) })
        hdrRow.addView(closeX, LinearLayout.LayoutParams(dp(32), dp(32)))
        modal.addView(hdrRow)

        val rootBox = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
        modal.addView(rootBox)

        val doneBtn = UiKit.createButton(activity, "完成", "#1E293B", "#334155", "#475569", "#F8FAFC", 12) {}
        modal.addView(doneBtn, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, dp(42)
        ).apply { topMargin = dp(10) })

        var dlgRef: AlertDialog? = null
        var renderRef: ((LibraryInfo) -> Unit)? = null

        fun applyLibsAndRefresh(updated: List<LibraryInfo>, libId: String) {
            libraries = updated
            renderAlbumsSummary()
            albumAdapter.notifyDataSetChanged()
            onDataMutated()
            val fresh = updated.find { it.id == libId }
            if (fresh != null) {
                if (activeLibrary?.id == fresh.id) {
                    activeLibrary = fresh
                    browserTitle.text = fresh.name
                }
                titleTv.text = "⚙ ${fresh.name}"
                renderRef?.invoke(fresh)
            } else {
                dlgRef?.dismiss()
                if (activeLibrary?.id == libId) closeBrowser()
            }
        }

        fun renderSettings(lib: LibraryInfo) {
            rootBox.removeAllViews()
            rootBox.addView(TextView(activity).apply {
                val roleNote = if (lib.isOwner) "自有图库 · ${lib.itemCount} 项" else "共享自 ${lib.ownerEmail}（${if (lib.permission == "write") "可编辑" else "只读"}）· ${lib.itemCount} 项"
                text = roleNote
                textSize = 12f
                setTextColor(Color.parseColor("#94A3B8"))
                setPadding(dp(2), 0, dp(2), dp(10))
            })

            val switchesCard = LinearLayout(activity).apply {
                orientation = LinearLayout.VERTICAL
                background = UiKit.roundedBg(activity, Color.parseColor("#141B26"), Color.parseColor("#1F2A3C"), 14)
                setPadding(dp(12), dp(4), dp(12), dp(4))
            }

            fun addSwitchSetting(label: String, subtitle: String, checked: Boolean, accentHex: String, onToggle: (Boolean) -> Unit) {
                if (switchesCard.childCount > 0) {
                    switchesCard.addView(UiKit.createHairlineDivider(activity))
                }
                val (row, _) = UiKit.createSwitchRow(activity, label, subtitle, checked, Color.parseColor(accentHex), onToggle = onToggle)
                switchesCard.addView(row)
            }

            // 1. Use (Search) Toggle
            addSwitchSetting("🔍 用作搜图仓库", "开启后悬浮球与全局搜索会包含该图库", lib.enabled, "#10B981") { nextVal ->
                ioPool.execute {
                    try {
                        val updated = ApiClient.updateLibrary(url, tok, lib.id, enabled = nextVal)
                        mainHandler.post { applyLibsAndRefresh(updated, lib.id) }
                    } catch (e: Exception) {
                        mainHandler.post {
                            Toast.makeText(activity, "设置失败：${e.message}", Toast.LENGTH_LONG).show()
                            renderRef?.invoke(lib)
                        }
                    }
                }
            }

            // 2. Upload Target Toggle (EQUAL RIGHTS on ALL writable libraries, including legacy!)
            if (lib.canUpload) {
                addSwitchSetting("📤 用作上传目标", "开启后本地无损同步将写入该图库（支持多选）", lib.isUploadTarget, "#0EA5E9") { nextVal ->
                    ioPool.execute {
                        try {
                            val updated = ApiClient.updateLibrary(url, tok, lib.id, isUploadTarget = nextVal)
                            mainHandler.post { applyLibsAndRefresh(updated, lib.id) }
                        } catch (e: Exception) {
                            mainHandler.post {
                                Toast.makeText(activity, "设置失败：${e.message}", Toast.LENGTH_LONG).show()
                                renderRef?.invoke(lib)
                            }
                        }
                    }
                }
            }

            // 3. WeChat Auto-Suggest Toggle (T5)
            addSwitchSetting("💬 微信边打字自动联想", "关闭后仅支持手动搜索，聊天打字时不自动联想本库", lib.autoSuggestEnabled, "#FF9F0A") { nextVal ->
                ioPool.execute {
                    try {
                        val updated = ApiClient.updateLibrary(url, tok, lib.id, autoSuggestEnabled = nextVal)
                        mainHandler.post { applyLibsAndRefresh(updated, lib.id) }
                    } catch (e: Exception) {
                        mainHandler.post {
                            Toast.makeText(activity, "设置失败：${e.message}", Toast.LENGTH_LONG).show()
                            renderRef?.invoke(lib)
                        }
                    }
                }
            }

            // 4. Per-Library Tagging Profile Selector (T1: car_mod / meme / universal / manual_only)
            if (lib.isOwner || lib.permission == "write") {
                if (switchesCard.childCount > 0) {
                    switchesCard.addView(UiKit.createHairlineDivider(activity))
                }
                switchesCard.addView(TextView(activity).apply {
                    text = "🤖 图片打标模板（视频始终仅手动）"
                    textSize = 13.5f
                    setTextColor(UiKit.Colors.TEXT_PRIMARY)
                    setTypeface(typeface, android.graphics.Typeface.BOLD)
                    setPadding(dp(2), dp(10), dp(2), dp(6))
                })
                val seg = UiKit.createSegmentedControl(activity, tagProfileLabels, tagProfileIndex(lib.tagProfile)) { idx ->
                    val nextProf = tagProfileCodes.getOrElse(idx) { "universal" }
                    ioPool.execute {
                        try {
                            val updated = ApiClient.updateLibrary(
                                url, tok, lib.id,
                                aiAutoClassify = nextProf != "manual_only",
                                tagProfile = nextProf,
                            )
                            mainHandler.post { applyLibsAndRefresh(updated, lib.id) }
                        } catch (e: Exception) {
                            mainHandler.post {
                                Toast.makeText(activity, "切换模板失败：${e.message}", Toast.LENGTH_LONG).show()
                                renderRef?.invoke(lib)
                            }
                        }
                    }
                }
                switchesCard.addView(seg, LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
                ).apply { bottomMargin = dp(8) })
            }

            // 4. Shareable Toggle + nested Share Members management row (Master -> Child!)
            if (lib.isOwner) {
                addSwitchSetting("🔓 允许分享给其他账号", "关闭后会立即暂停所有已分享成员的访问", lib.shareable, "#BF5AF2") { nextVal ->
                    ioPool.execute {
                        try {
                            val updated = ApiClient.updateLibrary(url, tok, lib.id, shareable = nextVal)
                            mainHandler.post { applyLibsAndRefresh(updated, lib.id) }
                        } catch (e: Exception) {
                            mainHandler.post {
                                Toast.makeText(activity, "设置失败：${e.message}", Toast.LENGTH_LONG).show()
                                renderRef?.invoke(lib)
                            }
                        }
                    }
                }
                if (lib.shareable) {
                    val shareChildGroup = UiKit.createNestedSubGroup(activity, UiKit.Colors.PURPLE)
                    val shareChildRow = LinearLayout(activity).apply {
                        orientation = LinearLayout.HORIZONTAL
                        gravity = Gravity.CENTER_VERTICAL
                        setPadding(dp(2), dp(9), dp(2), dp(9))
                        setOnClickListener {
                            UiKit.hapticTick(this)
                            showShareDialog(url, tok, lib) { updated -> applyLibsAndRefresh(updated, lib.id) }
                        }
                    }
                    val shareCol = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
                    shareCol.addView(TextView(activity).apply {
                        text = "🔗 管理已分享账号（${lib.shares.size} 人）"
                        textSize = 13.5f
                        setTextColor(Color.parseColor("#E5E5EA"))
                    })
                    shareCol.addView(TextView(activity).apply {
                        text = "添加协作者、设置只读/可编辑或随时撤销"
                        textSize = 11.5f
                        setTextColor(UiKit.Colors.TEXT_SECONDARY)
                        setPadding(0, dp(2), 0, 0)
                    })
                    shareChildRow.addView(shareCol, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
                    shareChildRow.addView(TextView(activity).apply {
                        text = "›"
                        textSize = 18f
                        setTextColor(UiKit.Colors.TEXT_SECONDARY)
                    })
                    shareChildGroup.addView(shareChildRow, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
                    switchesCard.addView(shareChildGroup, LinearLayout.LayoutParams(
                        LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
                    ).apply { topMargin = dp(2); bottomMargin = dp(6) })
                }
            }

            rootBox.addView(switchesCard)

            // Action Buttons Row (Rename / Delete or Leave)
            val btnRow = LinearLayout(activity).apply {
                orientation = LinearLayout.HORIZONTAL
                setPadding(0, dp(12), 0, 0)
            }
            if (lib.isOwner) {
                btnRow.addView(
                    makeActionChip("✏️ 重命名", "#232632", "#2F3342") {
                        UiKit.showInputDialog(
                            ctx = activity,
                            title = "重命名图库",
                            hint = "输入新的图库名称",
                            preset = lib.name,
                            confirmLabel = "保存",
                        ) { newName, dlg ->
                            if (newName.isEmpty()) {
                                Toast.makeText(activity, "名称不能为空", Toast.LENGTH_SHORT).show()
                                return@showInputDialog
                            }
                            dlg.dismiss()
                            ioPool.execute {
                                try {
                                    val updated = ApiClient.updateLibrary(url, tok, lib.id, name = newName)
                                    mainHandler.post { applyLibsAndRefresh(updated, lib.id) }
                                } catch (e: Exception) {
                                    mainHandler.post { Toast.makeText(activity, "重命名失败：${e.message}", Toast.LENGTH_LONG).show() }
                                }
                            }
                        }
                    },
                    LinearLayout.LayoutParams(0, dp(42), 1f).apply { rightMargin = dp(8) }
                )
            }
            if (!lib.isOwner || lib.deletable) {
                val delTxt = if (lib.isOwner) "🗑️ 删除图库" else "退出共享"
                btnRow.addView(
                    makeActionChip(delTxt, "#FF453A", "#D9382E") {
                        val warn = if (lib.isOwner) {
                            "确定永久删除图库「${lib.name}」及其内全部 ${lib.itemCount} 个文件吗？此操作无法撤销。"
                        } else {
                            "确定退出共享图库「${lib.name}」吗？"
                        }
                        UiKit.showConfirmDialog(
                            ctx = activity,
                            title = "确认$delTxt",
                            message = warn,
                            confirmLabel = "确认",
                            destructive = true,
                        ) {
                            ioPool.execute {
                                try {
                                    val updated = ApiClient.deleteOrLeaveLibrary(url, tok, lib.id)
                                    mainHandler.post {
                                        applyLibsAndRefresh(updated, lib.id)
                                        Toast.makeText(activity, "✅ 已$delTxt「${lib.name}」", Toast.LENGTH_SHORT).show()
                                    }
                                } catch (e: Exception) {
                                    mainHandler.post { Toast.makeText(activity, "操作失败：${e.message}", Toast.LENGTH_LONG).show() }
                                }
                            }
                        }
                    },
                    LinearLayout.LayoutParams(0, dp(42), 1f)
                )
            }
            if (btnRow.childCount > 0) rootBox.addView(btnRow)
        }

        renderRef = ::renderSettings
        renderSettings(initialLib)
        val dlg = UiKit.showDarkCardDialog(activity, modal)
        dlgRef = dlg
        closeX.setOnClickListener { dlg.dismiss() }
        doneBtn.setOnClickListener { dlg.dismiss() }
    }

    private fun showShareDialog(url: String, tok: String, lib: LibraryInfo, onUpdated: (List<LibraryInfo>) -> Unit) {
        var allowWrite = false

        val modal = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            background = UiKit.roundedBg(activity, Color.parseColor("#0F1623"), Color.parseColor("#263348"), 18)
            setPadding(dp(18), dp(16), dp(18), dp(16))
        }
        modal.addView(TextView(activity).apply {
            text = "🔗 分享「${lib.name}」"
            textSize = 17f
            setTextColor(Color.parseColor("#F8FAFC"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(0, 0, 0, dp(12))
        })

        val emailEt = UiKit.createDarkInput(activity, "输入对方已注册的邮箱地址")
        modal.addView(emailEt, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(10) })

        modal.addView(TextView(activity).apply {
            text = "访问权限"
            textSize = 12f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(2), dp(2), 0, dp(6))
        })
        val permSeg = UiKit.createSegmentedControl(
            ctx = activity,
            options = listOf("只读浏览", "可编辑（上传/整理）"),
            initialSelected = 0,
        ) { idx ->
            allowWrite = idx == 1
        }
        modal.addView(permSeg, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(12) })

        if (lib.shares.isNotEmpty()) {
            modal.addView(TextView(activity).apply {
                text = "已分享成员（点击可撤销）："
                textSize = 12f
                setTextColor(Color.parseColor("#94A3B8"))
                setPadding(dp(2), dp(4), 0, dp(6))
            })
            for (s in lib.shares) {
                val chip = TextView(activity).apply {
                    text = "👤 ${s.email}（${if (s.permission == "write") "可编辑" else "只读"}）  ✖ 撤销"
                    textSize = 12.5f
                    setTextColor(Color.parseColor("#FCA5A5"))
                    setPadding(dp(10), dp(8), dp(10), dp(8))
                    background = clickableBg(Color.parseColor("#1E293B"), Color.parseColor("#334155"), Color.parseColor("#475569"), 8)
                    setOnClickListener {
                        ioPool.execute {
                            try {
                                val updated = ApiClient.revokeLibraryShare(url, tok, lib.id, s.userId)
                                mainHandler.post {
                                    Toast.makeText(activity, "已取消对 ${s.email} 的分享", Toast.LENGTH_SHORT).show()
                                    onUpdated(updated)
                                }
                            } catch (e: Exception) {
                                mainHandler.post { Toast.makeText(activity, "撤销失败：${e.message}", Toast.LENGTH_LONG).show() }
                            }
                        }
                    }
                }
                modal.addView(chip, LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
                ).apply { bottomMargin = dp(6) })
            }
        }

        var dlgRef: AlertDialog? = null
        val btnRow = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            setPadding(0, dp(6), 0, 0)
        }
        val closeBtn = UiKit.createButton(activity, "关闭", "#1E293B", "#334155", "#475569", "#CBD5E1", 12) {
            dlgRef?.dismiss()
        }
        val shareBtn = UiKit.createButton(activity, "立即分享", "#7C3AED", "#6D28D9", "#A78BFA", "#FFFFFF", 12) {
            val targetEmail = emailEt.text.toString().trim()
            if (targetEmail.isEmpty()) {
                Toast.makeText(activity, "请输入对方邮箱地址", Toast.LENGTH_SHORT).show()
                return@createButton
            }
            val perm = if (allowWrite) "write" else "read"
            dlgRef?.dismiss()
            ioPool.execute {
                try {
                    val updated = ApiClient.shareLibrary(url, tok, lib.id, targetEmail, perm)
                    mainHandler.post {
                        Toast.makeText(activity, "✅ 已分享给 $targetEmail", Toast.LENGTH_SHORT).show()
                        onUpdated(updated)
                    }
                } catch (e: Exception) {
                    mainHandler.post { Toast.makeText(activity, "分享失败：${e.message}", Toast.LENGTH_LONG).show() }
                }
            }
        }
        btnRow.addView(closeBtn, LinearLayout.LayoutParams(0, dp(44), 0.9f).apply { rightMargin = dp(10) })
        btnRow.addView(shareBtn, LinearLayout.LayoutParams(0, dp(44), 1.3f))
        modal.addView(btnRow)

        dlgRef = UiKit.showDarkCardDialog(activity, modal)
    }

    // ==================== Global + CN Public Image Host (图床外链与管理) ====================

    private fun copyTextToClipboard(label: String, text: String) {
        if (text.isBlank()) {
            Toast.makeText(activity, "暂无可复制的内容", Toast.LENGTH_SHORT).show()
            return
        }
        try {
            val cm = activity.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            cm.setPrimaryClip(ClipData.newPlainText(label, text))
            Toast.makeText(activity, "✅ 已复制$label", Toast.LENGTH_SHORT).show()
        } catch (e: Exception) {
            Toast.makeText(activity, "复制失败：${e.message}", Toast.LENGTH_SHORT).show()
        }
    }

    private fun formatShareExpiry(expiresAt: Long): String {
        if (expiresAt <= 0L) return "永久有效"
        return try {
            val fmt = SimpleDateFormat("yyyy-MM-dd", Locale.CHINA)
            "至 ${fmt.format(Date(expiresAt))}"
        } catch (_: Exception) {
            "限时有效"
        }
    }

    private fun isVideoItem(item: PictureItem): Boolean {
        if (item.mediaKind.equals("video", ignoreCase = true)) return true
        if (item.mime.startsWith("video/", ignoreCase = true)) return true
        return item.ext.lowercase(Locale.US) in setOf("mp4", "mov", "mkv", "webm", "avi", "m4v")
    }

    private fun cleanupImageHostTempDir(maxAgeMs: Long = 0L) {
        val dir = File(activity.cacheDir, "imghost_tmp")
        val files = dir.listFiles() ?: return
        val now = System.currentTimeMillis()
        for (f in files) {
            if (!f.isFile) continue
            if (maxAgeMs <= 0L || now - f.lastModified() >= maxAgeMs) {
                try {
                    f.delete()
                } catch (_: Exception) {
                }
            }
        }
    }

    private fun formatShareCreatedAt(createdAtMs: Long): String {
        if (createdAtMs <= 0L) return "刚刚"
        return try {
            SimpleDateFormat("MM-dd HH:mm", Locale.CHINA).format(Date(createdAtMs))
        } catch (_: Exception) {
            "最近"
        }
    }

    private fun makeShareActionChip(
        label: String,
        bgHex: String,
        textHex: String,
        onClick: () -> Unit,
    ): TextView {
        return TextView(activity).apply {
            text = label
            textSize = 11.5f
            setTextColor(Color.parseColor(textHex))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            gravity = Gravity.CENTER
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            setPadding(dp(8), dp(6), dp(8), dp(6))
            background = UiKit.clickableBg(
                activity,
                Color.parseColor(bgHex),
                UiKit.Colors.SURFACE_CARD_PRESSED,
                UiKit.Colors.SEPARATOR,
                9
            )
            UiKit.attachSpringPress(this, 0.94f)
            setOnClickListener {
                UiKit.hapticTick(this)
                onClick()
            }
        }
    }

    private fun resolveExternalUploadMeta(item: PictureItem, variant: String): Triple<String, String, String> {
        val wantOriginal = variant == "original" || item.previewUrl.isBlank() || item.previewUrl == item.originalUrl
        val relUrl = if (wantOriginal) item.originalUrl.ifBlank { item.previewUrl } else item.previewUrl
        val relExt = relUrl.substringBefore('?').substringAfterLast('/', "")
            .substringAfterLast('.', "").lowercase(Locale.US)
        val candidateExt = if (wantOriginal) {
            item.ext.trim().lowercase(Locale.US).ifBlank { relExt }.ifBlank { "jpg" }
        } else {
            relExt.ifBlank { "jpg" }
        }
        val candidateName = if (wantOriginal) {
            item.origName.trim().ifBlank { "${item.id}.$candidateExt" }
        } else {
            "preview.$candidateExt"
        }
        val candidateMime = if (wantOriginal) {
            item.mime.trim().ifBlank { ImageHostClient.guessMimeType(candidateName, "image/jpeg") }
        } else {
            ImageHostClient.guessMimeType(candidateName, "image/jpeg")
        }
        val safeExt = ImageHostClient.resolveSafeFileExt(candidateName, candidateMime)
            .ifBlank { candidateExt }
            .ifBlank { "jpg" }
        val mimeType = ImageHostClient.guessMimeType(candidateName, candidateMime)
        val cleanBase = item.origName.substringBeforeLast('.').trim()
            .ifBlank { item.id }
            .replace(Regex("[^a-zA-Z0-9._\\-\\u4e00-\\u9fa5]"), "_")
            .take(48)
            .ifBlank { item.id }
        val uploadFileName = if (wantOriginal) "$cleanBase.$safeExt" else "${cleanBase}_preview.$safeExt"
        return Triple(relUrl, uploadFileName, mimeType)
    }

    private fun formatExternalRecordOutput(rec: ExternalImageShareRecord, mode: String): String {
        if (mode == "url") return rec.url
        val fallback by lazy { ImageHostStorage.formatShareLinks(rec.url, rec.title) }
        return when (mode) {
            "markdown" -> rec.markdown.ifBlank { fallback.first }
            "html" -> rec.html.ifBlank { fallback.second }
            "bbcode" -> rec.bbcode.ifBlank { fallback.third }
            else -> rec.url
        }
    }

    private fun formatShareLines(entries: List<Pair<String, String>>, mode: String): String {
        if (entries.isEmpty()) return ""
        return entries.joinToString("\n") { (url, title) ->
            if (mode == "url") return@joinToString url
            val (md, html, bb) = ImageHostStorage.formatShareLinks(url, title)
            when (mode) {
                "markdown" -> md
                "html" -> html
                "bbcode" -> bb
                else -> url
            }
        }
    }

    private fun confirmAndDeleteExternalRecord(
        rec: ExternalImageShareRecord,
        isAlive: () -> Boolean,
        onDeleted: () -> Unit,
    ) {
        val profile = ImageHostStorage.getProfileById(activity, rec.profileId)
        val providerType = profile?.type ?: ImageHostProviderType.fromId(rec.providerType)
        val isManualWebDelete = providerType == ImageHostProviderType.IMGBB || providerType == ImageHostProviderType.CHEVERETO

        if (isManualWebDelete && rec.deleteUrl.isNotBlank()) {
            var dlgRef: AlertDialog? = null
            val card = LinearLayout(activity).apply {
                orientation = LinearLayout.VERTICAL
                background = UiKit.roundedBg(activity, UiKit.Colors.SURFACE_MODAL, UiKit.Colors.STROKE_SUBTLE, 20)
                setPadding(dp(20), dp(20), dp(20), dp(18))
            }
            card.addView(TextView(activity).apply {
                text = "移出外链记录"
                textSize = 17f
                setTextColor(UiKit.Colors.TEXT_PRIMARY)
                setTypeface(typeface, android.graphics.Typeface.BOLD)
            })
            card.addView(TextView(activity).apply {
                text = "该图床不支持接口删图，仅移出本地记录。"
                textSize = 13.5f
                setTextColor(UiKit.Colors.TEXT_SECONDARY)
                setLineSpacing(dp(4).toFloat(), 1.0f)
                setPadding(0, dp(8), 0, dp(14))
            })
            val copyDelBtn = UiKit.createButton(activity, "📋 复制删除页链接", "#1E293B", "#334155", "#475569", "#93C5FD", 12) {
                copyTextToClipboard("删除页链接", rec.deleteUrl)
            }
            card.addView(copyDelBtn, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, dp(40)
            ).apply { bottomMargin = dp(10) })
            val row = LinearLayout(activity).apply { orientation = LinearLayout.HORIZONTAL }
            val cancelBtn = UiKit.createButton(activity, "取消", "#232632", "#2F3342", "#35394A", "#E5E5EA", 12) {
                dlgRef?.dismiss()
            }
            val removeBtn = UiKit.createButton(activity, "移出本地", "#FF453A", "#D9382E", null, "#FFFFFF", 12) {
                dlgRef?.dismiss()
                ImageHostStorage.removeExternalShare(activity, rec.id)
                Toast.makeText(activity, "✅ 已移出本地记录", Toast.LENGTH_SHORT).show()
                if (isAlive()) onDeleted()
            }
            row.addView(cancelBtn, LinearLayout.LayoutParams(0, dp(42), 1f).apply { rightMargin = dp(10) })
            row.addView(removeBtn, LinearLayout.LayoutParams(0, dp(42), 1.15f))
            card.addView(row)
            dlgRef = UiKit.showDarkCardDialog(activity, card, widthRatio = 0.88f)
            return
        }

        val supportsRemote = !isManualWebDelete && (rec.deleteUrl.isNotBlank() || rec.deleteToken.isNotBlank())
        val msg = if (supportsRemote) {
            "将尝试从外部图床删除并移出本地记录。确认？"
        } else {
            "该图床不支持远端删图，仅移出本地记录。确认？"
        }
        UiKit.showConfirmDialog(
            ctx = activity,
            title = "删除外链记录",
            message = msg,
            confirmLabel = "确认删除",
            cancelLabel = "取消",
            destructive = true,
        ) {
            if (!supportsRemote) {
                ImageHostStorage.removeExternalShare(activity, rec.id)
                Toast.makeText(activity, "✅ 已移出本地记录", Toast.LENGTH_SHORT).show()
                if (isAlive()) onDeleted()
                return@showConfirmDialog
            }
            ioPool.execute {
                val (ok, err) = try {
                    ImageHostClient.deleteRemote(profile, rec)
                } catch (e: Exception) {
                    Pair(false, e.message ?: "网络异常")
                }
                if (ok) {
                    ImageHostStorage.removeExternalShare(activity, rec.id)
                }
                mainHandler.post {
                    if (!isAlive() || activity.isFinishing || activity.isDestroyed) return@post
                    if (ok) {
                        Toast.makeText(activity, "✅ 已删除外链", Toast.LENGTH_SHORT).show()
                        onDeleted()
                    } else {
                        UiKit.showConfirmDialog(
                            ctx = activity,
                            title = "远端删除失败",
                            message = "${err.ifBlank { "接口返回失败" }}，是否仅移出本地记录？",
                            confirmLabel = "仅移出本地",
                            cancelLabel = "保留",
                            destructive = true,
                        ) {
                            ImageHostStorage.removeExternalShare(activity, rec.id)
                            Toast.makeText(activity, "✅ 已移出本地记录", Toast.LENGTH_SHORT).show()
                            if (isAlive()) onDeleted()
                        }
                    }
                }
            }
        }
    }

    private fun openPublicShareDialog(items: List<PictureItem>) {
        if (items.isEmpty()) return
        val serverUrl = Prefs.getServerUrl(activity)
        val token = Prefs.getApiToken(activity)
        if (serverUrl.isBlank() || token.isBlank()) {
            Toast.makeText(activity, "请先配置并登录图库服务器", Toast.LENGTH_SHORT).show()
            return
        }
        val validItems = items.filter { it.libraryId.isNotBlank() && it.id.isNotBlank() }
        if (validItems.isEmpty()) {
            Toast.makeText(activity, "所选项目缺少图库标识，无法生成外链", Toast.LENGTH_SHORT).show()
            return
        }
        val profiles = ImageHostStorage.getProfiles(activity)
        if (profiles.isEmpty()) {
            UiKit.showConfirmDialog(
                ctx = activity,
                title = "未配置图床",
                message = "请先添加图床后再生成外链。",
                confirmLabel = "去添加",
                cancelLabel = "取消",
            ) {
                val main = activity as? MainActivity
                if (main != null) {
                    main.openImageHostEditorFromExternal { openPublicShareDialog(validItems) }
                } else {
                    Toast.makeText(activity, "请前往设置页添加图床", Toast.LENGTH_SHORT).show()
                }
            }
            return
        }

        val activeProfile = ImageHostStorage.getActiveProfile(activity) ?: profiles.first()
        val hasPrivate = validItems.any { it.isPrivate }
        if (hasPrivate) {
            val isExternal = activeProfile.type != ImageHostProviderType.SELF_HOSTED
            val msg = if (isExternal) {
                "含私密图片，外链将上传至外部图床，删图后不会自动撤回。确认继续？"
            } else {
                "含私密图片，生成外链后拿到链接即可访问（可在「图床外链管理」撤销）。确认继续？"
            }
            UiKit.showConfirmDialog(
                ctx = activity,
                title = "确认公开私密图片",
                message = msg,
                confirmLabel = "确认继续",
                cancelLabel = "取消",
                destructive = true,
            ) {
                showPublicShareModal(validItems, confirmPrivate = true, initialExternalConfirmed = isExternal)
            }
        } else {
            showPublicShareModal(validItems, confirmPrivate = false, initialExternalConfirmed = false)
        }
    }

    private fun showPublicShareModal(
        items: List<PictureItem>,
        confirmPrivate: Boolean,
        initialExternalConfirmed: Boolean = false,
    ) {
        val serverUrl = Prefs.getServerUrl(activity)
        val token = Prefs.getApiToken(activity)
        val isBatch = items.size > 1
        val hasPrivate = items.any { it.isPrivate }
        cleanupImageHostTempDir(30 * 60 * 1000L)

        var profiles = ImageHostStorage.getProfiles(activity)
        if (profiles.isEmpty()) return
        var selectedProfile = ImageHostStorage.getActiveProfile(activity) ?: profiles.first()
        var externalPrivateConfirmed = initialExternalConfirmed

        var selectedVariant = "preview" // "preview" | "original"
        var selectedExpireDays = 0 // 0 = permanent, 30, 7
        var useCnRoute = false // false = Global HTTPS CDN, true = Guangzhou CN Direct
        var currentShares: List<PublicShareInfo> = emptyList()
        val externalRecords = mutableListOf<ExternalImageShareRecord>()
        val failedItems = mutableListOf<Pair<PictureItem, String>>()
        var isUploadingExternal = false
        var externalParamsDirty = false
        val reqSeq = AtomicInteger(0)
        val dialogAlive = AtomicBoolean(true)

        val scroll = ScrollView(activity).apply { isVerticalScrollBarEnabled = false }
        val card = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            background = UiKit.roundedBg(activity, UiKit.Colors.SURFACE_MODAL, UiKit.Colors.STROKE_SUBTLE, 20)
            setPadding(dp(18), dp(16), dp(18), dp(16))
        }
        scroll.addView(card)

        // Header row: Title + "管理全部 ›" + Close X
        var dlgRef: AlertDialog? = null
        val hdr = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, 0, 0, dp(6))
        }
        hdr.addView(TextView(activity).apply {
            text = if (isBatch) "🔗 批量图床外链（${items.size}）" else "🔗 图床外链"
            textSize = 17.5f
            setTextColor(UiKit.Colors.TEXT_PRIMARY)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))

        val mgrChip = TextView(activity).apply {
            text = "管理全部 ›"
            textSize = 12f
            setTextColor(Color.parseColor("#A5B4FC"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(10), dp(5), dp(10), dp(5))
            background = UiKit.clickableBg(activity, Color.parseColor("#1E1B3A"), Color.parseColor("#2B2654"), Color.parseColor("#4F46E5"), 10)
            UiKit.attachSpringPress(this, 0.94f)
            setOnClickListener {
                UiKit.hapticTick(this)
                dlgRef?.dismiss()
                openPublicSharesManager()
            }
        }
        val closeX = TextView(activity).apply {
            text = "✕"
            textSize = 15f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
            gravity = Gravity.CENTER
            background = UiKit.clickableBg(activity, UiKit.Colors.SURFACE_ELEVATED, UiKit.Colors.SURFACE_CARD_PRESSED, UiKit.Colors.SEPARATOR, 15)
            UiKit.attachSpringPress(this, 0.92f)
            setOnClickListener {
                UiKit.hapticTick(this)
                dlgRef?.dismiss()
            }
        }
        hdr.addView(mgrChip, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { rightMargin = dp(8) })
        hdr.addView(closeX, LinearLayout.LayoutParams(dp(30), dp(30)))
        card.addView(hdr)

        fun makeFieldLabel(txt: String): TextView = TextView(activity).apply {
            text = txt
            textSize = 11.5f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(2), dp(2), 0, dp(5))
        }

        // Channel Selector Bar
        card.addView(makeFieldLabel("图床渠道"))
        val channelBarRow = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        val channelScroll = HorizontalScrollView(activity).apply {
            isHorizontalScrollBarEnabled = false
            overScrollMode = View.OVER_SCROLL_NEVER
        }
        val channelChipsRow = LinearLayout(activity).apply { orientation = LinearLayout.HORIZONTAL }
        channelScroll.addView(channelChipsRow)
        val addHostChip = TextView(activity).apply {
            text = "＋ 添加"
            textSize = 11.5f
            setTextColor(Color.parseColor("#93C5FD"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding(dp(10), dp(6), dp(10), dp(6))
            background = UiKit.clickableBg(activity, Color.parseColor("#172554"), Color.parseColor("#1E3A8A"), Color.parseColor("#3B82F6"), 11)
            UiKit.attachSpringPress(this, 0.94f)
        }
        channelBarRow.addView(channelScroll, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply {
            rightMargin = dp(6)
        })
        channelBarRow.addView(addHostChip)
        card.addView(channelBarRow, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(6) })

        val subBadgeTv = TextView(activity).apply {
            textSize = 11.5f
            setTextColor(Color.parseColor("#94A3B8"))
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            setPadding(dp(2), 0, dp(2), dp(9))
        }
        card.addView(subBadgeTv)

        // Control 1: Variant
        card.addView(makeFieldLabel("画质版本"))
        var onVariantSelected: (Int) -> Unit = {}
        val variantSeg = UiKit.createSegmentedControl(
            ctx = activity,
            options = listOf("高清图（秒开省流）", "无损原图"),
            initialSelected = 0,
        ) { idx -> onVariantSelected(idx) }
        card.addView(variantSeg, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(9) })

        // Control 2: Expiry (SELF_HOSTED + IMGBB)
        val expirySection = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
        expirySection.addView(makeFieldLabel("链接有效期"))
        var onExpirySelected: (Int) -> Unit = {}
        val expirySeg = UiKit.createSegmentedControl(
            ctx = activity,
            options = listOf("永久", "30 天", "7 天"),
            initialSelected = 0,
        ) { idx -> onExpirySelected(idx) }
        expirySection.addView(expirySeg, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(9) })
        card.addView(expirySection)

        // Control 3: Route (SELF_HOSTED only)
        val routeSection = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
        routeSection.addView(makeFieldLabel("访问线路"))
        var onRouteSelected: (Int) -> Unit = {}
        val routeSeg = UiKit.createSegmentedControl(
            ctx = activity,
            options = listOf("🌐 全球 HTTPS", "⚡ 广州直连"),
            initialSelected = 0,
        ) { idx -> onRouteSelected(idx) }
        routeSection.addView(routeSeg, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(10) })
        card.addView(routeSection)

        // Progress Row (External upload)
        val progressRow = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            background = UiKit.roundedBg(activity, UiKit.Colors.SURFACE_INSET, UiKit.Colors.SEPARATOR, 10)
            setPadding(dp(12), dp(9), dp(12), dp(9))
            visibility = View.GONE
        }
        val progressSpinner = ProgressBar(activity, null, android.R.attr.progressBarStyleSmall).apply {
            indeterminateTintList = ColorStateList.valueOf(UiKit.Colors.BLUE)
        }
        val progressTv = TextView(activity).apply {
            textSize = 12.5f
            setTextColor(Color.parseColor("#93C5FD"))
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        progressRow.addView(progressSpinner, LinearLayout.LayoutParams(dp(18), dp(18)).apply { rightMargin = dp(8) })
        progressRow.addView(progressTv, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        card.addView(progressRow, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(8) })

        // Live Preview Card
        val urlPreviewTv = TextView(activity).apply {
            text = "正在生成图床外链..."
            textSize = 12.5f
            setTextColor(Color.parseColor("#93C5FD"))
            setLineSpacing(dp(3).toFloat(), 1.0f)
            maxLines = if (isBatch) 4 else 3
            ellipsize = TextUtils.TruncateAt.END
            setPadding(dp(12), dp(10), dp(12), dp(10))
            background = UiKit.clickableBg(activity, UiKit.Colors.SURFACE_INSET, UiKit.Colors.SURFACE_CARD_PRESSED, UiKit.Colors.SEPARATOR, 12)
        }
        val metaTv = TextView(activity).apply {
            text = "正在连接图床引擎..."
            textSize = 11.5f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
            maxLines = 2
            ellipsize = TextUtils.TruncateAt.END
            setPadding(dp(4), dp(6), dp(4), dp(10))
        }
        card.addView(urlPreviewTv, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ))
        card.addView(metaTv)

        // External Primary Upload / Retry Row
        val externalBtnRow = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            visibility = View.GONE
        }
        var onUploadBtnClick: () -> Unit = {}
        var onRetryBtnClick: () -> Unit = {}
        val uploadActionBtn = UiKit.createButton(activity, "🚀 开始上传", "#0A84FF", "#0070E0", "#5AC8FA", "#FFFFFF", 12) {
            onUploadBtnClick()
        }
        val retryBtn = UiKit.createButton(activity, "🔄 重试失败", "#D97706", "#B45309", "#F59E0B", "#FFFFFF", 12) {
            onRetryBtnClick()
        }.apply { visibility = View.GONE }
        val uploadBtnLp = LinearLayout.LayoutParams(0, dp(42), 1f)
        val retryBtnLp = LinearLayout.LayoutParams(0, dp(42), 1f)
        externalBtnRow.addView(uploadActionBtn, uploadBtnLp)
        externalBtnRow.addView(retryBtn, retryBtnLp)
        card.addView(externalBtnRow, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(10) })

        // 2x2 One-Tap Copy Grid
        val copyGridBox = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
        val copyRow1 = LinearLayout(activity).apply { orientation = LinearLayout.HORIZONTAL }
        val copyRow2 = LinearLayout(activity).apply { orientation = LinearLayout.HORIZONTAL }

        fun isSelfMode(): Boolean = selectedProfile.type == ImageHostProviderType.SELF_HOSTED
        fun activeSelfServerUrl(): String = selectedProfile.endpoint.trim().trimEnd('/').ifBlank { serverUrl }
        fun activeSelfToken(): String = selectedProfile.token.trim().ifBlank { token }
        fun pickSelfUrl(s: PublicShareInfo): String = if (useCnRoute && s.cnUrl.isNotBlank()) s.cnUrl else s.url

        fun buildFormattedOutput(mode: String): String {
            return if (isSelfMode()) {
                val entries = currentShares.map { s -> pickSelfUrl(s) to s.title.ifBlank { s.itemId } }
                formatShareLines(entries, mode)
            } else {
                if (externalRecords.isEmpty()) "" else externalRecords.joinToString("\n") { formatExternalRecordOutput(it, mode) }
            }
        }

        fun currentLinkCount(): Int = if (isSelfMode()) currentShares.size else externalRecords.size

        urlPreviewTv.setOnClickListener {
            UiKit.hapticTick(urlPreviewTv)
            val cnt = currentLinkCount()
            if (cnt > 0) {
                copyTextToClipboard(if (cnt > 1) "全部直链（${cnt}条）" else "图片直链", buildFormattedOutput("url"))
            }
        }

        val btnDirect = UiKit.createButton(activity, "📋 复制直链", "#0A84FF", "#0070E0", "#5AC8FA", "#FFFFFF", 12) {
            val cnt = currentLinkCount()
            copyTextToClipboard(if (cnt > 1) "全部直链" else "图片直链", buildFormattedOutput("url"))
        }
        val btnMd = UiKit.createButton(activity, "📝 Markdown", "#4F46E5", "#4338CA", "#818CF8", "#FFFFFF", 12) {
            copyTextToClipboard("Markdown 外链", buildFormattedOutput("markdown"))
        }
        copyRow1.addView(btnDirect, LinearLayout.LayoutParams(0, dp(42), 1f).apply { rightMargin = dp(8) })
        copyRow1.addView(btnMd, LinearLayout.LayoutParams(0, dp(42), 1f))
        copyGridBox.addView(copyRow1, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(8) })

        val btnHtml = UiKit.createButton(activity, "🌐 HTML <img>", "#1E293B", "#334155", "#475569", "#E2E8F0", 12) {
            copyTextToClipboard("HTML 图片标签", buildFormattedOutput("html"))
        }
        val btnBb = UiKit.createButton(activity, "🏷️ BBCode", "#1E293B", "#334155", "#475569", "#E2E8F0", 12) {
            copyTextToClipboard("BBCode 论坛代码", buildFormattedOutput("bbcode"))
        }
        copyRow2.addView(btnHtml, LinearLayout.LayoutParams(0, dp(40), 1f).apply { rightMargin = dp(8) })
        copyRow2.addView(btnBb, LinearLayout.LayoutParams(0, dp(40), 1f))
        copyGridBox.addView(copyRow2, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(10) })
        card.addView(copyGridBox)

        // Bottom Row: Revoke/Delete (single) + Done
        val bottomRow = LinearLayout(activity).apply { orientation = LinearLayout.HORIZONTAL }
        var onRevokeBtnClick: () -> Unit = {}
        val revokeBtn = UiKit.createButton(activity, "🗑️ 撤销外链", "#32161B", "#4B1D24", "#991B1B", "#FCA5A5", 12) {
            onRevokeBtnClick()
        }
        val doneBtn = UiKit.createButton(activity, "完成", "#232632", "#2F3342", "#35394A", "#F2F2F7", 12) {
            dlgRef?.dismiss()
        }
        bottomRow.addView(revokeBtn, LinearLayout.LayoutParams(0, dp(40), 1f).apply { rightMargin = dp(8) })
        bottomRow.addView(doneBtn, LinearLayout.LayoutParams(0, dp(40), 1.1f))
        card.addView(bottomRow)

        fun refreshSelfPreviewUi() {
            if (currentShares.isEmpty()) return
            val routeLabel = if (useCnRoute) "⚡ 广州直连" else "🌐 全球 HTTPS"
            val variantLabel = if (selectedVariant == "original") "无损原图" else "高清图"
            if (isBatch) {
                val previewLines = currentShares.take(3).map { pickSelfUrl(it) }
                val suffix = if (currentShares.size > 3) "\n… 等共 ${currentShares.size} 条（点此复制全部）" else ""
                urlPreviewTv.text = previewLines.joinToString("\n") + suffix
                val exp = formatShareExpiry(currentShares.first().expiresAt)
                metaTv.text = "$routeLabel · $variantLabel · 共 ${currentShares.size} 条 · $exp"
            } else {
                val s = currentShares.first()
                urlPreviewTv.text = pickSelfUrl(s)
                val exp = formatShareExpiry(s.expiresAt)
                val privTag = if (s.isPrivate) " · 🔒私密" else ""
                metaTv.text = "$routeLabel · $variantLabel · 访问 ${s.hitCount} 次 · $exp$privTag"
            }
        }

        fun syncExternalUi() {
            val uploadable = items.filter { !isVideoItem(it) }
            val videoCount = items.size - uploadable.size
            if (uploadable.isEmpty()) {
                progressRow.visibility = View.GONE
                urlPreviewTv.text = "当前图床仅支持图片"
                metaTv.text = "所选均为视频，当前图床不支持"
                uploadActionBtn.visibility = View.GONE
                retryBtn.visibility = View.GONE
                externalBtnRow.visibility = View.GONE
                copyGridBox.visibility = View.GONE
                revokeBtn.visibility = View.GONE
                return
            }

            if (isUploadingExternal) {
                progressRow.visibility = View.VISIBLE
                externalBtnRow.visibility = View.GONE
                copyGridBox.visibility = if (externalRecords.isNotEmpty()) View.VISIBLE else View.GONE
                revokeBtn.visibility = View.GONE
                if (externalRecords.isNotEmpty()) {
                    val lines = externalRecords.take(3).map { it.url }
                    val suffix = if (externalRecords.size > 3) "\n… 已完成 ${externalRecords.size} 条" else ""
                    urlPreviewTv.text = lines.joinToString("\n") + suffix
                }
                return
            }

            progressRow.visibility = View.GONE
            val variantLabel = if (selectedVariant == "original") "无损原图" else "高清图"
            val expNote = if (selectedProfile.type == ImageHostProviderType.IMGBB) {
                if (selectedExpireDays > 0) " · ${selectedExpireDays} 天" else " · 永久"
            } else {
                ""
            }
            val videoNote = if (videoCount > 0) " · 已过滤 $videoCount 个视频" else ""

            if (externalRecords.isEmpty() && failedItems.isEmpty()) {
                urlPreviewTv.text = "待上传至「${selectedProfile.name}」"
                metaTv.text = "${selectedProfile.type.shortLabel} · $variantLabel$expNote · ${uploadable.size} 张$videoNote"
                uploadActionBtn.text = if (uploadable.size > 1) "🚀 开始上传（${uploadable.size} 张）" else "🚀 开始上传"
                uploadActionBtn.visibility = View.VISIBLE
                retryBtn.visibility = View.GONE
                copyGridBox.visibility = View.GONE
                revokeBtn.visibility = View.GONE
            } else {
                if (externalRecords.isNotEmpty()) {
                    val lines = externalRecords.take(3).map { it.url }
                    val suffix = if (externalRecords.size > 3) "\n… 等共 ${externalRecords.size} 条（点此复制全部）" else ""
                    urlPreviewTv.text = lines.joinToString("\n") + suffix
                    val failNote = if (failedItems.isNotEmpty()) " · ${failedItems.size} 张失败" else ""
                    val dirtyNote = if (externalParamsDirty) " · 参数已变更" else ""
                    metaTv.text = "${selectedProfile.name} · 成功 ${externalRecords.size} 张$failNote$dirtyNote$videoNote"
                    copyGridBox.visibility = View.VISIBLE
                    revokeBtn.text = "🗑️ 删除外链"
                    revokeBtn.visibility = if (!isBatch) View.VISIBLE else View.GONE
                } else {
                    val errPreview = failedItems.firstOrNull()?.second.orEmpty().ifBlank { "上传失败" }
                    urlPreviewTv.text = "⚠️ $errPreview"
                    metaTv.text = "${selectedProfile.name} · ${failedItems.size} 张上传失败$videoNote"
                    copyGridBox.visibility = View.GONE
                    revokeBtn.visibility = View.GONE
                }

                if (failedItems.isNotEmpty()) {
                    retryBtn.text = "🔄 重试失败（${failedItems.size}）"
                    retryBtn.visibility = View.VISIBLE
                } else {
                    retryBtn.visibility = View.GONE
                }

                if (externalParamsDirty) {
                    uploadActionBtn.text = "🔄 重新上传"
                    uploadActionBtn.visibility = View.VISIBLE
                } else {
                    uploadActionBtn.visibility = View.GONE
                }
            }

            val bothBtns = uploadActionBtn.visibility == View.VISIBLE && retryBtn.visibility == View.VISIBLE
            uploadBtnLp.rightMargin = if (bothBtns) dp(8) else 0
            uploadActionBtn.layoutParams = uploadBtnLp
            externalBtnRow.visibility = if (uploadActionBtn.visibility == View.VISIBLE || retryBtn.visibility == View.VISIBLE) {
                View.VISIBLE
            } else {
                View.GONE
            }
        }

        fun fetchSelfHostedShares() {
            val mySeq = reqSeq.incrementAndGet()
            val targetUrl = activeSelfServerUrl()
            val targetTok = activeSelfToken()
            if (targetUrl.isBlank() || targetTok.isBlank()) {
                urlPreviewTv.text = "⚠️ 请先配置服务器地址与口令"
                metaTv.text = "当前图床配置不完整"
                return
            }
            urlPreviewTv.text = "正在生成图床外链..."
            metaTv.text = "同步服务器配置中..."
            val pairs = items.map { it.libraryId to it.id }
            ioPool.execute {
                try {
                    val resp = ApiClient.createPublicShares(
                        serverUrl = targetUrl,
                        token = targetTok,
                        items = pairs,
                        variant = selectedVariant,
                        expiresDays = selectedExpireDays,
                        confirmPrivate = confirmPrivate,
                    )
                    mainHandler.post {
                        if (!dialogAlive.get() || mySeq != reqSeq.get() || !isSelfMode() || activity.isFinishing || activity.isDestroyed) {
                            return@post
                        }
                        if (!resp.ok || resp.shares.isEmpty()) {
                            urlPreviewTv.text = "⚠️ ${resp.error.ifBlank { "生成外链失败" }}"
                            metaTv.text = "请检查网络或配置后重试"
                            return@post
                        }
                        currentShares = resp.shares
                        if (!resp.globalCdnConfigured) {
                            subBadgeTv.text = "⚡ 当前使用源站外链（未绑定独立 HTTPS 域名）"
                        } else {
                            subBadgeTv.text = "🌐 全球 HTTPS CDN · 附广州直连备用"
                        }
                        refreshSelfPreviewUi()
                    }
                } catch (e: Exception) {
                    mainHandler.post {
                        if (!dialogAlive.get() || mySeq != reqSeq.get() || !isSelfMode() || activity.isFinishing || activity.isDestroyed) {
                            return@post
                        }
                        urlPreviewTv.text = "⚠️ 生成失败：${e.message}"
                        metaTv.text = "请检查网络连接"
                    }
                }
            }
        }

        fun startExternalUpload(targets: List<PictureItem>, appendMode: Boolean) {
            if (targets.isEmpty() || isSelfMode()) return
            val proceed = {
                val mySeq = reqSeq.incrementAndGet()
                val profileSnapshot = selectedProfile
                val variantSnapshot = selectedVariant
                val expireDaysSnapshot = if (profileSnapshot.type == ImageHostProviderType.IMGBB) selectedExpireDays else 0

                if (!appendMode) {
                    externalRecords.clear()
                }
                failedItems.clear()
                externalParamsDirty = false
                isUploadingExternal = true
                progressTv.text = "准备上传 1/${targets.size}..."
                urlPreviewTv.text = "正在拉取图片并上传至 ${profileSnapshot.name}..."
                metaTv.text = "请保持弹窗开启"
                syncExternalUi()

                ioPool.execute {
                    val total = targets.size
                    for ((idx, item) in targets.withIndex()) {
                        if (!dialogAlive.get() || mySeq != reqSeq.get() || Thread.currentThread().isInterrupted) break
                        mainHandler.post {
                            if (dialogAlive.get() && mySeq == reqSeq.get() && !activity.isFinishing && !activity.isDestroyed) {
                                progressTv.text = "上传中 ${idx + 1}/$total..."
                            }
                        }

                        var tempFile: File? = null
                        try {
                            val (relUrl, uploadFileName, mimeType) = resolveExternalUploadMeta(item, variantSnapshot)
                            if (relUrl.isBlank()) {
                                mainHandler.post {
                                    if (dialogAlive.get() && mySeq == reqSeq.get()) {
                                        failedItems.add(item to "图片地址为空")
                                    }
                                }
                                continue
                            }
                            val safeExt = uploadFileName.substringAfterLast('.', "jpg")
                            val relCachePath = "imghost_tmp/${item.id}_${variantSnapshot}.$safeExt"
                            tempFile = ApiClient.ensureDiskFile(activity, serverUrl, token, relUrl, relCachePath)

                            if (!dialogAlive.get() || mySeq != reqSeq.get() || Thread.currentThread().isInterrupted) break

                            if (tempFile == null) {
                                mainHandler.post {
                                    if (dialogAlive.get() && mySeq == reqSeq.get()) {
                                        failedItems.add(item to "拉取图片失败")
                                    }
                                }
                                continue
                            }

                            val res = ImageHostClient.uploadFile(
                                profile = profileSnapshot,
                                file = tempFile,
                                fileName = uploadFileName,
                                mimeType = mimeType,
                                title = item.displayTitle(),
                                libraryId = item.libraryId,
                                itemId = item.id,
                                isPrivate = item.isPrivate,
                                expiresDays = expireDaysSnapshot,
                            )

                            if (res.ok && res.url.isNotBlank()) {
                                val fallbackLinks by lazy { ImageHostStorage.formatShareLinks(res.url, item.displayTitle()) }
                                val rawRec = res.record ?: ExternalImageShareRecord(
                                    id = "ext_${System.currentTimeMillis()}_${item.id.take(8)}",
                                    profileId = profileSnapshot.id,
                                    profileName = profileSnapshot.name,
                                    providerType = profileSnapshot.type.id,
                                    libraryId = item.libraryId,
                                    itemId = item.id,
                                    title = item.displayTitle(),
                                    url = res.url,
                                    markdown = res.markdown.ifBlank { fallbackLinks.first },
                                    html = res.html.ifBlank { fallbackLinks.second },
                                    bbcode = res.bbcode.ifBlank { fallbackLinks.third },
                                    deleteUrl = res.deleteUrl,
                                    deleteToken = res.deleteToken,
                                    thumbUrl = item.thumbUrl,
                                    isPrivate = item.isPrivate,
                                    createdAt = System.currentTimeMillis(),
                                )
                                val record = if (item.thumbUrl.isNotBlank()) {
                                    rawRec.copy(thumbUrl = item.thumbUrl)
                                } else {
                                    rawRec
                                }
                                ImageHostStorage.addExternalShare(activity, record)
                                if (!dialogAlive.get() || mySeq != reqSeq.get() || Thread.currentThread().isInterrupted) break
                                mainHandler.post {
                                    if (dialogAlive.get() && mySeq == reqSeq.get()) {
                                        externalRecords.removeAll { it.itemId == item.id && it.profileId == record.profileId }
                                        externalRecords.add(record)
                                        syncExternalUi()
                                    }
                                }
                            } else {
                                if (!dialogAlive.get() || mySeq != reqSeq.get() || Thread.currentThread().isInterrupted) break
                                val errMsg = res.error.ifBlank { "上传失败" }
                                mainHandler.post {
                                    if (dialogAlive.get() && mySeq == reqSeq.get()) {
                                        failedItems.add(item to errMsg)
                                    }
                                }
                            }
                        } catch (e: Exception) {
                            mainHandler.post {
                                if (dialogAlive.get() && mySeq == reqSeq.get()) {
                                    failedItems.add(item to (e.message ?: "网络异常"))
                                }
                            }
                        } finally {
                            if (tempFile != null && tempFile.parentFile?.name == "imghost_tmp") {
                                try {
                                    tempFile.delete()
                                } catch (_: Exception) {
                                }
                            }
                        }
                    }

                    mainHandler.post {
                        if (!dialogAlive.get() || mySeq != reqSeq.get() || activity.isFinishing || activity.isDestroyed) return@post
                        isUploadingExternal = false
                        syncExternalUi()
                    }
                }
            }

            if (hasPrivate && !externalPrivateConfirmed) {
                UiKit.showConfirmDialog(
                    ctx = activity,
                    title = "上传私密图片",
                    message = "外链将上传至外部图床（${selectedProfile.name}），删图后不会自动撤回。确认继续？",
                    confirmLabel = "确认上传",
                    cancelLabel = "取消",
                    destructive = true,
                ) {
                    externalPrivateConfirmed = true
                    proceed()
                }
            } else {
                proceed()
            }
        }

        fun applyChannelState() {
            reqSeq.incrementAndGet()
            isUploadingExternal = false
            externalParamsDirty = false
            currentShares = emptyList()
            externalRecords.clear()
            failedItems.clear()
            progressRow.visibility = View.GONE

            val self = isSelfMode()
            expirySection.visibility = if (self || selectedProfile.type == ImageHostProviderType.IMGBB) View.VISIBLE else View.GONE
            routeSection.visibility = if (self) View.VISIBLE else View.GONE

            if (self) {
                subBadgeTv.text = if (selectedProfile.endpoint.isNotBlank()) {
                    "🌐 自建图床 · ${selectedProfile.subtitle()}"
                } else {
                    "🌐 全球 HTTPS CDN · 附广州直连备用"
                }
                externalBtnRow.visibility = View.GONE
                copyGridBox.visibility = View.VISIBLE
                revokeBtn.text = "🗑️ 撤销外链"
                revokeBtn.visibility = if (!isBatch) View.VISIBLE else View.GONE
                fetchSelfHostedShares()
            } else {
                subBadgeTv.text = "${selectedProfile.type.shortLabel} · ${selectedProfile.subtitle()}"
                syncExternalUi()
            }
        }

        fun rebuildChannelChips() {
            channelChipsRow.removeAllViews()
            profiles.forEachIndexed { idx, prof ->
                val active = prof.id == selectedProfile.id
                val chip = TextView(activity).apply {
                    text = prof.name
                    textSize = 12f
                    setTextColor(if (active) Color.WHITE else Color.parseColor("#CBD5E1"))
                    setTypeface(typeface, if (active) android.graphics.Typeface.BOLD else android.graphics.Typeface.NORMAL)
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.END
                    maxWidth = dp(156)
                    setPadding(dp(11), dp(6), dp(11), dp(6))
                    background = UiKit.clickableBg(
                        activity,
                        if (active) Color.parseColor("#4F46E5") else UiKit.Colors.SURFACE_INSET,
                        Color.parseColor("#4338CA"),
                        if (active) Color.parseColor("#818CF8") else UiKit.Colors.SEPARATOR,
                        11
                    )
                    UiKit.attachSpringPress(this, 0.94f)
                    setOnClickListener {
                        UiKit.hapticTick(this)
                        if (selectedProfile.id != prof.id) {
                            selectedProfile = prof
                            ImageHostStorage.setActiveProfileId(activity, prof.id)
                            rebuildChannelChips()
                            applyChannelState()
                        }
                    }
                }
                channelChipsRow.addView(chip, LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT
                ).apply {
                    if (idx < profiles.lastIndex) rightMargin = dp(6)
                })
                if (active) {
                    channelScroll.post {
                        channelScroll.smoothScrollTo((chip.left - dp(24)).coerceAtLeast(0), 0)
                    }
                }
            }
        }

        addHostChip.setOnClickListener {
            UiKit.hapticTick(it)
            val main = activity as? MainActivity
            if (main == null) {
                Toast.makeText(activity, "请前往设置页添加图床", Toast.LENGTH_SHORT).show()
                return@setOnClickListener
            }
            main.openImageHostEditorFromExternal {
                if (!dialogAlive.get() || activity.isFinishing || activity.isDestroyed) return@openImageHostEditorFromExternal
                profiles = ImageHostStorage.getProfiles(activity)
                if (profiles.isEmpty()) {
                    dlgRef?.dismiss()
                    return@openImageHostEditorFromExternal
                }
                selectedProfile = ImageHostStorage.getActiveProfile(activity) ?: profiles.first()
                rebuildChannelChips()
                applyChannelState()
            }
        }

        onVariantSelected = { idx ->
            val next = if (idx == 1) "original" else "preview"
            if (selectedVariant != next) {
                selectedVariant = next
                if (isSelfMode()) {
                    fetchSelfHostedShares()
                } else {
                    if (isUploadingExternal) {
                        reqSeq.incrementAndGet()
                        isUploadingExternal = false
                    }
                    if (externalRecords.isNotEmpty() || failedItems.isNotEmpty()) {
                        externalParamsDirty = true
                    }
                    syncExternalUi()
                }
            }
        }

        onExpirySelected = { idx ->
            val next = when (idx) {
                1 -> 30
                2 -> 7
                else -> 0
            }
            if (selectedExpireDays != next) {
                selectedExpireDays = next
                if (isSelfMode()) {
                    fetchSelfHostedShares()
                } else {
                    if (isUploadingExternal) {
                        reqSeq.incrementAndGet()
                        isUploadingExternal = false
                    }
                    if (externalRecords.isNotEmpty() || failedItems.isNotEmpty()) {
                        externalParamsDirty = true
                    }
                    syncExternalUi()
                }
            }
        }

        onRouteSelected = { idx ->
            val next = idx == 1
            if (useCnRoute != next) {
                useCnRoute = next
                refreshSelfPreviewUi()
            }
        }

        onUploadBtnClick = {
            val uploadable = items.filter { !isVideoItem(it) }
            startExternalUpload(uploadable, appendMode = false)
        }
        onRetryBtnClick = {
            val targets = failedItems.map { it.first }
            startExternalUpload(targets, appendMode = true)
        }
        onRevokeBtnClick = {
            if (isSelfMode()) {
                val targetShare = currentShares.firstOrNull()
                if (targetShare != null) {
                    val targetUrl = activeSelfServerUrl()
                    val targetTok = activeSelfToken()
                    UiKit.showConfirmDialog(
                        ctx = activity,
                        title = "撤销此图床外链",
                        message = "撤销后原站立即停止访问，原图不会被删除。",
                        confirmLabel = "确认撤销",
                        cancelLabel = "取消",
                        destructive = true,
                    ) {
                        ioPool.execute {
                            val (ok, err) = try {
                                ApiClient.revokePublicShare(targetUrl, targetTok, targetShare.code)
                            } catch (e: Exception) {
                                Pair(false, e.message ?: "网络异常")
                            }
                            mainHandler.post {
                                if (!dialogAlive.get() || activity.isFinishing || activity.isDestroyed) return@post
                                if (ok) {
                                    Toast.makeText(activity, "✅ 外链已撤销失效", Toast.LENGTH_SHORT).show()
                                    dlgRef?.dismiss()
                                } else {
                                    Toast.makeText(activity, err.ifBlank { "撤销失败" }, Toast.LENGTH_LONG).show()
                                }
                            }
                        }
                    }
                }
            } else {
                val targetRec = externalRecords.firstOrNull()
                if (targetRec != null) {
                    confirmAndDeleteExternalRecord(targetRec, { dialogAlive.get() }) {
                        externalRecords.removeAll { it.id == targetRec.id }
                        externalParamsDirty = false
                        syncExternalUi()
                    }
                }
            }
        }

        rebuildChannelChips()
        dlgRef = UiKit.showDarkCardDialog(activity, scroll, widthRatio = 0.92f)
        dlgRef?.setOnDismissListener {
            dialogAlive.set(false)
            reqSeq.incrementAndGet()
            isUploadingExternal = false
        }
        applyChannelState()
    }

    fun openPublicSharesManager() {
        val globalServerUrl = Prefs.getServerUrl(activity)
        val globalToken = Prefs.getApiToken(activity)
        val profiles = ImageHostStorage.getProfiles(activity)
        val activeProfile = ImageHostStorage.getActiveProfile(activity)
        val selfProfile = activeProfile?.takeIf { it.type == ImageHostProviderType.SELF_HOSTED }
            ?: profiles.firstOrNull { it.type == ImageHostProviderType.SELF_HOSTED }
        val selfServerUrl = selfProfile?.endpoint?.trim()?.trimEnd('/')?.ifBlank { globalServerUrl } ?: globalServerUrl
        val selfToken = selfProfile?.token?.trim()?.ifBlank { globalToken } ?: globalToken
        val initialExtShares = ImageHostStorage.getExternalShares(activity)

        var activeTab = if (
            (activeProfile != null && activeProfile.type != ImageHostProviderType.SELF_HOSTED) ||
            (initialExtShares.isNotEmpty() && (selfServerUrl.isBlank() || selfToken.isBlank()))
        ) 1 else 0
        val tabReqSeq = AtomicInteger(0)
        val dialogAlive = AtomicBoolean(true)

        val card = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            background = UiKit.roundedBg(activity, UiKit.Colors.SURFACE_MODAL, UiKit.Colors.STROKE_SUBTLE, 20)
            setPadding(dp(18), dp(16), dp(18), dp(16))
        }

        var dlgRef: AlertDialog? = null
        val hdr = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, 0, 0, dp(8))
        }
        val titleTv = TextView(activity).apply {
            text = "🔗 图床外链管理"
            textSize = 17.5f
            setTextColor(UiKit.Colors.TEXT_PRIMARY)
            setTypeface(typeface, android.graphics.Typeface.BOLD)
        }
        val closeX = TextView(activity).apply {
            text = "✕"
            textSize = 15f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
            gravity = Gravity.CENTER
            background = UiKit.clickableBg(activity, UiKit.Colors.SURFACE_ELEVATED, UiKit.Colors.SURFACE_CARD_PRESSED, UiKit.Colors.SEPARATOR, 15)
            UiKit.attachSpringPress(this, 0.92f)
            setOnClickListener {
                UiKit.hapticTick(this)
                dlgRef?.dismiss()
            }
        }
        hdr.addView(titleTv, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        hdr.addView(closeX, LinearLayout.LayoutParams(dp(30), dp(30)))
        card.addView(hdr)

        var onTabSelected: (Int) -> Unit = {}
        val tabSeg = UiKit.createSegmentedControl(
            ctx = activity,
            options = listOf("服务器外链", "外部图床"),
            initialSelected = activeTab,
        ) { idx ->
            onTabSelected(idx)
        }
        card.addView(tabSeg, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(8) })

        val subTv = TextView(activity).apply {
            text = "正在加载..."
            textSize = 12f
            setTextColor(UiKit.Colors.TEXT_SECONDARY)
            setPadding(dp(2), 0, dp(2), dp(8))
        }
        card.addView(subTv)

        val listBox = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
        val maxScrollH = (activity.resources.displayMetrics.heightPixels * 0.54f).toInt().coerceAtLeast(dp(250))
        val scroll = ScrollView(activity).apply {
            addView(listBox, ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        }
        card.addView(scroll, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, maxScrollH
        ).apply { bottomMargin = dp(12) })

        val doneBtn = UiKit.createButton(activity, "关闭", "#232632", "#2F3342", "#35394A", "#F2F2F7", 12) {
            dlgRef?.dismiss()
        }
        card.addView(doneBtn, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, dp(42)))

        fun bindRoundedThumb(iv: ImageView, itemId: String, thumbUrl: String, tagKey: String, srvUrl: String, srvTok: String) {
            iv.scaleType = ImageView.ScaleType.CENTER_CROP
            iv.setBackgroundColor(UiKit.Colors.SURFACE_INSET)
            iv.outlineProvider = object : ViewOutlineProvider() {
                override fun getOutline(view: View, outline: Outline) {
                    outline.setRoundRect(0, 0, view.width, view.height, dp(10).toFloat())
                }
            }
            iv.clipToOutline = true
            iv.tag = tagKey

            if (itemId.isNotBlank()) {
                ApiClient.getCachedBitmap("t_$itemId")?.let {
                    iv.setImageBitmap(it)
                    return
                }
            }
            if (thumbUrl.isNotBlank() && srvUrl.isNotBlank() && srvTok.isNotBlank() && thumbUrl.startsWith("/")) {
                val cacheKey = "t_${itemId.ifBlank { tagKey }}"
                thumbPool.execute {
                    val bmp = ApiClient.loadBitmap(activity, srvUrl, srvTok, thumbUrl, cacheKey, "thumbs")
                    if (bmp != null) {
                        mainHandler.post {
                            if (dialogAlive.get() && iv.tag == tagKey && !activity.isFinishing && !activity.isDestroyed) {
                                iv.setImageBitmap(bmp)
                            }
                        }
                    }
                }
            }
        }

        var reloadServerFn: () -> Unit = {}

        fun renderServerShares(shares: List<PublicShareInfo>) {
            listBox.removeAllViews()
            titleTv.text = "🔗 图床外链管理（${shares.size}）"
            subTv.text = if (shares.isEmpty()) "暂无生效中的服务器外链" else "点击即可复制直链或一键撤销"
            if (shares.isEmpty()) {
                listBox.addView(TextView(activity).apply {
                    text = "✨ 暂无服务器外链"
                    textSize = 13.5f
                    setTextColor(UiKit.Colors.TEXT_SECONDARY)
                    gravity = Gravity.CENTER
                    setPadding(dp(12), dp(52), dp(12), dp(52))
                })
                return
            }

            for (s in shares) {
                val itemCard = LinearLayout(activity).apply {
                    orientation = LinearLayout.VERTICAL
                    background = UiKit.roundedBg(activity, UiKit.Colors.SURFACE_CARD, UiKit.Colors.SEPARATOR, 14)
                    setPadding(dp(11), dp(10), dp(11), dp(10))
                }
                val topRow = LinearLayout(activity).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER_VERTICAL
                }
                val iv = ImageView(activity)
                bindRoundedThumb(iv, s.itemId, s.thumbUrl, s.code, selfServerUrl, selfToken)
                topRow.addView(iv, LinearLayout.LayoutParams(dp(50), dp(50)).apply { rightMargin = dp(10) })

                val infoCol = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
                infoCol.addView(TextView(activity).apply {
                    text = s.title.ifBlank { s.itemId }
                    textSize = 13.5f
                    setTextColor(UiKit.Colors.TEXT_PRIMARY)
                    setTypeface(typeface, android.graphics.Typeface.BOLD)
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.END
                })
                val vTag = if (s.variant == "original") "无损原图" else "高清图"
                val privTag = if (s.isPrivate) " · 🔒私密" else ""
                val expTag = formatShareExpiry(s.expiresAt)
                infoCol.addView(TextView(activity).apply {
                    text = "$vTag · 访问 ${s.hitCount} 次 · $expTag$privTag"
                    textSize = 11.5f
                    setTextColor(UiKit.Colors.TEXT_SECONDARY)
                    setPadding(0, dp(2), 0, dp(2))
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.END
                })
                infoCol.addView(TextView(activity).apply {
                    text = s.url
                    textSize = 11f
                    setTextColor(Color.parseColor("#93C5FD"))
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.MIDDLE
                })
                topRow.addView(infoCol, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
                itemCard.addView(topRow, LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
                ).apply { bottomMargin = dp(8) })

                val actRow = LinearLayout(activity).apply { orientation = LinearLayout.HORIZONTAL }
                val cUrl = makeShareActionChip("📋 全球直链", "#142640", "#93C5FD") {
                    copyTextToClipboard("全球 HTTPS 直链", s.url)
                }
                val cMd = makeShareActionChip("📝 MD", "#201D40", "#C7D2FE") {
                    copyTextToClipboard("Markdown 外链", s.markdown)
                }
                val cCn = makeShareActionChip("⚡ 广州", "#132A24", "#6EE7B7") {
                    copyTextToClipboard("广州直连链接", s.cnUrl.ifBlank { s.url })
                }
                val cRev = makeShareActionChip("🗑️ 撤销", "#32161B", "#FCA5A5") {
                    UiKit.showConfirmDialog(
                        ctx = activity,
                        title = "撤销此图床外链",
                        message = "撤销后外链将立即停止访问，原图不受影响。",
                        confirmLabel = "确认撤销",
                        cancelLabel = "取消",
                        destructive = true,
                    ) {
                        ioPool.execute {
                            val (ok, err) = try {
                                ApiClient.revokePublicShare(selfServerUrl, selfToken, s.code)
                            } catch (e: Exception) {
                                Pair(false, e.message ?: "网络异常")
                            }
                            mainHandler.post {
                                if (!dialogAlive.get() || activity.isFinishing || activity.isDestroyed) return@post
                                if (ok) {
                                    Toast.makeText(activity, "✅ 已撤销外链", Toast.LENGTH_SHORT).show()
                                    if (activeTab == 0) reloadServerFn()
                                } else {
                                    Toast.makeText(activity, err.ifBlank { "撤销失败" }, Toast.LENGTH_LONG).show()
                                }
                            }
                        }
                    }
                }
                actRow.addView(cUrl, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1.3f).apply { rightMargin = dp(5) })
                actRow.addView(cMd, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 0.9f).apply { rightMargin = dp(5) })
                actRow.addView(cCn, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 0.95f).apply { rightMargin = dp(5) })
                actRow.addView(cRev, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 0.95f))
                itemCard.addView(actRow)

                listBox.addView(itemCard, LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
                ).apply { bottomMargin = dp(8) })
            }
        }

        fun renderExternalShares() {
            val shares = ImageHostStorage.getExternalShares(activity)
            listBox.removeAllViews()
            titleTv.text = "🔗 图床外链管理（${shares.size}）"
            subTv.text = if (shares.isEmpty()) "暂无外部图床上传记录" else "共 ${shares.size} 条外部图床记录"
            if (shares.isEmpty()) {
                listBox.addView(TextView(activity).apply {
                    text = "✨ 暂无外部图床外链"
                    textSize = 13.5f
                    setTextColor(UiKit.Colors.TEXT_SECONDARY)
                    gravity = Gravity.CENTER
                    setPadding(dp(12), dp(52), dp(12), dp(52))
                })
                return
            }

            for (rec in shares) {
                val itemCard = LinearLayout(activity).apply {
                    orientation = LinearLayout.VERTICAL
                    background = UiKit.roundedBg(activity, UiKit.Colors.SURFACE_CARD, UiKit.Colors.SEPARATOR, 14)
                    setPadding(dp(11), dp(10), dp(11), dp(10))
                }
                val topRow = LinearLayout(activity).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER_VERTICAL
                }
                val iv = ImageView(activity)
                bindRoundedThumb(iv, rec.itemId, rec.thumbUrl, rec.id, globalServerUrl, globalToken)
                topRow.addView(iv, LinearLayout.LayoutParams(dp(50), dp(50)).apply { rightMargin = dp(10) })

                val infoCol = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
                val nameRow = LinearLayout(activity).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER_VERTICAL
                }
                nameRow.addView(TextView(activity).apply {
                    text = rec.title.ifBlank { rec.itemId }.ifBlank { rec.url }
                    textSize = 13.5f
                    setTextColor(UiKit.Colors.TEXT_PRIMARY)
                    setTypeface(typeface, android.graphics.Typeface.BOLD)
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.END
                }, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = dp(6) })

                val channelLabel = rec.profileName.ifBlank { ImageHostProviderType.fromId(rec.providerType).shortLabel }
                nameRow.addView(TextView(activity).apply {
                    text = channelLabel
                    textSize = 10f
                    setTextColor(Color.parseColor("#C7D2FE"))
                    setTypeface(typeface, android.graphics.Typeface.BOLD)
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.END
                    maxWidth = dp(110)
                    setPadding(dp(7), dp(2), dp(7), dp(2))
                    background = UiKit.roundedBg(activity, Color.parseColor("#1E1B3A"), Color.parseColor("#4F46E5"), 7)
                })
                infoCol.addView(nameRow)

                val privTag = if (rec.isPrivate) " · 🔒私密" else ""
                infoCol.addView(TextView(activity).apply {
                    text = "${formatShareCreatedAt(rec.createdAt)}$privTag"
                    textSize = 11.5f
                    setTextColor(UiKit.Colors.TEXT_SECONDARY)
                    setPadding(0, dp(2), 0, dp(2))
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.END
                })
                infoCol.addView(TextView(activity).apply {
                    text = rec.url
                    textSize = 11f
                    setTextColor(Color.parseColor("#93C5FD"))
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.MIDDLE
                })
                topRow.addView(infoCol, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
                itemCard.addView(topRow, LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
                ).apply { bottomMargin = dp(8) })

                val actRow = LinearLayout(activity).apply { orientation = LinearLayout.HORIZONTAL }
                val cUrl = makeShareActionChip("📋 直链", "#142640", "#93C5FD") {
                    copyTextToClipboard("图片直链", rec.url)
                }
                val cMd = makeShareActionChip("📝 MD", "#201D40", "#C7D2FE") {
                    copyTextToClipboard("Markdown 外链", formatExternalRecordOutput(rec, "markdown"))
                }
                val cHtml = makeShareActionChip("🌐 HTML", "#1E293B", "#CBD5E1") {
                    copyTextToClipboard("HTML 图片标签", formatExternalRecordOutput(rec, "html"))
                }
                val cDel = makeShareActionChip("🗑️ 删除", "#32161B", "#FCA5A5") {
                    confirmAndDeleteExternalRecord(rec, { dialogAlive.get() }) {
                        if (activeTab == 1) renderExternalShares()
                    }
                }
                actRow.addView(cUrl, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1.05f).apply { rightMargin = dp(5) })
                actRow.addView(cMd, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 0.95f).apply { rightMargin = dp(5) })
                actRow.addView(cHtml, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1.0f).apply { rightMargin = dp(5) })
                actRow.addView(cDel, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 0.95f))
                itemCard.addView(actRow)

                listBox.addView(itemCard, LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT
                ).apply { bottomMargin = dp(8) })
            }
        }

        reloadServerFn = {
            val mySeq = tabReqSeq.incrementAndGet()
            if (selfServerUrl.isBlank() || selfToken.isBlank()) {
                listBox.removeAllViews()
                titleTv.text = "🔗 图床外链管理（0）"
                subTv.text = "未登录图库服务器"
                listBox.addView(TextView(activity).apply {
                    text = "请先配置并登录图库服务器"
                    textSize = 13.5f
                    setTextColor(UiKit.Colors.TEXT_SECONDARY)
                    gravity = Gravity.CENTER
                    setPadding(dp(12), dp(52), dp(12), dp(52))
                })
            } else {
                subTv.text = "正在加载服务器外链..."
                ioPool.execute {
                    try {
                        val res = ApiClient.listPublicShares(selfServerUrl, selfToken)
                        mainHandler.post {
                            if (!dialogAlive.get() || mySeq != tabReqSeq.get() || activeTab != 0 || activity.isFinishing || activity.isDestroyed) {
                                return@post
                            }
                            renderServerShares(res.shares)
                        }
                    } catch (e: Exception) {
                        mainHandler.post {
                            if (!dialogAlive.get() || mySeq != tabReqSeq.get() || activeTab != 0 || activity.isFinishing || activity.isDestroyed) {
                                return@post
                            }
                            subTv.text = "加载失败：${e.message}"
                        }
                    }
                }
            }
        }

        fun loadActiveTab() {
            if (activeTab == 1) {
                tabReqSeq.incrementAndGet()
                renderExternalShares()
            } else {
                reloadServerFn()
            }
        }

        onTabSelected = { idx ->
            activeTab = idx
            loadActiveTab()
        }

        dlgRef = UiKit.showDarkCardDialog(activity, card, widthRatio = 0.92f)
        dlgRef?.setOnDismissListener {
            dialogAlive.set(false)
            tabReqSeq.incrementAndGet()
        }
        loadActiveTab()
    }

    fun destroy() {
        stopAllVisibleVideos()
        cleanupImageHostTempDir()
        ioPool.shutdownNow()
        thumbPool.shutdownNow()
    }
}
