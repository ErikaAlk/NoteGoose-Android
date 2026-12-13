package click.erikaalk.notegoose

import android.content.ClipData
import android.content.ClipboardManager
import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import click.erikaalk.coloroskit.CoText
import click.erikaalk.coloroskit.components.*
import click.erikaalk.coloroskit.tokens.CoTokens
import kotlin.math.*

@Composable
internal fun ToolsPanel(desk: Desk, ed: Editor, close: () -> Unit) {
    var section by remember { mutableIntStateOf(0) }
    MenuContent {
        CoSegmentedButton(listOf("工具", "笔刷", "选项"), section, { section = it }, Modifier.fillMaxWidth(), tiny = true)
        if (section == 1 && ed.favorites.isNotEmpty()) {
            Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                for (preset in ed.favorites) {
                    CoChip("${preset.tool.title} · ${millimeters(preset.width)}", ed.style == preset, {
                        ed.writing.choose(null)
                        ed.use(preset.tool)
                        ed.configure(preset)
                        close()
                    }, leading = { Dot(preset.color) })
                }
            }
        }
        val groups = when (section) {
            1 -> listOf(Tool.entries.filter { it.isPen })
            0 -> listOf(
                listOf(Tool.Erase, Tool.Partial, Tool.Lasso, Tool.Text, Tool.Image),
                listOf(Tool.Line, Tool.Rectangle, Tool.Ellipse, Tool.Ruler, Tool.Hand))
            else -> emptyList()
        }
        for (tools in groups) {
            Chips {
                for (tool in tools) Command(tool.title, tool.icon, ed.tool == tool) {
                    val same = ed.tool == tool
                    ed.use(tool)
                    when {
                        tool == Tool.Image -> { ed.imagePosition = ed.anchor?.point ?: ed.page.bounds.center; close() }
                        same && (tool.isPen || tool.isEraser || tool.shape != null) -> desk.panel = Panel.Style
                        else -> close()
                    }
                }
            }
        }
        Chips {
            if (section == 0 && ed.page.pdfIndex != null) Command("选择文字", Symbol.Excerpt, ed.tool == Tool.Excerpt) {
                ed.use(Tool.Excerpt)
                close()
            }
            if (section == 1 && (ed.tool.isPen || ed.tool.isEraser || ed.tool.shape != null))
                Command("笔刷设置", Symbol.Tools) { desk.panel = Panel.Style }
            if (section != 2) return@Chips
            Command("收藏的元素", Symbol.Star) { desk.showElements() }
            if (desk.clipboard.isNotEmpty()) {
                Command("粘贴", Symbol.Copy) {
                    desk.paste(ed)
                    close()
                }
                Command("清空剪贴板", Symbol.Trash) {
                    close()
                    desk.confirm = Confirm("清空笔记剪贴板", "清空后，已复制的内容将无法再次粘贴。", "清空", true,
                        desk::clearClipboard)
                }
            }
            Command("图层", Symbol.Layers) { desk.panel = Panel.Layers }
        }
        if (section == 2) {
            RowOption("手指书写", ed.finger) { desk.writingSettings(finger = it) }
            RowOption("书写放大镜", ed.magnifier) { desk.writingSettings(magnifier = it) }
            for (option in listOf(Option.Shape, Option.Force, Option.DoublePen))
                RowOption(option.title, option in ed.writing.options) { ed.writing.option(option, it) }
        }
    }
}

@Composable
internal fun PassagePanel(ed: Editor, close: () -> Unit) {
    val context = LocalContext.current
    val selection = requireNotNull(ed.passage)
    val marker = ed.style(Tool.Marker)
    var choosing by remember { mutableStateOf(false) }
    fun highlight(color: String) {
        require(selection.page == ed.page.id)
        ed.configure(marker.copy(color = color))
        ed.add(selection.highlight(color), selection)
        close()
    }
    BackHandler(choosing) { choosing = false }
    if (choosing) MenuContent {
        ColorPicker(marker.color, ed, back = { choosing = false }, choose = ::highlight)
    } else Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = CoTokens.FloatingToolbar.backgroundInset)) {
        MenuAction("复制文字") {
            context.getSystemService(ClipboardManager::class.java)
                .setPrimaryClip(ClipData.newPlainText("PDF 文字", selection.text))
            close()
        }
        MenuAction("标注") { highlight(marker.color) }
        MenuAction("颜色") { choosing = true }
        MenuAction("取消", click = close)
    }
}

@Composable
internal fun Dot(color: String) {
    val border = CoTokens.Color.label3.current
    Canvas(Modifier.size(18.dp)) {
        drawCircle(border)
        drawCircle(Color(inkColor(color)), radius = size.minDimension / 2 - 1.dp.toPx())
    }
}

@Composable
internal fun ColorPicker(selected: String, editor: Editor? = null, back: (() -> Unit)? = null, choose: (String) -> Unit) {
    var custom by remember { mutableStateOf(false) }
    var hex by remember(selected, custom) { mutableStateOf("#%06X".format(inkColor(selected) and 0xffffff)) }
    if (custom && editor != null) DisposableEffect(editor) {
        editor.colorInput = true
        onDispose { editor.colorInput = false }
    }
    BackHandler(custom) { custom = false }
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically) {
        if (back != null) MenuAction("返回", click = back)
        Row(Modifier.weight(1f).horizontalScroll(rememberScrollState()),
            horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            for ((key, title) in palette) {
                CoChipTab(title, selected == key, { choose(key); custom = false }, iconOnly = true, icon = { Dot(key) })
            }
        }
        CoChip(if (custom) "取消" else "自定义", custom, { custom = !custom }, large = false, leading = { Dot(selected) })
    }
    if (custom) {
        val valid = hex.matches(Regex("#[0-9a-fA-F]{6}"))
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
            CoTextField(hex, { hex = it.trim() }, Modifier.weight(1f), label = "颜色代码",
                error = if (valid) null else "请输入 # 和六位十六进制色值")
            CoButton("应用", { choose(hex.uppercase()); custom = false }, size = CoButtonSize.Small, enabled = valid)
        }
        if (valid) {
            val color = inkColor(hex)
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Dot(hex)
                CoText("颜色预览")
            }
            for ((label, shift) in listOf("红色" to 16, "绿色" to 8, "蓝色" to 0)) {
                val channel = color ushr shift and 255
                RangeControl(label, channel.toFloat(), 0f, 255f, 1f) {
                    val rgb = (color and (255 shl shift).inv()) or (it.roundToInt() shl shift)
                    hex = "#%06X".format(rgb and 0xffffff)
                }
            }
        }
    }
}

internal const val MM_PER_POINT = 25.4f / 72f
internal fun millimeters(points: Float) = "%.2f 毫米".format(points * MM_PER_POINT)

@Composable
private fun WidthControl(style: BrushStyle, preview: ((Float?) -> Unit)? = null, change: (BrushStyle) -> Unit) {
    val eraser = style.tool.isEraser
    val minimum = if (eraser) .71f else .18f
    val maximum = if (eraser) 33.86f else 14.11f
    val value = style.width * MM_PER_POINT
    fun adjust(mm: Float) {
        val rounded = (mm * 100).roundToInt() / 100f
        change(style.copy(width = rounded.coerceIn(minimum, maximum) / MM_PER_POINT))
    }
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        CoChipTab("减小 0.01 毫米", false, { adjust(value - .01f) }, iconOnly = true,
            icon = { Mark(Symbol.Prev, it) }, enabled = value > minimum)
        Box(Modifier.weight(1f)) {
            RangeControl(if (eraser) "直径" else "粗细", value, minimum, maximum, .01f, " 毫米",
                preview = preview, update = ::adjust)
        }
        CoChipTab("增大 0.01 毫米", false, { adjust(value + .01f) }, iconOnly = true,
            icon = { Mark(Symbol.Next, it) }, enabled = value < maximum)
    }
}

@Composable
internal fun PenOrganizer(desk: Desk, ed: Editor, close: () -> Unit) {
    val w = ed.writing
    val group = w.group
    val pens = group.pens
    val current = w.current?.takeIf { it.style.tool == ed.previousPen }
    fun move(index: Int, to: Int) {
        if (index == to || to !in pens.indices) return
        w.update(pens.toMutableList().apply { add(to, removeAt(index)) })
    }
    MenuContent("整理笔盒", close) {
        Chips {
            for (item in w.groups) CoChip(item.title, item == group, {
                ed.pick(w.switch(item))
                close()
            })
        }
        Chips {
            Command("复制分组", Symbol.Copy) {
                desk.prompt = Prompt("分组名称", "${group.title}副本") { ed.pick(w.duplicate(it)) }
            }
            Command("重命名", Symbol.Text) {
                desk.prompt = Prompt("分组名称", group.title) { w.update(pens, it) }
            }
            Command("移除分组", Symbol.Trash, enabled = w.groups.size > 1) {
                desk.confirm = Confirm("移除${group.title}", "组内的笔将一同移除，已写下的笔迹会保留。", "移除", true) {
                    ed.pick(w.remove())
                }
            }
        }
        for ((index, pen) in pens.withIndex()) key(pen.id) {
            var target by remember { mutableStateOf<Int?>(null) }
            Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
                Box(Modifier.size(CoTokens.FloatingToolbar.height).semantics { contentDescription = "拖动排序" }
                    .pointerInput(pens) {
                        var shift = 0f
                        detectDragGestures(onDragStart = { shift = 0f }, onDragCancel = { target = null },
                            onDragEnd = { target?.let { move(index, it) }; target = null }) { change, delta ->
                            change.consume()
                            shift += delta.y
                            target = (index + (shift / size.height).roundToInt()).coerceIn(pens.indices)
                        }
                    }, contentAlignment = Alignment.Center) { Mark(Symbol.Grip) }
                CoChip(target?.let { "移至第${it + 1}位" } ?: "${pen.style.tool.title} ${millimeters(pen.style.width)}",
                    pen == current, { ed.pick(pen); close() }, Modifier.weight(1f), leading = { Dot(pen.style.color) })
                CoChipTab("上移", false, { move(index, index - 1) }, enabled = index > 0,
                    iconOnly = true, icon = { Mark(Symbol.Prev, it) })
                CoChipTab("下移", false, { move(index, index + 1) }, enabled = index < pens.lastIndex,
                    iconOnly = true, icon = { Mark(Symbol.Next, it) })
            }
        }
        Chips {
            Command(if (current == null) "加入当前笔" else "复制当前笔", Symbol.Add) {
                val copy = PenSlot(uuid(), current?.style ?: ed.style(ed.previousPen))
                w.update(pens + copy)
                ed.pick(copy)
            }
            if (current != null) Command("移除当前笔", Symbol.Trash, enabled = pens.size > 1) {
                desk.confirm = Confirm("移除当前笔", "此笔的设置将从笔盒中移除，已写下的笔迹会保留。", "移除", true) {
                    w.update(pens - current)
                    ed.pick(w.group.pens.first())
                }
            }
        }
    }
}

@Composable
internal fun NumericWidth(ed: Editor, back: () -> Unit) {
    val style = ed.style
    val range = if (style.tool.isEraser) .71f..33.86f else .18f..14.11f
    var input by remember { mutableStateOf("%.2f".format(java.util.Locale.ROOT, style.width * MM_PER_POINT)) }
    val value = input.toFloatOrNull()?.takeIf { it in range && input.matches(Regex("[0-9]+([.][0-9]{1,2})?")) }
    MenuContent("输入毫米数", back, textAction("应用", value != null) {
        ed.configure(style.copy(width = requireNotNull(value) / MM_PER_POINT))
        back()
    }) {
        CoTextField(input, { input = it.trim() }, Modifier.fillMaxWidth(), label = "毫米",
            error = if (value == null) "请输入 ${range.start} 至 ${range.endInclusive}，最多两位小数" else null)
    }
}

@Composable
internal fun QuickStyle(desk: Desk, ed: Editor) {
    val style = ed.style
    val tool = style.tool
    MenuContent {
        if (tool.isEraser) {
            CoSegmentedButton(listOf("整笔橡皮", "局部橡皮"), if (tool == Tool.Erase) 0 else 1,
                { ed.use(if (it == 0) Tool.Erase else Tool.Partial); desk.panel = null }, Modifier.fillMaxWidth(), tiny = true)
            val w = ed.writing
            for (option in listOf(Option.Return, Option.Pressure))
                RowOption(option.title, option in w.options) { w.option(option, it) }
            if (Option.Pressure in w.options)
                RangeControl("压感灵敏度", w.sensitivity, 0f, 100f, 10f, "%", preview = {}, update = w::sensitivity)
        } else ColorPicker(style.color, ed) {
            ed.configure(style.copy(color = it))
            desk.panel = null
        }
        var preview by remember(style) { mutableStateOf<Float?>(null) }
        if (tool.isPen) BrushPreview(preview?.let { style.copy(width = it / MM_PER_POINT) } ?: style)
        WidthControl(style, { preview = it }, ed::configure)
        Chips {
            val sizes = when {
                tool.isEraser -> listOf(3f, 6f, 10f)
                tool == Tool.Marker -> listOf(2f, 4f, 6f)
                else -> listOf(.3f, .45f, .7f)
            }
            for (preset in sizes) {
                CoChip("%.2f 毫米".format(preset), abs(style.width * MM_PER_POINT - preset) < .0001f,
                    { ed.configure(style.copy(width = preset / MM_PER_POINT)); desk.panel = null }, large = false)
            }
            Command("输入数值", Symbol.Text) { desk.panel = Panel.Width }
            if (tool.isPen) Command(if (style in ed.favorites) "取消收藏" else "收藏笔刷",
                Symbol.Star, style in ed.favorites) { ed.toggleFavorite(style) }
            Command("高级设置", Symbol.Tools) { desk.panel = Panel.BrushDetails }
        }
    }
}

@Composable
private fun BrushPreview(value: BrushStyle, trial: Boolean = false) {
    val tool = value.tool
    var input by remember { mutableStateOf(emptyList<Sample>()) }
    val stroke = remember(value, input) {
        if (tool.isPen) {
            val samples = input.ifEmpty { List(81) { i ->
                val t = i / 80f
                Sample(Pt(22f + t * 276f, 36f - 15f * sin(4f * PI.toFloat() * t)),
                    i / 150.0, .25f + .75f * sin(PI.toFloat() * t), 1f, 0f)
            } }
            Pen.draw(samples, value, true).path()
        } else null
    }
    val writing = if (!trial || !tool.isPen) Modifier else Modifier.semantics { contentDescription = "试写区" }
        .pointerInput(Unit) {
            awaitEachGesture {
                val start = awaitFirstDown()
                val factor = min(size.width / 320f, size.height / 72f)
                if (factor <= 0f) return@awaitEachGesture
                val shift = (size.width - 320f * factor) / 2
                val samples = mutableListOf<Sample>()
                var point = start
                while (point.pressed) {
                    point.consume()
                    val p = point.position
                    samples.add(Sample(Pt((p.x - shift) / factor, p.y / factor),
                        (point.uptimeMillis - start.uptimeMillis) / 1000.0,
                        point.pressure.coerceIn(0f, 1f), null, null))
                    input = samples.toList()
                    point = awaitPointerEvent().changes.firstOrNull { it.id == start.id } ?: break
                }
            }
        }
    Canvas(Modifier.fillMaxWidth().height(if (trial) CoTokens.FloatingToolbar.minHeight else CoTokens.FloatingToolbar.height)
        .clipToBounds().then(writing)) {
        val color = Color(inkColor(value.color))
        drawRect(if (color.red + color.green + color.blue > 2.35f) Color.DarkGray else Color.White)
        val factor = min(size.width / 320f, size.height / 72f)
        if (stroke != null) drawIntoCanvas {
            val c = it.nativeCanvas
            c.save()
            c.translate((size.width - 320f * factor) / 2, 0f)
            c.scale(factor, factor)
            c.drawPath(stroke, inkPaint(value.color, value.tool.brushKind))
            c.restore()
        } else drawLine(color, Offset(size.width * .12f, center.y),
            Offset(size.width * .88f, center.y), value.width * factor, StrokeCap.Round)
    }
}

@Composable
internal fun StylePanel(ed: Editor, feedback: PenFeedback, close: () -> Unit) {
    var value by remember { mutableStateOf(ed.style) }
    val tool = value.tool
    val eraser = tool.isEraser
    var texture by rememberSaveable(tool) { mutableStateOf(feedback.texture(tool)) }
    val showTexture = feedback.installed && feedback.enabled && tool.defaultTexture != PenTexture.Off
    val markerSupported by produceState<Boolean?>(null, showTexture) {
        if (showTexture) this.value = feedback.markerSupport()
    }
    MenuContent(tool.title, close, textAction("完成") {
        ed.configure(value)
        if (showTexture) feedback.configure(tool, texture)
        close()
    }) {
        if (!eraser) {
            BrushPreview(value, trial = true)
            ColorPicker(value.color) { value = value.copy(color = it) }
        }
        WidthControl(value) { value = it }
        if (showTexture) {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                CoText("书写震感")
                Chips {
                    for (entry in PenTexture.entries) {
                        if (entry == PenTexture.Marker && markerSupported != true && texture != entry) continue
                        CoChip(entry.title, texture == entry, { texture = entry },
                            enabled = entry != PenTexture.Marker || markerSupported == true, large = false)
                    }
                }
                if (texture == PenTexture.Marker && markerSupported == false) {
                    Muted("手写笔不支持荧光笔震感，可以选择其他笔型。")
                }
            }
        }
        if (tool.isPen) {
            RangeControl("平滑度", value.smoothing * 100, 0f, 100f, 1f, "%") { value = value.copy(smoothing = it/100) }
            RangeControl("转角保留", value.corner * 100, 0f, 100f, 1f, "%") { value = value.copy(corner = it/100) }
            if (tool == Tool.Marker) RowOption("自动拉直", value.straight) { value = value.copy(straight = it) }
            else {
                RangeControl("压感曲线", value.curve, .25f, 2f, .05f) { value = value.copy(curve = it) }
                RangeControl("收笔", value.taper * 100, 0f, 100f, 1f, "%") { value = value.copy(taper = it/100) }
                RangeControl("速度影响", value.velocity * 100, 0f, 100f, 1f, "%") { value = value.copy(velocity = it/100) }
                RangeControl("笔尖宽高比", value.aspect * 100, 15f, 100f, 1f, "%") { value = value.copy(aspect = it/100) }
                if (value.aspect < 1f) RangeControl("笔尖角度", value.angle.degrees, -90f, 90f, 1f, "°") {
                    value = value.copy(angle = it.roundToInt().radians)
                }
            }
        }
        Chips {
            if (tool.isPen) Command(if (value in ed.favorites) "取消收藏" else "收藏笔刷", Symbol.Star, value in ed.favorites) {
                ed.toggleFavorite(value)
            }
            Command("恢复默认值", Symbol.Restore) { value = tool.defaults; texture = tool.defaultTexture }
        }
    }
}

@Composable
internal fun LinkPanel(ed: Editor, close: () -> Unit) {
    val initial = remember(ed) { ed.selection }
    if (initial != ed.selection) {
        LaunchedEffect(Unit) { close() }
        return
    }
    val previous = ed.selected.firstOrNull()?.data?.optional("link")
    val target = previous?.optional("page")?.opt("_0")
    var web by remember { mutableStateOf(previous?.optional("web")?.dict("_0")?.opt("relative") ?: "https://") }
    var index by remember { mutableStateOf((ed.book.pages.indexOfFirst { it.id == target } + 1).takeIf { it > 0 }?.toString().orEmpty()) }
    var mode by remember { mutableIntStateOf(if ("web" in (previous ?: Fields())) 1 else 0) }
    val number = index.toIntOrNull()
    val address = Uri.parse(web)
    val valid = if (mode == 0) number != null && number in 1..ed.book.pages.size
        else address.scheme in setOf("http", "https") && !address.host.isNullOrBlank()
    MenuContent("链接", close, textAction("完成", valid) {
        if (ed.selection != initial) return@textAction
        val link = if (mode == 0) fields("page" to fields("_0" to ed.book.pages[checkNotNull(number)-1].id))
            else fields("web" to fields("_0" to fields("relative" to web)))
        ed.link(link)
        close()
    }) {
        CoSegmentedButton(listOf("笔记页面", "网址"), mode, { mode = it }, Modifier.fillMaxWidth())
        if (mode == 0) CoTextField(index, { index = it }, Modifier.fillMaxWidth(), label = "页码")
        else CoTextField(web, { web = it.trim() }, Modifier.fillMaxWidth(), label = "网址")
        if (previous != null) CoButton("移除链接", { if (ed.selection == initial) ed.link(null); close() },
            Modifier.fillMaxWidth(), CoButtonType.Secondary)
    }
}

@Composable
internal fun TextPanel(desk: Desk, ed: Editor, edit: TextEdit) {
    val old = edit.previous?.data
    var body by edit.body
    var format by edit.format
    var width by edit.width
    val layer = remember(edit, body, format, width, ed.page) {
        if (ed.page === edit.page) edit.composeText(body, format, edit.page, width) else null
    }
    val close = { desk.closeText(ed, null) }
    val title = when {
        edit.conflict -> "文字草稿"
        old == null -> "添加文字"
        else -> "编辑文字"
    }
    Bottom(title, close, textAction(if (edit.conflict) "另存" else "完成", layer != null) {
        desk.closeText(ed, checkNotNull(layer))
    }) {
        if (edit.conflict) CoText("原内容已更改，草稿会另存为新文字框。", Modifier.fillMaxWidth(),
            CoTokens.Type.bodyS, CoTokens.Color.label2.current, maxLines = Int.MAX_VALUE)
        CoTextField(body.value, { body = body.edit(it) }, Modifier.fillMaxWidth().heightIn(min = 84.dp, max = 200.dp), label = "文字", singleLine = false)
        if (body.value.isNotBlank() && layer == null) Muted("文字超出页面，请调整字号、宽度或字数")
        ColorPicker(format.color) { format = format.copy(color = it) }
        RangeControl("字号", format.pointSize, min(6f, format.pointSize), maxOf(96f, format.pointSize), 1f, " 磅") {
            format = format.copy(pointSize = it)
        }
        if (ed.page.width > 60f) RangeControl("文本框宽度", width, 52f, ed.page.width, 1f, " 磅") { width = it }
        Chips {
            CoChip("粗体", format.bold, { format = format.copy(bold = !format.bold) })
            CoChip("下划线", format.underline, { format = format.copy(underline = !format.underline) })
        }
    }
}
