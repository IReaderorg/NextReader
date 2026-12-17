package dev.nextreader.app.speech

import android.content.Context
import android.content.Intent
import androidx.media3.common.util.UnstableApi
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/** In-process only. Avoids Android's Intent size limit and never puts book text in a notification. */
@androidx.annotation.OptIn(UnstableApi::class)
internal object SpeechHost {
    var service: SpeechService? = null
    var pending: Chapter? = null
    var options = SpeechOptions()
    var error: String? = null
    var events: EventChannel.EventSink? = null

    fun publish() {
        if (events == null) return
        val state = service?.snapshot() ?: mapOf("phase" to if (error == null) "idle" else "failed")
        events?.success(state + mapOf(
            "error" to error,
            "voice" to options.voice,
            "rate" to options.rate.toDouble(),
            "pitch" to options.pitch.toDouble(),
            "minutes" to options.minutes,
        ))
    }
}

@androidx.annotation.OptIn(UnstableApi::class)
internal class SpeechPlugin : FlutterPlugin, EventChannel.StreamHandler {
    private lateinit var context: Context
    private lateinit var commands: MethodChannel
    private lateinit var changes: EventChannel
    private val prefs by lazy { context.getSharedPreferences("narration", Context.MODE_PRIVATE) }
    private var sink: EventChannel.EventSink? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        val messenger = binding.binaryMessenger
        commands = MethodChannel(messenger, "dev.nextreader.app/speech")
        changes = EventChannel(messenger, "dev.nextreader.app/speech/state")
        commands.setMethodCallHandler(::handle)
        changes.setStreamHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        onCancel(null)
        commands.setMethodCallHandler(null)
        changes.setStreamHandler(null)
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        if (SpeechHost.service == null) {
            SpeechHost.options = SpeechHost.options.copy(
                rate = prefs.getFloat("rate", 1f),
                pitch = prefs.getFloat("pitch", 1f),
                voice = prefs.getString("voice", "") ?: "",
            )
        }
        sink = events
        SpeechHost.events = events
        SpeechHost.publish()
    }

    override fun onCancel(arguments: Any?) {
        if (sink === SpeechHost.events) SpeechHost.events = null
        sink = null
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        try {
            val args = call.arguments as? Map<*, *> ?: emptyMap<String, Any>()
            val service = SpeechHost.service
            when (call.method) {
                "start" -> {
                    val chapter = Chapter.from(args)
                    SpeechHost.error = null
                    SpeechHost.pending = chapter
                    // Invoked by a foreground activity. Media3 promotes playback to a foreground service.
                    checkNotNull(context.startService(Intent(context, SpeechService::class.java)))
                }
                "previous" -> service?.seek(false)
                "next" -> service?.seek(true)
                "pause" -> service?.setPlaying(false)
                "resume" -> service?.setPlaying(true)
                "stop" -> {
                    SpeechHost.pending = null
                    service?.end()
                }
                "configure" -> {
                    val previous = SpeechHost.options
                    val next = previous.update(args)
                    SpeechHost.options = next
                    prefs.edit().putFloat("rate", next.rate).putFloat("pitch", next.pitch)
                        .putString("voice", next.voice).apply()
                    service?.configure(previous, "minutes" in args)
                    SpeechHost.publish()
                }
                else -> return result.notImplemented()
            }
            result.success(null)
        } catch (error: IllegalArgumentException) {
            result.error("invalid_request", error.message, null)
        } catch (_: RuntimeException) {
            SpeechHost.pending = null
            result.error("unavailable", "Android could not start narration. Reopen this chapter and try again.", null)
        }
    }
}
