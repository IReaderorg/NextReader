package dev.nextreader.app

import android.app.Activity
import android.content.Intent
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference

internal object ReaderShare {
    fun register(messenger: BinaryMessenger, activity: Activity) {
        val owner = WeakReference(activity)
        MethodChannel(messenger, "dev.nextreader.app/share").setMethodCallHandler { call, result ->
            if (call.method != "shareText") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val host = owner.get()
            val text = call.arguments as? String
            if (host == null || host.isFinishing || host.isDestroyed ||
                !host.hasWindowFocus() || text.isNullOrBlank() || text.length > 32768
            ) {
                result.success(false)
                return@setMethodCallHandler
            }
            val send = Intent(Intent.ACTION_SEND).apply {
                type = "text/plain"
                putExtra(Intent.EXTRA_TEXT, text)
            }
            val opened = try {
                host.startActivity(Intent.createChooser(send, null))
                true
            } catch (_: android.content.ActivityNotFoundException) {
                false
            } catch (_: SecurityException) {
                false
            }
            result.success(opened)
        }
    }
}
