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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.draw.clip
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
import click.erikaalk.coloroskit.motion.coTouchMotion
import click.erikaalk.coloroskit.tokens.CoTokens
import kotlin.math.*

private val bar = CoTokens.FloatingToolbar
private val gap = bar.itemGap
internal val dockCell = bar.itemMinWidth + gap
private val cell = dockCell
internal val dockHeight = cell + gap * 2
internal val dockSpacing = gap * 2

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
internal fun BookTabs(desk: Desk, ed: Editor, anchors: MenuAnchors, modifier: Modifier, add: Boolean = true) {
    val active = ed.book.id
    Row(modifier.fillMaxWidth().height(bar.height).horizontalScroll(rememberScrollState())
        .padding(horizontal = gap), horizontalArrangement = Arrangement.spacedBy(gap),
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
        if (add) CoChipTab("另开笔记", false, { anchors.toggle(desk, "newTab", Panel.Books) }, anchors.at("newTab"), enabled = !desk.audio.recording,
            iconOnly = true, icon = { Mark(Symbol.Add, it) })
    }
}

@Composable
private fun Strip(vertical: Boolean, modifier: Modifier = Modifier, content: @Composable () -> Unit) {
    if (vertical) Column(modifier, horizontalAlignment = Alignment.CenterHorizontally) { content() }
    else Row(modifier, verticalAlignment = Alignment.CenterVertically) { content() }
}

@Composable
internal fun DockSurface(modifier: Modifier = Modifier, vertical: Boolean = false, content: @Composable () -> Unit) {
    val radius = with(LocalDensity.current) { (dockHeight / 2).toPx() }
    CoMaterialSurface(
        material = { context, dark -> SystemMaterial.Presets.floatingBar(context, dark).copy(cornerRadiusPx = radius) },
        fallbackColor = CoTokens.Color.surfaceTop.current,
        shape = CoSmoothShape(dockHeight / 2, CoTokens.PopupMenu.cornerWeight),
        fallbackElevation = CoTokens.Shadow.FallbackLevel2.elevation,
        fallbackShadowColor = CoTokens.Shadow.FallbackLevel2.color,
        modifier = modifier.pointerInput(Unit) { detectTapGestures { } }
    ) { Strip(vertical, Modifier.padding(gap), content) }
}

@Composable
internal fun DockButton(label: String, icon: Symbol, modifier: Modifier = Modifier,
                        active: Boolean = false, enabled: Boolean = true, ink: Color? = null, click: () -> Unit) {
    val tint = if (enabled) CoTokens.Color.label1.current else CoTokens.Color.label3.current
    Box(modifier.size(cell).coTouchMotion(enabled, deform = false, rubber = false)
        .clip(CoSmoothShape(cell / 2, CoTokens.PopupMenu.cornerWeight))
        .clickable(enabled = enabled, role = Role.Button, onClick = click)
        .semantics { contentDescription = label; if (active) selected = true }, contentAlignment = Alignment.Center) {
        Mark(icon, tint, size = bar.iconSize, ink = ink)
        if (active) Box(Modifier.align(Alignment.BottomCenter).padding(bottom = gap)
            .size(bar.iconSize - gap, gap).background(tint, CoSmoothShape(gap, CoTokens.PopupMenu.cornerWeight)))
    }
}

@Composable
private fun Along(vertical: Boolean, length: Dp, content: @Composable () -> Unit) {
    val scroll = rememberScrollState()
    val limit = length.coerceAtLeast(cell)
    Strip(vertical, if (vertical) Modifier.heightIn(max = limit).verticalScroll(scroll)
        else Modifier.widthIn(max = limit).horizontalScroll(scroll), content)
}

private fun wholeCells(length: Dp) = cell * (length / cell).toInt().coerceAtLeast(1)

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
internal fun WritingBars(desk: Desk, ed: Editor, anchors: MenuAnchors, inline: Boolean,
                         rail: Boolean, tabs: Dp, pagerSpace: PaddingValues, modifier: Modifier,
                         header: @Composable (@Composable () -> Unit) -> Unit) {
    val w = ed.writing
    val d = LocalDensity.current
    val edge = if (inline) Edge.Top else w.edge
    val vertical = edge.vertical
    var hint by remember { mutableStateOf<Edge?>(null) }
    BoxWithConstraints(modifier) {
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
            DockButton(tool.title, tool.icon, anchors.at(key), ed.tool == tool,
                ink = if (tool.isPen) Color(inkColor(ed.style(tool).color)) else null) {
                when {
                    ed.tool != tool -> { desk.panel = null; ed.use(tool) }
                    tool == Tool.Lasso || tool == Tool.Text -> { desk.panel = null; ed.use(ed.previousPen) }
                    tool == Tool.Image -> { desk.panel = null; ed.imagePosition = ed.anchor?.point ?: ed.page.bounds.center }
                    tool == Tool.Excerpt -> anchors.toggle(desk, key, Panel.Tools)
                    else -> anchors.toggle(desk, key, Panel.Style)
                }
            }
        }
        @Composable fun handleButton() {
            DockButton("工具栏位置", Symbol.Dock, anchors.at("dock").onGloballyPositioned { handle = it.boundsInRoot().center }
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
        }
        @Composable fun tools() {
            BoxWithConstraints(contentAlignment = Alignment.Center) {
                val length = if (vertical) maxHeight else maxWidth
                val brushes = if (length >= cell * 12 + bar.groupGap)
                    listOf(Tool.Pen, Tool.Ball, Tool.Fountain, ed.writingPen).distinct() else listOf(ed.writingPen)
                val tools = brushes + Tool.Marker + w.eraser + listOfNotNull(
                    Tool.Excerpt.takeIf { ed.page.pdfIndex != null }, Tool.Lasso, Tool.Text)
                val narrow = length < cell * (tools.size + 4) + dockSpacing + gap * 3
                val pin = narrow && length >= cell * 4 + dockSpacing
                DockSurface(vertical = vertical) {
                    handleButton()
                    if (pin) toolButton(ed.tool)
                    val room = length - cell * (if (pin) 3 else 2) - dockSpacing
                    Along(vertical, if (narrow) wholeCells(room) else room) {
                        for (tool in tools) if (!pin || tool != ed.tool) key(tool) {
                            if (tool == Tool.Text && !narrow) {
                                val line = CoTokens.Adaptive.divider
                                Box(Modifier.padding(gap).then(if (vertical) Modifier.size(bar.iconSize, line)
                                    else Modifier.size(line, bar.iconSize)).background(CoTokens.Color.divider.current))
                            }
                            toolButton(tool)
                        }
                        DockButton("图形和尺规", Symbol.Shapes, anchors.at("shapes"), ed.tool.shape != null) {
                            anchors.toggle(desk, "shapes", Panel.Shapes)
                        }
                        if (!pin || ed.tool != Tool.Image) toolButton(Tool.Image)
                    }
                    DockButton("书写工具", Symbol.Tools, anchors.at("tools"), desk.panel == Panel.Tools) {
                        anchors.toggle(desk, "tools", Panel.Tools)
                    }
                }
            }
        }
        header { if (inline) tools() }
        if (ed.tool == Tool.Hand) return@BoxWithConstraints
        val space = dockHeight + dockSpacing
        val headerHeight = space + tabs
        val body = Modifier.fillMaxSize().padding(top = headerHeight).padding(pagerSpace)
        if (!inline) Box(body, contentAlignment = location) { tools() }
        val pad = PaddingValues(start = if (edge == Edge.Left) space else 0.dp,
            top = if (edge == Edge.Top && !inline) space else 0.dp,
            end = if (edge == Edge.Right) space else 0.dp,
            bottom = if (edge == Edge.Bottom) space else 0.dp)
        BoxWithConstraints(body.padding(pad)) {
            val place = w.place
            val pens = w.group.pens
            val wideTray = maxWidth >= cell * (pens.size + 2) + dockSpacing
            val upright = place.vertical && maxHeight >= cell * 2 + dockSpacing &&
                (w.collapsed || !wideTray || maxHeight >= cell * 4 + dockSpacing)
            val available = if (rail && upright && place.edge == Edge.Left)
                (maxHeight - pageRailHeight).coerceAtLeast(0.dp) else maxHeight
            val extent = wholeCells((if (upright) available else maxWidth) - dockSpacing) + dockSpacing
            val compact = w.collapsed || extent < cell * 3 + gap * 2
            val count = if (compact) 2 else pens.size + 2
            val long = with(d) { minOf(extent, cell * count + gap * 2).toPx() }
            val short = with(d) { dockHeight.toPx() }
            val room = Offset(max(0f, constraints.maxWidth - if (upright) short else long),
                max(0f, with(d) { available.toPx() } - if (upright) long else short))
            var dragging by remember(place, room) { mutableStateOf<Offset?>(null) }
            val origin = if (!upright && place.edge?.vertical == true)
                Offset(place.offset(room).x, room.y) else place.offset(room)
            val destination = dragging?.let { trayPosition(it, room, place, with(d) { bar.marginH.toPx() }) }
            val position = destination?.offset(room) ?: origin
            DockSurface(Modifier.offset { IntOffset(position.x.roundToInt(), position.y.roundToInt()) }, upright) {
                DockButton(if (compact) "展开笔盒" else "收起笔盒", Symbol.Grip,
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
                if (!compact) DockButton("整理笔盒", Symbol.Tools, anchors.at("pens")) { anchors.toggle(desk, "pens", Panel.Pens) }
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
