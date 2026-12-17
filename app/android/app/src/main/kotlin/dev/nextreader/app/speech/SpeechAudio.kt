package dev.nextreader.app.speech

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Build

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
    private var held = false
    private val listener = AudioManager.OnAudioFocusChangeListener { change ->
        if (held) {
            when (change) {
                AudioManager.AUDIOFOCUS_LOSS -> onInterruption(false)
                AudioManager.AUDIOFOCUS_LOSS_TRANSIENT,
                AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK -> onInterruption(true)
                AudioManager.AUDIOFOCUS_GAIN -> onGain()
            }
        }
    }
    private val request = if (Build.VERSION.SDK_INT >= 26) {
        AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
            .setAudioAttributes(attributes)
            .setWillPauseWhenDucked(true)
            .setOnAudioFocusChangeListener(listener)
            .build()
    } else null

    @Suppress("DEPRECATION")
    fun acquire(): Boolean {
        if (held) return true
        val result = if (Build.VERSION.SDK_INT >= 26 && request != null) {
            manager.requestAudioFocus(request)
        } else {
            manager.requestAudioFocus(listener, AudioManager.STREAM_MUSIC, AudioManager.AUDIOFOCUS_GAIN)
        }
        held = result == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        return held
    }

    @Suppress("DEPRECATION")
    fun abandon() {
        if (!held) return
        held = false
        if (Build.VERSION.SDK_INT >= 26 && request != null) {
            manager.abandonAudioFocusRequest(request)
        } else {
            manager.abandonAudioFocus(listener)
        }
    }
}
