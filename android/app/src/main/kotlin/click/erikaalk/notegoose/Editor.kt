package click.erikaalk.notegoose

import android.content.SharedPreferences
import android.util.Base64
import androidx.compose.runtime.*
import kotlin.math.*

internal data class Anchor(val pageID: String, val point: Pt, val zoom: Float, val align: Pt = Pt(.5f, .5f)) {
    fun record() = fields("pageID" to pageID, "point" to point.record(), "zoom" to zoom, "alignment" to align.record())
    companion object {
        fun read(fields: Fields) = Anchor(fields.text("pageID"), fields.dict("point").point,
            fields.float("zoom"), fields.dict("alignment").point)
    }
}

internal class TextEdit(
    val page: Sheet, val origin: Pt, val previous: Layer? = null,
    val conflict: Boolean = false, val baseline: Fields? = previous?.data
) {
    val body = mutableStateOf(TextBody(previous?.data))
    val format = mutableStateOf(TextFormat.from(previous?.data))
    val width = mutableFloatStateOf(previous?.data?.dict("frame")?.float("width") ?: min(280f, page.width))
}

internal class Editor(
    initial: Book, saved: Fields?, private val prefs: SharedPreferences,
    private var history: History,
    private val write: (Book, Book, PageRequest?, String, String) -> Unit,
    private val replay: (Editor, Boolean) -> Unit,
    private val remember: (String, Anchor) -> Unit,
    private val mark: (String, String?) -> Unit
) {
    var book by mutableStateOf(initial)
        private set
    var index by mutableIntStateOf(initial.pages.indexOfFirst { it.id == saved?.opt("pageID") }.coerceAtLeast(0))
        private set
    val page get() = book.pages[index]
    var layout by mutableStateOf(ReadingLayout(initial.pages,
        ScrollMode.valueOf(prefs.getString("scrollMode", null) ?: ScrollMode.Vertical.name),
        Spread.valueOf(prefs.getString("spread", null) ?: Spread.One.name)))
        private set
    var visible by mutableStateOf(listOf(index))
    var target by mutableStateOf(saved?.let(Anchor::read)?.takeIf { it.pageID == page.id }?.let {
        it.copy(point = page.original.into(page.map.mapping)(it.point))
    }, referentialEqualityPolicy())
    var anchor: Anchor? = target
    private val pageViews = mutableMapOf<String, Anchor>()
    var zoomPercent by mutableIntStateOf(100)
    var positionKey by mutableIntStateOf(0)
        private set
    var pagePull by mutableStateOf(PagePull.Idle)
    var selection by mutableStateOf(emptySet<String>())
    var selectionFrame by mutableStateOf<BoxPt?>(null)
    var pageSelection by mutableStateOf<Set<String>?>(null)
    val selected get() = page.layers.filter { it.id in selection }
    private val styles = mutableStateMapOf<Tool, BrushStyle>()
    private fun readStyle(s: String) = BrushStyle.read(Base64.decode(s, Base64.NO_WRAP).fields())
    private fun encode(style: BrushStyle) = Base64.encodeToString(style.stored().binary(), Base64.NO_WRAP)
    private val toolKey = "tool.${initial.id}"
    var tool by mutableStateOf(Tool.valueOf(prefs.getString(toolKey, null) ?: prefs.getString("tool", null) ?: Tool.Pen.name))
        private set
    var previousPen = Tool.valueOf(prefs.getString("$toolKey.pen", null) ?: prefs.getString("pen", null) ?: Tool.Pen.name)
        private set
    var writingPen by mutableStateOf(Tool.valueOf(prefs.getString("$toolKey.writing", null) ?: prefs.getString("writingPen", null)
        ?: if (previousPen == Tool.Marker) Tool.Pen.name else previousPen.name))
        private set
    var finger by mutableStateOf(prefs.getBoolean("finger", false))
        private set
    var magnifier by mutableStateOf(prefs.getBoolean("magnifier", false))
        private set
    var favorites by mutableStateOf(prefs.getStringSet("pens", emptySet()).orEmpty().sorted().map(::readStyle))
        private set
    var text by mutableStateOf<TextEdit?>(null)
    var interacting = false
    var imagePosition by mutableStateOf<Pt?>(null)
    var match by mutableStateOf<List<BoxPt>>(emptyList())
    var range by mutableStateOf<TextRange?>(null)
    var passage by mutableStateOf<Passage?>(null)
    fun clearPassage() {
        range = null
        passage = null
    }
    var canUndo by mutableStateOf(history.undo)
        private set
    var canRedo by mutableStateOf(history.redo)
        private set
    var toolbarVisible by mutableStateOf(true)
    var colorInput by mutableStateOf(false)
    val writing = Writing(prefs, initial.id)
    val style get() = style(tool)
    init {
        for (tool in Tool.entries) {
            styles[tool] = prefs.getString(tool.name, null)?.let(::readStyle) ?: tool.defaults
        }
        if (writing.followsPaper) matchPaper() else writing.current?.let { pen ->
            val marker = previousPen == Tool.Marker
            restorePen(pen)
            if (tool.isPen && tool != Tool.Marker) tool = pen.style.tool
            if (tool == Tool.Marker || marker && !tool.isPen) previousPen = Tool.Marker
        }
    }

    fun style(tool: Tool) = styles.getValue(tool)
    fun configure(style: BrushStyle) {
        if (writing.followsPaper && style.tool == writingPen) writing.choose(writing.current)
        styles[style.tool] = style
        val pen = writing.current
        if (pen != null && pen.style.tool == style.tool) {
            writing.update(writing.group.pens.map { if (it.id == pen.id) it.copy(style = style) else it })
            return
        }
        prefs.edit().putString(style.tool.name, encode(style)).apply()
    }
    fun startOnDarkPaper() {
        matchPaper()
        tool = writingPen
        previousPen = writingPen
        prefs.edit().putString(toolKey, tool.name).putString("$toolKey.pen", previousPen.name).apply()
    }
    private fun matchPaper() {
        val ink = writing.paperPen(page.dark)
        styles[ink.tool] = ink
        writingPen = ink.tool
        if (previousPen != Tool.Marker) previousPen = ink.tool
        if (tool.isPen && tool != Tool.Marker) tool = ink.tool
    }
    private fun restorePen(pen: PenSlot) {
        styles[pen.style.tool] = pen.style
        previousPen = pen.style.tool
        if (previousPen != Tool.Marker) writingPen = previousPen
    }
    fun pick(pen: PenSlot) {
        writing.choose(pen)
        restorePen(pen)
        use(pen.style.tool)
    }
    fun toggleLasso() = use(if (tool == Tool.Lasso) previousPen else Tool.Lasso)
    fun use(tool: Tool) {
        clearPassage()
        val currentPen = if (writing.followsPaper) writingPen else writing.current?.style?.tool
        if (tool.isPen && tool != Tool.Marker && currentPen != tool) writing.choose(null)
        if (tool.isEraser) writing.eraser(tool)
        if (tool.isPen) previousPen = tool
        if (tool.isPen && tool != Tool.Marker) writingPen = tool
        if (this.tool != tool) selection = emptySet()
        this.tool = tool
        if (tool != Tool.Excerpt) prefs.edit().putString(toolKey, tool.name).putString("$toolKey.pen", previousPen.name)
            .putString("$toolKey.writing", writingPen.name).apply()
    }
    fun toggleFavorite(item: BrushStyle) {
        favorites = if (item in favorites) favorites - item else favorites + item
        prefs.edit().putStringSet("pens", favorites.mapTo(linkedSetOf(), ::encode)).apply()
    }
    fun finger(on: Boolean) {
        finger = on
        prefs.edit().putBoolean("finger", on).apply()
    }
    fun magnify(on: Boolean) {
        magnifier = on
        prefs.edit().putBoolean("magnifier", on).apply()
    }
    fun savePosition() {
        anchor?.takeIf { it.pageID == page.id && it.zoom > 0f }?.let {
            remember(book.id, it.copy(point = page.original.canonical(page.map.mapping.source(it.point))))
        }
    }
    fun arrange(mode: ScrollMode, spread: Spread) {
        if (mode == layout.mode && spread == layout.spread) return
        prefs.edit().putString("scrollMode", mode.name).putString("spread", spread.name).apply()
        layout = ReadingLayout(book.pages, mode, spread)
        go(index)
    }
    fun followPage(to: Int) {
        if (to == index) return
        anchor?.let { pageViews[it.pageID] = it }
        clearPassage()
        mark(book.pages[to].id, null)
        val dark = page.dark
        index = to
        if (writing.followsPaper && dark != page.dark) matchPaper()
        selection = emptySet()
        match = emptyList()
    }
    fun go(to: Int, destination: Anchor? = null, boxes: List<BoxPt> = emptyList()) {
        require(to in book.pages.indices)
        anchor?.takeIf { it.pageID != book.pages[to].id }?.let { pageViews[it.pageID] = it }
        clearPassage()
        if (to != index) mark(book.pages[to].id, null)
        index = to
        if (writing.followsPaper) matchPaper()
        visible = listOf(to)
        selection = emptySet()
        match = boxes
        target = destination
        anchor = destination
        positionKey++
    }
    fun center(point: Pt = page.bounds.center, factor: Float = 0f) =
        go(index, Anchor(page.id, page.bounds.clamp(point), factor))
    private fun show(fresh: Book, focus: Int, availability: History) {
        val old = book
        val oldPage = page
        require(fresh.id == old.id && fresh.revision == old.revision + 1 && focus in fresh.pages.indices)
        book = fresh
        if (old.pages.size != fresh.pages.size || fresh.pages.indices.any {
            val a = old.pages[it]
            val b = fresh.pages[it]
            a.id != b.id || a.width != b.width || a.height != b.height
        }) layout = ReadingLayout(fresh.pages, layout.mode, layout.spread)
        val newPage = fresh.pages[focus]
        if (oldPage.id != newPage.id) {
            go(focus, pageViews[newPage.id])
        } else if (oldPage.map.plist != newPage.map.plist) {
            val transform = oldPage.map.mapping.into(newPage.map.mapping)
            go(focus, anchor?.let { it.copy(point = newPage.bounds.clamp(transform(it.point))) })
        } else {
            index = focus
            if (writing.followsPaper && oldPage.dark != newPage.dark) matchPaper()
            selection = selection.intersect(newPage.layers.map { it.id }.toSet()) - newPage.locked
        }
        history = availability
        canUndo = history.undo
        canRedo = history.redo
    }
    private fun change(next: Book, action: PageRequest?, focus: Int = index) {
        if (next == book) return
        val old = book
        val previous = page.id
        show(next.copy(revision = old.revision + 1), focus, if (action == null) history else History(true, false))
        write(old, book, action, previous, page.id)
    }
    fun metadata(next: Book) = change(next, null)
    fun undo() { if (canUndo) replay(this, false) }
    fun redo() { if (canRedo) replay(this, true) }
    fun replayed(result: Replay) = show(result.book, result.focus, result.history)

    private fun replace(next: Sheet, action: PageRequest) {
        require(next.id == page.id)
        if (next.map.plist !== page.map.plist &&
            next.layers.any { it.kind == Kind.Shape && !it.data.validShapeEndpoints() }) return
        change(book.replace(next), action)
    }
    fun add(layer: Layer, passage: Passage? = null) {
        val action = when (layer.kind) {
            Kind.Ink -> if (passage == null) PageRequest("addStroke", layer.id, fields())
                else page.command("highlightPassage", "text" to passage.text, "boxes" to passage.boxes.map { it.record() },
                    "color" to layer.data.text("inkColor"))
            Kind.Text -> page.command("createTextBox", "box" to layer.data, target = layer.id)
            Kind.Shape -> page.command("createShape", "object" to layer.data, target = layer.id)
            Kind.Image -> page.command("insertImage", "object" to layer.data, target = layer.id)
        }
        replace(page.adding(layer), action)
        if (layer.kind == Kind.Ink) mark(page.id, layer.id)
    }
    fun convert(stroke: Layer, shape: Layer) {
        require(stroke in page.layers && stroke.kind == Kind.Ink && stroke.id !in page.locked)
        val linked = shape.update("androidInkSource" to stroke.cueID)
        val next = page.copy(layers = page.layers.map { if (it === stroke) linked else it }, implicitOrder = false)
        val selected = stroke.id in selection
        replace(next, page.command("recognizeShape", "stroke" to stroke.id, target = shape.id))
        if (selected) selection = setOf(shape.id)
    }
    fun erase(next: Sheet, trail: List<Sample>, style: BrushStyle) {
        if (next === page) return
        val remaining = next.layers.mapTo(hashSetOf()) { it.id }
        val removed = page.layers.filterNot { it.id in remaining }
        val action = if (style.tool == Tool.Partial) page.command("partialErase",
            "trail" to trail.map { it.point.record() }, "wholeIDs" to removed.map { it.id }.ifEmpty { null }, "radius" to style.width / 2)
        else if (removed.any { it.kind == Kind.Shape })
            page.command("deleteObjects", "refs" to removed.map { it.ref })
        else page.command("eraseStrokes", "ids" to removed.map { it.id })
        replace(next, action)
    }
    fun attach(take: Take) = change(take.attach(book), page.command("attachAudio", "clip" to take.clip, target = take.clip.id))
    fun removeAudio(clip: Fields) {
        val next = book.copy(audio = book.audio - clip, cues = book.cues.filterNot { it.dict("time").text("clip") == clip.id })
        change(next, page.command("removeAudio", "clip" to clip.id, target = clip.id))
    }
    fun finishText(layer: Layer) {
        val edit = checkNotNull(text)
        check(page === edit.page)
        if (layer === edit.previous) {
            text = null
            return
        }
        if (edit.previous != null) {
            check(edit.previous.id == layer.id && edit.previous in page.layers)
            require(layer.id !in page.locked)
            replace(page.copy(layers = page.layers.map { if (it.id == layer.id) layer else it }),
                page.command("updateTextBox", "before" to edit.previous.data, "after" to layer.data,
                    name = "editTextBox", target = layer.id))
        } else add(layer)
        text = null
        use(Tool.Lasso)
        selection = setOf(layer.id)
    }
    fun paste(objects: List<Layer>, point: Pt, action: PageRequest) {
        if (objects.isEmpty()) return
        val ids = objects.associate { it.id to uuid() }
        val box = objects.bounds()
        val scale = fitScale(box)
        val half = Pt(min(page.width, box.width * scale), min(page.height, box.height * scale)) * .5f
        val x = point.x.coerceIn(half.x, page.width - half.x)
        val y = point.y.coerceIn(half.y, page.height - half.y)
        val move = Transform(Pt(x, y) - box.center * scale, scale = scale)
        val bounds = page.visibleBounds
        val copies = objects.map { it.duplicate(ids).transform(move, bounds) }
        if (copies.any { it.kind == Kind.Shape && !it.data.validShapeEndpoints() }) return
        val pasted = if (page.implicitOrder && copies.all { it.kind == Kind.Ink }) {
            val above = page.layers.indexOfFirst { it.kind > Kind.Ink }
            val at = if (above < 0) page.layers.size else above
            page.copy(layers = page.layers.toMutableList().apply { addAll(at, copies) })
        } else page.copy(layers = page.layers + copies, implicitOrder = false)
        replace(pasted, action)
        use(Tool.Lasso)
        selection = ids.values.toSet()
    }
    private fun fitScale(box: BoxPt): Float {
        val margin = min(.002f, min(page.width, page.height) / 1000)
        return minOf(1f, (page.width - margin) / max(.001f, box.width), (page.height - margin) / max(.001f, box.height))
    }
    fun transformSelected(t: Transform) {
        if (selection.isEmpty()) return
        val box = selected.map { it.transform(t) }.bounds()
        val fit = fitScale(box)
        val half = Pt(box.width, box.height) * (.5f * fit)
        val at = Pt(box.center.x.coerceIn(half.x, page.width - half.x), box.center.y.coerceIn(half.y, page.height - half.y))
        val adjusted = t.copy(scale = t.scale * fit, offset = (t.offset - box.center) * fit + at)
        val bounds = page.visibleBounds
        val refs = selected.map { it.ref }
        val action = when {
            t.angle != 0f -> page.command("rotateObjects", "refs" to refs, "degrees" to t.angle.degrees)
            t.scale != 1f -> page.command("scaleObjects", "refs" to refs, "factor" to t.scale)
            else -> page.command("moveObjects", "refs" to refs, "delta" to adjusted.offset.record())
        }
        val changed = selected.associate { it.id to it.transform(adjusted, bounds) }
        if (changed.values.any { it.kind == Kind.Shape && !it.data.validShapeEndpoints() }) return
        updateSelected(action) { changed.getValue(it.id) }
    }
    private fun updateSelected(action: PageRequest, block: (Layer) -> Layer?) {
        if (selection.isEmpty()) return
        val result = page.layers.mapNotNull { if (it.id in selection && it.id !in page.locked) block(it) else it }
        replace(page.copy(layers = result), action)
    }
    fun deleteSelected() = updateSelected(page.command("deleteObjects", "refs" to selected.map { it.ref })) { null }
    fun recolor(color: String) = updateSelected(page.command("recolorObjects",
        "refs" to selected.map { it.ref }, "color" to color)) { it.recolor(color) }
    fun link(target: Fields?) {
        val objectRef = selected.first()
        updateSelected(page.command("setObjectLink", "ref" to objectRef.ref, "target" to target, target = objectRef.id)) {
            it.update("link" to target)
        }
    }
    fun order(front: Boolean) {
        val (chosen, rest) = page.layers.partition { it.id in selection }
        if (chosen.isEmpty()) return
        val target = if (front) chosen.last() else chosen.first()
        val order = if (front) rest + chosen else chosen + rest
        if (order == page.layers) return
        replace(page.copy(layers = order, implicitOrder = false),
            page.command("reorderLayer", "target" to target.ref, "order" to page.layers.map { it.ref },
                "move" to if (front) "front" else "back", target = target.id))
    }
    fun lock(ids: Set<String>, locked: Boolean) {
        replace(page.copy(locked = if (locked) page.locked + ids else page.locked - ids),
            page.command("setLocked", "refs" to page.layers.filter { it.id in ids }.map { it.ref }, "locked" to locked))
    }
    fun insert(pages: List<Sheet>, at: Int = index + 1, focus: Int = at) {
        val next = book.pages.toMutableList().apply { addAll(at, pages) }
        val inserted = pages.single()
        change(book.withPages(next), PageRequest("insertPage", inserted.id,
            fields("relativeTo" to page.id, "side" to if (at == index) "before" else "after",
                "template" to inserted.paper), "insert"), focus)
    }
    private fun continuation() = Sheet.blank(page.ruling, page.width, page.height, page.dark)

    fun finishStroke(samples: List<Sample>, brush: BrushStyle, formed: Layer?) {
        val ink = Pen.draw(samples, brush, true).stroke(samples, brush)
        // 先记加页，再记原页笔迹。撤销时先移除笔迹，保留已备好的空白页。
        if (Option.Continue in writing.options && index == book.pages.lastIndex && page.pdfIndex == null &&
            samples.any { it.point.y >= page.height * .6f }) {
            insert(listOf(continuation()), focus = index)
        }
        add(ink)
        if (formed != null) convert(ink, formed)
    }

    fun canPullPage(from: Sheet) = Option.Swipe in writing.options && tool != Tool.Hand &&
        page === from && page === book.pages.last()

    fun pullPage(from: Sheet) {
        if (!canPullPage(from)) return
        val next = continuation()
        val view = anchor
        insert(listOf(next))
        if (view != null && layout.mode != ScrollMode.Paged) {
            val horizontal = layout.mode == ScrollMode.Horizontal
            val point = if (horizontal) Pt(0f, view.point.y) else Pt(view.point.x, 0f)
            val align = if (horizontal) Pt(.12f, view.align.y) else Pt(view.align.x, .12f)
            go(index, Anchor(next.id, point, view.zoom, align))
        }
    }
    fun insertPdf(source: Book) {
        val pages = source.pages.map { it.copy(meta = it.meta.update("assetHash" to source.pdf(it))) }
        val next = book.pages.toMutableList().apply { addAll(index+1, pages) }
        var meta = book.meta
        source.meta.optional("contents")?.let { incoming ->
            val old = meta.optional("contents") ?: fields()
            meta = meta.update("contents" to old.update(
                "headings" to old.list("headings") + incoming.list("headings"),
                "sources" to (old.strings("sources") + incoming.strings("sources")).distinct()))
        }
        change(book.withPages(next).copy(meta = meta), PageRequest("insertPDFPages", page.id,
            fields("relativeTo" to page.id, "side" to "after", "hash" to source.meta.text("sourceHash"),
                "indices" to pages.map { requireNotNull(it.pdfIndex) }), "insertPDF"), index + 1)
    }
    fun duplicatePages(selected: Set<String>) {
        val originals = book.pages.filter { it.id in selected }
        require(originals.isNotEmpty() && originals.size == selected.size)
        val ids = newIds(originals)
        val at = book.pages.indexOfLast { it.id in selected } + 1
        val next = book.pages.toMutableList().apply { addAll(at, originals.map { it.duplicate(ids) }) }
        val cues = book.cues + book.cues.filter { it.text("page") in selected }.map { it.duplicateCue(ids) }
        val request = PageRequest("copyPages", originals.last().id, fields("_0" to originals.map { it.id }), "duplicatePages")
        change(book.copy(pages = next, cues = cues.sortedBy { it.dict("time").long("offsetMS") }), request, at)
    }
    fun deletePages(selected: Set<String>) {
        val removed = book.pages.filter { it.id in selected }
        val next = book.pages.filterNot { it.id in selected }
        require(next.isNotEmpty() && removed.isNotEmpty() && removed.size == selected.size)
        val at = next.indexOfFirst { it.id == page.id }
        val focus = if (at >= 0) at else min(next.lastIndex, book.pages.take(index).count { it.id !in selected })
        val request = PageRequest("deletePages", removed.first().id, fields("_0" to removed.map { it.id }), "deletePages")
        change(book.withPages(next), request, focus)
    }
    fun movePages(selected: Set<String>, to: Int) {
        val (moving, kept) = book.pages.partition { it.id in selected }
        require(moving.isNotEmpty() && moving.size == selected.size && to in 0..kept.size)
        val next = kept.toMutableList().apply { addAll(to, moving) }
        val request = PageRequest("movePages", moving.first().id, fields("_0" to moving.map { it.id }, "to" to to), "movePages")
        change(book.copy(pages = next), request, to)
    }
    fun movePage(at: Int, to: Int) {
        val next = book.pages.toMutableList().apply { add(to, removeAt(at)) }
        val id = book.pages[at].id
        change(book.copy(pages = next), PageRequest("movePage", id, fields("_0" to id, "to" to to), "move"), to)
    }
    fun cover(at: Int) = metadata(book.copy(meta = book.meta.update("coverPageID" to book.pages[at].id)))
    fun paper(rule: Ruling, dark: Boolean = page.dark) {
        if (page.ruling != rule || page.dark != dark) {
            val (sheet, action) = page.changePaper(rule, dark)
            replace(sheet, action)
        }
    }
    fun rotatePage(degrees: Int) {
        replace(page.remap(Mapping(page.crop, Math.floorMod(page.rotation + degrees, 360))),
            page.command("rotatePage", "clockwise" to (degrees > 0)))
    }
    fun crop(visible: BoxPt) {
        val from = page.map.mapping
        val box = boxOf(from.source(Pt(visible.x, visible.y)), from.source(Pt(visible.right, visible.bottom)))
        replace(page.remap(Mapping(box, page.rotation)), page.command("resizePage", "bounds" to visible.record()))
    }
    fun restoreCrop() = replace(page.remap(Mapping(page.retained, page.rotation)),
        page.command("resizePage", "bounds" to page.map.mapping.canonical(page.retained).record()))
    fun bookmark(name: String) {
        val view = anchor ?: Anchor(page.id, page.bounds.center, 1f)
        val src = page.original.canonical(page.retained).clamp(page.original.canonical(page.map.mapping.source(view.point)))
        val item = fields("id" to uuid(), "title" to name, "point" to src.record(),
            "zoom" to view.zoom.coerceAtLeast(.01f), "alignment" to view.align.record())
        replace(page.copy(meta = page.meta.update("bookmarks" to page.meta.list("bookmarks") + item)),
            page.command("updateBookmark", "after" to item, target = item.id))
    }
    fun removeBookmark(at: Int, id: String) {
        val sheet = book.pages[at]
        val marks = sheet.meta.list("bookmarks").filterNot { it.id == id }
        change(book.replace(sheet.copy(meta = sheet.meta.update("bookmarks" to marks.ifEmpty { null }))),
            sheet.command("updateBookmark", "before" to sheet.meta.list("bookmarks").single { it.id == id }, target = id))
    }
    fun heading(name: String) {
        val contents = book.meta.optional("contents") ?: fields("sources" to emptyList<String>())
        val item = fields("id" to uuid(), "title" to name, "depth" to 0, "pageID" to page.id,
            "point" to (anchor?.point ?: page.bounds.center).record(), "mapping" to page.map)
        val updated = contents.update("headings" to contents.list("headings") + item)
        change(book.copy(meta = book.meta.update("contents" to updated)),
            page.command("editContents", "before" to book.meta.optional("contents"), "after" to updated))
    }
}
