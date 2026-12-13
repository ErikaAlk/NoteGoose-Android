package click.erikaalk.notegoose

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import click.erikaalk.coloroskit.CoText
import click.erikaalk.coloroskit.bridge.SystemMaterial
import click.erikaalk.coloroskit.coClearFocusOnTap
import click.erikaalk.coloroskit.components.*
import click.erikaalk.coloroskit.material.CoMaterialSurface
import click.erikaalk.coloroskit.material.CoSmoothShape
import click.erikaalk.coloroskit.tokens.CoTokens
import kotlin.math.max
import kotlin.math.roundToInt

internal val editorForms = setOf(Panel.Paper, Panel.Link, Panel.Crop, Panel.BrushDetails, Panel.Insert, Panel.Export, Panel.Width)
internal val editorMenus = editorForms + setOf(Panel.Tools, Panel.Style, Panel.More, Panel.Layout, Panel.Audio, Panel.Passage,
    Panel.Pens, Panel.Dock, Panel.Books, Panel.Shapes)

private val menu = CoTokens.PopupMenu
private val bar = CoTokens.FloatingToolbar

internal fun Modifier.blockDuringForm(desk: Desk, ed: Editor): Modifier {
    if (desk.panel !in editorForms && !ed.colorInput) return this
    return clearAndSetSemantics { }.pointerInput(Unit) {
        awaitPointerEventScope {
            while (true) awaitPointerEvent(PointerEventPass.Initial).changes.forEach { it.consume() }
        }
    }
}

@Composable
internal fun EditorMenus(desk: Desk, ed: Editor, feedback: PenFeedback, top: Float, bottom: Float,
                         left: Float, anchors: MenuAnchors, compactHeight: Boolean) {
    val panel = desk.panel
    val frame = ed.selectionFrame
    val selected = ed.selection.isNotEmpty()
    if (ed.text != null || panel != null && panel !in editorMenus) return
    val close = { desk.panel = null }
    var section by remember(ed, ed.selection) { mutableStateOf(SelectionPage.Main) }
    val parent = {
        section = when (section) {
            SelectionPage.Transform -> SelectionPage.More
            else -> SelectionPage.Main
        }
    }
    var pageOptions by remember(panel == null) { mutableIntStateOf(0) }
    var fromMore by remember(panel == null) { mutableStateOf(false) }
    if (panel == Panel.More) SideEffect { fromMore = true }
    val back = {
        when (panel) {
            Panel.Paper, Panel.Layout, Panel.Crop -> desk.panel = Panel.More
            Panel.Insert, Panel.Audio, Panel.Export -> if (fromMore) desk.panel = Panel.More else close()
            Panel.BrushDetails, Panel.Width -> desk.panel = Panel.Style
            null -> if (section != SelectionPage.Main) parent() else ed.selection = emptySet()
            else -> close()
        }
    }
    BackHandler(panel != null || selected, back)
    if (panel == null && (!selected || frame == null)) return
    if (panel == Panel.Link && !selected) {
        LaunchedEffect(Unit) { close() }
        return
    }
    if (panel == Panel.Passage) {
        if (ed.passage == null) {
            LaunchedEffect(Unit) { close() }
            return
        }
        DisposableEffect(ed) {
            val passage = ed.passage
            onDispose { if (ed.passage === passage && ed.range == null) ed.clearPassage() }
        }
        if (frame == null) return
    }
    val density = LocalDensity.current
    val keyboard = WindowInsets.ime.getBottom(density)
    val safeTop = WindowInsets.statusBars.getTop(density)
    val safeBottom = max(keyboard, WindowInsets.navigationBars.getBottom(density))
    val fromTop = when (panel) {
        Panel.More, Panel.Layout, Panel.Paper, Panel.Crop, Panel.Export, Panel.Audio -> true
        Panel.Insert -> fromMore || anchors.active != "insert"
        else -> false
    }
    val anchor = anchors.rect
    val center = anchor?.center?.x?.minus(left)
    val target = if (panel == null || panel == Panel.Link || panel == Panel.Passage) frame else null
    if (panel in editorForms || ed.colorInput) {
        val originalPage = remember(ed, panel) { ed.page.id }
        if (originalPage != ed.page.id) {
            LaunchedEffect(Unit) { if (desk.panel == panel) close() }
            return
        }
        Box(Modifier.fillMaxSize().pointerInput(panel) { detectTapGestures { } })
    }

    // 菜单与画布共用坐标系。选区移动时隐藏菜单，松手后根据新位置排布。
    val placement = Modifier.layout { measurable, constraints ->
        val margin = bar.marginH.roundToPx()
        val gap = menu.anchorGap.roundToPx()
        val width = constraints.maxWidth
        val height = constraints.maxHeight
        val contentBottom = height - max(bottom.roundToInt(), keyboard)
        val overlay = contentBottom - top < CoTokens.Adaptive.sidePaneWidth.toPx()
        val start = (if (overlay) safeTop else top.roundToInt()) + gap
        val end = (if (overlay) height - safeBottom else contentBottom) - gap
        val room = (end - start).coerceAtLeast(0)
        val item = measurable.measure(constraints.copy(minWidth = 0, minHeight = 0,
            maxWidth = (width - 2 * margin).coerceAtLeast(0),
            maxHeight = minOf(room, CoTokens.Dialog.maxWidth.roundToPx(), if (overlay) room else (height * .55f).roundToInt())))
        layout(width, height) {
            val xMax = max(margin, width - margin - item.width)
            val yMax = max(start, end - item.height)
            var x = if (fromTop) xMax else ((center ?: width / 2f) - item.width / 2f).roundToInt()
            var y = if (fromTop || panel == Panel.Books) start else yMax
            if (panel != Panel.Books && !fromTop && target == null && anchor != null) {
                val right = (anchor.right - left).roundToInt() + gap
                val before = (anchor.left - left).roundToInt() - gap - item.width
                val down = anchor.bottom.roundToInt() + gap
                val up = anchor.top.roundToInt() - gap - item.height
                val side = if (anchors.active == "pens" || anchors.active == ed.writing.current?.id)
                    ed.writing.place.vertical else ed.writing.edge.vertical
                if ((side || down > yMax && up < start) && (right <= xMax || before >= margin)) {
                    x = if (right <= xMax && (before < margin || right < width / 2)) right else before
                    y = (anchor.center.y - item.height / 2).roundToInt()
                } else y = if (down <= yMax || up < start && anchor.center.y < (start + end) / 2) down else up
            }
            if (target != null) {
                val above = target.y.roundToInt() - gap - item.height
                val below = target.bottom.roundToInt() + gap
                val before = target.x.roundToInt() - gap - item.width
                val after = target.right.roundToInt() + gap
                x = (target.center.x - item.width / 2f).roundToInt()
                y = when {
                    above >= start -> above
                    below <= yMax -> below
                    after <= xMax || before >= margin -> {
                        x = if (after <= xMax) after else before
                        (target.center.y - item.height / 2f).roundToInt()
                    }
                    target.center.y > (start + end) / 2f -> start
                    else -> yMax
                }
            }
            item.place(x.coerceIn(margin, xMax), y.coerceIn(start, yMax))
        }
    }
    key(panel, if (panel == null) ed.selection else null) {
        Box(placement) {
            val radius = with(density) { menu.cornerRadius.toPx() }
            CoMaterialSurface(
                material = { context, dark -> SystemMaterial.Presets.floatingBar(context, dark)
                    .copy(cornerRadiusPx = radius, cornerWeight = menu.cornerWeight) },
                fallbackColor = CoTokens.Color.surfaceTop.current,
                shape = CoSmoothShape(menu.cornerRadius, menu.cornerWeight),
                fallbackElevation = CoTokens.Shadow.FallbackLevel2.elevation,
                fallbackShadowColor = CoTokens.Shadow.FallbackLevel2.color,
                modifier = Modifier.pointerInput(Unit) { detectTapGestures { } }
            ) {
                when (panel) {
                    null -> SelectionMenu(desk, ed, section, parent) { section = it }
                    Panel.Style -> QuickStyle(desk, ed)
                    Panel.Width -> NumericWidth(ed, back)
                    Panel.Books -> MenuContent(ed.book.title, close) {
                        if (compactHeight && desk.tabs.size > 1) BookTabs(desk, ed, anchors, Modifier, add = false)
                        for (book in desk.books.filter { it.removed == 0L && it.id != ed.book.id })
                            CoListItem(book.title, CoCardPosition.Full, onClick = { desk.open(book.id) })
                        if (desk.books.none { it.removed == 0L && it.id != ed.book.id }) Muted("资料库中没有其他笔记")
                    }
                    Panel.Dock -> MenuContent {
                        Chips {
                            for (edge in Edge.entries) CoChip(edge.title, ed.writing.edge == edge, {
                                ed.writing.dock(edge)
                                close()
                            })
                        }
                        Command("整理笔盒", Symbol.Tools) { desk.panel = Panel.Pens }
                        Command("书写工具", Symbol.Pen) { desk.panel = Panel.Tools }
                    }
                    Panel.Pens -> PenOrganizer(desk, ed, close)
                    Panel.Shapes -> MenuContent {
                        Chips {
                            for (shape in Tool.entries.filter { it.shape != null }) {
                                Command(shape.title, shape.icon, ed.tool == shape) {
                                    if (ed.tool == shape) desk.panel = Panel.Style
                                    else { ed.use(shape); close() }
                                }
                            }
                        }
                    }
                    Panel.BrushDetails -> StylePanel(ed, feedback, back)
                    Panel.Tools -> ToolsPanel(desk, ed, close)
                    Panel.More -> MorePanel(desk, ed, close, pageOptions) { pageOptions = it }
                    Panel.Layout -> LayoutPanel(ed, back)
                    Panel.Paper, Panel.Insert -> PaperPanel(desk, panel, close, back)
                    Panel.Crop -> CropPanel(ed, close, back)
                    Panel.Link -> LinkPanel(ed, close)
                    Panel.Export -> ExportPanel(desk, ed, back)
                    Panel.Audio -> AudioPanel(desk, ed, close)
                    Panel.Passage -> PassagePanel(ed, close)
                    else -> error("无效的编辑菜单")
                }
            }
        }
    }
}

@Composable
internal fun MenuContent(title: String? = null, close: (() -> Unit)? = null, accept: CoBarAction? = null,
                         body: @Composable ColumnScope.() -> Unit) {
    BoxWithConstraints(Modifier.width(CoTokens.Dialog.maxWidth)) {
        val editing = WindowInsets.ime.getBottom(LocalDensity.current) > 0
        val tight = editing && maxHeight < CoTokens.TopBar.height + bar.minHeight
        Column {
            if (title != null && !tight) CoPanelTitleBar(title, textAction(if (accept == null) "关闭" else "取消",
                click = checkNotNull(close)), accept)
            Column(Modifier.fillMaxWidth().weight(1f, fill = false).verticalScroll(rememberScrollState())
                .coClearFocusOnTap().padding(horizontal = bar.marginH, vertical = if (tight) 0.dp else bar.marginH),
                verticalArrangement = Arrangement.spacedBy(menu.listPaddingV), content = body)
        }
    }
}

private enum class SelectionPage { Main, More, Transform, Color }

@Composable
internal fun MenuAction(title: String, enabled: Boolean = true, delete: Boolean = false, click: () -> Unit) {
    val color = when {
        !enabled -> CoTokens.Color.label3.current
        delete -> CoTokens.Color.error.current
        else -> CoTokens.Color.label1.current
    }
    Box(Modifier.height(bar.height).widthIn(min = bar.textMinWidth)
        .clickable(enabled = enabled, role = Role.Button, onClick = click)
        .padding(horizontal = menu.itemPaddingV), contentAlignment = Alignment.Center) {
        CoText(title, style = bar.text, color = color, maxLines = 1)
    }
}

@Composable
private fun SelectionMenu(desk: Desk, ed: Editor, page: SelectionPage, parent: () -> Unit,
                          open: (SelectionPage) -> Unit) {
    val items = ed.selected
    if (items.isEmpty()) return
    val box = items.bounds()
    val text = items.singleOrNull()?.takeIf { it.kind == Kind.Text }
    val colorable = items.firstOrNull { it.kind != Kind.Image }
    val main = { open(SelectionPage.Main) }
    if (page == SelectionPage.Color && colorable != null) {
        MenuContent {
            ColorPicker(colorable.data.opt(colorable.colorKey) ?: "graphite.v1", ed, back = parent) {
                ed.recolor(it)
                main()
            }
        }
        return
    }
    key(page) {
        Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = bar.backgroundInset),
            verticalAlignment = Alignment.CenterVertically) {
            when (page) {
                SelectionPage.Main -> {
                    if (text != null) MenuAction("编辑") { ed.text = TextEdit(ed.page, box.center, text) }
                    MenuAction("剪切") { desk.copySelection(ed, cut = true) }
                    MenuAction("复制") { desk.copySelection(ed) }
                    if (colorable != null) MenuAction("颜色") { open(SelectionPage.Color) }
                    MenuAction("删除", delete = true, click = ed::deleteSelected)
                    MenuAction("更多") { open(SelectionPage.More) }
                }
                SelectionPage.More -> {
                    MenuAction("返回", click = main)
                    MenuAction("创建副本") {
                        val copy = ObjectCopy(items)
                        ed.paste(copy.layers, box.center + Pt(16f, 16f), copy.request(ed.page))
                    }
                    MenuAction("变换") { open(SelectionPage.Transform) }
                    if (items.singleOrNull()?.kind == Kind.Ink) MenuAction("识别图形") {
                        if (!ed.recognizeSelected()) desk.message = "没有识别出图形，已保留原笔迹"
                        main()
                    }
                    MenuAction("锁定") { ed.lock(ed.selection, true) }
                    MenuAction("链接") { desk.panel = Panel.Link }
                    MenuAction("收藏元素") { main(); desk.favoritePrompt(items) }
                    val sources = items.mapTo(hashSetOf()) { it.cueID }
                    val clip = ed.book.cues.firstOrNull { it.text("page") == ed.page.id && it.opt("stroke") in sources }?.dict("time")
                    if (clip != null && !desk.audio.recording) {
                        MenuAction("从这里播放录音") {
                            main()
                            desk.play(ed, ed.book.audio.single { it.id == clip.text("clip") }, clip.long("offsetMS"))
                        }
                    }
                    MenuAction("取消选择") { ed.selection = emptySet() }
                }
                SelectionPage.Transform -> {
                    MenuAction("返回", click = parent)
                    MenuAction("缩小", max(box.width, box.height) > 8f) {
                        ed.transformSelected(Transform.around(box.center, scale = 1 / 1.2f))
                    }
                    MenuAction("放大", box.width * 1.2f <= ed.page.width && box.height * 1.2f <= ed.page.height) {
                        ed.transformSelected(Transform.around(box.center, scale = 1.2f))
                    }
                    MenuAction("左旋") { ed.transformSelected(Transform.around(box.center, angle = (-15).radians)) }
                    MenuAction("右旋") { ed.transformSelected(Transform.around(box.center, angle = 15.radians)) }
                    MenuAction("置顶") { ed.order(true); main() }
                    MenuAction("置底") { ed.order(false); main() }
                }
                SelectionPage.Color -> Unit
            }
        }
    }
}
