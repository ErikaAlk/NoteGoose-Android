package click.erikaalk.notegoose

import android.content.ContentResolver
import android.graphics.Bitmap
import android.graphics.ImageDecoder
import android.graphics.pdf.PdfDocument
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import com.tom_roush.pdfbox.cos.COSName
import com.tom_roush.pdfbox.multipdf.LayerUtility
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.PDPageContentStream
import com.tom_roush.pdfbox.pdmodel.interactive.documentnavigation.outline.PDOutlineItem
import com.tom_roush.pdfbox.util.Matrix
import java.io.File
import java.io.InputStream
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import kotlin.math.*

internal fun ContentResolver.name(uri: Uri): String {
    require(uri.scheme == ContentResolver.SCHEME_CONTENT)
    return requireNotNull(query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)).use {
        check(it.moveToFirst())
        it.getString(0)
    }
}

internal fun ContentResolver.receive(uri: Uri, file: File) {
    require(uri.scheme == ContentResolver.SCHEME_CONTENT)
    checkNotNull(openInputStream(uri)).use { src -> file.outputStream().buffered().use { src.copyTo(it) } }
    check(file.length() > 0L)
}

internal fun ContentResolver.deliver(file: File, uri: Uri) {
    require(uri.scheme == ContentResolver.SCHEME_CONTENT)
    checkNotNull(openOutputStream(uri, "wt")).buffered().use { dest ->
        file.inputStream().use { check(it.copyTo(dest) == file.length()) }
    }
}

internal fun ContentResolver.readPackage(tree: Uri, dir: File): Book {
    require(tree.scheme == ContentResolver.SCHEME_CONTENT && DocumentsContract.isTreeUri(tree))
    fun children(parentId: String): Map<String, String> {
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, parentId)
        val columns = arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME, DocumentsContract.Document.COLUMN_DOCUMENT_ID)
        return requireNotNull(query(children, columns, null, null, null)).use {
            buildMap { while (it.moveToNext()) require(put(it.getString(0), it.getString(1)) == null) }
        }
    }
    fun open(id: String): InputStream = requireNotNull(openInputStream(DocumentsContract.buildDocumentUriUsingTree(tree, id)))
    val root = children(DocumentsContract.getTreeDocumentId(tree))
    val objects = children(root.getValue("Objects"))
    return Exchange.importPackage(dir, open(root.getValue("Manifest.ng"))) { open(objects.getValue(it)) }
}

internal fun File.asImage(dir: File): Fields {
    require(length() in 1..64L * 1024 * 1024) { "图片大小不能超过 64 MiB" }
    var size: android.util.Size? = null
    var convert = false
    val bitmap = ImageDecoder.decodeBitmap(ImageDecoder.createSource(this)) { decoder, info, _ ->
        require(!info.isAnimated && info.size.width.toLong() * info.size.height <= 48_000_000) {
            "请选择不超过 4800 万像素的静态图片"
        }
        size = info.size
        convert = info.mimeType != "image/png" && info.mimeType != "image/jpeg"
        decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
        if (!convert) decoder.setTargetSize(1, 1)
    }
    val dims = checkNotNull(size)
    try {
        return dir.stage { stage ->
            val source = if (convert) stage.resolve("picture.png").apply {
                outputStream().buffered().use { check(bitmap.compress(Bitmap.CompressFormat.PNG, 100, it)) }
                require(length() <= 64L * 1024 * 1024) { "转换为 PNG 后图片超过 64 MiB" }
            } else this
            val hash = source.sha()
            source.publish(dir.media("image", hash))
            fields("hash" to hash, "pixelWidth" to dims.width, "pixelHeight" to dims.height)
        }
    } finally {
        bitmap.recycle()
    }
}

internal fun Fields.place(page: Sheet, at: Pt = page.bounds.center, extent: Float = 160f): Layer {
    val w = int("pixelWidth").toDouble()
    val h = int("pixelHeight").toDouble()
    val bounds = page.visibleBounds
    val fit = min(min(bounds.size.x / w, bounds.size.y / h), extent / max(w, h))
    val rect = checkNotNull(frameAt(at, w * fit, h * fit, 0.0, bounds))
    return Layer(Kind.Image, fields("id" to uuid(), "resource" to this, "frame" to rect))
}

internal fun File.imageBook(dir: File, name: String): Book {
    val image = asImage(dir)
    val w = image.int("pixelWidth").toFloat()
    val h = image.int("pixelHeight").toFloat()
    val scale = 842f / max(w, h)
    val page = Sheet.blank(Paper.Blank.template(), w * scale, h * scale)
    val layer = image.place(page, extent = 842f)
    return Book.create(name, listOf(page.copy(layers = listOf(layer), locked = setOf(layer.id))))
}

private fun PDPage.physicalMapping() = Mapping(
    BoxPt(cropBox.lowerLeftX, cropBox.lowerLeftY, cropBox.width, cropBox.height), Math.floorMod(rotation, 360)
)

// 同一原件可能由多个页面和历史版本引用。每份原件只打开一次，逐个核对引用。
internal class ResourceCheck(private val source: (String, String) -> File) {
    private val documents = mutableMapOf<String, List<Mapping>>()
    private val pictures = mutableMapOf<String, android.util.Size>()
    private val audio = mutableMapOf<String, AudioMetadata>()

    private fun pdf(hash: String) = documents.getOrPut(hash) {
        PDDocument.load(source("pdf", hash)).use { doc ->
            require(doc.numberOfPages > 0 && !doc.isEncrypted)
            doc.pages.map { it.physicalMapping() }
        }
    }

    private fun picture(hash: String) = pictures.getOrPut(hash) {
        val file = source("image", hash)
        require(file.length() in 1..64L * 1024 * 1024)
        lateinit var dimensions: android.util.Size
        ImageDecoder.decodeBitmap(ImageDecoder.createSource(file)) { decoder, info, _ ->
            require(!info.isAnimated && info.mimeType in setOf("image/png", "image/jpeg"))
            require(info.size.width.toLong() * info.size.height <= 48_000_000)
            dimensions = info.size
            decoder.setTargetSize(1, 1)
        }.recycle()
        dimensions
    }

    fun verifyImages(layers: List<Layer>) {
        for (layer in layers) if (layer.kind == Kind.Image) {
            val image = layer.data.dict("resource")
            val size = picture(image.text("hash"))
            require(size.width == image.int("pixelWidth") && size.height == image.int("pixelHeight")) {
                "图片像素尺寸与原件不符"
            }
        }
    }

    fun verify(book: Book) {
        book.meta.opt("sourceHash")?.let(::pdf)
        for (page in book.pages) {
            if (page.pdfIndex != null) {
                val map = pdf(requireNotNull(book.pdf(page))).getOrNull(page.pdfIndex)
                require(map != null && map.rotation == page.original.rotation) { "PDF 页码或旋转角度与原件不符" }
                val a = map.crop
                val b = page.original.crop
                val epsilon = 4f * maxOf(Math.ulp(a.width), Math.ulp(a.height), Math.ulp(a.x), Math.ulp(a.y))
                require(maxOf(abs(a.x-b.x), abs(a.y-b.y), abs(a.width-b.width), abs(a.height-b.height)) <= epsilon) {
                    "PDF 页面的原始尺寸不符"
                }
            }
            verifyImages(page.layers)
        }
        for (clip in book.audio) {
            val resource = clip.dict("resource")
            val hash = resource.text("hash")
            val metadata = AudioMetadata(resource.text("container"), resource.long("durationMS"))
            val known = audio.getOrPut(hash) {
                val file = source("audio", hash)
                require(file.isFile && file.length() > 0)
                file.inspectAudio()
            }
            require(known == metadata) { "录音格式或时长与原件不符" }
        }
    }
}

internal fun File.pdfBook(dir: File, title: String): Book {
    val hash = sha()
    val result = PDDocument.load(this).use { pdf ->
        require(!pdf.isEncrypted && pdf.numberOfPages > 0) { "请使用已解密并包含页面的 PDF" }
        val pages = pdf.pages.mapIndexed { i, page ->
            val physical = page.physicalMapping()
            Sheet(fields("id" to uuid(), "sourceIndex" to i, "mapping" to physical.record(),
                "hasSourceAnnotations" to true.takeIf { page.annotations.isNotEmpty() }))
        }
        val headings = mutableListOf<Fields>()
        val seen = mutableSetOf<Any>()
        fun visit(entry: PDOutlineItem?, depth: Int) {
            var item = entry
            while (item != null && seen.add(item.cosObject)) {
                require(depth < 256)
                val target = item.findDestinationPage(pdf)?.let { pdf.pages.indexOf(it) }?.let { pages.getOrNull(it) }
                val label = item.title?.trim().orEmpty()
                if (label.isNotBlank()) headings += fields("id" to uuid(), "title" to label,
                    "depth" to depth, "pageID" to target?.id)
                visit(item.firstChild, if (label.isBlank()) depth else depth + 1)
                item = item.nextSibling
            }
        }
        visit(pdf.documentCatalog.documentOutline?.firstChild, 0)
        val contents = if (headings.isEmpty()) null else fields("headings" to headings, "sources" to listOf(hash))
        Book(fields("id" to uuid(), "title" to title, "sourceHash" to hash, "contents" to contents), pages)
    }
    result.validate()
    publish(dir.media("pdf", hash))
    return result
}

internal enum class Format(val label: String, val mime: String, val suffix: String) {
    ExchangeFile("可编辑笔记", "application/octet-stream", "ngexport"),
    Backup("资料库备份", "application/octet-stream", "ngbackup"),
    Pdf("PDF 文档", "application/pdf", "pdf"),
    Png("单页图片", "image/png", "png"),
    Images("多页图片", "application/zip", "zip"),
    Sound("录音", "audio/*", "m4a")
}

internal fun Book.png(dir: File, indices: List<Int>, dest: File) {
    fun save(index: Int, out: java.io.OutputStream) {
        val bitmap = pages[index].render(dir, this, 2560)
        check(bitmap.compress(Bitmap.CompressFormat.PNG, 100, out))
        bitmap.recycle()
    }
    if (indices.size == 1) dest.outputStream().buffered().use { save(indices.single(), it) }
    else ZipOutputStream(dest.outputStream().buffered()).use { zip ->
        for (index in indices) {
            zip.putNextEntry(ZipEntry("第${(index + 1).toString().padStart(3, '0')}页.png"))
            save(index, zip)
            zip.closeEntry()
        }
    }
}

// 把 PDF 原始坐标转换到导出页的左下角坐标，保留可选择的原文和矢量图形。
private fun Sheet.printMatrix(width: Float, height: Float): Matrix {
    fun map(p: Pt): Pt {
        val point = this.map.mapping.canonical(p)
        return Pt(point.x * width / this.width, height - point.y * height / this.height)
    }
    val origin = map(Pt.Zero)
    val x = map(Pt(1f, 0f)) - origin
    val y = map(Pt(0f, 1f)) - origin
    return Matrix(x.x, x.y, y.x, y.y, origin.x, origin.y)
}

internal fun Book.print(dir: File, indices: List<Int>, dest: File) = dest.parentFile!!.stage { stage ->
    val sheets = indices.map(pages::get)
    val sources = sheets.map { page ->
        pdf(page)?.takeUnless { page.meta.flag("hasSourceAnnotations") || page.crop != page.original.crop }
    }
    val overlay = stage.resolve("writing.pdf")
    val document = PdfDocument()
    try {
        val drawing = PageDrawing()
        sheets.forEachIndexed { i, page ->
            val w = page.width.roundToInt().coerceAtLeast(1)
            val h = page.height.roundToInt().coerceAtLeast(1)
            val vector = sources[i] != null
            val assets = PageAssets.load(dir, this, page, 2560, includePdf = !vector)
            val output = document.startPage(PdfDocument.PageInfo.Builder(w, h, i+1).create())
            try {
                output.canvas.scale(w / page.width, h / page.height)
                drawing.draw(output.canvas, page, assets, overlay = vector)
            } finally {
                document.finishPage(output)
            }
        }
        overlay.outputStream().use(document::writeTo)
    } finally {
        document.close()
    }
    PDDocument.load(overlay).use { document ->
        document.documentInformation.title = title
        val utility = LayerUtility(document)
        for (hash in sources.filterNotNull().distinct()) {
            PDDocument.load(dir.media("pdf", hash)).use { original ->
                for (i in sources.indices) if (sources[i] == hash) {
                    val page = sheets[i]
                    val target = document.getPage(i)
                    val form = utility.importPageAsForm(original, page.pdfIndex!!)
                    form.cosObject.removeItem(COSName.MATRIX)
                    PDPageContentStream(document, target, PDPageContentStream.AppendMode.PREPEND, true, true).use {
                        it.saveGraphicsState()
                        it.transform(page.printMatrix(target.mediaBox.width, target.mediaBox.height))
                        it.drawForm(form)
                        it.restoreGraphicsState()
                    }
                }
            }
        }
        document.save(dest)
    }
    dest.renderer().use { check(it.pageCount == indices.size) }
}
