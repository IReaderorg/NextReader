package dev.omnira.app.speech

import android.media.AudioAttributes
import android.media.MediaDataSource
import android.media.MediaPlayer
import android.media.PlaybackParams
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

private val mediaReleaseExecutor = Executors.newSingleThreadExecutor { runnable ->
    Thread(runnable, "omnira-tts-media-release").apply { isDaemon = true }
}

// Assigning playback parameters can itself start audio. Use the same
// deadline and utterance check for preparation and live speed/pitch changes.
internal inline fun applyServerPlayback(
    id: String, canStart: (String) -> Boolean, failed: (String) -> Unit, update: () -> Unit,
): Boolean {
    if (!canStart(id)) return false
    return try {
        update()
        true
    } catch (_: RuntimeException) {
        failed(id)
        false
    }
}

/**
 * Audio stays in memory. The Flutter owner checks the book and utterance range
 * and resolves the user-authorized destination. Never pass a URL to MediaPlayer.
 */
internal class ServerAudio(
    private val token: String,
    // The renderer token, cancellation and release belong to this engine.
    private val channel: MethodChannel?,
    private val attributes: AudioAttributes,
    private val options: () -> SpeechOptions,
    private val canStart: (String) -> Boolean,
    private val ready: (String) -> Unit,
    private val completed: (String) -> Unit,
    private val failed: (String) -> Unit,
) {
    private var player: MediaPlayer? = null
    private var buffer: WaveBuffer? = null
    private var current: String? = null
    private var fetching = false
    private var started = false

    fun play(id: String, part: SpeechQueue.Utterance) {
        cancel()
        val bridge = channel ?: return failed(part.id)
        current = part.id
        fetching = true
        val args = mapOf(
            "renderer" to token, "request" to part.id, "id" to id,
            "start" to part.start, "length" to part.text.length,
        )
        try {
            bridge.invokeMethod("synthesize", args, object : MethodChannel.Result {
                override fun success(result: Any?) {
                    if (current != part.id) return
                    fetching = false
                    if (result !is ByteArray || result.size !in 44..6_291_456) {
                        failed(part.id)
                        return
                    }
                    prepare(part.id, result)
                }

                override fun error(code: String, message: String?, details: Any?) = success(null)
                override fun notImplemented() = success(null)
            })
        } catch (_: RuntimeException) {
            failed(part.id)
        }
    }

    private fun prepare(id: String, bytes: ByteArray) {
        try {
            val media = MediaPlayer()
            player = media
            media.setAudioAttributes(attributes)
            val data = WaveBuffer(bytes)
            buffer = data
            media.setDataSource(object : MediaDataSource() {
                override fun getSize() = data.size
                override fun readAt(position: Long, buffer: ByteArray, offset: Int, size: Int) =
                    data.readAt(position, buffer, offset, size)
                override fun close() = data.close()
            })
            media.setOnErrorListener { _, _, _ ->
                if (current == id) failed(id)
                true
            }
            media.setOnCompletionListener {
                if (current == id) {
                    cancel()
                    completed(id)
                }
            }
            media.setOnPreparedListener { updatePlayer(id, starting = true) }
            media.prepareAsync()
        } catch (_: Exception) {
            failed(id)
        }
    }

    private fun parameters(): PlaybackParams {
        val value = options()
        return PlaybackParams().allowDefaults().setSpeed(value.rate).setPitch(value.pitch)
    }

    fun configure() {
        val id = current ?: return
        if (started) updatePlayer(id, starting = false)
    }

    private fun updatePlayer(id: String, starting: Boolean) {
        if (current != id) return
        val media = player ?: return
        val applied = applyServerPlayback(id, canStart, failed) {
            started = true
            media.playbackParams = parameters()
            if (starting) {
                media.start()
                ready(id)
            }
        }
        // Timer expiry or failure can already have released this player.
        if (!applied && current == id) cancel()
    }

    fun cancel() {
        val id = current
        current = null
        if (fetching && id != null) {
            runCatching { channel?.invokeMethod("cancelSynthesis", mapOf("renderer" to token, "request" to id)) }
        }
        fetching = false
        started = false
        val previous = player
        player = null
        val previousBuffer = buffer
        buffer = null
        if (previous != null) {
            // MediaPlayer.release() blocks on mediaserver Binder teardown; run
            // off the main thread so chapter UI stays smooth between utterances.
            mediaReleaseExecutor.execute {
                runCatching { previous.release() }
                previousBuffer?.close()
            }
        } else {
            previousBuffer?.close()
        }
    }

    fun release() {
        cancel()
        runCatching { channel?.invokeMethod("releaseSynthesis", mapOf("renderer" to token)) }
    }
}
