package dev.nextreader.app.speech

import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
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
    var pendingNext: Chapter? = null
    var options = SpeechOptions()
    private var positions = ListeningPositions()
    private var legacy: PlaybackSession.Bookmark? = null
    val hasPosition get() = positions.any || legacy != null
    var error: String? = null
    var events: EventChannel.EventSink? = null
    var synthesis: MethodChannel? = null

    fun restore(prefs: SharedPreferences) {
        val saved = prefs.all
        positions = ListeningPositions.decode(saved["positions.v2"] as? String ?: "")
        val chapter = saved["lastChapter"] as? String
        val offset = saved["lastOffset"] as? Int
        legacy = if (chapter != null && chapter.length <= 64 && offset != null && offset in 1 until 2_000_000) {
            PlaybackSession.Bookmark(chapter, offset)
        } else null
    }

    fun saved(chapter: Chapter) = if (chapter.remember) positions.get(chapter.book) ?: legacy else null

    fun store(prefs: SharedPreferences, chapter: Chapter, point: PlaybackSession.Bookmark?) {
        if (!chapter.remember) return
        positions.save(chapter.book, point)
        legacy = null
        prefs.edit().remove("lastChapter").remove("lastOffset")
            .putString("positions.v2", positions.encode()).apply()
    }

    fun erasePosition(prefs: SharedPreferences) {
        positions = ListeningPositions()
        legacy = null
        prefs.edit().remove("lastChapter").remove("lastOffset").remove("positions.v2").apply()
    }

    fun publish() {
        if (events == null) return
        val state = service?.snapshot() ?: mapOf("phase" to if (error == null) "idle" else "failed")
        events?.success(state + mapOf(
            "error" to error,
            "hasPosition" to hasPosition,
            "voice" to options.voice,
            "engine" to options.engine,
            "online" to options.online,
            "rate" to options.rate.toDouble(),
            "pitch" to options.pitch.toDouble(),
            "minutes" to options.minutes,
        ))
    }
}

@androidx.annotation.OptIn(UnstableApi::class)
internal class SpeechPlugin : FlutterPlugin, EventChannel.StreamHandler {
    private lateinit var context: Context
    private lateinit var catalog: VoiceCatalog
    private lateinit var commands: MethodChannel
    private lateinit var changes: EventChannel
    private val prefs by lazy { context.getSharedPreferences("narration", Context.MODE_PRIVATE) }
    private var sink: EventChannel.EventSink? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        catalog = VoiceCatalog(context)
        val messenger = binding.binaryMessenger
        commands = MethodChannel(messenger, "dev.nextreader.app/speech")
        changes = EventChannel(messenger, "dev.nextreader.app/speech/state")
        commands.setMethodCallHandler(::handle)
        SpeechHost.synthesis = commands
        changes.setStreamHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        if (SpeechHost.synthesis === commands) {
            SpeechHost.service?.detachServer()
            SpeechHost.synthesis = null
        }
        catalog.close()
        onCancel(null)
        commands.setMethodCallHandler(null)
        changes.setStreamHandler(null)
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        if (SpeechHost.service == null) {
            SpeechHost.restore(prefs)
            SpeechHost.options = SpeechHost.options.copy(
                rate = prefs.getFloat("rate", 1f),
                pitch = prefs.getFloat("pitch", 1f),
                voice = prefs.getString("voice", "") ?: "",
                engine = prefs.getString("engine", "") ?: "",
                online = prefs.getBoolean("online", false),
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
                "voiceCatalog" -> return catalog.load(args["engine"] as? String ?: "", result)
                "installVoices" -> catalog.install(requireNotNull(args["engine"] as? String))
                "start" -> {
                    val chapter = Chapter.from(args)
                    SpeechHost.error = null
                    SpeechHost.pending = chapter
                    SpeechHost.pendingNext = null
                    // Invoked by a foreground activity. Media3 promotes playback to a foreground service.
                    checkNotNull(context.startService(Intent(context, SpeechService::class.java)))
                }
                "switchChapter" -> {
                    val after = requireNotNull(args["afterId"] as? String)
                    val next = Chapter.from(args)
                    return result.success(SpeechHost.pending == null && service?.switchChapter(after, next) == true)
                }
                "enqueue" -> {
                    val after = requireNotNull(args["afterId"] as? String)
                    val next = if ("id" in args) Chapter.from(args) else null
                    val pending = SpeechHost.pending
                    if (pending == null) {
                        service?.enqueue(after, next)
                    } else if (pending.id == after) {
                        SpeechHost.pendingNext = next
                    }
                }
                "seekTo" -> {
                    val current = requireNotNull(args["id"] as? String)
                    val offset = requireNotNull(args["offset"] as? Int)
                    return result.success(SpeechHost.pending == null && service?.seekTo(current, offset) == true)
                }
                "previous" -> service?.seek(false)
                "next" -> service?.seek(true)
                "pause" -> service?.setPlaying(false)
                "resume" -> service?.setPlaying(true)
                "clearResume" -> {
                    service?.forgetPosition()
                    SpeechHost.erasePosition(prefs)
                    SpeechHost.publish()
                }
                "stop" -> {
                    SpeechHost.pending = null
                    SpeechHost.pendingNext = null
                    service?.end()
                }
                "configure" -> {
                    val previous = SpeechHost.options
                    val next = previous.update(args)
                    if ("engine" in args && next.engine.isNotEmpty()) {
                        require(next.engine in context.speechEngines())
                    }
                    SpeechHost.options = next
                    prefs.edit().putFloat("rate", next.rate).putFloat("pitch", next.pitch)
                        .putString("voice", next.voice).putString("engine", next.engine)
                        .putBoolean("online", next.online).apply()
                    service?.configure(previous, "minutes" in args)
                    SpeechHost.publish()
                }
                else -> return result.notImplemented()
            }
            result.success(null)
        } catch (error: IllegalArgumentException) {
            result.error("invalid_request", error.message, null)
        } catch (_: RuntimeException) {
            if (call.method == "start") {
                SpeechHost.pending = null
                SpeechHost.pendingNext = null
            }
            result.error("unavailable", "Android could not start narration. Reopen this chapter and try again.", null)
        }
    }
}
