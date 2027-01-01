package dev.omnira.app.speech

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.content.pm.PackageManager
import android.os.Build
import androidx.activity.ComponentActivity
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.LifecycleOwner
import androidx.media3.common.util.UnstableApi
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.UUID

/** In-process only. Avoids Android's Intent size limit and never puts book text in a notification. */
@androidx.annotation.OptIn(UnstableApi::class)
internal object SpeechHost {
    var service: SpeechService? = null
    val starts = PlaybackStarts()
    val pending get() = starts.pending
    var preview: VoicePreview? = null
    var options = SpeechOptions()
    private var positions = ListeningPositions()
    private var positionsReady = false
    private var legacy: PlaybackSession.Bookmark? = null
    val hasPosition get() = positions.any || legacy != null
    @Volatile var uiActive: Boolean = false
    var error: String? = null
    val channels = SpeechChannels<MethodChannel, EventChannel.EventSink> {
        uiActive = false
        preview?.cancel()
        if (pending?.chapter?.renderer != null) stop()
        // Local narration belongs to Media3 and survives engine replacement.
        service?.detachServer()
    }
    val synthesis get() = channels.channel

    fun setPlaying(value: Boolean) {
        pending?.let {
            it.playWhenReady = value
            // A paused old chapter must not restart while its replacement is pending.
            if (value || service == null) {
                publish()
                return
            }
        }
        service?.setPlaying(value)
    }

    fun stop() {
        val renderer = starts.cancel()?.chapter?.renderer
        error = null
        if (renderer != null) {
            // A media button can cancel a start before a ServerAudio object
            // exists to hand the renderer back to its Flutter owner.
            runCatching { synthesis?.invokeMethod("releaseSynthesis", mapOf("renderer" to renderer)) }
        }
        if (service == null) options = options.copy(minutes = 0)
        service?.end() ?: publish()
    }

    fun restore(prefs: SharedPreferences) {
        positionsReady = false
        val saved = prefs.all
        val encoded = saved["positions.v2"]
        positions = ListeningPositions.decode(encoded as? String ?: "")
        val chapter = saved["lastChapter"] as? String
        val offset = saved["lastOffset"] as? Int
        legacy = if (chapter != null && chapter.length <= 64 && offset != null && offset in 1 until 2_000_000) {
            PlaybackSession.Bookmark(chapter, offset)
        } else null
        positionsReady = ("positions.v2" !in saved || encoded is String) &&
            (legacy != null || ("lastChapter" !in saved && "lastOffset" !in saved))
    }

    fun saved(chapter: Chapter) = positions.saved(chapter, legacy)

    fun hasPrevious(book: String) = positions.hasPrevious(book)

    fun hasBookPosition(book: String) =
        !positionsReady || legacy != null || positions.hasBookPosition(book)

    fun previous(chapter: Chapter) = positions.previous(chapter)

    fun store(prefs: SharedPreferences, chapter: Chapter, point: PlaybackSession.Bookmark?) {
        if (!chapter.remember) return
        positions.save(chapter, point)
        val edit = prefs.edit()
        if (chapter.slot.isEmpty()) {
            legacy = null
            edit.remove("lastChapter").remove("lastOffset")
        }
        edit.putString("positions.v2", positions.encode()).apply()
    }

    fun erasePosition(prefs: SharedPreferences) {
        // Acknowledged starts can still be waiting for onStartCommand.
        pending?.forgetPosition()
        service?.forgetPosition()
        positionsReady = false
        positions = ListeningPositions()
        legacy = null
        prefs.edit().remove("lastChapter").remove("lastOffset").remove("positions.v2").apply()
        positionsReady = true
    }

    fun publish() {
        val events = channels.events ?: return
        val state = pending?.snapshot() ?: service?.snapshot()
            ?: mapOf("phase" to if (error == null) "idle" else "failed")
        events.success(buildMap<String, Any?>(state.size + 8) {
            putAll(state)
            put("error", error)
            put("hasPosition", hasPosition)
            put("voice", options.voice)
            put("engine", options.engine)
            put("online", options.online)
            put("rate", options.rate.toDouble())
            put("pitch", options.pitch.toDouble())
            put("minutes", options.minutes)
        })
    }
}

@androidx.annotation.OptIn(UnstableApi::class)
internal class SpeechPlugin : FlutterPlugin, ActivityAware, EventChannel.StreamHandler {
    private lateinit var context: Context
    private var catalog: VoiceCatalog? = null
    private lateinit var commands: MethodChannel
    private lateinit var changes: EventChannel
    private val prefs by lazy { context.getSharedPreferences("narration", Context.MODE_PRIVATE) }
    private var activity: ComponentActivity? = null
    private var lifecycle: Lifecycle? = null
    private var requestedNotifications = false
    private var notificationLauncher: ActivityResultLauncher<String>? = null
    private val observer = LifecycleEventObserver { _, event ->
        if (event == Lifecycle.Event.ON_PAUSE || event == Lifecycle.Event.ON_DESTROY) {
            cancelPreview()
        }
    }

    private fun cancelPreview() {
        if (SpeechHost.synthesis === commands) SpeechHost.preview?.cancel()
    }

    private fun unregisterNotificationLauncher() {
        val launcher = notificationLauncher ?: return
        notificationLauncher = null
        runCatching { launcher.unregister() }
    }

    private fun ensureNotificationPermission() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        if (ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED
        ) {
            return
        }
        if (requestedNotifications || notificationLauncher != null) return
        val host = activity ?: return
        if (lifecycle?.currentState != Lifecycle.State.RESUMED ||
            !host.hasWindowFocus() ||
            host.isFinishing ||
            host.isDestroyed
        ) {
            return
        }
        requestedNotifications = true
        val key = "speech_notifications:${UUID.randomUUID()}"
        var launcher: ActivityResultLauncher<String>? = null
        launcher = host.activityResultRegistry.register(
            key,
            ActivityResultContracts.RequestPermission(),
        ) { granted ->
            if (notificationLauncher === launcher) notificationLauncher = null
            runCatching { launcher?.unregister() }
            if (granted) SpeechHost.service?.refreshNotification()
        }
        notificationLauncher = launcher
        runCatching {
            launcher.launch(Manifest.permission.POST_NOTIFICATIONS)
        }.onFailure {
            unregisterNotificationLauncher()
        }
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity as? ComponentActivity
        lifecycle = (binding.activity as? LifecycleOwner)?.lifecycle
        lifecycle?.addObserver(observer)
    }

    override fun onDetachedFromActivity() {
        unregisterNotificationLauncher()
        lifecycle?.removeObserver(observer)
        lifecycle = null
        activity = null
        cancelPreview()
    }

    override fun onDetachedFromActivityForConfigChanges() = onDetachedFromActivity()
    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) =
        onAttachedToActivity(binding)

    private fun voiceCatalog(): VoiceCatalog =
        catalog ?: VoiceCatalog(context).also { catalog = it }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        val messenger = binding.binaryMessenger
        commands = MethodChannel(messenger, "dev.omnira.app/speech")
        changes = EventChannel(messenger, "dev.omnira.app/speech/state")
        commands.setMethodCallHandler(::handle)
        SpeechHost.channels.attach(commands)
        changes.setStreamHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        onDetachedFromActivity()
        SpeechHost.channels.detach(commands)
        catalog?.close()
        catalog = null
        commands.setMethodCallHandler(null)
        changes.setStreamHandler(null)
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        if (!SpeechHost.channels.listen(commands, events)) {
            events.endOfStream()
            return
        }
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
        SpeechHost.publish()
    }

    override fun onCancel(arguments: Any?) {
        SpeechHost.channels.listen(commands, null)
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        if (!SpeechHost.channels.owns(commands)) {
            // An unavailable position check must still protect saved progress.
            if (call.method == "hasBookPosition") result.success(true)
            else result.error("unavailable", null, null)
            return
        }
        try {
            val args = call.arguments as? Map<*, *> ?: emptyMap<String, Any>()
            val service = SpeechHost.service
            when (call.method) {
                "hasBookPosition" -> return result.success(
                    args.size != 1 ||
                        SpeechHost.hasBookPosition((args["book"] as? String).orEmpty())
                )
                "hasPreviousPosition" -> return result.success(
                    SpeechHost.hasPrevious(requireNotNull(args["book"] as? String))
                )
                "previousPosition" -> return result.success(SpeechHost.previous(Chapter.from(args)))
                "voiceCatalog" -> return voiceCatalog().load(args["engine"] as? String ?: "", result)
                "previewVoice" -> return VoicePreview.start(
                    context, args, result,
                    lifecycle?.currentState == Lifecycle.State.RESUMED,
                )
                "cancelVoicePreview" -> {
                    val id = VoicePreview.requestId(args)
                        ?: return result.error("invalid_argument", null, null)
                    SpeechHost.preview?.cancel(id)
                }
                "installVoices" -> voiceCatalog().install(requireNotNull(args["engine"] as? String))
                "start" -> {
                    val chapter = Chapter.from(args)
                    ensureNotificationPermission()
                    // Invoked by a foreground activity. Media3 promotes playback to a foreground service.
                    SpeechHost.starts.submit(chapter) { requestId ->
                        val start = Intent(context, SpeechService::class.java)
                            .setAction(START_SPEECH)
                            .putExtra(START_REQUEST, requestId)
                        checkNotNull(context.startService(start))
                    }
                    SpeechHost.preview?.cancel()
                    SpeechHost.error = null
                    service?.replacing()
                    // Back may arrive before Android delivers onStartCommand.
                    SpeechHost.publish()
                }
                "switchChapter" -> {
                    val after = requireNotNull(args["afterId"] as? String)
                    val next = Chapter.from(args)
                    return result.success(SpeechHost.pending == null && service?.switchChapter(after, next) == true)
                }
                "enqueueLocal" -> {
                    val after = requireNotNull(args["afterId"] as? String)
                    val next = if ("id" in args) Chapter.from(args) else null
                    return result.success(SpeechHost.pending == null &&
                        service?.enqueueLocal(after, next) == true)
                }
                "enqueue" -> {
                    val after = requireNotNull(args["afterId"] as? String)
                    val next = if ("id" in args) Chapter.from(args) else null
                    val pending = SpeechHost.pending
                    if (pending == null) {
                        service?.enqueue(after, next)
                    } else {
                        pending.enqueue(after, next)
                    }
                }
                "seekTo" -> {
                    val current = requireNotNull(args["id"] as? String)
                    val offset = requireNotNull(args["offset"] as? Int)
                    return result.success(SpeechHost.pending == null && service?.seekTo(current, offset) == true)
                }
                "previous" -> service?.seek(false)
                "next" -> service?.seek(true)
                "pause" -> SpeechHost.setPlaying(false)
                "resume" -> {
                    ensureNotificationPermission()
                    SpeechHost.setPlaying(true)
                }
                "clearResume" -> {
                    SpeechHost.erasePosition(prefs)
                    SpeechHost.publish()
                }
                "stop" -> SpeechHost.stop()
                "setUiActive" -> {
                    val active = args["active"] as? Boolean ?: false
                    val changed = SpeechHost.uiActive != active
                    SpeechHost.uiActive = active
                    if (active && changed) SpeechHost.publish()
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
            result.error("unavailable", "Android could not start narration. Reopen this chapter and try again.", null)
        }
    }
}
