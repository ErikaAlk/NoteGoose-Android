package click.erikaalk.notegoose

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.content.pm.PackageManager
import android.os.IBinder
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.content.edit
import io.github.yeetingwaterbottle.stylo2.haptics.IPenFeedback
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

private const val HELPER = "io.github.yeetingwaterbottle.stylo2.haptics"

internal enum class PenTexture(val title: String, val code: Int) {
    Pencil("铅笔", IPenFeedback.PENCIL), Ball("圆珠笔", IPenFeedback.BALLPEN),
    Pen("钢笔", IPenFeedback.PEN), Eraser("橡皮", IPenFeedback.ERASER),
    Marker("荧光笔", IPenFeedback.MARKER), Off("关闭", IPenFeedback.STOP)
}

internal val Tool.defaultTexture: PenTexture get() = when (this) {
    Tool.Pencil -> PenTexture.Pencil
    Tool.Erase, Tool.Partial -> PenTexture.Eraser
    Tool.Ball -> PenTexture.Ball
    Tool.Pen, Tool.Fountain, Tool.Brush, Tool.Line, Tool.Rectangle, Tool.Ellipse, Tool.Ruler -> PenTexture.Pen
    Tool.Marker, Tool.Excerpt -> PenTexture.Marker
    Tool.Hand, Tool.Image, Tool.Text, Tool.Lasso -> PenTexture.Off
}

private val Tool.textureTool get() = if (this == Tool.Excerpt) Tool.Marker else this

internal class PenFeedback(private val context: Context, private val scope: CoroutineScope) : ServiceConnection {
    private val target = Intent().setClassName(HELPER, "$HELPER.PenFeedbackService")
    private val prefs = context.getSharedPreferences("pen", Context.MODE_PRIVATE)
    private val textures = Tool.entries.associateWith { tool ->
        val key = "texture.${tool.name}"
        PenTexture.valueOf(checkNotNull(prefs.getString(key, tool.defaultTexture.name)))
    }.toMutableMap()
    private var bound = false
    private var service: IPenFeedback? = null
    private var current = IPenFeedback.STOP
    private var checkStatus: Job? = null
    private val commands = Dispatchers.IO.limitedParallelism(1)
    private var selected = Tool.Hand
    private var canvas = false
    var status by mutableStateOf("正在检查手写笔")
        private set
    var installed by mutableStateOf(false)
        private set
    var enabled by mutableStateOf(prefs.getBoolean("feedback", true))
        private set

    fun texture(tool: Tool) = textures.getValue(tool.textureTool)

    fun configure(tool: Tool, value: PenTexture) {
        val target = tool.textureTool
        require(target.defaultTexture != PenTexture.Off)
        if (texture(target) == value) return
        textures[target] = value
        val key = "texture.${target.name}"
        prefs.edit {
            if (value == target.defaultTexture) remove(key) else putString(key, value.name)
        }
        if (selected.textureTool == target) refresh()
    }

    suspend fun markerSupport(): Boolean? {
        val api = service ?: return null
        val result = withContext(commands) {
            if (api.asBinder().isBinderAlive) api.status(IPenFeedback.MARKER) else IPenFeedback.SERVICE_OFF
        }
        return when (result) {
            IPenFeedback.READY -> true
            IPenFeedback.UNSUPPORTED -> false
            else -> null
        }
    }

    fun enable(on: Boolean) {
        if (!on) release()
        enabled = on
        prefs.edit { putBoolean("feedback", on) }
        refresh()
    }

    fun openSettings() {
        context.startActivity(checkNotNull(context.packageManager.getLaunchIntentForPackage(HELPER)))
    }

    fun connect() {
        if (bound) return
        val packages = context.packageManager
        installed = packages.getLaunchIntentForPackage(HELPER) != null
        status = when {
            !installed -> "未安装 Stylo2 Haptics"
            packages.resolveService(target, 0) == null -> "请更新 Stylo2 Haptics"
            packages.checkSignatures(context.packageName, HELPER) != PackageManager.SIGNATURE_MATCH ||
                context.checkSelfPermission("$HELPER.PEN_FEEDBACK") != PackageManager.PERMISSION_GRANTED -> "辅助应用签名或权限不匹配"
            else -> {
                bound = context.bindService(target, this, Context.BIND_AUTO_CREATE)
                if (!bound) context.unbindService(this)
                if (bound) "正在连接手写笔" else "无法连接辅助应用"
            }
        }
    }

    fun disconnect() {
        stop()
        checkStatus?.cancel()
        if (bound) context.unbindService(this)
        bound = false
        service = null
    }

    override fun onServiceConnected(name: ComponentName, binder: IBinder) {
        service = IPenFeedback.Stub.asInterface(binder)
        refresh()
    }

    override fun onServiceDisconnected(name: ComponentName) {
        current = IPenFeedback.STOP
        checkStatus?.cancel()
        service = null
        status = "辅助应用已断开"
    }

    override fun onBindingDied(name: ComponentName) {
        onServiceDisconnected(name)
        disconnect()
        connect()
    }

    override fun onNullBinding(name: ComponentName) {
        onServiceDisconnected(name)
        disconnect()
    }

    fun select(tool: Tool, active: Boolean) {
        if (canvas && !active) release()
        canvas = active
        selected = tool
        refresh()
    }

    private fun release() {
        stop()
        checkStatus?.cancel()
        val api = service ?: return
        scope.launch(commands) {
            if (api.asBinder().isBinderAlive) api.prepare(IPenFeedback.STOP)
        }
    }

    fun refresh() {
        val api = service ?: return
        checkStatus?.cancel()
        val texture = texture(selected).code
        val preselect = enabled && canvas
        checkStatus = scope.launch {
            val code = withContext(commands) {
                if (preselect) api.prepare(texture) else api.status(texture)
            }
            status = when (code) {
                IPenFeedback.READY -> "手写笔已连接"
                IPenFeedback.MANUAL -> "请在辅助应用开启自动模式"
                IPenFeedback.NOT_ALLOWED -> "请在辅助应用允许墨鹅笔记"
                IPenFeedback.WATCHER_OFF -> "请开启辅助应用的前台检测"
                IPenFeedback.BACKGROUND -> "等待笔记窗口获得焦点"
                IPenFeedback.SERVICE_OFF -> "平板手写笔服务未连接"
                IPenFeedback.PERMISSION_MISSING -> "辅助应用缺少系统手写笔权限"
                IPenFeedback.DISCONNECTED -> "手写笔未连接"
                IPenFeedback.DISABLED -> "系统书写震感已关闭"
                IPenFeedback.UNSUPPORTED -> "手写笔不支持当前震感"
                else -> error("未知的手写笔状态 $code")
            }
        }
    }

    fun start(tool: Tool) {
        if (!enabled || !canvas) return
        val texture = texture(tool).code
        if (texture == IPenFeedback.STOP) return
        val api = service ?: return
        if (!api.asBinder().isBinderAlive) return
        current = texture
        api.contact(current)
    }

    fun stop() {
        if (current == IPenFeedback.STOP) return
        current = IPenFeedback.STOP
        service?.takeIf { it.asBinder().isBinderAlive }?.contact(IPenFeedback.STOP)
    }
}
