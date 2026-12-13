package click.erikaalk.notegoose

import android.app.Application
import android.content.Intent
import android.graphics.Bitmap
import android.net.Uri
import android.os.Bundle
import android.util.AtomicFile
import androidx.compose.runtime.*
import androidx.core.util.writeBytes
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.SavedStateHandle
import androidx.lifecycle.viewModelScope
import com.tom_roush.pdfbox.android.PDFBoxResourceLoader
import kotlinx.coroutines.*
import java.io.File
import java.util.concurrent.Executors

internal enum class Shelf(val title: String) { Recent("最近"), Folders("文件夹"), Favorites("收藏"), Trash("回收站") }
internal enum class Panel(val title: String) {
    Create("新建笔记"), Files("文件"), Libraries("资料库"), Notebook("笔记选项"), Move("移动到"),
    NewFolder("新建文件夹"), Folder("文件夹选项"), Tools("书写工具"), Style("笔刷设置"), Pages("页面"),
    Paper("纸张"), Insert("插入页面"), Crop("裁剪页面"), More("更多"), Export("导出"),
    Layers("图层"), Audio("录音"), BrushDetails("高级设置"), Link("添加链接"), Outline("导航"),
    Versions("历史版本"), Settings("设置"), Find("查找"), Split("并排阅读"), Details("笔记信息"),
    About("关于墨鹅笔记"), Notices("开源许可"), Layout("阅读布局"), Passage("PDF 文字"), Elements("收藏的元素"),
    Transfer("移动到其他笔记"), Dock("工具栏位置"), Pens("整理笔盒"), Width("输入毫米数"), Books("打开笔记"),
    Shapes("图形和尺规")
}
internal enum class Pick(val mime: String) { Import("*/*"), Image("image/*"), Pdf("application/pdf"), Audio("audio/*"), Restore("*/*") }
internal data class Send(val format: Format, val indices: List<Int> = emptyList(), val clip: Fields? = null)
internal class Prompt(val title: String, value: String = "", val hint: String = "",
                      val allowEmpty: Boolean = false, val submit: (String) -> Unit) {
    var input by mutableStateOf(value)
}
internal data class Confirm(val title: String, val message: String, val action: String, val destructive: Boolean = false,
                            val accept: () -> Unit)

internal class Desk(private val app: Application, state: SavedStateHandle) : AndroidViewModel(app) {
    private val prefs = app.getSharedPreferences("writing", 0)
    private val storage = app.filesDir.resolve("libraries")
    private var textDraft: AtomicFile? = null
    private fun draftFile(key: String): AtomicFile {
        require(idPattern.matches(key))
        return AtomicFile(app.noBackupFilesDir.resolve(key))
    }
    private val serial = Executors.newSingleThreadExecutor().asCoroutineDispatcher()
    private val writer = CoroutineScope(SupervisorJob() + serial)
    private val resolver get() = app.contentResolver
    private var store: Library? = null
    private fun storage(name: String): File {
        require(isLibraryName(name))
        return storage.resolve(name)
    }
    var dir by mutableStateOf(storage(prefs.getString("current", null) ?: "main"))
        private set
    private val library get() = store ?: Library(dir).also { store = it }
    var libraries by mutableStateOf(emptyList<String>())
        private set
    var books by mutableStateOf(emptyList<Listing>())
        private set
    var folders by mutableStateOf(emptyList<Folder>())
        private set
    var editor by mutableStateOf<Editor?>(null)
        private set
    var opening by mutableStateOf(true)
        private set
    var canvasActive = false
    var closeSection: (() -> Unit)? = null
    var reference by mutableStateOf<Book?>(null)
    var referenceIndex by mutableIntStateOf(0)
    var movingPages by mutableStateOf(emptySet<String>())
    private var copied by mutableStateOf<ObjectCopy?>(null)
    val clipboard get() = copied?.layers.orEmpty()
    var elements by mutableStateOf(emptyList<Element>())
        private set
    var shelf by mutableStateOf(Shelf.Recent)
    var query by mutableStateOf("")
    var tag by mutableStateOf<String?>(null)
    var folder by mutableStateOf<String?>(null)
    var chosen by mutableStateOf<Listing?>(null)
    var chosenFolder by mutableStateOf<Folder?>(null)
    var versions by mutableStateOf(emptyList<Version>())
        private set
    var panel by mutableStateOf<Panel?>(null)
    var sidebar by mutableStateOf<Panel?>(null)
    var tabs by mutableStateOf(emptyList<String>())
        private set
    private fun saveTabs(ids: List<String>) {
        tabs = ids
        prefs.edit().putString("tabs.${dir.name}", android.util.Base64.encodeToString(
            fields("ids" to ids).binary(), android.util.Base64.NO_WRAP)).apply()
    }
    fun closeTab(id: String) = saveTabs(tabs - id)
    var prompt by mutableStateOf<Prompt?>(null)
    var confirm by mutableStateOf<Confirm?>(null)
    var message by mutableStateOf<String?>(null)
    var failure by mutableStateOf<String?>(null)
    var pick by mutableStateOf<Pick?>(null)
    var send by mutableStateOf<Send?>(null)
    var requestMic by mutableStateOf(false)
    var requestTree by mutableStateOf(false)
    var progress by mutableStateOf<String?>(null)
        private set
    var pending by mutableIntStateOf(0)
        private set
    val audio = Audio(app, viewModelScope, canFollow = { ed ->
        editor === ed && foreground && canvasActive && progress == null && panel == null &&
            prompt == null && confirm == null && failure == null && pick == null && send == null &&
            !ed.interacting && ed.text == null && ed.range == null && ed.passage == null && ed.selection.isEmpty()
    }, addCue = { draft, cue ->
        write { db.exec("INSERT INTO recording_cues VALUES(?,?,?)", cue.id, draft, cue.binary()) }
    }, report = { message = it })
    var recordings by mutableStateOf(emptyList<String>())
        private set
    private var foreground = false
    fun active(active: Boolean) {
        foreground = active
        if (!active) {
            audio.stop()
            if (progress == null) finishRecording()
        }
    }
    val search = Search()
    private val incoming = ArrayDeque<Intent>()
    val targetFolder get() = folder.takeIf { shelf == Shelf.Folders }
    var finger by mutableStateOf(prefs.getBoolean("finger", false))
        private set
    var magnifier by mutableStateOf(prefs.getBoolean("magnifier", false))
        private set
    fun writingSettings(finger: Boolean = this.finger, magnifier: Boolean = this.magnifier) {
        this.finger = finger
        this.magnifier = magnifier
        prefs.edit().putBoolean("finger", finger).putBoolean("magnifier", magnifier).apply()
        editor?.finger(finger)
        editor?.magnify(magnifier)
    }
    fun libraryName(key: String) = prefs.getString("name.$key", null) ?: "我的笔记"

    init {
        PDFBoxResourceLoader.init(app)
        val saved = state.remove<Bundle>("session")
        state.setSavedStateProvider("session") { if (opening && saved != null) saved else session() }
        work("正在读取资料库") {
            try {
                withContext(serial) { Exchange.clearInterruptedRestores(storage) }
                load()
                if (saved?.getString("library") == dir.name) reopen(saved)
            } finally {
                opening = false
            }
        }
    }

    private fun session() = Bundle().apply {
        putString("library", dir.name)
        putString("chosen", chosen?.id)
        putString("folder", folder)
        putString("shelf", shelf.name)
        putString("query", query)
        putString("tag", tag)
        putString("reference", reference?.id)
        putInt("referenceIndex", referenceIndex)
        putString("pick", pick?.name)
        putString("send", send?.format?.name)
        putString("clip", send?.clip?.id)
        putIntArray("indices", send?.indices?.toIntArray())
        putBoolean("tree", requestTree)
        putBoolean("mic", requestMic)
        editor?.let { ed ->
            val book = ed.book
            putString("book", book.id)
            putLong("revision", book.revision)
            putString("page", ed.page.id)
            putIntArray("moving", book.pages.indices.filter { book.pages[it].id in movingPages }.toIntArray())
            ed.pageSelection?.let { ids ->
                putIntArray("selected", book.pages.indices.filter { book.pages[it].id in ids }.toIntArray())
            }
            ed.imagePosition?.let { putFloatArray("image", floatArrayOf(it.x, it.y)) }
            // 系统保存的状态只携带文件编号，避免把长文本和混合样式塞进 Binder 消息。
            ed.text?.let { edit ->
                val file = textDraft ?: draftFile(uuid()).also { textDraft = it }
                file.writeBytes(edit.draft(book.id).binary())
                putString("textDraft", file.baseFile.name)
            }
        }
    }

    private suspend fun reopen(saved: Bundle) {
        shelf = Shelf.valueOf(saved.getString("shelf")!!)
        query = saved.getString("query").orEmpty()
        tag = saved.getString("tag")
        folder = folders.firstOrNull { it.id == saved.getString("folder") }?.id
        chosen = books.firstOrNull { it.id == saved.getString("chosen") }
        val id = saved.getString("book")
        if (id != null) {
            if (books.none { it.id == id && it.removed == 0L }) return
            val (book, position) = db { read(id) to position(id) }
            bind(book, position)
            val ed = checkNotNull(editor)
            val page = book.pages.indexOfFirst { it.id == saved.getString("page") }
            if (page >= 0 && ed.index != page) ed.go(page)
            saved.getString("textDraft")?.let { key ->
                val file = draftFile(key)
                ed.restoreText(withContext(serial) { file.readFully().fields() })
                textDraft = file
            }
            versions = db { versions(id) }
            elements = db { elements() }
            val ref = saved.getString("reference")
            if (ref != null && books.any { it.id == ref && it.removed == 0L }) {
                val other = db { read(ref) }
                referenceIndex = saved.getInt("referenceIndex").coerceIn(other.pages.indices)
                reference = other
            }
            if (book.revision != saved.getLong("revision")) return
            fun pageIds(key: String) = saved.getIntArray(key)?.mapTo(mutableSetOf()) { book.pages[it].id }
            movingPages = pageIds("moving").orEmpty()
            ed.pageSelection = pageIds("selected")
            ed.imagePosition = saved.getFloatArray("image")?.let { Pt(it[0], it[1]) }
        }
        pick = saved.getString("pick")?.let(Pick::valueOf)
        send = saved.getString("send")?.let {
            Send(Format.valueOf(it), saved.getIntArray("indices")!!.toList(),
                editor?.book?.audio?.firstOrNull { clip -> clip.id == saved.getString("clip") })
        }
        requestTree = saved.getBoolean("tree")
        requestMic = saved.getBoolean("mic")
    }
    private suspend fun <T> db(task: Library.() -> T): T = withContext(serial) { library.task() }
    private fun write(block: Library.() -> Unit) {
        pending++
        writer.launch {
            library.block()
            withContext(Dispatchers.Main.immediate) { pending-- }
        }
    }
    private suspend fun load() {
        val (path, catalog) = db {
            dir to Triple(catalog(), folders(), storage.listFiles().orEmpty().filter {
                isLibraryName(it.name) && it.isDirectory && it.resolve("notes.sqlite").isFile && it.resolve("reading.sqlite").isFile
            }.map { it.name }.sorted())
        }
        val (items, directories, keys) = catalog
        dir = path
        books = items
        folders = directories
        libraries = keys
    }
    private fun work(label: String, action: suspend () -> Unit) {
        if (progress != null) return
        progress = label
        panel = null
        val job = viewModelScope.async { action() }
        job.invokeOnCompletion { error ->
            viewModelScope.launch {
                progress = null
                if (error != null && error !is CancellationException) {
                    android.util.Log.e("NoteGoose", label, error)
                    failure = when (error) {
                        is java.io.IOException -> "请检查文件是否完整，以及存储空间和读写权限。"
                        is SecurityException -> "当前没有文件访问权限。"
                        else -> error.message?.takeIf { s -> s.any { it in '一'..'龥' } }
                            ?: "请检查文件内容和版本。"
                    }
                }
                if (!foreground && audio.recording) finishRecording() else receivePending()
            }
        }
    }

    fun receive(intent: Intent) {
        if (intent.action !in setOf(Intent.ACTION_SEND, Intent.ACTION_VIEW, "android.intent.action.CREATE_NOTE")) return
        incoming.addLast(intent)
        receivePending()
    }
    fun closeText(ed: Editor, layer: Layer?) {
        check(ed === editor && ed.text != null)
        if (layer == null) ed.text = null else ed.finishText(layer)
        // 与正文写入使用同一队列。系统销毁 Activity 时仍需保留最近任务中的草稿。
        val file = textDraft
        textDraft = null
        if (file != null) writer.launch { file.delete() }
    }

    fun receivePending() {
        if (progress != null || audio.recording || editor?.text != null || panel != null ||
            prompt != null || confirm != null || failure != null || pick != null || send != null) return
        val intent = incoming.removeFirstOrNull() ?: return
        val uri = if (intent.action == Intent.ACTION_SEND)
            intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java) else intent.data
        if (intent.action == "android.intent.action.CREATE_NOTE") {
            create("速记", Paper.Blank.template())
        } else if (uri?.scheme == "content") import(uri, Pick.Import)
    }

    fun refresh() = work("正在读取资料库") { load() }
    private suspend fun bind(book: Book, position: Fields?) {
        audio.stop()
        sidebar = null
        val open = prefs.getString("tabs.${dir.name}", null)?.let {
            android.util.Base64.decode(it, android.util.Base64.NO_WRAP).fields().strings("ids")
        }.orEmpty()
        val valid = books.filter { it.removed == 0L }.mapTo(mutableSetOf()) { it.id } + book.id
        saveTabs((open.filter { it in valid } + book.id).distinct())
        reference = null
        movingPages = emptySet()
        recordings = db { drafts(book.id) }
        copied = db { copiedObjects() }
        if (recordings.isNotEmpty()) message = "录音面板中有未保存的草稿"
        editor = Editor(book, position, prefs, db { history(book.id) },
            { old, next, action, previous, focus -> write { save(old, next, action, previous, focus) } },
            ::replay, { id, anchor -> write { remember(id, anchor.record()) } }, audio::mark)
    }

    private fun replay(ed: Editor, redo: Boolean) {
        if (ed !== editor || ed.interacting || ed.text != null) return
        work(if (redo) "正在恢复编辑" else "正在撤销编辑") {
            audio.stop()
            val book = ed.book
            val result = db { replay(book, redo) }
            check(ed === editor && book === ed.book)
            ed.replayed(result)
            if (reference != null) reloadReference()
        }
    }

    private suspend fun reloadReference() {
        val id = reference?.id ?: return
        val refreshed = db { read(id) }
        referenceIndex = minOf(referenceIndex, refreshed.pages.lastIndex)
        reference = refreshed
    }

    fun transfer(target: Listing) = work("正在移动页面") {
        val ed = checkNotNull(editor)
        val current = ed.book
        val selected = movingPages
        require(!audio.recording && selected.isNotEmpty() && target.removed == 0L && target.id != current.id)
        audio.stop()
        val next = db { transfer(current, selected, target.id) }
        check(ed === editor && ed.book === current)
        ed.replayed(next)
        movingPages = emptySet()
        reloadReference()
        load()
        message = "已移到《${target.title}》"
    }
    fun create(title: String, paper: String, width: Float = 595f, height: Float = 842f, dark: Boolean = false) {
        val folder = targetFolder
        editor?.savePosition()
        work("正在创建笔记") {
            val created = db {
                importBook(Book.create(title, listOf(Sheet.blank(paper, width, height, dark))), folder).also { visit(it.id) }
            }
            bind(created, null)
            load()
        }
    }
    fun open(id: String) {
        val active = editor
        if (active != null) {
            if (audio.recording || active.interacting || active.text != null || active.book.id == id) return
            active.savePosition()
        }
        work("正在打开笔记") {
            load()
            if (books.none { it.id == id && it.removed == 0L }) {
                closeTab(id)
                message = "这本笔记已移出资料库"
                return@work
            }
            val (book, anchor) = db { read(id).also { visit(id) } to position(id) }
            bind(book, anchor)
        }
    }
    fun selectBook(target: Panel) = work("正在读取笔记列表") {
        require(target == Panel.Split || target == Panel.Transfer)
        books = db { catalog() }
        panel = target
    }

    fun split(id: String) = work("正在打开参考笔记") {
        referenceIndex = 0
        reference = db { read(id) }
    }
    fun copySelection(ed: Editor, cut: Boolean = false) {
        val selection = ed.selected
        val page = ed.page.id
        require(selection.isNotEmpty())
        val capture = ObjectCopy(selection)
        copied = capture
        write { copyObjects(page, capture.layers, capture.token) }
        if (cut) ed.deleteSelected()
        message = if (cut) "已剪切" else "已复制"
    }
    fun clearClipboard() {
        copied = null
        write { db.exec("DELETE FROM ink_clipboard WHERE slot=1") }
        message = "已清空笔记剪贴板"
    }
    fun paste(ed: Editor) {
        val copy = requireNotNull(copied)
        ed.paste(copy.layers, ed.anchor?.point ?: ed.page.bounds.center, copy.request(ed.page))
    }
    fun saveElement(name: String, objects: List<Layer>) = work("正在收藏元素") {
        db { storeElement(name, objects) }
        message = "已收藏元素"
    }
    fun showElements() = work("正在读取收藏") {
        elements = db { elements() }
        panel = Panel.Elements
    }
    suspend fun elementPreview(element: Element): Sheet = db { objects(element).preview() }
    fun pasteElement(element: Element) = work("正在插入元素") {
        val ed = requireNotNull(editor)
        val layers = db { objects(element) }
        ed.paste(layers, ed.anchor?.point ?: ed.page.bounds.center, ed.page.command("insertElement", "favorite" to element.id))
    }
    fun removeElement(element: Element) {
        elements = elements - element
        write { db.exec("DELETE FROM element_favorites WHERE id=?", element.id) }
    }
    fun leave() {
        sidebar = null
        editor?.savePosition()
        if (audio.recording) {
            finishRecording(close = true)
            return
        }
        audio.stop()
        reference = null
        editor = null
        refresh()
    }
    suspend fun cover(item: Listing, directory: File): Bitmap? {
        val cover = db { if (dir == directory) cover(item.id) else null } ?: return null
        return withContext(Dispatchers.Default) { cover.pages.first().render(directory, cover, 480) }
    }
    fun mutate(block: Library.() -> Unit) = work("正在更新资料库") {
        db(block)
        load()
    }
    fun editInfo(id: String, transform: (Book) -> Book) {
        val current = editor
        if (current?.book?.id == id) current.metadata(transform(current.book))
        else mutate {
            val book = read(id)
            save(book, transform(book).copy(revision = book.revision + 1), null, book.pages.first().id, book.pages.first().id)
        }
    }
    fun changeLibrary(key: String) = work("正在切换资料库") {
        activate(key)
        load()
    }
    private suspend fun activate(key: String) {
        require(editor == null)
        val path = storage(key)
        withContext(serial) {
            Library(path, verify = true).use { it.verifyIndex() }
            val next = Library(path)
            store?.close()
            store = next
        }
        prefs.edit().putString("current", key).apply()
        chosen = null
        chosenFolder = null
        versions = emptyList()
        folder = null
        tag = null
        query = ""
        copied = null
        elements = emptyList()
        shelf = Shelf.Recent
    }

    fun receiveTree(uri: Uri) = work("正在导入笔记目录") {
        val folder = targetFolder
        val item = db { importBook(resolver.readPackage(uri, dir), folder).also { visit(it.id) } }
        bind(item, null)
        load()
    }
    fun import(uri: Uri, type: Pick) {
        val current = editor
        val folder = targetFolder
        val point = current?.imagePosition
        current?.imagePosition = null
        current?.savePosition()
        work("正在导入文件") {
            val (name, mime) = withContext(Dispatchers.IO) { resolver.name(uri) to resolver.getType(uri) }
            val ext = name.substringAfterLast('.', "").lowercase()
            val title = name.substringBeforeLast('.').trim().ifBlank { "新笔记" }
            val key = uuid()
            val backup = type == Pick.Restore || ext == "ngbackup"
            if (backup) require(current == null) { "请在资料库中恢复备份" }
            val result = db {
                app.cacheDir.stage { stage ->
                    val file = stage.resolve("incoming")
                    resolver.receive(uri, file)
                    when {
                        backup -> {
                            Exchange.restore(file, storage(key))
                            null
                        }
                        type == Pick.Image -> file.asImage(dir)
                        type == Pick.Pdf -> file.pdfBook(dir, title)
                        type == Pick.Audio -> file.clip(dir, title)
                        else -> {
                            val imported = when {
                                ext == "ngexport" -> Exchange.importBook(file, dir)
                                ext == "pdf" || mime == "application/pdf" -> file.pdfBook(dir, title)
                                mime?.startsWith("image/") == true || ext in setOf("png", "jpg", "jpeg", "webp", "heic") ->
                                    file.imageBook(dir, title)
                                else -> Exchange.importBook(file, dir)
                            }
                            importBook(imported, folder).also { visit(it.id) }
                        }
                    }
                }
            }
            when {
                backup -> {
                    val names = libraries.map(::libraryName).toSet()
                    val name = generateSequence(1) { it + 1 }.map { if (it == 1) title else "$title（$it）" }.first { it !in names }
                    prefs.edit().putString("name.$key", name).apply()
                    activate(key)
                    message = "备份已恢复到独立资料库"
                }
                type == Pick.Image -> {
                    val ed = checkNotNull(current)
                    val image = (result as Fields).place(ed.page, point ?: ed.page.bounds.center, 240f)
                    ed.add(image)
                    ed.use(Tool.Lasso)
                    ed.selection = setOf(image.id)
                }
                type == Pick.Pdf -> checkNotNull(current).insertPdf(result as Book)
                type == Pick.Audio -> {
                    val ed = checkNotNull(current)
                ed.attach(Take(result as Fields, emptyList()))
                    panel = Panel.Audio
                }
                else -> bind(result as Book, null)
            }
            load()
        }
    }

    fun export(output: Send, uri: Uri) {
        val book = editor?.book
        editor?.savePosition()
        work("正在导出文件") {
            db {
                app.cacheDir.stage { stage ->
                    val file = stage.resolve("export")
                    when (output.format) {
                        Format.ExchangeFile -> Exchange.export(checkNotNull(book), dir, file)
                        Format.Backup -> Exchange.backup(this, file)
                        Format.Pdf -> checkNotNull(book).print(dir, output.indices, file)
                        Format.Png, Format.Images -> checkNotNull(book).png(dir, output.indices, file)
                        Format.Sound -> dir.media("audio", checkNotNull(output.clip).dict("resource").text("hash")).copyTo(file)
                    }
                    resolver.deliver(file, uri)
                }
            }
            message = "文件已导出"
        }
    }

    fun showVersions() = work("正在读取历史版本") {
        val book = checkNotNull(editor).book
        versions = db { versions(book.id) }
        panel = Panel.Versions
    }
    fun version(label: String) = work("正在保存历史版本") {
        val book = checkNotNull(editor).book
        versions = db { snapshot(book, label); versions(book.id) }
        panel = Panel.Versions
    }
    fun restoreVersion(item: Version) = work("正在恢复历史版本") {
        val ed = checkNotNull(editor)
        val book = ed.book
        ed.savePosition()
        val restored = db {
            val other = version(item.id)
            check(other.id == book.id)
            val folder = catalog().single { it.id == book.id }.folder
            importBook(other.duplicate("${other.title} · ${item.name}"), folder).also { visit(it.id) }
        }
        bind(restored, null)
        load()
    }

    fun play(ed: Editor, clip: Fields, offset: Long = 0) {
        val resource = clip.dict("resource")
        val source = dir.media("audio", resource.text("hash"))
        if (resource.text("container") !in setOf("aiff", "caf")) {
            audio.play(source, ed, clip, offset)
            return
        }
        val menu = panel
        audio.stop()
        work("正在准备音频") {
            app.cacheDir.stage { cache ->
                val wave = cache.resolve("playback.wav")
                withContext(Dispatchers.IO) { source.decodeWave(wave) }
                if (foreground && editor === ed) {
                    audio.play(wave, ed, clip, offset)
                    if (menu == Panel.Audio && offset == 0L) panel = menu
                }
            }
        }
    }

    fun startRecording() = work("正在准备录音") {
        val ed = checkNotNull(editor)
        val book = ed.book
        val page = ed.page
        val draft = db { newRecording(book, page) }
        recordings = recordings + draft
        if (foreground) audio.record(page.id, dir, draft)
        else {
            db { discardDraft(book.id, draft) }
            recordings = recordings - draft
        }
    }
    private suspend fun saveRecording(ed: Editor, key: String) {
        val book = ed.book
        val take = db { recorded(book, key) }
        check(editor === ed)
        ed.attach(take)
        write { java.nio.file.Files.deleteIfExists(dir.draftFile(key).toPath()) }
        recordings = recordings - key
    }
    fun recoverRecording(key: String) = work("正在保存录音") {
        saveRecording(checkNotNull(editor), key)
        panel = Panel.Audio
    }
    fun removeRecording(key: String) = work("正在删除录音草稿") {
        val doc = checkNotNull(editor).book.id
        db { discardDraft(doc, key) }
        recordings = recordings - key
        panel = Panel.Audio
    }
    fun finishRecording(close: Boolean = false) {
        if (!audio.recording) return
        val ed = checkNotNull(editor)
        work("正在保存录音") {
            val key = audio.finish()
            saveRecording(ed, key)
            if (close) {
                reference = null
                editor = null
                load()
            }
        }
    }
    override fun onCleared() {
        audio.stop()
        search.close()
        writer.launch {
            store?.close()
            serial.close()
        }
    }
}
