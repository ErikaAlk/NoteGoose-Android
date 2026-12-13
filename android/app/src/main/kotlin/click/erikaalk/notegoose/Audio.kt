package click.erikaalk.notegoose

import android.content.Context
import android.media.MediaPlayer
import android.media.MediaRecorder
import android.os.SystemClock
import android.Manifest
import android.content.pm.PackageManager
import androidx.compose.runtime.*
import com.dd.plist.NSDate
import kotlinx.coroutines.*
import java.io.File
import java.nio.file.Files
import java.util.Date

internal fun clockLabel(ms: Long) = "%02d:%02d".format(ms / 60_000, ms / 1000 % 60)

internal fun File.draftFile(id: String): File {
    require(idPattern.matches(id))
    return resolve("recordings/$id.m4a")
}

internal fun Library.newRecording(book: Book, page: Sheet): String {
    val key = uuid()
    val draft = fields("id" to key, "document" to book.id, "page" to page.id, "created" to NSDate(Date()))
    dir.draftFile(key).parentFile!!.mkdirs()
    db.exec("INSERT INTO recording_drafts VALUES(?,?,?)", key, book.id, draft.binary())
    return key
}

internal fun Library.drafts(id: String) = db.query("SELECT id FROM recording_drafts WHERE doc=? ORDER BY rowid", id) {
    getText(0).also { require(idPattern.matches(it)) }
}

internal fun Library.discardDraft(doc: String, draft: String) {
    require(draft in drafts(doc))
    db.exec("DELETE FROM recording_drafts WHERE doc=? AND id=?", doc, draft)
    Files.deleteIfExists(dir.draftFile(draft).toPath())
}

internal data class Take(val clip: Fields, val cues: List<Fields>) {
    fun attach(book: Book): Book {
        require(book.audio.none { it.id == clip.id })
        val duration = clip.dict("resource").long("durationMS")
        val pages = book.pages.associateBy { it.id }
        val points = cues.mapNotNull {
            val page = pages[it.text("page")] ?: return@mapNotNull null
            val stroke = it.opt("stroke")?.takeIf { id -> page.layers.any { layer -> layer.cueID == id } }
            val time = it.dict("time")
            it.update("stroke" to stroke, "time" to time.update("offsetMS" to time.long("offsetMS").coerceAtMost(duration)))
        }
        return book.copy(audio = book.audio + clip, cues = book.cues + points)
    }
}

internal fun Library.recorded(book: Book, draft: String): Take {
    require(draft in drafts(book.id))
    val original = dir.draftFile(draft)
    require(original.isFile && original.length() > 0) { "录音草稿没有可读取的音频" }
    // 入库事务提交前保留草稿原件，进程中断后仍可从录音面板继续保存。
    val clip = dir.stage { stage ->
        val saved = stage.resolve("take.m4a")
        original.copyTo(saved)
        saved.clip(dir, "录音 ${book.audio.size + 1}").update("id" to draft)
    }
    val cues = db.query("SELECT payload FROM recording_cues WHERE draft=? ORDER BY rowid", draft) { getBlob(0).fields() }
    return Take(clip, cues)
}

internal class Audio(private val context: Context, private val scope: CoroutineScope,
                     private val canFollow: (Editor) -> Boolean,
                     private val addCue: (String, Fields) -> Unit, private val report: (String) -> Unit) {
    private var recorder: MediaRecorder? = null
    private var player: MediaPlayer? = null
    private var clock: Job? = null
    private var started = 0L
    private lateinit var draft: String
    var prepared by mutableStateOf(false)
        private set
    var recording by mutableStateOf(false)
        private set
    var clip by mutableStateOf<Fields?>(null)
        private set
    var playing by mutableStateOf(false)
        private set
    var elapsed by mutableLongStateOf(0L)
        private set
    var highlighted by mutableStateOf<String?>(null)
        private set

    fun mark(page: String, stroke: String?) {
        if (recording) addCue(draft, fields("id" to uuid(), "page" to page, "stroke" to stroke,
            "time" to fields("clip" to draft, "offsetMS" to (SystemClock.elapsedRealtime() - started))))
    }
    fun record(page: String, dir: File, key: String) {
        stop()
        require(!recording && context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED)
        draft = key
        val mic = MediaRecorder(context)
        try {
            mic.setAudioSource(MediaRecorder.AudioSource.MIC)
            mic.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
            mic.setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
            mic.setAudioEncodingBitRate(128000)
            mic.setAudioSamplingRate(44100)
            mic.setOutputFile(dir.draftFile(key))
            mic.prepare()
            mic.start()
            recorder = mic
        } finally {
            if (recorder !== mic) mic.release()
        }
        started = SystemClock.elapsedRealtime()
        recording = true
        mark(page, null)
        clock = scope.launch {
            while (isActive) {
                elapsed = SystemClock.elapsedRealtime() - started
                delay(100)
            }
        }
    }

    fun finish(): String {
        val mic = checkNotNull(recorder)
        clock?.cancel()
        try {
            mic.stop()
        } finally {
            mic.release()
            recorder = null
            recording = false
            elapsed = 0
        }
        return draft
    }

    fun play(source: File, editor: Editor, audio: Fields, offset: Long) {
        require(!recording)
        stop()
        val timeline = editor.book.visibleCues.filter { it.dict("time").text("clip") == audio.id }
            .sortedBy { it.dict("time").long("offsetMS") }
        val speaker = MediaPlayer()
        try {
            source.inputStream().use { speaker.setDataSource(it.fd) }
            player = speaker
            clip = audio
        } finally {
            if (player !== speaker) speaker.release()
        }
        speaker.setOnCompletionListener { if (it === player) stop() }
        speaker.setOnErrorListener { failed, _, _ ->
            if (failed === player) {
                stop()
                report("无法播放此录音")
            }
            true
        }
        speaker.setOnPreparedListener {
            if (it !== player) return@setOnPreparedListener
            prepared = true
            it.seekTo(offset, MediaPlayer.SEEK_CLOSEST)
            it.start()
            playing = true
            clock = scope.launch {
                var last: String? = null
                while (isActive) {
                    elapsed = speaker.currentPosition.toLong()
                    val cue = timeline.lastOrNull { event -> event.dict("time").long("offsetMS") <= elapsed }
                    if (last != cue?.id && canFollow(editor)) {
                        last = cue?.id
                        val at = editor.book.pages.indexOfFirst { page -> page.id == cue?.opt("page") }
                        if (at >= 0 && at != editor.index) editor.go(at)
                        highlighted = cue?.opt("stroke")
                    }
                    delay(60)
                }
            }
        }
        speaker.prepareAsync()
    }
    fun toggle() {
        if (!prepared) return
        val active = checkNotNull(player)
        if (playing) active.pause() else active.start()
        playing = !playing
    }
    fun seek(time: Long) {
        if (prepared) checkNotNull(player).seekTo(time, MediaPlayer.SEEK_CLOSEST)
    }
    fun stop() {
        if (player == null) return
        clock?.cancel()
        prepared = false
        player?.release()
        player = null
        clip = null
        playing = false
        highlighted = null
        elapsed = 0L
    }
}
