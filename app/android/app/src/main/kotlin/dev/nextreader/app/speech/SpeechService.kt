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

/** Speech and media controls outlive Flutter's activity and method channels. */
@androidx.annotation.OptIn(UnstableApi::class)
class SpeechService : MediaSessionService() {
    private lateinit var player: SpeechPlayer
    private lateinit var media: MediaSession
    private lateinit var audio: SpeechAudio
    private val focus = FocusPolicy()
    private val main = Handler(Looper.getMainLooper())
    private var engine: TextToSpeech? = null
    private var playback: PlaybackSession? = null
    private var voices = emptyMap<String, String>()
    private var initialized = false
    private var closed = false
    private var timerEnd = 0L
    private var lastRangeUpdate = 0L

    private val timeout = Runnable { end("Android could not load a speech engine. Check your voice settings.") }
    private val timer = Runnable {
        SpeechHost.options = SpeechHost.options.copy(minutes = 0)
        timerEnd = 0
        setPlaying(false)
    }
    private val outputChange = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY) setPlaying(false)
        }
    }

    override fun onCreate() {
        super.onCreate()
        audio = SpeechAudio(this, ::interrupt) {
            if (focus.resumeOnGain()) setPlaying(true)
        }
        player = SpeechPlayer(::setPlaying) { end() }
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
        SpeechHost.service = this
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaSession? =
        if (controllerInfo.isTrusted || controllerInfo.packageName == packageName) media else null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val chapter = SpeechHost.pending ?: return super.onStartCommand(intent, flags, startId)
        SpeechHost.pending = null
        focus.userPaused()
        playback?.pause()
        engine?.stop()
        playback = PlaybackSession(chapter).apply { ready = initialized }
        update()
        if (timerEnd == 0L) scheduleTimer()
        if (initialized) {
            speak()
        } else if (engine == null) {
            main.postDelayed(timeout, 15_000)
            try {
                engine = TextToSpeech(applicationContext) { status ->
                    main.post { if (!closed && playback != null) onReady(status) }
                }
            } catch (_: RuntimeException) {
                end("No Android speech engine is available.")
            }
        }
        return START_NOT_STICKY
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
        val available = tts.voices.orEmpty().sortedWith(
            compareBy({ it.locale.displayName }, { it.name }),
        )
        voices = available.associate {
            val network = if (it.isNetworkConnectionRequired) " · Online" else ""
            it.name to "${it.locale.displayName} · ${it.name}$network"
        }
        val selected = available.firstOrNull { it.name == SpeechHost.options.voice } ?: tts.voice
        if (selected != null) {
            tts.voice = selected
            SpeechHost.options = SpeechHost.options.copy(voice = selected.name)
        }
        tts.setSpeechRate(SpeechHost.options.rate)
        initialized = true
        playback?.ready = true
        update()
        speak()
    }

    internal fun configure(previous: SpeechOptions, resetTimer: Boolean) {
        val next = SpeechHost.options
        if (resetTimer) scheduleTimer()
        if (!initialized || (previous.rate == next.rate && previous.voice == next.voice)) return
        val tts = engine ?: return
        val session = playback ?: return
        val resume = session.playWhenReady
        session.pause()
        tts.stop()
        if (previous.voice != next.voice) {
            val voice = tts.voices.orEmpty().firstOrNull { it.name == next.voice }
            if (voice == null || tts.setVoice(voice) != TextToSpeech.SUCCESS) {
                end("Unable to use this voice. Choose another in Android settings.")
                return
            }
        }
        tts.setSpeechRate(next.rate)
        if (resume) session.resume()
        update()
        speak()
    }

    private fun scheduleTimer() {
        main.removeCallbacks(timer)
        val duration = SpeechHost.options.minutes * 60_000L
        timerEnd = if (duration == 0L) 0 else SystemClock.elapsedRealtime() + duration
        if (duration > 0) main.postDelayed(timer, duration)
    }

    private fun interrupt(transient: Boolean) {
        val session = playback ?: return
        focus.interrupt(transient, session.playWhenReady)
        session.pause()
        engine?.stop()
        if (!transient) audio.abandon()
        update()
    }

    internal fun setPlaying(value: Boolean) {
        val session = playback ?: return
        focus.userPaused()
        if (value) {
            session.resume()
            update()
            speak()
        } else {
            session.pause()
            engine?.stop()
            audio.abandon()
            update()
        }
    }

    private fun speak() {
        val session = playback ?: return
        val tts = engine ?: return
        if (timerEnd != 0L && SystemClock.elapsedRealtime() >= timerEnd) {
            timer.run()
            return
        }
        val part = session.next() ?: return
        if (!audio.acquire()) {
            end("Another app has audio focus. Try again when it finishes.")
            return
        }
        if (tts.speak(part.text, TextToSpeech.QUEUE_FLUSH, null, part.id) != TextToSpeech.SUCCESS) {
            end("Android could not speak this text. Check the selected voice.")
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
                        SpeechHost.publish()
                    }
                }
            }
        }

        override fun onDone(id: String) {
            main.post {
                val session = playback ?: return@post
                if (!session.complete(id)) return@post
                if (session.phase == "idle") {
                    end()
                } else {
                    SpeechHost.publish()
                    speak()
                }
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
        return current.snapshot() + mapOf("voices" to voices)
    }

    private fun update() {
        player.update(playback)
        SpeechHost.publish()
    }

    internal fun end(error: String? = null) {
        SpeechHost.error = error
        SpeechHost.options = SpeechHost.options.copy(minutes = 0)
        playback = null
        main.removeCallbacks(timeout)
        main.removeCallbacks(timer)
        timerEnd = 0L
        engine?.stop()
        audio.abandon()
        update()
        stopSelf()
    }

    override fun onDestroy() {
        closed = true
        playback = null
        unregisterReceiver(outputChange)
        main.removeCallbacksAndMessages(null)
        engine?.stop()
        engine?.shutdown()
        engine = null
        audio.abandon()
        media.release()
        player.release()
        if (SpeechHost.service === this) {
            SpeechHost.service = null
            SpeechHost.publish()
        }
        super.onDestroy()
    }
}
