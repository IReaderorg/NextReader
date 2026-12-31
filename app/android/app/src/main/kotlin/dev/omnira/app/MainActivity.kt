package dev.omnira.app

import android.app.PendingIntent
import android.app.PictureInPictureParams
import android.app.RemoteAction
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.graphics.drawable.Icon
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.util.Rational
import android.view.KeyEvent
import android.view.WindowManager
import androidx.activity.result.ActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import dev.omnira.app.speech.SpeechPlugin
import dev.omnira.app.translation.DeviceTranslation
import dev.omnira.app.storage.BackupFolders
import dev.omnira.app.storage.DownloadPlugin
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

private const val LINK_CONSUMED = "dev.omnira.app.launchLinkConsumed"
private const val PIP_ACTION_INTENT = "dev.omnira.app.PIP_ACTION"
private const val PIP_EXTRA_COMMAND = "command"

// Activity state owns one pending destination across engine attachments.
// A fresh VIEW is a new request even when its URI is unchanged.
internal class ReaderDeepLinks(action: String?, uri: String?, wasConsumed: Boolean) {
    private var pending = if (wasConsumed) null else destination(action, uri)
    val consumed: Boolean get() = pending == null

    // On recreation Android can supply the original launch, not setIntent's
    // replacement. A newer VIEW stays pending only in this activity.
    private var superseded = false
    val skipLaunchOnRestore: Boolean get() = consumed || superseded

    // Home subscribes before asking for initialDeepLink. A channel alone
    // cannot accept a live VIEW while setup or unlock still owns the screen.
    var listening = false
        private set

    fun take(): String? = pending.also {
        listening = true
        pending = null
    }

    fun detach() {
        listening = false
    }

    fun receive(action: String?, uri: String?, attached: Boolean): String? {
        pending = destination(action, uri) ?: return null
        superseded = true
        return if (attached) take() else null
    }

    private fun destination(action: String?, uri: String?): String? =
        uri?.takeIf { action == Intent.ACTION_VIEW && it.startsWith("omnira://") }
}

// The scheduling command may finish after the activity loses focus. Throwing
// here lets DownloadPlugin release its pending result without a system dialog.
internal fun launchNotificationPermission(
    resumed: Boolean, focused: Boolean, finishing: Boolean, destroyed: Boolean,
    launch: (String) -> Unit,
) {
    check(resumed && focused && !finishing && !destroyed)
    launch(android.Manifest.permission.POST_NOTIFICATIONS)
}

// Callers disarm the recipient first. A broken registry must not prevent
// another launcher from being detached or consume a pending Flutter reply.
internal fun unregisterActivityResult(release: () -> Unit): Boolean = try {
    release()
    true
} catch (_: Exception) {
    false
}

// Android restores registry keys across recreation, but a Flutter result
// belongs to one engine attachment. Never reuse an earlier attachment's key.
internal class ReaderDocumentResult<T>(kind: String) {
    val key = "dev.omnira.app.picker." + kind + ":" + java.util.UUID.randomUUID()
    private var pending: ((T) -> Unit)? = null

    fun launch(receive: (T) -> Unit, open: () -> Unit) {
        check(pending == null)
        pending = receive
        try {
            open()
        } catch (failure: Exception) {
            pending = null
            throw failure
        }
    }

    fun deliver(value: T) {
        val receive = pending ?: return
        pending = null
        receive(value)
    }

    fun detach() {
        pending = null
    }
}

internal fun detachReaderPickers(
    document: ReaderDocumentResult<*>, books: ReaderDocumentResult<*>,
    releaseDocument: () -> Unit, releaseBooks: () -> Unit,
) {
    document.detach()
    books.detach()
    unregisterActivityResult(releaseDocument)
    unregisterActivityResult(releaseBooks)
}

open class MainActivity : FlutterFragmentActivity() {
    private var tracking: MethodChannel? = null
    private var translation: MethodChannel? = null
    private var display: MethodChannel? = null
    private var pip: MethodChannel? = null
    private var pipReceiver: BroadcastReceiver? = null
    private var pipPlaying = false
    private var pipAutoEnter = false
    private var pipWidth = 16
    private var pipHeight = 9
    private var videoAudioFocusRequest: Any? = null
    private val videoAudioFocusListener = AudioManager.OnAudioFocusChangeListener { change ->
        val event = when (change) {
            AudioManager.AUDIOFOCUS_GAIN -> "gain"
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT,
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK -> "transient"
            AudioManager.AUDIOFOCUS_LOSS -> "loss"
            else -> null
        }
        if (event != null) pip?.invokeMethod("onAudioFocus", event)
    }
    private var deepLinks: MethodChannel? = null
    private var folders: BackupFolders? = null
    private var downloads: DownloadPlugin? = null
    private var photos: ReaderPhotoChannel? = null
    private var sourceSession: SourceSessionChannel? = null
    private var appUpdates: AppUpdateInstaller? = null
    private var detachPickers: (() -> Unit)? = null
    private lateinit var readerLinks: ReaderDeepLinks
    private val readerKeys = ReaderKeys { display?.invokeMethod("volumeKey", it) }
    private var readerResumed = false
    private var previousBarsBehavior: Int? = null

    private val videoDestination by lazy(LazyThreadSafetyMode.NONE) {
        Regex(
            """http://127[.]0[.]0[.]1:([1-9][0-9]{3,4})/[0-9a-f]{64}/video(?:#t=(0|[1-9][0-9]{0,5})[.][0-9]{3})?"""
        )
    }

    private fun openMediaPlayer(address: String?, audioOnly: Boolean): Boolean {
        if (address == null || address.length > 128 || !readerResumed ||
            !hasWindowFocus() || isFinishing || isDestroyed) return false
        val match = videoDestination.matchEntire(address) ?: return false
        if (match.groupValues[1].toInt() !in 1024..65535) return false
        if ((match.groupValues[2].toIntOrNull() ?: 0) >= 360000) return false
        val flags = Intent.FLAG_ACTIVITY_NO_HISTORY or Intent.FLAG_ACTIVITY_EXCLUDE_FROM_RECENTS
        return try {
            val view = Intent(Intent.ACTION_VIEW)
                .setDataAndType(Uri.parse(address), if (audioOnly) "audio/*" else "video/*")
                .addFlags(flags)
            startActivity(Intent.createChooser(view, null).addFlags(flags))
            true
        } catch (_: android.content.ActivityNotFoundException) {
            false
        } catch (_: SecurityException) {
            false
        } catch (_: IllegalArgumentException) {
            false
        }
    }

    private fun updateVideoAudioFocus(active: Boolean) {
        val manager = getSystemService(AudioManager::class.java) ?: return
        try {
            if (active) {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    val req = (videoAudioFocusRequest as? AudioFocusRequest)
                        ?: AudioFocusRequest.Builder(
                            AudioManager.AUDIOFOCUS_GAIN,
                        )
                            .setAudioAttributes(
                                AudioAttributes.Builder()
                                    .setUsage(AudioAttributes.USAGE_MEDIA)
                                    .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
                                    .build(),
                            )
                            .setOnAudioFocusChangeListener(videoAudioFocusListener)
                            .build()
                            .also { videoAudioFocusRequest = it }
                    manager.requestAudioFocus(req)
                } else {
                    @Suppress("DEPRECATION")
                    manager.requestAudioFocus(
                        videoAudioFocusListener,
                        AudioManager.STREAM_MUSIC,
                        AudioManager.AUDIOFOCUS_GAIN,
                    )
                }
            } else {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    (videoAudioFocusRequest as? AudioFocusRequest)?.let {
                        manager.abandonAudioFocusRequest(it)
                    }
                } else {
                    @Suppress("DEPRECATION")
                    manager.abandonAudioFocus(videoAudioFocusListener)
                }
            }
        } catch (_: Exception) {
        }
    }

    private fun pipSupported(): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)

    private fun registerPipReceiver() {
        if (pipReceiver != null || !pipSupported()) return
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                if (intent?.action != PIP_ACTION_INTENT) return
                val command = intent.getStringExtra(PIP_EXTRA_COMMAND) ?: return
                pip?.invokeMethod("onPipAction", command)
            }
        }
        val filter = IntentFilter(PIP_ACTION_INTENT)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("UnspecifiedRegisterReceiverFlag")
            registerReceiver(receiver, filter)
        }
        pipReceiver = receiver
    }

    private fun unregisterPipReceiver() {
        val receiver = pipReceiver ?: return
        pipReceiver = null
        try {
            unregisterReceiver(receiver)
        } catch (_: IllegalArgumentException) {
        }
    }

    private fun pipRemoteAction(
        requestCode: Int,
        command: String,
        iconRes: Int,
        label: String,
    ): RemoteAction? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return null
        val intent = Intent(PIP_ACTION_INTENT)
            .setPackage(packageName)
            .putExtra(PIP_EXTRA_COMMAND, command)
        val pending = PendingIntent.getBroadcast(
            this,
            requestCode,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        return RemoteAction(Icon.createWithResource(this, iconRes), label, label, pending)
    }

    private fun buildPipParams(
        width: Int,
        height: Int,
        playing: Boolean,
        autoEnter: Boolean,
    ): PictureInPictureParams? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return null
        val safeW = width.coerceAtLeast(1)
        val safeH = height.coerceAtLeast(1)
        val ratio = safeW.toDouble() / safeH.toDouble()
        val aspect = when {
            ratio < 0.42 -> Rational(42, 100)
            ratio > 2.38 -> Rational(238, 100)
            else -> Rational(safeW, safeH)
        }
        val actions = listOfNotNull(
            pipRemoteAction(101, "rewind", android.R.drawable.ic_media_rew, "Rewind 10s"),
            pipRemoteAction(
                102,
                "toggle",
                if (playing) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play,
                if (playing) "Pause" else "Play",
            ),
            pipRemoteAction(103, "forward", android.R.drawable.ic_media_ff, "Forward 10s"),
        )
        val builder = PictureInPictureParams.Builder()
            .setAspectRatio(aspect)
            .setActions(actions)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setAutoEnterEnabled(autoEnter)
            builder.setSeamlessResizeEnabled(true)
        }
        return builder.build()
    }

    private fun updatePipState(playing: Boolean, autoEnter: Boolean, width: Int, height: Int) {
        pipPlaying = playing
        pipAutoEnter = autoEnter
        pipWidth = width.coerceAtLeast(1)
        pipHeight = height.coerceAtLeast(1)
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        if (!pipSupported() || isFinishing || isDestroyed) return
        try {
            registerPipReceiver()
            val params = buildPipParams(pipWidth, pipHeight, pipPlaying, pipAutoEnter) ?: return
            setPictureInPictureParams(params)
        } catch (_: Exception) {
        }
    }

    private fun enterPipMode(width: Int, height: Int): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false
        if (!pipSupported() || !readerResumed || isFinishing || isDestroyed) return false
        return try {
            registerPipReceiver()
            pipWidth = width.coerceAtLeast(1)
            pipHeight = height.coerceAtLeast(1)
            val params = buildPipParams(pipWidth, pipHeight, pipPlaying, pipAutoEnter)
                ?: return false
            enterPictureInPictureMode(params)
        } catch (_: Exception) {
            false
        }
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        if (pipAutoEnter && pipPlaying && Build.VERSION.SDK_INT < Build.VERSION_CODES.S) {
            enterPipMode(pipWidth, pipHeight)
        }
    }

    override fun onPictureInPictureModeChanged(
        isInPictureInPictureMode: Boolean,
        newConfig: Configuration,
    ) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        pip?.invokeMethod("onPipChanged", isInPictureInPictureMode)
    }

    private fun readerImmersive(enabled: Boolean) {
        if (enabled && (!readerResumed || !hasWindowFocus())) return
        if (!enabled && previousBarsBehavior == null) return
        val controller = WindowCompat.getInsetsController(window, window.decorView)
        val bars = WindowInsetsCompat.Type.systemBars()
        if (enabled) {
            if (previousBarsBehavior == null) previousBarsBehavior = controller.systemBarsBehavior
            controller.systemBarsBehavior =
                WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            controller.hide(bars)
        } else {
            controller.show(bars)
            previousBarsBehavior?.let { controller.systemBarsBehavior = it }
            previousBarsBehavior = null
        }
    }

    private val readerBrightness = ReaderBrightness({ window.attributes.screenBrightness }) { level ->
        val attributes = window.attributes
        attributes.screenBrightness = level
        window.attributes = attributes
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        // Flutter can configure the engine inside super.onCreate.
        readerLinks = ReaderDeepLinks(
            intent?.action, intent?.dataString, savedInstanceState?.getBoolean(LINK_CONSUMED) == true,
        )
        super.onCreate(savedInstanceState)
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        // Never copy the URI or its callback parameters into saved state.
        outState.putBoolean(LINK_CONSUMED, readerLinks.skipLaunchOnRestore)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        flutterEngine.platformViewsController.registry.registerViewFactory(
            BookSnapshotFactory.TYPE,
            BookSnapshotFactory(flutterEngine.dartExecutor.binaryMessenger),
        )
        flutterEngine.plugins.add(SpeechPlugin())
        sourceSession?.close()
        sourceSession = SourceSessionChannel(this, flutterEngine.dartExecutor.binaryMessenger) {
            readerResumed && !isFinishing && !isDestroyed
        }
        translation?.setMethodCallHandler(null)
        translation = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "dev.omnira.app/translation",
        ).also { it.setMethodCallHandler(DeviceTranslation::handle) }
        folders?.close()
        detachPickers?.invoke()
        photos?.close()
        val document = ReaderDocumentResult<Uri?>("document")
        val books = ReaderDocumentResult<List<Uri>>("books")
        val folder = ReaderDocumentResult<ActivityResult>("folder")
        // Register inside the chooser's existing failure boundary. A failed
        // registration can retry without leaving a half-attached engine.
        val photoDocument = lazy(LazyThreadSafetyMode.NONE) {
            activityResultRegistry.register(
                document.key, ActivityResultContracts.OpenDocument(),
            ) { document.deliver(it) }
        }
        val bookDocuments = lazy(LazyThreadSafetyMode.NONE) {
            activityResultRegistry.register(
                books.key, ActivityResultContracts.OpenMultipleDocuments(),
            ) { books.deliver(it) }
        }
        val folderDocument = lazy(LazyThreadSafetyMode.NONE) {
            activityResultRegistry.register(
                folder.key, ActivityResultContracts.StartActivityForResult(),
            ) { folder.deliver(it) }
        }
        detachPickers = {
            folder.detach()
            detachReaderPickers(
                document, books,
                { if (photoDocument.isInitialized()) photoDocument.value.unregister() },
                { if (bookDocuments.isInitialized()) bookDocuments.value.unregister() },
            )
            unregisterActivityResult { if (folderDocument.isInitialized()) folderDocument.value.unregister() }
        }
        folders = BackupFolders(this, flutterEngine.dartExecutor.binaryMessenger) { intent, receive ->
            check(readerResumed && hasWindowFocus() && !isFinishing && !isDestroyed)
            folder.launch({ receive(it.resultCode, it.data) }) { folderDocument.value.launch(intent) }
        }
        lateinit var owner: ReaderPhotoChannel
        owner = ReaderPhotoChannel(
            applicationContext, flutterEngine.dartExecutor.binaryMessenger,
            launchBooks = {
                check(photos === owner && readerResumed && hasWindowFocus() && !isFinishing && !isDestroyed)
                books.launch(owner::selectedBooks) { bookDocuments.value.launch(arrayOf("*/*")) }
            },
        ) { backup ->
            check(photos === owner && readerResumed && hasWindowFocus() && !isFinishing && !isDestroyed)
            document.launch(owner::selected) {
                photoDocument.value.launch(if (backup) arrayOf("*/*") else arrayOf("image/png", "image/jpeg"))
            }
        }
        photos = owner
        downloads?.close()
        downloads = DownloadPlugin(applicationContext, flutterEngine.dartExecutor.binaryMessenger) { deliver ->
            // A restored result must never be routed to a new engine or a later retry.
            val launcher = activityResultRegistry.register(
                "notifications:" + java.util.UUID.randomUUID(),
                ActivityResultContracts.RequestPermission(),
            ) { granted -> deliver(granted) }
            try {
                launchNotificationPermission(
                    readerResumed, hasWindowFocus(), isFinishing, isDestroyed, launcher::launch,
                )
            } catch (failure: Exception) {
                unregisterActivityResult(launcher::unregister)
                throw failure
            }
            launcher::unregister
        }

        tracking?.setMethodCallHandler(null)
        tracking = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.omnira.app/tracking").apply {
            setMethodCallHandler { call, result ->
                if (call.method != "wifiConnected") result.notImplemented()
                else result.success(onValidatedWifi())
            }
        }
        ReaderShare.register(flutterEngine.dartExecutor.binaryMessenger, this)
        display?.setMethodCallHandler(null)
        appUpdates?.close()
        val updater = AppUpdateInstaller(this) {
            readerResumed && hasWindowFocus() && !isFinishing && !isDestroyed
        }
        appUpdates = updater
        display = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.omnira.app/display").apply {
            setMethodCallHandler { call, result ->
                val on = call.arguments as? Boolean
                when {
                    call.method == "appVersion" || call.method == "installAppUpdate" ||
                        call.method == "cancelAppUpdate" || call.method == "appUpdatePermission" ||
                        call.method == "canInstallAppUpdate" ->
                        updater.handle(call, result)
                    call.method == "systemAccents" -> result.success(systemAccents())
                    call.method == "openAudioPlayer" || call.method == "openVideoPlayer" ->
                        result.success(openMediaPlayer(call.arguments as? String, call.method == "openAudioPlayer"))
                    call.method == "readerImmersive" && on != null -> {
                        readerImmersive(on)
                        result.success(null)
                    }
                    call.method == "readerBrightness" -> {
                        val level = call.arguments
                        if (level != null && level !is Int) {
                            result.error("argument", "Expected an integer or null.", null)
                        } else {
                            val active = readerResumed && hasWindowFocus()
                            result.success(readerBrightness.update(level, active))
                        }
                    }
                    call.method == "volumeNavigation" && on != null -> {
                        readerKeys.enabled = on
                        result.success(true)
                    }
                    call.method !in setOf("keepScreenOn", "volumeNavigation", "secureScreen") -> result.notImplemented()
                    on == null -> result.error("argument", "Expected a boolean.", null)
                    else -> {
                        val flag = if (call.method == "secureScreen") {
                            WindowManager.LayoutParams.FLAG_SECURE
                        } else {
                            WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
                        }
                        if (on) window.addFlags(flag) else window.clearFlags(flag)
                        result.success((window.attributes.flags and flag != 0) == on)
                    }
                }
            }
        }

        readerLinks.detach()
        pip?.setMethodCallHandler(null)
        pip = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.omnira.app/pip").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "isSupported" -> result.success(pipSupported())
                    "updateState" -> {
                        val args = call.arguments as? Map<*, *>
                        val playing = args?.get("playing") == true
                        val autoEnter = args?.get("autoEnter") == true
                        val w = (args?.get("width") as? Number)?.toInt() ?: 16
                        val h = (args?.get("height") as? Number)?.toInt() ?: 9
                        updatePipState(playing, autoEnter, w, h)
                        result.success(null)
                    }
                    "enter" -> {
                        val args = call.arguments as? Map<*, *>
                        val w = (args?.get("width") as? Number)?.toInt() ?: 16
                        val h = (args?.get("height") as? Number)?.toInt() ?: 9
                        result.success(enterPipMode(w, h))
                    }
                    "setAudioFocus" -> {
                        updateVideoAudioFocus(call.arguments == true)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }
        deepLinks?.setMethodCallHandler(null)
        deepLinks = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.omnira.app/deep_links").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "initialDeepLink" -> result.success(readerLinks.take())
                    else -> result.notImplemented()
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        appUpdates?.cancel()
        sourceSession?.cancel()
        super.onNewIntent(intent)
        setIntent(intent)
        val channel = deepLinks?.takeIf { readerLinks.listening }
        val uri = readerLinks.receive(intent.action, intent.dataString, channel != null) ?: return
        channel?.invokeMethod("onDeepLink", uri)
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        val up = event.keyCode == KeyEvent.KEYCODE_VOLUME_UP
        if (up || event.keyCode == KeyEvent.KEYCODE_VOLUME_DOWN) {
            when (event.action) {
                KeyEvent.ACTION_DOWN -> if (readerKeys.press(up, event.repeatCount)) return true
                KeyEvent.ACTION_UP -> if (readerKeys.release(up)) return true
            }
        }
        return super.dispatchKeyEvent(event)
    }

    private fun systemAccents(): List<Int>? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return null
        return try {
            listOf(
                getColor(android.R.color.system_accent1_600),
                getColor(android.R.color.system_accent2_600),
                getColor(android.R.color.system_accent3_600),
                getColor(android.R.color.system_accent1_200),
                getColor(android.R.color.system_accent2_200),
                getColor(android.R.color.system_accent3_200),
            )
        } catch (_: android.content.res.Resources.NotFoundException) {
            null
        }
    }

    private fun refreshSystemAccents() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            display?.invokeMethod("systemAccentsChanged", systemAccents())
        }
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        refreshSystemAccents()
    }

    override fun onResume() {
        super.onResume()
        readerResumed = true
        refreshSystemAccents()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        if (!hasFocus) readerBrightness.update(null)
        super.onWindowFocusChanged(hasFocus)
    }

    override fun onPause() {
        readerResumed = false
        appUpdates?.cancel()
        sourceSession?.cancel()
        readerImmersive(false)
        readerBrightness.update(null)
        photos?.pause()
        readerKeys.enabled = false
        super.onPause()
    }

    override fun onStop() {
        downloads?.stop()
        super.onStop()
    }

    private fun onValidatedWifi(): Boolean = try {
        val manager = getSystemService(ConnectivityManager::class.java)
        val caps = manager?.getNetworkCapabilities(manager.activeNetwork)
        caps != null && caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) &&
            !caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) &&
            !caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN) &&
            caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) &&
            caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
    } catch (_: SecurityException) {
        false
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        sourceSession?.close()
        sourceSession = null
        appUpdates?.close()
        appUpdates = null
        translation?.setMethodCallHandler(null)
        translation = null
        tracking?.setMethodCallHandler(null)
        tracking = null
        readerResumed = false
        readerImmersive(false)
        readerBrightness.update(null)
        detachPickers?.invoke()
        detachPickers = null
        photos?.close()
        photos = null
        readerKeys.enabled = false
        folders?.close()
        folders = null
        downloads?.close()
        downloads = null
        display?.setMethodCallHandler(null)
        display = null
        unregisterPipReceiver()
        updateVideoAudioFocus(false)
        pipPlaying = false
        pipAutoEnter = false
        pip?.setMethodCallHandler(null)
        pip = null
        readerLinks.detach()
        deepLinks?.setMethodCallHandler(null)
        deepLinks = null
        window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
