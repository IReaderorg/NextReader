package dev.nextreader.app.speech

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import android.os.Looper

/** Calls are confined to the service's main looper. */
internal class SpeechAudio(
    context: Context,
    private val onInterruption: (transient: Boolean) -> Unit,
    private val onGain: () -> Unit,
) {
    val attributes: AudioAttributes = AudioAttributes.Builder()
        .setUsage(AudioAttributes.USAGE_MEDIA)
        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
        .build()

    private val manager = context.getSystemService(AudioManager::class.java)
    private val main = Handler(Looper.getMainLooper())
    private var active: Request? = null

    // Android can already have posted a callback when the listener is
    // abandoned. A new request must never inherit the old listener's events.
    private inner class Request : AudioManager.OnAudioFocusChangeListener {
        val focus = if (Build.VERSION.SDK_INT >= 26) {
            AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
                .setAudioAttributes(attributes)
                .setWillPauseWhenDucked(true)
                .setOnAudioFocusChangeListener(this, main)
                .build()
        } else null

        override fun onAudioFocusChange(change: Int) {
            if (Looper.myLooper() != Looper.getMainLooper()) {
                main.post { onAudioFocusChange(change) }
                return
            }
            if (active !== this) return
            when (change) {
                AudioManager.AUDIOFOCUS_LOSS -> onInterruption(false)
                AudioManager.AUDIOFOCUS_LOSS_TRANSIENT,
                AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK -> onInterruption(true)
                AudioManager.AUDIOFOCUS_GAIN -> onGain()
            }
        }
    }

    @Suppress("DEPRECATION")
    fun acquire(): Boolean {
        if (active != null) return true
        val listener = Request()
        val request = listener.focus
        val result = try {
            if (Build.VERSION.SDK_INT >= 26 && request != null) {
                manager.requestAudioFocus(request)
            } else {
                manager.requestAudioFocus(listener, AudioManager.STREAM_MUSIC, AudioManager.AUDIOFOCUS_GAIN)
            }
        } catch (_: RuntimeException) {
            return false
        }
        if (result != AudioManager.AUDIOFOCUS_REQUEST_GRANTED) return false
        active = listener
        return true
    }

    @Suppress("DEPRECATION")
    fun abandon() {
        val listener = active ?: return
        active = null
        val request = listener.focus
        // Invalidate ownership before talking to the system. A disappearing
        // audio service must not prevent release of the TTS and media session.
        try {
            if (Build.VERSION.SDK_INT >= 26 && request != null) {
                manager.abandonAudioFocusRequest(request)
            } else {
                manager.abandonAudioFocus(listener)
            }
        } catch (_: RuntimeException) {
            // A late gain on this request is already ineligible.
        }
    }
}
