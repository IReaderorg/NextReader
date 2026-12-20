package dev.nextreader.app

import android.content.Intent
import android.view.KeyEvent
import android.view.WindowManager
import androidx.activity.result.contract.ActivityResultContracts
import dev.nextreader.app.speech.SpeechPlugin
import dev.nextreader.app.storage.BackupFolders
import dev.nextreader.app.storage.DownloadPlugin
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

open class MainActivity : FlutterFragmentActivity() {
    private var display: MethodChannel? = null
    private var deepLinks: MethodChannel? = null
    private var folders: BackupFolders? = null
    private var downloads: DownloadPlugin? = null
    private val permission = registerForActivityResult(ActivityResultContracts.RequestPermission()) {
        downloads?.permissionResult()
    }
    private var photos: ReaderPhotoChannel? = null
    private val photoDocument = registerForActivityResult(ActivityResultContracts.OpenDocument()) {
        photos?.selected(it)
    }
    private var initialDeepLinkUri: String? = null
    private val readerKeys = ReaderKeys { display?.invokeMethod("volumeKey", it) }
    private var readerResumed = false
    private val readerBrightness = ReaderBrightness({ window.attributes.screenBrightness }) { level ->
        val attributes = window.attributes
        attributes.screenBrightness = level
        window.attributes = attributes
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        flutterEngine.platformViewsController.registry.registerViewFactory(
            BookSnapshotFactory.TYPE,
            BookSnapshotFactory(flutterEngine.dartExecutor.binaryMessenger),
        )
        initialDeepLinkUri = intent?.dataString?.takeIf { it.startsWith("nextreader://") }
        flutterEngine.plugins.add(SpeechPlugin())
        folders?.close()
        folders = BackupFolders(this, flutterEngine.dartExecutor.binaryMessenger)
        photos?.close()
        photos = ReaderPhotoChannel(applicationContext, flutterEngine.dartExecutor.binaryMessenger) { backup ->
            check(readerResumed && hasWindowFocus())
            photoDocument.launch(if (backup) arrayOf("*/*") else arrayOf("image/png", "image/jpeg"))
        }
        downloads?.close()
        downloads = DownloadPlugin(applicationContext, flutterEngine.dartExecutor.binaryMessenger) {
            permission.launch(android.Manifest.permission.POST_NOTIFICATIONS)
        }

        display?.setMethodCallHandler(null)
        display = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.nextreader.app/display").apply {
            setMethodCallHandler { call, result ->
                val on = call.arguments as? Boolean
                when {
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

        deepLinks?.setMethodCallHandler(null)
        deepLinks = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.nextreader.app/deep_links").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "initialDeepLink" -> {
                        val link = initialDeepLinkUri
                        initialDeepLinkUri = null
                        result.success(link)
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val uri = intent.dataString
        if (uri != null && uri.startsWith("nextreader://")) {
            deepLinks?.invokeMethod("onDeepLink", uri)
        }
    }

    @Deprecated("Flutter activity result dispatch")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (folders?.handle(requestCode, resultCode, data) != true) {
            super.onActivityResult(requestCode, resultCode, data)
        }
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

    override fun onResume() {
        super.onResume()
        readerResumed = true
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        if (!hasFocus) readerBrightness.update(null)
        super.onWindowFocusChanged(hasFocus)
    }

    override fun onPause() {
        readerResumed = false
        readerBrightness.update(null)
        photos?.pause()
        readerKeys.enabled = false
        super.onPause()
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        readerResumed = false
        readerBrightness.update(null)
        photos?.close()
        photos = null
        readerKeys.enabled = false
        folders?.close()
        folders = null
        downloads?.close()
        downloads = null
        display?.setMethodCallHandler(null)
        display = null
        deepLinks?.setMethodCallHandler(null)
        deepLinks = null
        window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
