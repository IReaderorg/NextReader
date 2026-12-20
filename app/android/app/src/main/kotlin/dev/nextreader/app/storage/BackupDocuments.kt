package dev.nextreader.app.storage

import android.content.ContentResolver
import android.database.Cursor
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException
import java.io.OutputStream

internal fun backupRoot(tree: Uri) =
    DocumentsContract.buildDocumentUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))

/** Consume the exact private stage before validating the destination, including
 * when a user has revoked the tree grant since the archive was prepared. */
internal class BackupDocuments(
    private val resolver: ContentResolver,
    private val granted: (Uri) -> Boolean,
) {
    fun write(cache: File, name: String, stage: String, destination: () -> Uri) {
        BackupTransfer.useStaged(cache, name, stage, AndroidBackupStage) { input, size ->
            val tree = destination()
            require(granted(tree))
            val document = DocumentsContract.createDocument(
                resolver, backupRoot(tree), "application/octet-stream", name
            ) ?: throw IOException("Could not create a new backup")
            val id = DocumentsContract.getDocumentId(document)
            require(!id.isNullOrBlank() && id != DocumentsContract.getTreeDocumentId(tree))
            require(document == DocumentsContract.buildDocumentUriUsingTree(tree, id))
            fun verified(bytes: Long) =
                granted(tree) && metadata(document)?.matches(id, name, bytes) == true
            var opened = false
            BackupTransfer.copy(
                input, size, ::verified,
                { openEmpty(document) { verified(0) }.also { opened = true } },
                { if (opened) DocumentsContract.deleteDocument(resolver, document) }
            )
        }
    }

    private fun metadata(document: Uri): BackupDocument? {
        val columns = arrayOf(
            Document.COLUMN_DOCUMENT_ID, Document.COLUMN_DISPLAY_NAME,
            Document.COLUMN_MIME_TYPE, Document.COLUMN_SIZE,
        )
        return resolver.query(document, columns, null, null, null)?.use { row ->
            if (!row.moveToFirst() || !row.isLast) return@use null
            val size = row.getColumnIndexOrThrow(Document.COLUMN_SIZE)
            if (row.getType(size) != Cursor.FIELD_TYPE_INTEGER) return@use null
            val type = row.getString(row.getColumnIndexOrThrow(Document.COLUMN_MIME_TYPE))
            BackupDocument(
                row.getString(row.getColumnIndexOrThrow(Document.COLUMN_DOCUMENT_ID)),
                row.getString(row.getColumnIndexOrThrow(Document.COLUMN_DISPLAY_NAME)),
                !type.isNullOrBlank() && type != Document.MIME_TYPE_DIR, row.getLong(size),
            )
        }
    }

    private fun openEmpty(document: Uri, verified: () -> Boolean): OutputStream {
        // Prefer a non-truncating descriptor. Some document providers support
        // only a stream. Recheck that exact new empty row before using it.
        val descriptor = try {
            resolver.openFileDescriptor(document, "rw") ?: throw IOException()
        } catch (_: FileNotFoundException) {
            null
        } catch (_: UnsupportedOperationException) {
            null
        } catch (_: IllegalArgumentException) {
            null
        }
        if (descriptor == null) {
            check(verified())
            return resolver.openOutputStream(document, "w") ?: throw IOException()
        }
        val output = ParcelFileDescriptor.AutoCloseOutputStream(descriptor)
        try {
            check(descriptor.statSize in -1L..0L && verified())
            return output
        } catch (failure: Exception) {
            runCatching { output.close() }
            throw failure
        }
    }
}
