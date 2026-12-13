package click.erikaalk.notegoose

import com.dd.plist.NSArray
import com.dd.plist.NSDictionary

internal data class Element(val id: String, val name: String, val count: Int)
internal data class ObjectCopy(val layers: List<Layer>, val token: String = uuid()) {
    fun request(page: Sheet) = page.command(if (layers.all { it.kind == Kind.Ink }) "pasteInk" else "pasteObjects",
        "token" to token)
}

private fun List<Layer>.archive(ink: Boolean = false): ByteArray {
    require(isNotEmpty() && distinctBy { it.id }.size == size)
    val objects = map { if (ink) it.data else it.objectRecord() }
    return NSArray(*objects.map { it.plist }.toTypedArray()).binary()
}

private fun ByteArray.objects(ink: Boolean = false): List<Layer> {
    val layers = (plist() as NSArray).array.map { value ->
        val record = Fields(value as NSDictionary)
        if (ink) Layer(Kind.Ink, record) else record.pageObject()
    }
    require(layers.isNotEmpty() && layers.all { idPattern.matches(it.id) } &&
        layers.distinctBy { it.id }.size == layers.size)
    return layers
}

internal fun Library.copyObjects(page: String, layers: List<Layer>, token: String = uuid()) {
    val ink = layers.all { it.kind == Kind.Ink }
    db.exec("INSERT OR REPLACE INTO ink_clipboard(slot,page,token,payload,kind) VALUES(1,?,?,?,?)",
        page, token, layers.archive(ink), if (ink) "ink" else "objects")
}

internal fun Library.copiedObjects() = db.query("SELECT kind,payload,token FROM ink_clipboard WHERE slot=1") {
    val kind = getText(0)
    require(kind == "objects" || kind == "ink")
    ObjectCopy(getBlob(1).objects(kind == "ink"), getText(2))
}.singleOrNull()

internal fun Library.elements() = db.query("SELECT id,name,count FROM element_favorites ORDER BY rowid DESC") {
    Element(getText(0), getText(1), getInt(2)).also {
        require(idPattern.matches(it.id) && it.name.isNotBlank() && it.count > 0)
    }
}

internal fun Library.storeElement(name: String, layers: List<Layer>) {
    require(name.isNotBlank())
    db.exec("INSERT INTO element_favorites(id,name,count,payload) VALUES(?,?,?,?)",
        uuid(), name.trim(), layers.size, layers.archive())
}

internal fun Library.objects(element: Element) =
    db.query("SELECT payload FROM element_favorites WHERE id=?", element.id) {
        getBlob(0).objects().also { require(it.size == element.count) }
    }.single()

internal fun List<Layer>.preview(): Sheet {
    val box = bounds().pad(4f)
    val move = Transform(Pt(-box.x, -box.y))
    return Sheet.blank(Paper.Blank.template(), box.width, box.height).copy(layers = map { it.transform(move) })
}
