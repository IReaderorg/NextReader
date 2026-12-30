package dev.omnira.app.storage

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executor
import java.util.concurrent.Executors

internal fun stopScheduledWork(method: String, disableLibrary: () -> Unit, revokeBackups: () -> Unit) {
    when (method) {
        "stopBackups" -> revokeBackups()
        "revokeBackups" -> try {
            disableLibrary()
        } finally {
            // A failed library withdrawal still blocks the lock or restore,
            // but must not prevent revocation of the backup journal key.
            revokeBackups()
        }
        else -> error("backup.invalid")
    }
}

// Hold the tree through delivery. Another activity must not adopt a grant
// while an older operation can still revoke it. Provider calls stay off main.
internal class PendingFolderGrant(private val key: String) {
    private var rollback: (() -> Unit)? = null

    fun persist(missing: () -> Int, take: (Int) -> Unit, release: (Int) -> Unit) {
        check(owners.putIfAbsent(key, this) == null)
        val added = missing()
        if (added != 0) rollback = { release(added) }
        take(added)
    }

    // Reserve before dispatch. Activity teardown drains queued worker calls,
    // so a delayed release must not run after a new grant.
    fun reserveRelease(access: () -> Int, release: (Int) -> Unit): (() -> Unit)? {
        if (owners.putIfAbsent(key, this) != null) return null
        return {
            if (owners[key] === this) {
                try {
                    val held = access()
                    if (held != 0) release(held)
                } finally {
                    commit()
                }
            }
        }
    }

    // Keep ownership until Flutter accepts the selection. A detached
    // channel must roll back on the same worker as the provider calls.
    fun deliver(worker: Executor, send: () -> Unit) {
        if (owners[key] !== this) return
        try {
            send()
            commit()
        } catch (_: RuntimeException) {
            worker.execute { cancel() }
        }
    }

    fun cancel() {
        if (owners[key] !== this) return
        runCatching { rollback?.invoke() }
        commit()
    }

    fun commit() {
        rollback = null
        owners.remove(key, this)
    }

    private companion object {
        val owners = ConcurrentHashMap<String, PendingFolderGrant>()
    }
}

/** App-private data stays private. A document tree is used only for explicit exports. */
internal class BackupFolders(
    private val activity: Activity, messenger: BinaryMessenger,
    private val launch: (Intent, (Int, Intent?) -> Unit) -> Unit,
) {
    private val channel = MethodChannel(messenger, "dev.omnira.app/folders")
    private val resolver = activity.applicationContext.contentResolver
    private val documents = BackupDocuments(resolver, ::granted)
    private val executor = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private var picker: MethodChannel.Result? = null
    private var reviewing: PendingFolderGrant? = null
    @Volatile private var closed = false

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "pick" -> pick(result)
                "backupSchedule" -> background(result) {
                    if (Build.VERSION.SDK_INT < 29) null else
                        BackupSchedule.status(activity.applicationContext)?.plus(
                            "retentionSupported" to (Build.VERSION.SDK_INT >= 30),
                        )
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
                "stopBackups", "revokeBackups" -> background(result) {
                    val context = activity.applicationContext
                    stopScheduledWork(
                        call.method,
                        disableLibrary = { LibrarySchedule.disable(context) },
                        revokeBackups = {
                            if (Build.VERSION.SDK_INT >= 29) BackupSchedule.revoke(context)
                        },
                    )
                    true
                }
                "release" -> {
                    val id = (call.arguments as? Map<*, *>)?.get("id") as? String
                    val release = id?.let { key ->
                        val selected by lazy { tree(key) }
                        PendingFolderGrant(key).reserveRelease({ access(selected) }) { held ->
                            resolver.releasePersistableUriPermission(selected, held)
                        }
                    }
                    if (release == null) result.error("folder", null, null)
                    else background(result) {
                        release()
                        null
                    }
                }
                "prepareWrite" -> background(result) {
                    require(granted(tree(call.argument<String>("id"))))
                    AndroidBackupStage.manual.prepare(activity.cacheDir, activity.noBackupFilesDir).path
                }
                "discardStage" -> background(result) {
                    val name = requireNotNull(call.argument<String>("name"))
                    val stage = requireNotNull(call.argument<String>("staging"))
                    val directory = AndroidBackupStage.manual.current(activity.cacheDir)
                    BackupTransfer.useStaged(directory, name, stage, AndroidBackupStage) { _, _ -> }
                    null
                }
                "write" -> background(result) {
                    val name = requireNotNull(call.argument<String>("name"))
                    val stage = requireNotNull(call.argument<String>("staging"))
                    val directory = AndroidBackupStage.manual.current(activity.cacheDir)
                    documents.write(directory, name, stage) { tree(call.argument<String>("id")) }
                    null
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun pick(result: MethodChannel.Result) {
        if (picker != null) {
            result.error("busy", "Finish choosing the previous folder first.", null)
            return
        }
        picker = result
        try {
            launch(Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                addFlags(ACCESS or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or Intent.FLAG_GRANT_PREFIX_URI_PERMISSION)
            }, ::handle)
        } catch (_: Exception) {
            picker = null
            result.error("picker", "No folder picker is available.", null)
        }
    }

    private fun handle(status: Int, data: Intent?) {
        val result = picker ?: return
        if (closed || reviewing != null) return
        val uri = data?.data
        if (status != Activity.RESULT_OK || uri == null) {
            picker = null
            result.success(null)
            return
        }
        val grant = PendingFolderGrant(uri.toString())
        reviewing = grant
        executor.execute {
            val selection = try {
                check(!closed)
                val selected = tree(uri.toString())
                // A nested document URI would be resolved as its parent tree.
                require(!selected.authority.isNullOrBlank() && selected.pathSegments.size == 2)
                require(data.flags and ACCESS == ACCESS)
                val columns = arrayOf(Document.COLUMN_DISPLAY_NAME, Document.COLUMN_MIME_TYPE, Document.COLUMN_FLAGS)
                val label = resolver.query(backupRoot(selected), columns, null, null, null)?.use { row ->
                    require(row.moveToFirst() && row.isLast && row.getString(1) == Document.MIME_TYPE_DIR)
                    require(row.getInt(2) and Document.FLAG_DIR_SUPPORTS_CREATE != 0)
                    row.getString(0)?.trim()?.take(180)
                }
                require(!label.isNullOrBlank())
                check(!closed)
                grant.persist(
                    missing = { missingAccess(access(selected), data.flags) },
                    take = { added ->
                        if (added != 0) resolver.takePersistableUriPermission(selected, added)
                        require(granted(selected))
                    },
                    release = { resolver.releasePersistableUriPermission(selected, it) },
                )
                mapOf("id" to selected.toString(), "label" to label)
            } catch (_: Exception) {
                grant.cancel()
                null
            }
            val queued = main.post {
                if (closed) return@post
                reviewing = null
                picker = null
                if (selection == null) {
                    result.error("folder", "Check your folder access and free space.", null)
                } else {
                    grant.deliver(executor) { result.success(selection) }
                }
            }
            if (!queued) grant.cancel()
        }
    }

    private fun tree(value: String?) = Uri.parse(requireNotNull(value)).also {
        require(it.scheme == "content" && DocumentsContract.isTreeUri(it))
    }
    private fun granted(tree: Uri) = access(tree) == ACCESS
    private fun access(tree: Uri): Int {
        val grant = resolver.persistedUriPermissions.firstOrNull { it.uri == tree } ?: return 0
        return (if (grant.isReadPermission) Intent.FLAG_GRANT_READ_URI_PERMISSION else 0) or
            (if (grant.isWritePermission) Intent.FLAG_GRANT_WRITE_URI_PERMISSION else 0)
    }

    private fun background(result: MethodChannel.Result, action: () -> Any?) {
        executor.execute {
            try {
                val value = action()
                main.post { if (!closed) result.success(value) }
            } catch (_: BackupWriteUnconfirmed) {
                main.post { if (!closed) result.error("backup.unconfirmed", null, null) }
            } catch (_: Exception) {
                main.post { if (!closed) result.error("folder", "Check your folder access and free space.", null) }
            }
        }
    }

    fun close() {
        if (closed) return
        closed = true
        channel.setMethodCallHandler(null)
        runCatching { picker?.success(null) }
        picker = null
        // Queue behind any in-flight provider call on this activity's worker.
        reviewing?.let { grant -> executor.execute { grant.cancel() } }
        reviewing = null
        executor.shutdown()
    }

    companion object {
        private const val ACCESS = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION

        fun missingAccess(held: Int, flags: Int): Int {
            val added = ACCESS and held.inv()
            require(added == 0 || flags and Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION != 0)
            return added
        }
    }
}
