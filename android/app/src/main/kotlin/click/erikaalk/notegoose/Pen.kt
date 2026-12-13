package click.erikaalk.notegoose

import android.graphics.Color
import android.graphics.Path
import kotlin.math.*

internal enum class Tool(val title: String, val brushKind: String? = null, val nib: Int = -1) {
    Pen("硬笔", null, 0), Fountain("钢笔", "fountain.v1", 10), Ball("圆珠笔", "ballpoint.v1", 2),
    Brush("毛笔", "brushPen.v1", 7), Pencil("铅笔", "pencil.v1", 8), Marker("荧光笔", "highlighter.v1", 1),
    Erase("整笔橡皮"), Partial("局部橡皮"), Lasso("套索"), Line("直线"), Rectangle("矩形"),
    Ellipse("椭圆"), Ruler("尺规"), Text("文字"), Image("图片"), Excerpt("选择文字"), Hand("阅读");

    val isPen get() = nib >= 0
    val isEraser get() = this == Erase || this == Partial
    val shape get() = when (this) {
        Line, Ruler -> "line"
        Ellipse -> "ellipse"
        Rectangle -> "rectangle"
        else -> null
    }
    val defaults get() = when (this) {
        Pencil -> BrushStyle(this, 4f, smoothing = .35f, corner = 1f, velocity = 0f, taper = 0f, curve = .85f, angle = 0f, aspect = 1f)
        Brush -> BrushStyle(this, 8f, smoothing = .48f, corner = 1f, velocity = .06f, taper = .6f, curve = .72f, angle = 0f, aspect = .94f)
        Ball -> BrushStyle(this, 2f, velocity = .04f, taper = 0f, aspect = 1f)
        Marker -> BrushStyle(this, 12f, "yellow.v1", aspect = 1f)
        Fountain -> BrushStyle(this, 4f, smoothing = .72f, velocity = 0f, corner = 1f, curve = .85f,
            angle = -PI.toFloat()/5, aspect = .86f, taper = .12f)
        Erase, Partial -> BrushStyle(this, 3f / MM_PER_POINT)
        else -> BrushStyle(this, 3f)
    }
}

internal val palette = linkedMapOf(
    "graphite.v1" to "石墨黑", "#FFFFFF" to "白色", "blue.v1" to "靛蓝", "red.v1" to "朱红", "green.v1" to "松绿",
    "#67DB9A" to "浅绿", "#FFE575" to "浅黄", "#FF7777" to "浅红", "#6BB6FF" to "天蓝", "#C58900" to "金黄",
    "yellow.v1" to "明黄", "#9044BC" to "紫色", "#EF762D" to "橙色", "#008C91" to "青色",
    "#C54286" to "玫红", "#79818C" to "灰色"
)

internal fun inkColor(key: String?) = when (key) {
    null, "graphite.v1" -> 0xff1a1a1a.toInt()
    "blue.v1" -> 0xff2a4cbc.toInt()
    "red.v1" -> 0xffd62236.toInt()
    "green.v1" -> 0xff127c46.toInt()
    "yellow.v1" -> 0xffffd600.toInt()
    else -> Color.parseColor(key)
}

internal data class BrushStyle(
    val tool: Tool, val width: Float, val color: String = "graphite.v1",
    val smoothing: Float = .45f, val velocity: Float = .15f, val corner: Float = .9f,
    val curve: Float = .75f, val taper: Float = .4f, val aspect: Float = .8f, val angle: Float = -.35f,
    val straight: Boolean = false
) {
    fun record() = fields(
        "kind" to tool.brushKind, "width" to width, "angle" to angle, "aspect" to aspect,
        "taper" to taper, "smoothing" to smoothing, "velocity" to velocity, "corner" to corner,
        "pressureCurve" to curve, "markerAutoStraight" to true.takeIf { tool == Tool.Marker && straight },
        "version" to when (tool) { Tool.Fountain -> 7; Tool.Pen -> 2; Tool.Marker -> if (straight) 2 else 1; else -> 1 }
    )
    fun stored() = record().update("tool" to tool.name, "color" to color)
    companion object {
        fun read(v: Fields) = BrushStyle(Tool.valueOf(v.text("tool")), v.float("width"), v.text("color"),
            v.float("smoothing"), v.float("velocity"), v.float("corner"), v.float("pressureCurve"),
            v.float("taper"), v.float("aspect"), v.float("angle"), v.flag("markerAutoStraight"))
    }
}

internal data class Sample(val point: Pt, val seconds: Double, val pressure: Float?, val altitude: Float?, val azimuth: Float?) {
    fun record() = fields("point" to point.record(), "seconds" to seconds, "pressure" to pressure,
        "altitude" to altitude, "azimuth" to azimuth)
}

internal fun Path.ring(points: List<Pt>) {
    moveTo(points.first().x, points.first().y)
    for (i in 1 until points.size) lineTo(points[i].x, points[i].y)
    close()
}

internal data class Geometry(val center: List<Pt>, val outline: List<Pt>, val holes: List<List<Pt>>) {
    fun path() = Path().apply {
        ring(outline)
        for (hole in holes) ring(hole)
    }
    fun stroke(samples: List<Sample>, style: BrushStyle): Layer {
        val id = uuid()
        val input = samples.toList()
        // 画布直接显示已计算的轮廓。序列化线程再生成各点的存储记录。
        return Layer.stroke(id, style, path()) {
            fields("id" to id, "raw" to input.map { it.record() }, "brush" to style.record(), "inkColor" to style.color,
                "center" to center.map { it.record() }, "outline" to outline.map { it.record() },
                "additionalContours" to holes.map { ring -> ring.map { it.record() } }.ifEmpty { null })
        }
    }
}

internal object Pen {
    init { System.loadLibrary("notegoose") }

    private external fun model(
        raw: DoubleArray, size: Int, nib: Int, width: Double, smoothing: Double, velocity: Double,
        corner: Double, curve: Double, taper: Double, finished: Boolean
    ): DoubleArray

    fun draw(samples: List<Sample>, style: BrushStyle, finished: Boolean): Geometry {
        require(samples.isNotEmpty() && style.tool.isPen)
        val input = DoubleArray(samples.size * 5)
        for ((i, sample) in samples.withIndex()) {
            input[i * 5] = sample.point.x.toDouble()
            input[i * 5 + 1] = sample.point.y.toDouble()
            input[i * 5 + 2] = sample.seconds
            input[i * 5 + 3] = sample.pressure?.toDouble() ?: -1.0
            input[i * 5 + 4] = sample.altitude?.toDouble() ?: -1.0
        }
        val knots = model(input, samples.size, style.tool.nib, style.width.toDouble(), style.smoothing.toDouble(),
            style.velocity.toDouble(), style.corner.toDouble(), style.curve.toDouble(), style.taper.toDouble(), finished)
        val straight = style.tool == Tool.Marker && style.straight
        val center = ArrayList<Pt>(knots.size / 3)
        val radii = ArrayList<Float>(knots.size / 3)
        for (i in knots.indices step 3) {
            if (straight && i > 0 && i + 3 < knots.size) continue
            val p = Pt(knots[i].toFloat(), knots[i+1].toFloat())
            val r = knots[i+2].toFloat()
            if (center.lastOrNull() == p) radii[radii.lastIndex] = max(radii.last(), r)
            else {
                center.add(p)
                radii.add(r)
            }
        }
        val outline = sweep(center, radii, style)
        return Geometry(center, outline, if (finished && style.tool == Tool.Pencil) grain(outline) else emptyList())
    }

    // HardPenSweep 的有向切线轮廓在转弯和自交处只合成一次颜料。
    private fun sweep(center: List<Pt>, radii: List<Float>, style: BrushStyle): List<Pt> {
        val sides = 32
        val step = 2 * PI / sides
        val apothem = cos(step / 2)
        val nib = List(sides) {
            Pt(cos(step * it).toFloat(), sin(step * it).toFloat() * style.aspect).rotate(style.angle)
        }
        fun vertex(i: Int, j: Int) = center[i] + nib[Math.floorMod(j, sides)] * radii[i]
        fun arc(i: Int, a: Int, b: Int, result: MutableList<Pt>) {
            for (j in if (a <= b) a..b else a downTo b) result.add(vertex(i, j))
        }
        if (center.size == 1) return List(sides) { vertex(0, it) }
        val left = ArrayList<Pt>()
        val right = ArrayList<Pt>()
        var heading = 0.0
        var startLeft = 0
        var startRight = 0
        var lastLeft = 0
        var lastRight = 0
        for (i in 0 until center.lastIndex) {
            val delta = (center[i+1] - center[i]).rotate(-style.angle)
            val x = delta.x.toDouble()
            val y = delta.y.toDouble() / style.aspect
            val direction = atan2(y, x)
            heading = direction + 2 * PI * round((heading - direction) / (2 * PI))
            val slope = (radii[i] - radii[i+1]) * apothem / hypot(x, y)
            val spread = acos(slope.coerceIn(-1.0, 1.0))
            val l = ((heading + spread) / step).roundToInt()
            val r = ((heading - spread) / step).roundToInt()
            if (i == 0) {
                startLeft = l
                startRight = r
                left.add(vertex(i, l))
                right.add(vertex(i, r))
            } else {
                arc(i, lastLeft, l, left)
                arc(i, lastRight, r, right)
            }
            lastLeft = l
            lastRight = r
        }
        arc(center.lastIndex, lastLeft, lastRight, left)
        left.addAll(right.asReversed())
        arc(0, startRight, startLeft - sides, left)
        return left
    }

    // 使用与 GraphiteGrain 相同的页面坐标噪声和反向孔洞，缩放时颗粒保持原位。
    private fun grain(outline: List<Pt>): List<List<Pt>> {
        fun noise(col: Int, row: Int): Long {
            var v = (col * 0x9e3779b97f4a7c15UL.toLong()) xor (row * 0xbf58476d1ce4e5b9UL.toLong())
            v = (v xor (v ushr 30)) * 0xbf58476d1ce4e5b9UL.toLong()
            return v xor (v ushr 27)
        }
        fun rowY(row: Int) = (row + .35f + (noise(73, row) and 255) / 850f) * .96f
        val rows = sortedMapOf<Int, MutableList<Pair<Float, Int>>>()
        var prev = outline.last()
        for (p in outline) {
            val lo = min(p.y, prev.y)
            val hi = max(p.y, prev.y)
            for (row in floor(lo / .96f).toInt()..floor(hi / .96f).toInt()) {
                val y = rowY(row)
                if (y < lo || y >= hi) continue
                val x = prev.x + (p.x - prev.x) * (y - prev.y) / (p.y - prev.y)
                rows.getOrPut(row) { mutableListOf() }.add(x to if (p.y < prev.y) 1 else -1)
            }
            prev = p
        }
        return buildList {
            for ((row, edges) in rows) {
                var winding = 0
                var start = 0f
                val y = rowY(row)
                for ((end, sign) in edges.sortedBy { it.first }) {
                    if (abs(winding) == 1 && end - start > .48f) {
                        for (col in floor(start / .96f).toInt()..floor(end / .96f).toInt()) {
                            val bits = noise(col, row)
                            if (bits and 7L == 0L) continue
                            val x = (col + .22f + ((bits ushr 8) and 255) / 460f) * .96f
                            if (x <= start + .24f || x >= end - .24f) continue
                            val r = .12f + ((bits ushr 24) and 255) / 2400f
                            val h = (.10f + ((bits ushr 32) and 255) / 2200f) * -winding
                            add(listOf(Pt(x-r,y), Pt(x,y-h), Pt(x+r,y), Pt(x+r*.2f,y+h)))
                        }
                    }
                    winding += sign
                    start = end
                }
            }
        }
    }
}
