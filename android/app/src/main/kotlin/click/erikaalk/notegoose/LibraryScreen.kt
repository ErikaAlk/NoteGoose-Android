package click.erikaalk.notegoose

import android.graphics.Bitmap
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.grid.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.unit.dp
import click.erikaalk.coloroskit.CoText
import click.erikaalk.coloroskit.coClearFocusOnTap
import click.erikaalk.coloroskit.coThemeColor
import click.erikaalk.coloroskit.components.*
import click.erikaalk.coloroskit.material.CoSmoothShape
import click.erikaalk.coloroskit.tokens.CoTokens
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

@Composable
internal fun Category(text: String) {
    CoText(text, Modifier.padding(horizontal = 20.dp), CoTokens.Type.headlineS)
}

@Composable
internal fun Muted(text: String, modifier: Modifier = Modifier) {
    CoText(text, modifier, CoTokens.Type.bodyS, CoTokens.Color.label2.current, maxLines = 1)
}

@Composable
internal fun PaperPreview(bitmap: Bitmap?, modifier: Modifier) {
    Box(modifier.clip(CoSmoothShape(9.dp, .6f)).background(CoTokens.Color.fill4.current),
        contentAlignment = Alignment.Center) {
        if (bitmap != null) Image(bitmap.asImageBitmap(), null, Modifier.fillMaxSize().padding(8.dp),
            contentScale = ContentScale.Fit)
        else CoLoading()
    }
}

@Composable
internal fun PagePreview(desk: Desk, book: Book, page: Sheet, modifier: Modifier, side: Int = 480) {
    val dir = desk.dir
    val image by produceState<Bitmap?>(null, page, side, dir) {
        value = withContext(Dispatchers.IO) { page.render(dir, book, side) }
    }
    PaperPreview(image, modifier)
}

@Composable
private fun BookTile(desk: Desk, item: Listing) {
    val directory = desk.dir
    val cover by produceState<Bitmap?>(null, directory, item.id, item.revision) { value = desk.cover(item, directory) }
    val options = { desk.chosen = item; desk.panel = Panel.Notebook }
    CoCardRow(CoCardPosition.Full, onClick = { if (item.removed > 0) options() else desk.open(item.id) },
        onLongClick = options) {
        Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            PaperPreview(cover, Modifier.fillMaxWidth().aspectRatio(1.13f))
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    CoText(item.title, style = CoTokens.Type.headlineXS, maxLines = 1)
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        if (item.favorite) Mark(Symbol.Star, coThemeColor.primary.current, filled = true, size = 14.dp)
                        Muted(listOf("${item.count} 页").plus(item.tags).joinToString(" · "))
                    }
                }
                CoChipTab("${item.title}选项", false, options, iconOnly = true, icon = { Mark(Symbol.More, it, size = 20.dp) })
            }
        }
    }
}

@Composable
private fun FolderTile(desk: Desk, item: Folder) {
    val options = { desk.chosenFolder = item; desk.panel = Panel.Folder }
    CoCardRow(CoCardPosition.Full, onClick = { desk.folder = item.id; desk.query = "" }, onLongClick = options) {
        Mark(Symbol.Folder, size = 24.dp)
        CoText(item.title, Modifier.weight(1f).padding(horizontal = 10.dp), maxLines = 1)
        CoChipTab("${item.title}选项", false, options, iconOnly = true, icon = { Mark(Symbol.More, it, size = 20.dp) })
    }
}

private val Shelf.symbol get() = when (this) {
    Shelf.Recent -> Symbol.Books
    Shelf.Folders -> Symbol.Folder
    Shelf.Favorites -> Symbol.Star
    Shelf.Trash -> Symbol.Trash
}

@Composable
internal fun LibraryScreen(desk: Desk) {
    val current = desk.shelf
    val grid = key(desk.dir, current, desk.folder) { rememberLazyGridState() }
    val top = WindowInsets.statusBars.asPaddingValues().calculateTopPadding()
    val bottom = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
    val parent = desk.folders.firstOrNull { it.id == desk.folder }
    val title = when (current) {
        Shelf.Recent -> if (desk.dir.name == "main") "笔记" else desk.libraryName(desk.dir.name)
        Shelf.Folders -> parent?.title ?: current.title
        else -> current.title
    }
    var search by rememberSaveable { mutableStateOf(desk.query.isNotEmpty()) }
    val needle = tagKey(desk.query)
    val tags = desk.books.filter { it.removed == 0L }.flatMap { it.tags }.distinctBy(::tagKey)
    val children = desk.folders.filter { current == Shelf.Folders && it.parent == desk.folder && tagKey(it.title).contains(needle) }
    val tiles = desk.books.filter { item ->
        (item.removed != 0L) == (current == Shelf.Trash) &&
            (current != Shelf.Favorites || item.favorite) &&
            (current != Shelf.Folders || item.folder == desk.folder) &&
            (current != Shelf.Recent || desk.tag == null || desk.tag !in tags || desk.tag in item.tags) &&
            (tagKey(item.title).contains(needle) || item.tags.any { tagKey(it).contains(needle) })
    }
    fun goBack() {
        if (search) { desk.query = ""; search = false }
        else desk.folder = parent?.parent
    }
    val nested = search || current == Shelf.Folders && parent != null
    BackHandler(nested) { goBack() }
    BoxWithConstraints(Modifier.fillMaxSize().background(CoTokens.Color.bgGrouped.current).coClearFocusOnTap()) {
        val compact = maxWidth < 420.dp
        val paired = maxWidth >= 392.dp && current != Shelf.Trash
        val columns = if (compact) 2 else (maxWidth / 218.dp).toInt().coerceIn(2, 7)
        val margin = if (search) 72.dp else CoTokens.TopBar.largeTitleHeight
        LazyVerticalGrid(GridCells.Fixed(columns), Modifier.fillMaxSize(), state = grid,
            contentPadding = PaddingValues(top = top + margin + 12.dp, bottom = bottom + if (paired) 104.dp else 160.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp), horizontalArrangement = Arrangement.spacedBy((-12).dp)) {
            if (tags.isNotEmpty() && current == Shelf.Recent) item(span = { GridItemSpan(maxLineSpan) }) {
                CoChipTabBar(listOf("全部") + tags, tags.indexOf(desk.tag) + 1, { desk.tag = tags.getOrNull(it - 1) })
            }
            items(children, key = { "folder-${it.id}" }) { FolderTile(desk, it) }
            if (children.size % columns != 0 && tiles.isNotEmpty()) item(span = { GridItemSpan(maxLineSpan) }) {
                Category("笔记")
            }
            items(tiles, key = { it.id }) { BookTile(desk, it) }
        }
        if (children.isEmpty() && tiles.isEmpty() && desk.progress == null) {
            val empty = when {
                needle.isNotEmpty() -> "没有匹配的笔记"
                current == Shelf.Favorites -> "还没有收藏"
                current == Shelf.Trash -> "回收站为空"
                current == Shelf.Folders && parent == null -> "还没有文件夹"
                else -> "还没有笔记"
            }
            val create = needle.isEmpty() && current in listOf(Shelf.Recent, Shelf.Folders)
            val makeFolder = current == Shelf.Folders && parent == null
            CoEmptyState(empty, Modifier.align(Alignment.Center).padding(horizontal = 16.dp),
                actionText = if (create) if (makeFolder) "新建文件夹" else "新建笔记" else null,
                onAction = if (create) ({ if (makeFolder) desk.folderPrompt() else desk.panel = Panel.Create }) else null,
                image = { Image(painterResource(R.drawable.goose), null, Modifier.size(92.dp)) })
        }
        if (search) {
            CoSearchBar(desk.query, { desk.query = it }, Modifier.statusBarsPadding().padding(top = 8.dp),
                hint = "搜索笔记和标签", navigation = back { goBack() },
                onEditingChange = { if (!it && desk.query.isEmpty()) search = false })
        } else {
            val more = buildList {
                if (current == Shelf.Folders) add(CoMenuItem("新建文件夹") { desk.folderPrompt() })
                add(CoMenuItem("文件与备份") { desk.panel = Panel.Files })
                add(CoMenuItem("切换资料库") { desk.panel = Panel.Libraries })
                add(CoMenuItem("设置") { desk.panel = Panel.Settings })
            }
            CoTopBar(title, navigation = if (nested) back { goBack() } else null,
                actions = listOfNotNull(bar("搜索", Symbol.Search) { search = true },
                    if (paired) null else bar("导入文件", Symbol.Import) { desk.pick = Pick.Import },
                    CoBarAction("更多", icon = { Mark(Symbol.More, it) }, menu = more)),
                scrolledPx = { if (grid.firstVisibleItemIndex == 0) grid.firstVisibleItemScrollOffset.toFloat() else 1000f },
                largeTitle = true, snap = grid)
        }
        CoFloatingNavigationBar(Shelf.entries.map { shelf ->
            CoNavItem(shelf.title, icon = { active, color -> Mark(shelf.symbol, color, active) })
        }, current.ordinal, {
            desk.shelf = Shelf.entries[it]
            desk.folder = null
            desk.tag = null
            desk.query = ""
            search = false
        }, modifier = Modifier.align(Alignment.BottomCenter), visible = !search,
            startAccessory = if (!paired) null else CoAccessory("导入文件", { desk.pick = Pick.Import }) {
                Mark(Symbol.Import, it)
            },
            endAccessory = if (!paired) null else CoAccessory("新建笔记", { desk.panel = Panel.Create }) {
                Mark(Symbol.Add, it)
            })
        if (!paired && current != Shelf.Trash) CoFloatingButton({ desk.panel = Panel.Create },
            Modifier.align(Alignment.BottomEnd).navigationBarsPadding().padding(end = 24.dp, bottom = 88.dp),
            visible = !search && tiles.isNotEmpty(), contentDescription = "新建笔记")
    }
}

internal fun Desk.folderPrompt(previous: Folder? = null) {
    val at = previous?.parent ?: folder
    panel = null
    prompt = Prompt(if (previous == null) "新建文件夹" else "重命名文件夹", previous?.title.orEmpty(), "文件夹名称") { name ->
        if (folders.any { it.parent == at && it.id != previous?.id && it.title.equals(name, ignoreCase = true) })
            message = "同名文件夹已存在"
        else mutate { if (previous == null) addFolder(at, name) else renameFolder(previous.id, name) }
    }
}
