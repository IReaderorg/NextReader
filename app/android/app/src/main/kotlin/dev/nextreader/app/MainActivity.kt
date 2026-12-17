package dev.nextreader.app

import android.view.WindowManager
import dev.nextreader.app.extensions.SourceWorkerChannel
import dev.nextreader.app.speech.SpeechPlugin
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var display: MethodChannel? = null
    private var sourceWorker: SourceWorkerChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        flutterEngine.plugins.add(SpeechPlugin())
        display?.setMethodCallHandler(null)
        display = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.nextreader.app/display").apply {
            setMethodCallHandler { call, result ->
                val on = call.arguments as? Boolean
                when {
                    call.method != "keepScreenOn" -> result.notImplemented()
                    on == null -> result.error("argument", "Expected a boolean.", null)
                    else -> {
                        val flag = WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
                        if (on) window.addFlags(flag) else window.clearFlags(flag)
                        result.success((window.attributes.flags and flag != 0) == on)
                    }
                }
            }
        }
        sourceWorker?.close()
        sourceWorker = SourceWorkerChannel(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        sourceWorker?.close()
        sourceWorker = null
        display?.setMethodCallHandler(null)
        display = null
        window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
