package click.erikaalk.notegoose

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.*
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import click.erikaalk.coloroskit.components.*
import click.erikaalk.coloroskit.tokens.CoTokens

internal enum class Symbol(val line: String, val solid: String? = null) {
    Dock("M3 5H21V19H3ZM3 10H21M8 5V10M13 5V10"),
    Grip("M6 9H18M6 15H18"),
    Sidebar("M5 4H19Q22 4 22 7V17Q22 20 19 20H5Q2 20 2 17V7Q2 4 5 4ZM9 4V20M5 8H6M5 11H6M5 14H6"),
    Notebooks("M10 8H20Q22 8 22 10V19Q22 21 20 21H10Q8 21 8 19V10Q8 8 10 8ZM8 16H4Q2 16 2 14V5Q2 3 4 3H15Q17 3 17 5V8"),
    Read("M12 6Q8 3 2 5V20Q8 18 12 21Q16 18 22 20V5Q16 3 12 6V21"),
    Up("M5 15L12 8L19 15"), Down("M5 9L12 16L19 9"),
    AddPage("M6 12V5Q6 2 9 2H14L21 9V19Q21 21 19 21H13M14 2V9H21M2 18H10M6 14V22"),
    Books("M5 3.5H17.5Q20 3.5 20 6V18Q20 20.5 17.5 20.5H5Q3 20.5 3 18V6Q3 3.5 5 3.5ZM7.5 4V20 M11 8H16.5 M11 11H14",
        "M5 3H7V21H5Q2.5 21 2.5 18V6Q2.5 3 5 3ZM8.5 3H18Q21 3 21 6V18Q21 21 18 21H8.5ZM11 7V8.5H17.5V7ZM11 10V11.5H15V10Z"),
    Folder("M3 7V6Q3 4 5 4H9L11.5 6.5H19Q21 6.5 21 8.5V17Q21 20 18 20H6Q3 20 3 17V7ZM3 10H21",
        "M2 8V6Q2 3 5 3H9L12 6H19Q22 6 22 9H2ZM2 10.5H22V18Q22 21 19 21H5Q2 21 2 18Z"),
    Star("M12 2.5L15.1 8.8L22 9.8L17 14.6L18.2 21.3L12 18.1L5.8 21.3L7 14.6L2 9.8L8.9 8.8Z",
        "M12 1.6L15.5 8L22.7 9.2L17.6 14.6L18.6 22L12 18.6L5.4 22L6.4 14.6L1.3 9.2L8.5 8Z"),
    Trash("M3 6H21 M9 6V3.5H15V6 M5 6L6.1 19Q6.2 21 8 21H16Q17.8 21 17.9 19L19 6M10 10V17 M14 10V17",
        "M3 4.5H9V2H15V4.5H21V6.5H3ZM4.5 8H19.5L18 19Q17.8 21.5 15.5 21.5H8.5Q6.2 21.5 6 19ZM9 10V18H10.5V10ZM13.5 10V18H15V10Z"),
    Add("M4 12H20 M12 4V20"), Close("M5 5L19 19 M19 5L5 19"),
    More("M5 11a1 1 0 1 1 0 2a1 1 0 1 1 0-2M12 11a1 1 0 1 1 0 2a1 1 0 1 1 0-2M19 11a1 1 0 1 1 0 2a1 1 0 1 1 0-2"),
    Search("M17.5 10.5A7 7 0 1 1 3.5 10.5A7 7 0 1 1 17.5 10.5 M16 16L21 21"),
    Check("M4 12L9 17L20 6"),
    Import("M4 12V18Q4 21 7 21H17Q20 21 20 18V12 M12 3V15 M7 10L12 15L17 10"),
    Export("M4 12V18Q4 21 7 21H17Q20 21 20 18V12 M12 15V3 M7 8L12 3L17 8"),
    Undo("M10 5L4 10L10 15M4 10H15Q21 10 20 16Q19 20 14 20H11"),
    Redo("M14 5L20 10L14 15M20 10H9Q3 10 4 16Q5 20 10 20H13"),
    Prev("M15 5L8 12L15 19"), Next("M9 5L16 12L9 19"),
    Tools("M4 6H20 M4 12H20 M4 18H20 M9 4V8M16 10V14M8 16V20"),
    Pages("M4 3H9.5V10H4ZM14.5 3H20V10H14.5ZM4 14H9.5V21H4ZM14.5 14H20V21H14.5Z"),
    Bookmark("M6 5Q6 3 8 3H16Q18 3 18 5V21L12 17L6 21Z"),
    Layers("M2 8L12 3L22 8L12 13ZM2 12L12 17L22 12M2 16L12 21L22 16"),
    Paper("M5 3H15L20 8V21H5ZM14 3V9H20 M8 12H16M8 16H16"),
    Pen("M8 2H16V14L13 19H11L8 14ZM8 6H16M8 13H16M12 19V22"),
    Fountain("M7 2H17V6L21 12L12 22L3 12L7 6ZM7 6H17M12 21V13M13.4 12A1.4 1.4 0 1 1 10.6 12A1.4 1.4 0 1 1 13.4 12"),
    Ball("M3 21L5 19M5 19L7 14L17 4Q19 2 21 5L20 7L10 17ZM7 14L10 17M11 6L14 3L16 5"),
    Brush("M3 20Q5 19 5 16Q6 11 11 14Q14 19 8 20Q5 21 3 20ZM10 12L19 3Q22 2 21 5L13 15"),
    Pencil("M3 21L5 14L16 3L21 8L10 19ZM5 14L10 19M7.5 16.5L18.5 5.5M4 18L6 20"),
    Marker("M6 2H18V12L15 16V19L9 22V16L6 12ZM6 11H18M9 16H15"),
    Excerpt("M3 6V3H7 M17 3H21V6 M3 18V21H7 M17 21H21V18 M7 9V7H17V9 M12 7V17 M9 17H15"),
    Cut("M8 7a3 3 0 1 1-6 0a3 3 0 1 1 6 0 M8 17a3 3 0 1 1-6 0a3 3 0 1 1 6 0 M7.5 8.5L21 19 M7.5 15.5L21 5"),
    Erase("M3 14L14 3Q15 2 16 3L21 8Q22 9 21 10L10 21H8L3 16Q2 15 3 14ZM8 9L15 16 M9 21H21"),
    Partial("M3 17L6 14L10 18L7 21H3ZM8 12L10 10M12 8L16 4L20 8L16 12M14 14L12 16M14 21H21"),
    Lasso("M8 16C-1 14 1 4 12 4C25 4 25 17 12 17C6 17 5 12 9 13C13 14 12 21 5 21"),
    Line("M3 20L20 3M3 17V20H6M17 3H20V6"),
    Shapes("M9 9H21V21H9ZM9 16A7 7 0 1 1 16 9"),
    Rectangle("M3 5H21V19H3Z"), Ellipse("M21 12A9 7 0 1 1 3 12A9 7 0 1 1 21 12"),
    Ruler("M2 15L15 2L22 9L9 22ZM6 11L9 14 M10 7L12 9 M14 3L17 6"),
    Text("M4 7V4H20V7 M12 4V20 M8 20H16"),
    Image("M3 6Q3 4 5 4H19Q21 4 21 6V18Q21 20 19 20H5Q3 20 3 18ZM3 16L8 11L13 16L17 12L21 16M17 8A1.5 1.5 0 1 1 14 8A1.5 1.5 0 1 1 17 8"),
    Hand("M2 12Q12-2 22 12Q12 26 2 12ZM15.5 12A3.5 3.5 0 1 1 8.5 12A3.5 3.5 0 1 1 15.5 12"),
    Microphone("M9 6A3 3 0 0 1 15 6V12A3 3 0 0 1 9 12ZM5 10V12A7 7 0 0 0 19 12V10M12 19V22M9 22H15"),
    Play("M7 4L20 12L7 20Z"), Stop("M5 5H19V19H5Z"), Pause("M8 5V19 M16 5V19"),
    Link("M10 7L12 5C18-1 25 6 19 12L16 15 M8 9L5 12C-1 18 6 25 12 19L14 17 M8 16L16 8"),
    Copy("M8 8H20V21H8ZM5 16H3V3H15V5"),
    Split("M3 4H21V20H3ZM12 4V20M6 8H9M6 11H9M15 8H18"),
    Lock("M5 10H19V21H5ZM8 10V7A4 4 0 0 1 16 7V10M12 14V17"),
    Restore("M3 9A9 9 0 1 1 4 17 M3 4V9H8 M12 7V12L16 14"),
    Zoom("M17.5 10.5A7 7 0 1 1 3.5 10.5A7 7 0 1 1 17.5 10.5 M16 16L21 21M7 10.5H14M10.5 7V14"),
    Rotate("M12 3H4V11 M4 3L8 7A8 8 0 1 1 4 15M10 10H16V16H10Z"),
    Crop("M6 2V18H22 M2 6H18V22"), Tag("M3 3H12L21 12L12 21L3 12ZM7 7L8 8"),
    Options("M12 3A9 9 0 1 0 12 21A9 9 0 1 0 12 3 M12 11V17M12 7V7.6")
}

internal val Tool.icon get() = Symbol.valueOf(name)

@Composable
internal fun Mark(symbol: Symbol, tint: Color = CoTokens.Color.label1.current, filled: Boolean = false,
                  size: Dp = 24.dp, ink: Color? = null) {
    val data = if (filled) symbol.solid ?: symbol.line else symbol.line
    val path = remember(data) { PathParser().parsePathString(data).toPath().apply { fillType = PathFillType.EvenOdd } }
    Canvas(Modifier.size(size)) {
        scale(this.size.width / 24f, pivot = Offset.Zero) {
            if (ink != null) when (symbol) {
                Symbol.Pen -> drawLine(ink, Offset(9f, 4f), Offset(15f, 4f), 3f)
                Symbol.Fountain -> drawLine(ink, Offset(8f, 4f), Offset(16f, 4f), 3f)
                Symbol.Marker -> drawLine(ink, Offset(7f, 9f), Offset(17f, 9f), 4f)
                Symbol.Ball -> drawLine(ink, Offset(9f, 15f), Offset(18f, 6f), 4f)
                else -> Unit
            }
            if (filled && symbol.solid != null) drawPath(path, tint)
            else drawPath(path, tint, style = Stroke(1.45f, cap = StrokeCap.Round, join = StrokeJoin.Round))
        }
    }
}

internal fun bar(label: String, symbol: Symbol, enabled: Boolean = true, action: () -> Unit) =
    CoBarAction(label, action, enabled = enabled, icon = { Mark(symbol, it) })
internal fun action(label: String, symbol: Symbol, enabled: Boolean = true, click: () -> Unit) =
    CoToolbarAction(label, click, enabled, icon = { Mark(symbol, it) })
internal fun back(click: () -> Unit) = CoBarAction("返回", click, icon = { CoBackIcon(it) })
internal fun textAction(label: String, enabled: Boolean = true, click: () -> Unit) =
    CoBarAction(label, click, text = label, enabled = enabled)
