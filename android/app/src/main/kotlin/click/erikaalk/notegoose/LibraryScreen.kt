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
import androidx.compose.ui.semantics.*
import androidx.compose.ui.unit.dp
import click.erikaalk.coloroskit.CoText
import click.erikaalk.coloroskit.coClearFocusOnTap
import click.erikaalk.coloroskit.coThemeColor
import click.erikaalk.coloroskit.components.*
import click.erikaalk.coloroskit.material.CoSmoothShape
import click.erikaalk.coloroskit.motion.coTouchMotion
import click.erikaalk.coloroskit.tokens.CoTokens
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

private val gridGap = CoTokens.TopBar.buttonGap
private val gutter = CoTokens.TopBar.paddingH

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
    DocumentTile(item.title, options, { if (item.removed > 0) options() else desk.open(item.id) },
        listOf("${item.count} 页").plus(item.tags).joinToString(" · "), item.favorite) {
        val bitmap = cover
        if (bitmap == null) CoLoading() else {
            val shape = CoSmoothShape(CoTokens.FloatingToolbar.itemGap, CoTokens.PopupMenu.cornerWeight)
            Image(bitmap.asImageBitmap(), null, Modifier.aspectRatio(bitmap.width.toFloat() / bitmap.height)
                .clip(shape).border(CoTokens.ChipTab.strokeWidth, CoTokens.Color.divider.current, shape),
                contentScale = ContentScale.Fit)
        }
    }
}

@Composable
private fun FolderTile(desk: Desk, item: Folder) {
    val options = { desk.chosenFolder = item; desk.panel = Panel.Folder }
    DocumentTile(item.title, options, { desk.folder = item.id; desk.query = "" }) {
        Mark(Symbol.Folder, coThemeColor.primary.current, filled = true, size = CoTokens.TopBar.largeTitleHeight)
    }
}

@Composable
private fun DocumentTile(title: String, options: () -> Unit, open: () -> Unit, detail: String? = null,
                         favorite: Boolean = false, preview: @Composable () -> Unit) {
    Column(Modifier.fillMaxWidth().coTouchMotion(deform = false, rubber = false)
        .clip(CoSmoothShape(gridGap, CoTokens.PopupMenu.cornerWeight))
        .combinedClickable(role = Role.Button, onClick = open, onLongClick = options),
        verticalArrangement = Arrangement.spacedBy(gridGap)) {
        Box(Modifier.fillMaxWidth().aspectRatio(1f), contentAlignment = Alignment.BottomCenter) { preview() }
        Row(verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f).padding(start = gridGap)) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(gridGap)) {
                    if (favorite) Mark(Symbol.Star, coThemeColor.primary.current, filled = true, size = CoTokens.ChipTab.iconSize)
                    CoText(title, style = CoTokens.Type.headlineXS, maxLines = 1)
                }
                if (detail != null) Muted(detail)
            }
            Box(Modifier.size(CoTokens.FloatingToolbar.itemMinWidth).clickable(role = Role.Button, onClick = options)
                .semantics { contentDescription = "${title}选项" }, contentAlignment = Alignment.Center) {
                Mark(Symbol.More, CoTokens.Color.label2.current)
            }
        }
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
    var search by rememberSaveable { mutableStateOf(desk.query.isNotEmpty()) }
    val shelves = Shelf.entries.map { shelf ->
        CoNavItem(shelf.title, icon = { active, color -> Mark(shelf.symbol, color, active) })
    }
    val select: (Int) -> Unit = {
        desk.shelf = Shelf.entries[it]
        desk.folder = null
        desk.tag = null
        desk.query = ""
        search = false
    }
    BoxWithConstraints(Modifier.fillMaxSize().background(CoTokens.Color.bg.current).coClearFocusOnTap()
        .windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal))) {
        val rail = coIsExpanded(maxWidth)
        Row(Modifier.fillMaxSize()) {
            if (rail) CoNavigationRail(shelves, desk.shelf.ordinal, select,
                Modifier.fillMaxHeight().verticalScroll(rememberScrollState()))
            LibraryGrid(desk, rail, search, { search = it }, shelves, select)
        }
    }
}

@Composable
private fun LibraryGrid(desk: Desk, rail: Boolean, search: Boolean, setSearch: (Boolean) -> Unit,
                        shelves: List<CoNavItem>, select: (Int) -> Unit) {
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
        if (search) { desk.query = ""; setSearch(false) }
        else desk.folder = parent?.parent
    }
    val nested = search || current == Shelf.Folders && parent != null
    BackHandler(nested) { goBack() }
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val paired = !rail && maxWidth >= 392.dp && current != Shelf.Trash
        val coverWidth = if (maxHeight < CoTokens.Adaptive.sidePaneMediumHeight)
            CoTokens.TopBar.largeTitleHeight + gutter * 2 else CoTokens.FloatingToolbar.textMaxWidth
        val columns = (maxWidth / coverWidth).toInt().coerceAtLeast(2)
        val margin = when {
            search -> CoTokens.Adaptive.railWidth
            rail -> CoTokens.TopBar.height
            else -> CoTokens.TopBar.largeTitleHeight
        }
        val tail = if (rail) gutter else if (paired) 104.dp else 160.dp
        LazyVerticalGrid(GridCells.Fixed(columns), Modifier.fillMaxSize(), state = grid,
            contentPadding = PaddingValues(start = gutter, end = gutter, top = top + margin + gutter, bottom = bottom + tail),
            verticalArrangement = Arrangement.spacedBy(gutter), horizontalArrangement = Arrangement.spacedBy(gutter)) {
            if (tags.isNotEmpty() && current == Shelf.Recent) item(span = { GridItemSpan(maxLineSpan) }) {
                CoChipTabBar(listOf("全部") + tags, tags.indexOf(desk.tag) + 1, { desk.tag = tags.getOrNull(it - 1) })
            }
            items(children, key = { "folder-${it.id}" }) { FolderTile(desk, it) }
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
            val create = needle.isEmpty() && current in listOf(Shelf.Recent, Shelf.Folders) && !rail && !paired
            val makeFolder = current == Shelf.Folders && parent == null
            CoEmptyState(empty, Modifier.align(Alignment.Center).padding(horizontal = 16.dp),
                actionText = if (create) if (makeFolder) "新建文件夹" else "新建笔记" else null,
                onAction = if (create) ({ if (makeFolder) desk.folderPrompt() else desk.panel = Panel.Create }) else null,
                image = { Image(painterResource(R.drawable.goose), null, Modifier.size(92.dp)) })
        }
        if (search) {
            CoSearchBar(desk.query, { desk.query = it }, Modifier.statusBarsPadding().padding(top = 8.dp),
                hint = "搜索笔记和标签", navigation = back { goBack() },
                onEditingChange = { if (!it && desk.query.isEmpty()) setSearch(false) })
        } else {
            val more = buildList {
                if (current == Shelf.Folders) add(CoMenuItem("新建文件夹") { desk.folderPrompt() })
                add(CoMenuItem("文件与备份") { desk.panel = Panel.Files })
                add(CoMenuItem("切换资料库") { desk.panel = Panel.Libraries })
                add(CoMenuItem("设置") { desk.panel = Panel.Settings })
            }
            CoTopBar(title, navigation = if (nested) back { goBack() } else null,
                actions = listOfNotNull(bar("搜索", Symbol.Search) { setSearch(true) },
                    if (paired) null else bar("导入文件", Symbol.Import) { desk.pick = Pick.Import },
                    if (rail && current != Shelf.Trash) bar("新建笔记", Symbol.Add) { desk.panel = Panel.Create } else null,
                    CoBarAction("更多", icon = { Mark(Symbol.More, it) }, menu = more)),
                scrolledPx = { if (grid.firstVisibleItemIndex == 0) grid.firstVisibleItemScrollOffset.toFloat() else 1000f },
                largeTitle = !rail, snap = if (rail) null else grid)
        }
        if (!rail) CoFloatingNavigationBar(shelves, current.ordinal, select,
            modifier = Modifier.align(Alignment.BottomCenter), visible = !search,
            startAccessory = if (!paired) null else CoAccessory("导入文件", { desk.pick = Pick.Import }) {
                Mark(Symbol.Import, it)
            },
            endAccessory = if (!paired) null else CoAccessory("新建笔记", { desk.panel = Panel.Create }) {
                Mark(Symbol.Add, it)
            })
        if (!rail && !paired && current != Shelf.Trash) CoFloatingButton({ desk.panel = Panel.Create },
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
