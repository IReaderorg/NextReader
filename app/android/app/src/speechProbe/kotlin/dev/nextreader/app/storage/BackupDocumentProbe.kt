package dev.nextreader.app.storage

import android.Manifest
import android.content.ContentProvider
import android.content.ContentResolver
import android.content.ContentValues
import android.content.Context
import android.content.ContextWrapper
import android.content.pm.ProviderInfo
import android.database.Cursor
import android.database.MatrixCursor
import android.net.Uri
import android.os.Build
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
import java.security.MessageDigest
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
            if (case == Case.DIRECT && Build.VERSION.SDK_INT >= 30) {
                verifyRetirement(app.packageName, target, bytes)
            }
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

    // Reuse the closed DIRECT fixture. The resolver delegates only to this
    // unregistered provider. There is no base context or writable descriptor.
    @RequiresApi(30)
    private fun verifyRetirement(owner: String, file: File, bytes: ByteArray) {
        val row = PendingBackup(2L, UUID.randomUUID())
        val provider = object : ContentProvider() {
            var size = bytes.size.toLong()
            var reads = 0
            var updates = 0
            override fun onCreate() = true
            override fun getType(uri: Uri) = MIME
            override fun insert(uri: Uri, values: ContentValues?): Uri = error("Unexpected insert")
            override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int =
                error("Unexpected delete")
            override fun update(
                uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?,
            ): Int {
                updates++
                error("Unexpected trash")
            }

            override fun query(
                uri: Uri, projection: Array<out String>?, selection: String?,
                selectionArgs: Array<out String>?, sortOrder: String?,
            ): Cursor {
                check(uri.lastPathSegment == row.id.toString())
                reads++
                return MatrixCursor(requireNotNull(projection).toList().toTypedArray()).apply {
                    addRow(arrayOf<Any?>(row.id, owner, PendingBackup.FOLDER, row.name, 0, 0, size, 9L))
                }
            }

            override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
                check(uri.lastPathSegment == row.id.toString() && mode == "r")
                return ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
            }
        }
        val local = ContentResolver.wrap(provider)
        val media = BackupPublication(object : ContextWrapper(null) {
            override fun getPackageName() = owner
            override fun getContentResolver() = local
        })
        val digest = MessageDigest.getInstance("SHA-256").apply { update(bytes) }.backupDigest()
        // Initial check and first 64 KiB succeed. Cancel before the final byte.
        var polls = 0
        val cancelled = runCatching {
            media.inspect(row, provider.size, digest) { ++polls <= 2 }
        }
        check(polls == 3 && cancelled.exceptionOrNull() is IllegalStateException)
        val generation = media.inspect(row, provider.size, digest) { true }
        val newest = SavedBackup(row, 2L, provider.size, generation, digest)
        val prior = newest.copy(row = PendingBackup(1L, UUID.randomUUID()), publishedAt = 1L)
        // The provider now reports a short replacement, even with the same
        // generation. Recheck it before issuing any update to the prior row.
        val reads = provider.reads
        provider.size--
        val refused = runCatching {
            media.trash(prior, newest) {
                throw AssertionError("Changed replacement reached the retirement approval")
            }
        }
        check(refused.exceptionOrNull() is IllegalStateException)
        check(provider.reads == reads + 1 && provider.updates == 0)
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
