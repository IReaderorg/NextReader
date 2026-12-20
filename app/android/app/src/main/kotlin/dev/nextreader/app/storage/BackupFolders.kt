package dev.nextreader.app.storage

import android.app.Activity
import android.content.Intent
import android.database.Cursor
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.FileNotFoundException
import java.io.IOException
import java.io.OutputStream
import java.util.concurrent.Executors

/** App-private data stays private. A document tree is used only for explicit exports. */
internal class BackupFolders(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "dev.nextreader.app/folders")
    private val resolver = activity.applicationContext.contentResolver
    private val executor = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private var picker: MethodChannel.Result? = null
    @Volatile private var closed = false

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "pick" -> pick(result)
                "backupSchedule" -> background(result) {
                    if (Build.VERSION.SDK_INT < 29) null else BackupSchedule.status(activity.applicationContext)
                }
                "approveBackups" -> {
                    val approval = BackupApproval { !closed }
                    background(result) {
                        if (Build.VERSION.SDK_INT < 29) return@background false
                        BackupSchedule.approve(
                            activity.applicationContext,
                            requireNotNull(call.arguments as? Map<*, *>),
                            approval,
                        )
                        true
                    }
                }
                "revokeBackups" -> background(result) {
                    if (Build.VERSION.SDK_INT >= 29) BackupSchedule.revoke(activity.applicationContext)
                    true
                }
                "release" -> background(result) {
                    val tree = tree(call.argument<String>("id"))
                    if (granted(tree)) resolver.releasePersistableUriPermission(tree, ACCESS)
                    null
                }
                "prepareWrite" -> background(result) {
                    require(granted(tree(call.argument<String>("id"))))
                    AndroidBackupStage.prepare(activity.cacheDir)
                }
                "write" -> background(result) {
                    val name = requireNotNull(call.argument<String>("name"))
                    val stage = requireNotNull(call.argument<String>("staging"))
                    BackupTransfer.useStaged(activity.cacheDir, name, stage, AndroidBackupStage) { input, size ->
                        val tree = tree(call.argument<String>("id"))
                        require(granted(tree))
                        val document = DocumentsContract.createDocument(
                            resolver, root(tree), "application/octet-stream", name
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
                    null
                }
                else -> result.notImplemented()
            }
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

    @Suppress("DEPRECATION")
    private fun pick(result: MethodChannel.Result) {
        if (picker != null) {
            result.error("busy", "Finish choosing the previous folder first.", null)
            return
        }
        picker = result
        try {
            activity.startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                addFlags(ACCESS or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or Intent.FLAG_GRANT_PREFIX_URI_PERMISSION)
            }, REQUEST)
        } catch (_: Exception) {
            picker = null
            result.error("picker", "No folder picker is available.", null)
        }
    }

    fun handle(request: Int, status: Int, data: Intent?): Boolean {
        if (request != REQUEST) return false
        val result = picker ?: return true
        picker = null
        val uri = data?.data
        if (status != Activity.RESULT_OK || uri == null) {
            result.success(null)
            return true
        }
        background(result) {
            val selected = tree(uri.toString())
            require(data.flags and ACCESS == ACCESS)
            val existed = granted(selected)
            try {
                resolver.takePersistableUriPermission(selected, ACCESS)
                require(granted(selected))
                val columns = arrayOf(Document.COLUMN_DISPLAY_NAME, Document.COLUMN_MIME_TYPE, Document.COLUMN_FLAGS)
                val label = resolver.query(root(selected), columns, null, null, null)?.use { row ->
                    require(row.moveToFirst() && row.getString(1) == Document.MIME_TYPE_DIR)
                    require(row.getInt(2) and Document.FLAG_DIR_SUPPORTS_CREATE != 0)
                    row.getString(0)?.trim()?.take(180)
                }
                require(!label.isNullOrBlank())
                mapOf("id" to selected.toString(), "label" to label)
            } catch (failure: Exception) {
                if (!existed) runCatching { resolver.releasePersistableUriPermission(selected, ACCESS) }
                throw failure
            }
        }
        return true
    }

    private fun tree(value: String?) = Uri.parse(requireNotNull(value)).also {
        require(it.scheme == "content" && DocumentsContract.isTreeUri(it))
    }
    private fun root(tree: Uri) = DocumentsContract.buildDocumentUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))
    private fun granted(tree: Uri) = resolver.persistedUriPermissions.any {
        it.uri == tree && it.isReadPermission && it.isWritePermission
    }

    private fun background(result: MethodChannel.Result, action: () -> Any?) {
        executor.execute {
            try {
                val value = action()
                main.post { if (!closed) result.success(value) }
            } catch (_: Exception) {
                main.post { if (!closed) result.error("folder", "Check your folder access and free space.", null) }
            }
        }
    }

    fun close() {
        closed = true
        channel.setMethodCallHandler(null)
        picker?.success(null)
        picker = null
        executor.shutdown()
    }

    companion object {
        private const val REQUEST = 0x4e42
        private const val ACCESS = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
    }
}
