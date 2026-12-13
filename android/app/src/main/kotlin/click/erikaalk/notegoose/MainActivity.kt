package click.erikaalk.notegoose

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Bundle
import android.view.KeyEvent
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.viewModels
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.lifecycle.lifecycleScope
import androidx.navigation.NavController
import androidx.navigation.compose.composable
import androidx.navigation.compose.currentBackStackEntryAsState
import androidx.navigation.compose.rememberNavController
import click.erikaalk.coloroskit.CoTheme
import click.erikaalk.coloroskit.components.*
import click.erikaalk.coloroskit.motion.CoNavHost
import click.erikaalk.coloroskit.tokens.CoTokens

class MainActivity : ComponentActivity() {
    private val desk by viewModels<Desk>()
    private val feedback by lazy { PenFeedback(this, lifecycleScope) }

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        enableEdgeToEdge()
        if (state == null) desk.receive(intent)
        setContent { CoTheme { NotebookApp(desk, feedback) } }
    }
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        desk.receive(intent)
    }
    override fun onStart() {
        super.onStart()
        desk.active(true)
        feedback.connect()
    }
    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) feedback.refresh() else feedback.stop()
    }
    override fun onPause() {
        feedback.stop()
        desk.editor?.savePosition()
        super.onPause()
    }
    override fun onStop() {
        feedback.disconnect()
        if (!isChangingConfigurations) desk.active(false)
        super.onStop()
    }
    private var lastButton = -1L
    private var buttonEditor: Editor? = null
    private var beforeButton: Tool? = null
    override fun onKeyDown(keyCode: Int, event: KeyEvent): Boolean {
        val editor = desk.editor
        if (desk.canvasActive && editor != null && !editor.colorInput && desk.panel == null && desk.prompt == null && desk.confirm == null &&
            desk.progress == null && editor.text == null && !editor.interacting && desk.failure == null) {
            when {
                event.isCtrlPressed && keyCode == KeyEvent.KEYCODE_Z -> if (event.isShiftPressed) editor.redo() else editor.undo()
                event.isCtrlPressed && keyCode == KeyEvent.KEYCODE_Y -> editor.redo()
                event.isCtrlPressed && keyCode == KeyEvent.KEYCODE_F -> desk.panel = Panel.Find
                event.isCtrlPressed && keyCode == KeyEvent.KEYCODE_C && editor.selection.isNotEmpty() ->
                    desk.copySelection(editor)
                event.isCtrlPressed && keyCode == KeyEvent.KEYCODE_X && editor.selection.isNotEmpty() ->
                    desk.copySelection(editor, cut = true)
                event.isCtrlPressed && keyCode == KeyEvent.KEYCODE_V && desk.clipboard.isNotEmpty() ->
                    desk.paste(editor)
                keyCode == KeyEvent.KEYCODE_PAGE_DOWN && editor.index < editor.book.pages.lastIndex -> editor.go(editor.index + 1)
                keyCode == KeyEvent.KEYCODE_PAGE_UP && editor.index > 0 -> editor.go(editor.index - 1)
                keyCode == KeyEvent.KEYCODE_STYLUS_BUTTON_PRIMARY && event.repeatCount == 0 -> {
                    if (buttonEditor === editor && event.eventTime - lastButton in 1L..350L &&
                        Option.DoublePen in editor.writing.options) {
                        editor.use(if (beforeButton == Tool.Lasso) editor.previousPen else Tool.Lasso)
                        lastButton = -1L
                    } else {
                        lastButton = event.eventTime
                        buttonEditor = editor
                        beforeButton = editor.tool
                        editor.use(if (editor.tool.isEraser) editor.previousPen else editor.writing.eraser)
                    }
                }
                keyCode == KeyEvent.KEYCODE_STYLUS_BUTTON_SECONDARY && event.repeatCount == 0 -> editor.toggleLasso()
                else -> return super.onKeyDown(keyCode, event)
            }
            return true
        }
        return super.onKeyDown(keyCode, event)
    }
}

internal val screenPanels = setOf(Panel.Settings, Panel.About, Panel.Pages, Panel.Layers, Panel.Outline, Panel.Elements,
    Panel.Versions, Panel.Find, Panel.Libraries, Panel.Split, Panel.Move, Panel.Transfer, Panel.Details, Panel.Notices)

private fun Desk.canShow(panel: Panel) = when (panel) {
    Panel.Settings, Panel.About, Panel.Notices, Panel.Libraries -> true
    Panel.Move -> chosen != null
    Panel.Transfer -> editor != null && movingPages.isNotEmpty()
    else -> editor != null
}

@Composable
private fun NotebookApp(desk: Desk, feedback: PenFeedback) {
    if (desk.opening) {
        Dialogs(desk)
        BackHandler { }
        return
    }
    val nav = rememberNavController()
    val snack = remember { CoSnackBarState() }
    val context = LocalContext.current
    val current by nav.currentBackStackEntryAsState()
    val route = current?.destination?.route
    SideEffect { desk.canvasActive = route == "write" }
    val ed = desk.editor
    val panel = desk.panel
    LaunchedEffect(route, ed?.tool) {
        feedback.select(ed?.tool ?: Tool.Hand, route == "write" && ed != null)
    }
    val url: (Uri) -> Unit = { uri ->
        desk.confirm = Confirm("打开网页", uri.toString(), "打开") {
            val intent = Intent(Intent.ACTION_VIEW, uri).addCategory(Intent.CATEGORY_BROWSABLE)
            if (intent.resolveActivity(context.packageManager) != null) context.startActivity(intent)
            else desk.message = "没有可用的浏览器"
        }
    }
    Transfers(desk)
    LaunchedEffect(ed?.text, panel, desk.prompt, desk.confirm, desk.failure, desk.pick, desk.send) {
        desk.receivePending()
    }
    val activeSection = screenPanels.firstOrNull { it.name == route }
    val valid = activeSection == null || desk.canShow(activeSection)
    LaunchedEffect(ed, route, desk.progress, valid) {
        if (desk.progress != null) return@LaunchedEffect
        when {
            route == "library" && ed != null -> nav.navigate("write") { launchSingleTop = true }
            route == "write" && ed == null -> nav.popBackStack("library", false)
            !valid -> nav.popBackStack()
        }
    }
    DisposableEffect(nav) {
        var old: String? = null
        val listener = NavController.OnDestinationChangedListener { _, destination, _ ->
            val now = destination.route
            if (old == "write" && now == "library" && desk.editor != null) desk.leave()
            old = now
        }
        desk.closeSection = { nav.popBackStack() }
        nav.addOnDestinationChangedListener(listener)
        onDispose {
            nav.removeOnDestinationChangedListener(listener)
            desk.closeSection = null
        }
    }
    val wide = with(androidx.compose.ui.platform.LocalDensity.current) {
        androidx.compose.ui.platform.LocalWindowInfo.current.containerSize.width.toDp() >= 840.dp
    }
    LaunchedEffect(panel, wide, route) {
        if (panel in screenPanels) {
            if (wide && route == "write" && desk.reference == null &&
                panel in setOf(Panel.Find, Panel.Outline, Panel.Layers, Panel.Pages)) {
                ed?.pageSelection = null
                desk.sidebar = panel
            } else {
                desk.sidebar = null
                nav.navigate(checkNotNull(panel).name) { launchSingleTop = true }
            }
            desk.panel = null
        }
    }
    LaunchedEffect(desk.message) {
        desk.message?.let {
            snack.show(it)
            if (desk.message == it) desk.message = null
        }
    }
    Box(Modifier.fillMaxSize().background(CoTokens.Color.bgGrouped.current)) {
        CoNavHost(nav, "library", Modifier.fillMaxSize()) {
            composable("library") { LibraryScreen(desk) }
            composable("write") {
                val saved = remember { desk.editor }
                val editor = desk.editor ?: saved
                if (editor != null) key(editor) {
                    val side = desk.sidebar?.takeIf { wide && desk.reference == null }
                    androidx.compose.foundation.layout.Row(Modifier.fillMaxSize()) {
                        if (side != null) key(side) {
                            BackHandler { desk.sidebar = null }
                            Box(Modifier.width(320.dp).fillMaxHeight().blockDuringForm(desk, editor)) {
                                Section(desk, side, feedback, docked = true) { desk.sidebar = null }
                            }
                        }
                        Box(Modifier.weight(1f)) {
                            EditorScreen(desk, editor, feedback, url) { nav.popBackStack() }
                        }
                    }
                }
            }
            for (screen in screenPanels) composable(screen.name) {
                if (desk.canShow(screen)) Section(desk, screen, feedback) { desk.closeSection?.invoke() }
            }
        }
        CoSnackBarHost(snack, Modifier.align(Alignment.BottomCenter).navigationBarsPadding().padding(bottom = 82.dp))
        if (panel != null && panel !in screenPanels && (panel !in editorMenus || panel == Panel.Insert && route == Panel.Pages.name)) {
            key(panel) { SheetPanel(desk, panel) }
        }
        if (ed != null) ed.text?.let { TextPanel(desk, ed, it) }
        Dialogs(desk)
        BackHandler(desk.progress != null) { }
    }
}

@Composable
private fun Transfers(desk: Desk) {
    val context = LocalContext.current
    var waiting by rememberSaveable { mutableStateOf(false) }
    val pick = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        val type = desk.pick
        desk.pick = null
        waiting = false
        if (uri != null && type != null) desk.import(uri, type) else desk.editor?.imagePosition = null
    }
    val tree = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri ->
        desk.requestTree = false
        waiting = false
        if (uri != null) desk.receiveTree(uri)
    }
    val save = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        val output = desk.send
        desk.send = null
        waiting = false
        if (result.resultCode == android.app.Activity.RESULT_OK && output != null)
            result.data?.data?.let { desk.export(output, it) }
    }
    fun record() {
        if (desk.editor != null) desk.startRecording()
    }
    val mic = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        desk.requestMic = false
        waiting = false
        if (granted) record() else desk.message = "录音需要麦克风权限"
    }
    LaunchedEffect(desk.editor?.imagePosition) {
        if (desk.editor?.imagePosition != null) desk.pick = Pick.Image
    }
    LaunchedEffect(desk.pick, desk.send, desk.requestMic, desk.requestTree) {
        if (waiting) return@LaunchedEffect
        val type = desk.pick
        val output = desk.send
        when {
            type != null -> { waiting = true; desk.panel = null; pick.launch(arrayOf(type.mime)) }
            desk.requestTree -> { waiting = true; desk.panel = null; tree.launch(null) }
            desk.requestMic -> {
                if (context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) {
                    desk.requestMic = false
                    record()
                } else {
                    waiting = true
                    mic.launch(Manifest.permission.RECORD_AUDIO)
                }
            }
            output != null -> {
                waiting = true
                desk.panel = null
                val name = output.clip?.text("name") ?: desk.editor?.book?.title ?: desk.libraryName(desk.dir.name)
                val suffix = output.clip?.dict("resource")?.text("container") ?: output.format.suffix
                save.launch(Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
                    .setType(output.format.mime).putExtra(Intent.EXTRA_TITLE, "$name.$suffix"))
            }
        }
    }
}

@Composable
private fun Dialogs(desk: Desk) {
    desk.prompt?.let { prompt ->
        CoAlertDialog(onDismissRequest = { desk.prompt = null }, title = prompt.title,
            buttons = listOf(CoDialogButton("取消") {}, CoDialogButton("确定", CoDialogButtonRole.Recommended,
                enabled = prompt.allowEmpty || prompt.input.isNotBlank()) { prompt.submit(prompt.input.trim()) })) {
            CoTextField(prompt.input, { prompt.input = it }, label = prompt.hint.takeIf { it.isNotBlank() })
        }
    }
    desk.confirm?.let { warning ->
        val role = if (warning.destructive) CoDialogButtonRole.Danger else CoDialogButtonRole.Recommended
        CoAlertDialog(onDismissRequest = { desk.confirm = null }, title = warning.title, message = warning.message,
            buttons = listOf(CoDialogButton("取消") {}, CoDialogButton(warning.action, role, onClick = warning.accept)))
    }
    desk.failure?.let { message ->
        CoAlertDialog({ desk.failure = null }, title = "操作未完成", message = message, buttons = listOf(CoDialogButton("知道了") {}))
    }
    desk.progress?.let { message ->
        Box(Modifier.fillMaxSize().pointerInput(Unit) {
            awaitPointerEventScope {
                while (true) awaitPointerEvent().changes.forEach { it.consume() }
            }
        })
        var delayed by remember(message) { mutableStateOf(false) }
        LaunchedEffect(message) { kotlinx.coroutines.delay(240); delayed = true }
        if (delayed) CoAlertDialog({}, title = message, placement = CoDialogPlacement.Center, dismissEnabled = false) {
            Box(Modifier.fillMaxWidth().padding(16.dp), contentAlignment = Alignment.Center) { CoLoading() }
        }
    }
}
