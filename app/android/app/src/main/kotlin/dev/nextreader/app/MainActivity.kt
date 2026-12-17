package dev.nextreader.app

import android.content.Intent
import android.view.KeyEvent
import android.view.WindowManager
import dev.nextreader.app.storage.BackupFolders
import dev.nextreader.app.extensions.SourceWorkerChannel
import dev.nextreader.app.speech.SpeechPlugin
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterFragmentActivity() {
    private var display: MethodChannel? = null
    private var folders: BackupFolders? = null
    private val readerKeys = ReaderKeys { display?.invokeMethod("volumeKey", it) }
    private var sourceWorker: SourceWorkerChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        flutterEngine.plugins.add(SpeechPlugin())
        folders?.close()
        folders = BackupFolders(this, flutterEngine.dartExecutor.binaryMessenger)
        display?.setMethodCallHandler(null)
        display = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.nextreader.app/display").apply {
            setMethodCallHandler { call, result ->
                val on = call.arguments as? Boolean
                when {
                    call.method == "volumeNavigation" && on != null -> {
                        readerKeys.enabled = on
                        result.success(true)
                    }
                    call.method !in setOf("keepScreenOn","volumeNavigation","secureScreen") -> result.notImplemented()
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
        sourceWorker?.close()
        sourceWorker = SourceWorkerChannel(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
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
        sourceWorker?.close()
        sourceWorker = null
        display?.setMethodCallHandler(null)
        display = null
        window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
