package click.erikaalk.notegoose

import androidx.recyclerview.widget.DiffUtil

private fun face(bold: Boolean) = if (bold) "Roboto-Bold" else "Roboto-Regular"
private val defaultStyle = fields("pointSize" to 18.0, "fontName" to face(false))
private fun run(length: Int, style: Fields) = fields("length" to length, "style" to style)

internal data class TextBody(val value: String, val runs: List<Fields>) {
    constructor(old: Fields?) : this(old?.text("text").orEmpty(), old?.list("styleRuns").orEmpty())

    // 用 Unicode 码点匹配未改动的文字，再按 NSString 所需的 UTF-16 长度合并样式。
    fun edit(next: String): TextBody {
        if (next == value) return this
        if (next.isEmpty()) return TextBody("", emptyList())
        if (runs.size < 2) return TextBody(next, listOf(run(next.length, runs.firstOrNull()?.dict("style") ?: defaultStyle)))
        val before = value.codePoints().toArray()
        val after = next.codePoints().toArray()
        val changes = DiffUtil.calculateDiff(object : DiffUtil.Callback() {
            override fun getOldListSize() = before.size
            override fun getNewListSize() = after.size
            override fun areItemsTheSame(old: Int, new: Int) = before[old] == after[new]
            override fun areContentsTheSame(old: Int, new: Int) = areItemsTheSame(old, new)
        }, false)
        var segment = 0
        var remaining = runs.first().int("length")
        val styles = IntArray(before.size) { i ->
            if (remaining == 0) remaining = runs[++segment].int("length")
            remaining -= Character.charCount(before[i])
            segment
        }
        val result = mutableListOf<Fields>()
        var current = 0
        var length = 0
        for (i in after.indices) {
            val previous = changes.convertNewPositionToOld(i)
            if (previous != DiffUtil.DiffResult.NO_POSITION && current != styles[previous]) {
                if (length > 0) result += run(length, runs[current].dict("style"))
                current = styles[previous]
                length = 0
            }
            length += Character.charCount(after[i])
        }
        result += run(length, runs[current].dict("style"))
        return TextBody(next, result)
    }
}

internal data class TextFormat(val color: String, val pointSize: Float, val bold: Boolean, val underline: Boolean) {
    companion object {
        fun from(old: Fields?): TextFormat {
            val style = old?.list("styleRuns")?.firstOrNull()?.dict("style") ?: defaultStyle
            val font = style.text("fontName").lowercase()
            return TextFormat(old?.opt("inkColor") ?: "graphite.v1", style.float("pointSize"),
                "bold" in font || "heavy" in font, style.flag("underline"))
        }
    }
}

internal fun TextEdit.draft(book: String): Fields {
    val style = format.value
    return fields("book" to book, "page" to page.id, "origin" to origin.record(), "previous" to previous?.id,
        "mapping" to page.map, "baseline" to baseline, "conflict" to conflict,
        "text" to body.value.value, "styleRuns" to body.value.runs, "width" to width.floatValue,
        "color" to style.color, "size" to style.pointSize, "bold" to style.bold, "underline" to style.underline)
}

internal fun Editor.restoreText(draft: Fields) {
    require(draft.text("book") == book.id) { "文字草稿所属的笔记已变化" }
    val id = draft.opt("previous")
    val baseline = draft.optional("baseline")
    val current = id?.let { page.layers.singleOrNull { it.id == id && it.kind == Kind.Text } }
    val samePage = draft.text("page") == page.id && draft.optional("mapping")?.plist == page.map.plist
    val conflict = draft.flag("conflict") || !samePage || id != null &&
        (current == null || id in page.locked || current.data.plist != baseline?.plist)
    val at = when {
        !samePage -> Pt(16f, 16f)
        conflict && current != null -> Pt(current.bounds.x, current.bounds.bottom + 12f)
        else -> draft.dict("origin").point
    }
    text = TextEdit(page, at, current.takeUnless { conflict }, conflict, baseline).apply {
        body.value = TextBody(draft)
        format.value = TextFormat(draft.text("color"), draft.float("size"), draft.flag("bold"), draft.flag("underline"))
        val originalWidth = draft.float("width")
        width.floatValue = if (conflict) originalWidth.coerceAtMost(page.width) else originalWidth
    }
}

internal fun TextEdit.composeText(body: TextBody, format: TextFormat, page: Sheet, width: Float): Layer? {
    if (body.value.isBlank()) return null
    val old = previous?.data
    val prior = TextFormat.from(baseline)
    val frame = old?.dict("frame")
    val unchanged = frame != null && width == frame.float("width") && old.text("text") == body.value
    if (unchanged && prior == format) return previous
    if (unchanged && format.copy(color = prior.color) == prior) return previous?.recolor(format.color)
    val scale = if (old != null && "originalLayoutWidth" in old)
        old.dict("frame").number("width") / old.number("originalLayoutWidth") else 1.0
    val w = if (frame != null && width == frame.float("width")) frame.number("width") else width.toDouble()
    if (w / scale <= 8.0) return null
    val segments = body.runs.ifEmpty { listOf(run(body.value.length, defaultStyle)) }.map { part ->
        var style = part.dict("style")
        if (prior.bold != format.bold) style = style.update("fontName" to face(format.bold))
        if (prior.pointSize != format.pointSize) style = style.update("pointSize" to format.pointSize)
        if (prior.underline != format.underline) style = style.update("underline" to true.takeIf { format.underline })
        if (prior.color != format.color) style = style.update("rgba" to null)
        run(part.int("length"), style)
    }
    val text = (old ?: fields("id" to uuid())).update("text" to body.value, "layoutVersion" to 4,
        "inkColor" to format.color, "originalLayoutWidth" to (w / scale).takeIf { scale != 1.0 },
        "frame" to fields("width" to w), "styleRuns" to segments)
    val h = (text.layout().height + 8.0) * scale
    val start = if (frame == null) origin else frame.point
    val center = start + Pt((w / 2).toFloat(), (h / 2).toFloat())
    val angle = if ("rotation" in text) text.number("rotation") else 0.0
    val placed = frameAt(center, w, h, angle, page.visibleBounds) ?: return null
    return Layer(Kind.Text, text.update("frame" to placed))
}
