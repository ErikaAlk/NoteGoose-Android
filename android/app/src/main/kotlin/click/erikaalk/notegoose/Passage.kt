package click.erikaalk.notegoose

import android.graphics.Matrix
import android.graphics.Point
import android.graphics.pdf.PdfRenderer
import android.graphics.pdf.models.selection.SelectionBoundary
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.snapshotFlow
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.conflate
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.withContext
import kotlin.math.roundToInt

internal data class TextRange(val page: String, val start: Pt, val end: Pt, val finished: Boolean = false)

internal data class Passage(val page: String, val text: String, val boxes: List<BoxPt>) {
    fun highlight(color: String): Layer {
        val regions = boxes.map { b -> listOf(
            Pt(b.x, b.y), Pt(b.right, b.y), Pt(b.right, b.bottom), Pt(b.x, b.bottom)
        ).map(Pt::record) }
        return Layer(Kind.Ink, fields("id" to uuid(), "brush" to Tool.Marker.defaults.record(),
            "raw" to emptyList<Fields>(), "center" to emptyList<Fields>(), "outline" to regions.first(),
            "additionalContours" to regions.drop(1).ifEmpty { null }, "inkColor" to color, "highlightedText" to text))
    }
}

internal fun PdfRenderer.Page.passage(sheet: Sheet, range: TextRange): Passage? {
    require(sheet.id == range.page)
    val toPaper = toPage(sheet)
    val inverse = Matrix()
    check(toPaper.invert(inverse))
    fun boundary(p: Pt): SelectionBoundary {
        val xy = floatArrayOf(p.x, p.y)
        inverse.mapPoints(xy)
        return SelectionBoundary(Point(xy[0].roundToInt().coerceIn(0, width - 1),
            xy[1].roundToInt().coerceIn(0, height - 1)))
    }
    val selected = selectContent(boundary(range.start), boundary(range.end)) ?: return null
    val lines = selected.selectedTextContents
    val text = lines.joinToString("\n") { it.text }.trim()
    val boxes = lines.flatMap { line ->
        line.bounds.mapNotNull { rect ->
            val b = toPaper.box(rect)
            val start = sheet.bounds.clamp(Pt(b.x, b.y))
            val end = sheet.bounds.clamp(Pt(b.right, b.bottom))
            if (end.x <= start.x || end.y <= start.y) null else boxOf(start, end)
        }
    }
    if (text.isEmpty() || boxes.isEmpty()) return null
    return Passage(sheet.id, text, boxes)
}

@Composable
internal fun PassageSelection(desk: Desk, ed: Editor) {
    val page = ed.page
    if (ed.range?.page != page.id) return
    val file = desk.dir.media("pdf", requireNotNull(ed.book.pdf(page)))
    // 一次拖动共用同一个 PDF 页面。跳过手指移动时已经过期的位置，始终处理抬笔位置。
    LaunchedEffect(file, page) {
        withContext(Dispatchers.IO) {
            file.renderer().use { pdf ->
                pdf.openPage(requireNotNull(page.pdfIndex)).use { src ->
                    snapshotFlow { ed.range }.filterNotNull().conflate().collect { range ->
                        if (range.page != page.id) return@collect
                        val result = src.passage(page, range)
                        withContext(Dispatchers.Main.immediate) {
                            if (ed.range != range || ed.page !== page) return@withContext
                            ed.passage = result
                            if (range.finished) {
                                ed.range = null
                                if (result == null) desk.message = "这里没有可选择的 PDF 文字"
                                else desk.panel = Panel.Passage
                            }
                        }
                    }
                }
            }
        }
    }
}
