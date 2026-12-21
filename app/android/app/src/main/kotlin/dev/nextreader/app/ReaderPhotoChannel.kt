package dev.nextreader.app

import android.content.ContentResolver
import android.content.Context
import android.net.Uri
import android.os.CancellationSignal
import android.provider.OpenableColumns
import androidx.core.content.ContextCompat
import dev.nextreader.app.storage.AndroidBackupStage
import io.flutter.FlutterInjector
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException

/** Keep the document URI out of Flutter and never request a persistent grant. */
internal class ReaderPhotoChannel(
    private val context: Context, messenger: BinaryMessenger, launch: (backup: Boolean) -> Unit,
) {
    private val resolver = context.contentResolver
    private val channel = MethodChannel(messenger, "dev.nextreader.app/reader_photo")
    private val picker = ReaderPhotoPicker(
        FlutterInjector.instance().executorService(), ContextCompat.getMainExecutor(context), launch = launch,
    )

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "pickArtwork" -> picker.pickArtwork { value, issue ->
                    if (issue == null) result.success(value) else result.error(issue, null, null)
                }
                "pick", "pickBackup" -> picker.pick(backup = call.method == "pickBackup") { value, issue ->
                    if (issue == null) result.success(value) else result.error(issue, null, null)
                }
                "releaseBackup" -> {
                    picker.release(call.arguments as? String)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    fun selected(uri: Uri?) {
        if (uri == null) return picker.cancel()
        if (uri.scheme != ContentResolver.SCHEME_CONTENT || uri.authority.isNullOrEmpty()) {
            return picker.cancel("invalid")
        }
        val signal = CancellationSignal()
        picker.read(signal::cancel, { reviewFile(uri, signal) }) {
            val file = resolver.openAssetFileDescriptor(uri, "r", signal) ?: throw IOException()
            try {
                file.createInputStream()
            } catch (failure: Exception) {
                file.close()
                throw failure
            }
        }
    }

    private fun reviewFile(uri: Uri, signal: CancellationSignal): File {
        val columns = arrayOf(OpenableColumns.DISPLAY_NAME)
        val name = resolver.query(uri, columns, null, null, null, signal)?.use { row ->
            check(row.moveToFirst() && row.isLast)
            row.getString(row.getColumnIndexOrThrow(OpenableColumns.DISPLAY_NAME))
        }
        require(!name.isNullOrBlank())
        val cache = File(AndroidBackupStage.prepare(context.cacheDir))
        return File.createTempFile("nextreader-review-", ReaderPhotoPicker.reviewSuffix(name), cache)
    }

    fun pause() = picker.pause()

    fun close() {
        channel.setMethodCallHandler(null)
        picker.close()
    }
}
