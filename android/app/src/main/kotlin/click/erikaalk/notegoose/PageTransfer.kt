package click.erikaalk.notegoose

// 两本笔记共用一个页面编号。页面归属、录音标记和两本笔记的操作记录必须同时提交。
internal class PageTransfer(val data: Fields) {
    val source = data.text("source")
    val destination = data.text("destination")
    val entries = data.list("entries")
    private val sounds = data.list("sounds")
    private val ids = entries.mapTo(linkedSetOf()) { it.dict("original").id }

    init {
        require(source != destination && entries.isNotEmpty() && entries.size == ids.size)
        require(entries.all { it.dict("original").id == it.dict("received").id })
    }

    fun peer(id: String): String {
        require(id == source || id == destination)
        return if (id == source) destination else source
    }
    fun operation(id: String) = data.text(if (id == source) "sourceOperation" else "destinationOperation")
    fun focus(id: String, forward: Boolean) = when {
        id == source -> if (forward) data.text("sourceFocus") else ids.first()
        else -> if (forward) ids.first() else data.text("destinationAnchor")
    }
    fun inverse() = fields("transfer" to fields("_0" to data, "forward" to false))

    // 原版根据 sounds.cues 移动已有的记录。副本的页码可能因撤销而暂时不可见。
    fun including(cues: List<Fields>): PageTransfer {
        val byClip = cues.groupBy { it.dict("time").text("clip") }
        var changed = false
        val expanded = sounds.map { sound ->
            val original = sound.list("cues")
            val known = original.mapTo(hashSetOf()) { it.id }
            val added = byClip[sound.dict("received").id].orEmpty().filterNot { it.id in known }
            if (added.isEmpty()) return@map sound
            changed = true
            sound.update("cues" to original + added.map {
                it.update("time" to it.dict("time").update("clip" to sound.text("original")))
            })
        }
        return if (changed) PageTransfer(data.update("sounds" to expanded)) else this
    }

    fun saveInverse(lib: Library) {
        for (doc in listOf(source, destination)) {
            val op = operation(doc)
            val detail = lib.db.query("SELECT detail FROM operations WHERE doc=? AND id=? AND command='transferPages'",
                doc, op) { getBlob(0).fields() }.singleOrNull() ?: continue
            val saved = detail.dict("inverse").dict("transfer").dict("_0")
            require(saved.text("sourceOperation") == operation(source) && saved.text("destinationOperation") == operation(destination))
            lib.db.exec("UPDATE operations SET detail=? WHERE doc=? AND id=?",
                detail.update("inverse" to inverse()).binary(), doc, op)
        }
    }

    fun redoEffect(acting: Book, other: Book): Fields {
        val from = if (acting.id == source) acting else other
        val placeholder = data.optional("replacement")?.id
        val copy = data.update("placeholderCover" to (placeholder != null && from.meta.opt("coverPageID") == placeholder))
        return fields("transfer" to fields("_0" to copy, "forward" to true))
    }

    fun apply(lib: Library, acting: Book, other: Book, forward: Boolean): Pair<Book, Book> {
        require(peer(acting.id) == other.id)
        val from = if (acting.id == source) acting else other
        val to = if (acting.id == source) other else acting
        val leaving = if (forward) from else to
        val arriving = if (forward) to else from
        val current = leaving.pages.associateBy { it.id }
        for (entry in entries) {
            val page = entry.dict(if (forward) "original" else "received")
            require(current[page.id]?.meta?.plist == page.plist) { "待移动的页面已发生变化" }
        }
        val drafts = lib.db.query("""SELECT payload FROM recording_drafts WHERE doc=?
            UNION ALL SELECT c.payload FROM recording_cues c JOIN recording_drafts d ON d.id=c.draft WHERE d.doc=?""",
            leaving.id, leaving.id) { getBlob(0).fields() }
        require(drafts.none { it.text("page") in ids }) { "请先保存涉及这些页面的录音草稿" }
        val pages = arriving.pages.toMutableList()
        val rest = leaving.pages.filterNot { it.id in ids }.toMutableList()
        val blank = data.optional("replacement")
        if (forward) {
            if (blank != null) {
                require(rest.isEmpty())
                rest.add(Sheet(blank))
            }
            val received = entries.map {
                val meta = it.dict("received")
                current.getValue(meta.id).copy(meta = meta)
            }
            pages.addAll(data.int("destinationSlot"), received)
        } else {
            if (blank != null) {
                require(pages.single().meta.plist == blank.plist && pages.single().layers.isEmpty()) { "请先撤销占位页面上的编辑" }
                pages.clear()
            }
            for (entry in entries.sortedBy { it.int("slot") }) {
                val meta = entry.dict("original")
                pages.add(entry.int("slot"), current.getValue(meta.id).copy(meta = meta))
            }
        }
        require(rest.isNotEmpty() && pages.isNotEmpty())
        val clips = sounds.map { it.dict("received") }
        val existing = leaving.cues.associateBy { it.id }
        val visible = (pages + rest).mapTo(hashSetOf()) { it.id }
        val cues = sounds.flatMap { sound ->
            val sourceClip = sound.text("original")
            val destinationClip = sound.dict("received").id
            val expected = if (forward) sourceClip else destinationClip
            val clip = if (forward) destinationClip else sourceClip
            sound.list("cues").map { saved ->
                val cue = existing.getValue(saved.id)
                val page = cue.text("page")
                require(page == saved.text("page") && (page in ids || page !in visible))
                require(cue.dict("time").text("clip") == expected)
                cue.update("time" to cue.dict("time").update("clip" to clip))
            }
        }
        val clipIds = clips.map { it.id }.toSet()
        val movingCues = cues.mapTo(hashSetOf()) { it.id }
        // 部分安卓恢复记录将副本的时间标记存放在移动操作内。重新安装录音时一并导入。
        val archived = data.list("retainedCues")
        if (archived.isNotEmpty()) {
            require(forward && archived.all { it.dict("time").text("clip") in clipIds &&
                it.text("page") !in visible && it.id !in existing })
            PageTransfer(data.update("retainedCues" to null)).including(archived).saveInverse(lib)
        }
        val header = if (forward && data.flag("placeholderCover"))
            leaving.meta.update("coverPageID" to requireNotNull(blank).id) else leaving.meta
        val departing = leaving.copy(meta = header, pages = rest, revision = leaving.revision + 1,
            audio = if (forward) leaving.audio else leaving.audio.filterNot { it.id in clipIds },
            cues = leaving.cues.filterNot { it.id in movingCues })
        var receiving = arriving.copy(pages = pages, revision = arriving.revision + 1,
            audio = if (forward) arriving.audio + clips else arriving.audio,
            cues = (arriving.cues + cues + archived).sortedBy { it.dict("time").long("offsetMS") })
        if (!forward && blank != null && receiving.meta.opt("coverPageID") == blank.id) {
            val cover = data.optional("sourceReferences")?.opt("coverPageID")
            receiving = receiving.copy(meta = receiving.meta.update("coverPageID" to cover))
        }
        departing.validate(retainHistory = true)
        receiving.validate(retainHistory = true)
        for ((kind, hash) in receiving.resources() - arriving.resources()) {
            require(lib.dir.media(kind, hash).sha() == hash) { "移动页面所需的原件不完整" }
        }
        for (id in ids) {
            lib.db.exec("UPDATE pages SET doc=? WHERE id=? AND doc=?", arriving.id, id, leaving.id)
        }
        lib.writeBook(leaving, departing, transferred = ids)
        lib.writeBook(arriving, receiving, transferred = ids)
        return if (leaving.id == acting.id) departing to receiving else receiving to departing
    }

    companion object {
        // 连续跨笔记移动时沿录音的来源追溯，两个文档的逆操作始终引用相同的标记。
        fun trackCopies(lib: Library, destination: String, added: List<Fields>) {
            if (added.isEmpty()) return
            val pending = ArrayDeque<Pair<String, List<Fields>>>()
            pending.add(destination to added)
            while (pending.isNotEmpty()) {
                val (doc, cues) = pending.removeFirst()
                val moves = lib.db.query("""SELECT detail FROM operations
                    WHERE doc=? AND command='transferPages' AND undoneBy IS NULL""", doc) {
                    PageTransfer(getBlob(0).fields().dict("inverse").dict("transfer").dict("_0"))
                }
                for (move in moves) {
                    if (move.destination != doc) continue
                    val linked = move.including(cues)
                    if (linked === move) continue
                    linked.saveInverse(lib)
                    val ids = cues.mapTo(hashSetOf()) { it.id }
                    pending.add(linked.source to linked.sounds.flatMap { it.list("cues") }.filter { it.id in ids })
                }
            }
        }

        fun prepare(from: Book, to: Book, selected: Set<String>): PageTransfer {
            require(from.id != to.id && selected.isNotEmpty())
            val entries = from.pages.mapIndexedNotNull { index, page ->
                if (page.id !in selected) return@mapIndexedNotNull null
                fields("slot" to index, "original" to page.meta, "received" to page.meta.update("assetHash" to from.pdf(page)))
            }
            require(entries.size == selected.size)
            val remaining = from.pages.filterNot { it.id in selected }
            val blank = if (remaining.isNotEmpty()) null else fields("id" to uuid(), "template" to "blank.v1",
                "mapping" to entries.first().dict("original").dict("mapping"))
            val focus = blank?.id ?: remaining[minOf(entries.first().int("slot"), remaining.lastIndex)].id
            val sounds = from.audio.mapNotNull { clip ->
                val cues = from.cues.filter { it.text("page") in selected && it.dict("time").text("clip") == clip.id }
                if (cues.isEmpty()) null else fields("original" to clip.id, "received" to clip.update("id" to uuid()), "cues" to cues)
            }
            return PageTransfer(fields("source" to from.id, "destination" to to.id,
                "sourceOperation" to uuid(), "destinationOperation" to uuid(), "entries" to entries,
                "destinationSlot" to to.pages.size, "sourceFocus" to focus, "destinationAnchor" to to.pages.last().id,
                "replacement" to blank, "sounds" to sounds,
                "sourceReferences" to fields("coverPageID" to from.meta.opt("coverPageID"))))
        }
    }
}

internal fun Library.transfer(from: Book, selected: Set<String>, target: String): Replay = db.transaction {
    val to = read(target)
    val move = PageTransfer.prepare(from, to, selected)
    val (source, destination) = move.apply(this, from, to, true)
    val request = fields("transferPages" to fields("_0" to selected, "to" to target))
    val inverse = move.inverse()
    for (book in listOf(source, destination)) {
        val detail = fields("request" to request, "focus" to move.focus(book.id, true), "inverse" to inverse)
        db.exec("INSERT INTO operations(id,doc,revision,command,target,detail) VALUES(?,?,?,'transferPages',?,?)",
            move.operation(book.id), book.id, book.revision, move.operation(move.peer(book.id)), detail.binary())
    }
    Replay(source, source.pages.indexOfFirst { it.id == move.focus(from.id, true) }, history(from.id))
}
