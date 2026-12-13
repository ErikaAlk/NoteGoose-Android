package click.erikaalk.notegoose

import android.content.ClipData
import android.content.ClipboardManager
import android.net.Uri
import androidx.compose.foundation.Canvas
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
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import click.erikaalk.coloroskit.CoText
import click.erikaalk.coloroskit.components.*
import click.erikaalk.coloroskit.tokens.CoTokens
import kotlin.math.*

@Composable
internal fun ToolsPanel(desk: Desk, ed: Editor, close: () -> Unit) {
    Bottom("书写工具", close) {
        if (ed.favorites.isNotEmpty()) {
            Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                for (preset in ed.favorites) {
                    CoChip("${preset.tool.title} · ${preset.width}", ed.style == preset, {
                        ed.use(preset.tool)
                        ed.configure(preset)
                        close()
                    }, leading = { Dot(preset.color) })
                }
            }
        }
        for (tools in listOf(Tool.entries.filter { it.isPen },
            listOf(Tool.Erase, Tool.Partial, Tool.Lasso, Tool.Text, Tool.Image),
            listOf(Tool.Line, Tool.Rectangle, Tool.Ellipse, Tool.Ruler, Tool.Hand))) {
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
            if (ed.page.pdfIndex != null) Command("选择文字", Symbol.Excerpt, ed.tool == Tool.Excerpt) {
                ed.use(Tool.Excerpt)
                close()
            }
            if (ed.tool.isPen || ed.tool.isEraser || ed.tool.shape != null)
                Command("笔刷设置", Symbol.Tools) { desk.panel = Panel.Style }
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
        RowOption("手指书写", ed.finger) { desk.writingSettings(finger = it) }
        RowOption("书写放大镜", ed.magnifier) { desk.writingSettings(magnifier = it) }
    }
}

@Composable
internal fun PassagePanel(ed: Editor, close: () -> Unit) {
    val context = LocalContext.current
    val selection = requireNotNull(ed.passage)
    val marker = ed.style(Tool.Marker)
    var color by remember { mutableStateOf(marker.color) }
    Bottom("PDF 文字", close, textAction("标注") {
        require(selection.page == ed.page.id)
        ed.configure(marker.copy(color = color))
        ed.add(selection.highlight(color), selection)
        close()
    }) {
        CoText(selection.text, style = CoTokens.Type.bodyXL)
        Command("复制文字", Symbol.Copy) {
            context.getSystemService(ClipboardManager::class.java)
                .setPrimaryClip(ClipData.newPlainText("PDF 文字", selection.text))
            close()
        }
        ColorPicker(color) { color = it }
    }
}

@Composable
private fun Dot(color: String) {
    Canvas(Modifier.size(18.dp)) { drawCircle(Color(inkColor(color))) }
}

@Composable
private fun ColorPicker(selected: String, choose: (String) -> Unit) {
    var custom by remember { mutableStateOf(false) }
    var hex by remember(selected) { mutableStateOf("#%06X".format(inkColor(selected) and 0xffffff)) }
    Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(10.dp),
        verticalAlignment = Alignment.CenterVertically) {
        for ((key, title) in palette) {
            CoChipTab(title, selected == key, { choose(key); custom = false }, iconOnly = true, icon = { Dot(key) })
        }
        CoChip("自定义", custom, { custom = !custom }, large = false, leading = { Dot(selected) })
    }
    if (custom) {
        val valid = hex.matches(Regex("#[0-9a-fA-F]{6}"))
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
            CoTextField(hex, { hex = it.trim() }, Modifier.weight(1f), label = "颜色代码",
                error = if (valid) null else "请输入 # 和六位十六进制色值")
            CoButton("应用", { choose(hex.uppercase()) }, size = CoButtonSize.Small, enabled = valid)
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
    val stroke = remember(value) {
        if (tool.isPen) {
            val samples = List(81) { i ->
                val t = i / 80f
                Sample(Pt(22f + t * 276f, 36f - 15f * sin(4f * PI.toFloat() * t)),
                    i / 150.0, .25f + .75f * sin(PI.toFloat() * t), 1f, 0f)
            }
            Pen.draw(samples, value, true).path()
        } else null
    }
    Bottom(tool.title, close, textAction("完成") {
        ed.configure(value)
        if (showTexture) feedback.configure(tool, texture)
        close()
    }) {
        if (!eraser) {
            Canvas(Modifier.fillMaxWidth().height(73.dp)) {
                val factor = min(size.width / 320f, size.height / 72f)
                if (stroke != null) drawIntoCanvas {
                    val c = it.nativeCanvas
                    c.save()
                    c.translate((size.width - 320f * factor) / 2, 0f)
                    c.scale(factor, factor)
                    c.drawPath(stroke, inkPaint(value.color, value.tool.brushKind))
                    c.restore()
                } else drawLine(Color(inkColor(value.color)), Offset(size.width * .12f, center.y),
                    Offset(size.width * .88f, center.y), value.width * factor, StrokeCap.Round)
            }
            ColorPicker(value.color) { value = value.copy(color = it) }
        }
        RangeControl(if (eraser) "直径" else "粗细", value.width, if (eraser) 2f else .5f, if (eraser) 96f else 40f,
            if (eraser) 1f else .25f, " 磅") { value = value.copy(width = it) }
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
internal fun SelectionPanel(desk: Desk, ed: Editor, close: () -> Unit) {
    val items = ed.selected
    if (items.isEmpty()) { LaunchedEffect(Unit) { close() }; return }
    val box = items.bounds()
    val text = items.singleOrNull()?.takeIf { it.kind == Kind.Text }
    Bottom("已选 ${items.size} 项", close) {
        Chips {
            if (text != null) Command("编辑文字", Symbol.Text) { close(); ed.text = TextEdit(ed.page, box.center, text) }
            Command("复制", Symbol.Copy) { desk.copySelection(ed); close() }
            Command("剪切", Symbol.Cut) { desk.copySelection(ed, cut = true); close() }
            Command("收藏元素", Symbol.Star) { close(); desk.favoritePrompt(items) }
            Command("创建副本", Symbol.Add) {
                val copy = ObjectCopy(items)
                ed.paste(copy.layers, box.center + Pt(16f, 16f), copy.request(ed.page))
                close()
            }
            Command("锁定", Symbol.Lock) { ed.lock(ed.selection, true); close() }
            Command("链接", Symbol.Link) { desk.panel = Panel.Link }
        }
        Chips {
            Command("缩小", Symbol.Zoom, enabled = max(box.width, box.height) > 8f) {
                ed.transformSelected(Transform.around(box.center, scale = 1 / 1.2f))
            }
            Command("放大", Symbol.Zoom, enabled = box.width * 1.2f <= ed.page.width && box.height * 1.2f <= ed.page.height) {
                ed.transformSelected(Transform.around(box.center, scale = 1.2f))
            }
            Command("向左旋转", Symbol.Rotate) { ed.transformSelected(Transform.around(box.center, angle = (-15).radians)) }
            Command("向右旋转", Symbol.Rotate) { ed.transformSelected(Transform.around(box.center, angle = 15.radians)) }
            Command("移到顶层", Symbol.Layers) { ed.order(true); close() }
            Command("移到底层", Symbol.Layers) { ed.order(false); close() }
        }
        items.firstOrNull { it.kind != Kind.Image }?.let { first ->
            ColorPicker(first.data.opt(first.colorKey) ?: "graphite.v1", ed::recolor)
        }
        val clip = ed.book.cues.firstOrNull { it.opt("stroke") in ed.selection }?.dict("time")
        if (clip != null && !desk.audio.recording) {
            val track = ed.book.audio.single { it.id == clip.text("clip") }
            Command("从这里播放录音", Symbol.Play) { close(); desk.play(ed, track, clip.long("offsetMS")) }
        }
        CoButton("删除所选内容", { ed.deleteSelected(); close() }, Modifier.fillMaxWidth(), CoButtonType.Transparent,
            textColor = CoTokens.Color.error.current)
    }
}

@Composable
internal fun LinkPanel(ed: Editor, close: () -> Unit) {
    val previous = ed.selected.firstOrNull()?.data?.optional("link")
    val target = previous?.optional("page")?.opt("_0")
    var web by remember { mutableStateOf(previous?.optional("web")?.dict("_0")?.opt("relative") ?: "https://") }
    var index by remember { mutableStateOf((ed.book.pages.indexOfFirst { it.id == target } + 1).takeIf { it > 0 }?.toString().orEmpty()) }
    var mode by remember { mutableIntStateOf(if ("web" in (previous ?: Fields())) 1 else 0) }
    val number = index.toIntOrNull()
    val address = Uri.parse(web)
    val valid = if (mode == 0) number != null && number in 1..ed.book.pages.size
        else address.scheme in setOf("http", "https") && !address.host.isNullOrBlank()
    Bottom("链接", close, textAction("完成", valid) {
        val link = if (mode == 0) fields("page" to fields("_0" to ed.book.pages[checkNotNull(number)-1].id))
            else fields("web" to fields("_0" to fields("relative" to web)))
        ed.link(link)
        close()
    }) {
        CoSegmentedButton(listOf("笔记页面", "网址"), mode, { mode = it }, Modifier.fillMaxWidth())
        if (mode == 0) CoTextField(index, { index = it }, Modifier.fillMaxWidth(), label = "页码")
        else CoTextField(web, { web = it.trim() }, Modifier.fillMaxWidth(), label = "网址")
        if (previous != null) CoButton("移除链接", { ed.link(null); close() },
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
