package dev.nextreader.app.speech

import android.app.Instrumentation
import android.content.Context
import android.media.AudioManager
import android.os.Bundle
import android.os.Looper
import android.os.Process
import android.os.SystemClock
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.session.MediaController
import androidx.media3.session.MediaSession
import com.google.common.util.concurrent.ListenableFuture
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.TimeUnit

/** The real player and session, without a renderer or a focus request. Only
 * the in-process controller connecting with this launch's hint is accepted. */
@androidx.annotation.OptIn(UnstableApi::class)
internal class SilentControls(private val host: Instrumentation) {
    private val callbacks = ArrayBlockingQueue<String>(8)
    private val focus = FocusPolicy()
    private val playback = PlaybackSession(
        Chapter("probe", "NextReader", TEST_PHRASE, remember = false),
    ).apply {
        ready = true
        pause()
    }
    private lateinit var player: SpeechPlayer
    private var session: MediaSession? = null
    private var pending: ListenableFuture<MediaController>? = null

    private fun setPlaying(play: Boolean) {
        if (play) {
            if (focus.requestPlay()) playback.resume()
        } else {
            focus.userPaused()
            playback.pause()
        }
        player.update(playback, focus.pendingResume)
        callbacks.offer(if (play) "play" else "pause")
    }

    private fun seek(next: Boolean) {
        if (!playback.seek(next)) {
            callbacks.offer("unexpected")
            return
        }
        player.update(playback)
        callbacks.offer(if (next) "next" else "previous")
    }

    private fun open(app: Context, run: String): ListenableFuture<MediaController> {
        player = SpeechPlayer(::setPlaying, ::seek) {
            playback.pause()
            player.update(null)
            callbacks.offer("stop")
        }
        player.update(playback)
        val guard = object : MediaSession.Callback {
            override fun onConnect(
                session: MediaSession,
                controller: MediaSession.ControllerInfo,
            ): MediaSession.ConnectionResult {
                if (controller.uid != Process.myUid() || controller.packageName != app.packageName ||
                    controller.connectionHints.getString("probe") != run
                ) return MediaSession.ConnectionResult.reject()
                return super.onConnect(session, controller)
            }
        }
        val own = MediaSession.Builder(app, player).setId("speech-check").setCallback(guard).build()
        session = own
        return MediaController.Builder(app, own.token)
            .setApplicationLooper(Looper.getMainLooper())
            .setConnectionHints(Bundle().apply { putString("probe", run) })
            .buildAsync().also { pending = it }
    }

    fun verify(app: Context, run: String) {
        val audio = checkNotNull(app.getSystemService(AudioManager::class.java))
        check(!audio.isMusicActive)
        try {
            val control = host.onAppMain { open(app, run) }.get(5, TimeUnit.SECONDS)
            fun awaitState(expected: MediaController.() -> Boolean) {
                val deadline = SystemClock.elapsedRealtime() + 1_500
                while (!host.onAppMain { control.expected() }) {
                    check(SystemClock.elapsedRealtime() < deadline)
                    Thread.sleep(25)
                }
            }
            fun command(name: String, send: MediaController.() -> Unit) {
                host.onAppMain {
                    check(!audio.isMusicActive)
                    control.send()
                }
                check(callbacks.poll(1, TimeUnit.SECONDS) == name)
            }
            awaitState { !playWhenReady && !hasPreviousMediaItem() && hasNextMediaItem() }
            command("next") { seekToNext() }
            awaitState { !playWhenReady && hasPreviousMediaItem() && hasNextMediaItem() }
            command("next") { seekToNextMediaItem() }
            awaitState { hasPreviousMediaItem() && !hasNextMediaItem() }
            command("previous") { seekToPrevious() }
            awaitState { hasPreviousMediaItem() && hasNextMediaItem() }
            command("previous") { seekToPreviousMediaItem() }
            awaitState { !hasPreviousMediaItem() && hasNextMediaItem() }
            command("play") { play() }
            awaitState { playWhenReady }
            // Simulate an interruption without requesting or taking system
            // audio focus. The controller must still be able to cancel Play.
            host.onAppMain {
                focus.interrupt(transient = true, wasPlaying = playback.playWhenReady)
                playback.pause()
                player.update(playback, focus.pendingResume)
            }
            awaitState {
                playWhenReady && !isPlaying &&
                    playbackSuppressionReason == Player.PLAYBACK_SUPPRESSION_REASON_TRANSIENT_AUDIO_FOCUS_LOSS
            }
            command("pause") { pause() }
            awaitState { !playWhenReady }
            check(!host.onAppMain { focus.resumeOnGain() })
            command("stop") { stop() }
            awaitState { playbackState == Player.STATE_IDLE }
        } finally {
            host.onAppMain {
                pending?.let { MediaController.releaseFuture(it) }
                session?.release()
                if (::player.isInitialized) player.release()
            }
        }
    }
}
