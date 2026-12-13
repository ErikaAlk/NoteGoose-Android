package click.erikaalk.notegoose

import kotlin.math.max
import kotlin.math.min

internal enum class ScrollMode(val title: String) { Vertical("纵向连续"), Horizontal("横向连续"), Paged("逐页翻阅") }
internal enum class Spread(val title: String) { One("单页"), Pair("双页"), Cover("封面单独显示") }

internal enum class PagePull { Idle, Pulling, Ready }

// 只计算本次手势越过页边的距离。缩小纸张后，已有留白不计入拉动量。
internal fun ScrollMode.pagePull(move: Pt, remaining: Pt, dp: Float): PagePull {
    val horizontal = this == ScrollMode.Horizontal || this == ScrollMode.Paged && kotlin.math.abs(move.x) > kotlin.math.abs(move.y)
    val forward = if (horizontal) -move.x else -move.y
    val across = if (horizontal) move.y else move.x
    if (forward <= kotlin.math.abs(across)) return PagePull.Idle
    val distance = forward - max(0f, if (horizontal) remaining.x else remaining.y)
    return when {
        distance >= 96 * dp -> PagePull.Ready
        distance >= 16 * dp -> PagePull.Pulling
        else -> PagePull.Idle
    }
}

// 长文档的绝对位置用 Double 累加。只把相对当前页的距离交给 Android 绘图。
internal class ReadingLayout(pages: List<Sheet>, val mode: ScrollMode, val spread: Spread) {
    private data class Group(val indices: IntRange, val width: Float, val height: Float, val start: Double)
    private val horizontal = mode == ScrollMode.Horizontal
    private val groups = ArrayList<Group>()
    private val units = IntArray(pages.size)
    val pageCount get() = units.size
    private val offsets = Array(pages.size) { Pt.Zero }
    private val sizes = pages.map { Pt(it.width, it.height) }
    private val gap = 4f
    private val total: Double
    private val widest: Float
    private val tallest: Float

    init {
        var offset = 0.0
        var first = 0
        while (first < pages.size) {
            val single = spread == Spread.One || spread == Spread.Cover && first == 0
            val end = min(pages.size, first + if (single) 1 else 2)
            val range = first until end
            val w = range.sumOf { sizes[it].x.toDouble() }.toFloat() + (range.count() - 1) * gap
            val h = range.maxOf { sizes[it].y }
            var x = 0f
            for (i in range) {
                units[i] = groups.size
                offsets[i] = Pt(x, (h - sizes[i].y) / 2)
                x += sizes[i].x + gap
            }
            groups += Group(range, w, h, offset)
            offset += (if (horizontal) w else h) + gap
            first = end
        }
        total = offset - gap
        widest = groups.maxOf { it.width }
        tallest = groups.maxOf { it.height }
    }

    fun range(index: Int) = groups[units[index]].indices
    fun neighbour(index: Int, delta: Int) = groups.getOrNull(units[index] + delta)?.indices?.first

    fun spreadBounds(index: Int): BoxPt {
        val group = groups[units[index]]
        val shift = offsets[index]
        return BoxPt(-shift.x, -shift.y, group.width, group.height)
    }

    fun documentBounds(index: Int): BoxPt {
        val group = groups[units[index]]
        val local = spreadBounds(index)
        return when (mode) {
            ScrollMode.Paged -> local
            ScrollMode.Vertical -> BoxPt(local.x - (widest - group.width) / 2, (local.y - group.start).toFloat(),
                widest, total.toFloat())
            ScrollMode.Horizontal -> BoxPt((local.x - group.start).toFloat(), local.y - (tallest - group.height) / 2,
                total.toFloat(), tallest)
        }
    }

    fun relative(from: Int, to: Int): Pt {
        val a = groups[units[from]]
        val b = groups[units[to]]
        val distance = (b.start - a.start).toFloat()
        val delta = if (horizontal) Pt(distance, (a.height - b.height) / 2) else Pt((a.width - b.width) / 2, distance)
        return delta + offsets[to] - offsets[from]
    }

    fun visible(index: Int, viewport: BoxPt): List<Int> {
        val group = groups[units[index]]
        val offset = offsets[index]
        val start = group.start + if (horizontal) offset.x + viewport.x else offset.y + viewport.y
        val end = start + if (horizontal) viewport.width else viewport.height
        var lo = 0
        var hi = groups.size
        while (lo < hi) {
            val mid = (lo + hi) ushr 1
            val item = groups[mid]
            if (item.start + (if (horizontal) item.width else item.height) < start) lo = mid + 1 else hi = mid
        }
        if (mode == ScrollMode.Paged) lo = units[index]
        return buildList {
            while (lo < groups.size && groups[lo].start <= end) {
                for (other in groups[lo].indices) {
                    val at = relative(index, other)
                    if (BoxPt(at.x, at.y, sizes[other].x, sizes[other].y).overlaps(viewport)) add(other)
                }
                if (mode == ScrollMode.Paged) break
                lo++
            }
        }
    }

    fun nearest(index: Int, visible: List<Int>, point: Pt): Int {
        if (visible.isEmpty()) return index
        fun distance(other: Int): Float {
            val at = point - relative(index, other)
            val size = sizes[other]
            val x = max(0f, max(-at.x, at.x - size.x))
            val y = max(0f, max(-at.y, at.y - size.y))
            return x * x + y * y
        }
        val nearest = visible.minBy(::distance)
        return if (index in visible && distance(index) <= distance(nearest)) index else nearest
    }
}
