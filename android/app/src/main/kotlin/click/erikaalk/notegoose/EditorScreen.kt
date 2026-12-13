package click.erikaalk.notegoose

import android.net.Uri
import androidx.activity.compose.LocalOnBackPressedDispatcherOwner
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.*
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import click.erikaalk.coloroskit.CoText
import click.erikaalk.coloroskit.coThemeColor
import click.erikaalk.coloroskit.components.*
import click.erikaalk.coloroskit.tokens.CoTokens

private val bar = CoTokens.FloatingToolbar
private val step = dockHeight + dockSpacing
internal val pageRailHeight = (dockHeight - dockSpacing) * 4 + dockSpacing * 2

@Composable
internal fun EditorScreen(desk: Desk, ed: Editor, feedback: PenFeedback, url: (Uri) -> Unit, leave: () -> Unit) {
    val density = LocalDensity.current
    val dispatcher = checkNotNull(LocalOnBackPressedDispatcherOwner.current).onBackPressedDispatcher
    val status = WindowInsets.statusBars.getTop(density)
    val inset = WindowInsets.navigationBars.getBottom(density)
    val visible = ed.toolbarVisible || ed.tool != Tool.Hand
    val reading = ed.tool == Tool.Hand
    val audio = desk.audio
    val live = audio.recording || audio.clip != null
    val accent = coThemeColor.primary.current.toArgb()
    val surface = CoTokens.Color.bgGrouped.current
    val pages = ed.book.pages
    val anchors = remember(ed) { MenuAnchors() }
    fun back() {
        if (desk.panel in editorMenus || ed.selection.isNotEmpty() || ed.colorInput) dispatcher.onBackPressed()
        else { feedback.stop(); leave() }
    }
    BoxWithConstraints(Modifier.fillMaxSize().background(surface)
        .windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal))) {
        val split = desk.reference?.takeIf { maxWidth >= 640.dp }?.let { if (it.id == ed.book.id) ed.book else it }
        Row(Modifier.fillMaxSize()) {
            if (split != null) {
                val index = minOf(desk.referenceIndex, split.pages.lastIndex)
                Box(Modifier.weight(1f).fillMaxHeight().padding(end = 4.dp).blockDuringForm(desk, ed)) {
                    PagePreview(desk, split, split.pages[index],
                        Modifier.fillMaxSize().statusBarsPadding().navigationBarsPadding().padding(top = 64.dp, bottom = 76.dp), 1700)
                    CoFloatingToolbar(listOf(listOf(
                        action("参考笔记上一页", Symbol.Prev, index > 0) { desk.referenceIndex = index - 1 },
                        action("关闭参考笔记", Symbol.Close) { desk.reference = null },
                        action("参考笔记下一页", Symbol.Next, index < split.pages.lastIndex) { desk.referenceIndex = index + 1 }
                    )), Modifier.align(Alignment.BottomCenter))
                }
            }
            var left by remember { mutableFloatStateOf(0f) }
            BoxWithConstraints(Modifier.weight(1f).fillMaxHeight().clipToBounds().onGloballyPositioned { left = it.boundsInRoot().left }) {
                val width = maxWidth
                val audioHeight = if (live) bar.minHeight else 0.dp
                val height = maxHeight - with(density) { (status + inset).toDp() } - audioHeight
                val short = height < CoTokens.Adaptive.sidePaneMediumHeight
                val shareBottom = height < step * 4
                // 横屏手机把低频操作留在“更多”，让书写工具和导航共用一行。
                val inline = !reading && (shareBottom || ed.writing.edge == Edge.Top &&
                    (width >= dockCell * 19 + dockSpacing * 8 || short && coIsExpanded(width)))
                val rail = height >= CoTokens.Adaptive.breakpoint && coIsExpanded(width) &&
                    (reading || ed.writing.edge !in listOf(Edge.Left, Edge.Bottom) &&
                        ed.writing.place.edge in listOf(Edge.Left, Edge.Right, Edge.Top))
                val tabs = if (desk.tabs.size > 1 && !short) bar.height else 0.dp
                val header = step + tabs + audioHeight
                val toolTop = if (!reading && !short && !inline && ed.writing.edge == Edge.Top) step else 0.dp
                val toolBottom = if (!reading && ed.writing.edge == Edge.Bottom) step else 0.dp
                val top = status + with(density) { (if (visible) header + toolTop else 0.dp).toPx() }
                val bottom = inset + with(density) { (if (visible && !rail && !short) step + toolBottom else 0.dp).toPx() }
                WritingSurface(desk, ed, feedback, accent, surface.toArgb(), top, bottom, Modifier.fillMaxSize(), url)
                val range = ed.layout.range(ed.index)
                val previous = ed.layout.neighbour(ed.index, -1)
                val next = ed.layout.neighbour(ed.index, 1)
                val number = if (range.first == range.last) "${ed.index + 1}" else "${range.first+1}–${range.last+1}"
                if (visible) Box(Modifier.fillMaxSize().blockDuringForm(desk, ed)
                    .statusBarsPadding().navigationBarsPadding().padding(dockSpacing)) {
                    var pagerWidth by remember { mutableStateOf(dockCell * 4 + dockSpacing) }
                    val pagerSpace = when {
                        rail -> PaddingValues()
                        shareBottom -> PaddingValues(end = pagerWidth + dockSpacing)
                        else -> PaddingValues(bottom = step)
                    }
                    WritingBars(desk, ed, anchors, inline, rail, tabs, pagerSpace,
                        Modifier.fillMaxSize().padding(top = audioHeight)) { tools ->
                        Column {
                            EditorHeader(desk, ed, anchors, width, inline && short, ::back, tools)
                            if (tabs > 0.dp) BookTabs(desk, ed, anchors, Modifier)
                        }
                    }
                    val pagerAlignment = when {
                        rail -> Alignment.BottomStart
                        shareBottom -> Alignment.BottomEnd
                        else -> Alignment.BottomCenter
                    }
                    DockSurface(Modifier.align(pagerAlignment).onSizeChanged {
                        if (shareBottom) pagerWidth = with(density) { it.width.toDp() }
                    }, rail) {
                        DockButton("上一页", if (rail) Symbol.Up else Symbol.Prev, enabled = previous != null) {
                            desk.panel = null; previous?.let { ed.go(it) }
                        }
                        val label = "$number / ${pages.size}"
                        Column(Modifier.height(dockHeight - dockSpacing).widthIn(min = dockHeight - dockSpacing)
                            .clickable(role = Role.Button) { desk.panel = Panel.Pages }
                            .clearAndSetSemantics { contentDescription = "页面管理，$label" },
                            verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
                            if (rail) {
                                CoText(number, style = CoTokens.Type.headlineXS, maxLines = 1)
                                Box(Modifier.width(bar.iconSize).height(CoTokens.Adaptive.divider).background(CoTokens.Color.divider.current))
                                Muted(pages.size.toString())
                            } else CoText(label, style = bar.text, maxLines = 1)
                        }
                        DockButton("下一页", if (rail) Symbol.Down else Symbol.Next, enabled = next != null) {
                            desk.panel = null; next?.let { ed.go(it) }
                        }
                        if (!shareBottom || width >= dockCell * 8) {
                            DockButton("添加页面", Symbol.AddPage, anchors.at("insert")) { anchors.toggle(desk, "insert", Panel.Insert) }
                        }
                    }
                }
                if (visible && live) AudioControls(desk, ed)
                if (ed.pagePull != PagePull.Idle) {
                    DockSurface(Modifier.align(Alignment.BottomCenter).navigationBarsPadding()
                        .padding(bottom = step + toolBottom + dockSpacing)
                        .semantics { liveRegion = LiveRegionMode.Polite }) {
                        CoText(if (ed.pagePull == PagePull.Ready) "松开添加新页面" else "继续拉动添加新页面",
                            Modifier.padding(horizontal = bar.iconSize, vertical = dockSpacing), style = bar.text)
                    }
                }
                EditorMenus(desk, ed, feedback, top, bottom, left, anchors, short)
            }
        }
    }
}

@Composable
private fun AudioControls(desk: Desk, ed: Editor) {
    val audio = desk.audio
    val group = buildList {
        if (audio.recording) {
            add(action("停止录音", Symbol.Stop, audio.elapsed >= 500L) { desk.finishRecording() })
            add(CoToolbarAction(clockLabel(audio.elapsed), { desk.panel = Panel.Audio }, key = "elapsed"))
            add(action("添加录音标记", Symbol.Bookmark) { audio.mark(ed.page.id, null); desk.message = "已标记" })
        } else {
            add(action(if (audio.playing) "暂停播放" else "继续播放",
                if (audio.playing) Symbol.Pause else Symbol.Play, audio.prepared) { audio.toggle() })
            add(CoToolbarAction(clockLabel(audio.elapsed), { desk.panel = Panel.Audio }, key = "elapsed"))
            add(action("停止播放", Symbol.Stop) { audio.stop() })
        }
    }
    CoFloatingToolbar(listOf(group), Modifier.statusBarsPadding().blockDuringForm(desk, ed))
}

@Composable
private fun EditorHeader(desk: Desk, ed: Editor, anchors: MenuAnchors, width: Dp, compact: Boolean, back: () -> Unit,
                         tools: @Composable () -> Unit) {
    val reading = ed.tool == Tool.Hand
    val expanded = coIsExpanded(width) && !compact
    fun section(panel: Panel) {
        if (desk.sidebar == panel) desk.sidebar = null else desk.panel = panel
    }
    val row = if (compact && !coIsExpanded(width)) Modifier.horizontalScroll(rememberScrollState())
        .width(dockCell * 10 + dockSpacing * 6) else Modifier.fillMaxWidth()
    Row(row, verticalAlignment = Alignment.CenterVertically) {
        DockSurface {
            DockButton("返回", Symbol.Prev, click = back)
            if (expanded) DockButton("目录和书签", Symbol.Sidebar, active = desk.sidebar == Panel.Outline) {
                section(Panel.Outline)
            }
            DockButton("打开笔记", Symbol.Notebooks, anchors.at("books").semantics {
                stateDescription = if (desk.pending > 0) "${ed.book.title}，保存中" else ed.book.title
            }, active = desk.panel == Panel.Books, enabled = !desk.audio.recording) {
                anchors.toggle(desk, "books", Panel.Books)
            }
        }
        Box(Modifier.weight(1f).padding(horizontal = dockSpacing), contentAlignment = Alignment.Center) { tools() }
        DockSurface {
            if (reading || width >= dockCell * 6 + dockSpacing * 4) DockButton(
                if (reading) "恢复书写" else "阅读模式", if (reading) Symbol.Pen else Symbol.Read) {
                desk.panel = null
                ed.toolbarVisible = true
                ed.use(if (reading) ed.previousPen else Tool.Hand)
            }
            if (!reading) {
                DockButton("撤销", Symbol.Undo, enabled = ed.canUndo) { desk.panel = null; ed.undo() }
                DockButton("恢复", Symbol.Redo, enabled = ed.canRedo) { desk.panel = null; ed.redo() }
            }
            if (expanded || reading) DockButton("查找", Symbol.Search, active = desk.sidebar == Panel.Find) { section(Panel.Find) }
            if (expanded) {
                DockButton("录音", Symbol.Microphone, anchors.at("audio"), desk.panel == Panel.Audio) {
                    anchors.toggle(desk, "audio", Panel.Audio)
                }
                DockButton("导出", Symbol.Export, enabled = !desk.audio.recording) { desk.panel = Panel.Export }
            }
            DockButton("更多", Symbol.More, active = desk.panel == Panel.More) {
                desk.panel = if (desk.panel == Panel.More) null else Panel.More
            }
        }
    }
}
