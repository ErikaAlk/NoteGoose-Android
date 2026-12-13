package click.erikaalk.notegoose

import android.content.SharedPreferences
import android.util.Base64
import androidx.compose.runtime.*

internal enum class Edge(val title: String, val vertical: Boolean) {
    Top("顶部", false), Bottom("底部", false), Left("左侧", true), Right("右侧", true)
}

internal data class TrayPlace(val edge: Edge? = Edge.Left, val vertical: Boolean = true,
                              val x: Float = 0f, val y: Float = .5f)

internal data class PenSlot(val id: String, val style: BrushStyle)
internal data class PenGroup(val id: String, val title: String, val pens: List<PenSlot>)

private fun defaultGroup(title: String, colors: List<String>) = PenGroup(uuid(), title, colors.map {
    PenSlot(uuid(), Tool.Fountain.defaults.copy(width = .45f / MM_PER_POINT, color = it, smoothing = .2f))
})

internal class Writing(private val prefs: SharedPreferences, book: String) {
    private val key = "tray.$book"
    private val saved = prefs.getString("trays", null)?.let { Base64.decode(it, Base64.NO_WRAP).fields() }
    var groups: List<PenGroup> by mutableStateOf(saved?.list("groups")?.map { g ->
        PenGroup(g.id, g.text("title"), g.list("pens").map { PenSlot(it.id, BrushStyle.read(it)) })
    } ?: listOf(
        defaultGroup("浅色纸", listOf("graphite.v1", "green.v1", "#C58900", "red.v1", "blue.v1")),
        defaultGroup("深色纸", listOf("#FFFFFF", "#67DB9A", "#FFE575", "#FF7777", "#6BB6FF"))
    ))
        private set
    var group: PenGroup by mutableStateOf(groups.firstOrNull { it.id == prefs.getString(key, null) } ?: groups.first())
        private set
    var current by mutableStateOf(group.pens.find { it.id == prefs.getString("$key.${group.id}", null) })
        private set
    var followsPaper = prefs.getBoolean("$key.followPaper", false)
        private set
    var edge by mutableStateOf(Edge.valueOf(prefs.getString("dock", null) ?: Edge.Top.name))
        private set
    var place by mutableStateOf(TrayPlace(prefs.getString("trayEdge", "Left")!!.takeIf { it.isNotEmpty() }?.let(Edge::valueOf),
        prefs.getBoolean("trayVertical", true), prefs.getFloat("trayX", 0f), prefs.getFloat("trayY", .5f)))
        private set
    var collapsed by mutableStateOf(prefs.getBoolean("collapsed", false))
        private set
    var eraser by mutableStateOf(Tool.valueOf(prefs.getString("eraser", null) ?: Tool.Erase.name))
        private set
    var sensitivity by mutableFloatStateOf(prefs.getFloat("sensitivity", 20f))
        private set
    var options: Set<Option> by mutableStateOf(Option.entries.filterTo(mutableSetOf()) { prefs.getBoolean(it.name, it.initial) })
        private set

    init { if (saved == null) save() }
    private fun save() {
        val data = fields("groups" to groups.map { g -> fields("id" to g.id, "title" to g.title,
            "pens" to g.pens.map { it.style.stored().update("id" to it.id) }) })
        prefs.edit().putString("trays", Base64.encodeToString(data.binary(), Base64.NO_WRAP)).apply()
    }
    fun dock(value: Edge) {
        edge = value
        prefs.edit().putString("dock", value.name).apply()
    }
    fun move(value: TrayPlace) {
        place = value
        prefs.edit().putString("trayEdge", value.edge?.name.orEmpty()).putBoolean("trayVertical", value.vertical)
            .putFloat("trayX", value.x).putFloat("trayY", value.y).apply()
    }
    fun collapse() {
        collapsed = !collapsed
        prefs.edit().putBoolean("collapsed", collapsed).apply()
    }
    fun eraser(value: Tool) {
        eraser = value
        prefs.edit().putString("eraser", value.name).apply()
    }
    fun sensitivity(value: Float) {
        sensitivity = value
        prefs.edit().putFloat("sensitivity", value).apply()
    }
    fun option(option: Option, on: Boolean) {
        options = if (on) options + option else options - option
        prefs.edit().putBoolean(option.name, on).apply()
    }
    fun choose(pen: PenSlot?) {
        require(pen == null || pen in group.pens)
        followsPaper = false
        current = pen
        prefs.edit().remove("$key.followPaper").putString(key, group.id).putString("$key.${group.id}", pen?.id).apply()
    }
    fun paperPen(dark: Boolean): BrushStyle {
        if (!followsPaper) {
            followsPaper = true
            prefs.edit().putBoolean("$key.followPaper", true).apply()
        }
        // 分组可以重命名或重排，按墨水亮度选择深浅纸上最清晰的普通笔。
        fun brightness(pen: PenSlot) = android.graphics.Color.luminance(inkColor(pen.style.color))
        val pen = groups.flatMap { it.pens }.filter { it.style.tool != Tool.Marker }
            .maxByOrNull { if (dark) brightness(it) else -brightness(it) }
        if (pen == null || dark && brightness(pen) < .35f || !dark && brightness(pen) > .25f) {
            current = null
            return Tool.Fountain.defaults.copy(color = if (dark) "#FFFFFF" else "graphite.v1", width = .45f / MM_PER_POINT)
        }
        group = groups.first { pen in it.pens }
        current = pen
        return pen.style
    }
    fun switch(to: PenGroup): PenSlot {
        group = to
        return to.pens.find { it.id == prefs.getString("$key.${to.id}", null) } ?: to.pens.first()
    }
    fun update(pens: List<PenSlot>, title: String = group.title) {
        require(pens.isNotEmpty())
        group = group.copy(pens = pens, title = title)
        groups = groups.map { if (it.id == group.id) group else it }
        current = pens.find { it.id == current?.id }
        save()
    }
    fun duplicate(title: String): PenSlot {
        val copy = PenGroup(uuid(), title, group.pens.map { it.copy(id = uuid()) })
        groups += copy
        save()
        return switch(copy)
    }
    fun remove(): PenSlot {
        require(groups.size > 1)
        groups -= group
        save()
        return switch(groups.first())
    }
}

internal enum class Option(val title: String, val initial: Boolean = true) {
    Pressure("压感橡皮"), Return("擦后返回原笔"), Shape("一笔成型"), Force("成型粗细跟随压感"),
    DoublePen("笔身双击切换套索"), DoubleFinger("单指双击缩放", false), Free("纸张自由移动"),
    Swipe("滑动新增页面"), Continue("自动新增页面")
}
