package click.erikaalk.notegoose

import android.content.Context
import android.graphics.*
import android.net.Uri
import android.os.Bundle
import android.view.*
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.OverScroller
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.viewinterop.AndroidView
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlin.math.*

@Composable
internal fun WritingSurface(desk: Desk, ed: Editor, feedback: PenFeedback, accent: Int, surface: Int,
                            top: Float, bottom: Float, modifier: Modifier, url: (Uri) -> Unit) {
    val book = ed.book
    val page = ed.page
    val dir = desk.dir
    PassageSelection(desk, ed)
    val loaded = mutableMapOf<String, PageAssets>()
    val visible = (ed.visible + ed.index).distinct().filter { it in book.pages.indices }
    for (index in visible) {
        val sheet = book.pages[index]
        key(sheet.id, sheet.map.mapping, book.pdf(sheet)) {
            val images = remember(sheet) { sheet.layers.filter { it.kind == Kind.Image } }
            val side = when {
                index != ed.index -> (1800 / sqrt(visible.size.toDouble())).toInt().coerceAtLeast(384)
                ed.zoomPercent > 250 -> 3600
                ed.zoomPercent > 140 -> 2800
                else -> 2048
            }
            val item by produceState(PageAssets(), dir, images, side) {
                value = withContext(Dispatchers.IO) { PageAssets.load(dir, book, sheet, side, interactive = true) }
            }
            loaded[sheet.id] = item
        }
    }
    key(ed) {
        AndroidView(factory = { InkView(it, ed, feedback) }, modifier = modifier,
            onRelease = { it.cancelGesture() },
            update = { view ->
                view.selectedText = ed.passage?.takeIf { it.page == page.id }?.boxes.orEmpty()
                view.show(page, loaded, ed.layout, ed.style, ed.positionKey, ed.selection, ed.finger, ed.magnifier,
                    desk.audio.highlighted, top, bottom, accent, surface, url) { desk.panel = Panel.Selection }
            })
    }
}

private enum class Gesture { Idle, Navigate, Draw, Select, Move, Erase, Shape, Place, Passage }

private class VisiblePaper(val sheet: Sheet, val assets: PageAssets, painter: PageDrawing) {
    val node = RenderNode("笔记页面").apply {
        setPosition(0, 0, ceil(sheet.width).toInt(), ceil(sheet.height).toInt())
        val canvas = beginRecording()
        try {
            painter.draw(canvas, sheet, assets)
        } finally {
            endRecording()
        }
    }
}

private class InkView(context: Context, private val ed: Editor, private val feedback: PenFeedback) : View(context) {
    private val dp = resources.displayMetrics.density
    private val painter = PageDrawing()
    private val visiblePapers = mutableMapOf<String, VisiblePaper>()
    private val paperPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE }
    private val loupeClip = Path()
    private val shadow = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = 0x12000000 }
    private var paper = ed.page
    private var layout = ed.layout
    private var loaded = emptyMap<String, PageAssets>()
    private val blank = PageAssets()
    private val assets get() = loaded[paper.id] ?: blank
    private val fling = OverScroller(context)
    private var lastFling = Pt.Zero
    private var style = ed.style
    private var actual = style
    private var selected = emptySet<String>()
    var selectedText = emptyList<BoxPt>()
    private var finger = false
    private var loupe = false
    private var highlighted: String? = null
    private var accent = Color.BLUE
    private var margin = Color.LTGRAY
    private var top = 0f
    private var bottom = 0f
    private var positionKey = -1
    private var origin = Pt.Zero
    private var zoom = 1f
    private var fit = 1f
    private val mid get() = Pt(width * .5f, (height - bottom + top) * .5f)
    private var gesture = Gesture.Idle
        set(value) {
            field = value
            ed.interacting = value != Gesture.Idle
        }
    private var contactPage: Sheet? = null
    private var contactPosition = -1
    private var tapTime = -1L
    private var dragging = false
    private var pointer = -1
    private var stylus = false
    private var hasPressure = false
    private var hasTilt = false
    private var hasOrientation = false
    private var anchor = Pt.Zero
    private var prev = Pt.Zero
    private var down = Pt.Zero
    private var last = Pt.Zero
    private var hover: Pt? = null
    private var preview: Path? = null
    private var offset: Transform? = null
    private val raw = ArrayList<Sample>()
    private var t0 = 0L
    private var predictor: MotionPredictor? = null
    private var multi = false
    private var focus: Pt? = null
    private var firstFocus: Pt? = null
    private var erased = emptySet<String>()
    private lateinit var openUrl: (Uri) -> Unit
    private lateinit var showSelection: () -> Unit
    private val slop = ViewConfiguration.get(context).scaledTouchSlop

    fun show(page: Sheet, loaded: Map<String, PageAssets>, layout: ReadingLayout, style: BrushStyle, position: Int, selected: Set<String>,
             finger: Boolean, loupe: Boolean, cue: String?, top: Float, bottom: Float, accent: Int, margin: Int,
             openUrl: (Uri) -> Unit, showSelection: () -> Unit) {
        val reset = positionKey != position || paper.id != page.id || paper.map.mapping != page.map.mapping || this.layout !== layout
        val reflow = this.top != top || this.bottom != bottom
        if (reset || this.style != style || this.finger != finger || paper !== page && gesture != Gesture.Idle) {
            cancelGesture()
        }
        this.positionKey = position
        this.paper = page
        this.loaded = loaded
        this.layout = layout
        this.style = style
        this.finger = finger
        this.loupe = loupe
        this.selected = selected
        this.highlighted = cue
        this.top = top
        this.bottom = bottom
        this.margin = margin
        this.accent = accent
        this.openUrl = openUrl
        this.showSelection = showSelection
        isClickable = style.tool == Tool.Hand
        contentDescription = "笔记画布，第${ed.index+1}页，${style.tool.title}"
        if (reset || reflow) layoutPage(if (reset) ed.target else ed.anchor.takeUnless { ed.zoomPercent == 100 })
        invalidate()
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        cancelGesture()
        layoutPage(if (oldw > 0 && ed.zoomPercent == 100) null else ed.anchor ?: ed.target)
    }

    private fun layoutPage(at: Anchor?) {
        if (width == 0 || height == 0) return
        fling.forceFinished(true)
        val group = layout.spreadBounds(ed.index)
        fit = min(max(1f, width - dp * 28) / group.width, max(1f, height - top - bottom - dp * 24) / group.height)
        zoom = if (at == null || at.zoom <= 0f) fit else (at.zoom * dp).coerceIn(fit * .6f, fit * 12f)
        val focus = at?.point ?: group.center
        val alignment = at?.align ?: Pt(.5f, .5f)
        origin = Pt(alignment.x * width, top + alignment.y * (height - top - bottom)) - focus * zoom
        position(false)
    }

    private fun focusPage(index: Int) {
        if (index == ed.index) return
        origin += layout.relative(ed.index, index) * zoom
        ed.followPage(index)
        paper = ed.page
        selected = ed.selection
        contentDescription = "笔记画布，第${index+1}页，${style.tool.title}"
    }

    private fun pageAt(point: Pt): Int? {
        val here = local(point)
        return ed.visible.firstOrNull { index ->
            ed.book.pages[index].bounds.contains(here - layout.relative(ed.index, index))
        }
    }

    private val saveReadingPosition = Runnable { ed.savePosition() }

    private fun rememberPosition() {
        val point = paper.bounds.clamp(local(mid))
        val place = screen(point)
        val align = Pt((place.x / width).coerceIn(0f, 1f),
            ((place.y - top) / max(1f, height - top - bottom)).coerceIn(0f, 1f))
        ed.anchor = Anchor(paper.id, point, zoom / dp, align)
        removeCallbacks(saveReadingPosition)
        postDelayed(saveReadingPosition, 400L)
    }

    private fun position(follow: Boolean = true) {
        if (width <= 0 || height <= 0) return
        val limits = layout.documentBounds(ed.index)
        fun limit(v: Float, start: Float, length: Float, center: Float, room: Float): Float {
            val from = start * zoom
            val extent = length * zoom
            if (extent + 24 * dp <= room) return center - (from + extent / 2)
            return v.coerceIn(center + room / 2 - 12 * dp - (from + extent),
                max(center + room / 2 - 12 * dp - (from + extent), center - room / 2 + 12 * dp - from))
        }
        origin = Pt(limit(origin.x, limits.x, limits.width, mid.x, width.toFloat()),
            limit(origin.y, limits.y, limits.height, mid.y, max(1f, height - top - bottom)))
        val viewport = boxOf(local(Pt.Zero), local(Pt(width.toFloat(), height.toFloat())))
        val visible = layout.visible(ed.index, viewport)
        ed.visible = visible
        if (follow) focusPage(layout.nearest(ed.index, visible, local(mid)))
        rememberPosition()
        ed.zoomPercent = (100 * zoom / fit).roundToInt()
        invalidate()
    }

    override fun computeScroll() {
        if (positionKey != ed.positionKey || !fling.computeScrollOffset()) return
        val next = Pt(fling.currX.toFloat(), fling.currY.toFloat())
        val initial = origin
        val initialPage = ed.index
        origin += next - lastFling
        lastFling = next
        position()
        if (origin == initial && ed.index == initialPage) fling.forceFinished(true)
        else postInvalidateOnAnimation()
    }
    private fun local(p: Pt) = (p - origin) * (1 / zoom)
    private fun screen(p: Pt) = origin + p * zoom
    private fun zoomAt(point: Pt, factor: Float) {
        val pivot = local(point)
        zoom = (zoom * factor).coerceIn(fit * .6f, fit * 12f)
        origin = point - pivot * zoom
        position()
    }

    private val pinch = ScaleGestureDetector(context, object : ScaleGestureDetector.SimpleOnScaleGestureListener() {
        override fun onScale(detector: ScaleGestureDetector): Boolean {
            zoomAt(Pt(detector.focusX, detector.focusY), detector.scaleFactor)
            return true
        }
    }).apply { isQuickScaleEnabled = false; isStylusScaleEnabled = false }

    private val taps = GestureDetector(context, object : GestureDetector.SimpleOnGestureListener() {
        override fun onDown(e: MotionEvent) = true
        override fun onFling(e1: MotionEvent?, e2: MotionEvent, velocityX: Float, velocityY: Float): Boolean {
            if (multi || layout.mode == ScrollMode.Paged) return false
            lastFling = Pt.Zero
            fling.fling(0, 0, velocityX.roundToInt(), velocityY.roundToInt(), -1000000, 1000000, -1000000, 1000000)
            postInvalidateOnAnimation()
            return true
        }
        override fun onDoubleTap(e: MotionEvent): Boolean {
            if (zoom > fit * 1.2f) layoutPage(null) else zoomAt(Pt(e.x, e.y), 2f)
            return true
        }
        override fun onSingleTapConfirmed(e: MotionEvent): Boolean {
            if (multi || !isAttachedToWindow || !hasWindowFocus() || e.downTime != tapTime ||
                contactPosition != ed.positionKey || layout !== ed.layout) return false
            val point = Pt(e.x, e.y)
            val touched = pageAt(point)
            if (touched != null) {
                focusPage(touched)
                rememberPosition()
                if (follow(local(point))) return true
            }
            if (ed.tool == Tool.Hand) performClick()
            return true
        }
        override fun onLongPress(e: MotionEvent) {
            if (gesture != Gesture.Navigate || multi || !hasWindowFocus() || contactPage !== ed.page ||
                contactPosition != ed.positionKey || e.downTime != tapTime) return
            val point = local(Pt(e.x, e.y))
            val layer = hit(point)
            if (layer == null) {
                if (ed.tool == Tool.Hand && paper.pdfIndex != null && paper.bounds.contains(point)) {
                    anchor = point
                    gesture = Gesture.Passage
                    ed.range = TextRange(paper.id, point, point)
                    if (stylus) feedback.start(Tool.Excerpt)
                }
                return
            }
            if (layer.id in paper.locked) return
            ed.use(Tool.Lasso)
            ed.selection = setOf(layer.id)
            showSelection()
            cancelGesture()
        }
    })

    private fun hit(p: Pt): Layer? {
        val radius = 8 * dp / zoom
        val area = sweepPath(listOf(p), 2 * radius)
        return paper.layers.asReversed().firstOrNull { it.bounds.pad(radius).contains(p) && it.path.intersects(area) }
    }
    private fun follow(p: Pt): Boolean {
        val link = hit(p)?.data?.optional("link")
        val pdf = assets.links.firstOrNull { it.box.contains(p) }
        val id = link?.optional("page")?.text("_0")
        val web = link?.optional("web")?.dict("_0")?.opt("relative")?.let(Uri::parse) ?: pdf?.url
        val destination = when {
            id != null -> ed.book.pages.indexOfFirst { it.id == id }
            pdf?.pageIndex != null -> ed.book.pages.indexOfFirst {
                it.pdfIndex == pdf.pageIndex && ed.book.pdf(it) == ed.book.pdf(paper)
            }
            else -> -1
        }
        return when {
            destination >= 0 -> { ed.go(destination); true }
            web != null && web.scheme in setOf("http", "https") && !web.host.isNullOrEmpty() -> { openUrl(web); true }
            else -> false
        }
    }

    override fun performClick(): Boolean {
        val handled = super.performClick()
        if (ed.tool != Tool.Hand || (gesture != Gesture.Idle && gesture != Gesture.Navigate)) return handled
        ed.toolbarVisible = !ed.toolbarVisible
        return true
    }

    override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) {
        super.onInitializeAccessibilityNodeInfo(info)
        if (ed.tool == Tool.Hand) {
            val label = if (ed.toolbarVisible) "隐藏工具栏" else "显示工具栏"
            info.addAction(AccessibilityNodeInfo.AccessibilityAction(AccessibilityNodeInfo.ACTION_CLICK, label))
        }
        val back = ed.layout.neighbour(ed.index, -1)
        val forward = ed.layout.neighbour(ed.index, 1)
        info.isScrollable = back != null || forward != null
        if (back != null) info.addAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_BACKWARD)
        if (forward != null) info.addAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_FORWARD)
    }

    override fun performAccessibilityAction(action: Int, arguments: Bundle?): Boolean {
        val delta = when (action) {
            AccessibilityNodeInfo.ACTION_SCROLL_FORWARD -> 1
            AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD -> -1
            else -> return super.performAccessibilityAction(action, arguments)
        }
        if (gesture != Gesture.Idle || ed.text != null || !hasWindowFocus()) return false
        val page = ed.layout.neighbour(ed.index, delta) ?: return false
        fling.forceFinished(true)
        ed.go(page)
        return true
    }

    override fun onHoverEvent(event: MotionEvent): Boolean {
        if (event.getToolType(0) != MotionEvent.TOOL_TYPE_STYLUS && event.getToolType(0) != MotionEvent.TOOL_TYPE_ERASER)
            return super.onHoverEvent(event)
        hover = if (event.actionMasked == MotionEvent.ACTION_HOVER_EXIT) null else local(Pt(event.x, event.y))
        invalidate()
        return true
    }
    override fun onGenericMotionEvent(event: MotionEvent): Boolean {
        if (event.actionMasked != MotionEvent.ACTION_SCROLL) return super.onGenericMotionEvent(event)
        if (gesture != Gesture.Idle || positionKey != ed.positionKey || layout !== ed.layout) return true
        tapTime = -1L
        fling.forceFinished(true)
        val delta = event.getAxisValue(MotionEvent.AXIS_VSCROLL)
        if (event.metaState and KeyEvent.META_CTRL_ON != 0) zoomAt(Pt(event.x, event.y), exp(delta * .12f))
        else {
            val x = event.getAxisValue(MotionEvent.AXIS_HSCROLL)
            origin += (if (layout.mode == ScrollMode.Horizontal) Pt(delta - x, 0f) else Pt(-x, delta)) * (dp * 48)
            position()
        }
        return true
    }

    private fun MotionEvent.isPen(i: Int) = getToolType(i) == MotionEvent.TOOL_TYPE_STYLUS ||
        getToolType(i) == MotionEvent.TOOL_TYPE_ERASER
    private fun MotionEvent.point(i: Int) = Pt(getX(i), getY(i))
    private fun begin(event: MotionEvent, i: Int) {
        fling.forceFinished(true)
        // 一帧内的下一次落笔必须基于已提交的页面，不能等待下一次重组。
        if (paper.id != ed.page.id || positionKey != ed.positionKey || layout !== ed.layout) return
        paper = ed.page
        style = ed.style
        selected = ed.selection
        finger = ed.finger
        pointer = event.getPointerId(i)
        stylus = event.isPen(i)
        multi = false
        t0 = event.eventTimeNanos
        if (stylus) {
            val device = event.device
            hasPressure = device?.getMotionRange(MotionEvent.AXIS_PRESSURE) != null
            hasTilt = device?.getMotionRange(MotionEvent.AXIS_TILT) != null
            hasOrientation = device?.getMotionRange(MotionEvent.AXIS_ORIENTATION) != null
        }
        down = event.point(i)
        prev = down
        val touched = pageAt(down)
        if (touched != null && touched != ed.index) {
            focusPage(touched)
            rememberPosition()
        }
        dragging = false
        tapTime = event.downTime
        contactPage = paper
        contactPosition = positionKey
        anchor = local(down)
        last = anchor
        hover = null
        val erase = event.getToolType(i) == MotionEvent.TOOL_TYPE_ERASER ||
            event.buttonState and MotionEvent.BUTTON_STYLUS_PRIMARY != 0
        actual = when {
            erase && style.tool != Tool.Hand -> ed.style(Tool.Erase)
            event.buttonState and MotionEvent.BUTTON_STYLUS_SECONDARY != 0 -> ed.style(Tool.Lasso)
            else -> style
        }
        val tool = actual.tool
        val canDraw = stylus || finger || event.getToolType(i) == MotionEvent.TOOL_TYPE_MOUSE ||
            tool in listOf(Tool.Text, Tool.Image, Tool.Lasso, Tool.Excerpt)
        gesture = when {
            !canDraw || tool == Tool.Hand || !paper.bounds.contains(anchor) -> Gesture.Navigate
            tool == Tool.Excerpt -> if (paper.pdfIndex == null) Gesture.Navigate else Gesture.Passage
            tool.isPen -> Gesture.Draw
            tool.isEraser -> Gesture.Erase
            tool.shape != null -> Gesture.Shape
            tool == Tool.Lasso && selected.isNotEmpty() && ed.selected.bounds().pad(8 * dp / zoom).contains(anchor) -> Gesture.Move
            tool == Tool.Lasso -> Gesture.Select
            else -> Gesture.Place
        }
        if (gesture == Gesture.Navigate) {
            taps.onTouchEvent(event)
            return
        }
        if (stylus) {
            feedback.start(tool)
            requestUnbufferedDispatch(event)
            if (gesture == Gesture.Draw && event.pointerCount == 1) {
                predictor = MotionPredictor(context).takeIf { it.isPredictionAvailable(event.deviceId, event.source) }
            }
        }
        track(event, i)
    }

    private fun addSamples(event: MotionEvent, i: Int, target: MutableList<Sample>, history: Boolean) {
        for (h in (if (history) 0 else event.historySize)..event.historySize) {
            val past = h < event.historySize
            fun axis(a: Int) = if (past) event.getHistoricalAxisValue(a, i, h) else event.getAxisValue(a, i)
            val time = if (past) event.getHistoricalEventTimeNanos(h) else event.eventTimeNanos
            val point = paper.bounds.clamp(local(Pt(axis(MotionEvent.AXIS_X), axis(MotionEvent.AXIS_Y))))
            val before = target.lastOrNull()
            val pressure = if (stylus && hasPressure) axis(MotionEvent.AXIS_PRESSURE).coerceIn(0f, 1f) else null
            val altitude = if (stylus && hasTilt) 90.radians - axis(MotionEvent.AXIS_TILT).coerceIn(0f, 90.radians) else null
            val orientation = if (stylus && hasOrientation) axis(MotionEvent.AXIS_ORIENTATION) - 90.radians else null
            if (before?.point == point && before.pressure == pressure && before.altitude == altitude &&
                before.azimuth == orientation) continue
            val seconds = max((time - t0) / 1_000_000_000.0, (before?.seconds ?: -.0001) + .0001)
            target += Sample(point, seconds, pressure, altitude, orientation)
        }
    }

    private fun track(event: MotionEvent, i: Int) {
        val p = event.point(i)
        last = paper.bounds.clamp(local(p))
        when (gesture) {
            Gesture.Navigate -> if (!multi) {
                taps.onTouchEvent(event)
                if (dragging || p.distance(down) > slop) {
                    origin += p - if (dragging) prev else down
                    dragging = true
                    position()
                }
            }
            Gesture.Draw -> {
                addSamples(event, i, raw, true)
                if (event.pointerCount > 1) predictor = null
                predictor?.record(event)
            }
            Gesture.Select, Gesture.Erase -> {
                addSamples(event, i, raw, true)
                val points = raw.map { it.point }
                if (gesture == Gesture.Select) preview = Path().apply { ring(points) }
                else {
                    val trail = sweepPath(points, actual.width)
                    preview = trail
                    if (actual.tool == Tool.Erase) {
                        val area = trail.box()
                        erased = paper.layers.filter { it.kind == Kind.Ink && it.id !in paper.locked &&
                            area.overlaps(it.bounds) && it.path.intersects(trail) }.mapTo(hashSetOf()) { it.id }
                    }
                }
            }
            Gesture.Move -> offset = Transform(last - anchor)
            Gesture.Passage -> ed.range = TextRange(paper.id, anchor, last)
            Gesture.Shape -> {
                val safe = paper.bounds.pad(-min(actual.width/2, min(paper.width, paper.height)/2))
                anchor = safe.clamp(anchor)
                if (actual.tool == Tool.Ruler) {
                    val angle = (atan2(last.y - anchor.y, last.x - anchor.x) / 15.radians).roundToInt() * 15
                    last = anchor + Pt(last.distance(anchor), 0f).rotate(angle.radians)
                }
                last = safe.clamp(last)
                preview = shape(actual.tool.shape!!, anchor, last)
            }
            else -> Unit
        }
        prev = p
        invalidate()
    }

    private fun finish() {
        if (contactPosition != ed.positionKey || layout !== ed.layout) return
        if (gesture != Gesture.Navigate && (contactPage !== ed.page || paper !== ed.page)) return
        when (gesture) {
            Gesture.Passage -> ed.range = TextRange(paper.id, anchor, last, finished = true)
            Gesture.Draw -> if (raw.isNotEmpty()) {
                val geometry = Pen.draw(raw, actual, true)
                ed.add(geometry.stroke(raw, actual))
            }
            Gesture.Shape -> paper.shapeLayer(actual, anchor, last)?.let { ed.add(it) }
            Gesture.Erase -> preview?.let { ed.erase(paper.erase(it, actual.tool == Tool.Partial), raw, actual) }
            Gesture.Select -> {
                val path = checkNotNull(preview)
                val box = path.box()
                val candidates = if (box.width + box.height < 12f * dp / zoom) listOfNotNull(hit(last))
                else paper.layers.filter { box.overlaps(it.bounds) && path.intersects(it.path) }
                ed.selection = candidates.mapTo(hashSetOf()) { it.id } - paper.locked
                if (ed.selection.isNotEmpty()) showSelection()
            }
            Gesture.Move -> if (prev.distance(down) < slop) showSelection()
                else offset?.let(ed::transformSelected)
            Gesture.Place -> if (actual.tool == Tool.Text) {
                val existing = hit(last)?.takeIf { it.kind == Kind.Text && it.id !in paper.locked }
                ed.text = TextEdit(paper, last, existing)
        } else ed.imagePosition = last
            Gesture.Navigate -> if (layout.mode == ScrollMode.Paged && zoom <= fit * 1.05f) {
                val move = if (multi) (focus ?: return) - (firstFocus ?: return) else prev - down
                val delta = if (abs(move.x) > abs(move.y)) move.x else move.y
                val next = layout.neighbour(ed.index, if (delta < 0) 1 else -1)
                if (abs(delta) > dp * 72 && next != null) ed.go(next)
            }
            else -> Unit
        }
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        val action = event.actionMasked
        val i = event.actionIndex
        if (action == MotionEvent.ACTION_CANCEL) {
            if (gesture == Gesture.Navigate) taps.onTouchEvent(event)
            pinch.onTouchEvent(event)
            cancelGesture()
            return true
        }
        if (action == MotionEvent.ACTION_DOWN) {
            cancelGesture()
            parent?.requestDisallowInterceptTouchEvent(true)
            if (!event.isPen(i)) pinch.onTouchEvent(event)
            begin(event, i)
            return true
        }
        if (action == MotionEvent.ACTION_POINTER_DOWN && !stylus && event.isPen(i)) {
            cancelGesture()
            begin(event, i)
            return true
        }
        if (!stylus) {
            if (action == MotionEvent.ACTION_POINTER_DOWN) {
                if (gesture != Gesture.Navigate) cancelGesture()
                gesture = Gesture.Navigate
                multi = true
                pointer = event.getPointerId(0)
                focus = (event.point(0) + event.point(1)) * .5f
                firstFocus = focus
                taps.onTouchEvent(event)
            }
            if (multi && action == MotionEvent.ACTION_MOVE && event.pointerCount >= 2) {
                val next = (event.point(0) + event.point(1)) * .5f
                focus?.let { origin += next - it }
                focus = next
                position()
            }
            pinch.onTouchEvent(event)
            if (multi && action == MotionEvent.ACTION_POINTER_UP) {
                if (event.pointerCount == 2) {
                    if (event.flags and MotionEvent.FLAG_CANCELED == 0) finish()
                    cancelGesture()
                } else {
                    val left = (0 until event.pointerCount).filter { it != i }
                    pointer = event.getPointerId(left.first())
                    focus = (event.point(left[0]) + event.point(left[1])) * .5f
                    firstFocus = focus
                }
                return true
            }
        }
        if (action == MotionEvent.ACTION_MOVE) {
            val index = event.findPointerIndex(pointer)
            if (index >= 0) track(event, index)
        }
        if (action == MotionEvent.ACTION_UP || action == MotionEvent.ACTION_POINTER_UP) {
            if (pointer == event.getPointerId(i)) {
                feedback.stop()
                if (event.flags and MotionEvent.FLAG_CANCELED == 0 && !(gesture == Gesture.Navigate && multi)) {
                    track(event, i)
                    finish()
                }
                cancelGesture()
            }
            if (action == MotionEvent.ACTION_UP) parent?.requestDisallowInterceptTouchEvent(false)
        }
        return true
    }

    fun cancelGesture() {
        feedback.stop()
        if (gesture == Gesture.Passage && ed.range?.finished != true) ed.clearPassage()
        pointer = -1
        contactPage = null
        stylus = false
        gesture = Gesture.Idle
        raw.clear()
        focus = null
        firstFocus = null
        predictor = null
        preview = null
        erased = emptySet()
        offset = null
        invalidate()
    }
    override fun onWindowFocusChanged(hasWindowFocus: Boolean) {
        super.onWindowFocusChanged(hasWindowFocus)
        if (!hasWindowFocus) {
            fling.forceFinished(true)
            cancelGesture()
        }
    }
    override fun onDetachedFromWindow() {
        removeCallbacks(saveReadingPosition)
        visiblePapers.clear()
        cancelGesture()
        super.onDetachedFromWindow()
    }

    private fun draft(): Path? {
        if (gesture != Gesture.Draw || raw.isEmpty()) return preview
        val event = predictor?.predict(System.nanoTime() + 8_000_000L)
        val values = if (event != null) {
            val points = ArrayList(raw)
            addSamples(event, 0, points, false)
            event.recycle()
            points
        } else raw
        return Pen.draw(values, actual, false).path()
    }
    private fun paintStatic(canvas: Canvas, sheet: Sheet, resources: PageAssets) {
        if (!canvas.isHardwareAccelerated) {
            painter.draw(canvas, sheet, resources)
            return
        }
        var record = visiblePapers[sheet.id]
        if (record == null || record.sheet !== sheet || record.assets !== resources || !record.node.hasDisplayList()) {
            record = VisiblePaper(sheet, resources, painter)
            visiblePapers[sheet.id] = record
        }
        canvas.drawRenderNode(record.node)
    }

    private fun paintPage(canvas: Canvas, path: Path?) {
        if (offset == null && erased.isEmpty()) paintStatic(canvas, paper, assets)
        else painter.draw(canvas, paper, assets, selected = selected, preview = offset, hidden = erased)
        canvas.save()
        canvas.clipRect(paper.bounds.rect)
        val line = linePaint(dp * 1.4f / zoom, accent)
        val shade = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = accent; alpha = 45 }
        for (box in ed.match) canvas.drawRect(box.rect, shade)
        for (box in selectedText) canvas.drawRect(box.rect, shade)
        highlighted?.let { id -> paper.layers.find { it.id == id }?.let { canvas.drawRect(it.bounds.pad(3f).rect, shade) } }
        if (selected.isNotEmpty()) {
            val objects = paper.layers.filter { it.id in selected }
            if (objects.isNotEmpty()) {
                canvas.save()
                offset?.let { canvas.concat(it.matrix) }
                canvas.drawRect(objects.bounds().pad(4 * dp / zoom).rect, line)
                canvas.restore()
            }
        }
        if (path != null) when (gesture) {
            Gesture.Draw -> canvas.drawPath(path, inkPaint(actual.color, actual.tool.brushKind))
            Gesture.Shape -> canvas.drawPath(path, linePaint(actual.width, inkColor(actual.color)))
            Gesture.Erase -> canvas.drawPath(path, shade)
            Gesture.Select -> {
                line.pathEffect = DashPathEffect(floatArrayOf(dp * 6 / zoom, dp * 4 / zoom), 0f)
                canvas.drawPath(path, shade)
                canvas.drawPath(path, line)
            }
            else -> Unit
        }
        if (gesture == Gesture.Erase) canvas.drawCircle(last.x, last.y, actual.width / 2, line)
        hover?.let { if (style.tool.isPen || style.tool.isEraser) canvas.drawCircle(it.x, it.y, max(dp*2/zoom, style.width/2), line) }
        canvas.restore()
    }
    override fun onDraw(canvas: Canvas) {
        canvas.drawColor(margin)
        if (layout !== ed.layout || positionKey != ed.positionKey) return
        val path = draft()
        val r = dp / zoom
        visiblePapers.keys.removeAll { id -> ed.visible.none { ed.book.pages[it].id == id } }
        for (index in ed.visible) {
            val sheet = ed.book.pages[index]
            val at = screen(layout.relative(ed.index, index))
            canvas.save()
            canvas.translate(at.x, at.y)
            canvas.scale(zoom, zoom)
            canvas.drawRect(-r, 2*r, sheet.width + r, sheet.height + 3*r, shadow)
            if (index == ed.index) paintPage(canvas, path)
            else paintStatic(canvas, sheet, loaded[sheet.id] ?: blank)
            canvas.restore()
        }
        if (loupe && (gesture == Gesture.Draw || gesture == Gesture.Erase || gesture == Gesture.Shape)) {
            val cursor = screen(last)
            val radius = min(72 * dp, min(width, height) / 5f)
            val x = cursor.x.coerceIn(radius, width - radius)
            val y = if (cursor.y < top + radius * 2.5f) cursor.y + radius * 1.5f else cursor.y - radius * 1.5f
            canvas.drawCircle(x, y, radius + 2 * dp, paperPaint)
            loupeClip.rewind()
            loupeClip.addCircle(x, y, radius, Path.Direction.CW)
            canvas.save()
            canvas.clipPath(loupeClip)
            canvas.translate(x, y)
            canvas.scale(zoom * 2.4f, zoom * 2.4f)
            canvas.translate(-last.x, -last.y)
            paintPage(canvas, path)
            canvas.restore()
            canvas.drawCircle(x, y, radius, linePaint(dp, accent))
        }
    }
}
