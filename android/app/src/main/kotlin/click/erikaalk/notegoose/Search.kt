package click.erikaalk.notegoose

import android.util.LruCache
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.chinese.ChineseTextRecognizerOptions
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.tasks.await
import java.io.File

internal data class Hit(val page: Int, val source: String, val excerpt: String, val boxes: List<BoxPt>)

internal class Search {
    private val recognized = LruCache<Sheet, List<Pair<String, BoxPt>>>(48)
    private val recognizer = lazy { TextRecognition.getClient(ChineseTextRecognizerOptions.Builder().build()) }
    fun close() {
        if (recognizer.isInitialized()) recognizer.value.close()
        recognized.evictAll()
    }

    private suspend fun recognize(dir: File, book: Book, page: Sheet, scanned: Boolean): List<Pair<String, BoxPt>> {
        recognized.get(page)?.let { return it }
        val background = if (scanned) page.meta else page.meta.update("sourceIndex" to null, "assetHash" to null,
            "template" to Paper.Blank.template())
        val foreground = page.copy(meta = background, layers = page.layers.filter {
            it.kind == Kind.Image || it.kind == Kind.Ink && it.data.dict("brush").opt("kind") != Tool.Marker.brushKind
        })
        if (foreground.layers.isEmpty() && !scanned) return emptyList()
        val bitmap = foreground.render(dir, book, 2048)
        val x = page.width / bitmap.width
        val y = page.height / bitmap.height
        val image = InputImage.fromBitmap(bitmap, 0)
        val result = recognizer.value.process(image).addOnCompleteListener { bitmap.recycle() }.await()
        val lines = result.textBlocks.flatMap { block ->
            block.lines.mapNotNull { line ->
                line.boundingBox?.let { box ->
                    line.text to BoxPt(box.left * x, box.top * y, box.width() * x, box.height() * y)
                }
            }
        }
        recognized.put(page, lines)
        return lines
    }

    suspend fun find(dir: File, book: Book, input: String, handwriting: Boolean, emit: suspend (Int, List<Hit>) -> Unit) {
        val query = input.trim()
        require(query.isNotBlank())
        val needle = tagKey(query).filterNot(Char::isWhitespace)
        fun matches(s: String) = tagKey(s).filterNot(Char::isWhitespace).contains(needle)
        for ((i, page) in book.pages.withIndex()) {
            currentCoroutineContext().ensureActive()
            val hits = mutableListOf<Hit>()
            for (item in page.layers) {
                val text = item.data.opt("text") ?: item.data.opt("highlightedText") ?: continue
                if (matches(text)) hits.add(Hit(i, item.kind.title, text, listOf(item.bounds)))
            }
            for (bookmark in page.meta.list("bookmarks")) {
                if (matches(bookmark.text("title"))) hits += Hit(i, "书签", bookmark.text("title"), emptyList())
            }
            var scanned = false
            book.pdf(page)?.let { hash ->
                dir.media("pdf", hash).renderer().use { pdf ->
                    pdf.openPage(page.pdfIndex!!).use { src ->
                        val m = src.toPage(page)
                        if (handwriting) scanned = src.textContents.none { it.text.isNotBlank() }
                        for (result in src.searchText(query)) {
                            val boxes = result.bounds.map(m::box).filter { it.overlaps(page.bounds) }
                            if (boxes.isNotEmpty()) hits += Hit(i, "PDF", query, boxes)
                        }
                    }
                }
            }
            currentCoroutineContext().ensureActive()
            if (handwriting) for ((line, box) in recognize(dir, book, page, scanned)) {
                if (matches(line)) hits += Hit(i, if (scanned) "扫描页" else "手写与图片", line, listOf(box))
            }
            emit(i+1, hits)
        }
    }
}
