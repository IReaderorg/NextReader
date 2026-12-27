package dev.nextreader.app.speech

import android.media.AudioAttributes
import android.media.MediaDataSource
import android.media.MediaPlayer
import android.media.PlaybackParams
import io.flutter.plugin.common.MethodChannel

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
            media.setOnPreparedListener {
                if (current == id) {
                    // Applying playback parameters can itself start audio.
                    // Expiry may have already cancelled and released this player.
                    if (!canStart(id)) {
                        if (current == id) cancel()
                        return@setOnPreparedListener
                    }
                    try {
                        started = true
                        media.playbackParams = parameters()
                        media.start()
                        ready(id)
                    } catch (_: RuntimeException) {
                        failed(id)
                    }
                }
            }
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
        if (!started) return
        try {
            player?.playbackParams = parameters()
        } catch (_: RuntimeException) {
            failed(id)
        }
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
        runCatching { previous?.release() }
        // A decoder may fail before taking ownership of its data source.
        // Drop the buffer even when MediaPlayer never calls close().
        buffer?.close()
        buffer = null
    }

    fun release() {
        cancel()
        runCatching { channel?.invokeMethod("releaseSynthesis", mapOf("renderer" to token)) }
    }
}
