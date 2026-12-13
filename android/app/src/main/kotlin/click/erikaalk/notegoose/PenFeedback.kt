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
import io.github.yeetingwaterbottle.stylo2.haptics.IPenFeedback
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

private const val HELPER = "io.github.yeetingwaterbottle.stylo2.haptics"

private val Tool.texture: Int get() = when (this) {
    Tool.Pencil -> IPenFeedback.PENCIL
    Tool.Erase, Tool.Partial -> IPenFeedback.ERASER
    Tool.Ball -> IPenFeedback.BALLPEN
    Tool.Pen, Tool.Fountain, Tool.Brush, Tool.Line, Tool.Rectangle, Tool.Ellipse, Tool.Ruler -> IPenFeedback.PEN
    Tool.Marker, Tool.Excerpt -> IPenFeedback.MARKER
    Tool.Hand, Tool.Image, Tool.Text, Tool.Lasso -> IPenFeedback.STOP
}

internal class PenFeedback(private val context: Context, private val scope: CoroutineScope) : ServiceConnection {
    private val target = Intent().setClassName(HELPER, "$HELPER.PenFeedbackService")
    private val prefs = context.getSharedPreferences("pen", Context.MODE_PRIVATE)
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

    fun enable(on: Boolean) {
        if (!on) release()
        enabled = on
        prefs.edit().putBoolean("feedback", on).apply()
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
        val texture = selected.texture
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
        if (!enabled || !canvas || tool.texture == IPenFeedback.STOP) return
        val api = service ?: return
        if (!api.asBinder().isBinderAlive) return
        current = tool.texture
        api.contact(current)
    }

    fun stop() {
        if (current == IPenFeedback.STOP) return
        current = IPenFeedback.STOP
        service?.takeIf { it.asBinder().isBinderAlive }?.contact(IPenFeedback.STOP)
    }
}
