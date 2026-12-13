package click.erikaalk.notegoose

import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.relocation.BringIntoViewRequester
import androidx.compose.foundation.relocation.bringIntoViewRequester
import androidx.compose.foundation.selection.selectable
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.*
import androidx.compose.ui.unit.*
import click.erikaalk.coloroskit.CoText
import click.erikaalk.coloroskit.bridge.SystemMaterial
import click.erikaalk.coloroskit.coThemeColor
import click.erikaalk.coloroskit.components.*
import click.erikaalk.coloroskit.material.CoMaterialSurface
import click.erikaalk.coloroskit.material.CoSmoothShape
import click.erikaalk.coloroskit.tokens.CoTokens
import kotlin.math.*

private val bar = CoTokens.FloatingToolbar
private val gap = bar.itemGap
private val cell = bar.height + gap

internal class MenuAnchors {
    private val items = mutableStateMapOf<String, Rect>()
    var active by mutableStateOf("")
    val rect get() = items[active]?.takeUnless { it.isEmpty }
    fun at(key: String) = Modifier.onGloballyPositioned { items[key] = it.boundsInRoot() }
    fun toggle(desk: Desk, key: String, panel: Panel) {
        desk.panel = if (active == key && desk.panel == panel) null else panel
        active = key
    }
}

@Composable
internal fun BookTabs(desk: Desk, ed: Editor, modifier: Modifier) {
    val active = ed.book.id
    Row(modifier.fillMaxWidth().height(bar.height).horizontalScroll(rememberScrollState())
        .padding(horizontal = bar.marginH), horizontalArrangement = Arrangement.spacedBy(gap),
        verticalAlignment = Alignment.CenterVertically) {
        for (id in desk.tabs) {
            val title = if (id == active) ed.book.title else desk.books.find { it.id == id }?.title ?: continue
            key(id) {
                val request = remember { BringIntoViewRequester() }
                CoChipTab(title, id == active, { if (id != active) desk.open(id) },
                    Modifier.widthIn(max = bar.textMaxWidth).bringIntoViewRequester(request), enabled = !desk.audio.recording)
                if (id == active) LaunchedEffect(id) { request.bringIntoView() }
                else CoChipTab("关闭标签《$title》", false, { desk.closeTab(id) }, iconOnly = true, icon = { Mark(Symbol.Close, it) })
            }
        }
        CoChipTab("打开笔记", false, { desk.panel = Panel.Books }, enabled = !desk.audio.recording,
            iconOnly = true, icon = { Mark(Symbol.Add, it) })
    }
}

@Composable
private fun Strip(vertical: Boolean, modifier: Modifier = Modifier, content: @Composable () -> Unit) {
    if (vertical) Column(modifier, horizontalAlignment = Alignment.CenterHorizontally) { content() }
    else Row(modifier, verticalAlignment = Alignment.CenterVertically) { content() }
}

@Composable
private fun Surface(modifier: Modifier, vertical: Boolean, content: @Composable () -> Unit) {
    val radius = with(LocalDensity.current) { (bar.height / 2).toPx() }
    CoMaterialSurface(
        material = { context, dark -> SystemMaterial.Presets.floatingBar(context, dark).copy(cornerRadiusPx = radius) },
        fallbackColor = CoTokens.Color.surfaceTop.current,
        shape = CoSmoothShape(bar.height / 2, CoTokens.PopupMenu.cornerWeight),
        fallbackElevation = CoTokens.Shadow.FallbackLevel2.elevation,
        fallbackShadowColor = CoTokens.Shadow.FallbackLevel2.color,
        modifier = modifier.pointerInput(Unit) { detectTapGestures { } }
    ) { Strip(vertical, Modifier.padding(gap), content) }
}

@Composable
private fun Button(label: String, icon: Symbol, modifier: Modifier = Modifier,
                   active: Boolean = false, enabled: Boolean = true, click: () -> Unit) {
    Box(modifier.size(cell), contentAlignment = Alignment.Center) {
        CoChipTab(label, active, click, enabled = enabled, iconOnly = true,
            icon = { Mark(icon, if (active) coThemeColor.primary.current else it) })
    }
}

@Composable
private fun Along(vertical: Boolean, length: Dp, content: @Composable () -> Unit) {
    val scroll = rememberScrollState()
    val limit = length.coerceAtLeast(cell)
    Strip(vertical, if (vertical) Modifier.heightIn(max = limit).verticalScroll(scroll)
        else Modifier.widthIn(max = limit).horizontalScroll(scroll), content)
}

private fun nearest(values: Map<Edge, Float>, previous: Edge?): Edge {
    val best = values.minBy { it.value }
    return if (previous != null && values[previous] == best.value) previous else best.key
}

internal fun trayPosition(origin: Offset, room: Offset, previous: TrayPlace, threshold: Float): TrayPlace {
    val x = origin.x.coerceIn(0f, room.x)
    val y = origin.y.coerceIn(0f, room.y)
    val edges = buildMap {
        if (room.x > 0f) { put(Edge.Left, x); put(Edge.Right, room.x - x) }
        if (room.y > 0f) { put(Edge.Top, y); put(Edge.Bottom, room.y - y) }
    }
    if (edges.isEmpty()) return previous
    val closest = nearest(edges, previous.edge)
    val edge = closest.takeIf { edges.getValue(it) <= threshold * (if (it == previous.edge) 2 else 1) }
    return TrayPlace(edge, edge?.vertical ?: previous.vertical, x / max(1f, room.x), y / max(1f, room.y))
}

private fun TrayPlace.offset(room: Offset) = Offset(
    when (edge) { Edge.Left -> 0f; Edge.Right -> room.x; else -> x * room.x },
    when (edge) { Edge.Top -> 0f; Edge.Bottom -> room.y; else -> y * room.y })

@Composable
internal fun WritingBars(desk: Desk, ed: Editor, anchors: MenuAnchors, top: Float, bottom: Float) {
    val w = ed.writing
    val d = LocalDensity.current
    val ime = WindowInsets.ime.getBottom(d)
    val edge = w.edge
    val vertical = edge.vertical
    var hint by remember { mutableStateOf<Edge?>(null) }
    val size = cell + gap * 2
    val tools = listOf(ed.writingPen, Tool.Marker, w.eraser, Tool.Lasso, Tool.Text, Tool.Image,
        Tool.Line, Tool.Rectangle, Tool.Ellipse, Tool.Ruler) + if (ed.page.pdfIndex != null) listOf(Tool.Excerpt) else emptyList()
    BoxWithConstraints(Modifier.fillMaxSize().padding(top = with(d) { top.toDp() },
        bottom = with(d) { max(bottom.roundToInt(), ime).toDp() }).padding(gap)) {
        val length = if (vertical) maxHeight else maxWidth
        val narrow = length < cell * (tools.size + 4) + gap * 2
        val fixed = if (narrow) 4 else 3
        val location = when (edge) {
            Edge.Top -> Alignment.TopCenter
            Edge.Bottom -> Alignment.BottomCenter
            Edge.Left -> Alignment.CenterStart
            Edge.Right -> Alignment.CenterEnd
        }
        val width = constraints.maxWidth.toFloat()
        val height = constraints.maxHeight.toFloat()
        var handle by remember { mutableStateOf(Offset.Zero) }
        var root by remember { mutableStateOf(Offset.Zero) }
        Box(Modifier.fillMaxSize().onGloballyPositioned { root = it.boundsInRoot().topLeft })
        @Composable fun toolButton(tool: Tool) {
            val key = tool.name
            Button(tool.title, tool.icon, anchors.at(key), ed.tool == tool) {
                when {
                    ed.tool != tool -> { desk.panel = null; ed.use(tool) }
                    tool == Tool.Lasso || tool == Tool.Text -> { desk.panel = null; ed.use(ed.previousPen) }
                    tool == Tool.Image -> { desk.panel = null; ed.imagePosition = ed.anchor?.point ?: ed.page.bounds.center }
                    tool == Tool.Excerpt -> anchors.toggle(desk, key, Panel.Tools)
                    else -> anchors.toggle(desk, key, Panel.Style)
                }
            }
        }
        Surface(Modifier.align(location), vertical) {
            Button("工具栏位置", Symbol.Dock, anchors.at("dock").onGloballyPositioned { handle = it.boundsInRoot().center }
                .pointerInput(width, height, edge) {
                    var cursor = Offset.Zero
                    detectDragGestures(onDragStart = { desk.panel = null; cursor = handle - root },
                        onDragCancel = { hint = null }, onDragEnd = { hint?.let(w::dock); hint = null }) { change, delta ->
                        change.consume()
                        cursor += delta
                        hint = nearest(mapOf(Edge.Left to cursor.x, Edge.Right to width - cursor.x,
                            Edge.Top to cursor.y, Edge.Bottom to height - cursor.y), edge)
                    }
                }) { anchors.toggle(desk, "dock", Panel.Dock) }
            Button("撤销", Symbol.Undo, enabled = ed.canUndo) { desk.panel = null; ed.undo() }
            Button("恢复", Symbol.Redo, enabled = ed.canRedo) { desk.panel = null; ed.redo() }
            if (narrow) toolButton(ed.tool)
            Along(vertical, length - cell * fixed - gap * 2) {
                for (tool in tools) if (!narrow || tool != ed.tool) key(tool) { toolButton(tool) }
                Button("书写工具", Symbol.Tools, anchors.at("tools")) { anchors.toggle(desk, "tools", Panel.Tools) }
            }
        }
        val space = size + gap
        val pad = PaddingValues(start = if (edge == Edge.Left) space else 0.dp,
            top = if (edge == Edge.Top) space else 0.dp, end = if (edge == Edge.Right) space else 0.dp,
            bottom = if (edge == Edge.Bottom) space else 0.dp)
        BoxWithConstraints(Modifier.fillMaxSize().padding(pad)) {
            val place = w.place
            val upright = place.vertical
            val extent = if (upright) maxHeight else maxWidth
            val compact = w.collapsed || extent < cell * 3 + gap * 2
            val pens = w.group.pens
            val count = if (compact) 2 else pens.size + 2
            val long = with(d) { minOf(extent, cell * count + gap * 2).toPx() }
            val short = with(d) { size.toPx() }
            val room = Offset(max(0f, constraints.maxWidth - if (upright) short else long),
                max(0f, constraints.maxHeight - if (upright) long else short))
            var dragging by remember(place, room) { mutableStateOf<Offset?>(null) }
            val origin = place.offset(room)
            val destination = dragging?.let { trayPosition(it, room, place, with(d) { bar.marginH.toPx() }) }
            val position = destination?.offset(room) ?: origin
            Surface(Modifier.offset { IntOffset(position.x.roundToInt(), position.y.roundToInt()) }, upright) {
                Button(if (compact) "展开笔盒" else "收起笔盒", Symbol.Grip,
                    Modifier.pointerInput(place, room) {
                        detectDragGestures(onDragStart = { desk.panel = null; dragging = origin },
                            onDragCancel = { dragging = null; hint = null }, onDragEnd = {
                                dragging?.let { w.move(trayPosition(it, room, place, bar.marginH.toPx())) }
                                dragging = null
                                hint = null
                            }) { change, delta ->
                            change.consume()
                            dragging = (dragging ?: origin) + delta
                            hint = trayPosition(dragging!!, room, place, bar.marginH.toPx()).edge
                        }
                    }) { desk.panel = null; w.collapse() }
                Along(upright, extent - cell * (if (compact) 1 else 2) - gap * 2) {
                    val current = w.current?.takeIf { it.style.tool == ed.previousPen }
                        ?: PenSlot("current", ed.style(ed.previousPen))
                    for (pen in if (compact) listOf(current) else pens) key(pen.id) {
                        val request = remember { BringIntoViewRequester() }
                        val active = (w.current == pen || compact) && ed.tool == pen.style.tool
                        if (active) LaunchedEffect(room, pen.id) { request.bringIntoView() }
                        val style = pen.style
                        val color = palette[style.color] ?: style.color
                        val label = "$color${style.tool.title}，${millimeters(style.width)}"
                        Box(anchors.at(pen.id).size(cell).bringIntoViewRequester(request), contentAlignment = Alignment.Center) {
                            val shape = CoSmoothShape(bar.height / 2, CoTokens.PopupMenu.cornerWeight)
                            val primary = coThemeColor.primary.current
                            Column(Modifier.fillMaxSize().then(if (active) Modifier.border(gap / 2, primary, shape) else Modifier)
                                .selectable(active, role = Role.Tab) {
                                    if (active) anchors.toggle(desk, pen.id, Panel.Style)
                                    else {
                                        desk.panel = null
                                        if (pen.id == "current") ed.use(ed.previousPen) else ed.pick(pen)
                                    }
                                }.semantics { contentDescription = label },
                                horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
                                Dot(style.color)
                                CoText("%.2f".format(style.width * MM_PER_POINT), style = CoTokens.Type.bodyXS,
                                    color = if (active) primary else CoTokens.Color.label1.current, maxLines = 1)
                            }
                        }
                    }
                }
                if (!compact) Button("整理笔盒", Symbol.Tools, anchors.at("pens")) { anchors.toggle(desk, "pens", Panel.Pens) }
            }
        }
        hint?.let {
            val at = when (it) {
                Edge.Top -> Alignment.TopCenter
                Edge.Bottom -> Alignment.BottomCenter
                Edge.Left -> Alignment.CenterStart
                Edge.Right -> Alignment.CenterEnd
            }
            Box(Modifier.align(at).then(if (it.vertical) Modifier.fillMaxHeight().width(gap)
                else Modifier.fillMaxWidth().height(gap)).background(coThemeColor.primary.current))
        }
    }
}
