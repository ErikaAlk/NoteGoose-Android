package click.erikaalk.notegoose

import android.accessibilityservice.AccessibilityServiceInfo
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assume.assumeTrue
import org.junit.Test
import android.app.UiAutomation
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Color
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.view.InputDevice
import android.view.MotionEvent
import android.view.ViewGroup
import android.view.ViewTreeObserver
import androidx.core.view.descendants
import java.util.concurrent.CountDownLatch
import java.util.concurrent.FutureTask
import java.util.concurrent.TimeUnit

/** 在只读模拟器的空白测试纸上画横线，再用指定的手写笔压力序列穿过横线。 */
class StylusProbe {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val options = InstrumentationRegistry.getArguments()
    private lateinit var ui: UiAutomation
    private val device: InputDevice by lazy {
        InputDevice.getDeviceIds().asSequence().mapNotNull(InputDevice::getDevice).first {
            it.supportsSource(InputDevice.SOURCE_STYLUS) && it.getMotionRange(MotionEvent.AXIS_PRESSURE) != null
        }
    }
    private val pen = MotionEvent.PointerProperties().apply { id = 0; toolType = MotionEvent.TOOL_TYPE_STYLUS }

    private fun editor() {
        val root = checkNotNull(ui.rootInActiveWindow)
        check(root.packageName == "com.onyx.galaxy.note" &&
            root.findAccessibilityNodeInfosByViewId("com.onyx.galaxy.note:id/editor_view").any { it.isVisibleToUser })
    }

    private fun report(message: String) = instrumentation.sendStatus(0, Bundle().apply { putString("stream", message + "\n") })

    private inner class Contact(private val canvas: InkView? = null) {
        val down = SystemClock.uptimeMillis()
        var jitter = 0L
        fun point(ms: Int, x: Int, y: Int, pressure: Float, action: Int = MotionEvent.ACTION_MOVE) {
            // 按实际时间发送采样，兼容使用系统时钟和使用事件时间的识别器。
            val due = down + ms
            val remaining = due - SystemClock.uptimeMillis()
            if (remaining > 0) SystemClock.sleep(remaining)
            val now = SystemClock.uptimeMillis()
            jitter = maxOf(jitter, now - due)
            val coords = MotionEvent.PointerCoords().also {
                it.x = x.toFloat()
                it.y = y.toFloat()
                it.pressure = pressure
                it.size = .02f
            }
            val event = MotionEvent.obtain(down, now, action, 1, arrayOf(pen), arrayOf(coords),
                0, 0, 1f, 1f, device.id, 0, InputDevice.SOURCE_STYLUS, 0)
            if (canvas == null) check(ui.injectInputEvent(event, action == MotionEvent.ACTION_UP))
            else instrumentation.runOnMainSync { check(canvas.dispatchTouchEvent(event)) }
            event.recycle()
        }
    }

    @Test fun cursor() {
        assumeTrue("仅限临时模拟器新建速记", options.getString("paper") == "quick")
        require(Build.HARDWARE.startsWith("ranchu"))
        ui = instrumentation.getUiAutomation(UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES)
        val app = instrumentation.targetContext
        val activity = instrumentation.startActivitySync(Intent(app, MainActivity::class.java)
            .setAction("android.intent.action.CREATE_NOTE").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        val ready = CountDownLatch(1)
        lateinit var canvas: InkView
        instrumentation.runOnMainSync {
            val root = activity.window.decorView as ViewGroup
            root.viewTreeObserver.addOnPreDrawListener(object : ViewTreeObserver.OnPreDrawListener {
                override fun onPreDraw(): Boolean {
                    val view = root.descendants.filterIsInstance<InkView>().firstOrNull() ?: return true
                    if (!view.hasWindowFocus() || view.width == 0) return true
                    canvas = view
                    root.viewTreeObserver.removeOnPreDrawListener(this)
                    ready.countDown()
                    return true
                }
            })
            root.invalidate()
        }
        check(ready.await(8, TimeUnit.SECONDS))
        instrumentation.waitForIdleSync()
        val location = IntArray(2)
        instrumentation.runOnMainSync { canvas.getLocationOnScreen(location) }
        val x = canvas.width / 2
        val y = canvas.height / 2
        fun blue(): Int {
            val frame = checkNotNull(ui.takeScreenshot())
            var count = 0
            for (i in -25..25) for (j in -25..25) {
                val pixel = frame.getPixel(location[0] + x + i, location[1] + y + j)
                if (Color.blue(pixel) - Color.red(pixel) > 100) count++
            }
            frame.recycle()
            return count
        }
        check(blue() == 0)
        val stroke = Contact(canvas)
        stroke.point(0, x, y, .15f, MotionEvent.ACTION_DOWN)
        stroke.point(100, x, y, .70f)
        var pixels = 0
        while (pixels < 10 && SystemClock.uptimeMillis() - stroke.down < 1200) pixels = blue()
        val elapsed = SystemClock.uptimeMillis() - stroke.down
        stroke.point(elapsed.toInt(), x, y, 0f, MotionEvent.ACTION_UP)
        report("原地显示蓝圈 $elapsed 毫秒，蓝色像素 $pixels")
        check(pixels >= 10 && elapsed >= 500)
        val released = SystemClock.uptimeMillis()
        while (blue() != 0) check(SystemClock.uptimeMillis() - released < 1000)
    }

    private fun ring(x: Int, y: Int, down: Long, duration: Int): String {
        // 圆圈横跨笔尖两侧。只计入移动前已经取得的画面，时间包含显示和截图延迟。
        var previous = 0L
        val pixels = IntArray(41 * 41)
        while (SystemClock.uptimeMillis() < down + duration) {
            val start = SystemClock.uptimeMillis() - down
            val image = checkNotNull(ui.takeScreenshot())
            val end = SystemClock.uptimeMillis() - down
            image.getPixels(pixels, 0, 41, x - 20, y - 20, 41, 41)
            image.recycle()
            if (end >= duration) break
            fun marks(range: IntRange) = (13..27).count { row ->
                range.any { col -> Color.red(pixels[row * 41 + col]) < 210 }
            }
            if (marks(1..12) >= 6 && marks(28..39) >= 6) return "$previous..$end"
            previous = start
        }
        return "未测到"
    }

    private fun sample(x: Int, y: Int, ready: (Int, Int) -> Boolean): Pair<Int, Int> {
        val deadline = SystemClock.uptimeMillis() + 2000
        do {
            val image: Bitmap = checkNotNull(ui.takeScreenshot())
            check(image.width == 1080 && image.height == 2424)
            val pixels = IntArray(111 * 121)
            image.getPixels(pixels, 0, 111, x - 55, y - 10, 111, 121)
            image.recycle()
            var horizontal = 0
            var vertical = 0
            for (i in pixels.indices) {
                if (Color.red(pixels[i]) >= 175) continue
                val dx = kotlin.math.abs(i % 111 - 55)
                val dy = kotlin.math.abs(i / 111 - 60)
                if (dx > 15 && dy < 8) horizontal++
                if (dx < 9 && dy > 12) vertical++
            }
            if (ready(horizontal, vertical)) return horizontal to vertical
            check(SystemClock.uptimeMillis() < deadline) { "未观察到有效变化，横线 $horizontal 纵线 $vertical" }
        } while (true)
    }

    @Test fun measure() {
        assumeTrue("仅限指定空白测试页的手动测量", options.containsKey("cases"))
        require(Build.HARDWARE.startsWith("ranchu") && options.getString("paper") == "blank")
        ui = instrumentation.getUiAutomation(UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES)
        ui.serviceInfo = ui.serviceInfo.apply { flags = flags or AccessibilityServiceInfo.FLAG_REPORT_VIEW_IDS }
        editor()
        val offset = options.getString("offset", "0").toInt()
        val cases = requireNotNull(options.getString("cases")).split(',')
        require(offset >= 0 && offset + cases.size <= 80)
        report("设备 ${device.name}，格号/停留毫秒/起压百分比/峰值百分比/保持毫秒/横移像素/渐增毫秒/移动压力百分比/时差毫秒/横线前后像素/纵线像素/结果/静止圆圈毫秒")
        cases.forEachIndexed { index, spec ->
            val args = spec.split(':').map(String::toInt)
            require(args.size == 7)
            val (pause, low, high, hold, shift) = args
            val ramp = args[5]
            val drag = args[6]
            require(pause in 0..2000 && hold in 0..1500 && ramp in 0..1000 && shift in 0..45)
            require(listOf(low, high, drag).all { it in 1..100 })
            val slot = offset + index
            val x = 110 + slot % 8 * 122
            val y = 955 + slot / 8 * 132
            editor()
            check(sample(x, y) { _, _ -> true } == (0 to 0)) { "测试格 $slot 已有笔迹" }
            val line = Contact()
            line.point(0, x - 45, y + 50, .28f, MotionEvent.ACTION_DOWN)
            for (i in 1..10) line.point(i * 8, x - 45 + 9 * i, y + 50, .28f)
            line.point(88, x + 45, y + 50, 0f, MotionEvent.ACTION_UP)
            val before = sample(x, y) { h, v -> h > 22 && v == 0 }.first
            val stroke = Contact()
            val peak = pause + ramp
            val travel = peak + hold
            val first = if (pause + ramp == 0) high else low
            stroke.point(0, x - shift, y, first / 100f, MotionEvent.ACTION_DOWN)
            val watch = if (options.getString("ring") == "1")
                FutureTask { ring(x, y, stroke.down, travel) }.also { Thread(it).start() } else null
            for (t in 8 until pause step 8)
                stroke.point(t, x - shift + shift * t / pause, y, low / 100f)
            for (t in 0 until ramp step 8)
                stroke.point(pause + t, x, y, (low + (high - low) * t.toFloat() / ramp) / 100f)
            if (peak > 0) stroke.point(peak, x, y, high / 100f)
            for (t in 8..hold step 8) stroke.point(peak + t, x, y, high / 100f)
            for (i in 1..20) stroke.point(travel + i * 6, x, y + i * 5, drag / 100f)
            stroke.point(travel + 128, x, y + 100, 0f, MotionEvent.ACTION_UP)
            val onset = watch?.get() ?: "未采样"
            val (h, v) = sample(x, y) { a, b -> a < before / 4 && b < 10 || a > before / 2 && b > 20 }
            val result = when {
                h < before / 4 && v < 10 -> "擦除"
                h >= before * .8 && v > 20 -> "书写"
                else -> "待复核"
            }
            report("$slot $spec ${stroke.jitter} $before $h $v $result $onset")
        }
        report("完成 ${cases.size} 次探测")
    }
}
