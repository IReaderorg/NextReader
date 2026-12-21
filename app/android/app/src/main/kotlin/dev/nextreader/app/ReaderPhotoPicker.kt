package dev.nextreader.app

import dev.nextreader.app.storage.AndroidBackupStage
import dev.nextreader.app.storage.BackupStage
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.InputStream
import java.io.OutputStream
import java.util.concurrent.Executor
import java.util.concurrent.RejectedExecutionException

/** One transient selection per activity. Only the worker touches the document. */
internal class ReaderPhotoPicker(
    private val worker: Executor,
    private val main: Executor,
    private val files: BackupStage = AndroidBackupStage,
    launch: (backup: Boolean) -> Unit,
) {
    private class Read(val cancelProvider: () -> Unit) {
        @Volatile var cancelled = false
        @Volatile var stream: InputStream? = null
    }

    private class Snapshot(val file: File, val key: Any, var size: Long? = null)
    private var snapshot: Snapshot? = null
    private var chooser: ((Boolean) -> Unit)? = launch
    private var reply: ((Any?, String?) -> Unit)? = null
    private var reading: Read? = null
    private var backup = false

    private var artwork = false

    fun pick(backup: Boolean = false, result: (Any?, String?) -> Unit) =
        choose(backup, false, result)

    fun pickArtwork(result: (Any?, String?) -> Unit) = choose(false, true, result)

    private fun choose(backup: Boolean, artwork: Boolean, result: (Any?, String?) -> Unit) {
        val scope = if (backup) "restore" else if (artwork) "art" else "paper"
        val launch = chooser ?: return result(null, "$scope.unavailable")
        if (reply != null || reading != null || snapshot != null) return result(null, "$scope.busy")
        this.backup = backup
        this.artwork = artwork
        reply = { value, issue -> result(value, issue?.let { "$scope.$it" }) }
        try {
            launch(backup)
        } catch (_: Exception) {
            cancel("unavailable")
        }
    }

    private fun finish(value: Any?, issue: String?) {
        val result = reply ?: return
        reply = null
        result(value, issue)
    }

    fun cancel(issue: String? = null) {
        if (reading == null) finish(null, issue)
    }

    fun read(cancelProvider: () -> Unit, createSnapshot: (() -> File)? = null, open: () -> InputStream) {
        if (reply == null || reading != null) return
        val task = Read(cancelProvider)
        val archive = backup
        val imageLimit = (if (artwork) 10 else 4) * 1024 * 1024
        reading = task
        try {
            worker.execute {
                var copy: Snapshot? = null
                val (value, issue) = try {
                    if (task.cancelled) null to null else open().use { input ->
                        task.stream = input
                        if (archive) {
                            val file = checkNotNull(createSnapshot).invoke()
                            val entry = files.inspect(file)
                            check(entry.size == 0L)
                            val owned = Snapshot(file, entry.key)
                            copy = owned
                            val failure = file.outputStream().use {
                                bounded(task, input, it, 128 * 1024 * 1024)
                            }
                            if (failure == null && !task.cancelled) {
                                val written = files.inspect(file)
                                check(written.key == entry.key && written.size > 0)
                                owned.size = written.size
                            }
                            file.path to failure
                        } else {
                            val bytes = ByteArrayOutputStream()
                            val failure = bounded(task, input, bytes, imageLimit)
                            (if (failure == null) bytes.toByteArray() else null) to failure
                        }
                    }
                } catch (_: Exception) {
                    null to "storage"
                } finally {
                    task.stream = null
                }
                main.execute {
                    reading = null
                    if (task.cancelled || issue != null) {
                        copy?.let(::discard)
                        if (!task.cancelled) finish(null, issue)
                    } else {
                        snapshot = copy
                        finish(value, null)
                    }
                }
            }
        } catch (_: RejectedExecutionException) {
            reading = null
            cancel("unavailable")
        }
    }

    // Only the operation that received this path may retire it. A replacement
    // at the same name is never part of the review.
    fun release(path: String?) {
        val owned = snapshot ?: return
        if (owned.file.path != path) return
        snapshot = null
        discard(owned)
    }

    private fun discard(owned: Snapshot) {
        try {
            worker.execute {
                runCatching {
                    val actual = files.inspect(owned.file)
                    if (actual.key == owned.key && (owned.size == null || actual.size == owned.size)) {
                        owned.file.delete()
                    }
                }
            }
        } catch (_: RejectedExecutionException) {
            // The process may be shutting down. Never do disk I/O on main.
        }
    }

    private fun bounded(task: Read, input: InputStream, output: OutputStream, limit: Int): String? {
        val chunk = ByteArray(64 * 1024)
        var left = limit
        while (!task.cancelled) {
            val n = input.read(chunk, 0, minOf(chunk.size, left + 1))
            if (n < 0) return if (left == limit) "invalid" else null
            if (n == 0) return "storage"
            if (n > left) return "limit"
            output.write(chunk, 0, n)
            left -= n
        }
        return null
    }

    // Opening the chooser pauses the activity. Only interrupt a read that
    // has already started, and never close a provider on the main thread.
    fun pause() {
        val task = reading ?: return
        if (task.cancelled) return
        task.cancelled = true
        finish(null, null)
        try {
            worker.execute {
                runCatching { task.cancelProvider() }
                runCatching { task.stream?.close() }
            }
        } catch (_: RejectedExecutionException) {
            // The read still observes cancellation and closes its stream.
        }
    }

    fun close() {
        chooser = null
        release(snapshot?.file?.path)
        pause()
        cancel()
    }

    companion object {
        // The engine distinguishes portable backups by extension. Never
        // put the external display name into a local path.
        fun reviewSuffix(name: String) = if (name.endsWith(".nrb", true)) ".nrb" else ".backup"
    }
}
