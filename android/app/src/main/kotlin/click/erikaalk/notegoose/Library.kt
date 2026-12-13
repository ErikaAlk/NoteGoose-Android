package click.erikaalk.notegoose

import com.dd.plist.NSArray
import com.dd.plist.NSDictionary
import com.dd.plist.NSObject
import com.dd.plist.NSString
import java.io.File
import java.nio.file.Files
import java.text.Normalizer

internal data class Listing(
    val id: String, val title: String, val folder: String?, val removed: Long, val favorite: Boolean,
    val count: Int, val tags: List<String>, val revision: Long
)
internal data class Folder(val id: String, val parent: String?, val title: String)
internal data class Version(val id: String, val name: String, val created: Long, val count: Int)

internal fun tagKey(s: String) = Normalizer.normalize(s.trim(), Normalizer.Form.NFKC).lowercase()

// 同一资料库的读取、写入和导出由同一个串行执行器负责，画布只持有不可变快照。
internal class Library(val dir: File, verify: Boolean = false) : AutoCloseable {
    init { if (!verify) dir.mkdirs() }
    val db = Schema.open(dir, main = true, verify)
    val reading = Schema.open(dir, main = false, verify)
    override fun close() {
        reading.close()
        db.close()
    }

    fun ensureFinalized() {
        check(db.query("SELECT count(*) FROM recording_drafts") { getInt(0) }.single() == 0) { "请先完成录音" }
    }
    fun verifyIndex() {
        require(db.query("""SELECT 1 FROM docs d LEFT JOIN library l ON l.doc=d.id
            WHERE l.doc IS NULL OR d.revision < 0 LIMIT 1""") { true }.isEmpty()) { "资料库目录缺少笔记" }
        require(db.query("""SELECT 1 FROM strokes s LEFT JOIN stroke_order o ON o.stroke=s.id
            WHERE o.sequence IS NULL LIMIT 1""") { true }.isEmpty()) { "笔迹顺序记录不完整" }
        require(db.query("""SELECT 1 FROM operations o JOIN docs d ON d.id=o.doc
            WHERE o.revision>d.revision OR o.revision<0 LIMIT 1""") { true }.isEmpty()) { "操作记录超出笔记版本" }
        require(db.query("""SELECT 1 FROM redo_stack r LEFT JOIN operations o ON r.operation=o.id
            JOIN docs d ON d.id=r.doc WHERE o.doc IS NULL OR r.doc<>o.doc OR o.undoneBy IS NULL
            OR r.undoRevision>d.revision LIMIT 1""") { true }.isEmpty()) { "恢复记录与笔记版本不一致" }
        require(db.query("SELECT id,doc FROM notebook_versions") {
            idPattern.matches(getText(0)) && idPattern.matches(getText(1))
        }.all { it }) { "历史版本编号无效" }
    }
    fun assets() = db.query("""
        SELECT 'pdf' AS kind, hash FROM docs WHERE hash IS NOT NULL
        UNION SELECT 'pdf', hash FROM document_assets
        UNION SELECT 'pdf', hash FROM pdf_templates
        UNION SELECT 'image', hash FROM image_resources
        UNION SELECT 'audio', hash FROM audio_resources
        UNION SELECT kind, hash FROM version_assets ORDER BY kind, hash
    """) { getText(0) to getText(1) }.toSet()

    fun folders() = db.query("SELECT id,parent,name FROM folders ORDER BY name COLLATE NOCASE") {
        Folder(getText(0), string(1), getText(2))
    }

    fun catalog(): List<Listing> {
        val visits = reading.query("SELECT document,sequence FROM visits") { getText(0) to getLong(1) }.toMap()
        val tags = db.query("SELECT doc,title FROM library_tags ORDER BY key") { getText(0) to getText(1) }
            .groupBy({ it.first }, { it.second })
        return db.query("""SELECT l.doc,l.title,l.folder,l.trashed,f.doc,d.revision,
            (SELECT COUNT(*) FROM pages p WHERE p.doc=l.doc)
            FROM library l JOIN docs d ON l.doc=d.id LEFT JOIN library_favorites f ON f.doc=l.doc
            ORDER BY l.rowid DESC""") {
            Listing(getText(0), getText(1), string(2), getLong(3), !isNull(4), getInt(6),
                tags[getText(0)].orEmpty(), getLong(5))
        }.sortedByDescending { visits[it.id] ?: 0L }
    }

    fun addFolder(parent: String?, name: String) {
        db.exec("INSERT INTO folders VALUES(?,?,?)", uuid(), parent, name)
    }
    fun renameFolder(id: String, name: String) = db.exec("UPDATE folders SET name=? WHERE id=?", name, id)
    fun removeFolder(id: String) = db.transaction {
        val parent = db.query("SELECT parent FROM folders WHERE id=?", id) { string(0) }.single()
        require(db.query("SELECT 1 FROM folders WHERE parent=?", id) { true }.isEmpty())
        db.exec("UPDATE library SET folder=? WHERE folder=?", parent, id)
        db.exec("DELETE FROM folders WHERE id=?", id)
    }
    fun move(id: String, folder: String?) = db.exec("UPDATE library SET folder=? WHERE doc=?", folder, id)
    fun toggleFavorite(item: Listing) {
        if (item.favorite) db.exec("DELETE FROM library_favorites WHERE doc=?", item.id)
        else db.exec("INSERT INTO library_favorites VALUES(?)", item.id)
    }
    fun trash(item: Listing) = db.exec("UPDATE library SET trashed=? WHERE doc=?",
        if (item.removed > 0) 0L else 1L, item.id)

    // 历史操作、剪贴板和收藏的元素可以单独保留原件，不能只按当前页面判断。
    private fun unreferenced(): Set<Pair<String, String>> {
        val candidates = db.query("""
            SELECT 'image',hash FROM image_resources WHERE hash NOT IN (SELECT hash FROM page_images)
            UNION ALL SELECT 'audio',hash FROM audio_resources WHERE hash NOT IN (SELECT hash FROM doc_audio)
            EXCEPT SELECT kind,hash FROM version_assets
        """) { getText(0) to getText(1) }.toMutableSet()
        if (candidates.isEmpty()) return candidates
        fun keep(node: NSObject) {
            when (node) {
                is NSString -> {
                    candidates.remove("image" to node.content)
                    candidates.remove("audio" to node.content)
                }
                is NSDictionary -> node.values.forEach(::keep)
                is NSArray -> node.array.forEach(::keep)
            }
        }
        db.query("""SELECT payload FROM element_favorites UNION ALL SELECT payload FROM ink_clipboard
            UNION ALL SELECT detail FROM operations WHERE detail IS NOT NULL
            UNION ALL SELECT forward FROM redo_stack UNION ALL SELECT payload FROM recording_drafts
            UNION ALL SELECT payload FROM recording_cues""") {
            if (candidates.isNotEmpty()) keep(getBlob(0).plist())
        }
        return candidates
    }

    fun purge(item: Listing) {
        val id = item.id
        val discarded = drafts(id)
        val removed = db.transaction {
            require(db.query("SELECT trashed FROM library WHERE doc=?", id) { getLong(0) }.single() > 0)
            val originals = assets().filter { it.first == "pdf" }
            db.exec("DELETE FROM strokes WHERE page IN (SELECT id FROM pages WHERE doc=?)", id)
            for (table in listOf("redo_stack", "operations", "library_favorites", "library_tags", "shared_deliveries",
                "recording_drafts", "doc_audio", "document_assets", "notebook_versions", "pages", "library")) {
                db.exec("DELETE FROM $table WHERE doc=?", id)
            }
            db.exec("DELETE FROM docs WHERE id=?", id)
            db.exec("DELETE FROM version_payloads WHERE hash NOT IN (SELECT hash FROM version_pages)")
            val unused = unreferenced()
            for ((kind, hash) in unused) db.exec("DELETE FROM ${kind}_resources WHERE hash=?", hash)
            unused + (originals - assets())
        }
        reading.transaction {
            for (table in listOf("positions", "visits", "window_positions")) {
                reading.exec("DELETE FROM $table WHERE document=?", id)
            }
        }
        for ((kind, hash) in removed) Files.deleteIfExists(dir.media(kind, hash).toPath())
        for (key in discarded) Files.deleteIfExists(dir.draftFile(key).toPath())
    }

    fun visit(id: String) = reading.exec("INSERT OR REPLACE INTO visits SELECT ?,COALESCE(MAX(sequence),0)+1 FROM visits", id)
    fun position(id: String) = reading.query("SELECT anchor FROM positions WHERE document=?", id) {
        getBlob(0).fields()
    }.singleOrNull()
    fun remember(id: String, anchor: Fields) =
        reading.exec("INSERT OR REPLACE INTO positions VALUES(?,?)", id, anchor.binary())

    internal fun slots(id: String) = db.query("SELECT kind,object FROM page_layers WHERE page=? ORDER BY position", id) {
        fields("kind" to getText(0), "id" to getText(1))
    }

    internal fun page(meta: Fields): Sheet {
        val id = meta.id
        val locks = db.query("SELECT kind,object FROM object_locks WHERE page=? ORDER BY rowid", id) {
            fields("kind" to getText(0), "id" to getText(1))
        }
        val groups = Kind.entries.map { kind ->
            val from = if (kind == Kind.Ink) "ordered_ink WHERE page=? ORDER BY paintOrder,branchOrder"
                else kind.table + " WHERE page=? ORDER BY rowid"
            val columns = if (kind == Kind.Image) "payload,id,hash" else "payload,id"
            kind.group to db.query("SELECT $columns FROM $from", id) {
                getBlob(0).fields().also {
                    require(it.id == getText(1))
                    if (kind == Kind.Image) require(it.dict("resource").text("hash") == getText(2))
                }
            }
        }
        return Sheet.read(fields("page" to meta, "layerOrder" to slots(id),
            "lockedRefs" to locks, *groups.toTypedArray()))
    }

    fun cover(id: String): Book? {
        val doc = db.query("SELECT metadata FROM docs WHERE id=?", id) { getBlob(0).fields() }.singleOrNull() ?: return null
        val pages = doc.list("pages")
        val cover = pages.firstOrNull { it.id == doc.opt("coverPageID") } ?: pages.first()
        return Book(doc.update("pages" to null), listOf(page(cover)))
    }

    fun read(id: String): Book {
        val (doc, rev) = db.query("SELECT metadata, revision FROM docs WHERE id=?", id) {
            getBlob(0).fields() to getLong(1)
        }.single()
        require(doc.id == id && doc.list("pages").map { it.id }.toSet() ==
            db.query("SELECT id FROM pages WHERE doc=?", id) { getText(0) }.toSet())
        val tags = db.query("SELECT title FROM library_tags WHERE doc=? ORDER BY key", id) { getText(0) }
        val audio = db.query("SELECT payload,id,hash FROM doc_audio WHERE doc=? ORDER BY rowid", id) {
            getBlob(0).fields().also { require(it.id == getText(1) && it.dict("resource").text("hash") == getText(2)) }
        }
        val cues = db.query("""SELECT c.payload,c.id,c.clip,c.offsetMS FROM audio_cues c JOIN doc_audio a ON c.clip=a.id
            WHERE a.doc=? ORDER BY a.rowid,c.offsetMS,c.rowid""", id) {
            getBlob(0).fields().also {
                val time = it.dict("time")
                require(it.id == getText(1) && time.text("clip") == getText(2) && time.long("offsetMS") == getLong(3))
            }
        }
        return Book(doc.update("pages" to null), doc.list("pages").map(::page), rev, tags, audio, cues)
    }

    fun importBook(book: Book, folder: String? = null): Book {
        fun exists(table: String, keys: List<String>) = keys.chunked(500).any { ids ->
            val args = ids.joinToString(",") { "?" }
            db.query("SELECT 1 FROM $table WHERE id IN ($args) LIMIT 1", *ids.toTypedArray()) { true }.isNotEmpty()
        }
        val collision = exists("docs", listOf(book.id)) || exists("pages", book.pages.map { it.id }) ||
            exists("doc_audio", book.audio.map { it.id }) || exists("audio_cues", book.cues.map { it.id }) ||
            Kind.entries.any { kind -> exists(kind.table, book.pages.flatMap { p -> p.layers.filter { it.kind == kind }.map { it.id } }) }
        val copy = if (collision) book.duplicate() else book
        copy.validate()
        db.transaction { writeBook(null, copy, folder) }
        return copy
    }

    private fun writePage(before: Sheet?, after: Sheet, replay: LayerReplay?) {
        val old = before?.layers.orEmpty().associateByTo(linkedMapOf()) { it.id }
        val current = after.layers.associateBy { it.id }
        // 删除对象时保留原版占位。新笔迹由数据库触发器接在已有的显式图层后面。
        val remaining = old.keys.filter { it in current }
        val order = when {
            replay != null -> replay.slots
            before == null && after.implicitOrder -> null
            current.keys.toList() == remaining -> null
            before?.implicitOrder == true && after.implicitOrder &&
                current.keys.filter { it in old } == remaining &&
                after.layers.indices.drop(1).all { i -> after.layers[i - 1].kind <= after.layers[i].kind } -> null
            before != null && current.size > old.size && current.keys.take(old.size) == old.keys.toList() &&
                db.query("SELECT object FROM page_layers WHERE page=? ORDER BY position", after.id) { getText(0) }
                    .let { ids -> ids.isNotEmpty() && ids.filter { it in old } == old.keys.toList() } -> null
            else -> after.layers.map { it.ref }
        }
        if (order != null) db.exec("DELETE FROM page_layers WHERE page=?", after.id)
        if (replay?.slots != null && before != null) {
            // 隐式图片、形状和文字按 rowid 排列。恢复中间对象时按原顺序写回同类记录。
            val positioned = replay.slots.mapTo(hashSetOf()) { it.id }
            val inserted = after.layers.filter { it.kind != Kind.Ink && it.id !in old && it.id !in positioned }
            for (kind in inserted.map { it.kind }.distinct()) {
                db.exec("DELETE FROM " + kind.table + " WHERE page=?", after.id)
                old.values.removeAll { it.kind == kind }
            }
        }
        for ((id, layer) in old) if (id !in current) {
            db.exec("DELETE FROM " + layer.kind.table + " WHERE id=? AND page=?", id, after.id)
        }
        for (layer in after.layers) {
            val kind = layer.kind
            val table = kind.table
            if (layer !== old[layer.id]) {
                val bytes = layer.data.binary()
                if (kind == Kind.Image) {
                    val res = layer.data.dict("resource")
                    val hash = res.text("hash")
                    db.exec("INSERT OR IGNORE INTO image_resources VALUES(?,?,?)", hash, res.int("pixelWidth"), res.int("pixelHeight"))
                    if (layer.id in old) db.exec("UPDATE page_images SET hash=?,payload=? WHERE id=? AND page=?",
                        hash, bytes, layer.id, after.id)
                    else db.exec("INSERT INTO page_images VALUES(?,?,?,?)", layer.id, after.id, hash, bytes)
                } else if (layer.id in old) {
                    db.exec("UPDATE $table SET payload=? WHERE id=? AND page=?", bytes, layer.id, after.id)
                } else db.exec("INSERT INTO $table VALUES(?,?,?)", layer.id, after.id, bytes)
            }
        }
        order?.forEachIndexed { i, ref ->
            db.exec("INSERT INTO page_layers VALUES(?,?,?,?)", after.id, ref.text("kind"), ref.id, i)
        }
        if (before?.locked != after.locked) {
            db.exec("DELETE FROM object_locks WHERE page=?", after.id)
            for (layer in after.layers) if (layer.id in after.locked) {
                db.exec("INSERT INTO object_locks VALUES(?,?,?)", after.id, layer.kind.key, layer.id)
            }
        }
    }

    fun save(old: Book, book: Book, request: PageRequest?, previous: String, focus: String) = db.transaction {
        if (request != null) record(old, book, request, previous, focus)
        else {
            require(old.pages == book.pages && old.audio == book.audio && old.cues == book.cues)
        }
        writeBook(old, book)
    }

    internal fun writeBook(old: Book?, book: Book, folder: String? = null, transferred: Set<String> = emptySet(),
                           replay: Map<String, LayerReplay> = emptyMap()) {
        check(db.inTransaction())
        val id = book.id
        require(book.pages.isNotEmpty() && book.title.isNotBlank())
        if (old != null) {
            require(id == old.id && book.revision == old.revision + 1)
            check(db.query("SELECT revision FROM docs WHERE id=?", id) { getLong(0) }.single() == old.revision) {
                "笔记已在其他窗口中修改"
            }
            db.exec("UPDATE docs SET metadata=?,hash=?,revision=? WHERE id=?", book.document().binary(),
                book.meta.opt("sourceHash"), book.revision, id)
            if (book.title != old.title) db.exec("UPDATE library SET title=? WHERE doc=?", book.title, id)
        } else {
            db.exec("INSERT INTO docs VALUES(?,?,?,?)", id, book.document().binary(), book.meta.opt("sourceHash"), book.revision)
            db.exec("INSERT INTO library(doc,folder,title) VALUES(?,?,?)", id, folder, book.title)
        }
        if (old?.tags != book.tags) {
            db.exec("DELETE FROM library_tags WHERE doc=?", id)
            for (tag in book.tags) db.exec("INSERT INTO library_tags VALUES(?,?,?)", id, tagKey(tag), tag)
        }
        val previous = old?.pages.orEmpty().associateBy { it.id }
        val active = book.pages.mapTo(hashSetOf()) { it.id }
        for (removed in previous.keys - active - transferred) {
            db.exec("DELETE FROM strokes WHERE page=?", removed)
            db.exec("DELETE FROM pages WHERE id=? AND doc=?", removed, id)
        }
        for (page in book.pages) {
            val before = previous[page.id]
            if (page === before) continue
            if (page.id !in transferred) {
                if (before == null) db.exec("INSERT INTO pages VALUES(?,?)", page.id, id)
                writePage(before, page, replay[page.id])
            }
            book.pdf(page)?.let { db.exec("INSERT OR IGNORE INTO document_assets VALUES(?,?)", id, it) }
        }
        if (old?.audio != book.audio) {
            db.exec("DELETE FROM doc_audio WHERE doc=?", id)
            for (clip in book.audio) {
                val hash = clip.dict("resource").text("hash")
                db.exec("INSERT OR IGNORE INTO audio_resources VALUES(?)", hash)
                db.exec("INSERT INTO doc_audio VALUES(?,?,?,?)", clip.id, id, hash, clip.binary())
                db.exec("DELETE FROM recording_drafts WHERE doc=? AND id=?", id, clip.id)
            }
        }
        if (old?.cues != book.cues || old?.audio != book.audio) {
            db.exec("DELETE FROM audio_cues WHERE clip IN (SELECT id FROM doc_audio WHERE doc=?)", id)
            for (cue in book.cues) {
                val time = cue.dict("time")
                db.exec("INSERT INTO audio_cues VALUES(?,?,?,?)", cue.id, time.text("clip"), time.long("offsetMS"), cue.binary())
            }
        }
    }

    fun snapshot(source: Book, name: String) = db.transaction {
        val book = source.presented()
        val key = uuid()
        val hashes = book.pages.map { page ->
            val bytes = page.record().binary()
            val hash = bytes.digest().hex()
            db.exec("INSERT OR IGNORE INTO version_payloads VALUES(?,?)", hash, bytes)
            hash
        }
        val header = fields("document" to book.document(), "revision" to book.revision, "pages" to hashes,
            "tags" to book.tags, "audio" to book.audio, "cues" to book.cues).binary()
        db.exec("INSERT INTO notebook_versions VALUES(?,?,?,?,?,?,?,?)", key, book.id, name, System.currentTimeMillis(),
            book.revision, hashes.size, header.digest().hex(), header)
        hashes.forEachIndexed { i, hash -> db.exec("INSERT INTO version_pages VALUES(?,?,?)", key, i, hash) }
        for ((kind, hash) in book.resources()) db.exec("INSERT INTO version_assets VALUES(?,?,?)", key, kind, hash)
    }
    fun versions(id: String) = db.query(
        "SELECT id,label,created,pageCount FROM notebook_versions WHERE doc=? ORDER BY created DESC", id
    ) { Version(getText(0), getText(1), getLong(2), getInt(3)) }

    fun version(id: String): Book {
        val header = db.query("SELECT digest,metadata,doc,revision,pageCount FROM notebook_versions WHERE id=?", id) {
            val bytes = getBlob(1)
            check(bytes.digest().hex() == getText(0))
            bytes.fields().also {
                require(it.dict("document").id == getText(2) && it.long("revision") == getLong(3))
                require(it.dict("document").array("pages").size.toLong() == getLong(4) && getLong(4) > 0)
            }
        }.single()
        val hashes = header.strings("pages")
        var index = 0
        val pages = db.query("""SELECT p.position,p.hash,v.content FROM version_pages p JOIN version_payloads v
            ON p.hash=v.hash WHERE p.version=? ORDER BY p.position""", id) {
            val data = getBlob(2)
            require(getLong(0) == index.toLong() && hashes.getOrNull(index) == getText(1) && data.digest().hex() == getText(1))
            index++
            data.fields()
        }
        require(index == hashes.size) { "历史版本缺少页面" }
        val result = Exchange.snapshot(header, pages)
        val declared = db.query("SELECT kind,hash FROM version_assets WHERE version=?", id) { getText(0) to getText(1) }
        require(result.resources() == declared.toSet()) { "历史版本附件清单不一致" }
        return result
    }
}
