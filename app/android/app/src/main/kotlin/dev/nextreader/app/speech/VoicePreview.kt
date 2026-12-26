package dev.nextreader.app.speech

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioManager
import android.os.Handler
import android.os.Looper
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import androidx.core.content.ContextCompat
import androidx.media3.common.util.UnstableApi
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

/** One foreground sample. No service, playback session or saved voice is involved. */
@androidx.annotation.OptIn(UnstableApi::class)
internal class VoicePreview private constructor(
    private val context: Context,
    private val request: String,
    private val engine: String,
    private val expected: DeviceVoice,
    text: String,
    result: MethodChannel.Result,
) : UtteranceProgressListener() {
    companion object {
        private val token = Regex("[A-Za-z0-9._:-]{1,96}")
        private const val UTTERANCE = "preview"
        // All engine calls, including shutdown, run in order off the UI thread.
        // A slow provider cannot spawn more workers on repeated cancellation.
        private val worker = ThreadPoolExecutor(
            1, 1, 10L, TimeUnit.SECONDS, LinkedBlockingQueue(),
        ).apply { allowCoreThreadTimeOut(true) }

        fun requestId(args: Map<*, *>) = (args["requestId"] as? String)?.takeIf(token::matches)

        private fun reading() = SpeechHost.pending != null || SpeechHost.service?.hasPlayback == true

        fun start(context: Context, args: Map<*, *>, result: MethodChannel.Result, foreground: Boolean) {
            val id = requestId(args)
            val engine = args["engine"] as? String
            val voice = args["voice"] as? String
            val tag = args["tag"] as? String
            val online = args["online"] as? Boolean
            val text = args["text"] as? String
            if (id == null || engine == null || engine.length > 255 || engine.isBlank() ||
                voice == null || voice.length > 512 || voice.isBlank() ||
                tag == null || tag.length > 255 || tag.isBlank() ||
                online == null || text == null || text.length > 500 || text.isBlank() || '\u0000' in text
            ) {
                return result.error("invalid_argument", null, null)
            }
            if (!foreground) return result.error("speech_unavailable", null, null)
            if (reading() || SpeechHost.preview != null || worker.queue.size > 1) {
                return result.error("speech_busy", null, null)
            }
            val preview = VoicePreview(context, id, engine, DeviceVoice(voice, tag, "", online), text, result)
            SpeechHost.preview = preview
            preview.open()
        }
    }

    private val main = Handler(Looper.getMainLooper())
    private val timeout = Runnable { finish(null) }
    private val audio = SpeechAudio(context, { cancel() }, temporary = true) {}
    private var reply: MethodChannel.Result? = result
    private var initialized = false
    @Volatile private var closed = false
    @Volatile private var sample: String? = text
    private var client: TextToSpeech? = null // worker only
    private val outputChange = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY) cancel()
        }
    }

    private fun dispatch(operation: () -> Unit) {
        if (closed) return
        worker.execute {
            if (!closed) {
                try {
                    operation()
                } catch (_: RuntimeException) {
                    main.post { finish(null) }
                }
            }
        }
    }

    private fun open() {
        // The speech service need not be running. A disconnect while this
        // engine is loading must also cancel the pending sample.
        try {
            ContextCompat.registerReceiver(
                context, outputChange, IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY),
                ContextCompat.RECEIVER_NOT_EXPORTED,
            )
        } catch (_: RuntimeException) {
            return finish(null)
        }
        main.postDelayed(timeout, 60_000L)
        dispatch {
            check(engine in context.speechEngines())
            if (!closed) {
                client = context.speechClient(engine) { status ->
                    // onInit may run before the constructor returns. Queue
                    // preparation behind construction on the same worker.
                    main.post { ready(status) }
                }
            }
        }
    }

    private fun ready(status: Int) {
        if (closed || initialized) return
        initialized = true
        if (status != TextToSpeech.SUCCESS) return finish(null)
        dispatch {
            val tts = checkNotNull(client)
            check(tts.matchesEngine(engine) && engine in context.speechEngines())
            val target = tts.voices.orEmpty().singleOrNull { it.name == expected.id }
            check(target != null && expected.matches(target.describe()))
            check(tts.setVoice(target) == TextToSpeech.SUCCESS)
            check(tts.setAudioAttributes(audio.attributes) == TextToSpeech.SUCCESS)
            check(tts.setOnUtteranceProgressListener(this) == TextToSpeech.SUCCESS)
            main.post { play() }
        }
    }

    private fun play() {
        if (closed) return
        if (reading() || SpeechHost.preview !== this) return cancel()
        if (!audio.acquire()) return finish(null)
        dispatch {
            val tts = checkNotNull(client)
            check(expected.matches(tts.voice?.describe()) && tts.matchesEngine(engine))
            val text = sample ?: return@dispatch
            sample = null
            if (!closed) {
                check(tts.speak(text, TextToSpeech.QUEUE_ADD, null, UTTERANCE) == TextToSpeech.SUCCESS)
            }
        }
    }

    fun cancel(id: String = request) {
        if (id == request) finish(false)
    }

    override fun onStart(id: String) = Unit
    override fun onDone(id: String) = report(id, true)
    override fun onStop(id: String, interrupted: Boolean) = report(id, false)

    @Deprecated("Required by Android's older speech callback contract")
    override fun onError(id: String) = report(id, null)
    override fun onError(id: String, errorCode: Int) = report(id, null)

    private fun report(id: String, completed: Boolean?) {
        if (id == UTTERANCE) main.post { finish(completed) }
    }

    private fun finish(completed: Boolean?) {
        val result = reply ?: return
        closed = true
        reply = null
        sample = null
        main.removeCallbacks(timeout)
        runCatching { context.unregisterReceiver(outputChange) }
        if (SpeechHost.preview === this) SpeechHost.preview = null
        audio.abandon()
        worker.execute {
            val tts = client
            client = null
            if (completed != true) runCatching { tts?.stop() }
            runCatching { tts?.shutdown() }
        }
        if (completed == null) result.error("speech_unavailable", null, null)
        else result.success(completed)
    }
}
