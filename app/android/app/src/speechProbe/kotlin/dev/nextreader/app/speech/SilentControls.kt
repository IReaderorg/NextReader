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

    // Keep focus suppression across timeline updates, as SpeechService does.
    private fun updatePlayer() = player.update(playback, focus.pendingResume)

    private fun setPlaying(play: Boolean) {
        if (play) {
            if (focus.requestPlay()) playback.resume()
        } else {
            focus.userPaused()
            playback.pause()
        }
        updatePlayer()
        callbacks.offer(if (play) "play" else "pause")
    }

    private fun seek(next: Boolean) {
        if (!playback.seek(next)) {
            callbacks.offer("unexpected")
            return
        }
        updatePlayer()
        callbacks.offer(if (next) "next" else "previous")
    }

    private fun open(app: Context, run: String): ListenableFuture<MediaController> {
        player = SpeechPlayer(::setPlaying, ::seek) {
            focus.userPaused()
            playback.pause()
            player.update(null)
            callbacks.offer("stop")
        }
        updatePlayer()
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

    fun verify(app: Context, run: String, focusChecks: Boolean) {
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
            fun interrupt(transient: Boolean = true) {
                // Feed only the production policy and player. Never acquire
                // system focus, start the speech service or send a broadcast.
                host.onAppMain {
                    check(!audio.isMusicActive)
                    focus.interrupt(transient, wasPlaying = playback.playWhenReady)
                    playback.pause()
                    updatePlayer()
                }
                if (transient) {
                    awaitState {
                        playWhenReady && !isPlaying &&
                            playbackSuppressionReason == Player.PLAYBACK_SUPPRESSION_REASON_TRANSIENT_AUDIO_FOCUS_LOSS
                    }
                } else {
                    awaitState { !playWhenReady && !isPlaying }
                }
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
            interrupt()
            if (focusChecks) {
                command("next") { seekToNextMediaItem() }
                // Check the player too. A controller can optimistically
                // project a seek before it receives the player's state.
                host.onAppMain {
                    check(player.playbackSuppressionReason ==
                        Player.PLAYBACK_SUPPRESSION_REASON_TRANSIENT_AUDIO_FOCUS_LOSS)
                }
                awaitState { playWhenReady && !isPlaying && hasPreviousMediaItem() }
                host.onAppMain {
                    check(!audio.isMusicActive)
                    check(focus.resumeOnGain() && focus.requestPlay())
                    playback.resume()
                    updatePlayer()
                }
                awaitState { isPlaying && hasPreviousMediaItem() }
                check(!host.onAppMain { focus.resumeOnGain() })
                interrupt()
            }
            command("pause") { pause() }
            awaitState { !playWhenReady }
            check(!host.onAppMain { focus.resumeOnGain() })
            if (focusChecks) {
                command("play") { play() }
                awaitState { isPlaying }
                interrupt()
                interrupt(transient = false)
                check(!host.onAppMain { focus.resumeOnGain() })
                command("play") { play() }
                awaitState { isPlaying }
                interrupt()
            }
            command("stop") { stop() }
            awaitState { playbackState == Player.STATE_IDLE }
            if (focusChecks) {
                awaitState { !playWhenReady && !isPlaying && mediaItemCount == 0 }
                check(!host.onAppMain { focus.resumeOnGain() })
            }
        } finally {
            host.onAppMain {
                pending?.let { MediaController.releaseFuture(it) }
                session?.release()
                if (::player.isInitialized) player.release()
            }
        }
    }
}
