package click.erikaalk.notegoose

import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import com.dd.plist.NSArray
import com.dd.plist.NSDictionary
import kotlin.math.*

internal val Float.degrees get() = this * (180f / PI.toFloat())
internal val Int.radians get() = this * (PI.toFloat() / 180f)
internal val BoxPt.rect get() = RectF(x, y, right, bottom)
internal fun boxOf(a: Pt, b: Pt) = BoxPt(min(a.x, b.x), min(a.y, b.y), abs(a.x - b.x), abs(a.y - b.y))
internal fun BoxPt.union(other: BoxPt) = boxOf(Pt(min(x, other.x), min(y, other.y)),
    Pt(max(right, other.right), max(bottom, other.bottom)))
internal fun BoxPt.pad(n: Float) = BoxPt(x - n, y - n, width + 2 * n, height + 2 * n)
internal fun BoxPt.overlaps(o: BoxPt) = right >= o.x && x <= o.right && bottom >= o.y && y <= o.bottom
internal fun BoxPt.clamp(p: Pt) = Pt(p.x.coerceIn(x, right), p.y.coerceIn(y, bottom))

// 页面文件按 1e-8 磅校验边缘。绘制使用 Float，文件坐标始终按 Double 变换。
internal data class PointD(val x: Double, val y: Double) {
    operator fun plus(p: PointD) = PointD(x + p.x, y + p.y)
    operator fun minus(p: PointD) = PointD(x - p.x, y - p.y)
    operator fun times(k: Double) = PointD(x * k, y * k)
    fun record() = fields("x" to x, "y" to y)
    fun quarter(degrees: Int) = when (Math.floorMod(degrees, 360)) {
        0 -> this
        90 -> PointD(-y, x)
        180 -> PointD(-x, -y)
        270 -> PointD(y, -x)
        else -> error("页面旋转角度必须为直角的整数倍")
    }
}
private val Pt.precise get() = PointD(x.toDouble(), y.toDouble())
private val Fields.origin get() = PointD(number("x"), number("y"))
private val Fields.size get() = PointD(number("width"), number("height"))
private val Fields.zeroInSource: PointD get() {
    val box = dict("crop")
    val size = box.size
    return box.origin + when (int("rotation")) {
        0 -> PointD(0.0, size.y)
        90 -> PointD(0.0, 0.0)
        180 -> PointD(size.x, 0.0)
        270 -> size
        else -> error("页面旋转角度无效")
    }
}
private fun Fields.canonical(p: PointD): PointD {
    val delta = p - zeroInSource
    return PointD(delta.x, -delta.y).quarter(int("rotation"))
}

internal data class BoundsD(val center: PointD, val size: PointD) {
    fun projected(angle: Double, ellipse: Boolean = false, stroke: Double = 0.0): BoundsD {
        val c = abs(cos(angle)).let { if (it < 1e-14) 0.0 else it }
        val s = abs(sin(angle)).let { if (it < 1e-14) 0.0 else it }
        fun extent(a: Double, b: Double) = (if (ellipse) hypot(a, b) else a + b) + stroke
        return BoundsD(center, PointD(extent(size.x * c, size.y * s), extent(size.x * s, size.y * c)))
    }
    fun contains(box: BoundsD) =
        abs(center.x - box.center.x) + box.size.x / 2 <= size.x / 2 + 1e-8 &&
        abs(center.y - box.center.y) + box.size.y / 2 <= size.y / 2 + 1e-8

    fun placement(box: BoundsD): PointD? {
        val dx = (size.x - box.size.x) / 2
        val dy = (size.y - box.size.y) / 2
        if (dx < -5e-9 || dy < -5e-9) return null
        val x = max(0.0, dx)
        val y = max(0.0, dy)
        return PointD(box.center.x.coerceIn(center.x - x, center.x + x),
            box.center.y.coerceIn(center.y - y, center.y + y))
    }
}
private fun boundsOf(a: PointD, b: PointD) =
    BoundsD((a + b) * 0.5, PointD(abs(b.x - a.x), abs(b.y - a.y)))
internal val Sheet.visibleBounds get() = map.dict("crop").let {
    boundsOf(map.canonical(it.origin), map.canonical(it.origin + it.size))
}
internal val Sheet.retainedBounds get() = (meta.optional("retainedCrop") ?: map.dict("crop")).let {
    boundsOf(map.canonical(it.origin), map.canonical(it.origin + it.size))
}
internal val Layer.visualBounds: BoundsD get() {
    val angle = if ("rotation" in data) data.number("rotation") else 0.0
    return if (kind == Kind.Shape) {
        boundsOf(data.dict("start").origin, data.dict("end").origin)
            .projected(angle, data.text("kind") == "ellipse", data.number("lineWidth"))
    } else {
        val frame = data.dict("frame")
        BoundsD(frame.origin + frame.size * 0.5, frame.size).projected(angle)
    }
}
internal fun frameAt(center: Pt, width: Double, height: Double, angle: Double, bounds: BoundsD) =
    frameAt(center.precise, width, height, angle, bounds)

private fun frameAt(center: PointD, width: Double, height: Double, angle: Double, bounds: BoundsD?): Fields? {
    require(width > 0 && height > 0)
    val box = BoundsD(center, PointD(width, height))
    val position = if (bounds == null) center else bounds.placement(box.projected(angle)) ?: return null
    return (position - box.size * 0.5).record().update("width" to width, "height" to height)
}

private fun turn(radians: Double): Double {
    val quarter = PI / 2
    val exact = round(radians / quarter) * quarter
    return (if (abs(exact - radians) < 1e-6) exact else radians) % (2 * PI)
}

internal data class Transform(val offset: Pt = Pt.Zero, val angle: Float = 0f, val scale: Float = 1f) {
    operator fun invoke(point: Pt) = point.rotate(angle) * scale + offset
    val matrix get() = Matrix().apply {
        setScale(scale, scale)
        postRotate(angle.degrees)
        postTranslate(offset.x, offset.y)
    }
    companion object {
        fun around(pivot: Pt, scale: Float = 1f, angle: Float = 0f) =
            Transform(pivot - pivot.rotate(angle) * scale, angle, scale)
    }
}

internal data class Mapping(val crop: BoxPt, val rotation: Int) {
    val width = if (rotation % 180 == 0) crop.width else crop.height
    val height = if (rotation % 180 == 0) crop.height else crop.width
    fun record() = fields("crop" to crop.record(), "rotation" to rotation)
    fun canonical(src: Pt): Pt {
        val u = src.x - crop.x
        val v = src.y - crop.y
        return when (rotation) {
            90 -> Pt(v, u)
            180 -> Pt(crop.width - u, v)
            270 -> Pt(crop.height - v, crop.width - u)
            else -> Pt(u, crop.height - v)
        }
    }
    fun source(p: Pt): Pt = Pt(crop.x, crop.y) + when (rotation) {
        90 -> Pt(p.y, p.x)
        180 -> Pt(crop.width - p.x, p.y)
        270 -> Pt(crop.width - p.y, crop.height - p.x)
        else -> Pt(p.x, crop.height - p.y)
    }
    fun into(other: Mapping) = Transform(other.canonical(source(Pt.Zero)), (other.rotation - rotation).radians)
}

internal val Fields.mapping get() = Mapping(dict("crop").box, int("rotation"))
internal val Sheet.original get() = meta.optional("originalMapping")?.mapping ?: map.mapping
internal val Sheet.retained get() = meta.optional("retainedCrop")?.box ?: original.crop
internal fun Mapping.canonical(box: BoxPt) =
    boxOf(canonical(Pt(box.x, box.y)), canonical(Pt(box.right, box.bottom)))

private fun Fields.enclosing(crop: Fields): Fields {
    val left = min(number("x"), crop.number("x"))
    val bottom = min(number("y"), crop.number("y"))
    val right = max(number("x") + number("width"), crop.number("x") + crop.number("width"))
    val top = max(number("y") + number("height"), crop.number("y") + crop.number("height"))
    return fields("x" to left, "y" to bottom, "width" to right - left, "height" to top - bottom)
}

internal fun Sheet.remap(target: Mapping): Sheet {
    if (map.mapping == target) return this
    val physical = meta.optional("originalMapping") ?: map
    val crop = when (target.crop) {
        original.crop -> physical.dict("crop")
        this.crop -> map.dict("crop")
        else -> target.crop.record()
    }
    val extent = meta.optional("retainedCrop") ?: physical.dict("crop")
    val retained = if (target.crop != original.crop || "retainedCrop" in meta) extent.enclosing(crop) else null
    val next = map.update("rotation" to target.rotation, "crop" to crop)
    val delta = target.rotation - rotation
    val offset = next.canonical(map.zeroInSource)
    return copy(meta = meta.update(
        "mapping" to next,
        "originalMapping" to physical.takeUnless { original == target },
        "retainedCrop" to retained
    ), layers = layers.map { layer ->
        layer.convert(delta * (PI / 180.0), 1.0, null) { it.quarter(delta) + offset }
    })
}

internal val Layer.transform get() = Transform(data.optional("translation")?.point ?: Pt.Zero,
    data.float("rotation"), data.float("uniformScale", 1f))

internal fun Layer.transform(t: Transform, bounds: BoundsD? = null): Layer {
    val radians = turn(t.angle.toDouble())
    val c = cos(radians)
    val s = sin(radians)
    return convert(radians, t.scale.toDouble(), bounds) { p ->
        PointD(c * p.x - s * p.y, s * p.x + c * p.y) * t.scale.toDouble() + t.offset.precise
    }
}

private fun Layer.convert(radians: Double, scale: Double, bounds: BoundsD?, map: (PointD) -> PointD): Layer {
    val angle = ((if ("rotation" in data) data.number("rotation") else 0.0) + radians) % (2 * PI)
    val rotation = angle.takeIf { abs(it) > 1e-14 }
    return when (kind) {
        Kind.Ink -> {
            val oldScale = if ("uniformScale" in data) data.number("uniformScale") else 1.0
            update("rotation" to rotation, "uniformScale" to (oldScale * scale).takeIf { it != 1.0 },
                "translation" to map(data.optional("translation")?.origin ?: PointD(0.0, 0.0)).record())
        }
        Kind.Shape -> {
            val a = data.dict("start").origin
            val b = data.dict("end").origin
            val mid = (a + b) * 0.5
            val line = data.text("kind") == "line"
            fun project(p: PointD) = if (line) map(p) else map(mid) + (p - mid) * scale
            val start = project(a)
            val end = project(b)
            val width = data.number("lineWidth") * scale
            val box = boundsOf(start, end).projected(if (line) 0.0 else angle, data.text("kind") == "ellipse", width)
            val delta = if (bounds == null) PointD(0.0, 0.0) else requireNotNull(bounds.placement(box)) - box.center
            update("start" to (start + delta).record(), "end" to (end + delta).record(),
                "rotation" to rotation.takeUnless { line }, "lineWidth" to width)
        }
        Kind.Text, Kind.Image -> {
            val box = data.dict("frame")
            val size = box.size * scale
            val center = map(box.origin + box.size * 0.5)
            val frame = requireNotNull(frameAt(center, size.x, size.y, angle, bounds)) { "对象超出页面范围" }
            var result = update("frame" to frame, "rotation" to rotation)
            if (kind == Kind.Text && scale != 1.0 && "originalLayoutWidth" !in data) {
                result = result.update("originalLayoutWidth" to box.number("width"), "layoutVersion" to max(2, data.int("layoutVersion")))
            }
            result
        }
    }
}

internal fun Layer.recolor(color: String): Layer {
    if (kind == Kind.Image) return this
    val changed = update(colorKey to color)
    if (kind != Kind.Text || "styleRuns" !in data) return changed
    return changed.update("styleRuns" to data.list("styleRuns").map {
        it.update("style" to it.dict("style").update("rgba" to null))
    })
}

internal fun linePaint(width: Float, color: Int) = Paint(Paint.ANTI_ALIAS_FLAG).apply {
    style = Paint.Style.STROKE
    strokeWidth = width
    strokeCap = Paint.Cap.ROUND
    strokeJoin = Paint.Join.ROUND
    this.color = color
}

internal fun shape(kind: String, a: Pt, b: Pt) = Path().apply {
    when (kind) {
        "line" -> { moveTo(a.x, a.y); lineTo(b.x, b.y) }
        "ellipse" -> addOval(boxOf(a, b).rect, Path.Direction.CW)
        "rectangle" -> addRect(boxOf(a, b).rect, Path.Direction.CW)
        else -> error("未知的形状")
    }
}

internal fun Fields.validShapeEndpoints(): Boolean {
    val a = dict("start").origin
    val b = dict("end").origin
    return if (text("kind") == "line") a != b else a.x != b.x && a.y != b.y
}

internal fun Sheet.shapeLayer(style: BrushStyle, start: Pt, end: Pt): Layer? {
    val size = visibleBounds.size
    val radius = style.width.toDouble() / 2
    if (min(size.x, size.y) < style.width) return null
    fun point(p: Pt) = PointD(p.x.toDouble().coerceIn(radius, size.x - radius),
        p.y.toDouble().coerceIn(radius, size.y - radius))
    val a = point(start)
    val b = point(end)
    return Layer(Kind.Shape, fields("id" to uuid(), "kind" to requireNotNull(style.tool.shape),
        "lineWidth" to style.width, "color" to style.color, "start" to a.record(), "end" to b.record()))
        .takeIf { it.data.validShapeEndpoints() }
}

private fun Layer.geometry(): Path {
    if (kind == Kind.Ink) return Path().apply {
        ring(data.list("outline").map { it.point })
        for (contour in data.array("additionalContours")) {
            ring((contour as NSArray).array.map { Fields(it as NSDictionary).point })
        }
        transform(this@geometry.transform.matrix)
    }
    val path = Path()
    val box = if (kind == Kind.Shape) {
        val a = data.dict("start").origin
        val b = data.dict("end").origin
        val delta = b - a
        // 在局部坐标下描边，避免平移时相邻端点被舍入成同一个位置。
        val local = shape(data.text("kind"), Pt.Zero, Pt(delta.x.toFloat(), delta.y.toFloat()))
        check(linePaint(data.float("lineWidth"), 0).getFillPath(local, path))
        path.offset(a.x.toFloat(), a.y.toFloat())
        boxOf(data.dict("start").point, data.dict("end").point)
    } else data.dict("frame").box.also { path.addRect(it.rect, Path.Direction.CW) }
    val angle = data.float("rotation")
    if (angle != 0f) path.transform(Transform.around(box.center, angle = angle).matrix)
    return path
}

internal fun Path.box(): BoxPt {
    val r = RectF()
    computeBounds(r, true)
    return BoxPt(r.left, r.top, r.width(), r.height())
}

internal fun Layer.buildPath() = geometry()
internal fun Collection<Layer>.bounds() = map { it.bounds }.reduce(BoxPt::union)
internal fun Path.intersects(other: Path) = Path().apply { check(op(this@intersects, other, Path.Op.INTERSECT)) }.isEmpty.not()

internal fun sweepPath(points: List<Pt>, diameter: Float): Path {
    val a = points.first()
    if (points.all { it == a }) return Path().apply { addCircle(a.x, a.y, diameter / 2, Path.Direction.CW) }
    val trail = Path().apply {
        moveTo(a.x, a.y)
        for (i in 1 until points.size) lineTo(points[i].x, points[i].y)
    }
    return Path().also { check(linePaint(diameter, 0).getFillPath(trail, it)) }
}

internal fun Path.contours(): List<List<Pt>> {
    val points = approximate(.08f)
    val parts = mutableListOf<List<Pt>>()
    var ring = mutableListOf<Pt>()
    fun closePart() {
        if (ring.size > 1 && ring.first() == ring.last()) ring.removeAt(ring.lastIndex)
        if (ring.size >= 3) parts.add(ring)
        ring = mutableListOf()
    }
    for (i in points.indices step 3) {
        val point = Pt(points[i+1], points[i+2])
        if (i > 0 && points[i] == points[i-3] && ring.lastOrNull() != point) closePart()
        if (ring.lastOrNull() != point) ring.add(point)
    }
    closePart()
    return parts
}

internal fun Sheet.erasable(layer: Layer, partial: Boolean) =
    (layer.kind == Kind.Ink || !partial && layer.kind == Kind.Shape) && layer.id !in locked

// 每个绘制缓存对应一个 Long，每位标记一层。空页保留一组用于绘制纸面。
internal const val LAYERS_PER_GROUP = Long.SIZE_BITS
internal val Sheet.layerGroups get() = 1 + (layers.size - 1).coerceAtLeast(0) / LAYERS_PER_GROUP

internal class EraserTrail(private val sheet: Sheet, private val style: BrushStyle) {
    val preview = Path()
    private val hidden = LongArray(sheet.layerGroups)
    private var consumed = 0
    fun mask(group: Int) = hidden[group]
    private fun bit(index: Int) = 1L shl (index % LAYERS_PER_GROUP)
    fun erased(index: Int) = mask(index / LAYERS_PER_GROUP) and bit(index) != 0L

    fun update(samples: List<Sample>) {
        if (samples.size == consumed) return
        val start = max(0, consumed - 1)
        val points = samples.subList(start, samples.size).map { it.point }
        if (consumed == 0) preview.moveTo(points.first().x, points.first().y)
        consumed = samples.size
        for (i in 1 until points.size) preview.lineTo(points[i].x, points[i].y)
        if (style.tool == Tool.Partial) return
        val sweep = sweepPath(points, style.width)
        val area = sweep.box()
        for (i in sheet.layers.indices) {
            val layer = sheet.layers[i]
            if (!erased(i) && area.overlaps(layer.bounds) && sheet.erasable(layer, false) &&
                sweep.intersects(layer.path)) {
                val group = i / LAYERS_PER_GROUP
                hidden[group] = hidden[group] or bit(i)
            }
        }
    }

    fun finish(samples: List<Sample>): Sheet {
        if (style.tool == Tool.Partial) return sheet.erase(sweepPath(samples.map { it.point }, style.width), true)
        if (hidden.all { it == 0L }) return sheet
        return sheet.copy(layers = sheet.layers.filterIndexed { i, _ -> !erased(i) })
    }
}

internal fun Sheet.erase(path: Path, partial: Boolean): Sheet {
    val area = path.box()
    var changed = false
    val next = layers.mapNotNull { layer ->
        if (!erasable(layer, partial) || !area.overlaps(layer.bounds) ||
            !path.intersects(layer.path)) return@mapNotNull layer
        changed = true
        if (!partial) return@mapNotNull null
        val local = Path(path)
        val inverse = Matrix()
        check(layer.transform.matrix.invert(inverse))
        local.transform(inverse)
        val remaining = Path(layer.path)
        remaining.transform(inverse)
        check(remaining.op(local, Path.Op.DIFFERENCE))
        if (remaining.isEmpty) return@mapNotNull null
        val parts = remaining.contours()
        if (parts.isEmpty()) return@mapNotNull null
        layer.update("outline" to parts.first().map(Pt::record),
            "additionalContours" to parts.drop(1).map { it.map(Pt::record) }.ifEmpty { null },
            "fragmentOf" to (layer.data.opt("fragmentOf") ?: layer.id),
            "highlightedText" to null, "highlightGlyphs" to null)
    }
    return if (changed) copy(layers = next) else this
}
