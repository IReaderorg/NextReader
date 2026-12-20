package dev.nextreader.app

import android.content.ContentResolver
import android.content.Context
import android.net.Uri
import android.os.CancellationSignal
import androidx.core.content.ContextCompat
import io.flutter.FlutterInjector
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.IOException

/** Keep the document URI out of Flutter and never request a persistent grant. */
internal class ReaderPhotoChannel(context: Context, messenger: BinaryMessenger, launch: () -> Unit) {
    private val resolver = context.contentResolver
    private val channel = MethodChannel(messenger, "dev.nextreader.app/reader_photo")
    private val picker = ReaderPhotoPicker(
        FlutterInjector.instance().executorService(), ContextCompat.getMainExecutor(context), launch,
    )

    init {
        channel.setMethodCallHandler { call, result ->
            if (call.method != "pick") return@setMethodCallHandler result.notImplemented()
            picker.pick { bytes, issue ->
                if (issue == null) result.success(bytes) else result.error(issue, null, null)
            }
        }
    }

    fun selected(uri: Uri?) {
        if (uri == null) return picker.cancel()
        if (uri.scheme != ContentResolver.SCHEME_CONTENT || uri.authority.isNullOrEmpty()) {
            return picker.cancel("paper.invalid")
        }
        val signal = CancellationSignal()
        picker.read(signal::cancel) {
            val file = resolver.openAssetFileDescriptor(uri, "r", signal) ?: throw IOException()
            try {
                file.createInputStream()
            } catch (failure: Exception) {
                file.close()
                throw failure
            }
        }
    }

    fun pause() = picker.pause()

    fun close() {
        channel.setMethodCallHandler(null)
        picker.close()
    }
}
