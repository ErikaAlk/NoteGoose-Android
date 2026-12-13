package click.erikaalk.notegoose

import com.dd.plist.NSData

internal data class History(val undo: Boolean, val redo: Boolean)
internal data class Replay(val book: Book, val focus: Int, val history: History)
// null 表示保留既有图层，空列表表示恢复原版按表内顺序绘制的页面。
internal data class LayerReplay(val page: String, val slots: List<Fields>?)
internal data class PageRequest(val name: String, val target: String, val request: Fields) {
    constructor(name: String, target: String, args: Fields, type: String) :
        this(name, target, fields(type to args))
}

internal fun Sheet.command(type: String, vararg args: Pair<String, Any?>,
                           target: String = id, name: String = type) =
    PageRequest(name, target, fields("page" to id, *args), type)

// 保留原版页面版式请求的边界字段，新纸张随页面几何信息一同保存和撤销。
internal fun Sheet.changePaper(rule: Ruling, dark: Boolean = this.dark): Pair<Sheet, PageRequest> {
    require(pdfIndex == null)
    return copy(meta = meta.update("template" to rule.key, "androidDarkPaper" to true.takeIf { dark },
        "androidSmallGrid" to true.takeIf { rule.smallGrid })) to
        command("resizePage", "bounds" to bounds.record(), "template" to rule.key, name = "setPaper")
}

internal fun Layer.objectRecord() = fields(kind.key to fields("_0" to data))
internal fun Fields.pageObject(): Layer {
    require(plist.count() == 1)
    val kind = Kind.entries.single { it.key in this }
    return Layer(kind, dict(kind.key).dict("_0"))
}

private fun Fields.stroke() = (plist["payload"] as NSData).bytes().fields().also { require(it.id == id) }
private fun Sheet.saved(index: Int, order: List<Fields>) = fields(
    "page" to meta, "index" to index, "layers" to order,
    "lockedRefs" to layers.filter { it.id in locked }.map { it.ref },
    "ink" to layers.filter { it.kind == Kind.Ink }.map { fields("id" to it.id, "payload" to NSData(it.data.binary())) },
    "images" to layers.filter { it.kind == Kind.Image }.map { it.data },
    "shapes" to layers.filter { it.kind == Kind.Shape }.map { it.data },
    "textBoxes" to layers.filter { it.kind == Kind.Text }.map { it.data }
)

private fun Fields.restorePage() = Sheet.read(fields(
    "page" to dict("page"), "layerOrder" to list("layers"), "lockedRefs" to list("lockedRefs"),
    "strokes" to list("ink").map { it.stroke() }, "images" to list("images"),
    "shapes" to list("shapes"), "textBoxes" to list("textBoxes")
))

// 对应原版 PageInverse。只保存此次变动涉及的对象，完整页面仅用于恢复被删除的页面。
private fun Book.inverseOf(current: Book, focus: String, library: Library, replay: Fields? = null): Fields {
    val order = pages.map { it.id }
    val next = current.pages.map { it.id }
    val removed = order - next.toSet()
    val added = next - order.toSet()
    return when {
        removed.isNotEmpty() -> {
            require(added.isEmpty())
            fields("restorePages" to fields("_0" to pages.mapIndexedNotNull { i, p ->
                if (p.id in removed) p.saved(i, library.slots(p.id)) else null
            }))
        }
        added.isNotEmpty() -> fields("removeBatch" to fields("_0" to added,
            "anchor" to if (focus in order) focus else order.first()))
        order != next -> fields("pageOrder" to fields("_0" to order, "focus" to focus))
        audio != current.audio -> {
            val dropped = audio.singleOrNull { a -> current.audio.none { it.id == a.id } }
            val clip = dropped ?: current.audio.single { a -> audio.none { it.id == a.id } }
            fields("audio" to fields("page" to focus, "clip" to clip, "install" to (dropped != null),
                "cues" to cues.filter { it.dict("time").text("clip") == clip.id }))
        }
        replay != null && "layers" in replay -> {
            val id = replay.dict("layers").text("page")
            fields("layers" to fields("page" to id, "slots" to library.slots(id)))
        }
        pages == current.pages -> {
            require(meta.plist["contents"] != current.meta.plist["contents"])
            fields("contents" to fields("page" to focus, "value" to meta.optional("contents")))
        }
        else -> {
            val index = pages.indices.single { pages[it] != current.pages[it] }
            pages[index].inverseOf(current.pages[index], library, replay)
        }
    }
}

private fun Sheet.inverseOf(current: Sheet, library: Library, replay: Fields?): Fields {
    require(id == current.id)
    // 原版单个对象的操作沿用隐式图层。改写为整组交换会在恢复时固定当下的可见顺序。
    val type = replay?.plist?.keys?.single()
    if (type != null) {
        val args = replay.dict(type)
        fun savedInk(ids: List<String>): List<Fields> {
            val ink = layers.filter { it.kind == Kind.Ink }.associateBy { it.id }
            return ids.map { fields("id" to it, "payload" to NSData(ink.getValue(it).data.binary())) }
        }
        when (type) {
            "shape", "image", "textBox" -> {
                val previous = layers.singleOrNull { it.id == args.id }
                return fields(type to fields("page" to id, "id" to args.id, "value" to previous?.data))
            }
            "link" -> {
                val ref = args.dict("ref")
                val previous = layers.single { it.id == ref.id && it.kind.key == ref.text("kind") }
                return fields(type to fields("page" to id, "ref" to ref, "target" to previous.data.optional("link")))
            }
            "exchangeInk" -> return fields(type to fields("page" to id, "remove" to args.list("insert").map { it.id },
                "insert" to savedInk(args.strings("remove"))))
            "replaceInk" -> return fields(type to fields("page" to id, "with" to savedInk(args.list("with").map { it.id })))
        }
    }
    if (locked != current.locked) {
        return fields("locks" to fields("page" to id, "refs" to layers.filter { it.id in locked }.map { it.ref }))
    }
    if (meta.plist["bookmarks"] != current.meta.plist["bookmarks"]) {
        return fields("bookmarks" to fields("page" to id, "rows" to meta.list("bookmarks")))
    }
    if (map.plist != current.map.plist || paper != current.paper || dark != current.dark ||
        meta.flag("androidSmallGrid") != current.meta.flag("androidSmallGrid")) {
        return fields("pageGeometry" to fields("_0" to meta, "objects" to layers.map { it.objectRecord() }))
    }
    val before = layers.associateBy { it.id }
    val after = current.layers.associateBy { it.id }
    val remove = current.layers.filter { it !== before[it.id] }
    val install = layers.filter { it !== after[it.id] }
    val keepSlots = type != "objects" && implicitOrder == current.implicitOrder
    if (keepSlots && type == null && remove.size == 1 && remove.single().kind != Kind.Ink &&
        (install.isEmpty() || install.singleOrNull()?.id == remove.single().id)) {
        val item = remove.single()
        val key = if (item.kind == Kind.Text) "textBox" else item.kind.key
        return fields(key to fields("page" to id, "id" to item.id, "value" to before[item.id]?.data))
    }
    if (keepSlots && type == null && remove.isNotEmpty() && remove.map { it.id } == install.map { it.id } &&
        install.all { it.kind == Kind.Ink }) {
        return fields("replaceInk" to fields("page" to id, "with" to install.map {
            fields("id" to it.id, "payload" to NSData(it.data.binary()))
        }))
    }
    if (keepSlots && remove.isEmpty() && install.isNotEmpty() && install.all { it.kind == Kind.Ink } &&
        current.layers == layers.filter { it.id in after }) {
        return fields("restoreStrokes" to fields("page" to id, "removed" to install.map {
            fields("id" to it.id, "payload" to NSData(it.data.binary()))
        }))
    }
    if (keepSlots && install.isEmpty() && remove.isNotEmpty() && remove.all { it.kind == Kind.Ink } &&
        layers == current.layers.filter { it.id in before }) {
        return fields("removeStrokes" to fields("page" to id, "ids" to remove.map { it.id }))
    }
    val slots = library.slots(id)
    if (remove.isEmpty() && install.isEmpty()) return fields("layers" to fields("page" to id, "slots" to slots))
    val explicit = slots.mapTo(hashSetOf()) { it.id }
    // 原版交换对象需要包含全部可见引用。保留前缀长度，以便恢复隐式图层及已擦除对象的空位。
    return fields("objects" to fields("page" to id, "remove" to remove.map { it.ref },
        "install" to install.map { it.objectRecord() }, "slotCount" to slots.size,
        "order" to (slots + layers.filter { it.id !in explicit }.map { it.ref })))
}

private fun Sheet.reordered(refs: List<Fields>, all: Boolean): Sheet {
    val remaining = layers.associateByTo(linkedMapOf()) { it.id }
    require(refs.distinctBy { it.id }.size == refs.size && remaining.size == layers.size)
    val ordered = refs.mapNotNull { ref ->
        remaining.remove(ref.id)?.also { require(it.kind.key == ref.text("kind")) }
    }
    if (all) require(remaining.isEmpty())
    return copy(layers = ordered + remaining.values)
}

private fun Sheet.exchange(remove: List<Fields>, install: List<Layer>, order: List<Fields>): Sheet {
    val before = layers.associateBy { it.id }
    val ids = remove.mapTo(hashSetOf()) { it.id }
    require(remove.size == ids.size && remove.all { before[it.id]?.kind?.key == it.text("kind") })
    val items = layers.filter { it.id !in ids } + install
    return copy(layers = items, locked = locked.intersect(items.map { it.id }.toSet())).reordered(order, true)
}

private fun applyToPage(page: Sheet, type: String, args: Fields): Sheet {
    val id = page.id
    return when (type) {
        "objects" -> page.exchange(args.list("remove"), args.list("install").map { it.pageObject() },
            args.list("order"))
        "locks" -> {
            val refs = args.list("refs")
            val byId = page.layers.associateBy { it.id }
            require(refs.all { byId[it.id]?.kind?.key == it.text("kind") })
            page.copy(locked = refs.mapTo(hashSetOf()) { it.id })
        }
        "layers" -> page.reordered(args.list("slots"), false)
        "pageGeometry" -> {
            val layers = args.list("objects").map { it.pageObject() }
            require(layers.map { it.id to it.kind } == page.layers.map { it.id to it.kind })
            page.copy(meta = args.dict("_0"), layers = layers)
        }
        "bookmarks" -> page.copy(meta = page.meta.update("bookmarks" to args.list("rows").ifEmpty { null }))
        "link" -> {
            val ref = args.dict("ref")
            val target = page.layers.single { it.id == ref.id && it.kind.key == ref.text("kind") }
            page.copy(layers = page.layers.map { if (it === target) it.update("link" to args.optional("target")) else it })
        }
        "shape", "image", "textBox" -> {
            val kind = when (type) { "shape" -> Kind.Shape; "image" -> Kind.Image; else -> Kind.Text }
            val item = args.optional("value")?.let { Layer(kind, it) }
            val target = args.id
            val index = page.layers.indexOfFirst { it.id == target && it.kind == kind }
            require(item == null || item.id == target)
            val layers = page.layers.toMutableList()
            if (item == null) layers.removeAt(index)
            else if (index >= 0) layers[index] = item
            else layers.add(item)
            page.copy(layers = layers)
        }
        "exchangeInk", "removeStrokes", "restoreStrokes", "replaceInk" -> {
            val saved = when (type) {
                "exchangeInk" -> args.list("insert")
                "restoreStrokes" -> args.list("removed")
                "replaceInk" -> args.list("with")
                else -> emptyList()
            }.associate { it.id to Layer(Kind.Ink, it.stroke()) }.toMutableMap()
            val erase = when (type) {
                "exchangeInk" -> args.strings("remove")
                "removeStrokes" -> args.strings("ids")
                "replaceInk" -> saved.keys.toList()
                else -> emptyList()
            }.toSet()
            require(page.layers.count { it.kind == Kind.Ink && it.id in erase } == erase.size)
            val result = page.layers.mapNotNull { if (it.id in erase) saved.remove(it.id) else it } + saved.values
            page.copy(layers = result)
        }
        else -> error("无法识别此页面操作")
    }
}

private data class Result(val book: Book, val focus: String, val orders: List<LayerReplay> = emptyList())

private fun Library.applyEffect(book: Book, effect: Fields): Result {
    val type = effect.plist.keys.single()
    val args = effect.dict(type)
    val pages = book.pages.toMutableList()
    fun index(id: String) = pages.indexOfFirst { it.id == id }.also { require(it >= 0) { "找不到操作所涉及的页面" } }
    return when (type) {
        "removeBatch", "remove" -> {
            val ids = if (type == "remove") listOf(args.text("_0")) else args.strings("_0")
            val start = index(ids.first())
            require(ids.toSet().size == ids.size && ids.size < pages.size && ids.all { index(it) >= 0 })
            pages.removeAll { it.id in ids }
            Result(book.withPages(pages), args.opt("anchor") ?: pages[minOf(start, pages.lastIndex)].id)
        }
        "restorePages" -> {
            val saved = args.list("_0")
            for (entry in saved.sortedBy { it.int("index") }) pages.add(entry.int("index"), entry.restorePage())
            Result(book.withPages(pages), saved.first().dict("page").id, saved.map {
                LayerReplay(it.dict("page").id, it.list("layers"))
            })
        }
        "restore" -> {
            val page = Sheet(args.dict("_0"), args.list("strokes").map { Layer(Kind.Ink, it) })
            pages.add(args.int("at"), page)
            Result(book.withPages(pages), page.id)
        }
        "move" -> {
            val id = args.text("_0")
            val page = pages.removeAt(index(id))
            pages.add(args.int("to"), page)
            Result(book.copy(pages = pages), id)
        }
        "pageOrder" -> {
            val order = args.strings("_0")
            val byId = pages.associateBy { it.id }
            require(order.size == pages.size && order.toSet() == byId.keys)
            Result(book.copy(pages = order.map(byId::getValue)), args.text("focus"))
        }
        "audio" -> {
            val clip = args.dict("clip")
            val attach = args.flag("install")
            require(book.audio.none { it.id == clip.id } == attach)
            val clips = if (attach) book.audio + clip else book.audio.filterNot { it.id == clip.id }
            val cues = if (attach) book.cues + args.list("cues")
                else book.cues.filterNot { it.dict("time").text("clip") == clip.id }
            Result(book.copy(audio = clips, cues = cues), args.text("page"))
        }
        "contents" -> Result(book.copy(meta = book.meta.update("contents" to args.optional("value"))), args.text("page"))
        else -> {
            val id = if (type == "pageGeometry") args.dict("_0").id else args.text("page")
            val previous = pages[index(id)]
            val next = applyToPage(previous, type, args)
            val order = when (type) {
                "layers" -> args.list("slots")
                "objects" -> {
                    val refs = args.list("order")
                    if ("slotCount" in args) {
                        val count = args.int("slotCount")
                        require(count in 0..refs.size)
                        refs.take(count)
                    } else refs.takeUnless {
                        previous.implicitOrder && refs.size == next.layers.size &&
                            previous.layers.map { it.id } == next.layers.map { it.id }
                    }
                }
                else -> null
            }
            Result(book.replace(next), id, listOf(LayerReplay(id, order)))
        }
    }
}

private const val UNDO = """SELECT id,command,target,detail FROM operations WHERE doc=? AND undoneBy IS NULL
    AND command NOT IN ('undo','redo') ORDER BY revision DESC LIMIT 1"""
private const val REDO = """SELECT operation,forward FROM redo_stack WHERE doc=? ORDER BY undoRevision DESC LIMIT 1"""

internal fun Library.history(id: String) = History(
    db.query("SELECT 1 FROM ($UNDO)", id) { true }.isNotEmpty(),
    db.query("SELECT 1 FROM ($REDO)", id) { true }.isNotEmpty()
)

internal fun Library.record(before: Book, after: Book, action: PageRequest, previous: String, focus: String) {
    if (action.name == "addStroke") {
        db.exec("""INSERT INTO operations(id,doc,revision,command,target,inverse)
            VALUES(?,?,?,'addStroke',?,'removeStroke')""", uuid(), after.id, after.revision, action.target)
        return
    }
    if (action.name == "copyPages" && after.cues.size > before.cues.size) {
        val existing = before.cues.mapTo(hashSetOf()) { it.id }
        PageTransfer.trackCopies(this, after.id, after.cues.filterNot { it.id in existing })
    }
    val inverse = before.inverseOf(after, previous, this)
    val detail = fields("request" to action.request, "focus" to focus, "inverse" to inverse)
    db.exec("INSERT INTO operations(id,doc,revision,command,target,detail) VALUES(?,?,?,?,?,?)",
        uuid(), after.id, after.revision, action.name, action.target, detail.binary())
}

private data class Step(val id: String, val effect: Fields, val focus: String)

private fun Library.step(book: Book, redo: Boolean): Step {
    if (redo) return db.query(REDO, book.id) {
        val entry = getBlob(1).fields()
        Step(getText(0), entry.dict("effect"), entry.text("focus"))
    }.single()
    return db.query(UNDO, book.id) {
        if (getText(1) == "addStroke") {
            val id = getText(2)
            val page = book.pages.single { page -> page.layers.any { it.id == id && it.kind == Kind.Ink } }
            Step(getText(0), fields("removeStrokes" to fields("page" to page.id, "ids" to listOf(id))), page.id)
        } else {
            val detail = getBlob(3).fields()
            Step(getText(0), detail.dict("inverse"), detail.text("focus"))
        }
    }.single()
}

private fun Library.finishStep(book: Book, step: Step, redo: Boolean, focus: String, forward: Fields?) {
    val operation = uuid()
    val command = if (redo) "redo" else "undo"
    if (redo) {
        db.exec("UPDATE operations SET undoneBy=NULL WHERE id=? AND doc=?", step.id, book.id)
        db.exec("DELETE FROM redo_stack WHERE operation=? AND doc=?", step.id, book.id)
    } else {
        val entry = fields("effect" to requireNotNull(forward), "focus" to step.focus)
        db.exec("INSERT INTO redo_stack(doc,undoRevision,operation,forward) VALUES(?,?,?,?)",
            book.id, book.revision, step.id, entry.binary())
        db.exec("UPDATE operations SET undoneBy=? WHERE id=? AND doc=?", operation, step.id, book.id)
    }
    val detail = fields("request" to fields(command to fields()), "focus" to focus)
    db.exec("INSERT INTO operations(id,doc,revision,command,target,detail) VALUES(?,?,?,?,?,?)",
        operation, book.id, book.revision, command, step.id, detail.binary())
}

internal fun Library.replay(book: Book, redo: Boolean): Replay = db.transaction {
    val step = step(book, redo)
    if ("transfer" in step.effect) {
        val payload = step.effect.dict("transfer")
        val saved = PageTransfer(payload.dict("_0"))
        require(payload.flag("forward") == redo && step.id == saved.operation(book.id))
        val partner = saved.peer(book.id)
        val removed = db.query("SELECT trashed FROM library WHERE doc=?", partner) { getLong(0) }.singleOrNull()
        require(removed != null) { "另一本笔记已被彻底删除，无法恢复此次移动" }
        require(removed == 0L) { "请先从回收站恢复另一本笔记" }
        val head = if (redo) "SELECT operation FROM ($REDO)" else "SELECT id FROM ($UNDO)"
        val otherId = db.query(head, partner) { getText(0) }.singleOrNull()
        require(otherId == saved.operation(partner)) {
            if (redo) "请先恢复另一本笔记的前序编辑" else "请先撤销另一本笔记的后续编辑"
        }
        val otherBook = read(partner)
        val peer = this.step(otherBook, redo)
        require(peer.effect.plist == step.effect.plist)
        val to = if (book.id == saved.destination) book else otherBook
        val move = if (redo) saved else saved.including(to.cues)
        if (move !== saved) move.saveInverse(this)
        val (after, other) = move.apply(this, book, otherBook, redo)
        val forward = if (redo) null else move.redoEffect(book, otherBook)
        val focus = move.focus(book.id, redo)
        finishStep(after, step, redo, focus, forward)
        finishStep(other, peer, redo, move.focus(partner, redo), forward)
        return@transaction Replay(after, after.pages.indexOfFirst { it.id == focus }, history(after.id))
    }
    val result = applyEffect(book, step.effect)
    var after = result.book.copy(revision = book.revision + 1)
    val focus = if (redo) step.focus else result.focus
    val index = after.pages.indexOfFirst { it.id == focus }
    require(index >= 0) { "恢复后的页面编号无效" }
    after.validate(retainHistory = true)
    for ((kind, hash) in after.resources() - book.resources()) {
        require(dir.media(kind, hash).sha() == hash) { "找不到历史记录中的原件" }
    }
    val forward = if (redo) null else book.inverseOf(after, result.focus, this, step.effect)
    val orders = result.orders.associateBy { it.page }
    writeBook(book, after, replay = orders)
    // 由 ordered_ink 同时解析原始笔迹顺序和局部擦除产生的片段顺序。
    if (orders.isNotEmpty()) after = after.copy(pages = after.pages.map { if (it.id in orders) page(it.meta) else it })
    finishStep(after, step, redo, focus, forward)
    Replay(after, index, history(book.id))
}
