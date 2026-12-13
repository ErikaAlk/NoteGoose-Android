package click.erikaalk.notegoose

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.lazy.grid.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.activity.compose.BackHandler
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import click.erikaalk.coloroskit.CoText
import click.erikaalk.coloroskit.coClearFocusOnTap
import click.erikaalk.coloroskit.coThemeColor
import click.erikaalk.coloroskit.components.*
import click.erikaalk.coloroskit.tokens.CoTokens
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.text.DateFormat
import java.util.Date

internal fun Desk.favoritePrompt(layers: List<Layer>) {
    prompt = Prompt("收藏元素", layers.singleOrNull()?.title ?: "组合元素") { name -> saveElement(name, layers) }
}

internal fun Desk.rename(id: String, name: String) {
    panel = null
    prompt = Prompt("重命名笔记", name) { title ->
        editInfo(id) { it.copy(meta = it.meta.update("title" to title)) }
    }
}
internal fun Desk.tags(id: String, values: List<String>) {
    panel = null
    prompt = Prompt("编辑标签", values.joinToString("，"), "用逗号分隔标签", allowEmpty = true) { raw ->
        val next = raw.split(',', '，').map { it.trim() }.filter { it.isNotEmpty() }.distinctBy(::tagKey)
        editInfo(id) { it.copy(tags = next) }
    }
}

@Composable
private fun Settings(desk: Desk, feedback: PenFeedback) {
    CoCardGroup {
        item("手指书写", trailing = CoTrailing.Switch(desk.finger) { desk.writingSettings(finger = it) })
        item("书写放大镜", trailing = CoTrailing.Switch(desk.magnifier) { desk.writingSettings(magnifier = it) })
    }
    Spacer(Modifier.height(16.dp))
    CoCardGroup {
        item("手写笔模拟震感", summary = if (feedback.enabled) feedback.status else null,
            trailing = CoTrailing.Switch(feedback.enabled, feedback::enable))
        if (feedback.installed) item("Stylo2 Haptics", trailing = CoTrailing.Arrow, onClick = feedback::openSettings)
        item("检查手写笔", enabled = feedback.enabled, onClick = { feedback.refresh() })
    }
    Spacer(Modifier.height(16.dp))
    CoCardGroup {
        item("关于墨鹅笔记", trailing = CoTrailing.Arrow, onClick = { desk.panel = Panel.About })
    }
}

private val notices = mapOf(
    "Google Ink" to listOf("GoogleInk.txt"),
    "Abseil" to listOf("Abseil-20260526.txt"),
    "dd-plist" to listOf("dd-plist.txt"),
    "PDFBox Android" to listOf("PdfBox-Android.txt", "PdfBox-Android-LICENSE.txt"),
    "FFmpegKit Min" to listOf("FFmpegKit-NOTICE.txt", "FFmpegKit-LICENSE.txt", "GPLv3.txt")
)

@Composable
internal fun Section(desk: Desk, panel: Panel, feedback: PenFeedback, docked: Boolean = false, close: () -> Unit) {
    var notice by rememberSaveable { mutableStateOf<String?>(null) }
    val selectedNotice = notice
    val state = key(selectedNotice) { rememberLazyListState() }
    val top = WindowInsets.statusBars.asPaddingValues().calculateTopPadding()
    val bottom = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
    val context = LocalContext.current
    val noticeText by produceState(emptyList<String>(), selectedNotice) {
        value = emptyList()
        if (selectedNotice != null) value = withContext(Dispatchers.IO) {
            notices.getValue(selectedNotice).flatMap { file ->
                context.assets.open(file).bufferedReader().useLines { lines ->
                    lines.chunked(32).map { it.joinToString("\n") }.toList()
                }
            }
        }
    }
    BackHandler(selectedNotice != null) { notice = null }
    val ed = desk.editor
    val large = panel in setOf(Panel.Settings, Panel.Libraries, Panel.About)
    var search by rememberSaveable { mutableStateOf("") }
    var ocr by rememberSaveable { mutableStateOf(true) }
    var done by remember { mutableIntStateOf(0) }
    val results = remember { mutableStateListOf<Hit>() }
    if (panel == Panel.Find && ed != null) {
        val query = search.trim()
        val recognize = ocr
        val book = ed.book
        LaunchedEffect(query, recognize, book) {
            results.clear()
            done = 0
            if (query.isBlank()) return@LaunchedEffect
            val dir = desk.dir
            kotlinx.coroutines.delay(250)
            withContext(Dispatchers.Default) {
                desk.search.find(dir, book, query, recognize) { count, hits ->
                    withContext(Dispatchers.Main) { done = count; results.addAll(hits) }
                }
            }
        }
    }
    if (panel == Panel.Pages && ed != null) {
        PageGrid(desk, ed, docked, close)
        return
    }
    val actions = when {
        panel == Panel.Outline && ed != null -> listOf(CoBarAction("添加", icon = { Mark(Symbol.Add, it) }, menu = listOf(
            CoMenuItem("添加书签") { desk.prompt = Prompt("添加书签", "第${ed.index+1}页", submit = ed::bookmark) },
            CoMenuItem("添加目录标题") { desk.prompt = Prompt("添加目录标题", submit = ed::heading) }
        )))
        panel == Panel.Versions -> listOf(bar("保存历史版本", Symbol.Add) {
            desk.prompt = Prompt("保存历史版本", DateFormat.getDateTimeInstance().format(Date())) { name -> desk.version(name) }
        })
        else -> emptyList()
    }
    Box(Modifier.fillMaxSize().background(CoTokens.Color.bgGrouped.current).coClearFocusOnTap()) {
        LazyColumn(Modifier.widthIn(max = 800.dp).fillMaxSize().align(Alignment.TopCenter), state,
            contentPadding = PaddingValues(top = top + (if (large) CoTokens.TopBar.largeTitleHeight else CoTokens.TopBar.height) + 16.dp,
                bottom = bottom + 32.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
            when (panel) {
                Panel.Settings -> item { Column { Settings(desk, feedback) } }
                Panel.About -> {
                    item {
                        CoAppInfoHeader("墨鹅笔记", context.packageManager.getPackageInfo(context.packageName, 0).versionName.orEmpty()) {
                            Image(painterResource(R.drawable.goose), null, Modifier.size(88.dp))
                        }
                    }
                    item { CoListItem("开源许可", CoCardPosition.Full, trailing = CoTrailing.Arrow,
                        onClick = { desk.panel = Panel.Notices }) }
                }
                Panel.Notices -> if (selectedNotice == null) {
                    item {
                        CoCardGroup {
                            for (name in notices.keys) item(name, trailing = CoTrailing.Arrow, onClick = { notice = name })
                        }
                    }
                } else {
                    items(noticeText) { content ->
                        CoText(content, Modifier.padding(horizontal = 20.dp), CoTokens.Type.bodyS)
                    }
                }
                Panel.Move -> {
                    val item = checkNotNull(desk.chosen)
                    item { CoListItem("资料库根目录", CoCardPosition.Full, onClick = { close(); desk.mutate { move(item.id, null) } }) }
                    items(desk.folders, key = { it.id }) { to ->
                        CoListItem(to.title, CoCardPosition.Full, leading = { Mark(Symbol.Folder) },
                            summary = desk.folders.firstOrNull { it.id == to.parent }?.title,
                            onClick = { close(); desk.mutate { move(item.id, to.id) } })
                    }
                }
                Panel.Libraries -> items(desk.libraries) { key ->
                    val here = desk.dir.name == key
                    CoListItem(desk.libraryName(key), CoCardPosition.Full, leading = { Mark(Symbol.Books) },
                        trailing = if (here) CoTrailing.Custom { Mark(Symbol.Check, coThemeColor.primary.current) } else CoTrailing.None,
                        onClick = { close(); if (!here) desk.changeLibrary(key) })
                }
                Panel.Split -> items(desk.books.filter { it.removed == 0L }, key = { it.id }) { book ->
                    CoListItem(book.title, CoCardPosition.Full, leading = { Mark(Symbol.Books) },
                        trailing = CoTrailing.Status("${book.count} 页"), onClick = { close(); desk.split(book.id) })
                }
                Panel.Transfer -> {
                    val destinations = desk.books.filter { it.removed == 0L && it.id != ed?.book?.id }
                    if (destinations.isEmpty()) item { Blank("当前资料库没有其他笔记") }
                    items(destinations, key = { it.id }) { book ->
                        CoListItem(book.title, CoCardPosition.Full, leading = { Mark(Symbol.Books) },
                            trailing = CoTrailing.Status("${book.count} 页"), onClick = {
                                val count = desk.movingPages.size
                                val blank = if (ed?.book?.pages?.size == count) "原笔记中会留下一页空白纸。" else ""
                                desk.confirm = Confirm("移动页面", "将 $count 页及关联的录音标记移到《${book.title}》末尾。$blank", "移动") {
                                    close()
                                    desk.transfer(book)
                                }
                            })
                    }
                }
                Panel.Versions -> {
                    if (desk.versions.isEmpty()) item { Blank("没有保存的版本") }
                    items(desk.versions, key = { it.id }) { version ->
                        CoListItem(version.name, CoCardPosition.Full, summary = DateFormat.getDateTimeInstance().format(Date(version.created)),
                            trailing = CoTrailing.Status("${version.count} 页"), onClick = {
                                desk.confirm = Confirm("恢复历史版本", "将所选版本恢复为独立副本，当前笔记会保留。", "创建副本") {
                                    close()
                                    desk.restoreVersion(version)
                                }
                            })
                    }
                }
                Panel.Elements -> if (ed != null) {
                    if (desk.elements.isEmpty()) item { Blank("使用套索选择内容后即可收藏") }
                    items(desk.elements, key = { it.id }) { element ->
                        val preview by produceState<Sheet?>(null, element.id) { value = desk.elementPreview(element) }
                        CoCardRow(CoCardPosition.Full, onClick = {
                            close()
                            desk.pasteElement(element)
                        }) {
                            val size = Modifier.size(64.dp)
                            preview?.let { PagePreview(desk, ed.book, it, size, 196) } ?: PaperPreview(null, size)
                            Column(Modifier.weight(1f).padding(horizontal = 12.dp)) {
                                CoText(element.name, maxLines = 1)
                                Muted("${element.count} 个对象")
                            }
                            CoChip("移除", false, {
                                desk.confirm = Confirm("移除收藏", "从收藏中移除“${element.name}”后无法恢复，已插入的内容将保留。",
                                    "移除", true) { desk.removeElement(element) }
                            }, large = false)
                        }
                    }
                }
                Panel.Layers -> if (ed != null) {
                    val layers = ed.page.layers.asReversed()
                    if (layers.isEmpty()) item { Blank("此页没有图层") }
                    itemsIndexed(layers, key = { _, layer -> layer.id }) { i, layer ->
                        val locked = layer.id in ed.page.locked
                        val name = "${layers.size-i} · ${layer.title}"
                        CoCardRow(CoCardPosition.Full, onClick = {
                            if (!locked) {
                                ed.center(layer.bounds.center, ed.anchor?.zoom ?: 0f)
                                ed.use(Tool.Lasso)
                                ed.selection = setOf(layer.id)
                                if (!docked) close()
                            }
                        }) {
                            Mark(when (layer.kind) {
                                Kind.Ink -> Symbol.Pen
                                Kind.Text -> Symbol.Text
                                Kind.Image -> Symbol.Image
                                Kind.Shape -> Symbol.Rectangle
                            })
                            CoText(name, Modifier.weight(1f).padding(horizontal = 12.dp), maxLines = 1)
                            CoChip(if (locked) "解锁" else "锁定", locked, { ed.lock(setOf(layer.id), !locked) }, large = false)
                        }
                    }
                }
                Panel.Details -> if (ed != null) {
                    val book = ed.book
                    item {
                        CoCardGroup {
                            item("名称", trailing = CoTrailing.Status(book.title), onClick = { desk.rename(book.id, book.title) })
                            item("标签", trailing = CoTrailing.Status(book.tags.joinToString("，").ifEmpty { "添加" }),
                                onClick = { desk.tags(book.id, book.tags) })
                            item("页数", trailing = CoTrailing.Status(book.pages.size.toString(), false))
                            item("录音", trailing = CoTrailing.Status("${book.audio.size} 段", false))
                        }
                    }
                }
                Panel.Outline -> if (ed != null) {
                    val headers = ed.book.presented().meta.optional("contents")?.list("headings").orEmpty()
                    val marks = ed.book.pages.flatMapIndexed { index, sheet -> sheet.meta.list("bookmarks").map { index to it } }
                    if (headers.isEmpty() && marks.isEmpty()) item { Blank("还没有目录或书签") }
                    if (marks.isNotEmpty()) item { Category("书签") }
                    items(marks, key = { it.second.id }) { (index, mark) ->
                        val sheet = ed.book.pages[index]
                        CoCardRow(CoCardPosition.Full, onClick = {
                            val point = sheet.original.into(sheet.map.mapping)(mark.dict("point").point)
                            ed.go(index, Anchor(sheet.id, point, mark.float("zoom"), mark.dict("alignment").point))
                            if (!docked) close()
                        }) {
                            CoText(mark.text("title"), Modifier.weight(1f), maxLines = 1)
                            Muted("第${index+1}页")
                            CoChipTab("删除书签", false, {
                                desk.confirm = Confirm("删除书签", mark.text("title"), "删除", true) { ed.removeBookmark(index, mark.id) }
                            }, iconOnly = true, icon = { Mark(Symbol.Trash, it, size = 18.dp) })
                        }
                    }
                    if (headers.isNotEmpty()) item { Category("目录") }
                    items(headers, key = { it.id }) { header ->
                        val index = ed.book.pages.indexOfFirst { it.id == header.opt("pageID") }
                        CoListItem(header.text("title"), CoCardPosition.Full, Modifier.padding(start = (header.int("depth").coerceAtMost(5) * 14).dp),
                            enabled = index >= 0, trailing = if (index >= 0) CoTrailing.Status("第${index+1}页") else CoTrailing.None,
                            onClick = {
                                val sheet = ed.book.pages[index]
                                val point = header.optional("point")?.point
                                val mapped = point?.let { p -> header.optional("mapping")?.mapping?.into(sheet.map.mapping)?.invoke(p) ?: p }
                                ed.go(index, mapped?.let { Anchor(sheet.id, it, 0f) })
                                if (!docked) close()
                            })
                    }
                }
                Panel.Find -> if (ed != null) {
                    item { CoSearchBar(search, { search = it }, hint = "搜索此笔记") }
                    item {
                        CoListItem("识别手写、图片和扫描页", CoCardPosition.Full, trailing = CoTrailing.Switch(ocr) { ocr = it })
                    }
                    if (search.isNotBlank() && done != ed.book.pages.size) item {
                        CoProgressBar(done.toFloat() / ed.book.pages.size, Modifier.padding(horizontal = 22.dp))
                    }
                    if (search.isNotBlank() && results.isEmpty() && done == ed.book.pages.size) item { Blank("没有匹配的内容") }
                    items(results) { hit ->
                        CoListItem(hit.excerpt.take(128), CoCardPosition.Full, summary = "第${hit.page+1}页 · ${hit.source}",
                            onClick = {
                                val page = ed.book.pages[hit.page]
                                ed.go(hit.page, hit.boxes.firstOrNull()?.let { Anchor(page.id, it.center, 2f) }, hit.boxes)
                                if (!docked) close()
                            })
                    }
                }
                else -> error("未知页面")
            }
        }
        CoTopBar(selectedNotice ?: panel.title, Modifier.widthIn(max = 800.dp).align(Alignment.TopCenter),
            navigation = back { if (selectedNotice == null) close() else notice = null }, actions = actions,
            scrolledPx = { if (state.firstVisibleItemIndex > 0) 1000f else state.firstVisibleItemScrollOffset.toFloat() },
            largeTitle = large, snap = state)
    }
}

@Composable
private fun Blank(text: String) {
    CoEmptyState(text, Modifier.fillMaxWidth().padding(top = 88.dp))
}

@Composable
private fun PageGrid(desk: Desk, ed: Editor, docked: Boolean, close: () -> Unit) {
    val state = rememberLazyGridState(ed.index)
    val top = WindowInsets.statusBars.asPaddingValues().calculateTopPadding()
    val bottom = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
    val pages = ed.book.pages
    val choosing = ed.pageSelection != null
    val chosen = remember(pages, ed.pageSelection) {
        ed.pageSelection.orEmpty().intersect(pages.map { it.id }.toSet())
    }
    fun toggle(id: String) {
        ed.pageSelection = if (id in chosen) chosen - id else chosen + id
    }
    fun done() {
        ed.pageSelection = null
    }
    fun transfer(ids: Set<String>) {
        desk.movingPages = ids
        done()
        desk.selectBook(Panel.Transfer)
    }
    fun remove(ids: Set<String>) {
        val title = if (ids.size == 1) "删除第${pages.indexOfFirst { it.id in ids } + 1}页" else "删除 ${ids.size} 页"
        desk.confirm = Confirm(title, "页面上的笔迹和批注会一同删除。", "删除", true) {
            ed.deletePages(ids)
            done()
        }
    }
    BackHandler(choosing) { done() }
    Box(Modifier.fillMaxSize().background(CoTokens.Color.bgGrouped.current)) {
        LazyVerticalGrid(GridCells.Adaptive(160.dp), Modifier.fillMaxSize(), state,
            contentPadding = PaddingValues(top = top + 66.dp, bottom = bottom + if (choosing) 88.dp else 32.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp)) {
            itemsIndexed(pages, key = { _, page -> page.id }) { i, page ->
                var menu by remember { mutableStateOf(false) }
                CoCardRow(CoCardPosition.Full, onClick = {
                    if (choosing) toggle(page.id) else { ed.go(i); if (!docked) close() }
                }, onLongClick = { if (choosing) toggle(page.id) else menu = true }) {
                    Column {
                        PagePreview(desk, ed.book, page, Modifier.fillMaxWidth().aspectRatio(.85f))
                        Row(Modifier.fillMaxWidth().padding(top = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                            val color = if (ed.index == i) coThemeColor.primary.current else CoTokens.Color.label1.current
                            CoText("第${i+1}页", Modifier.weight(1f), color = color, maxLines = 1)
                            if (choosing) {
                                CoCheckBox(page.id in chosen, { toggle(page.id) },
                                    Modifier.semantics { contentDescription = "选择第${i+1}页" })
                            } else Box {
                                CoChipTab("第${i+1}页选项", false, { menu = true }, iconOnly = true, icon = { Mark(Symbol.More, it) })
                                CoPopupMenu(menu, { menu = false }, listOf(
                                    CoMenuItem("插入页面") { ed.go(i); desk.panel = Panel.Insert },
                                    CoMenuItem("复制页面") { ed.duplicatePages(setOf(page.id)) },
                                    CoMenuItem("设为封面", checked = ed.book.meta.opt("coverPageID") == page.id) { ed.cover(i) },
                                    CoMenuItem("向前移动", enabled = i > 0) { ed.movePage(i, i-1) },
                                    CoMenuItem("向后移动", enabled = i < pages.lastIndex) { ed.movePage(i, i+1) },
                                    CoMenuItem("移动到其他笔记", enabled = !desk.audio.recording) { transfer(setOf(page.id)) },
                                    CoMenuItem("删除页面", enabled = pages.size > 1) { remove(setOf(page.id)) }
                                ))
                            }
                        }
                    }
                }
            }
        }
        val title = if (choosing) "已选择 ${chosen.size} 页" else "页面"
        val normal = listOf(
        textAction("选择") { ed.pageSelection = emptySet() },
            textAction("跳页") {
                desk.prompt = Prompt("跳到指定页面", (ed.index+1).toString(), "共 ${pages.size} 页") {
                    val n = it.toIntOrNull()
                    if (n != null && n in 1..pages.size) { ed.go(n-1); close() } else desk.message = "页码超出范围"
                }
            }, bar("添加页面", Symbol.Add) { desk.panel = Panel.Insert }
        )
        val select = listOf(textAction(if (chosen.size == pages.size) "取消全选" else "全选") {
        ed.pageSelection = if (chosen.size == pages.size) emptySet() else pages.map { it.id }.toSet()
        })
        CoTopBar(title, navigation = if (choosing) textAction("取消") { done() } else back(close),
            actions = if (choosing) select else normal,
            scrolledPx = { if (state.firstVisibleItemIndex > 0) 1000f else state.firstVisibleItemScrollOffset.toFloat() })
        if (choosing) {
            val any = chosen.isNotEmpty()
            val some = any && chosen.size < pages.size
            val tools = listOf(
                CoToolbarAction("复制", { ed.duplicatePages(chosen); done() }, any),
                CoToolbarAction("调整页序", {
                    val limit = pages.size - chosen.size + 1
                    desk.prompt = Prompt("起始页码", hint = "1 至 $limit") { value ->
                        val page = value.toIntOrNull()
                        if (page != null && page in 1..limit) { ed.movePages(chosen, page - 1); done() }
                        else desk.message = "页码超出范围"
                    }
                }, some),
                CoToolbarAction("移动到", { transfer(chosen) }, any && !desk.audio.recording),
                action("删除所选页面", Symbol.Trash, some) { remove(chosen) }
            )
            CoFloatingToolbar(listOf(tools), Modifier.align(Alignment.BottomCenter))
        }
    }
}
