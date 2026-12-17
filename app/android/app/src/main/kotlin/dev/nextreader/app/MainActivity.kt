package dev.nextreader.app

import dev.nextreader.app.extensions.SourceWorkerChannel
import dev.nextreader.app.speech.SpeechPlugin
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    private var sourceWorker: SourceWorkerChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        flutterEngine.plugins.add(SpeechPlugin())
        sourceWorker?.close()
        sourceWorker = SourceWorkerChannel(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        sourceWorker?.close()
        sourceWorker = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
