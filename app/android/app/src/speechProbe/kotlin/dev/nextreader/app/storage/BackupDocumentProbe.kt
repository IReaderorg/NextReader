package dev.nextreader.app.storage

import android.Manifest
import android.content.ContentResolver
import android.content.Context
import android.content.pm.ProviderInfo
import android.database.Cursor
import android.database.MatrixCursor
import android.os.CancellationSignal
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import android.provider.DocumentsProvider
import androidx.annotation.RequiresApi
import java.io.File
import java.io.FileDescriptor
import java.io.FileNotFoundException
import java.io.IOException
import java.util.UUID

/** Called only after the standalone instrumentation has identified its own cache
 * and consumed a document-specific challenge. The provider is never registered. */
@RequiresApi(29)
internal object BackupDocumentProbe {
    private const val AUTHORITY = "dev.nextreader.app.probe.voice.synthetic"
    private const val NAME = "NextReader-2026-01-02T03-04-05.nrb"
    private const val MIME = "application/octet-stream"
    private enum class Case { UNKNOWN, DELAYED, REPLACED, REVOKED, DENIED, OCCUPIED, DIRECT, STREAM }

    fun run(app: Context): Int {
        check(app.packageName == "dev.nextreader.app.probe.voice")
        check(Looper.myLooper() != Looper.getMainLooper())
        val cache = AndroidBackupStage.manual.prepare(app.cacheDir, app.noBackupFilesDir)
        check(cache == AndroidBackupStage.manual.current(app.cacheDir))
        check(cache == File(app.cacheDir.canonicalFile, "nextreader-manual-backups"))
        val bytes = ByteArray(64 * 1024 + 1) { it.toByte() }
        for (case in Case.entries) {
            val id = UUID.randomUUID().toString().replace("-", "")
            withFile(File(cache, ".nextreader-$id.tmp")) { stage ->
                withFile(File(cache, "document-$id.tmp")) { target ->
                    stage.writeBytes(bytes)
                    exercise(app, case, stage, target, bytes)
                }
            }
        }
        return Case.entries.size
    }

    private fun withFile(file: File, action: (File) -> Unit) {
        check(file.createNewFile())
        val identity = AndroidBackupStage.inspect(file).key
        try {
            action(file)
        } finally {
            if (file.exists()) {
                check(AndroidBackupStage.inspect(file).key == identity && file.delete())
            }
        }
    }

    private fun exercise(app: Context, case: Case, stage: File, target: File, bytes: ByteArray) {
        val prior = if (case == Case.OCCUPIED) byteArrayOf(42) else byteArrayOf()
        if (prior.isNotEmpty()) target.writeBytes(prior)
        val provider = Fixture(case, stage, target)
        // attachInfo validates these in-memory attributes. No manifest entry,
        // OS grant, picker, network transport or public directory is involved.
        provider.attachInfo(app, ProviderInfo().apply {
            packageName = app.packageName
            applicationInfo = app.applicationInfo
            authority = AUTHORITY
            exported = true
            grantUriPermissions = true
            readPermission = Manifest.permission.MANAGE_DOCUMENTS
            writePermission = readPermission
        })
        val tree = DocumentsContract.buildTreeDocumentUri(AUTHORITY, "root")
        val resolver = ContentResolver.wrap(provider)
        var denied = false
        val documents = BackupDocuments(resolver) {
            check(it == tree)
            denied = case == Case.DENIED || (case == Case.REVOKED && provider.closed)
            !denied
        }
        val failure = runCatching {
            documents.write(requireNotNull(stage.parentFile), NAME, stage.name) { tree }
        }.exceptionOrNull()
        check(!stage.exists() && provider.deletes == 0)
        check(denied == (case == Case.DENIED || case == Case.REVOKED))
        check(provider.creates == if (case == Case.DENIED) 0 else 1)
        if (case == Case.DENIED || case == Case.OCCUPIED) {
            check(failure is IllegalArgumentException && provider.modes.isEmpty())
            check(target.length() == prior.size.toLong() && target.readBytes().contentEquals(prior))
            return
        }
        check(provider.modes == if (case == Case.STREAM) listOf("rw", "w") else listOf("rw"))
        check(provider.closed && target.length() == bytes.size.toLong())
        check(target.readBytes().contentEquals(bytes))
        check(provider.afterClose == if (case == Case.REVOKED) 0 else 1)
        if (case == Case.DIRECT || case == Case.STREAM) {
            check(failure == null)
        } else {
            check(failure is IOException && failure.message == "backup.unconfirmed")
        }
        if (case == Case.DELAYED) {
            // A later independent observation can see the full size. The write
            // itself must already have returned without polling or recreating it.
            val uri = DocumentsContract.buildDocumentUriUsingTree(tree, "new")
            checkNotNull(resolver.query(uri, null, null, null, null)).use {
                check(it.moveToFirst() && it.getLong(it.getColumnIndexOrThrow(Document.COLUMN_SIZE)) == target.length())
            }
        }
    }

    private class Fixture(
        private val case: Case, private val stage: File, private val target: File,
    ) : DocumentsProvider() {
        var creates = 0
        var deletes = 0
        var afterClose = 0
        val modes = mutableListOf<String>()
        private var descriptor: FileDescriptor? = null
        val closed get() = descriptor?.valid() == false

        override fun onCreate() = true
        override fun queryRoots(projection: Array<out String>?): Cursor = error("No listing")
        override fun queryChildDocuments(
            parentDocumentId: String, projection: Array<out String>?, sortOrder: String?,
        ): Cursor = error("No listing")
        override fun isChildDocument(parentDocumentId: String, documentId: String) =
            parentDocumentId == "root" && documentId == "new"

        override fun createDocument(parentDocumentId: String, mimeType: String, displayName: String): String {
            creates++
            check(!stage.exists() && creates == 1)
            check(parentDocumentId == "root" && mimeType == MIME && displayName == NAME)
            return "new"
        }

        override fun queryDocument(documentId: String, projection: Array<out String>?): Cursor {
            check(documentId == "new" && creates == 1)
            if (closed) afterClose++
            val id = if (closed && case == Case.REPLACED) "other" else documentId
            val size = when {
                closed && case == Case.UNKNOWN -> null
                afterClose == 1 && case == Case.DELAYED -> 0L
                else -> target.length()
            }
            return MatrixCursor(arrayOf(
                Document.COLUMN_DOCUMENT_ID, Document.COLUMN_DISPLAY_NAME,
                Document.COLUMN_MIME_TYPE, Document.COLUMN_SIZE,
            )).apply { addRow(arrayOf<Any?>(id, NAME, MIME, size)) }
        }

        override fun openDocument(
            documentId: String, mode: String, signal: CancellationSignal?,
        ): ParcelFileDescriptor {
            modes.add(mode)
            check(documentId == "new" && creates == 1 && descriptor == null)
            if (case == Case.STREAM && mode == "rw") throw FileNotFoundException()
            check(mode == if (case == Case.STREAM) "w" else "rw")
            val flags = if (mode == "w") ParcelFileDescriptor.MODE_WRITE_ONLY else ParcelFileDescriptor.MODE_READ_WRITE
            return ParcelFileDescriptor.open(target, flags).also { descriptor = it.fileDescriptor }
        }

        override fun deleteDocument(documentId: String) {
            deletes++
            error("Unexpected delete")
        }
    }
}
