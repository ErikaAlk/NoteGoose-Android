package click.erikaalk.notegoose

import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.pointer.motionEventSpy
import android.view.MotionEvent
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import click.erikaalk.coloroskit.CoText
import click.erikaalk.coloroskit.coClearFocusOnTap
import click.erikaalk.coloroskit.coThemeColor
import click.erikaalk.coloroskit.components.*
import click.erikaalk.coloroskit.tokens.CoTokens
import kotlin.math.*

@Composable
internal fun Bottom(title: String, close: () -> Unit, accept: CoBarAction? = null, body: @Composable ColumnScope.() -> Unit) {
    val height = LocalWindowInfo.current.containerSize.height
    val limit = with(LocalDensity.current) { height.toDp() * .72f }
    CoBottomSheet(close, blur = true) {
        val dismiss = LocalCoBottomSheetClose.current
        val panel = Modifier.align(Alignment.CenterHorizontally).widthIn(max = 640.dp).fillMaxWidth()
        Box(panel) {
            CoPanelTitleBar(title, textAction(if (accept == null) "关闭" else "取消", click = dismiss), accept)
        }
        Column(panel.heightIn(max = limit).weight(1f, fill = false)
            .verticalScroll(rememberScrollState()).coClearFocusOnTap().padding(start = 20.dp, top = 16.dp, end = 20.dp, bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp), content = body)
    }
}

@Composable
internal fun Chips(content: @Composable FlowRowScope.() -> Unit) {
    FlowRow(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp), content = content)
}

@Composable
internal fun Command(label: String, icon: Symbol, selected: Boolean = false, enabled: Boolean = true, onClick: () -> Unit) {
    CoChip(label, selected, onClick, enabled = enabled, leading = { Mark(icon, it, size = 20.dp) })
}

@Composable
internal fun RowOption(name: String, selected: Boolean, change: (Boolean) -> Unit) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        CoText(name, Modifier.weight(1f), CoTokens.Type.bodyXL)
        CoSwitch(selected, change, Modifier.semantics { contentDescription = name })
    }
}

@OptIn(androidx.compose.ui.ExperimentalComposeUiApi::class)
@Composable
internal fun RangeControl(label: String, value: Float, min: Float, max: Float, step: Float, unit: String = "",
                          readout: String? = null,
                          preview: ((Float?) -> Unit)? = null,
                          update: (Float) -> Unit) {
    var dragging by remember { mutableStateOf(false) }
    var staged by remember { mutableStateOf<Float?>(null) }
    var epoch by remember { mutableIntStateOf(0) }
    val shown = staged ?: value
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            CoText(label, Modifier.weight(1f))
            Muted(readout ?: if (step >= 1f) "${shown.roundToInt()}$unit" else "%.2f%s".format(shown, unit))
        }
        val steps = ((max - min) / step).roundToInt().coerceAtLeast(1)
        key(epoch) {
            val touch = if (preview == null) Modifier else Modifier.motionEventSpy { event ->
                when (event.actionMasked) {
                    MotionEvent.ACTION_DOWN -> dragging = true
                    MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                        if (event.actionMasked == MotionEvent.ACTION_UP) staged?.let(update)
                        dragging = false
                        preview(null)
                        staged = null
                        epoch++
                    }
                }
            }
            CoSeekBar(((shown - min) / (max-min)).coerceIn(0f, 1f), {
                val next = (min + (it * steps).roundToInt() * step).coerceIn(min, max)
                if (dragging && preview != null) {
                    staged = next
                    preview(next)
                } else update(next)
            }, Modifier.fillMaxWidth().then(touch).semantics { contentDescription = label }, steps = steps)
        }
    }
}

@Composable
internal fun SheetPanel(desk: Desk, panel: Panel) {
    val close = { if (desk.panel == panel) desk.panel = null }
    when (panel) {
        Panel.Create, Panel.Insert -> PaperPanel(desk, panel, close)
        Panel.Files -> Bottom(panel.title, close) {
            Chips {
                Command("导入文件", Symbol.Import) { desk.pick = Pick.Import }
                Command("导入笔记目录", Symbol.Folder) { desk.requestTree = true }
            }
            Chips {
                Command("备份资料库", Symbol.Export) { desk.send = Send(Format.Backup) }
                Command("恢复备份", Symbol.Restore) {
                    desk.confirm = Confirm("恢复备份", "将备份打开为独立资料库，现有笔记会保留。", "选择备份") {
                        desk.pick = Pick.Restore
                    }
                }
            }
        }
        Panel.Notebook -> NotebookPanel(desk, checkNotNull(desk.chosen), close)
        Panel.Folder -> {
            val item = checkNotNull(desk.chosenFolder)
            Bottom(item.title, close) {
                Chips {
                    Command("重命名", Symbol.Pen) { desk.folderPrompt(item) }
                    Command("删除文件夹", Symbol.Trash, enabled = desk.folders.none { it.parent == item.id }) {
                        close()
                        desk.confirm = Confirm("删除文件夹", "其中的笔记会移到上一级。", "删除", true) {
                            desk.mutate { removeFolder(item.id) }
                        }
                    }
                }
            }
        }
        else -> error("无效的资料库面板")
    }
}

@Composable
private fun NotebookPanel(desk: Desk, item: Listing, close: () -> Unit) {
    Bottom(item.title, close) {
        if (item.removed > 0) {
            CoButton("恢复笔记", { desk.mutate { trash(item) } }, Modifier.fillMaxWidth())
            CoButton("彻底删除", {
                close()
                desk.confirm = Confirm("彻底删除笔记", "《${item.title}》和历史版本删除后无法恢复，涉及这本笔记的页面移动也无法撤销。", "彻底删除", true) {
                    desk.mutate { purge(item) }
                }
            }, Modifier.fillMaxWidth(), CoButtonType.Transparent, textColor = CoTokens.Color.error.current)
        } else {
            Chips {
                Command(if (item.favorite) "取消收藏" else "收藏", Symbol.Star, item.favorite) {
                    desk.mutate { toggleFavorite(item) }
                }
                Command("重命名", Symbol.Pen) { desk.rename(item.id, item.title) }
                Command("编辑标签", Symbol.Tag) { desk.tags(item.id, item.tags) }
                Command("移动到", Symbol.Folder) { desk.panel = Panel.Move }
                Command("创建副本", Symbol.Copy) {
                    desk.mutate { importBook(read(item.id).duplicate("${item.title} 副本"), item.folder) }
                }
            }
            CoButton("移到回收站", {
                close()
                desk.confirm = Confirm("移到回收站", "可以在回收站中恢复《${item.title}》。", "移入", true) {
                    desk.mutate { trash(item) }
                }
            }, Modifier.fillMaxWidth(), CoButtonType.Transparent, textColor = CoTokens.Color.error.current)
        }
    }
}

@Composable
internal fun PaperPanel(desk: Desk, panel: Panel, close: () -> Unit, cancel: (() -> Unit)? = null) {
    val ed = desk.editor
    val creating = panel == Panel.Create
    val paper = remember(ed, panel) { if (creating) null else ed?.page }
    var name by remember { mutableStateOf("") }
    var rule by remember { mutableStateOf(paper?.ruling ?: Ruling.defaultGrid) }
    var sizeIndex by remember { mutableIntStateOf(0) }
    var landscape by remember { mutableStateOf(false) }
    var before by remember { mutableStateOf(false) }
    val suggested = remember { generateSequence(1) { it+1 }.map { "笔记 $it" }.first { title -> desk.books.none { it.title == title } } }
    val dimensions = when (sizeIndex) {
        0 -> Pt(paper?.width ?: 595f, paper?.height ?: 842f)
        1 -> Pt(420f, 595f)
        else -> Pt(612f, 792f)
    }
    val w = if (landscape) dimensions.y else dimensions.x
    val h = if (landscape) dimensions.x else dimensions.y
    var dark by remember { mutableStateOf(paper?.dark ?: true) }
    var spacing by remember(rule.paper) { mutableStateOf(false) }
    BackHandler(spacing) { spacing = false }
    val preview = remember(rule, w, h, dark) { Sheet.blank(rule, w, h, dark) }
    val apply = textAction(when (panel) { Panel.Create -> "创建"; Panel.Insert -> "插入"; else -> "应用" }) {
        close()
        if (!creating && (ed !== desk.editor || ed?.page?.id != paper?.id)) return@textAction
        when (panel) {
            Panel.Create -> desk.create(name.trim().ifBlank { suggested }, preview)
            Panel.Insert -> checkNotNull(ed).insert(listOf(preview), if (before) ed.index else ed.index + 1)
            else -> checkNotNull(ed).paper(rule, dark)
        }
    }
    val body: @Composable ColumnScope.() -> Unit = {
        if (creating) CoTextField(name, { name = it }, Modifier.fillMaxWidth(), label = "笔记名称")
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(16.dp)) {
            Canvas(Modifier.size(86.dp, 108.dp)) {
                val scale = min(size.width / w, size.height / h)
                drawIntoCanvas { drawing ->
                    drawing.nativeCanvas.apply {
                        save()
                        translate((this@Canvas.size.width - w * scale) / 2, (this@Canvas.size.height - h * scale) / 2)
                        scale(scale, scale)
                        PageDrawing().draw(this, preview, PageAssets())
                        restore()
                    }
                }
            }
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                CoSegmentedButton(Paper.entries.map { it.title }, rule.paper.ordinal, {
                    val type = Paper.entries[it]
                    if (type != rule.paper) rule = if (type == Paper.Grid) Ruling.defaultGrid else Ruling(type)
                },
                    Modifier.fillMaxWidth())
                if (panel != Panel.Paper) {
                    CoSegmentedButton(listOf(if (creating) "A4" else "同尺寸", "A5", "信纸"), sizeIndex,
                        { sizeIndex = it }, Modifier.fillMaxWidth(), tiny = true)
                }
            }
        }
        Muted("${millimeters(w)} × ${millimeters(h)}")
        CoSegmentedButton(listOf("浅色纸", "深色纸"), if (dark) 1 else 0, { dark = it == 1 },
            Modifier.fillMaxWidth(), tiny = true)
        if (rule.paper != Paper.Blank) {
            val label = if (rule.paper == Paper.Ruled) "行距" else "格距"
            Chips {
                CoChip("$label · ${millimeters(rule.pitch)}", spacing, { spacing = !spacing })
                if (rule.paper == Paper.Grid) CoChip("小格纹", rule.smallGrid, { rule = Ruling.defaultGrid })
            }
            if (spacing) RangeControl(label, rule.gap.toFloat(), 8f, 60f, 1f,
                readout = millimeters(rule.pitch)) { rule = rule.copy(gap = it.roundToInt(), smallGrid = false) }
            CoText("线宽")
            Chips {
                for (i in 1..4) CoChip(millimeters(i / 4f), i == rule.weight, { rule = rule.copy(weight = i) },
                    large = false, leading = {
                        val ink = CoTokens.Color.label1.current
                        Canvas(Modifier.size(CoTokens.FloatingToolbar.iconSize)) {
                            drawLine(ink, center.copy(x = 0f), center.copy(x = size.width), i.toFloat())
                        }
                    })
            }
        }
        if (panel != Panel.Paper) RowOption("交换宽高", landscape) { landscape = it }
        if (panel == Panel.Insert) {
            CoSegmentedButton(listOf("在此页之前", "在此页之后"), if (before) 0 else 1,
                { before = it == 0 }, Modifier.fillMaxWidth())
        }
    }
    if (cancel != null) MenuContent(panel.title, cancel, apply, body)
    else Bottom(panel.title, close, apply, body)
}

@Composable
internal fun MorePanel(desk: Desk, ed: Editor, close: () -> Unit, section: Int, select: (Int) -> Unit) {
    val width = LocalWindowInfo.current.containerSize.width
    val wide = with(LocalDensity.current) { width.toDp() >= 640.dp }
    MenuContent {
        CoSegmentedButton(listOf("页面", "阅读", "笔记"), section, select, Modifier.fillMaxWidth(), tiny = true)
        if (section == 1) Chips {
            Command(if (ed.tool == Tool.Hand) "恢复书写" else "阅读模式", if (ed.tool == Tool.Hand) Symbol.Pen else Symbol.Hand) {
                ed.use(if (ed.tool == Tool.Hand) ed.previousPen else Tool.Hand)
                ed.toolbarVisible = true
                close()
            }
            Command("查找", Symbol.Search) { desk.panel = Panel.Find }
            if (ed.page.pdfIndex != null) Command("选择文字", Symbol.Excerpt, ed.tool == Tool.Excerpt) {
                ed.use(Tool.Excerpt)
                close()
            }
            Command("目录和书签", Symbol.Bookmark) { desk.panel = Panel.Outline }
            Command("阅读布局", Symbol.Pages) { desk.panel = Panel.Layout }
            Command("录音", Symbol.Microphone, desk.audio.recording) { desk.panel = Panel.Audio }
            if (wide || desk.reference != null) Command(if (desk.reference == null) "并排阅读" else "关闭并排阅读", Symbol.Split) {
                if (desk.reference == null) desk.selectBook(Panel.Split) else { desk.reference = null; close() }
            }
        }
        if (section == 0) Chips {
            Command("页面管理", Symbol.Pages) { desk.panel = Panel.Pages }
            Command("插入页面", Symbol.Add) { desk.panel = Panel.Insert }
            Command("插入 PDF", Symbol.Import, enabled = !desk.audio.recording) { desk.pick = Pick.Pdf }
            Command("图层", Symbol.Layers) { desk.panel = Panel.Layers }
            if (ed.page.pdfIndex == null) Command("纸张", Symbol.Paper) { desk.panel = Panel.Paper }
            Command("旋转页面", Symbol.Rotate) { ed.rotatePage(90); close() }
            Command("裁剪页面", Symbol.Crop) { desk.panel = Panel.Crop }
            if (ed.layout.mode == ScrollMode.Vertical) Command("适合页宽", Symbol.Zoom) { ed.go(ed.index); close() }
            Command("整页显示", Symbol.Zoom) { ed.center(); close() }
        }
        if (section == 2) Chips {
            Command("笔记信息", Symbol.Options) { desk.panel = Panel.Details }
            Command("历史版本", Symbol.Restore, enabled = !desk.audio.recording) { desk.showVersions() }
            Command("设置", Symbol.Tools) { desk.panel = Panel.Settings }
        }
        if (section == 2) CoButton("导出", { desk.panel = Panel.Export }, Modifier.fillMaxWidth(), enabled = !desk.audio.recording)
    }
}

@Composable
internal fun LayoutPanel(ed: Editor, close: () -> Unit) {
    MenuContent("阅读布局", close) {
        CoText("翻页方式")
        CoSegmentedButton(ScrollMode.entries.map { it.title }, ed.layout.mode.ordinal, {
            ed.arrange(ScrollMode.entries[it], ed.layout.spread)
        }, Modifier.fillMaxWidth())
        CoText("页面排列")
        CoSegmentedButton(Spread.entries.map { it.title }, ed.layout.spread.ordinal, {
            ed.arrange(ed.layout.mode, Spread.entries[it])
        }, Modifier.fillMaxWidth())
        for (option in listOf(Option.Free, Option.Swipe, Option.Continue, Option.DoubleFinger))
            RowOption(option.title, option in ed.writing.options) { ed.writing.option(option, it) }
    }
}

@Composable
internal fun CropPanel(ed: Editor, close: () -> Unit, cancel: () -> Unit) {
    val page = remember(ed) { ed.page }
    var left by remember { mutableFloatStateOf(0f) }
    var right by remember { mutableFloatStateOf(0f) }
    var top by remember { mutableFloatStateOf(0f) }
    var bottom by remember { mutableFloatStateOf(0f) }
    val visible = BoxPt(left / 100 * page.width, top / 100 * page.height,
        (100-left-right) / 100 * page.width, (100-top-bottom) / 100 * page.height)
    MenuContent("裁剪页面", cancel, textAction("完成") {
        if (ed.page.id == page.id) ed.crop(visible)
        close()
    }) {
        Muted("裁剪后仍可恢复页面边缘")
        RangeControl("左侧", left, 0f, 45f, 1f, "%") { left = it }
        RangeControl("右侧", right, 0f, 45f, 1f, "%") { right = it }
        RangeControl("顶部", top, 0f, 45f, 1f, "%") { top = it }
        RangeControl("底部", bottom, 0f, 45f, 1f, "%") { bottom = it }
        CoButton("恢复页面边缘", { if (ed.page.id == page.id) ed.restoreCrop(); close() },
            Modifier.fillMaxWidth(), CoButtonType.Secondary, enabled = page.crop != page.retained)
    }
}

@Composable
internal fun ExportPanel(desk: Desk, ed: Editor, close: () -> Unit) {
    val formats = listOf(Format.ExchangeFile, Format.Pdf, Format.Png)
    var output by remember { mutableStateOf(Format.ExchangeFile) }
    var range by remember { mutableIntStateOf(0) }
    var first by remember { mutableStateOf("1") }
    var last by remember { mutableStateOf(ed.book.pages.size.toString()) }
    val start = first.toIntOrNull() ?: 0
    val end = last.toIntOrNull() ?: 0
    val valid = output == Format.ExchangeFile || range != 2 || start in 1..end && end <= ed.book.pages.size
    MenuContent("导出", close, textAction("导出", valid) {
        val pages = when (range) {
            1 -> listOf(ed.index)
            2 -> (start-1 until end).toList()
            else -> ed.book.pages.indices.toList()
        }
        desk.send = Send(if (output == Format.Png && pages.size > 1) Format.Images else output, pages)
    }) {
        CoSegmentedButton(listOf("可编辑笔记", "PDF", "图片"), formats.indexOf(output),
            { output = formats[it] }, Modifier.fillMaxWidth())
        if (output != Format.ExchangeFile) {
            CoSegmentedButton(listOf("全部页面", "当前页", "指定范围"), range, { range = it }, Modifier.fillMaxWidth())
            if (range == 2) Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                CoTextField(first, { first = it }, Modifier.weight(1f), label = "起始页")
                CoTextField(last, { last = it }, Modifier.weight(1f), label = "结束页")
            }
            if (output == Format.Png && range != 1 && ed.book.pages.size > 1) Muted("多页图片将保存为 ZIP 文件")
        } else Muted("保留可编辑笔迹、原文件和录音")
    }
}

@Composable
internal fun AudioPanel(desk: Desk, ed: Editor, close: () -> Unit) {
    val audio = desk.audio
    MenuContent("录音", close) {
        if (audio.recording) {
            CoButton("停止录音  ${clockLabel(audio.elapsed)}", { desk.finishRecording() }, Modifier.fillMaxWidth(),
                enabled = audio.elapsed >= 500)
        } else {
            Chips {
                Command("开始录音", Symbol.Microphone) { desk.requestMic = true }
                Command("导入音频", Symbol.Import) { desk.pick = Pick.Audio }
            }
            for ((index, key) in desk.recordings.withIndex()) {
                CoText("录音草稿 ${index+1}", style = CoTokens.Type.headlineXS)
                Chips {
                    Command("保存录音", Symbol.Microphone) { desk.recoverRecording(key) }
                    Command("删除草稿", Symbol.Trash) {
                        desk.confirm = Confirm("删除草稿", "这段录音和对应标记删除后无法恢复。", "删除", true) {
                            desk.removeRecording(key)
                        }
                    }
                }
            }
            for (clip in ed.book.audio) {
                val duration = clip.dict("resource").long("durationMS")
                val current = audio.clip?.id == clip.id
                CoText(clip.text("name"), style = CoTokens.Type.headlineXS, maxLines = 1)
                if (current && audio.prepared) {
                    RangeControl(clockLabel(audio.elapsed), audio.elapsed.toFloat(), 0f, duration.toFloat(), 100f) {
                        audio.seek(it.toLong())
                    }
                }
                Chips {
                val length = if (duration < 1000) "$duration 毫秒" else clockLabel(duration)
                Command(if (current && audio.playing) "暂停" else "播放 $length",
                        if (current && audio.playing) Symbol.Pause else Symbol.Play, enabled = !current || audio.prepared) {
                        if (current) audio.toggle() else desk.play(ed, clip)
                    }
                    Command("导出", Symbol.Export) { desk.send = Send(Format.Sound, clip = clip) }
                    Command("删除", Symbol.Trash) {
                        desk.confirm = Confirm("删除录音", "对应的录音标记也会删除。", "删除", true) {
                            if (current) audio.stop()
                        ed.removeAudio(clip)
                        }
                    }
                }
                val markers = ed.book.visibleCues.filter { it.dict("time").text("clip") == clip.id && "stroke" !in it }
                if (markers.isNotEmpty()) {
                    Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        for (mark in markers) {
                            val at = mark.dict("time").long("offsetMS")
                            CoChip(clockLabel(at), false, { close(); desk.play(ed, clip, at) }, large = false)
                        }
                    }
                }
            }
        }
    }
}
