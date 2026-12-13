package click.erikaalk.notegoose

import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.Rect
import android.graphics.ImageDecoder
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.InputDevice
import android.view.MotionEvent
import android.view.PixelCopy
import android.view.PointerIcon
import android.view.ViewGroup
import androidx.test.platform.app.InstrumentationRegistry
import com.arthenica.ffmpegkit.FFmpegKit
import com.arthenica.ffmpegkit.ReturnCode
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.PDPageContentStream
import com.tom_roush.pdfbox.pdmodel.font.PDType1Font
import com.tom_roush.pdfbox.pdmodel.interactive.documentnavigation.outline.PDDocumentOutline
import com.tom_roush.pdfbox.pdmodel.interactive.documentnavigation.outline.PDOutlineItem
import org.junit.Assert.*
import org.junit.Test
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.cancel
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

class NotebookIntegrityTest {
    private val instrument = InstrumentationRegistry.getInstrumentation()
    private val cache = instrument.targetContext.cacheDir
    private fun fixture(dir: File, name: String) = dir.resolve(name).apply {
        instrument.context.assets.open(name).use { source -> outputStream().use { source.copyTo(it) } }
    }

    private fun Library.edit(book: Book, settings: String = "integrity-editor") = Editor(book, position(book.id),
        instrument.targetContext.getSharedPreferences(settings, 0), history(book.id),
        ::save, { editor, redo -> editor.replayed(replay(editor.book, redo)) },
        { id, anchor -> remember(id, anchor.record()) }) { page, ink ->
        assertTrue(idPattern.matches(page))
        if (ink != null) {
            val stored = read(book.id).pages.single { it.id == page }
            assertTrue(stored.layers.any { it.kind == Kind.Ink && it.id == ink })
        }
    }

    private fun Sheet.textBox(value: String): Layer {
        val edit = TextEdit(this, Pt(20f, 30f))
        return checkNotNull(edit.composeText(edit.body.value.edit(value), edit.format.value, this, edit.width.floatValue))
    }

    @Test fun classroomHistory() = cache.stage { temp ->
        val dir = temp.resolve("书写")
        Library(dir).use { lib ->
            val book = lib.importBook(Book.create("方格", listOf(Sheet.blank("grid.v1"))))
            val ed = lib.edit(book)
            val view = Anchor(ed.page.id, Pt(120f, 330f), 3f)
            ed.go(0, view)
            ed.paper(Ruling(Paper.Grid), true)
            assertTrue(lib.read(book.id).pages.single().dark)
            ed.undo()
            assertFalse(ed.page.dark)
            assertEquals(view, ed.anchor)
            ed.redo()
            val pen = Tool.Pen.defaults.copy(width = .45f / MM_PER_POINT, color = "#FFFFFF")
            val points = listOf(Pt(32f, 80f), Pt(100f, 81f), Pt(230f, 80f))
            val samples = points.mapIndexed { i, p -> Sample(p, i * .06, null, null, null) }
            val ink = Pen.draw(samples, pen, true).stroke(samples, pen)
            ed.add(ink)
            ed.selection = setOf(ink.id)
            assertTrue(ed.recognizeSelected())
            val line = ed.page.layers.single()
            assertEquals(Kind.Shape, line.kind)
            val path = sweepPath(listOf(Pt(100f, 80f)), 3f / MM_PER_POINT)
            assertSame(ed.page, ed.page.erase(path, true))
            ed.lock(setOf(line.id), true)
            assertSame(ed.page, ed.page.erase(path, false))
            ed.undo()
            ed.erase(ed.page.erase(path, false), samples, Tool.Erase.defaults)
            assertTrue(lib.read(book.id).pages.single().layers.isEmpty())
            ed.undo()
            assertEquals(line.id, ed.page.layers.single().id)
            ed.undo()
            assertEquals(ink.data.plist, ed.page.layers.single().data.plist)
            ed.redo()
            ed.redo()
            ed.undo()
            ed.book.validate()
            val editable = temp.resolve("课堂.ngexport")
            Exchange.export(ed.book, dir, editable)
            assertTrue(Exchange.importBook(editable, temp.resolve("导入")).pages.single().dark)
            com.tom_roush.pdfbox.android.PDFBoxResourceLoader.init(instrument.targetContext)
            val pdf = temp.resolve("方格.pdf")
            ed.book.print(dir, listOf(0), pdf)
            val printed = pdf.pdfBook(dir, "导出")
            val page = printed.pages.single()
            assertEquals(595f, page.width, .001f)
            val image = page.render(dir, printed, 2526)
            val scale = image.width / page.width
            fun brightness(x: Int, y: Int) = android.graphics.Color.red(image.getPixel(x, y))
            assertTrue(brightness(20, 20) < 60)
            assertTrue(brightness((100 * scale).toInt(), (80 * scale).toInt()) > 210)
            fun grid(index: Int): Int {
                val x = (18 * index * scale).toInt()
                val y = (25 * scale).toInt()
                val center = (x-3..x+3).maxBy { brightness(it, y) }
                assertTrue(brightness(center, y) > brightness(center - 4, y) + 15)
                assertEquals(brightness(20, 20), brightness(center, 20))
                return center
            }
            assertEquals(63.5f, (grid(11) - grid(1)) / scale * MM_PER_POINT, .13f)
            image.recycle()
            lib.verifyIndex()
        }
    }

    @Test fun boundedGrid(): Unit = cache.stage { temp ->
        val dir = temp.resolve("方格")
        Library(dir).use { lib ->
            val book = lib.importBook(Book.create("小格纹", listOf(Sheet.blank())))
            val ed = lib.edit(book)
            assertEquals(Ruling.defaultGrid, ed.page.ruling)
            assertTrue(ed.page.dark)
            val image = ed.page.render(dir, ed.book, 3368)
            val base = android.graphics.Color.rgb(57, 57, 57)
            fun lines(length: Int, pixel: (Int) -> Int): List<Int> {
                val starts = (1 until length).filter { pixel(it) != base && pixel(it-1) == base }
                assertTrue(starts.first() in 82..92)
                assertTrue(length - starts.last() in 82..92)
                assertTrue(starts.zipWithNext().all { (a,b) -> b - a in 60..63 })
                return starts
            }
            val x = lines(image.width) { image.getPixel(it, 120) }
            val y = lines(image.height) { image.getPixel(120, it) }
            assertEquals(37, x.size)
            assertEquals(53, y.size)
            for (i in x) {
                assertEquals(base, image.getPixel(i, 30))
                assertEquals(base, image.getPixel(i, image.height - 30))
            }
            for (j in y) {
                assertEquals(base, image.getPixel(30, j))
                assertEquals(base, image.getPixel(image.width - 30, j))
            }
            image.recycle()
            ed.paper(Ruling(Paper.Grid, 15, 1))
            assertFalse(lib.read(book.id).pages.single().ruling.smallGrid)
            ed.undo()
            assertEquals(Ruling.defaultGrid, ed.page.ruling)
            ed.finishStroke(listOf(Sample(Pt(100f, 610f), 0.0, null, null, null),
                Sample(Pt(120f, 610f), .02, null, null, null)), Tool.Pen.defaults, null)
            val export = temp.resolve("方格.ngexport")
            Exchange.export(lib.read(book.id), dir, export)
            val pages = Exchange.importBook(export, temp.resolve("导入")).pages
            assertEquals(2, pages.size)
            assertTrue(pages.all { it.dark && it.ruling == Ruling.defaultGrid })
        }
    }

    @Test fun inkOnMixedPaper(): Unit = cache.stage { temp ->
        Library(temp.resolve("笔色")).use { lib ->
            val book = lib.importBook(Book.create("深浅纸", listOf(Sheet.blank())))
            val settings = "paper-" + book.id
            val ed = lib.edit(book, settings)
            val tray = ed.writing
            tray.switch(tray.groups.last())
            tray.update(tray.group.pens, "夜间")
            ed.use(Tool.Marker)
            ed.startOnDarkPaper()
            assertEquals("#FFFFFF", ed.style.color)
            assertEquals(ed.tool, ed.previousPen)
            ed.paper(Ruling(Paper.Blank), false)
            assertEquals("graphite.v1", ed.style.color)
            ed.undo()
            assertEquals("#FFFFFF", ed.style.color)
            ed.insert(listOf(Sheet.blank("blank.v1")))
            assertEquals("graphite.v1", ed.style.color)
            ed.followPage(0)
            assertEquals("#FFFFFF", ed.style.color)
            val reopened = lib.edit(lib.read(book.id), settings)
            reopened.go(0)
            assertEquals("#FFFFFF", reopened.style.color)
            val chosen = reopened.writing.group.pens.last()
            reopened.pick(chosen)
            reopened.go(1)
            assertEquals(chosen.style, reopened.style)
            reopened.writing.remove()
            reopened.writing.update(reopened.writing.group.pens.take(1))
            val next = lib.importBook(Book.create("单支笔", listOf(Sheet.blank(), Sheet.blank("blank.v1"))))
            val single = lib.edit(next, settings)
            single.startOnDarkPaper()
            assertEquals("#FFFFFF", single.style.color)
            single.use(Tool.Erase)
            single.use(single.previousPen)
            single.go(1)
            assertEquals("graphite.v1", single.style.color)
            instrument.targetContext.deleteSharedPreferences(settings)
        }
    }

    @Test fun thinShapeScale() = cache.stage { temp ->
        Library(temp.resolve("缩放")).use { lib ->
            val page = Sheet.blank("blank.v1")
            val thin = requireNotNull(page.shapeLayer(Tool.Rectangle.defaults.copy(width = 1f),
                Pt(300f, 300f), Pt(300.00003f, 450f)))
            val ed = lib.edit(lib.importBook(Book.create("矩形", listOf(page.adding(thin)))))
            ed.selection = setOf(thin.id)
            ed.transformSelected(Transform.around(Pt(299.5f,299.5f), scale = .1f))
            val stored = lib.read(ed.book.id).pages.single().layers.single()
            assertNotEquals(stored.data.dict("start").number("x"), stored.data.dict("end").number("x"))
            assertEquals(.1f, stored.data.float("lineWidth"), .00001f)
            assertFalse(stored.path.isEmpty)
            ed.book.validate()
            ed.rotatePage(90)
            val rotated = lib.read(ed.book.id)
            assertEquals(90, rotated.pages.single().rotation)
            assertFalse(rotated.pages.single().layers.single().path.isEmpty)
            rotated.validate()
            ed.undo()
            val shape = requireNotNull(page.shapeLayer(Tool.Rectangle.defaults.copy(width = 1f),
                Pt(4f, 300f), Pt(4.0000005f, 450f)))
            val copy = ObjectCopy(listOf(shape))
            ed.paste(copy.layers, shape.bounds.center + Pt(16f, 16f), copy.request(ed.page))
            assertEquals(2, ed.page.layers.size)
            lib.read(ed.book.id).validate()
            ed.undo()
        }
    }

    @Test fun trayAndContinuation() = cache.stage { temp ->
        Library(temp.resolve("分页")).use { lib ->
            val book = lib.importBook(Book.create("笔盒", listOf(Sheet.blank("grid.v1", dark = true))))
            val other = lib.importBook(Book.create("另一本", listOf(Sheet.blank("ruled.v1"))))
            val settings = "tray-" + book.id
            val ed = lib.edit(book, settings)
            val w = ed.writing
            val group = w.group
            ed.pick(group.pens.last())
            val pen = ed.style
            ed.use(Tool.Marker)
            ed.use(ed.writingPen)
            ed.configure(pen.copy(width = 2.5f))
            assertEquals(group.pens.first(), w.group.pens.first())
            val second = lib.edit(other, settings)
            second.pick(second.writing.group.pens.first())
            val reopened = lib.edit(lib.read(book.id), settings)
            assertEquals(group.pens.last().id, reopened.writing.current?.id)
            assertEquals(pen.color, reopened.style.color)
            assertEquals(2.5f, reopened.style.width, .001f)
            reopened.configure(pen)
            val page = reopened.page
            val view = Anchor(page.id, Pt(60f, 815f), 3f)
            reopened.arrange(ScrollMode.Horizontal, Spread.One)
            reopened.go(0, view)
            reopened.writing.option(Option.Continue, true)
            reopened.writing.option(Option.Swipe, true)
            fun line(vararg heights: Float) = reopened.finishStroke(heights.mapIndexed { i, y ->
                Sample(Pt(50f + 30f * i, y * page.height), .05 * i, null, null, null)
            }, pen, null)
            line(.59f, .59f)
            assertEquals(1, reopened.book.pages.size)
            val prior = reopened.page
            line(.2f, .6f, .3f)
            reopened.pullPage(prior)
            assertEquals(2, lib.read(book.id).pages.size)
            assertEquals(view, reopened.anchor)
            assertEquals(page.id, reopened.page.id)
            assertTrue(reopened.book.pages.last().dark)
            assertEquals(page.paper, reopened.book.pages.last().paper)
            assertTrue(reopened.book.pages.last().layers.isEmpty())
            line(.8f, .8f)
            assertEquals(2, reopened.book.pages.size)
            reopened.undo()
            reopened.undo()
            assertEquals(2, lib.read(book.id).pages.size)
            assertEquals(1, reopened.page.layers.size)
            reopened.undo()
            assertEquals(view, reopened.anchor)
            assertEquals(1, lib.read(book.id).pages.size)
            reopened.redo()
            reopened.redo()
            assertEquals(2, reopened.page.layers.size)
            reopened.go(1, view.copy(pageID = reopened.book.pages.last().id))
            reopened.writing.option(Option.Continue, false)
            line(.9f, .9f)
            assertEquals(2, reopened.book.pages.size)
            reopened.pullPage(reopened.page)
            assertEquals(3, lib.read(book.id).pages.size)
            assertEquals(0f, requireNotNull(reopened.anchor).point.x, .001f)
            reopened.undo()
            val manual = view.copy(point = Pt(180f, 230f), zoom = 2f)
            reopened.go(0, manual)
            reopened.add(requireNotNull(reopened.page.shapeLayer(Tool.Line.defaults, Pt(33f, 66f), Pt(72f, 66f))))
            reopened.go(1)
            reopened.undo()
            assertEquals(manual, reopened.anchor)
            reopened.use(Tool.Marker)
            reopened.use(Tool.Hand)
            assertEquals(Tool.Marker, lib.edit(lib.read(book.id), settings).previousPen)
            instrument.targetContext.deleteSharedPreferences(settings)
        }
        val offset = androidx.compose.ui.geometry.Offset(120f, 0f)
        val room = androidx.compose.ui.geometry.Offset(320f, 0f)
        val free = trayPosition(offset, room, TrayPlace(), 16f)
        assertNull(free.edge)
        assertTrue(free.vertical)
        val corner = trayPosition(androidx.compose.ui.geometry.Offset.Zero,
            androidx.compose.ui.geometry.Offset(320f, 640f), TrayPlace(), 16f)
        assertEquals(Edge.Left, corner.edge)
    }

    @Test fun consecutiveStrokesAtPageEnd(): Unit = cache.stage { temp ->
        Library(temp.resolve("连续书写")).use { lib ->
            val book = lib.importBook(Book.create("连续书写", listOf(Sheet.blank("blank.v1"))))
            val settings = "continuous-" + book.id
            val ed = lib.edit(book, settings)
            ed.writing.option(Option.Free, false)
            ed.finger(true)
            val context = instrument.targetContext
            val scale = 1f / context.resources.displayMetrics.density
            ed.go(0, Anchor(ed.page.id, ed.page.bounds.center, scale))
            val scope = MainScope()
            lateinit var canvas: InkView
            fun refresh() = canvas.show(ed.page, emptyMap(), ed.layout, ed.style, ed.positionKey,
                ed.selection, ed.finger, false, null, 0f, 0f, 0, 0, { error("意外打开链接") }, { false })
            instrument.runOnMainSync {
                canvas = InkView(context, ed, PenFeedback(context, scope))
                refresh()
                canvas.layout(0, 0, 700, 1500)
                fun line(y: Float) {
                    val start = android.os.SystemClock.uptimeMillis()
                    fun send(action: Int, elapsed: Long, x: Float) {
                        val event = MotionEvent.obtain(start, start + elapsed, action, x, y, 0)
                        canvas.onTouchEvent(event)
                        event.recycle()
                    }
                    send(MotionEvent.ACTION_DOWN, 0, 180f)
                    send(MotionEvent.ACTION_MOVE, 10, 290f)
                    send(MotionEvent.ACTION_UP, 20, 410f)
                }
                line(900f)
                line(960f)
                refresh()
                line(1020f)
                canvas.cancelGesture()
            }
            val pages = lib.read(book.id).pages
            assertEquals(2, pages.size)
            assertEquals(3, pages.first().layers.size)
            assertTrue(pages.last().layers.isEmpty())
            assertEquals(421f, requireNotNull(ed.anchor).point.y, .01f)
            repeat(4) { ed.undo() }
            instrument.runOnMainSync { refresh() }
            assertEquals(1, ed.book.pages.size)
            ed.redo()
            instrument.runOnMainSync { refresh() }
            assertEquals(2, ed.book.pages.size)
            assertEquals(421f, requireNotNull(ed.anchor).point.y, .01f)
            scope.cancel()
            instrument.targetContext.deleteSharedPreferences(settings)
        }
    }

    @Test fun wideArrowAndHold() {
        val page = Sheet.blank("blank.v1")
        val arrow = listOf(Pt(50f,200f), Pt(450f,200f), Pt(380f,235f), Pt(450f,200f), Pt(380f,165f))
        val fit = requireNotNull(recognize(arrow, 160f))
        assertTrue(fit.arrow)
        val layer = requireNotNull(fit.layer(page, "blue.v1", 48f))
        assertTrue(layer.data.dict("brush").number("width") <= 40.0)
        assertEquals(48f, layer.data.dict("brush").float("width") * layer.transform.scale, .001f)
        Book.create("箭头", listOf(page.adding(layer))).validate()
        assertNull(recognize(listOf(Pt.Zero, Pt(12f, 0f)), 24f))
        val corners = listOf(Pt.Zero, Pt(120f,0f), Pt(120f,60f), Pt(0f,60f), Pt.Zero)
        assertEquals(Tool.Rectangle, recognize(corners, 24f)?.tool)
        val circle = (0..60).map { Pt(60f, 0f).rotate((6 * it).radians) }
        assertEquals(Tool.Ellipse, recognize(circle, 24f)?.tool)
    }

    @Test fun continuousErase(): Unit = cache.stage { temp ->
        Library(temp.resolve("连续擦除")).use { lib ->
            val pen = Tool.Pen.defaults
            val strokes = List(40) { row ->
                val samples = List(41) { i ->
                    Sample(Pt(100f + 10 * i, 100f + row * 16), i * .01, null, null, null)
                }
                Pen.draw(samples, pen, true).stroke(samples, pen)
            }
            val locked = setOf(strokes[8].id)
            val sheet = Sheet.blank("blank.v1").copy(layers = strokes, locked = locked)
            val book = lib.importBook(Book.create("连续擦除", listOf(sheet)))
            val settings = "erase-" + book.id
            val ed = lib.edit(book, settings)
            val context = instrument.targetContext
            val scope = MainScope()
            ed.finger(true)
            ed.use(Tool.Erase)
            ed.go(0, Anchor(ed.page.id, ed.page.bounds.center, 1f / context.resources.displayMetrics.density))
            instrument.runOnMainSync {
                val canvas = InkView(context, ed, PenFeedback(context, scope))
                canvas.show(ed.page, emptyMap(), ed.layout, ed.style, ed.positionKey,
                    ed.selection, ed.finger, false, null, 0f, 0f, 0, 0, { error("意外打开链接") }, { false })
                canvas.layout(0, 0, 595, 842)
                val start = android.os.SystemClock.uptimeMillis()
                fun send(action: Int, i: Int) {
                    val event = MotionEvent.obtain(start, start + i * 5L, action,
                        240f + kotlin.math.abs(i % 24 - 12) * 6f, 80f + 4 * i, 0)
                    canvas.onTouchEvent(event)
                    event.recycle()
                }
                send(MotionEvent.ACTION_DOWN, 0)
                send(MotionEvent.ACTION_MOVE, 60)
                send(MotionEvent.ACTION_CANCEL, 60)
                assertEquals(40, ed.page.layers.size)
                send(MotionEvent.ACTION_DOWN, 0)
                val times = List(4) { block ->
                    val begin = System.nanoTime()
                    repeat(42) { send(MotionEvent.ACTION_MOVE, block * 42 + it + 1) }
                    (System.nanoTime() - begin) / 1000
                }
                android.util.Log.i("ContinuousErase", "每 42 次移动耗时（微秒） $times")
                send(MotionEvent.ACTION_UP, 168)
                assertTrue(times.toString(), times.last() < 200_000)
            }
            assertEquals(locked.single(), lib.read(book.id).pages.single().layers.single().id)
            ed.undo()
            assertEquals(strokes.map { it.id }, lib.read(book.id).pages.single().layers.map { it.id })
            ed.redo()
            assertEquals(locked, ed.page.locked)
            assertEquals(1, ed.page.layers.size)
            scope.cancel()
            context.deleteSharedPreferences(settings)
        }
    }

    @Test fun eraseAcrossGroups() {
        val pen = Tool.Pen.defaults.copy(width = 3f)
        val layers = List(130) { index ->
            val y = 20f + 6 * index
            val samples = listOf(Sample(Pt(50f, y), 0.0, null, null, null), Sample(Pt(200f, y), .1, null, null, null))
            Pen.draw(samples, pen, true).stroke(samples, pen)
        }
        val sheet = Sheet.blank("blank.v1").copy(layers = layers)
        val trail = EraserTrail(sheet, Tool.Erase.defaults.copy(width = 3f))
        val samples = listOf(63, 64, 128).mapIndexed { i, row ->
            Sample(Pt(120f, 20f + 6 * row), i * .05, null, null, null)
        }
        trail.update(samples.take(1))
        assertTrue(trail.erased(63))
        assertFalse(trail.erased(64))
        trail.update(samples)
        val expected = layers.filterIndexed { i, _ -> i !in 63..128 }
        assertEquals(expected, trail.finish(samples).layers)
        val preview = Bitmap.createBitmap(595, 842, Bitmap.Config.ARGB_8888)
        val canvas = android.graphics.Canvas(preview)
        val painter = PageDrawing()
        for (group in 0 until sheet.layerGroups) {
            val first = group * LAYERS_PER_GROUP
            painter.draw(canvas, sheet, PageAssets(), trail = trail, first = first,
                end = minOf(layers.size, first + LAYERS_PER_GROUP))
        }
        for (i in layers.indices) assertEquals(i in 63..128,
            preview.getPixel(120, 20 + 6 * i) == android.graphics.Color.WHITE)
        preview.recycle()
    }

    @Test fun pressAfterPause() {
        val down = Pt(1072f, 500f)
        fun press(sensitivity: Float = 20f) = PressEraser(down, 12f, sensitivity)
        val gate = press()
        assertFalse(gate.accepts(down, .01, .3f))
        assertFalse(gate.accepts(Pt(1074f, 501f), .12, .95f))
        assertFalse(gate.accepts(down, .35, .98f))
        assertTrue(gate.accepts(down, .5, .7f))
        val hard = press()
        assertFalse(hard.accepts(down, 0.0, 1f))
        assertFalse(hard.accepts(down, .3, .82f))
        assertFalse(hard.accepts(down, .5, .25f))
        assertFalse(hard.ready(.25f))
        assertTrue(hard.accepts(down, .75, .7f))
        val moving = press()
        assertFalse(moving.accepts(Pt(1132f, 500f), .12, .3f))
        assertFalse(moving.accepts(down, .4, .3f))
        assertFalse(moving.accepts(down, .5, .95f))
        assertFalse(moving.ready(.95f))
        val firstSuccess = listOf(85, 75, 66, 55, 46, 36, 25, 16, 6, 1, 1)
        for ((i, percent) in firstSuccess.withIndex()) {
            val sample = press(i * 10f)
            assertFalse(sample.accepts(down, .5, (percent - 1) / 100f))
            assertTrue(sample.accepts(down, .51, percent / 100f))
        }
        assertFalse(press(100f).accepts(down, .7, null))
    }

    @Test fun stationaryEraserCursor(): Unit = cache.stage { temp ->
        val devices = InputDevice.getDeviceIds().asSequence().mapNotNull(InputDevice::getDevice).filter {
            it.supportsSource(InputDevice.SOURCE_STYLUS) && it.getMotionRange(MotionEvent.AXIS_PRESSURE) != null
        }.toList()
        org.junit.Assume.assumeTrue("需要支持压力轴的手写笔设备", devices.isNotEmpty())
        val device = devices.first()
        Library(temp.resolve("压感")).use { lib ->
            val book = lib.importBook(Book.create("停笔", listOf(Sheet.blank())))
            val settings = "pressure-" + book.id
            val ed = lib.edit(book, settings)
            val context = instrument.targetContext
            val scope = MainScope()
            val activity = instrument.startActivitySync(Intent(context, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            val handler = Handler(Looper.getMainLooper())
            ed.go(0, Anchor(ed.page.id, ed.page.bounds.center, 5.7f / context.resources.displayMetrics.density))
            ed.configure(Tool.Erase.defaults.copy(width = 2.91f / MM_PER_POINT))
            val frame = Bitmap.createBitmap(101, 101, Bitmap.Config.ARGB_8888)
            val blue = Color.rgb(25, 136, 255)
            val pen = MotionEvent.PointerProperties().apply { id = 0; toolType = MotionEvent.TOOL_TYPE_STYLUS }
            val ready = CountDownLatch(1)
            lateinit var view: InkView
            var down = 0L
            var x = 0
            var y = 0
            fun send(action: Int, force: Float) = instrument.runOnMainSync {
                if (action == MotionEvent.ACTION_DOWN) down = SystemClock.uptimeMillis()
                val coords = MotionEvent.PointerCoords().also {
                    it.x = x.toFloat()
                    it.y = y.toFloat()
                    it.pressure = force
                }
                val event = MotionEvent.obtain(down, SystemClock.uptimeMillis(), action, 1,
                    arrayOf(pen), arrayOf(coords), 0, 0, 1f, 1f, device.id, 0, InputDevice.SOURCE_STYLUS, 0)
                if (action == MotionEvent.ACTION_HOVER_MOVE) {
                    view.dispatchGenericMotionEvent(event)
                    assertEquals(PointerIcon.getSystemIcon(activity, PointerIcon.TYPE_NULL), view.onResolvePointerIcon(event, 0))
                } else view.dispatchTouchEvent(event)
                event.recycle()
            }
            val region = Rect()
            fun checkFrame(visible: Boolean) {
                // 只复制窗口中的笔尖区域，不主动调用画布的 draw。
                val timeout = if (visible) down + 650 else SystemClock.uptimeMillis() + 200
                do {
                    val copied = CountDownLatch(1)
                    var status = -1
                    PixelCopy.request(activity.window, Rect(region), frame, { status = it; copied.countDown() }, handler)
                    assertTrue(copied.await(2, TimeUnit.SECONDS))
                    assertEquals(PixelCopy.SUCCESS, status)
                    fun mark(dx: Int, dy: Int): Boolean {
                        val c = frame.getPixel(50 + dx, 50 + dy)
                        return Color.blue(c) - Color.red(c) > 100
                    }
                    val radii = listOf(1 to 0, -1 to 0, 0 to 1, 0 to -1).map { (a, b) ->
                        (1..48).lastOrNull { mark(it * a, it * b) } ?: 0
                    }
                    val now = SystemClock.uptimeMillis()
                    check(now <= timeout) { "经过 ${now - down} 毫秒，蓝圈可见预期 $visible，四向半径 $radii" }
                    if (if (visible) radii.all { it in 21..28 } else radii.all { it == 0 }) {
                        android.util.Log.i("InkCursor", "停笔 ${now - down} 毫秒，四向半径 $radii")
                        return
                    }
                } while (true)
            }
            fun at(elapsed: Long) {
                val deadline = CountDownLatch(1)
                handler.postAtTime({ deadline.countDown() }, down + elapsed)
                assertTrue(deadline.await(3, TimeUnit.SECONDS))
            }
            instrument.runOnMainSync {
                view = InkView(activity, ed, PenFeedback(context, scope))
                view.show(ed.page, emptyMap(), ed.layout, ed.style, ed.positionKey,
                    ed.selection, false, false, null, 0f, 0f, blue, 0, { error("意外打开链接") }, { false })
                activity.addContentView(view, ViewGroup.LayoutParams(-1, -1))
                view.viewTreeObserver.registerFrameCommitCallback { ready.countDown() }
            }
            assertTrue(ready.await(5, TimeUnit.SECONDS))
            instrument.runOnMainSync {
                val pos = IntArray(2)
                view.getLocationInWindow(pos)
                x = view.width / 2 + 90
                y = view.height / 2 + 140
                region.set(0, 0, 101, 101)
                region.offset(pos[0] + x - 50, pos[1] + y - 50)
            }
            for (initial in listOf(.15f, .75f)) {
                send(MotionEvent.ACTION_DOWN, initial)
                at(100)
                if (initial < .5f) send(MotionEvent.ACTION_MOVE, .7f)
                at(400)
                checkFrame(false)
                at(500)
                checkFrame(true)
                send(MotionEvent.ACTION_UP, 0f)
                checkFrame(false)
            }
            for (tool in listOf(MotionEvent.TOOL_TYPE_STYLUS, MotionEvent.TOOL_TYPE_ERASER)) {
                pen.toolType = tool
                send(MotionEvent.ACTION_HOVER_MOVE, 0f)
                instrument.waitForIdleSync()
                checkFrame(false)
            }
            instrument.runOnMainSync {
                assertTrue(ed.page.layers.isEmpty())
                assertFalse(ed.canUndo)
                view.cancelGesture()
                activity.finish()
            }
            frame.recycle()
            scope.cancel()
            context.deleteSharedPreferences(settings)
        }
    }

    @Test fun pullToAppend() {
        val mode = ScrollMode.Vertical
        val remaining = Pt(0f, 300f)
        assertEquals(PagePull.Idle, mode.pagePull(Pt(0f, -300f), remaining, 2f))
        assertEquals(PagePull.Pulling, mode.pagePull(Pt(0f, -410f), remaining, 2f))
        assertEquals(PagePull.Ready, mode.pagePull(Pt(0f, -500f), remaining, 2f))
        assertEquals(PagePull.Idle, mode.pagePull(Pt(540f, -500f), remaining, 2f))
        assertEquals(PagePull.Idle, mode.pagePull(Pt(0f, -10f), Pt(0f, -500f), 2f))
        assertEquals(PagePull.Ready, ScrollMode.Horizontal.pagePull(Pt(-200f, 20f), Pt.Zero, 2f))
        assertEquals(PagePull.Ready, ScrollMode.Paged.pagePull(Pt(-200f, 20f), remaining, 2f))
    }

    @Test fun nativeInkAndExchange() = cache.stage { temp ->
        val input = fixture(temp, "Sample.ngexport")
        val store = temp.resolve("book")
        Library(store).use { lib ->
            val book = lib.importBook(Exchange.importBook(input, store))
            assertEquals(2, book.pages.size)
            assertEquals(listOf(Kind.Image, Kind.Ink, Kind.Text), book.pages.first().layers.map { it.kind })
            val layout = book.pages.first().layers.last().data.layout()
            assertEquals(26, layout.height)
            assertEquals(20, layout.getLineBaseline(0))
            assertEquals(148, book.pages.first().layers[1].data.array("outline").size)
            assertEquals(3, book.resources().size)
            assertEquals(125L, book.cues.single().dict("time").long("offsetMS"))
            assertNotEquals(book.id, lib.importBook(Exchange.importBook(input, store)).id)
            val samples = book.pages.first().layers[1].data.list("raw").map { raw ->
                Sample(raw.dict("point").point, raw.number("seconds"), raw.float("pressure"),
                    raw.float("altitude"), raw.float("azimuth"))
            }
            val pens = Tool.entries.filter { it.isPen }.map { pen ->
                val geometry = Pen.draw(samples, pen.defaults, true)
                assertFalse(geometry.path().isEmpty)
                geometry.stroke(samples, pen.defaults)
            }
            val page = book.pages.last()
            val plusInk = pens.fold(book) { current, stroke ->
                val sheet = current.pages.last()
                val updated = current.replace(sheet.copy(layers = sheet.layers + stroke)).copy(revision = current.revision + 1)
                lib.save(current, updated, PageRequest("addStroke", stroke.id, fields()), sheet.id, sheet.id)
                updated
            }
            lib.snapshot(plusInk, "书写")
            val latest = lib.read(book.id)
            assertEquals(plusInk.pages.last().layers.map { it.id }, latest.pages.last().layers.map { it.id })
            assertThrows(IllegalStateException::class.java) {
                lib.save(book, book.copy(revision = book.revision + 1), null, page.id, page.id)
            }
            val out = cache.resolve("roundtrip.ngexport")
            Exchange.export(latest, store, out)
            val copy = Exchange.importBook(out, temp.resolve("unpacked"))
            assertEquals(latest.resources(), copy.resources())
            assertEquals(latest.pages.last().record().plist, copy.pages.last().record().plist)
            Exchange.backup(lib, cache.resolve("roundtrip.ngbackup"))
            val damaged = temp.resolve("damaged.ngexport")
            damaged.writeBytes(input.readBytes().apply { this[lastIndex] = (last() + 1).toByte() })
            assertThrows(IllegalArgumentException::class.java) { lib.importBook(Exchange.importBook(damaged, store)) }
            assertEquals(2, lib.catalog().size)
        }
        val other = temp.resolve("restored")
        Exchange.restore(cache.resolve("roundtrip.ngbackup"), other)
        Library(other).use { lib ->
            val key = lib.catalog().single { it.revision > 0 }.id
            assertEquals(7, lib.version(lib.versions(key).single().id).pages.last().layers.size)
        }
    }

    @Test fun preservePdfAndPartialErase() = cache.stage { temp ->
        com.tom_roush.pdfbox.android.PDFBoxResourceLoader.init(instrument.targetContext)
        val dir = temp.resolve("library")
        val book = Exchange.importBook(fixture(temp, "Sample.ngexport"), dir)
        val pdf = cache.resolve("notebook.pdf")
        val source = book.pages.first().render(dir, book, 1200)
        val quarter = book.pages.first().let { it.remap(it.map.mapping.copy(rotation = (it.rotation + 90) % 360)) }
        book.withPages(book.pages + quarter.copy(meta = quarter.meta.update("id" to uuid()))).print(dir, listOf(0, 1, 2), pdf)
        val printed = pdf.copyTo(temp.resolve("print.pdf")).pdfBook(dir, "打印")
        assertEquals(3, printed.pages.size)
        val image = printed.pages.first().render(dir, printed, 1200)
        val rotated = printed.pages.last().render(dir, printed, 1200)
        assertEquals(image.height, rotated.width)
        var painted = 0
        var same = 0
        var turned = 0
        for (x in 0 until minOf(source.width, image.width) step 3) {
            for (y in 0 until minOf(source.height, image.height) step 3) {
                val pixel = source.getPixel(x, y)
                if (pixel == android.graphics.Color.WHITE) continue
                painted++
                fun similar(other: Int) = listOf(0, 8, 16).all {
                    kotlin.math.abs((pixel shr it and 255) - (other shr it and 255)) < 45
                }
                if (similar(image.getPixel(x, y))) same++
                if (similar(rotated.getPixel(rotated.width - y - 1, x))) turned++
            }
        }
        assertTrue("原稿和输出内容不一致 $painted/$same/$turned", painted > 50 && minOf(same, turned) > painted * .8)
        val samples = listOf(Sample(Pt(12f, 100f), 0.0, null, null, null),
            Sample(Pt(180f, 100f), .1, null, null, null))
        val pen = Tool.Pen.defaults.copy(width = 10f)
        val stroke = Pen.draw(samples, pen, true).stroke(samples, pen)
        val sheet = Sheet.blank("blank.v1", 200f, 200f).copy(layers = listOf(stroke))
        val points = listOf(Pt(100f, 80f), Pt(100f, 120f))
        val eraser = sweepPath(points, 20f)
        val trail = EraserTrail(sheet, Tool.Partial.defaults.copy(width = 20f))
        val moves = points.mapIndexed { i, p -> Sample(p, i * .1, null, null, null) }
        trail.update(moves.take(1))
        trail.update(moves)
        val changed = trail.finish(moves)
        val split = changed.layers.single()
        assertFalse(split.path.intersects(sweepPath(listOf(Pt(100f, 100f)), 6f)))
        assertTrue(split.path.intersects(sweepPath(listOf(Pt(30f, 100f)), 4f)))
        assertTrue(split.path.intersects(sweepPath(listOf(Pt(170f, 100f)), 4f)))
        assertTrue(sheet.erase(eraser, false).layers.isEmpty())
        assertEquals(sheet.layers, sheet.copy(locked = setOf(stroke.id)).erase(eraser, true).layers)
        val output = temp.resolve("fragment.ngexport")
        Exchange.export(Book.create("橡皮", listOf(changed)), dir, output)
        assertEquals(split.data.plist, Exchange.importBook(output, dir).pages.single().layers.single().data.plist)
    }

    @Test fun restoreSourceBackup() = cache.stage { temp ->
        val input = fixture(temp, "Sample.ngbackup")
        val destination = temp.resolve("restored")
        Exchange.restore(input, destination)
        Library(destination).use { lib ->
            val book = lib.read(lib.catalog().single().id)
            assertEquals("Sample", book.title)
            assertEquals(2, book.pages.size)
            assertEquals(3, book.resources().size)
            assertEquals("Tone", book.audio.single().text("name"))
            assertThrows(IllegalArgumentException::class.java) { Exchange.restore(input, destination) }
            assertEquals(book.revision, lib.read(book.id).revision)
        }
    }

    @Test fun interruptedRestoreIsNotALibrary() = cache.stage { temp ->
        val source = fixture(temp, "Sample.ngbackup")
        val storage = temp.resolve("libraries")
        val published = storage.resolve(uuid())
        Exchange.restore(source, published)
        val staging = storage.resolve(".restoring/ng-1860245")
        Library(staging).use { it.verifyIndex() }
        val previous = storage.resolve("ng-1820734")
        Library(previous).use { it.verifyIndex() }
        assertFalse(isLibraryName(staging.name))
        assertFalse(isLibraryName(previous.name))
        assertTrue(isLibraryName(published.name))
        assertTrue(isLibraryName("main"))
        Exchange.clearInterruptedRestores(storage)
        assertFalse(staging.exists())
        assertFalse(previous.exists())
        Library(published, verify = true).use { assertEquals("Sample", it.catalog().single().title) }
    }

    @Test fun erasedInkRestoresItsOriginalDepth() = cache.stage { temp ->
        for (implicit in listOf(true, false)) {
            val dir = temp.resolve("layers-$implicit")
            val output = temp.resolve("layers-$implicit.ngbackup")
            val strokes = listOf(40f, 100f, 160f).mapIndexed { i, y ->
                val line = listOf(Sample(Pt(12f, y), 0.0, null, null, null),
                    Sample(Pt(175f, 100f), .2, null, null, null))
                val pen = listOf(Tool.Pen, Tool.Ball, Tool.Pencil)[i].defaults
                Pen.draw(line, pen, true).stroke(line, pen)
            }
            val page = Sheet.blank("blank.v1", 200f, 200f).copy(layers = strokes, implicitOrder = implicit)
            val initial = Library(dir).use { lib ->
                val created = lib.importBook(Book.create("笔迹顺序", listOf(page)))
                if (implicit) {
                    assertTrue(lib.slots(page.id).isEmpty())
                    val original = lib.read(created.id)
                    val first = original.pages.single()
                    val lowest = first.layers.first()
                    val raised = first.copy(layers = first.layers.drop(1) + lowest, implicitOrder = false)
                    lib.save(original, original.replace(raised).copy(revision = 1), first.command("reorderLayer",
                        "target" to lowest.ref, "order" to first.layers.map { it.ref }, "move" to "front", target = lowest.id),
                        page.id, page.id)
                    repeat(2) { cycle ->
                        val undo = lib.replay(lib.read(created.id), false).book
                        assertEquals(first.record().plist, undo.pages.single().record().plist)
                        assertTrue(lib.slots(page.id).isEmpty())
                        if (cycle == 0) {
                            val redo = lib.replay(undo, true).book
                            assertEquals(raised.record().plist, redo.pages.single().record().plist)
                        }
                    }
                } else {
                    val last = strokes.last()
                    val moved = created.replace(page.copy(layers = listOf(last) + strokes.dropLast(1),
                        implicitOrder = false)).copy(revision = 1)
                    lib.save(created, moved, page.command("reorderLayer", "target" to last.ref,
                        "order" to strokes.map { it.ref }, "move" to "back", target = last.id), page.id, page.id)
                }
                val book = lib.read(created.id)
                val original = book.pages.single()
                val turned = original.remap(Mapping(original.crop, 90))
                val rotated = book.replace(turned).copy(revision = book.revision + 1)
                lib.save(book, rotated, original.command("rotatePage", "clockwise" to true), page.id, page.id)
                val middle = turned.layers[1]
                val hit = middle.transform(middle.data.list("raw").first().dict("point").point)
                val erased = turned.erase(sweepPath(listOf(hit), 16f), false)
                assertEquals(turned.layers.filterNot { it.id == middle.id }, erased.layers)
                lib.save(rotated, rotated.replace(erased).copy(revision = rotated.revision + 1),
                    turned.command("eraseStrokes", "ids" to listOf(middle.id)), page.id, page.id)
                assertEquals(if (implicit) 0 else 3, lib.slots(page.id).size)
                Exchange.backup(lib, output)
                book
            }
            val restored = temp.resolve("restored-$implicit")
            Exchange.restore(output, restored)
            Library(restored).use { lib ->
                val target = initial.pages.single().layers.map { it.id }
                repeat(2) {
                    val rotated = lib.replay(lib.read(initial.id), false).book
                    assertEquals(target, rotated.pages.single().layers.map { it.id })
                    assertEquals(target, lib.read(initial.id).pages.single().layers.map { it.id })
                    val original = lib.replay(rotated, false).book
                    assertEquals(initial.pages.single().record().plist, original.pages.single().record().plist)
                    val turned = lib.replay(original, true).book
                    assertEquals(90, turned.pages.single().rotation)
                    val removed = lib.replay(turned, true).book
                    assertEquals(target - target[1], removed.pages.single().layers.map { it.id })
                }
                val remaining = lib.read(initial.id)
                val sheet = remaining.pages.single()
                val first = sheet.layers.first()
                val colored = sheet.copy(layers = listOf(first.recolor("#1166AA")) + sheet.layers.drop(1))
                lib.save(remaining, remaining.replace(colored).copy(revision = remaining.revision + 1),
                    sheet.command("recolorObjects", "refs" to listOf(first.ref), "color" to "#1166AA"), page.id, page.id)
                lib.replay(lib.read(initial.id), false)
                for (clear in listOf(false, true)) {
                    if (clear) repeat(2) {
                        val previous = lib.read(initial.id)
                        val live = previous.pages.single()
                        val removed = live.layers.first()
                        val hit = removed.transform(removed.data.list("raw").first().dict("point").point)
                        val result = live.erase(sweepPath(listOf(hit), 16f), false)
                        assertEquals(live.layers.drop(1), result.layers)
                        lib.save(previous, previous.replace(result).copy(revision = previous.revision + 1),
                            live.command("eraseStrokes", "ids" to listOf(removed.id)), page.id, page.id)
                    }
                    val beforeWriting = lib.read(initial.id)
                    val line = listOf(Sample(Pt(20f, 10f), 0.0, null, null, null),
                        Sample(Pt(100f, 180f), .1, null, null, null))
                    val ink = Pen.draw(line, Tool.Pen.defaults, true).stroke(line, Tool.Pen.defaults)
                    val written = beforeWriting.replace(beforeWriting.pages.single().adding(ink))
                    lib.save(beforeWriting, written.copy(revision = beforeWriting.revision + 1),
                        PageRequest("addStroke", ink.id, fields()), page.id, page.id)
                    repeat(if (clear) 4 else 2) { lib.replay(lib.read(initial.id), false) }
                    assertEquals(target, lib.read(initial.id).pages.single().layers.map { it.id })
                    val original = lib.replay(lib.read(initial.id), false).book
                    assertEquals(initial.pages.single().record().plist, original.pages.single().record().plist)
                    repeat(2) { lib.replay(lib.read(initial.id), true) }
                }
            }
        }
    }

    @Test fun insertAfterErasingAndUndoRotation() = cache.stage { temp ->
        for (paste in listOf(false, true)) {
            val dir = temp.resolve("图层-$paste")
            Library(dir).use { lib ->
                val ed = lib.edit(lib.importBook(Book.create("书写", listOf(Sheet.blank("blank.v1")))))
                for (y in listOf(100f, 200f, 300f)) {
                    val line = listOf(Sample(Pt(85f, y), 0.0, null, null, null),
                        Sample(Pt(355f, y), .2, null, null, null))
                    ed.add(Pen.draw(line, Tool.Pen.defaults, true).stroke(line, Tool.Pen.defaults))
                }
                val original = ed.page
                ed.rotatePage(90)
                val middle = ed.page.layers[1]
                val hit = middle.transform(middle.data.list("raw").first().dict("point").point)
                val style = Tool.Erase.defaults
                ed.erase(ed.page.erase(sweepPath(listOf(hit), 16f), false),
                    listOf(Sample(hit, 0.0, null, null, null)), style)
                assertEquals(2, ed.page.layers.size)
                if (paste) {
                    lib.copyObjects(ed.page.id, ed.page.layers.take(1))
                    val copy = checkNotNull(lib.copiedObjects())
                    ed.paste(copy.layers, ed.page.bounds.center, copy.request(ed.page))
                    val inverse = lib.db.query("SELECT detail FROM operations WHERE doc=? AND command='pasteInk'",
                        ed.book.id) { getBlob(0).fields().dict("inverse") }.single()
                    assertEquals(listOf(ed.page.layers.last().id), inverse.dict("removeStrokes").strings("ids"))
                    assertTrue(lib.slots(original.id).isEmpty())
                } else ed.add(ed.page.textBox("中间笔迹"))
                val inserted = ed.page
                val reopened = lib.edit(lib.read(ed.book.id))
                repeat(2) {
                    reopened.undo()
                    assertTrue(lib.slots(original.id).isEmpty())
                    reopened.undo()
                    assertEquals(original.layers.map { it.id }, reopened.page.layers.map { it.id })
                    reopened.undo()
                    assertEquals(original.record().plist, reopened.page.record().plist)
                    repeat(3) { reopened.redo() }
                    assertEquals(inserted.record().plist, reopened.page.record().plist)
                    assertEquals(inserted.implicitOrder, reopened.page.implicitOrder)
                }
            }
        }
    }

    @Test fun draftChecksOriginalTextAndMapping() = cache.stage { temp ->
        Library(temp.resolve("课堂")).use { lib ->
            val page = Sheet.blank("ruled.v1")
            val original = page.textBox("原来的笔记")
            val book = lib.importBook(Book.create("摘录", listOf(page.adding(original))))
            fun draft(text: String) = TextEdit(book.pages.first(), original.bounds.center, original).apply {
                body.value = body.value.edit(text)
                format.value = format.value.copy(underline = true)
            }.draft(book.id).binary().fields()
            fun submit(editor: Editor) {
                val edit = checkNotNull(editor.text)
                val box = edit.composeText(edit.body.value, edit.format.value, editor.page, edit.width.floatValue)
                editor.finishText(checkNotNull(box))
            }
            val first = draft("草稿中的文字")
            val next = lib.edit(lib.read(book.id))
            next.restoreText(draft("另一窗口的新文字"))
            assertFalse(checkNotNull(next.text).conflict)
            submit(next)
            assertEquals(original.id, next.page.layers.single().id)
            val current = lib.edit(lib.read(book.id))
            current.restoreText(first)
            val retained = checkNotNull(current.text)
            assertTrue(retained.conflict)
            assertNull(retained.previous)
            val reopened = lib.edit(lib.read(book.id))
            reopened.restoreText(retained.draft(book.id).binary().fields())
            assertTrue(checkNotNull(reopened.text).conflict)
            submit(reopened)
            val saved = lib.read(book.id).pages.single().layers
            assertEquals(listOf("另一窗口的新文字", "草稿中的文字"), saved.map { it.data.text("text") })
            assertTrue(saved.all { it.data.list("styleRuns").single().dict("style").flag("underline") })
            assertNotEquals(saved.first().id, saved.last().id)
            reopened.undo()
            reopened.undo()
            reopened.restoreText(first)
            assertFalse(checkNotNull(reopened.text).conflict)
            reopened.text = null
            reopened.lock(setOf(original.id), true)
            reopened.restoreText(first)
            assertTrue(checkNotNull(reopened.text).conflict)
            reopened.text = null
            reopened.undo()
            val fresh = TextEdit(reopened.page, Pt(25f, 36f)).apply {
                body.value = body.value.edit("新文字")
            }.draft(book.id)
            reopened.rotatePage(90)
            reopened.restoreText(fresh)
            assertTrue(checkNotNull(reopened.text).conflict)
            assertEquals("新文字", checkNotNull(reopened.text).body.value.value)
            lib.verifyIndex()
        }
    }

    @Test fun imageImportAndImmediateEditing() = cache.stage { temp ->
        val image = temp.resolve("教材.png")
        val bitmap = Bitmap.createBitmap(850, 1100, Bitmap.Config.ARGB_8888)
        image.outputStream().use { assertTrue(bitmap.compress(Bitmap.CompressFormat.PNG, 100, it)) }
        bitmap.recycle()
        val dir = temp.resolve("资料库")
        Library(dir).use { lib ->
            val ed = lib.edit(lib.importBook(image.imageBook(dir, "教材")))
            assertEquals(ed.page.implicitOrder, lib.read(ed.book.id).pages.single().implicitOrder)
            ed.add(ed.page.textBox("注释"))
            ed.add(ed.page.textBox("图解"))
            val line = listOf(Sample(Pt(50f, 90f), 0.0, null, null, null),
                Sample(Pt(145f, 130f), .1, null, null, null))
            ed.add(Pen.draw(line, Tool.Pencil.defaults, true).stroke(line, Tool.Pencil.defaults))
            val original = ed.page
            ed.rotatePage(90)
            ed.selection = setOf(ed.page.layers.first { it.kind == Kind.Text }.id)
            ed.deleteSelected()
            val reopened = lib.edit(lib.read(ed.book.id))
            assertEquals(ed.page.record().plist, reopened.page.record().plist)
            repeat(2) {
                reopened.undo()
                assertEquals(original.layers.map { it.id }, reopened.page.layers.map { it.id })
                reopened.undo()
                assertEquals(original.record().plist, reopened.page.record().plist)
                reopened.redo()
                reopened.redo()
                assertEquals(ed.page.record().plist, reopened.page.record().plist)
            }
        }
    }

    @Test fun deletedPageRetainsAudioAndNavigationInBackup() = cache.stage { temp ->
        val origin = temp.resolve("原始资料库")
        val output = cache.resolve("deleted-page.ngbackup")
        val visible = cache.resolve("visible-page.ngexport")
        Exchange.restore(fixture(temp, "Sample.ngbackup"), origin)
        val before = Library(origin).use { lib ->
            val book = lib.read(lib.catalog().single().id)
            val first = book.pages.first().id
            val heading = fields("id" to uuid(), "title" to "第一章", "pageID" to first, "depth" to 0)
            val meta = book.meta.update("coverPageID" to first, "contents" to
                fields("headings" to listOf(heading), "sources" to emptyList<String>()))
            val indexed = book.copy(meta = meta, revision = book.revision + 1)
            lib.save(book, indexed, null, first, first)
            assertEquals(first, indexed.cues.single().text("page"))
            val next = indexed.withPages(indexed.pages.drop(1)).copy(revision = indexed.revision + 1)
            lib.save(indexed, next, PageRequest("deletePages", first, fields("_0" to listOf(first)), "deletePages"),
                first, next.pages.single().id)
            val deleted = lib.read(book.id)
            assertEquals(indexed.cues.single().plist, deleted.cues.single().plist)
            assertEquals(meta.plist, deleted.meta.plist)
            assertTrue(deleted.visibleCues.isEmpty())
            val copy = deleted.duplicate()
            copy.validate()
            assertTrue(copy.cues.isEmpty() && "coverPageID" !in copy.meta)
            lib.snapshot(deleted, "剩余页面")
            assertTrue(lib.version(lib.versions(book.id).single().id).cues.isEmpty())
            Exchange.export(deleted, origin, visible)
            Exchange.backup(lib, output)
            indexed
        }
        val exported = Exchange.importBook(visible, temp.resolve("可见页面"))
        assertEquals(1, exported.pages.size)
        assertTrue(exported.cues.isEmpty() && "coverPageID" !in exported.meta)
        assertTrue(exported.meta.dict("contents").list("headings").isEmpty())
        val other = temp.resolve("恢复的资料库")
        Exchange.restore(output, other)
        Library(other).use { lib ->
            val reopened = lib.read(before.id)
            assertEquals(before.cues.single().plist, reopened.cues.single().plist)
            val undo = lib.replay(reopened, false).book.presented()
            assertEquals(before.meta.plist, undo.meta.plist)
            assertEquals(before.cues.single().plist, undo.visibleCues.single().plist)
            assertTrue(lib.replay(lib.read(before.id), true).book.visibleCues.isEmpty())
        }
    }

    @Test fun paperAndPlaceholderCoverDuringTransfer() = cache.stage { temp ->
        Library(temp.resolve("跨笔记移动")).use { lib ->
            val page = Sheet.blank("grid.v1")
            val source = lib.importBook(Book.create("原笔记", listOf(page)))
            val destination = lib.importBook(Book.create("接收笔记", listOf(Sheet.blank("blank.v1"))))
            val empty = lib.transfer(source, setOf(page.id), destination.id).book
            val placeholder = empty.pages.single().id
            val covered = empty.copy(meta = empty.meta.update("coverPageID" to placeholder), revision = empty.revision + 1)
            lib.save(empty, covered, null, placeholder, placeholder)
            val received = lib.read(destination.id)
            val (ruled, request) = received.pages.last().changePaper(Ruling(Paper.Ruled))
            lib.save(received, received.replace(ruled).copy(revision = received.revision + 1), request, page.id, page.id)
            assertEquals("ruled.v1", lib.read(destination.id).pages.last().paper)
            val reverted = lib.replay(lib.read(destination.id), false).book
            assertEquals("grid.v1", reverted.pages.last().paper)
            val returned = lib.replay(lib.read(source.id), false).book
            assertEquals(source.document().plist, returned.document().plist)
            assertEquals(destination.document().plist, lib.read(destination.id).document().plist)
            val again = lib.replay(returned, true).book
            assertEquals(placeholder, again.meta.text("coverPageID"))
            val reapplied = lib.replay(lib.read(destination.id), true).book
            assertEquals("ruled.v1", reapplied.pages.last().paper)
            lib.verifyIndex()
        }
    }

    @Test fun nativeUndoAcrossBackups() = cache.stage { temp ->
        val origin = temp.resolve("原始备份")
        val backup = cache.resolve("erased.ngbackup")
        Exchange.restore(fixture(temp, "Sample.ngbackup"), origin)
        val original = Library(origin).use { lib ->
            val book = lib.read(lib.catalog().single().id)
            assertEquals(History(true, false), lib.history(book.id))
            val page = book.pages.first()
            val ink = page.layers.single { it.kind == Kind.Ink }
            val point = ink.data.list("raw").first().dict("point").point
            val erased = page.erase(sweepPath(listOf(point), 64f), false)
            assertEquals(page.layers.size - 1, erased.layers.size)
            val next = book.replace(erased).copy(revision = book.revision + 1)
            lib.save(book, next, page.command("eraseStrokes", "ids" to listOf(ink.id)), page.id, page.id)
            assertEquals("eraseStrokes", lib.db.query("SELECT command FROM operations WHERE revision=7") { getText(0) }.single())
            Exchange.backup(lib, backup)
            book
        }
        val android = temp.resolve("安卓编辑")
        Exchange.restore(backup, android)
        val intermediate = cache.resolve("undone.ngbackup")
        Library(android).use { lib ->
            val restored = lib.replay(lib.read(original.id), false)
            assertEquals(History(true, true), restored.history)
            assertEquals(original.pages.map { it.record().plist }, restored.book.pages.map { it.record().plist })
            assertEquals(original.cues.map { it.plist }, restored.book.cues.map { it.plist })
            repeat(6) { lib.replay(lib.read(original.id), false) }
            assertEquals(History(false, true), lib.history(original.id))
            val empty = lib.read(original.id)
            assertTrue(empty.pages.single().layers.isEmpty() && empty.audio.isEmpty() && empty.cues.isEmpty())
            Exchange.backup(lib, intermediate)
        }
        val other = temp.resolve("另一台设备")
        Exchange.restore(intermediate, other)
        Library(other).use { lib ->
            repeat(6) { lib.replay(lib.read(original.id), true) }
            val full = lib.read(original.id)
            assertEquals(original.document().plist, full.document().plist)
            assertEquals(original.pages.map { it.record().plist }, full.pages.map { it.record().plist })
            assertEquals(original.audio.map { it.plist }, full.audio.map { it.plist })
            assertEquals(original.cues.map { it.plist }, full.cues.map { it.plist })
            val erase = lib.replay(full, true)
            assertEquals(History(true, false), erase.history)
            assertTrue(erase.book.pages.first().layers.none { it.kind == Kind.Ink })
            val undo = lib.replay(erase.book, false).book
            val page = undo.pages.first()
            val turned = page.remap(Mapping(page.crop, (page.rotation + 90) % 360))
            val updated = undo.replace(turned).copy(revision = undo.revision + 1)
            lib.save(undo, updated, page.command("rotatePage", "clockwise" to true), page.id, page.id)
            assertEquals(History(true, false), lib.history(undo.id))
            val previous = lib.replay(lib.read(undo.id), false).book
            assertEquals(page.record().plist, previous.pages.first().record().plist)
            assertEquals(turned.record().plist, lib.replay(previous, true).book.pages.first().record().plist)
        }
    }

    @Test fun transferAndUndoFromEitherBook() = cache.stage { temp ->
        val origin = temp.resolve("资料库")
        val backup = cache.resolve("transferred.ngbackup")
        Exchange.restore(fixture(temp, "Sample.ngbackup"), origin)
        val (source, target) = Library(origin).use { lib ->
            val source = lib.read(lib.catalog().single().id)
            val target = lib.importBook(Book.create("接收", listOf(Sheet.blank("grid.v1"))))
            val first = source.pages.first()
            val other = lib.transfer(source, setOf(first.id), target.id)
            assertEquals(1, other.book.pages.size)
            assertTrue(other.book.cues.isEmpty())
            val receipt = lib.read(target.id)
            assertEquals(first.id, receipt.pages.last().id)
            assertEquals(source.pdf(first), receipt.pdf(receipt.pages.last()))
            assertEquals(first.layers.map { it.data.plist }, receipt.pages.last().layers.map { it.data.plist })
            assertEquals(source.audio.single().dict("resource").plist, receipt.audio.single().dict("resource").plist)
            assertNotEquals(source.audio.single().id, receipt.audio.single().id)
            assertEquals(receipt.audio.single().id, receipt.cues.single().dict("time").text("clip"))
            Exchange.backup(lib, backup)
            source to target
        }
        val imported = temp.resolve("重新打开")
        Exchange.restore(backup, imported)
        Library(imported).use { lib ->
            val back = lib.replay(lib.read(target.id), false).book
            assertEquals(target.document().plist, back.document().plist)
            assertTrue(back.audio.isEmpty() && back.cues.isEmpty())
            assertEquals(source.cues.map { it.plist }, lib.read(source.id).cues.map { it.plist })
            assertEquals(source.document().plist, lib.read(source.id).document().plist)
            val forward = lib.replay(lib.read(source.id), true).book
            assertEquals(1, forward.pages.size)
            val all = lib.transfer(forward, setOf(forward.pages.single().id), target.id)
            assertEquals("blank.v1", all.book.pages.single().paper)
            assertEquals(3, lib.read(target.id).pages.size)
            val undo = lib.replay(lib.read(target.id), false).book
            assertEquals(2, undo.pages.size)
            val original = lib.replay(lib.read(source.id), false).book
            assertEquals(source.pages.map { it.record().plist }, original.pages.map { it.record().plist })
            val page = original.pages.first()
            val edited = original.replace(page.remap(Mapping(page.crop, (page.rotation + 90) % 360)))
            lib.save(original, edited.copy(revision = original.revision + 1),
                page.command("rotatePage", "clockwise" to true), page.id, page.id)
            assertFalse(lib.history(target.id).redo)
            assertFalse(lib.history(source.id).redo)
            lib.verifyIndex()
        }
    }

    @Test fun transferWithLaterCopiesAndHeadings() = cache.stage { temp ->
        val dir = temp.resolve("资料库")
        val backup = cache.resolve("nested-transfer.ngbackup")
        Exchange.restore(fixture(temp, "Sample.ngbackup"), dir)
        val (source, target) = Library(dir).use { lib ->
            val source = lib.read(lib.catalog().single().id)
            val target = lib.importBook(Book.create("摘录", listOf(Sheet.blank("grid.v1"))))
            val first = source.pages.first().id
            val from = lib.edit(lib.transfer(source, setOf(first), target.id).book)
            val destination = lib.edit(lib.read(target.id))
            destination.duplicatePages(setOf(first))
            assertEquals(2, destination.book.visibleCues.size)
            val ids = destination.book.visibleCues.map { it.id }.toSet()
            val paired = lib.db.query("SELECT detail FROM operations WHERE command='transferPages'") {
                getBlob(0).fields().dict("inverse").dict("transfer").dict("_0")
                    .list("sounds").single().list("cues").map { cue -> cue.id }.toSet()
            }
            assertEquals(listOf(ids, ids), paired)
            from.insertPdf(outlinedPdf(temp).pdfBook(dir, "课堂笔记"))
            assertEquals("手写笔和纸张", from.book.presented().meta.dict("contents").list("headings").last().text("title"))
            val edited = from.book to destination.book
            from.undo()
            destination.undo()
            destination.undo()
            val returned = lib.read(source.id)
            assertEquals(source.visibleCues.map { it.plist }, returned.visibleCues.map { it.plist })
            assertEquals(ids, returned.cues.map { it.id }.toSet())
            assertTrue(returned.cues.all { it.dict("time").text("clip") == source.audio.single().id })
            val moves = lib.db.query("""SELECT forward FROM redo_stack JOIN operations ON operation=operations.id
                WHERE command='transferPages'""") {
                getBlob(0).fields().dict("effect").dict("transfer").dict("_0")
                    .list("sounds").single().list("cues").map { cue -> cue.id }.toSet()
            }
            assertEquals(listOf(ids, ids), moves)
            assertTrue(lib.read(target.id).audio.isEmpty())
            Exchange.backup(lib, backup)
            edited
        }
        val restored = temp.resolve("恢复后的资料库")
        Exchange.restore(backup, restored)
        Library(restored).use { lib ->
            repeat(2) {
                lib.replay(lib.read(source.id), true)
                val right = lib.replay(lib.read(target.id), true).book
                val left = lib.replay(lib.read(source.id), true).book
                assertEquals(source.presented().document().plist, left.presented().document().plist)
                assertEquals(target.visibleCues.map { it.plist }, right.visibleCues.map { it.plist })
                lib.replay(left, false)
                lib.replay(right, false)
                lib.replay(lib.read(source.id), false)
                lib.verifyIndex()
            }
        }
    }

    @Test fun copiedCuesFollowChainedTransfers() = cache.stage { temp ->
        val dir = temp.resolve("移动与复制")
        Exchange.restore(fixture(temp, "Sample.ngbackup"), dir)
        Library(dir).use { lib ->
            val a = lib.read(lib.catalog().single().id)
            val b = lib.importBook(Book.create("乙", listOf(Sheet.blank("blank.v1")))).id
            val c = lib.importBook(Book.create("丙", listOf(Sheet.blank("blank.v1")))).id
            val selected = setOf(a.pages.first().id)
            lib.transfer(a, selected, b)
            lib.transfer(lib.read(b), selected, c)
            val last = lib.edit(lib.read(c))
            last.duplicatePages(selected)
            val before = last.book.visibleCues.map { it.id }.toSet()
            assertEquals(2, before.size)
            val links = lib.db.query("SELECT detail FROM operations WHERE command='transferPages'") {
                getBlob(0).fields().dict("inverse").dict("transfer").dict("_0")
                    .list("sounds").single().list("cues").map { cue -> cue.id }.toSet()
            }
            assertEquals(List(4) { before }, links)
            repeat(2) {
                lib.replay(lib.read(c), false)
                lib.replay(lib.read(b), false)
                val original = lib.replay(lib.read(a.id), false).book
                assertEquals(before, original.cues.map { it.id }.toSet())
                assertEquals(a.visibleCues.single().id, original.visibleCues.single().id)
                assertTrue(lib.read(b).audio.isEmpty() && lib.read(c).audio.isEmpty())
                lib.replay(lib.read(b), true)
                lib.replay(lib.read(c), true)
                val restored = lib.replay(lib.read(c), true).book
                assertEquals(before, restored.visibleCues.map { it.id }.toSet())
                assertEquals(last.book.pages.map { it.record().plist }, restored.pages.map { it.record().plist })
                lib.verifyIndex()
            }
        }
    }

    private fun outlinedPdf(dir: File): File {
        com.tom_roush.pdfbox.android.PDFBoxResourceLoader.init(instrument.targetContext)
        val original = dir.resolve("selection.pdf")
        PDDocument().use { pdf ->
            val page = PDPage()
            pdf.addPage(page)
            val outline = PDDocumentOutline()
            pdf.documentCatalog.documentOutline = outline
            outline.addLast(PDOutlineItem().apply {
                title = "手写笔和纸张"
                setDestination(page)
            })
            PDPageContentStream(pdf, page).use {
                it.beginText()
                it.setFont(PDType1Font.HELVETICA, 32f)
                it.newLineAtOffset(112f, 510f)
                it.showText("NoteGoose on Android")
                it.newLineAtOffset(0f, -56f)
                it.showText("Pencil and paper")
                it.endText()
            }
            pdf.save(original)
        }
        return original
    }

    @Test fun pdfPassageSurvivesRotation() = cache.stage { temp ->
        val original = outlinedPdf(cache)
        val book = original.copyTo(temp.resolve("阅读.pdf")).pdfBook(temp, "原文")
        val page = book.pages.first()
        val heading = book.meta.dict("contents").list("headings").single()
        assertEquals(page.id, heading.text("pageID"))
        assertEquals("手写笔和纸张", heading.text("title"))
        val rotated = page.remap(Mapping(BoxPt(20f, 100f, page.width - 80f, page.height - 200f), 90))
        val passage = original.renderer().use { pdf ->
            pdf.openPage(0).use { src ->
                val area = src.toPage(rotated).box(src.searchText("NoteGoose").single().bounds.first())
                val single = requireNotNull(src.passage(rotated, TextRange(rotated.id, area.center, area.center)))
                assertEquals("NoteGoose", single.text)
                assertTrue(single.boxes.single().contains(area.center))
                val end = src.toPage(rotated).box(src.searchText("paper").single().bounds.first())
                requireNotNull(src.passage(rotated, TextRange(rotated.id, area.center, end.center)))
            }
        }
        assertTrue(passage.text.contains("Android") && passage.text.contains("Pencil"))
        assertTrue(passage.boxes.size >= 2)
        val file = cache.resolve("marked.ngexport")
        Exchange.export(book.replace(rotated.copy(layers = listOf(passage.highlight("#88DDFF")))), temp, file)
        val reopened = Exchange.importBook(file, temp.resolve("再次打开"))
        assertEquals(heading.plist, reopened.meta.dict("contents").list("headings").single().plist)
        val layer = reopened.pages.single().layers.single()
        assertEquals(passage.text, layer.data.text("highlightedText"))
        assertEquals(passage.boxes.size - 1, layer.data.array("additionalContours").size)
        assertEquals(book.resources(), reopened.resources())
    }

    @Test fun cropFullPagePhoto() = cache.stage { temp ->
        val image = temp.resolve("长图.png")
        val bitmap = Bitmap.createBitmap(1080, 2400, Bitmap.Config.ARGB_8888)
        image.outputStream().use { assertTrue(bitmap.compress(Bitmap.CompressFormat.PNG, 100, it)) }
        bitmap.recycle()
        val book = image.imageBook(temp, "长图")
        val page = book.pages.single()
        val from = page.map.mapping
        val left = 26f / 100 * page.width
        val right = left + 74f / 100 * page.width
        val crop = boxOf(from.source(Pt(left, 0f)), from.source(Pt(right, page.height)))
        val cut = page.remap(Mapping(crop, 0))
        assertEquals(page.layers.single().data.dict("frame").number("width"),
            cut.layers.single().data.dict("frame").number("width"), 0.0)
        val restored = cut.remap(cut.original)
        for (key in listOf("x", "y", "width", "height")) {
            assertEquals(page.layers.single().data.dict("frame").number(key),
                restored.layers.single().data.dict("frame").number(key), 1e-8)
        }
        book.replace(cut).validate()
        book.replace(restored).validate()
        Unit
    }

    @Test fun rotateLineAtPaperEdge() {
        val line = Layer(Kind.Shape, fields("id" to uuid(), "kind" to "line", "lineWidth" to 3.0,
            "color" to "#123456", "start" to Pt(1.5f, 700f).record(), "end" to Pt(1.5f, 800f).record()))
        val page = Sheet.blank("blank.v1").copy(layers = listOf(line))
        var turn = page
        for (angle in listOf(90, 180, 270, 0)) {
            turn = turn.remap(Mapping(page.crop, angle))
            val item = turn.layers.single().data
            for (key in listOf("start", "end")) {
                val p = item.dict(key)
                assertTrue(p.number("x") in 1.5 - 1e-8..turn.width - 1.5 + 1e-8)
                assertTrue(p.number("y") in 1.5 - 1e-8..turn.height - 1.5 + 1e-8)
            }
            Book.create("页面边缘", listOf(turn)).validate()
        }
        assertEquals(line.data.plist, turn.layers.single().data.plist)
    }

    @Test fun retainedCropAndManifest() = cache.stage { temp ->
        val page = Sheet.blank("grid.v1")
        val smaller = page.remap(Mapping(BoxPt(30f, 20f, 450f, 600f), 90))
        assertEquals(page.crop, smaller.meta.optional("retainedCrop")?.box)
        val note = Book.create("裁剪范围", listOf(smaller))
        val header = fields("document" to note.document(), "revision" to 0, "version" to 8)
        assertThrows(IllegalArgumentException::class.java) { Exchange.snapshot(header, listOf(smaller.record())) }
        val file = temp.resolve("裁剪范围.ngexport")
        Exchange.export(note, temp, file)
        val read = Exchange.importBook(file, temp).pages.single()
        assertEquals(page.crop, read.retained)
        assertEquals(smaller.crop, read.crop)
        assertEquals(page.crop, read.remap(read.original).crop)
        val outside = read.copy(meta = read.meta.update("retainedCrop" to smaller.crop.record()))
        assertThrows(IllegalArgumentException::class.java) { note.replace(outside).validate() }
        Unit
    }

    @Test fun originalAudioContainers() = cache.stage { temp ->
        val book = Exchange.importBook(fixture(temp, "Sample.ngexport"), temp)
        val wav = temp.media("audio", book.audio.single().dict("resource").text("hash"))
        assertEquals(AudioMetadata("wav", 500L), wav.inspectAudio())
        for ((format, encoder) in listOf("aiff" to "pcm_s16be", "caf" to "pcm_s16le",
            "m4a" to "aac", "aac" to "aac")) {
            val file = temp.resolve("音频.$format")
            val session = FFmpegKit.executeWithArguments(arrayOf("-v", "error", "-nostdin", "-i",
                wav.absolutePath, "-ar", "44100", "-c:a", encoder, file.absolutePath))
            assertTrue(session.output, ReturnCode.isSuccess(session.returnCode))
            val meta = file.inspectAudio()
            assertEquals(format, meta.container)
            if (format == "aac") assertTrue(meta.durationMS in 500..550)
            else assertEquals(500L, meta.durationMS)
            if (format == "aiff" || format == "caf") {
                val wave = temp.resolve("$format.wav")
                file.decodeWave(wave)
                assertEquals(AudioMetadata("wav", 500L), wave.inspectAudio())
            }
        }
    }

    @Test fun rejectMismatchedResources() = cache.stage { temp ->
        val dir = temp.resolve("原件")
        val book = Exchange.importBook(fixture(temp, "Sample.ngexport"), dir)
        val page = book.pages.first()
        val bad = page.copy(layers = page.layers.map {
            if (it.kind != Kind.Image) it else {
                val media = it.data.dict("resource")
                it.update("resource" to media.update("pixelWidth" to 2 * media.int("pixelWidth"),
                    "pixelHeight" to 2 * media.int("pixelHeight")))
            }
        })
        val file = temp.resolve("尺寸不符.ngexport")
        val other = temp.resolve("目标")
        Exchange.export(book.replace(bad), dir, file)
        assertThrows(IllegalArgumentException::class.java) { Exchange.importBook(file, other) }
        assertTrue(other.listFiles().orEmpty().isEmpty())
        val pdf = book.pages.first { it.pdfIndex != null }
        Exchange.export(book.replace(pdf.copy(meta = pdf.meta.update("sourceIndex" to 2026))), dir, file)
        assertThrows(IllegalArgumentException::class.java) { Exchange.importBook(file, other) }
        assertTrue(other.listFiles().orEmpty().isEmpty())
        val audio = book.audio.single()
        val source = audio.dict("resource")
        val wav = dir.media("audio", source.text("hash"))
        val renamed = wav.copyTo(temp.resolve("录音.mp3"))
        assertEquals(source.plist, renamed.clip(dir, "录音").dict("resource").plist)
        for (wrong in listOf(source.update("durationMS" to source.long("durationMS") + 1),
            source.update("container" to "mp3"))) {
            Exchange.export(book.copy(audio = listOf(audio.update("resource" to wrong))), dir, file)
            assertThrows(IllegalArgumentException::class.java) { Exchange.importBook(file, other) }
            assertTrue(other.listFiles().orEmpty().isEmpty())
        }
    }

    @Test fun preserveStylesAndPhotoGeometry() = cache.stage { temp ->
        val dir = temp.resolve("library")
        val sheet = Sheet.blank("ruled.v1", 1080f, 2424f)
        val bitmap = sheet.render(dir, Book.create("横线", listOf(sheet)), 2424)
        val image = temp.resolve("横线.webp")
        image.outputStream().use { assertTrue(bitmap.compress(Bitmap.CompressFormat.WEBP_LOSSLESS, 100, it)) }
        bitmap.recycle()
        val book = image.imageBook(dir, "图片")
        val page = book.pages.single()
        val source = page.layers.single().data.dict("resource")
        assertEquals(1080, source.int("pixelWidth"))
        assertEquals(2424, source.int("pixelHeight"))
        val media = dir.media("image", source.text("hash"))
        ImageDecoder.decodeBitmap(ImageDecoder.createSource(media)) { decoder, info, _ ->
            assertEquals("image/png", info.mimeType)
            decoder.setTargetSize(1, 1)
        }.recycle()
        val rotated = page.remap(Mapping(page.crop, 90))
        val layer = rotated.layers.single()
        val moved = layer.transform(Transform.around(layer.bounds.center, .326f, 16.radians), rotated.visibleBounds)
        for (obj in listOf(page.layers.single(), layer, moved)) {
            val frame = obj.data.dict("frame")
            assertEquals(frame.number("width") * 2424 / 1080, frame.number("height"), 1e-10)
        }
        val text = "甲🪿乙\n"
        val first = fields("pointSize" to 16, "fontName" to "Roboto-Bold", "underline" to true)
        val second = fields("pointSize" to 20, "fontName" to "Roboto-Regular", "rgba" to 0x36aa11ffL)
        val old = Layer(Kind.Text, fields("id" to uuid(), "layoutVersion" to 4, "text" to text,
            "frame" to BoxPt(15f, 30f, 120f, 40f).record(), "originalLayoutWidth" to 240.0,
            "styleRuns" to listOf(fields("length" to 3, "style" to first), fields("length" to 2, "style" to second))))
        val edit = TextEdit(rotated, Pt.Zero, old)
        val body = TextBody(old.data)
        val format = TextFormat.from(old.data)
        assertSame(old, edit.composeText(body, format, rotated, 120f))
        val revised = checkNotNull(edit.composeText(body.edit("甲🐧乙丙\n"), format, rotated, 120f))
        assertEquals("甲🐧乙丙\n", revised.data.text("text"))
        assertEquals(240.0, revised.data.number("originalLayoutWidth"), 1e-10)
        assertEquals(listOf(3, 3), revised.data.list("styleRuns").map { it.int("length") })
        assertEquals(second.plist, revised.data.list("styleRuns").last().dict("style").plist)
        assertNull(edit.composeText(body.edit("文字\n".repeat(200)), format, rotated, 120f))
        val updated = book.replace(rotated.copy(layers = listOf(moved, revised)))
        val exported = cache.resolve("pictures.ngexport")
        Exchange.export(updated, dir, exported)
        val reopened = Exchange.importBook(exported, temp.resolve("received"))
        assertEquals(updated.pages.single().record().plist, reopened.pages.single().record().plist)
    }

    @Test fun keptElementsOutliveSource() = cache.stage { temp ->
        val dir = temp.resolve("资料库")
        val backup = temp.resolve("元素.ngbackup")
        val page = Library(dir).use { lib ->
            val book = lib.importBook(Exchange.importBook(fixture(temp, "Sample.ngexport"), dir))
            val page = book.pages.first()
            lib.storeElement("图文", page.layers)
            lib.copyObjects(page.id, page.layers)
            assertEquals(page.layers.map { it.id }, requireNotNull(lib.copiedObjects()).layers.map { it.id })
            lib.copyObjects(page.id, page.layers.filter { it.kind == Kind.Ink })
            val item = lib.catalog().single()
            lib.trash(item)
            lib.purge(item)
            assertEquals(book.resources().filter { it.first == "image" }.toSet(), lib.assets())
            Exchange.backup(lib, backup)
            page
        }
        val restored = temp.resolve("恢复")
        Exchange.restore(backup, restored)
        Library(restored).use { lib ->
            val element = lib.elements().single()
            assertEquals("图文", element.name)
            val layers = lib.objects(element)
            assertEquals(page.layers.map { it.data.plist }, layers.map { it.data.plist })
            assertEquals(page.layers[1].id, requireNotNull(lib.copiedObjects()).layers.single().id)
            val preview = layers.preview()
            preview.render(restored, Book.create("元素", listOf(preview)), 196).recycle()
        }
    }

    @Test fun backupIndexAndPurge() = cache.stage { temp ->
        val dir = temp.resolve("library")
        Library(dir).use { lib ->
            val book = lib.importBook(Exchange.importBook(fixture(temp, "Sample.ngexport"), dir))
            val second = lib.importBook(book)
            lib.snapshot(book, "导入时")
            val version = lib.versions(book.id).single()
            val item = lib.catalog().single { it.id == second.id }
            lib.trash(item)
            lib.purge(item)
            assertEquals(book.resources(), lib.assets())
            assertEquals(book.resources(), lib.version(version.id).resources())
            for ((kind, hash) in book.resources()) assertEquals(hash, dir.media(kind, hash).sha())
            lib.db.exec("UPDATE notebook_versions SET pageCount=pageCount+1 WHERE id=?", version.id)
            assertThrows(IllegalArgumentException::class.java) { lib.version(version.id) }
            lib.db.exec("UPDATE notebook_versions SET pageCount=pageCount-1 WHERE id=?", version.id)
            lib.db.exec("DELETE FROM version_assets WHERE version=?", version.id)
            assertThrows(IllegalArgumentException::class.java) { lib.version(version.id) }
            lib.db.exec("DELETE FROM notebook_versions WHERE id=?", version.id)
            lib.db.exec("DELETE FROM stroke_order")
            val backup = temp.resolve("missing.ngbackup")
            Exchange.backup(lib, backup)
            val target = temp.resolve("corrupt")
            assertThrows(IllegalArgumentException::class.java) { Exchange.restore(backup, target) }
            assertFalse(target.exists())
            lib.db.exec("INSERT INTO stroke_order(stroke) SELECT id FROM strokes")
            lib.verifyIndex()
            val remaining = lib.catalog().single()
            lib.trash(remaining)
            lib.purge(remaining)
            assertTrue(lib.assets().isEmpty())
            for ((kind, hash) in book.resources()) assertFalse(dir.media(kind, hash).exists())
            Exchange.backup(lib, temp.resolve("empty.ngbackup"))
            Exchange.restore(temp.resolve("empty.ngbackup"), temp.resolve("valid"))
        }
    }
}
