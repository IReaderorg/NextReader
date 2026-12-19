package dev.nextreader.app

import android.content.Intent
import android.view.KeyEvent
import android.view.WindowManager
import dev.nextreader.app.speech.SpeechPlugin
import dev.nextreader.app.storage.BackupFolders
import dev.nextreader.app.storage.DownloadNotifications
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

open class MainActivity : FlutterFragmentActivity() {
    private var display: MethodChannel? = null
    private var deepLinks: MethodChannel? = null
    private var notifications: MethodChannel? = null
    private var folders: BackupFolders? = null
    private var downloadNotifications: DownloadNotifications? = null
    private var initialDeepLinkUri: String? = null
    private val readerKeys = ReaderKeys { display?.invokeMethod("volumeKey", it) }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        initialDeepLinkUri = intent?.dataString?.takeIf { it.startsWith("nextreader://") }
        flutterEngine.plugins.add(SpeechPlugin())
        folders?.close()
        folders = BackupFolders(this, flutterEngine.dartExecutor.binaryMessenger)
        downloadNotifications = DownloadNotifications(this)

        display?.setMethodCallHandler(null)
        display = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.nextreader.app/display").apply {
            setMethodCallHandler { call, result ->
                val on = call.arguments as? Boolean
                when {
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

        notifications?.setMethodCallHandler(null)
        notifications = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.nextreader.app/notifications").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "openNotificationSettings" -> {
                        result.success(downloadNotifications?.openOsSettings() ?: false)
                    }
                    "configureBackgroundPolicy" -> {
                        val map = call.arguments as? Map<*, *>
                        val progress = map?.get("downloadProgressNotifications") as? Boolean ?: true
                        val complete = map?.get("downloadCompleteNotifications") as? Boolean ?: true
                        downloadNotifications?.configure(progress, complete)
                        result.success(true)
                    }
                    "downloadProgress" -> {
                        val map = call.arguments as? Map<*, *>
                        val completed = (map?.get("completed") as? Number)?.toInt() ?: 0
                        val total = (map?.get("total") as? Number)?.toInt() ?: 0
                        val title = map?.get("title") as? String ?: "NextReader"
                        downloadNotifications?.showProgress(title, completed, total)
                        result.success(true)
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

    override fun onPause() {
        readerKeys.enabled = false
        super.onPause()
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        readerKeys.enabled = false
        folders?.close()
        folders = null
        downloadNotifications = null
        display?.setMethodCallHandler(null)
        display = null
        deepLinks?.setMethodCallHandler(null)
        deepLinks = null
        notifications?.setMethodCallHandler(null)
        notifications = null
        window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
