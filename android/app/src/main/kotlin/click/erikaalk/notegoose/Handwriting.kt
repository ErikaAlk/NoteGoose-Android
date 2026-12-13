package click.erikaalk.notegoose

import kotlin.math.*

internal class PressEraser(private val down: Pt, private val radius: Float, sensitivity: Float) {
    private val threshold = .94f - .005f * sensitivity
    private var moved = false
    private var light = false
    fun accepts(screen: Pt, elapsed: Double, pressure: Float?): Boolean {
        if (moved) return false
        moved = screen.distance(down) > radius
        if (moved || pressure == null) return false
        // 提前重按会消耗这次加压，必须明显松力后才能再次触发。
        if (pressure <= threshold - .1f) light = true
        if (pressure < threshold) return false
        val accept = light && elapsed >= .25
        light = false
        return accept
    }
}

internal data class Outline(val tool: Tool, val start: Pt, val end: Pt, val arrow: Boolean = false) {
    fun adjust(delta: Pt): Outline {
        val point = end + delta
        if (tool != Tool.Line) return copy(end = point)
        val extent = point.distance(start)
        val x = if (abs(point.x - start.x) < extent * .045f) start.x else point.x
        val y = if (abs(point.y - start.y) < extent * .045f) start.y else point.y
        return copy(end = Pt(x, y))
    }

    fun layer(page: Sheet, color: String, width: Float): Layer? {
        val style = BrushStyle(tool, width, color)
        if (!arrow) return page.shapeLayer(style, start, end)
        val delta = start - end
        val length = start.distance(end)
        if (length < width * 2) return null
        val wing = delta * min(.28f, max(width * 4, 12f) / length)
        val stored = width.coerceIn(.11f, 40f)
        val scale = width / stored
        val points = listOf(start, end, end + wing.rotate(30.radians), end, end + wing.rotate((-30).radians))
            .map { page.bounds.clamp(it) * (1 / scale) }
        val rings = sweepPath(points, stored).contours()
        if (rings.isEmpty()) return null
        val samples = points.mapIndexed { i, p -> Sample(p, i * .02, null, null, null) }
        val arrow = Geometry(points, rings.first(), rings.drop(1)).stroke(samples, style.copy(tool = Tool.Pen, width = stored))
        return if (scale == 1f) arrow else arrow.transform(Transform(scale = scale))
    }
}

// 按路径长度取样，让慢写的转角与快速经过的直边具有相同的权重。
internal fun recognize(points: List<Pt>, minimum: Float): Outline? {
    if (points.size < 2) return null
    val start = points.first()
    val end = points.last()
    val distances = FloatArray(points.size)
    for (i in 1..points.lastIndex) distances[i] = distances[i - 1] + points[i].distance(points[i - 1])
    val length = distances.last()
    if (length < minimum) return null
    fun line(to: Int): Boolean {
        val chord = start.distance(points[to])
        if (chord < minimum || chord < distances[to] * .91f) return false
        val axis = (points[to] - start) * (1 / chord)
        return (1..to).all {
            val v = points[it] - start
            abs(v.x * axis.y - v.y * axis.x) <= max(1.5f, chord * .055f)
        }
    }
    if (line(points.lastIndex)) return Outline(Tool.Line, start, end).adjust(Pt.Zero)
    val far = points.indices.maxBy { points[it].distance(start) }
    if (far < points.lastIndex && line(far)) {
        val tip = points[far]
        val axis = (tip - start) * (1 / tip.distance(start))
        var left = false
        var right = false
        for (i in far..points.lastIndex) {
            val v = tip - points[i]
            val depth = v.x * axis.x + v.y * axis.y
            val side = v.x * axis.y - v.y * axis.x
            if (depth < -1 || depth > tip.distance(start) * .45f || abs(side) > depth * 1.5f + 2) return null
            if (depth > 3 && abs(side) > max(2f, depth * .22f)) {
                if (side < 0) left = true else right = true
            }
        }
        if (left && right) return Outline(Tool.Line, start, tip, true).adjust(Pt.Zero)
    }
    val a = Pt(points.minOf { it.x }, points.minOf { it.y })
    val b = Pt(points.maxOf { it.x }, points.maxOf { it.y })
    val box = boxOf(a, b)
    val short = min(box.width, box.height)
    if (short < minimum * .55f || max(box.width, box.height) < minimum ||
        start.distance(end) > short * .32f || length !in (box.width + box.height) * 1.32f..(box.width + box.height) * 2.35f) return null
    var rectangle = 0f
    var ellipse = 0f
    var index = 1
    var coverage = 0
    for (i in 0 until 96) {
        val distance = length * i / 96
        while (index < distances.lastIndex && distances[index] <= distance) index++
        val fraction = (distance - distances[index - 1]) / (distances[index] - distances[index - 1])
        val p = points[index - 1] * (1 - fraction) + points[index] * fraction - box.center
        val x = p.x * 2 / box.width
        val y = p.y * 2 / box.height
        val r = hypot(x, y)
        if (r < .61f) return null
        coverage = coverage or (1 shl ((atan2(y, x) / PI * 4 + 4).toInt() % 8))
        rectangle += 1 - max(abs(x), abs(y))
        ellipse += abs(r - 1)
    }
    if (coverage != 255 || min(rectangle, ellipse) > 96 * .11f) return null
    return Outline(if (rectangle < ellipse) Tool.Rectangle else Tool.Ellipse, a, b)
}

internal fun Editor.recognizeSelected(): Boolean {
    val layer = selected.singleOrNull() ?: return false
    if (layer.kind != Kind.Ink || "fragmentOf" in layer.data || layer.id in page.locked) return false
    val brush = layer.data.dict("brush")
    if (brush.opt("kind") == Tool.Marker.brushKind) return false
    val width = brush.float("width") * layer.transform.scale
    val outline = recognize(layer.data.list("center").map { layer.transform(it.point) }, max(8f, width * 1.5f)) ?: return false
    val shape = outline.layer(page, layer.data.opt("inkColor") ?: "graphite.v1", width) ?: return false
    convert(layer, shape.update("link" to layer.data.optional("link")))
    return true
}
