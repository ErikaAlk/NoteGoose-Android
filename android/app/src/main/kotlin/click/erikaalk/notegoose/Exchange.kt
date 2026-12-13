package click.erikaalk.notegoose

import android.net.Uri
import com.dd.plist.NSArray
import com.dd.plist.NSDictionary
import java.io.*
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.security.DigestInputStream
import java.security.MessageDigest

private const val HEADER_LIMIT = 16 * 1024 * 1024
private const val PAGE_LIMIT = 128 * 1024 * 1024
private val hashPattern = Regex("[a-f0-9]{64}")
internal val idPattern = Regex("[A-F0-9]{8}-(?:[A-F0-9]{4}-){3}[A-F0-9]{12}")
internal fun isLibraryName(name: String) = name == "main" || idPattern.matches(name)
private val rgbPattern = Regex("#[a-fA-F0-9]{6}")
private val mediaKinds = listOf("pdf", "image", "audio")
private val dbKinds = setOf("notes", "reading")

internal fun File.media(kind: String, hash: String): File {
    require(hashPattern.matches(hash))
    return when (kind) {
        "pdf" -> resolve("assets/$hash.pdf")
        "image" -> resolve("images/$hash")
        "audio" -> resolve("audio/$hash")
        else -> error("未知资源类型")
    }
}

internal fun File.sha(): String {
    val digest = MessageDigest.getInstance("SHA-256")
    DigestInputStream(inputStream().buffered(), digest).use { it.transferTo(OutputStream.nullOutputStream()) }
    return digest.digest().hex()
}

internal fun File.publish(target: File) {
    target.parentFile!!.mkdirs()
    if (target.exists()) {
        check(target.length() == length() && target.sha() == sha()) { "资源内容不一致" }
    } else Files.move(toPath(), target.toPath(), StandardCopyOption.ATOMIC_MOVE)
}

internal inline fun <T> File.stage(block: (File) -> T): T {
    mkdirs()
    val dir = Files.createTempDirectory(toPath(), "ng-").toFile()
    try {
        return block(dir)
    } finally {
        if (dir.exists()) dir.deleteRecursively()
    }
}

private fun Fields.validateInk() {
    val brush = dict("brush")
    val kind = Tool.entries.single { it.isPen && it.brushKind == brush.opt("kind") }
    val version = brush.int("version")
    require("markerAutoStraight" !in brush || kind == Tool.Marker)
    require(version == 1 || kind == Tool.Pen && version == 2 || kind == Tool.Fountain && version in 2..7 ||
        kind == Tool.Marker && version == 2 && brush.flag("markerAutoStraight"))
    require(brush.number("width") in .1..40.0 && brush.number("aspect") in .1..1.0 &&
        brush.number("pressureCurve") in .1..4.0 && brush.number("angle").isFinite())
    for (name in listOf("smoothing", "velocity", "corner", "taper")) require(brush.number(name) in 0.0..1.0)
    require(float("uniformScale", 1f) > 0f)
    optional("translation")?.point
    require("raw" in this && "center" in this && array("outline").size >= 3)
    var time = 0.0
    for (sample in list("raw")) {
        sample.dict("point").point
        val t = sample.number("seconds")
        require(t >= time)
        time = t
        if ("pressure" in sample) require(sample.number("pressure") in 0.0..1.0)
        sample.float("azimuth")
        sample.float("altitude")
    }
    for (field in listOf("outline", "center")) list(field).forEach { it.point }
    for (ring in array("additionalContours")) {
        require((ring as NSArray).count() >= 3)
        ring.array.forEach { Fields(it as NSDictionary).point }
    }
}

private fun Fields.validateText() {
    val body = text("text")
    val version = int("layoutVersion")
    val frame = dict("frame").box
    require(body.isNotBlank() && frame.width > 0f && frame.height > 0f)
    require(float("originalLayoutWidth", frame.width) > 8f)
    val legacy = when {
        "styleRuns" in this -> 3
        "originalLayoutWidth" in this -> 2
        else -> 1
    }
    require(version == 4 || version == legacy)
    if ("styleRuns" !in this) return
    var at = 0
    for (run in list("styleRuns")) {
        val length = run.int("length")
        require(length in 1..(body.length - at))
        at += length
        require(at == body.length || !body[at].isLowSurrogate())
        val style = run.dict("style")
        val font = style.text("fontName")
        require(font.toByteArray().size in 1..255 && font.none { it.isISOControl() })
        require(style.number("pointSize") in 1.0..512.0)
        if ("rgba" in style) require(style.long("rgba") in 0L..0xffffffffL)
    }
    require(at == body.length)
}

private fun Book.minimumVersion(): Int {
    var version = when {
        "contents" in meta || "coverPageID" in meta -> 10
        tags.isNotEmpty() -> 7
        audio.isNotEmpty() -> 6
        else -> 1
    }
    for (page in pages) {
        version = maxOf(version, when {
            "retainedCrop" in page.meta -> 9
            page.meta.list("bookmarks").isNotEmpty() -> 8
            "originalMapping" in page.meta -> 4
            page.locked.isNotEmpty() -> 3
            else -> 1
        })
        for (layer in page.layers) {
            val data = layer.data
            if (data.opt(layer.colorKey)?.startsWith("#") == true) return 13
            version = maxOf(version, when {
                layer.kind == Kind.Text && data.int("layoutVersion") == 4 -> 12
                "styleRuns" in data -> 11
                "link" in data -> 5
                "rotation" in data -> 2
                else -> 1
            })
        }
    }
    return version
}

private fun Fields.validateLink() {
    require(plist.count() == 1)
    if ("page" in this) require(idPattern.matches(dict("page").text("_0")))
    else {
        val url = Uri.parse(dict("web").dict("_0").text("relative"))
        require(url.scheme?.lowercase() in setOf("http", "https") && !url.host.isNullOrBlank())
    }
}

private fun Mapping.validate() {
    require(rotation in listOf(0, 90, 180, 270) && width in 0.01f..14400f && height in 0.01f..14400f)
    require(crop.right.isFinite() && crop.bottom.isFinite())
}

private fun BoxPt.includes(box: BoxPt) = box.x >= x && box.y >= y && box.right <= right && box.bottom <= bottom

internal fun Book.validate(retainHistory: Boolean = false) {
    require(idPattern.matches(id) && title.isNotBlank() && '\u0000' !in title && pages.isNotEmpty() && revision in 0 until Long.MAX_VALUE)
    require(tags.all { it.isNotBlank() && '\u0000' !in it } && tags.distinctBy(::tagKey).size == tags.size)
    val ids = mutableSetOf<String>()
    val bookmarkIds = mutableSetOf<String>()
    val pageIds = pages.map { it.id }.toSet()
    fun validPage(id: String) = id in pageIds || retainHistory && idPattern.matches(id)
    require(meta.opt("coverPageID")?.let(::validPage) != false)
    var depth = -1
    val headingIds = mutableSetOf<String>()
    for (heading in meta.optional("contents")?.list("headings").orEmpty()) {
        require(idPattern.matches(heading.id) && headingIds.add(heading.id))
        require(heading.text("title").isNotBlank() && '\u0000' !in heading.text("title"))
        require(heading.int("depth") in 0..minOf(255, depth + 1))
        depth = heading.int("depth")
        require(heading.opt("pageID")?.let(::validPage) != false)
        heading.optional("point")?.point
        heading.optional("mapping")?.mapping?.validate()
    }
    for (page in pages) {
        require(idPattern.matches(page.id) && ids.add(page.id))
        page.map.mapping.validate()
        page.original.validate()
        if ("originalMapping" in page.meta) {
            require(page.original != page.map.mapping)
            require(page.original.crop == page.crop || "retainedCrop" in page.meta)
        }
        require(page.retained.includes(page.original.crop) && page.retained.includes(page.crop))
        val physical = page.original.canonical(page.retained)
        for (bookmark in page.meta.list("bookmarks")) {
            require(idPattern.matches(bookmark.id) && bookmarkIds.add(bookmark.id))
            require(bookmark.text("title").isNotBlank() && '\u0000' !in bookmark.text("title"))
            require(bookmark.number("zoom") > 0 && physical.contains(bookmark.dict("point").point))
            val align = bookmark.dict("alignment").point
            require(align.x in 0f..1f && align.y in 0f..1f)
        }
        if (page.pdfIndex != null) require(page.pdfIndex >= 0 && hashPattern.matches(pdf(page)!!))
        else {
            require("assetHash" !in page.meta)
            Ruling.read(page.paper)
        }
        val bounds = page.retainedBounds
        require(page.layers.map { it.id }.toSet().containsAll(page.locked))
        for (layer in page.layers) {
            require(idPattern.matches(layer.id) && ids.add(layer.id))
            val data = layer.data
            data.float("rotation")
            data.optional("link")?.validateLink()
            data.opt(layer.colorKey)?.let { require(it in palette || rgbPattern.matches(it)) }
            when (layer.kind) {
                Kind.Ink -> data.validateInk()
                Kind.Text -> data.validateText()
                Kind.Image -> {
                    val frame = data.dict("frame")
                    val resource = data.dict("resource")
                    val w = resource.int("pixelWidth")
                    val h = resource.int("pixelHeight")
                    require(w > 0 && h > 0 && w.toLong() * h <= 48_000_000)
                    val height = frame.number("height")
                    require(frame.box.width > 0 && height > 0)
                    require(kotlin.math.abs(height - frame.number("width") * h / w) <= 1e-8 * maxOf(1.0, height)) {
                        "图片尺寸与原件不匹配"
                    }
                }
                Kind.Shape -> {
                    require("color" in data)
                    val shape = data.text("kind")
                    val a = data.dict("start").point
                    val b = data.dict("end").point
                    require(shape in listOf("rectangle", "line", "ellipse") && a != b && data.float("lineWidth") > 0)
                    if (shape == "line") require("rotation" !in data) else require(a.x != b.x && a.y != b.y)
                }
            }
            if (layer.kind != Kind.Ink) {
                require(bounds.contains(layer.visualBounds)) { "对象超出保留的页面范围" }
            }
        }
    }
    val clips = audio.associate {
        require(idPattern.matches(it.id) && it.text("name").isNotEmpty())
        val resource = it.dict("resource")
        require(resource.text("container") in audioContainers)
        it.id to resource.long("durationMS")
    }
    require(clips.size == audio.size && clips.values.all { it > 0 })
    require(cues.distinctBy { it.id }.size == cues.size)
    for (cue in cues) {
        require(idPattern.matches(cue.id) && cue.opt("stroke")?.let(idPattern::matches) != false)
        val time = cue.dict("time")
        require(validPage(cue.text("page")) && time.long("offsetMS") in 0..clips.getValue(time.text("clip")))
    }
    require(resources().all { hashPattern.matches(it.second) })
}

// 两种 NoteGoose 容器有相同的目录长度与摘要头。只接受规范定义的对象名。
internal object Exchange {
    private val notebook = "NOTEGOOSE\u0001".toByteArray()
    private val library = "NOTEGOOSELIBRARY\u0001".toByteArray()
    private data class Entry(val kind: String, val key: String, val hash: String, val size: Long, val file: File) {
        fun record(backup: Boolean) = if (backup) fields("kind" to kind, "hash" to hash, "size" to size)
            else fields("kind" to kind, "key" to key, "sha256" to hash, "size" to size)
    }

    private fun File.entry(kind: String, key: String? = null): Entry {
        val hash = sha()
        if (kind in mediaKinds) require(key == hash) { "附件校验失败" }
        return Entry(kind, key ?: hash, hash, length(), this)
    }

    private fun write(target: File, signature: ByteArray, header: ByteArray, entries: List<Entry>) {
        require(header.size in 1..HEADER_LIMIT && entries.all { it.size > 0 })
        DataOutputStream(target.outputStream().buffered()).use { out ->
            out.write(signature)
            out.writeLong(header.size.toLong())
            out.write(header.digest())
            out.write(header)
            for (entry in entries) entry.file.inputStream().use { check(it.copyTo(out) == entry.size) }
        }
    }

    fun export(source: Book, dir: File, target: File) = target.parentFile!!.stage { stage ->
        val book = source.presented()
        book.validate()
        val entries = book.pages.mapIndexed { i, page ->
            val file = stage.resolve("$i")
            file.writeBytes(page.record().binary().also { require(it.size <= PAGE_LIMIT) })
            file.entry("page", page.id)
        } + book.resources().sortedWith(compareBy({ mediaKinds.indexOf(it.first) }, { it.second }))
            .map { (kind, hash) -> dir.media(kind, hash).entry(kind, hash) }
        val header = fields(
            "version" to book.minimumVersion(), "revision" to book.revision, "document" to book.document(),
            "entries" to entries.map { it.record(false) }, "audio" to book.audio.ifEmpty { null },
            "tags" to book.tags.ifEmpty { null }, "cues" to book.cues.ifEmpty { null }
        )
        write(target, notebook, header.binary(), entries)
    }

    fun backup(store: Library, target: File) = target.parentFile!!.stage { stage ->
        store.ensureFinalized()
        val snapshots = listOf(store.db to "notes", store.reading to "reading").map { (db, kind) ->
            val file = stage.resolve("$kind.sqlite")
            db.exec("VACUUM INTO ?", file.path)
            file.entry(kind)
        }
        val entries = snapshots + store.assets().map { (kind, hash) -> store.dir.media(kind, hash).entry(kind, hash) }
        write(target, library, snapshotList(entries.map { it.record(true) }), entries)
    }

    private fun snapshotList(items: List<Fields>) = NSArray(*items.map { it.plist }.toTypedArray()).binary()

    private fun extract(file: File, stage: File, backup: Boolean): Pair<Fields?, List<Entry>> {
        val signature = if (backup) library else notebook
        DataInputStream(file.inputStream().buffered()).use { input ->
            fun bytes(count: Int) = ByteArray(count).also { input.readFully(it) }
            require(bytes(signature.size).contentEquals(signature)) { "文件类型或版本不受支持" }
            val length = input.readLong()
            var remaining = file.length() - signature.size - 40
            require(length in 1..minOf(remaining, HEADER_LIMIT.toLong()))
            remaining -= length
            val checksum = bytes(32)
            val header = bytes(length.toInt()).also { require(checksum.contentEquals(it.digest())) { "目录校验失败" } }.plist()
            val manifest = if (!backup) Fields(header as NSDictionary) else null
            if (manifest != null) require(manifest.int("version") in 1..13)
            val list = manifest?.list("entries") ?: (header as NSArray).array.map { Fields(it as NSDictionary) }
            val entries = list.mapIndexed { index, row ->
                val kind = row.text("kind")
                val hash = row.text(if (backup) "hash" else "sha256")
                val key = if (backup) hash else row.text("key")
                val size = row.long("size")
                require(hashPattern.matches(hash) && size in 1..remaining)
                remaining -= size
                val dest = when {
                    backup && kind in dbKinds -> stage.resolve("$kind.sqlite")
                    !backup && kind == "page" -> {
                        require(size <= PAGE_LIMIT && idPattern.matches(key))
                        stage.resolve("$index.plist")
                    }
                    else -> {
                        require(key == hash)
                        stage.media(kind, hash)
                    }
                }
                Entry(kind, key, hash, size, dest)
            }
            require(remaining == 0L && entries.distinctBy { it.file }.size == entries.size)
            if (backup) require(entries.map { it.kind }.containsAll(dbKinds))
            else require(entries.filter { it.kind == "page" }.map { it.key } ==
                manifest!!.dict("document").list("pages").map { it.id })
            val buffer = ByteArray(128 * 1024)
            for (entry in entries) {
                entry.file.parentFile!!.mkdirs()
                val digest = MessageDigest.getInstance("SHA-256")
                entry.file.outputStream().use { out ->
                    var left = entry.size
                    while (left > 0) {
                        val n = minOf(left, buffer.size.toLong()).toInt()
                        input.readFully(buffer, 0, n)
                        digest.update(buffer, 0, n)
                        out.write(buffer, 0, n)
                        left -= n
                    }
                }
                require(digest.digest().hex() == entry.hash) { "页面或附件校验失败" }
            }
            require(input.read() == -1)
            return manifest to entries
        }
    }

    fun importBook(file: File, dir: File): Book = dir.stage { stage ->
        val (header, entries) = extract(file, stage, false)
        install(dir, requireNotNull(header), entries)
    }

    fun importPackage(dir: File, manifest: java.io.InputStream, open: (String) -> java.io.InputStream): Book =
        dir.stage { stage ->
            val bytes = manifest.use { it.readNBytes(HEADER_LIMIT + 33) }
            require(bytes.size in 33..HEADER_LIMIT + 32)
            val payload = bytes.copyOfRange(32, bytes.size)
            require(payload.digest().contentEquals(bytes.copyOf(32))) { "笔记目录校验失败" }
            val header = payload.fields()
            require(header.int("version") in 1..13)
            val entries = header.list("entries").mapIndexed { i, row ->
                val kind = row.text("kind")
                val hash = row.text("sha256")
                val key = row.text("key")
                val size = row.long("size")
                require(hashPattern.matches(hash) && size > 0)
                if (kind == "page") require(size <= PAGE_LIMIT && idPattern.matches(key))
                else require(kind in mediaKinds && key == hash)
                val file = stage.resolve("$i")
                open(hash).use { src -> file.outputStream().use { check(src.copyTo(it) == size) } }
                require(file.sha() == hash) { "笔记对象校验失败" }
                Entry(kind, key, hash, size, file)
            }
            require(entries.distinctBy { it.kind to it.key }.size == entries.size)
            require(entries.filter { it.kind == "page" }.map { it.key } == header.dict("document").list("pages").map { it.id })
            install(dir, header, entries)
        }

    private fun install(dir: File, manifest: Fields, entries: List<Entry>): Book {
        val pages = entries.filter { it.kind == "page" }.map { it.file.readBytes().fields() }
        val book = snapshot(manifest, pages)
        val media = entries.filter { it.kind in mediaKinds }
        require(book.resources() == media.map { it.kind to it.hash }.toSet()) { "附件清单不完整" }
        val sources = media.associate { (it.kind to it.hash) to it.file }
        ResourceCheck { kind, hash -> sources.getValue(kind to hash) }.verify(book)
        for (entry in media) entry.file.publish(dir.media(entry.kind, entry.hash))
        return book
    }

    fun snapshot(header: Fields, records: List<Fields>): Book {
        val doc = header.dict("document")
        val descriptors = doc.list("pages")
        require(records.size == descriptors.size)
        val pages = records.mapIndexed { i, record ->
            require(record.dict("page").plist == descriptors[i].plist) { "页面描述不一致" }
            Sheet.read(record)
        }
        return Book(doc.update("pages" to null), pages, header.long("revision"), header.strings("tags"),
            header.list("audio"), header.list("cues")).also {
            it.validate()
            if ("version" in header) require(header.int("version") in it.minimumVersion()..13) { "文件版本与笔记内容不匹配" }
        }
    }

    @Synchronized
    fun clearInterruptedRestores(storage: File) {
        val temporary = Regex("ng-[0-9]+")
        for (parent in listOf(storage, storage.resolve(".restoring"))) {
            parent.listFiles().orEmpty().filter { temporary.matches(it.name) && it.isDirectory }.forEach {
                check(it.deleteRecursively()) { "无法清理未完成的备份恢复" }
            }
        }
    }

    @Synchronized
    fun restore(file: File, destination: File) = destination.parentFile!!.resolve(".restoring").stage { stage ->
        require(!destination.exists())
        val entries = extract(file, stage, true).second
        Library(stage, verify = true).use { restored ->
            restored.ensureFinalized()
            restored.verifyIndex()
            require(restored.assets() == entries.filter { it.kind in mediaKinds }.map { it.kind to it.hash }.toSet())
            val resources = ResourceCheck(stage::media)
            restored.copiedObjects()?.let { resources.verifyImages(it.layers) }
            for (element in restored.elements()) resources.verifyImages(restored.objects(element))
            restored.catalog().forEach { info ->
                val book = restored.read(info.id)
                book.validate(retainHistory = true)
                resources.verify(book)
                restored.versions(info.id).forEach { resources.verify(restored.version(it.id)) }
            }
        }
        Files.move(stage.toPath(), destination.toPath(), StandardCopyOption.ATOMIC_MOVE)
        Unit
    }
}
