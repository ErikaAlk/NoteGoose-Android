package click.erikaalk.notegoose

import android.net.Uri
import androidx.activity.compose.LocalOnBackPressedDispatcherOwner
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.dp
import click.erikaalk.coloroskit.coThemeColor
import click.erikaalk.coloroskit.components.*
import click.erikaalk.coloroskit.tokens.CoTokens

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
    fun toggle(menu: Panel) {
        desk.panel = if (desk.panel == menu) null else menu
    }
    BoxWithConstraints(Modifier.fillMaxSize().background(surface)) {
        val large = maxWidth >= 700.dp && desk.reference == null
        val header = if (live) 111.dp else 52.dp
        val top = status + with(density) { (if (visible) header + CoTokens.FloatingToolbar.height else 0.dp).toPx() }
        val bottom = inset + with(density) { (if (visible) 70.dp else 0.dp).toPx() }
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
            BoxWithConstraints(Modifier.weight(1f).fillMaxHeight().onGloballyPositioned { left = it.boundsInRoot().left }) {
                WritingSurface(desk, ed, feedback, accent, surface.toArgb(), top, bottom, Modifier.fillMaxSize(), url)
                val range = ed.layout.range(ed.index)
                val previous = ed.layout.neighbour(ed.index, -1)
                val next = ed.layout.neighbour(ed.index, 1)
                val number = if (range.first == range.last) "${ed.index + 1}" else "${range.first+1}–${range.last+1}"
                val pageNav = listOf(
                    action("上一页", Symbol.Prev, previous != null) { desk.panel = null; previous?.let { ed.go(it) } },
                    CoToolbarAction("$number / ${pages.size}", { desk.panel = Panel.Pages }, key = "pages"),
                    action("下一页", Symbol.Next, next != null) { desk.panel = null; next?.let { ed.go(it) } }
                )
                val navigation = if (reading) pageNav + action("恢复书写", Symbol.Pen) {
                        desk.panel = null
                        ed.toolbarVisible = true
                        ed.use(ed.previousPen)
                    } else pageNav
                Box(Modifier.fillMaxSize().blockDuringForm(desk, ed)) {
                    CoFloatingToolbar(listOf(navigation), Modifier.align(Alignment.BottomCenter), visible = visible,
                        arrangement = CoToolbarArrangement.Packed)
                    if (!reading) WritingBars(desk, ed, anchors, top, bottom)
                }
                EditorMenus(desk, ed, feedback, top, bottom, left, anchors)
            }
        }
        if (visible) {
            val more = bar("更多", Symbol.More) { toggle(Panel.More) }
            val actions = when {
                reading -> listOf(bar("查找", Symbol.Search) { desk.panel = Panel.Find },
                    bar("目录和书签", Symbol.Bookmark) { desk.panel = Panel.Outline }, more)
                large -> listOf(bar("阅读模式", Symbol.Hand) { desk.panel = null; ed.use(Tool.Hand) },
                    bar("添加页面", Symbol.Add) { desk.panel = Panel.Insert }, more)
                else -> listOf(bar("阅读模式", Symbol.Hand) { desk.panel = null; ed.use(Tool.Hand) }, more)
            }
            val label = if (desk.pending > 0) "${ed.book.title} · 保存中" else ed.book.title
            CoTopBar(label, navigation = back {
                if (desk.panel in editorMenus || ed.selection.isNotEmpty() || ed.colorInput) dispatcher.onBackPressed()
                else { feedback.stop(); leave() }
            }, actions = if (desk.panel in editorForms || ed.colorInput) emptyList() else actions,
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
                CoFloatingToolbar(listOf(group), Modifier.statusBarsPadding().padding(top = 52.dp).blockDuringForm(desk, ed))
            }
            BookTabs(desk, ed, Modifier.statusBarsPadding().padding(top = header).blockDuringForm(desk, ed))
        }
    }
}
