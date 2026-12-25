package dev.nextreader.app.speech

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioManager
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import androidx.core.content.ContextCompat
import androidx.media3.common.util.UnstableApi
import androidx.media3.session.MediaSession
import androidx.media3.session.MediaSessionService
import dev.nextreader.app.MainActivity

internal const val START_SPEECH = "dev.nextreader.app.speech.START"

/** Speech and media controls outlive Flutter's activity and method channels. */
@androidx.annotation.OptIn(UnstableApi::class)
class SpeechService : MediaSessionService() {
    private lateinit var player: SpeechPlayer
    private lateinit var media: MediaSession
    private lateinit var audio: SpeechAudio
    private val focus = FocusPolicy()
    private val main = Handler(Looper.getMainLooper())
    private var engine: TextToSpeech? = null
    private var server: ServerAudio? = null
    private var playback: PlaybackSession? = null
    private var voices = emptyMap<String, String>()
    private var generation = 0L
    private var initialized = false
    private var closed = false
    private var timerEnd = 0L
    private var lastRangeUpdate = 0L
    private var lastSave = 0L
    private val prefs by lazy { getSharedPreferences("narration", Context.MODE_PRIVATE) }

    private fun savePosition() {
        val session = playback?.takeIf { it.canSavePosition } ?: return
        val position = session.bookmark
        SpeechHost.store(prefs, session.chapter, position.takeIf {
            it.offset in 1 until session.chapter.text.length
        })
        lastSave = SystemClock.elapsedRealtime()
    }

    internal fun forgetPosition() {
        playback?.forgetPosition()
    }

    private val stalled = Runnable {
        end("The speech engine stopped responding. Try a different voice.")
    }

    private val timeout = Runnable { end("Android could not load a speech engine. Check your voice settings.") }
    private val timer = Runnable {
        SpeechHost.options = SpeechHost.options.copy(minutes = 0)
        timerEnd = 0
        SpeechHost.setPlaying(false)
    }
    private val outputChange = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY) SpeechHost.setPlaying(false)
        }
    }

    override fun onCreate() {
        super.onCreate()
        audio = SpeechAudio(this, ::interrupt) {
            if (focus.resumeOnGain() && SpeechHost.pending == null) setPlaying(true)
        }
        player = SpeechPlayer(SpeechHost::setPlaying, ::seek, SpeechHost::stop)
        val activity = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        media = MediaSession.Builder(this, player).setSessionActivity(activity).build()
        addSession(media)
        ContextCompat.registerReceiver(
            this, outputChange, IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY),
            ContextCompat.RECEIVER_NOT_EXPORTED,
        )
        SpeechHost.restore(prefs)
        SpeechHost.service = this
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaSession? =
        if (controllerInfo.isTrusted || controllerInfo.packageName == packageName) media else null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action != START_SPEECH) return super.onStartCommand(intent, flags, startId)
        val pending = SpeechHost.pending
        if (pending == null) {
            // Stop can win the race with delivery of the start command.
            if (playback == null) stopSelfResult(startId)
            return START_NOT_STICKY
        }
        SpeechHost.pending = null
        val chapter = pending.chapter
        if (!pending.playWhenReady) abandonFocus()
        savePosition()
        playback?.pause()
        main.removeCallbacks(stalled)
        haltAudio()
        if (server != null || chapter.renderer != null) disconnect()
        val token = chapter.renderer
        if (token != null) {
            server = ServerAudio(
                token, { SpeechHost.synthesis }, audio.attributes, { SpeechHost.options },
                ::onAudioPrepared, listener::onDone, ::onAudioFailure,
            )
            initialized = true
        }
        playback = pending.open(SpeechHost.saved(chapter), initialized, focus)
        update()
        if (timerEnd == 0L) scheduleTimer()
        if (initialized) {
            speak()
        } else if (engine == null) {
            connect()
        }
        return START_NOT_STICKY
    }

    internal fun detachServer() {
        playback?.clearLocal()
        if (server != null) end("The speech server session closed. Reopen the player to reconnect.")
    }

    private fun haltAudio() {
        server?.cancel()
        engine?.stop()
    }

    private fun disconnect() {
        server?.release()
        server = null
        generation++
        main.removeCallbacks(timeout)
        main.removeCallbacks(stalled)
        initialized = false
        voices = emptyMap()
        val previous = engine
        engine = null
        runCatching { previous?.stop() }
        runCatching { previous?.shutdown() }
    }

    private fun connect() {
        val token = ++generation
        main.postDelayed(timeout, 15_000)
        try {
            val selected = SpeechHost.options.engine.ifEmpty { null }
            if (selected != null && selected !in applicationContext.speechEngines()) {
                end("This speech engine was removed. Select another voice.")
                return
            }
            engine = TextToSpeech(applicationContext, { status ->
                main.post {
                    if (!closed && token == generation && playback != null) {
                        try {
                            onReady(status)
                        } catch (_: RuntimeException) {
                            end("Could not load this engine. Choose another voice.")
                        }
                    }
                }
            }, selected)
        } catch (_: RuntimeException) {
            end("No Android speech engine is available.")
        }
    }

    private fun applyVoice(tts: TextToSpeech): Boolean {
        val options = SpeechHost.options
        val selected = tts.applySelectedVoice(options) ?: return false
        voices = mapOf(selected.id to "${selected.language} · ${selected.id}")
        SpeechHost.options = options.copy(voice = selected.id)
        return true
    }

    private fun onReady(status: Int) {
        val tts = engine
        if (status != TextToSpeech.SUCCESS || tts == null) {
            end("Set up a text-to-speech engine in Android settings.")
            return
        }
        main.removeCallbacks(timeout)
        tts.setAudioAttributes(audio.attributes)
        tts.setOnUtteranceProgressListener(listener)
        if (!applyVoice(tts)) {
            end("Choose an installed offline voice or confirm an online voice first.")
            return
        }
        tts.setSpeechRate(SpeechHost.options.rate)
        tts.setPitch(SpeechHost.options.pitch)
        initialized = true
        playback?.ready = true
        update()
        speak()
    }

    internal fun configure(previous: SpeechOptions, resetTimer: Boolean) {
        val next = SpeechHost.options
        if (next.online) {
            playback?.clearLocal()
            if (playback?.chapter?.localOnly == true) {
                end()
                return
            }
        }
        if (resetTimer) scheduleTimer()
        if (previous.copy(minutes = next.minutes) == next) return
        server?.let {
            it.configure()
            return
        }
        if (previous.engine != next.engine) {
            val session = playback ?: return
            val resume = session.playWhenReady
            session.pause()
            session.ready = false
            disconnect()
            abandonFocus()
            if (resume) session.resume()
            update()
            connect()
            return
        }
        if (!initialized) return
        val tts = engine ?: return
        val session = playback ?: return
        val resume = session.playWhenReady
        session.pause()
        tts.stop()
        main.removeCallbacks(stalled)
        if ((previous.voice != next.voice || previous.online != next.online) && !applyVoice(tts)) {
            end("Unable to use this voice. Choose another installed voice.")
            return
        }
        tts.setSpeechRate(next.rate)
        tts.setPitch(next.pitch)
        if (resume) session.resume()
        update()
        speak()
    }

    internal fun switchChapter(after: String, chapter: Chapter): Boolean {
        val next = playback?.replace(after, chapter) ?: return false
        main.removeCallbacks(stalled)
        haltAudio()
        SpeechHost.store(prefs, chapter, null)
        playback = next
        update()
        speak()
        return true
    }

    internal fun enqueue(after: String, next: Chapter?) {
        playback?.enqueue(after, next)
    }

    private fun localVoice(): Boolean {
        if (!initialized || server != null || SpeechHost.options.online) return false
        val voice = runCatching { engine?.voice?.describe() }.getOrNull() ?: return false
        return !voice.online && voice.installed && voice.id == SpeechHost.options.voice
    }

    internal fun enqueueLocal(after: String, next: Chapter?): Boolean {
        if (next != null && !localVoice()) return false
        return playback?.enqueueLocal(after, next) == true
    }

    internal fun seek(forward: Boolean) {
        val session = playback ?: return
        if (session.seek(forward)) afterSeek()
    }

    internal fun seekTo(id: String, offset: Int): Boolean {
        if (playback?.seekTo(id, offset) != true) return false
        afterSeek()
        return true
    }

    private fun afterSeek() {
        main.removeCallbacks(stalled)
        haltAudio()
        savePosition()
        update()
        speak()
    }

    private fun scheduleTimer() {
        main.removeCallbacks(timer)
        val duration = SpeechHost.options.minutes * 60_000L
        timerEnd = if (duration == 0L) 0 else SystemClock.elapsedRealtime() + duration
        if (duration > 0) main.postDelayed(timer, duration)
    }

    private fun abandonFocus() {
        focus.userPaused()
        audio.abandon()
    }

    private fun interrupt(transient: Boolean) {
        if (!transient) SpeechHost.pending?.playWhenReady = false
        val session = playback ?: return
        focus.interrupt(transient, session.playWhenReady)
        session.pause()
        main.removeCallbacks(stalled)
        savePosition()
        haltAudio()
        if (!transient) abandonFocus()
        update()
    }

    internal fun setPlaying(value: Boolean) {
        val session = playback ?: return
        if (value) {
            if (!focus.requestPlay()) {
                update()
                return
            }
            session.resume()
            update()
            speak()
        } else {
            session.pause()
            main.removeCallbacks(stalled)
            savePosition()
            haltAudio()
            abandonFocus()
            update()
        }
    }

    private fun speak() {
        val session = playback ?: return
        if (timerEnd != 0L && SystemClock.elapsedRealtime() >= timerEnd) {
            timer.run()
            return
        }
        val part = session.next() ?: return
        if (session.chapter.localOnly && !localVoice()) {
            end()
            return
        }
        if (!audio.acquire()) {
            end("Another app has audio focus. Try again when it finishes.")
            return
        }
        main.removeCallbacks(stalled)
        main.postDelayed(stalled, 180_000)
        server?.let {
            session.preparingAudio = true
            update()
            it.play(session.chapter.id, part)
            return
        }
        if (engine?.speak(part.text, TextToSpeech.QUEUE_FLUSH, null, part.id) != TextToSpeech.SUCCESS) {
            end("Android could not speak this text. Check the selected voice.")
        }
    }

    private fun onAudioPrepared(id: String) {
        val current = playback?.takeIf { it.active(id) } ?: return
        main.removeCallbacks(stalled)
        main.postDelayed(stalled, 200_000)
        current.preparingAudio = false
        update()
    }

    private fun onAudioFailure(id: String) {
        if (playback?.active(id) == true) {
            end("The speech server could not play this passage. Check the endpoint and WAV output.")
        }
    }

    private val listener = object : UtteranceProgressListener() {
        override fun onStart(utteranceId: String) = Unit

        override fun onRangeStart(id: String, start: Int, end: Int, frame: Int) {
            main.post {
                if (playback?.mark(id, start) == true) {
                    val now = SystemClock.elapsedRealtime()
                    if (now - lastRangeUpdate >= 500) {
                        lastRangeUpdate = now
                        if (now - lastSave >= 15_000) savePosition()
                        SpeechHost.publish()
                    }
                }
            }
        }

        override fun onDone(id: String) {
            main.post {
                val session = playback ?: return@post
                if (!session.complete(id)) return@post
                main.removeCallbacks(stalled)
                if (session.phase == "idle") {
                    val next = session.takeNextChapter()
                    if (next == null || next.localOnly && !localVoice()) {
                        end()
                        return@post
                    }
                    // Retain the existing engine, media session, focus and sleep deadline.
                    SpeechHost.store(prefs, session.chapter, null)
                    playback = PlaybackSession(next).apply { ready = initialized }
                } else if (SystemClock.elapsedRealtime() - lastSave >= 15_000) {
                    savePosition()
                }
                update()
                speak()
            }
        }

        @Deprecated("Required by Android's older speech callback contract")
        override fun onError(id: String) = reportFailure(id)
        override fun onError(id: String, errorCode: Int) = reportFailure(id)

        private fun reportFailure(id: String) {
            main.post {
                if (playback?.active(id) == true) {
                    end("Speech stopped. Check the voice data or network connection.")
                }
            }
        }
    }

    internal fun snapshot(): Map<String, Any> {
        val current = playback ?: return mapOf("phase" to if (SpeechHost.error == null) "idle" else "failed")
        return current.snapshot(timerEnd, SystemClock.elapsedRealtime()) + mapOf(
            "voices" to voices,
            "resumeOnFocus" to focus.pendingResume,
        )
    }

    private fun update() {
        player.update(playback, focus.pendingResume)
        SpeechHost.publish()
    }

    internal fun end(error: String? = null) {
        SpeechHost.error = error
        SpeechHost.options = SpeechHost.options.copy(minutes = 0)
        savePosition()
        playback = null
        main.removeCallbacks(timer)
        timerEnd = 0L
        disconnect()
        abandonFocus()
        update()
        stopSelf()
    }

    override fun onDestroy() {
        closed = true
        savePosition()
        playback = null
        SpeechHost.options = SpeechHost.options.copy(minutes = 0)
        unregisterReceiver(outputChange)
        main.removeCallbacksAndMessages(null)
        disconnect()
        abandonFocus()
        media.release()
        player.release()
        if (SpeechHost.service === this) {
            SpeechHost.service = null
            SpeechHost.publish()
        }
        super.onDestroy()
    }
}
