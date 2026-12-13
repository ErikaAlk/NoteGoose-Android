package click.erikaalk.notegoose

import com.dd.plist.BinaryPropertyListParser
import com.dd.plist.BinaryPropertyListWriter
import com.dd.plist.NSArray
import com.dd.plist.NSDictionary
import com.dd.plist.NSNumber
import com.dd.plist.NSObject
import com.dd.plist.NSString
import java.security.MessageDigest
import java.util.UUID
import kotlin.math.*

internal fun uuid() = UUID.randomUUID().toString().uppercase()
internal fun ByteArray.hex() = toHexString()
internal fun ByteArray.digest() = MessageDigest.getInstance("SHA-256").digest(this)
internal fun NSObject.binary(): ByteArray = BinaryPropertyListWriter.writeToArray(this)
internal fun ByteArray.plist(): NSObject = BinaryPropertyListParser.parse(this)
internal fun ByteArray.fields() = Fields(plist() as NSDictionary)

private fun value(data: Any): NSObject = when (data) {
    is Fields -> data.plist
    is NSObject -> data
    is Boolean -> NSNumber(data)
    is Long -> NSNumber(data)
    is Int -> NSNumber(data)
    is Number -> NSNumber(data.toDouble().also { require(it.isFinite()) })
    is String -> NSString(data)
    is Collection<*> -> NSArray(*data.map { value(requireNotNull(it)) }.toTypedArray())
    else -> error("不支持的笔记字段类型")
}

// 二进制 plist 由 dd-plist 读写。共享未改动的字典与数组，编辑只产生新的记录。
internal class Fields(internal val plist: NSDictionary = NSDictionary()) {
    operator fun contains(key: String) = plist.containsKey(key)
    fun text(key: String) = (plist[key] as NSString).content
    fun opt(key: String) = plist[key]?.let { (it as NSString).content }
    fun number(key: String) = (plist[key] as NSNumber).also { require(!it.isBoolean) }.doubleValue().also { require(it.isFinite()) }
    fun float(key: String, default: Float = 0f) =
        if (key in this) number(key).toFloat().also { require(it.isFinite()) } else default
    fun long(key: String) = (plist[key] as NSNumber).also { require(it.isInteger) }.longValue()
    fun int(key: String) = Math.toIntExact(long(key))
    fun flag(key: String) = (plist[key] as? NSNumber)?.boolValue() == true
    fun dict(key: String) = Fields(plist[key] as NSDictionary)
    fun optional(key: String) = if (key in this) dict(key) else null
    fun array(key: String) = plist[key]?.let { (it as NSArray).array.asList() }.orEmpty()
    fun list(key: String) = array(key).map { Fields(it as NSDictionary) }
    fun strings(key: String) = array(key).map { (it as NSString).content }
    fun update(vararg entries: Pair<String, Any?>): Fields {
        val next = NSDictionary()
        next.putAll(plist)
        for ((key, data) in entries) {
            if (data == null) next.remove(key) else next.put(key, value(data))
        }
        return Fields(next)
    }
    val id get() = text("id")
    private fun coordinate(key: String) = number(key).toFloat().also { require(it.isFinite()) }
    val point get() = Pt(coordinate("x"), coordinate("y"))
    val box get() = BoxPt(coordinate("x"), coordinate("y"), coordinate("width"), coordinate("height"))
    fun binary() = plist.binary()
}

internal fun fields(vararg entries: Pair<String, Any?>) = Fields().update(*entries)
internal data class Pt(val x: Float, val y: Float) {
    fun record() = fields("x" to x, "y" to y)
    operator fun plus(b: Pt) = Pt(x + b.x, y + b.y)
    operator fun minus(b: Pt) = Pt(x - b.x, y - b.y)
    operator fun times(scale: Float) = Pt(x * scale, y * scale)
    fun distance(b: Pt) = hypot(x - b.x, y - b.y)
    fun rotate(angle: Float) = Pt(x * cos(angle) - y * sin(angle), x * sin(angle) + y * cos(angle))
    companion object { val Zero = Pt(0f, 0f) }
}

internal data class BoxPt(val x: Float, val y: Float, val width: Float, val height: Float) {
    val center get() = Pt(x + width / 2, y + height / 2)
    val right get() = x + width
    val bottom get() = y + height
    fun record() = fields("x" to x, "y" to y, "width" to width, "height" to height)
    fun contains(p: Pt) = p.x in x..right && p.y in y..bottom
    fun around(mid: Pt, scale: Float) = BoxPt(mid.x - width * scale / 2, mid.y - height * scale / 2, width * scale, height * scale)
}

internal enum class Kind(val key: String, val group: String, val table: String, val title: String) {
    Image("image", "images", "page_images", "图片"),
    Shape("shape", "shapes", "page_shapes", "形状"),
    Ink("ink", "strokes", "strokes", "笔迹"),
    Text("text", "textBoxes", "text_boxes", "文字")
}

internal class Layer private constructor(
    val kind: Kind, val id: String, fields: Lazy<Fields>, contour: android.graphics.Path?,
    val ink: Pair<String?, String?>
) {
    constructor(kind: Kind, data: Fields) : this(kind, data.id, lazyOf(data), null,
        data.opt(if (kind == Kind.Shape) "color" else "inkColor") to data.optional("brush")?.opt("kind"))

    companion object {
        fun stroke(id: String, style: BrushStyle, path: android.graphics.Path, encode: () -> Fields) =
            Layer(Kind.Ink, id, lazy(encode), path, style.color to style.tool.brushKind)
    }

    val data by fields
    val cueID get() = data.opt("androidInkSource") ?: id
    val path by lazy { contour ?: buildPath() }
    val bounds by lazy { path.box() }
    val ref get() = fields("kind" to kind.key, "id" to id)
    val colorKey get() = if (kind == Kind.Shape) "color" else "inkColor"
    val title get() = when (kind) {
        Kind.Text -> data.text("text").lineSequence().first().take(24)
        Kind.Ink -> Tool.entries.first { it.brushKind == data.dict("brush").opt("kind") }.title
        Kind.Shape -> when (data.text("kind")) { "line" -> "直线"; "ellipse" -> "椭圆"; else -> "矩形" }
        Kind.Image -> kind.title
    }
    fun update(vararg fields: Pair<String, Any?>) = Layer(kind, data.update(*fields))
    fun duplicate(ids: Map<String, String>): Layer {
        var fresh = data.update("id" to ids.getValue(id))
        data.opt("androidInkSource")?.let { fresh = fresh.update("androidInkSource" to ids[it]) }
        val target = data.optional("link")?.optional("page")?.text("_0")
        if (target in ids) fresh = fresh.update("link" to fields("page" to fields("_0" to ids.getValue(target!!))))
        data.opt("fragmentOf")?.let { parent -> ids[parent]?.let { fresh = fresh.update("fragmentOf" to it) } }
        return Layer(kind, fresh)
    }
}

internal enum class Paper(val key: String, val title: String, val spacing: Int) {
    Blank("blank", "空白", 0), Ruled("ruled", "横线", 24), Grid("grid", "方格", 18);
    fun template(gap: Int = spacing, weight: Int = 2) =
        if (this == Blank || gap == spacing && weight == 2) "$key.v1" else "$key.v2.$gap.$weight"
}

internal data class Sheet(
    val meta: Fields,
    val layers: List<Layer> = emptyList(),
    val locked: Set<String> = emptySet(),
    val implicitOrder: Boolean = layers.isEmpty()
) {
    val id = meta.id
    val map = meta.dict("mapping")
    val crop = map.dict("crop").box
    val rotation = map.int("rotation")
    val width = if (rotation % 180 == 0) crop.width else crop.height
    val height = if (rotation % 180 == 0) crop.height else crop.width
    val paper = meta.opt("template") ?: "blank.v1"
    val dark = meta.flag("androidDarkPaper") && "sourceIndex" !in meta
    val bounds get() = BoxPt(0f, 0f, width, height)
    val pdfIndex = if ("sourceIndex" in meta) meta.int("sourceIndex") else null

    fun adding(layer: Layer): Sheet {
        val above = if (implicitOrder) layers.indexOfFirst { it.kind > layer.kind } else -1
        val ordered = if (above < 0) layers + layer else layers.toMutableList().apply { add(above, layer) }
        return copy(layers = ordered)
    }


    fun record(): Fields = fields(
        "page" to meta,
        "layerOrder" to layers.map { it.ref },
        "lockedRefs" to layers.filter { it.id in locked }.map { it.ref }.ifEmpty { null },
        *Kind.entries.map { kind -> kind.group to layers.filter { it.kind == kind }.map { it.data } }.toTypedArray()
    )

    fun duplicate(ids: Map<String, String>): Sheet {
        val bookmarks = meta.list("bookmarks").map { it.update("id" to uuid()) }
        return Sheet(meta.update("id" to ids.getValue(id), "bookmarks" to bookmarks.ifEmpty { null }),
            layers.map { it.duplicate(ids) }, locked.mapTo(mutableSetOf()) { ids.getValue(it) })
    }

    companion object {
        fun blank(template: String, width: Float = 595f, height: Float = 842f, dark: Boolean = false) =
            blank(Ruling.read(template), width, height, dark)
        fun blank(rule: Ruling = Ruling.defaultGrid, width: Float = 595f, height: Float = 842f, dark: Boolean = true) = Sheet(fields(
            "androidDarkPaper" to true.takeIf { dark },
            "androidSmallGrid" to true.takeIf { rule.smallGrid },
            "id" to uuid(), "template" to rule.key,
            "mapping" to fields("rotation" to 0, "crop" to BoxPt(0f, 0f, width, height).record())
        ))
        fun read(record: Fields): Sheet {
            val items = Kind.entries.flatMap { kind ->
                require(kind.group in record)
                record.list(kind.group).map { Layer(kind, it) }
            }
            val remaining = items.associateByTo(linkedMapOf()) { it.id }
            require(remaining.size == items.size && "layerOrder" in record)
            val order = record.list("layerOrder")
            require(order.distinctBy { it.id }.size == order.size)
            val sorted = order.mapNotNull { ref ->
                val key = ref.text("kind")
                require(Kind.entries.any { it.key == key })
                remaining.remove(ref.id)?.also { require(it.kind.key == key) }
            } + remaining.values
            val locks = record.list("lockedRefs").mapTo(mutableSetOf()) { ref ->
                require(sorted.any { it.id == ref.id && it.kind.key == ref.text("kind") })
                ref.id
            }
            return Sheet(record.dict("page"), sorted, locks, implicitOrder = order.isEmpty())
        }
    }
}

internal data class Book(
    val meta: Fields,
    val pages: List<Sheet>,
    val revision: Long = 0,
    val tags: List<String> = emptyList(),
    val audio: List<Fields> = emptyList(),
    val cues: List<Fields> = emptyList()
) {
    val id = meta.id
    val title = meta.text("title")
    fun document() = meta.update("pages" to pages.map { it.meta })
    fun pdf(page: Sheet) = page.pdfIndex?.let { page.meta.opt("assetHash") ?: meta.text("sourceHash") }
    fun replace(page: Sheet) = copy(pages = pages.map { if (it.id == page.id) page else it })
    fun withPages(next: List<Sheet>): Book {
        require(next.isNotEmpty())
        return copy(pages = next)
    }
    // 删除的页面仍可经原版历史恢复。数据库保留关联，仅在展示和生成独立文档时筛选。
    private val pageIds by lazy { pages.mapTo(hashSetOf()) { it.id } }
    val visibleCues by lazy { cues.filter { it.text("page") in pageIds } }
    fun presented(): Book {
        val kept = pageIds
        var header = meta
        if ("coverPageID" in meta && meta.opt("coverPageID") !in kept) header = header.update("coverPageID" to null)
        meta.optional("contents")?.let { contents ->
            val available = mutableListOf<Fields>()
            for (heading in contents.list("headings").asReversed()) {
                if (heading.opt("pageID") in kept) available += heading
                else if ((available.lastOrNull()?.int("depth") ?: -1) > heading.int("depth")) {
                    available += heading.update("pageID" to null, "point" to null, "mapping" to null)
                }
            }
            header = header.update("contents" to contents.update("headings" to available.asReversed()))
        }
        return copy(meta = header, cues = visibleCues)
    }
    fun resources() = buildSet {
        meta.opt("sourceHash")?.let { add("pdf" to it) }
        for (page in pages) {
            pdf(page)?.let { add("pdf" to it) }
            for (layer in page.layers) if (layer.kind == Kind.Image) add("image" to layer.data.dict("resource").text("hash"))
        }
        for (clip in audio) add("audio" to clip.dict("resource").text("hash"))
    }
    fun duplicate(title: String = this.title) = presented().run {
        val ids = newIds(pages)
        audio.forEach { ids[it.id] = uuid() }
        val contents = meta.optional("contents")
        val headings = contents?.list("headings")?.map {
            it.update("id" to uuid(), "pageID" to ids[it.opt("pageID")])
        }
        copy(
            meta = meta.update("id" to uuid(), "title" to title, "coverPageID" to ids[meta.opt("coverPageID")],
                "contents" to contents?.update("headings" to headings)),
            pages = pages.map { it.duplicate(ids) }, revision = 0,
            audio = audio.map { it.update("id" to ids.getValue(it.id)) },
            cues = cues.map { it.duplicateCue(ids) }
        )
    }
    companion object {
        fun create(title: String, pages: List<Sheet>) = Book(fields("id" to uuid(), "title" to title), pages)
    }
}

internal fun newIds(pages: List<Sheet>) = mutableMapOf<String, String>().apply {
    pages.forEach { page ->
        put(page.id, uuid())
        page.layers.forEach { layer ->
            put(layer.id, uuid())
            layer.data.opt("fragmentOf")?.let { parent -> getOrPut(parent) { uuid() } }
            layer.data.opt("androidInkSource")?.let { parent -> getOrPut(parent) { uuid() } }
        }
    }
}

internal fun Fields.duplicateCue(ids: Map<String, String>): Fields {
    val time = dict("time")
    return update("id" to (ids[id] ?: uuid()), "page" to ids.getValue(text("page")), "stroke" to ids[opt("stroke")],
        "time" to time.update("clip" to (ids[time.text("clip")] ?: time.text("clip"))))
}
