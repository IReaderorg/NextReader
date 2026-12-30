package dev.omnira.app

import android.content.ContentResolver
import android.content.Context
import android.database.Cursor
import android.net.Uri
import android.os.CancellationSignal
import android.provider.OpenableColumns
import androidx.core.content.ContextCompat
import dev.omnira.app.storage.AndroidBackupStage
import io.flutter.FlutterInjector
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException

/** Keep the document URI out of Flutter and never request a persistent grant. */
internal class ReaderPhotoChannel(
    private val context: Context, messenger: BinaryMessenger,
    private var launchBooks: (() -> Unit)?, launch: (backup: Boolean) -> Unit,
) {
    constructor(context: Context, messenger: BinaryMessenger, launch: (backup: Boolean) -> Unit) :
        this(context, messenger, null, launch)

    private val resolver = context.contentResolver
    private val channel = MethodChannel(messenger, "dev.omnira.app/reader_photo")
    private val picker = ReaderPhotoPicker(
        FlutterInjector.instance().executorService(), ContextCompat.getMainExecutor(context), launch = launch,
    )

    init {
        channel.setMethodCallHandler { call, result ->
            val complete: (Any?, String?) -> Unit = { value, issue ->
                if (issue == null) result.success(value) else result.error(issue, null, null)
            }
            when (call.method) {
                "pickArtwork" -> picker.pickArtwork(complete)
                "pick" -> picker.pick(false, complete)
                "pickBackup" -> picker.pickBackup(call.arguments as? String, complete)
                "cancelBackup" -> {
                    picker.cancelBackup(call.arguments as? String)
                    result.success(null)
                }
                "pickBook" -> picker.pickBook(call.arguments as? String, complete)
                "pickBooks" -> {
                    val launch = launchBooks
                    when {
                        call.arguments != null -> complete(null, "book.invalid")
                        launch == null -> complete(null, "book.unavailable")
                        else -> picker.pickBooks(launch, complete)
                    }
                }
                "stageBook" -> {
                    val args = call.arguments as? Map<*, *>
                    picker.stageBook(args?.get("token") as? String, args?.get("index") as? Int, complete)
                }
                "endBooks" -> picker.endBooks(call.arguments as? String, complete)
                "releaseBook", "releaseBackup" -> picker.release(call.arguments as? String) {
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    fun selectedBooks(uris: List<Uri>) {
        if (!picker.selectingBooks) return
        val unique = linkedSetOf<Uri>()
        for (uri in uris) {
            unique.add(uri)
            if (unique.size > ReaderPhotoPicker.BOOK_LIMIT) return picker.cancel("countLimit")
        }
        val documents = unique.toList()
        // Validate and open each document separately. One malformed or
        // inaccessible result must not prevent importing its neighbours.
        picker.selectedBooks(documents.size) { selected(documents[it]) }
    }

    fun selected(uri: Uri?) {
        if (picker.selectingBooks) return
        if (uri == null) return picker.cancel()
        if (uri.scheme != ContentResolver.SCHEME_CONTENT || uri.authority.isNullOrEmpty()) {
            return picker.cancel("invalid")
        }
        val signal = CancellationSignal()
        val book = picker.book
        // Both callbacks run on the same picker worker. Prefer the opened
        // asset's own range; streamed documents can report a size by query.
        var expectedSize: Long? = null
        picker.read(signal::cancel, {
            reviewFile(uri, signal, book) { if (expectedSize == null) expectedSize = it }
        }, { expectedSize }) {
            val file = resolver.openAssetFileDescriptor(uri, "r", signal) ?: throw IOException()
            try {
                expectedSize = file.length.takeIf { it >= 0L }
                file.createInputStream()
            } catch (failure: Exception) {
                file.close()
                throw failure
            }
        }
    }

    private fun reviewFile(
        uri: Uri, signal: CancellationSignal, book: ReaderPhotoPicker.BookChoice?,
        reportSize: (Long) -> Unit,
    ): File {
        val columns = arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE)
        val name = resolver.query(uri, columns, null, null, null, signal)?.use { row ->
            check(row.moveToFirst() && row.isLast)
            val size = row.getColumnIndex(OpenableColumns.SIZE)
            if (size >= 0 && row.getType(size) == Cursor.FIELD_TYPE_INTEGER) {
                row.getLong(size).takeIf { it > 0 }?.let(reportSize)
            }
            row.getString(row.getColumnIndexOrThrow(OpenableColumns.DISPLAY_NAME))
        }
        require(!name.isNullOrBlank())
        val suffix = if (book != null) {
            require(name.length <= 512 && name.none { it.isISOControl() || it == '/' || it == '\\' })
            val format = name.substringAfterLast('.', "").lowercase()
            require(format in setOf("epub", "cbz", "pdf", "txt", "md"))
            require(book.format == null || format == book.format)
            book.name = name
            ".upload"
        } else ReaderPhotoPicker.reviewSuffix(name)
        signal.throwIfCanceled()
        val cache = File(AndroidBackupStage.prepare(context.cacheDir))
        return File.createTempFile("omnira-review-", suffix, cache)
    }

    fun pause() = picker.pause()

    fun close() {
        channel.setMethodCallHandler(null)
        launchBooks = null
        picker.close()
    }
}
