package dev.omnira.app.speech

import android.app.ActivityOptions
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import androidx.media3.common.util.UnstableApi
import androidx.media3.session.CommandButton
import androidx.media3.session.DefaultMediaNotificationProvider
import androidx.media3.session.MediaNotification
import androidx.media3.session.MediaSession
import androidx.media3.session.MediaSessionService
import androidx.media3.session.SessionCommand
import androidx.media3.session.SessionResult
import com.google.common.collect.ImmutableList
import com.google.common.util.concurrent.Futures
import com.google.common.util.concurrent.ListenableFuture
import dev.omnira.app.MainActivity
import dev.omnira.app.R
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

internal const val START_SPEECH = "dev.omnira.app.speech.START"
internal const val START_REQUEST = "dev.omnira.app.speech.REQUEST"
private const val ACTION_OPEN_TTS = "dev.omnira.app.speech.OPEN_TTS"
private const val ACTION_STOP_SPEECH = "dev.omnira.app.speech.STOP"
private val OPEN_TTS_COMMAND = SessionCommand(ACTION_OPEN_TTS, Bundle.EMPTY)
private val STOP_SPEECH_COMMAND = SessionCommand(ACTION_STOP_SPEECH, Bundle.EMPTY)
private const val SPEECH_CHANNEL_ID = "omnira_speech"
private const val SPEECH_NOTIFICATION_ID = 1001

/** Keeps Media3 playback controls while wiring the Open TTS button directly to
 * an Activity PendingIntent so Android 12+ never blocks it as a trampoline. */
@UnstableApi
private class SpeechNotificationProvider(
    context: Context,
) : DefaultMediaNotificationProvider(
    context,
    NotificationIdProvider { SPEECH_NOTIFICATION_ID },
    SPEECH_CHANNEL_ID,
    R.string.speech_notification_channel,
) {
    init {
        setSmallIcon(R.drawable.ic_notification_tts)
    }

    override fun addNotificationActions(
        mediaSession: MediaSession,
        mediaButtons: ImmutableList<CommandButton>,
        builder: NotificationCompat.Builder,
        actionFactory: MediaNotification.ActionFactory,
    ): IntArray {
        val openButton = mediaButtons.firstOrNull {
            it.sessionCommand?.customAction == ACTION_OPEN_TTS
        }
        val standardButtons = if (openButton == null) {
            mediaButtons
        } else {
            ImmutableList.copyOf(mediaButtons.filter { it !== openButton })
        }
        val compact = super.addNotificationActions(
            mediaSession,
            standardButtons,
            builder,
            actionFactory,
        )
        if (openButton == null) return compact
        val sessionActivity = mediaSession.sessionActivity ?: return compact
        val openIndex = standardButtons.size
        builder.addAction(
            NotificationCompat.Action.Builder(
                openButton.iconResId,
                openButton.displayName,
                sessionActivity,
            ).build(),
        )
        return if (compact.size < 3) compact + openIndex else compact
    }
}

/** Speech and media controls outlive Flutter's activity and method channels. */
@androidx.annotation.OptIn(UnstableApi::class)
class SpeechService : MediaSessionService() {
    private lateinit var player: SpeechPlayer
    private lateinit var media: MediaSession
    private lateinit var audio: SpeechAudio
    private val focus = FocusPolicy()
    private val main = Handler(Looper.getMainLooper())
    // Serialized background worker so TextToSpeech Binder IPC (speak/stop/shutdown)
    // executes in strict FIFO order without blocking Android's main UI thread.
    private val ttsExecutor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "omnira-tts-ipc").apply { isDaemon = true }
    }
    @Volatile private var pendingRangeId: String? = null
    @Volatile private var pendingRangeStart: Int = -1
    private val rangeScheduled = AtomicBoolean(false)
    private var engine: TextToSpeech? = null
    private var server: ServerAudio? = null
    private var playback: PlaybackSession? = null
    internal val hasPlayback get() = playback != null
    private var voices = emptyMap<String, String>()
    private var generation = 0L
    private var initialized = false
    private var closed = false
    private var timerEnd = 0L
    private var lastRangeUpdate = 0L
    private var lastSave = 0L
    private val prefs by lazy { getSharedPreferences("narration", Context.MODE_PRIVATE) }
    private val ownsSession get() = !closed && SpeechHost.service === this
    private var seekPending = false

    // Keep the cursor and media buttons responsive during repeated skips.
    // Only the settled passage needs a platform utterance or server request.
    private val finishSeek = Runnable {
        seekPending = false
        if (ownsSession && playback != null && SpeechHost.pending == null) {
            savePosition()
            SpeechHost.publish()
            speak()
        }
    }

    // A paused media session only needs its cursor, queue and voice choice.
    // Release the engine after a minute without losing the session or timer.
    private val releaseIdleEngine = Runnable {
        val session = playback
        if (ownsSession && session != null && !session.playWhenReady &&
            SpeechHost.pending == null && server == null && engine != null) {
            session.ready = false
            disconnect(keepVoice = true)
        }
    }

    private fun savePosition(afterFailure: Boolean = false) {
        val session = playback ?: return
        val position = session.checkpoint(afterFailure) ?: return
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
    private val timer = Runnable { expireTimer() }

    // Handler delays use uptime, but the listening deadline includes deep
    // sleep. A playback callback can reach the deadline before the handler.
    private fun timerExpired(now: Long = SystemClock.elapsedRealtime()) =
        timerEnd != 0L && now >= timerEnd

    private fun expireTimer(now: Long = SystemClock.elapsedRealtime()): Boolean {
        if (!ownsSession || !timerExpired(now)) return false
        main.removeCallbacks(timer)
        SpeechHost.options = SpeechHost.options.copy(minutes = 0)
        timerEnd = 0L
        SpeechHost.setPlaying(false)
        return true
    }

    private val outputChange = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (ownsSession && intent.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY) {
                SpeechHost.setPlaying(false)
            }
        }
    }

    private fun buildSessionIntent(chapter: Chapter?): Intent =
        Intent(
            Intent.ACTION_VIEW,
            Uri.parse(ttsSessionUri(chapter)),
            this,
            MainActivity::class.java,
        ).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)

    private fun buildSessionActivity(chapter: Chapter?): PendingIntent =
        PendingIntent.getActivity(
            this,
            0,
            buildSessionIntent(chapter),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )

    private fun openTtsScreen() {
        val pending = buildSessionActivity(playback?.chapter)
        val launched = runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                @Suppress("DEPRECATION")
                val mode = if (Build.VERSION.SDK_INT >= 36) {
                    ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOW_ALWAYS
                } else {
                    ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOWED
                }
                val options = ActivityOptions.makeBasic()
                    .setPendingIntentBackgroundActivityStartMode(mode)
                    .toBundle()
                pending.send(this, 0, null, null, null, null, options)
            } else {
                pending.send()
            }
            true
        }.getOrDefault(false)
        if (!launched) {
            runCatching {
                startActivity(
                    buildSessionIntent(playback?.chapter)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                )
            }
        }
    }

    internal fun refreshNotification() {
        if (!ownsSession || !::media.isInitialized) return
        val active = playback ?: return
        runCatching {
            onUpdateNotification(media, active.playWhenReady)
        }
    }

    private fun updateSessionActivity(chapter: Chapter?) {
        if (!ownsSession || !::media.isInitialized) return
        media.setSessionActivity(buildSessionActivity(chapter))
    }

    override fun onCreate() {
        super.onCreate()
        setMediaNotificationProvider(SpeechNotificationProvider(this))
        audio = SpeechAudio(this, ::interrupt) {
            if (ownsSession && focus.resumeOnGain() && SpeechHost.pending == null) setPlaying(true)
        }
        player = SpeechPlayer(
            { if (ownsSession) SpeechHost.setPlaying(it) },
            ::seek,
            { if (ownsSession) SpeechHost.stop() },
        )
        val openTtsButton = CommandButton.Builder(CommandButton.ICON_UNDEFINED)
            .setCustomIconResId(R.drawable.ic_notification_tts)
            .setDisplayName(getString(R.string.speech_open_player))
            .setSessionCommand(OPEN_TTS_COMMAND)
            .setSlots(CommandButton.SLOT_BACK_SECONDARY, CommandButton.SLOT_OVERFLOW)
            .build()
        val stopButton = CommandButton.Builder(CommandButton.ICON_STOP)
            .setDisplayName(getString(R.string.speech_stop_player))
            .setSessionCommand(STOP_SPEECH_COMMAND)
            .setSlots(CommandButton.SLOT_FORWARD_SECONDARY, CommandButton.SLOT_OVERFLOW)
            .build()
        val callback = object : MediaSession.Callback {
            override fun onConnect(
                session: MediaSession,
                controller: MediaSession.ControllerInfo,
            ): MediaSession.ConnectionResult {
                val sessionCommands = MediaSession.ConnectionResult.DEFAULT_SESSION_COMMANDS
                    .buildUpon()
                    .add(OPEN_TTS_COMMAND)
                    .add(STOP_SPEECH_COMMAND)
                    .build()
                return MediaSession.ConnectionResult.AcceptedResultBuilder(session)
                    .setAvailableSessionCommands(sessionCommands)
                    .build()
            }

            override fun onCustomCommand(
                session: MediaSession,
                controller: MediaSession.ControllerInfo,
                customCommand: SessionCommand,
                args: Bundle,
            ): ListenableFuture<SessionResult> {
                if (customCommand.customAction == ACTION_OPEN_TTS && ownsSession) {
                    openTtsScreen()
                    return Futures.immediateFuture(SessionResult(SessionResult.RESULT_SUCCESS))
                }
                if (customCommand.customAction == ACTION_STOP_SPEECH && ownsSession) {
                    SpeechHost.stop()
                    return Futures.immediateFuture(SessionResult(SessionResult.RESULT_SUCCESS))
                }
                return super.onCustomCommand(session, controller, customCommand, args)
            }
        }
        media = MediaSession.Builder(this, player)
            .setCallback(callback)
            .setSessionActivity(buildSessionActivity(null))
            .setCustomLayout(listOf(openTtsButton, stopButton))
            .build()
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
        if (!ownsSession) return START_NOT_STICKY
        val pending = SpeechHost.starts.take(intent.getStringExtra(START_REQUEST))
        if (pending == null) {
            // A cancelled delivery cannot open or retire a newer request.
            if (playback == null && SpeechHost.pending == null) stopSelfResult(startId)
            return START_NOT_STICKY
        }
        val chapter = pending.chapter
        if (!pending.playWhenReady) abandonFocus()
        savePosition()
        if (server != null || chapter.renderer != null) disconnect()
        val token = chapter.renderer
        if (token != null) {
            server = ServerAudio(
                token, SpeechHost.synthesis, audio.attributes, { SpeechHost.options },
                ::canStartAudio, ::onAudioPrepared, listener::onDone, ::onAudioFailure,
            )
            initialized = true
        }
        playback = pending.open(SpeechHost.saved(chapter), initialized, focus)
        updateSessionActivity(playback?.chapter)
        update()
        refreshNotification()
        if (timerEnd == 0L) scheduleTimer()
        speak()
        return START_NOT_STICKY
    }

    // Called after Android accepts the start request, before onStartCommand.
    // A completion queued for the old utterance must not auto-advance, stop
    // the service or request another clip in that interval.
    internal fun replacing() {
        val previous = playback ?: return
        previous.pause()
        haltAudio()
        if (server != null || !initialized) disconnect()
    }

    internal fun detachServer() {
        playback?.clearLocal()
        if (server != null) end("The speech server session closed. Reopen the player to reconnect.")
    }

    private fun cancelSeek() {
        seekPending = false
        main.removeCallbacks(finishSeek)
    }

    private fun haltAudio() {
        cancelSeek()
        pendingRangeId = null
        main.removeCallbacks(stalled)
        server?.cancel()
        val current = engine
        if (current != null) {
            ttsExecutor.execute { runCatching { current.stop() } }
        }
    }

    private fun disconnect(keepVoice: Boolean = false) {
        cancelSeek()
        pendingRangeId = null
        main.removeCallbacks(releaseIdleEngine)
        server?.release()
        server = null
        generation++
        main.removeCallbacks(timeout)
        main.removeCallbacks(stalled)
        initialized = false
        if (!keepVoice) voices = emptyMap()
        val previous = engine
        engine = null
        if (previous != null) {
            ttsExecutor.execute {
                runCatching { previous.stop() }
                runCatching { previous.shutdown() }
            }
        }
    }

    private fun restEngine() {
        main.removeCallbacks(releaseIdleEngine)
        if (server != null || engine == null) return
        if (initialized) {
            main.postDelayed(releaseIdleEngine, 60_000L)
        } else {
            // A late initialization error or timeout cannot end a session
            // explicitly paused before the engine finished connecting.
            playback?.ready = false
            disconnect(keepVoice = true)
        }
    }

    private fun connect() {
        val token = ++generation
        main.postDelayed(timeout, 15_000)
        try {
            val selected = SpeechHost.options.engine
            if (selected.isNotEmpty() && selected !in applicationContext.speechEngines()) {
                end("This speech engine was removed. Select another voice.")
                return
            }
            engine = applicationContext.speechClient(selected) { status ->
                main.post {
                    if (ownsSession && token == generation && playback != null) {
                        try {
                            onReady(status)
                        } catch (_: RuntimeException) {
                            end("Could not load this engine. Choose another voice.")
                        }
                    }
                }
            }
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
        refreshNotification()
        speak()
    }

    internal fun configure(previous: SpeechOptions, resetTimer: Boolean) {
        val next = SpeechHost.options
        if (resetTimer) scheduleTimer()
        if (SpeechHost.pending != null) {
            // The outgoing chapter was already silenced. Initialize the
            // incoming one with the new options instead of reviving it here.
            if (previous.copy(minutes = next.minutes) != next) disconnect()
            return
        }
        if (next.online) {
            playback?.clearLocal()
            if (playback?.chapter?.localOnly == true) {
                end()
                return
            }
        }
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
            if (seekPending) savePosition()
            disconnect()
            if (!focus.pendingResume) abandonFocus()
            if (resume) session.resume()
            update()
            speak()
            return
        }
        if (!initialized) return
        val tts = engine ?: return
        val session = playback ?: return
        val resume = session.playWhenReady
        session.pause()
        if (seekPending) savePosition()
        haltAudio()
        if ((previous.voice != next.voice || previous.online != next.online) && !applyVoice(tts)) {
            end("Unable to use this voice. Choose another installed voice.")
            return
        }
        val rate = next.rate
        val pitch = next.pitch
        ttsExecutor.execute {
            runCatching { tts.setSpeechRate(rate) }
            runCatching { tts.setPitch(pitch) }
        }
        if (resume) session.resume()
        update()
        speak()
    }

    internal fun switchChapter(after: String, chapter: Chapter): Boolean {
        val next = playback?.replace(after, chapter) ?: return false
        playback?.pause()
        haltAudio()
        savePosition()
        SpeechHost.store(prefs, chapter, null)
        playback = next
        updateSessionActivity(next.chapter)
        update()
        refreshNotification()
        speak()
        return true
    }

    internal fun enqueue(after: String, next: Chapter?) {
        playback?.enqueue(after, next)
    }

    private fun localVoice(): Boolean {
        if (!initialized || server != null || SpeechHost.options.online) return false
        // Recheck the actual voice for every local utterance. Its catalog
        // language tag and localized display name are not needed to play it.
        return runCatching {
            val voice = engine?.voice ?: return@runCatching false
            !voice.isNetworkConnectionRequired && voice.hasInstalledData &&
                voice.name == SpeechHost.options.voice
        }.getOrDefault(false)
    }

    internal fun enqueueLocal(after: String, next: Chapter?): Boolean {
        if (next != null && !localVoice()) return false
        return playback?.enqueueLocal(after, next) == true
    }

    internal fun seek(forward: Boolean) {
        if (!ownsSession || SpeechHost.pending != null) return
        val session = playback ?: return
        if (session.seek(forward)) afterSeek()
    }

    internal fun seekTo(id: String, offset: Int): Boolean {
        if (!ownsSession || SpeechHost.pending != null) return false
        if (playback?.seekTo(id, offset) != true) return false
        afterSeek()
        return true
    }

    private fun afterSeek() {
        main.removeCallbacks(releaseIdleEngine)
        if (seekPending) main.removeCallbacks(finishSeek) else haltAudio()
        seekPending = true
        main.postDelayed(finishSeek, 90L)
        update()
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
        if (!ownsSession) return
        // Android may report both transient loss and ducking for the same
        // interruption. A suspended chapter already has a checkpoint and
        // an idle-release deadline. Keep explicit pauses and permanent loss.
        if (transient && focus.pendingResume && playback?.playWhenReady == false &&
            SpeechHost.pending == null) return
        if (!transient) SpeechHost.pending?.playWhenReady = false
        focus.interrupt(
            transient,
            playback?.playWhenReady == true || SpeechHost.pending?.playWhenReady == true,
        )
        pausePlayback(retainFocus = transient)
    }

    private fun pausePlayback(retainFocus: Boolean) {
        playback?.pause()
        // Silence output first, especially when headphones disconnect.
        // An explicit pause always revokes an outstanding focus resume.
        haltAudio()
        if (!retainFocus) abandonFocus()
        savePosition()
        restEngine()
        update()
    }

    internal fun setPlaying(value: Boolean) {
        if (!ownsSession) return
        if (value) {
            val session = playback ?: return
            if (expireTimer()) return
            if (!focus.requestPlay()) {
                update()
                return
            }
            session.resume()
            update()
            refreshNotification()
            speak()
        } else {
            pausePlayback(retainFocus = false)
        }
    }

    private fun speak() {
        if (!ownsSession || SpeechHost.pending != null || seekPending) return
        val session = playback ?: return
        if (!session.playWhenReady) {
            restEngine()
            return
        }
        main.removeCallbacks(releaseIdleEngine)
        if (expireTimer()) return
        if (!initialized) {
            if (engine == null) connect()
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
        val tts = engine
        if (tts == null) {
            end("Android could not speak this text. Check the selected voice.")
            return
        }
        val expectedEngine = SpeechHost.options.engine
        val token = generation
        val utteranceId = part.id
        val utteranceText = part.text
        ttsExecutor.execute {
            val result = runCatching {
                tts.takeIf { it.matchesEngine(expectedEngine) }
                    ?.speak(utteranceText, TextToSpeech.QUEUE_FLUSH, null, utteranceId)
            }.getOrNull()
            if (result != TextToSpeech.SUCCESS) {
                main.post {
                    if (ownsSession && token == generation && playback?.active(utteranceId) == true) {
                        end("Android could not speak this text. Check the selected voice.")
                    }
                }
            }
        }
    }

    private fun canStartAudio(id: String) =
        ownsSession && SpeechHost.pending == null && playback?.active(id) == true && !expireTimer()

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

    private val applyPendingRange = Runnable {
        rangeScheduled.set(false)
        val id = pendingRangeId ?: return@Runnable
        val start = pendingRangeStart
        if (start < 0 || !ownsSession || SpeechHost.pending != null) return@Runnable
        val session = playback ?: return@Runnable
        val window = session.window
        if (!session.mark(id, start)) return@Runnable
        val now = SystemClock.elapsedRealtime()
        if (expireTimer(now)) return@Runnable
        // A merged utterance can cross paragraphs before onDone.
        // Keep headset and notification skips aligned with the cursor.
        if (session.window !== window) player.update(session, focus.pendingResume)
        // Throttle EventChannel IPC aggressively while TTS runs in the
        // background (SpeechSheet closed) so reading/browsing stays smooth.
        val interval = if (SpeechHost.uiActive) 500L else 4_000L
        if (now - lastRangeUpdate >= interval) {
            lastRangeUpdate = now
            if (now - lastSave >= 15_000) savePosition()
            SpeechHost.publish()
        }
    }

    private val listener = object : UtteranceProgressListener() {
        override fun onStart(utteranceId: String) = Unit

        override fun onRangeStart(id: String, start: Int, end: Int, frame: Int) {
            // Coalesce rapid word callbacks from the TTS Binder thread into a
            // single main-thread update instead of posting a closure per word.
            pendingRangeId = id
            pendingRangeStart = start
            if (rangeScheduled.compareAndSet(false, true)) {
                main.post(applyPendingRange)
            }
        }

        override fun onDone(id: String) {
            main.post {
                if (!ownsSession || SpeechHost.pending != null) return@post
                val session = playback ?: return@post
                if (!session.complete(id)) return@post
                main.removeCallbacks(stalled)
                if (session.phase == "idle") {
                    // Finish the completed chapter without consuming its
                    // successor when the sleep deadline has already passed.
                    if (timerExpired()) {
                        end()
                        return@post
                    }
                    val next = session.takeNextChapter()
                    if (next == null || next.localOnly && !localVoice()) {
                        end()
                        return@post
                    }
                    // Retain the existing engine, media session, focus and sleep deadline.
                    SpeechHost.store(prefs, session.chapter, null)
                    playback = PlaybackSession(next).apply { ready = initialized }
                    updateSessionActivity(next)
                    update()
                    refreshNotification()
                    speak()
                    return@post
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
                if (ownsSession && playback?.active(id) == true) {
                    end("Speech stopped. Check the voice data or network connection.")
                }
            }
        }
    }

    internal fun snapshot(): Map<String, Any> {
        val current = playback ?: return mapOf("phase" to if (SpeechHost.error == null) "idle" else "failed")
        return current.snapshot(timerEnd, SystemClock.elapsedRealtime()).apply {
            put("voices", voices)
            put("resumeOnFocus", focus.pendingResume)
        }
    }

    private fun update() {
        if (!ownsSession) return
        player.update(playback, focus.pendingResume)
        SpeechHost.publish()
    }

    internal fun end(error: String? = null) {
        if (!ownsSession) return
        SpeechHost.error = error
        SpeechHost.options = SpeechHost.options.copy(minutes = 0)
        main.removeCallbacks(timer)
        timerEnd = 0L
        playback?.pause()
        disconnect()
        abandonFocus()
        savePosition(afterFailure = error != null)
        playback = null
        updateSessionActivity(null)
        update()
        runCatching {
            ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
        }
        stopSelf()
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        if (ownsSession && playback?.playWhenReady != true) {
            SpeechHost.stop()
        }
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        closed = true
        unregisterReceiver(outputChange)
        main.removeCallbacksAndMessages(null)
        playback?.pause()
        disconnect()
        abandonFocus()
        if (SpeechHost.service === this) {
            savePosition()
            if (SpeechHost.pending == null) {
                SpeechHost.options = SpeechHost.options.copy(minutes = 0)
            }
        }
        playback = null
        media.release()
        player.release()
        ttsExecutor.shutdown()
        if (SpeechHost.service === this) {
            SpeechHost.service = null
            SpeechHost.publish()
        }
        super.onDestroy()
    }
}
