package click.erikaalk.notegoose

import android.graphics.*
import android.graphics.pdf.PdfRenderer
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.text.SpannableString
import android.text.Spanned
import android.text.StaticLayout
import android.text.TextPaint
import android.text.style.*
import java.io.File
import kotlin.math.*

internal data class Ruling(val paper: Paper, val gap: Int = paper.spacing, val weight: Int = 2,
                           val smallGrid: Boolean = false) {
    val key get() = paper.template(gap, weight)
    // 文件模板用整数点表示格距。小格纹另存标记，保留实测的格距和居中的边界。
    val pitch get() = if (smallGrid) 15.34f else gap.toFloat()
    companion object {
        val defaultGrid = Ruling(Paper.Grid, 15, 1, smallGrid = true)
        fun read(key: String): Ruling {
            val parts = key.split('.')
            val paper = Paper.entries.first { it.key == parts.first() }
            if (parts.size == 2 && parts[1] == "v1") return Ruling(paper)
            require(parts.size == 4 && parts[1] == "v2" && paper != Paper.Blank)
            return Ruling(paper, parts[2].toInt(), parts[3].toInt()).also {
                require(it.gap in 8..60 && it.weight in 1..4)
            }
        }
    }
}

internal val Sheet.ruling get() = Ruling.read(paper).let {
    if (it.paper == Paper.Grid && it.gap == Ruling.defaultGrid.gap && meta.flag("androidSmallGrid"))
        it.copy(smallGrid = true) else it
}

private class FixedSpacing(private val ratio: Float) : LineHeightSpan {
    override fun chooseHeight(text: CharSequence, start: Int, end: Int, spanstartv: Int, v: Int,
                              metrics: Paint.FontMetricsInt) {
        metrics.ascent = -(20f * ratio).roundToInt()
        metrics.descent = (26f * ratio).roundToInt() + metrics.ascent
        metrics.top = metrics.ascent
        metrics.bottom = metrics.descent
        metrics.leading = 0
    }
}

internal fun Fields.layout(): StaticLayout {
    val content = SpannableString(text("text"))
    val size = float("originalLayoutWidth", dict("frame").float("width"))
    val paint = TextPaint(Paint.ANTI_ALIAS_FLAG or Paint.SUBPIXEL_TEXT_FLAG).also {
        it.color = inkColor(opt("inkColor"))
        it.textSize = 18f
    }
    var start = 0
    for (run in list("styleRuns")) {
        val style = run.dict("style")
        val end = start + run.int("length")
        fun span(value: Any) = content.setSpan(value, start, end, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
        span(RelativeSizeSpan(style.float("pointSize") / 18f))
        val font = style.text("fontName").lowercase()
        if ("bold" in font || "heavy" in font) span(StyleSpan(Typeface.BOLD))
        if ("italic" in font || "oblique" in font) span(StyleSpan(Typeface.ITALIC))
        if ("mono" in font || "courier" in font) span(TypefaceSpan("monospace"))
        if ("times" in font || "song" in font) span(TypefaceSpan("serif"))
        if (style.flag("underline")) span(UnderlineSpan())
        if ("rgba" in style) span(ForegroundColorSpan(Integer.rotateRight(style.long("rgba").toInt(), 8)))
        start = end
    }
    if (int("layoutVersion") < 4) {
        var from = 0
        while (from < content.length) {
            val lineBreak = content.indexOf('\n', from)
            val end = if (lineBreak < 0) content.length else lineBreak + 1
            val styles = content.getSpans(from, max(from + 1, lineBreak.takeIf { it >= 0 } ?: end), RelativeSizeSpan::class.java)
            val ratio = styles.maxOfOrNull { it.sizeChange } ?: 1f
            content.setSpan(FixedSpacing(ratio), from, end, Spanned.SPAN_PARAGRAPH)
            from = end
        }
    }
    return StaticLayout.Builder.obtain(content, 0, content.length, paint, (size - 8).roundToInt().coerceAtLeast(1))
        .setIncludePad(false).build()
}

internal data class PageLink(val box: BoxPt, val pageIndex: Int? = null, val url: Uri? = null)
internal fun File.renderer() = PdfRenderer(ParcelFileDescriptor.open(this, ParcelFileDescriptor.MODE_READ_ONLY))
internal fun PdfRenderer.Page.toPage(page: Sheet): Matrix = Matrix().apply {
    val physical = page.original
    setScale(physical.width / width, physical.height / height)
    postConcat(physical.into(page.map.mapping).matrix)
}
internal fun Matrix.box(r: RectF): BoxPt {
    val out = RectF()
    mapRect(out, r)
    return BoxPt(out.left, out.top, out.width(), out.height())
}

internal fun File.bitmap(maxSide: Int): Bitmap =
    ImageDecoder.decodeBitmap(ImageDecoder.createSource(this)) { decoder, info, _ ->
        decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
        val (w, h) = info.size.width to info.size.height
        val factor = min(1f, maxSide.toFloat() / max(w, h))
        decoder.setTargetSize(max(1, (w * factor).roundToInt()), max(1, (h * factor).roundToInt()))
    }

internal fun Sheet.newBitmap(side: Int): Bitmap {
    val factor = side.coerceIn(1, 4096).toFloat() / max(width, height)
    return Bitmap.createBitmap(max(1, (width * factor).roundToInt()), max(1, (height * factor).roundToInt()),
        Bitmap.Config.ARGB_8888)
}

internal data class PageAssets(
    val background: Bitmap? = null,
    val images: Map<String, Bitmap> = emptyMap(),
    val links: List<PageLink> = emptyList()
) {
    companion object {
        fun load(dir: File, book: Book, page: Sheet, side: Int, interactive: Boolean = false,
                 includePdf: Boolean = true): PageAssets {
            val refs = page.layers.filter { it.kind == Kind.Image }.groupBy { it.data.dict("resource").text("hash") }
            val limit = (4096 / sqrt(max(1, refs.size).toDouble())).toInt().coerceAtLeast(64)
            val images = refs.mapValues { (hash, layers) ->
                val extent = layers.maxOf { max(it.bounds.width, it.bounds.height) }
                val pixels = (side * extent / max(page.width, page.height)).roundToInt().coerceIn(16, limit)
                dir.media("image", hash).bitmap(pixels)
            }
            val hash = book.pdf(page)
            if (!includePdf || hash == null) return PageAssets(images = images)
            val links = mutableListOf<PageLink>()
            val raster = page.newBitmap(side)
            raster.eraseColor(Color.WHITE)
            dir.media("pdf", hash).renderer().use { pdf ->
                pdf.openPage(page.pdfIndex!!).use { src ->
                    val m = src.toPage(page)
                    if (interactive) {
                        for (link in src.gotoLinks) for (box in link.bounds) {
                            links.add(PageLink(m.box(box), pageIndex = link.destination.pageNumber))
                        }
                        for (link in src.linkContents) for (box in link.bounds) {
                            if (link.uri.scheme in setOf("https", "http")) links.add(PageLink(m.box(box), url = link.uri))
                        }
                    }
                    m.postScale(raster.width / page.width, raster.height / page.height)
                    src.render(raster, null, m, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                }
            }
            return PageAssets(raster, images, links)
        }
    }
}

internal fun inkPaint(color: String?, brush: String?) = Paint(Paint.ANTI_ALIAS_FLAG).apply {
    this.color = inkColor(color)
    when (brush) {
        Tool.Marker.brushKind -> { alpha = 92; blendMode = BlendMode.MULTIPLY }
        Tool.Pencil.brushKind -> alpha = 194
    }
}

internal class PageDrawing {
    private val bitmapPaint = Paint(Paint.FILTER_BITMAP_FLAG or Paint.ANTI_ALIAS_FLAG)
    private val layouts = android.util.LruCache<Layer, StaticLayout>(48)
    private val paints = android.util.LruCache<Pair<String?, String?>, Paint>(64)

    private fun paper(canvas: Canvas, page: Sheet) {
        val rule = page.ruling
        if (rule.paper == Paper.Blank) return
        val color = when {
            !page.dark -> Color.rgb(194, 194, 194)
            rule.smallGrid -> Color.rgb(121, 121, 121)
            else -> Color.rgb(79, 84, 92)
        }
        val pen = linePaint(rule.weight / 4f, color)
        val physical = page.original
        canvas.save()
        canvas.concat(physical.into(page.map.mapping).matrix)
        if (rule.paper == Paper.Grid) {
            val step = rule.pitch
            val columns = floor(physical.width / step).toInt() - 2
            val rows = floor(physical.height / step).toInt() - 2
            if (columns > 0 && rows > 0) {
                // 旧模板保持原始坐标，已有笔迹仍能贴合格线。
                val left = if (rule.smallGrid) (physical.width - columns * step) / 2 else step
                val top = if (rule.smallGrid) (physical.height - rows * step) / 2 else step
                val right = left + columns * step
                val bottom = top + rows * step
                for (i in 0..columns) canvas.drawLine(left + i * step, top, left + i * step, bottom, pen)
                for (i in 0..rows) canvas.drawLine(left, top + i * step, right, top + i * step, pen)
            }
        } else {
            val bounds = physical.canonical(page.crop)
            var y = (floor(bounds.y / rule.gap) + 1) * rule.gap
            while (y < bounds.bottom) {
                canvas.drawLine(bounds.x, y, bounds.right, y, pen)
                y += rule.gap
            }
        }
        canvas.restore()
    }

    fun layer(canvas: Canvas, layer: Layer, assets: PageAssets) {
        if (layer.kind == Kind.Ink || layer.kind == Kind.Shape) {
            val key = layer.ink
            val paint = paints.get(key) ?: inkPaint(key.first, key.second).also { paints.put(key, it) }
            canvas.drawPath(layer.path, paint)
            return
        }
        val record = layer.data
        val box = record.dict("frame").box
        canvas.save()
        canvas.rotate(record.float("rotation").degrees, box.center.x, box.center.y)
        if (layer.kind == Kind.Text) {
            val layout = layouts.get(layer) ?: record.layout().also { layouts.put(layer, it) }
            canvas.clipRect(box.rect)
            canvas.translate(box.x, box.y)
            val factor = box.width / record.float("originalLayoutWidth", box.width)
            canvas.scale(factor, factor)
            canvas.translate(4f, 4f)
            layout.draw(canvas)
        } else {
            assets.images[record.dict("resource").text("hash")]?.let {
                canvas.drawBitmap(it, null, box.rect, bitmapPaint)
            }
        }
        canvas.restore()
    }

    fun draw(canvas: Canvas, page: Sheet, assets: PageAssets, overlay: Boolean = false,
             selected: Set<String> = emptySet(), preview: Transform? = null, trail: EraserTrail? = null,
             first: Int = 0, end: Int = page.layers.size) {
        canvas.save()
        canvas.clipRect(0f, 0f, page.width, page.height)
        if (first == 0 && !overlay) {
            canvas.drawColor(when {
                !page.dark -> Color.WHITE
                page.ruling.smallGrid -> Color.rgb(57, 57, 57)
                else -> Color.rgb(38, 41, 47)
            })
            assets.background?.let { canvas.drawBitmap(it, null, page.bounds.rect, bitmapPaint) }
        }
        if (first == 0 && page.pdfIndex == null) paper(canvas, page)
        for (i in first until end) {
            if (trail?.erased(i) == true) continue
            val layer = page.layers[i]
            if (preview != null && layer.id in selected) {
                canvas.save()
                canvas.concat(preview.matrix)
                layer(canvas, layer, assets)
                canvas.restore()
            } else if (!canvas.quickReject(layer.bounds.rect)) layer(canvas, layer, assets)
        }
        canvas.restore()
    }
}

internal fun Sheet.render(dir: File, book: Book, side: Int): Bitmap {
    val assets = PageAssets.load(dir, book, this, side)
    val output = newBitmap(side)
    val canvas = Canvas(output)
    canvas.scale(output.width / width, output.height / height)
    PageDrawing().draw(canvas, this, assets)
    return output
}
