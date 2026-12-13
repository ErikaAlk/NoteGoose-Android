package click.erikaalk.notegoose

import android.util.Rational
import com.arthenica.ffmpegkit.FFmpegKit
import com.arthenica.ffmpegkit.FFprobeKit
import com.arthenica.ffmpegkit.ReturnCode
import org.json.JSONObject
import java.io.File
import java.util.Properties
import kotlin.math.roundToLong

internal val audioContainers = setOf("m4a", "mp3", "aac", "aiff", "caf", "wav")
internal data class AudioMetadata(val container: String, val durationMS: Long)

// 限定为本地单一音频文件。格式由解复用器识别，文件名可以没有后缀。
private fun File.audioInput() = arrayOf("-protocol_whitelist", "file", "-format_whitelist",
    "mov,mp3,aac,aiff,caf,wav", "-i", absolutePath)

internal fun File.inspectAudio(): AudioMetadata {
    val result = FFprobeKit.executeWithArguments(arrayOf("-v", "quiet", "-of", "json",
        "-select_streams", "a:0", "-show_entries",
        "format=format_name:stream=sample_rate,duration_ts,time_base", *audioInput()))
    require(ReturnCode.isSuccess(result.returnCode)) { "无法读取音频，请检查原件和格式" }
    val info = JSONObject(result.output)
    val format = info.getJSONObject("format").getString("format_name")
    val container = when (format) {
        "mov,mp4,m4a,3gp,3g2,mj2" -> "m4a"
        else -> format
    }
    require(container in audioContainers) { "不支持此音频格式" }
    val streams = info.getJSONArray("streams")
    require(streams.length() == 1) { "文件中缺少音轨" }
    val track = streams.getJSONObject(0)
    val rate = track.getInt("sample_rate").also { require(it > 0) }
    val frames = if (container == "mp3" || container == "aac") {
        // 裸音频的时长可能由码率估算。使用最后一帧的起始采样位置与实际采样数。
        parentFile!!.stage { dir ->
            val progress = dir.resolve("timing.properties")
            val decode = FFmpegKit.executeWithArguments(arrayOf("-v", "error", "-nostdin", *audioInput(),
                "-map", "0:a:0", "-stats_enc_pre", progress.absolutePath,
                "-stats_enc_pre_fmt", "start={sn}\nlength={samp}", "-f", "null", "-"))
            require(ReturnCode.isSuccess(decode.returnCode)) { "无法解码音频" }
            val clock = Properties().apply { progress.inputStream().buffered().use(::load) }
            Math.addExact(clock.getProperty("start").toLong(), clock.getProperty("length").toLong())
        }
    } else {
        val unit = Rational.parseRational(track.getString("time_base"))
        val ticks = track.getLong("duration_ts")
        require(ticks > 0 && unit.isFinite && unit.toDouble() > 0)
        (ticks * rate.toDouble() * unit.toDouble()).roundToLong()
    }
    val duration = (frames.toDouble() / rate * 1000).roundToLong()
    require(duration > 0) { "音频时长无效" }
    return AudioMetadata(container, duration)
}

internal fun File.clip(dir: File, name: String): Fields {
    val meta = inspectAudio()
    val hash = sha()
    publish(dir.media("audio", hash))
    return fields("name" to name, "id" to uuid(), "resource" to fields("hash" to hash,
        "durationMS" to meta.durationMS, "container" to meta.container))
}

// 保留原始文件供导出，播放时把 Core Audio 和 AIFF 音轨送入系统播放器。
internal fun File.decodeWave(output: File) {
    val result = FFmpegKit.executeWithArguments(arrayOf("-v", "error", "-nostdin", *audioInput(),
        "-map", "0:a:0", "-c:a", "pcm_s16le", "-f", "wav", output.absolutePath))
    require(ReturnCode.isSuccess(result.returnCode)) { "无法解码音频" }
}
