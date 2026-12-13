package click.erikaalk.notegoose

import android.net.Uri
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.dp
import click.erikaalk.coloroskit.coThemeColor
import click.erikaalk.coloroskit.components.*
import click.erikaalk.coloroskit.tokens.CoTokens

private fun brush(ed: Editor, desk: Desk, tool: Tool): CoToolbarAction =
    CoToolbarAction(tool.title, {
        if (ed.tool == tool) {
            desk.panel = when {
                tool.isPen || tool.isEraser || tool.shape != null -> Panel.Style
                tool == Tool.Lasso && ed.selection.isNotEmpty() -> Panel.Selection
                else -> Panel.Tools
            }
        } else ed.use(tool)
    }, icon = { tint ->
        Mark(tool.icon, if (ed.tool == tool) coThemeColor.primary.current else tint)
    })

@Composable
internal fun EditorScreen(desk: Desk, ed: Editor, feedback: PenFeedback, url: (Uri) -> Unit, leave: () -> Unit) {
    val density = LocalDensity.current
    val status = WindowInsets.statusBars.getTop(density)
    val inset = WindowInsets.navigationBars.getBottom(density)
    val visible = ed.toolbarVisible || ed.tool != Tool.Hand
    val reading = ed.tool == Tool.Hand
    val audio = desk.audio
    val live = audio.recording || audio.clip != null
    val accent = coThemeColor.primary.current.toArgb()
    val surface = CoTokens.Color.bgGrouped.current
    val pages = ed.book.pages
    val active = ed.tool
    BoxWithConstraints(Modifier.fillMaxSize().background(surface)) {
        val large = maxWidth >= 700.dp && desk.reference == null
        val top = status + with(density) { (if (visible) if (live) 111.dp else 52.dp else 0.dp).toPx() }
        val bottom = inset + with(density) { (if (visible) 70.dp else 0.dp).toPx() }
        val split = desk.reference?.takeIf { maxWidth >= 640.dp }?.let { if (it.id == ed.book.id) ed.book else it }
        Row(Modifier.fillMaxSize()) {
            if (split != null) {
                val index = minOf(desk.referenceIndex, split.pages.lastIndex)
                Box(Modifier.weight(1f).fillMaxHeight().padding(end = 4.dp)) {
                    PagePreview(desk, split, split.pages[index],
                        Modifier.fillMaxSize().statusBarsPadding().navigationBarsPadding().padding(top = 64.dp, bottom = 76.dp), 1700)
                    CoFloatingToolbar(listOf(listOf(
                        action("参考笔记上一页", Symbol.Prev, index > 0) { desk.referenceIndex = index - 1 },
                        action("关闭参考笔记", Symbol.Close) { desk.reference = null },
                        action("参考笔记下一页", Symbol.Next, index < split.pages.lastIndex) { desk.referenceIndex = index + 1 }
                    )), Modifier.align(Alignment.BottomCenter))
                }
            }
            BoxWithConstraints(Modifier.weight(1f).fillMaxHeight()) {
                WritingSurface(desk, ed, feedback, accent, surface.toArgb(), top, bottom, Modifier.fillMaxSize(), url)
                val range = ed.layout.range(ed.index)
                val previous = ed.layout.neighbour(ed.index, -1)
                val next = ed.layout.neighbour(ed.index, 1)
                val number = if (range.first == range.last) "${ed.index + 1}" else "${range.first+1}–${range.last+1}"
                val pageNav = listOf(
                    action("上一页", Symbol.Prev, previous != null) { previous?.let { ed.go(it) } },
                    CoToolbarAction("$number / ${pages.size}", { desk.panel = Panel.Pages }, key = "pages"),
                    action("下一页", Symbol.Next, next != null) { next?.let { ed.go(it) } }
                )
                val nav = action("页面管理", Symbol.Pages) { desk.panel = Panel.Pages }
                val tools = action("书写工具", Symbol.Tools) { desk.panel = Panel.Tools }
                val pen = brush(ed, desk, ed.writingPen)
                val erase = brush(ed, desk, if (active == Tool.Partial) Tool.Partial else Tool.Erase)
                val expanded = large && maxWidth >= 980.dp
                val other = when {
                    !active.isPen && !active.isEraser && !reading -> active
                    else -> Tool.Marker
                }
                val history = listOf(
                    action("撤销", Symbol.Undo, ed.canUndo) { ed.undo() },
                    action("恢复", Symbol.Redo, ed.canRedo) { ed.redo() }
                )
                val main = buildList {
                    if (expanded) {
                        for (tool in Tool.entries) if (tool.isPen) add(brush(ed, desk, tool))
                        add(erase)
                    } else {
                        add(pen)
                        if (large || other == Tool.Marker) add(brush(ed, desk, Tool.Marker))
                        if (other != Tool.Marker) add(brush(ed, desk, other))
                        add(erase)
                        if (large && other != Tool.Lasso) add(brush(ed, desk, Tool.Lasso))
                        if (large && other != Tool.Text) add(brush(ed, desk, Tool.Text))
                        add(tools)
                    }
                }
                val groups = when {
                    reading -> listOf(pageNav + action("恢复书写", Symbol.Pen) {
                        ed.toolbarVisible = true
                        ed.use(ed.previousPen)
                    })
                    ed.selection.isNotEmpty() -> listOf(listOf(
                        action("取消选择", Symbol.Close) { ed.selection = emptySet() },
                        action("复制", Symbol.Copy) { desk.copySelection(ed) },
                        action("收藏元素", Symbol.Star) { desk.favoritePrompt(ed.selected) },
                        action("锁定", Symbol.Lock) { ed.lock(ed.selection, true) },
                        action("删除所选内容", Symbol.Trash, click = ed::deleteSelected),
                        action("编辑所选内容", Symbol.More) { desk.panel = Panel.Selection }))
                    expanded -> listOf(history + buildList {
                        add(brush(ed, desk, Tool.Lasso))
                        add(brush(ed, desk, Tool.Text))
                        if (other !in listOf(Tool.Marker, Tool.Lasso, Tool.Text)) add(brush(ed, desk, other))
                        add(tools)
                    }, main, pageNav)
                    large -> listOf(history, main, pageNav)
                    maxWidth >= 444.dp -> listOf(main, pageNav)
                    maxWidth >= 340.dp -> listOf(main + listOf(nav, action("添加页面", Symbol.Add) { desk.panel = Panel.Insert }))
                    else -> listOf(listOf(pen, erase, tools, nav))
                }
                CoFloatingToolbar(groups, Modifier.align(Alignment.BottomCenter), visible = visible,
                    arrangement = CoToolbarArrangement.Packed)
            }
        }
        if (visible) {
            val more = bar("更多", Symbol.More) { desk.panel = Panel.More }
            val actions = when {
                reading -> listOf(bar("查找", Symbol.Search) { desk.panel = Panel.Find },
                    bar("目录和书签", Symbol.Bookmark) { desk.panel = Panel.Outline }, more)
                large -> listOf(bar("阅读模式", Symbol.Hand) { ed.use(Tool.Hand) },
                    bar("添加页面", Symbol.Add) { desk.panel = Panel.Insert }, more)
                else -> listOf(bar("撤销", Symbol.Undo, ed.canUndo) { ed.undo() },
                    bar("恢复", Symbol.Redo, ed.canRedo) { ed.redo() }, more)
            }
            val label = if (desk.pending > 0) "${ed.book.title} · 保存中" else ed.book.title
            CoTopBar(label, navigation = back { feedback.stop(); leave() }, actions = actions,
                scrolledPx = { if (ed.zoomPercent > 100) 128f else 0f })
            if (live) {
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
                CoFloatingToolbar(listOf(group), Modifier.statusBarsPadding().padding(top = 52.dp))
            }
        }
    }
}
