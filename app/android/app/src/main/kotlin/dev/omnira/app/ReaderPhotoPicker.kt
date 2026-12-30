package dev.omnira.app

import dev.omnira.app.storage.AndroidBackupStage
import dev.omnira.app.storage.BackupStage
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.InputStream
import java.io.OutputStream
import java.util.UUID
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
    private var retiring = false
    private var releaseReply: (() -> Unit)? = null
    private var chooser: ((Boolean) -> Unit)? = launch
    private var reply: ((Any?, String?) -> Unit)? = null
    private var reading: Read? = null
    private var backup = false
    private var backupOperation: String? = null

    private var artwork = false

    // The title is metadata only. The staged file always has a random name.
    class BookChoice(val format: String?, val multiple: Boolean = false) {
        var name: String? = null
    }
    var book: BookChoice? = null
        private set

    // The channel retains the selected documents only through this callback.
    // A token never grants the caller access to another picker's selection.
    private class Books(val count: Int, val open: (Int) -> Unit) {
        val token = UUID.randomUUID().toString()
        var interrupted = false
    }
    private var books: Books? = null
    val selectingBooks get() = book?.multiple == true

    fun pickBook(format: String?, result: (Any?, String?) -> Unit) =
        choose(true, false, result, BookChoice(format))

    fun pickBooks(launch: () -> Unit, result: (Any?, String?) -> Unit) =
        choose(true, false, result, BookChoice(null, multiple = true), start = launch)

    fun selectedBooks(count: Int, open: (Int) -> Unit) {
        if (!selectingBooks) return
        if (count <= 0) return cancel()
        if (count > BOOK_LIMIT) return cancel("countLimit")
        val selected = Books(count, open)
        books = selected
        finish(mapOf("token" to selected.token, "count" to count), null)
    }

    fun stageBook(token: String?, index: Int?, result: (Any?, String?) -> Unit) {
        val selected = books
        if (selected == null || token != selected.token || index == null || index !in 0 until selected.count) {
            return result(null, "book.invalid")
        }
        if (selected.interrupted) return result(null, null)
        choose(true, false, result, BookChoice(null), selected) { selected.open(index) }
    }

    fun endBooks(token: String?, result: (Any?, String?) -> Unit) {
        val selected = books
        if (selected == null || token != selected.token) return result(null, "book.invalid")
        books = null
        pause()
        release(snapshot?.file?.path) { result(null, null) }
    }

    fun pick(backup: Boolean = false, result: (Any?, String?) -> Unit) =
        choose(backup, false, result)

    fun pickBackup(operation: String?, result: (Any?, String?) -> Unit) {
        if (operation != null && !operation.matches(Regex("[0-9a-f]{32}"))) {
            return result(null, "restore.invalid")
        }
        choose(true, false, result, operation = operation)
    }

    fun cancelBackup(operation: String?) {
        if (operation == null || operation != backupOperation || book != null) return
        if (reading == null) cancel() else pause()
    }

    fun pickArtwork(result: (Any?, String?) -> Unit) = choose(false, true, result)

    private fun choose(
        backup: Boolean, artwork: Boolean, result: (Any?, String?) -> Unit,
        choice: BookChoice? = null, session: Books? = null, operation: String? = null, start: (() -> Unit)? = null,
    ) {
        val scope = when {
            choice != null -> "book"
            backup -> "restore"
            artwork -> "art"
            else -> "paper"
        }
        val launch = chooser ?: return result(null, "$scope.unavailable")
        if (reply != null || reading != null || snapshot != null || retiring || books !== session) {
            return result(null, "$scope.busy")
        }
        book = choice
        backupOperation = operation
        this.backup = backup
        this.artwork = artwork
        reply = { value, issue -> result(value, issue?.let { "$scope.$it" }) }
        try {
            if (start == null) launch(backup) else start()
        } catch (_: Exception) {
            cancel("unavailable")
        }
    }

    private fun finish(value: Any?, issue: String?) {
        val result = reply ?: return
        val choice = book
        reply = null
        backupOperation = null
        book = null
        if (choice != null && !choice.multiple) {
            val selected = if (value is String && choice.name != null) {
                mapOf("path" to value, "name" to choice.name)
            } else null
            result(selected, issue)
        } else result(value, issue)
    }

    fun cancel(issue: String? = null) {
        if (reading == null) finish(null, issue)
    }

    fun read(
        cancelProvider: () -> Unit, createSnapshot: (() -> File)? = null,
        expectedSize: () -> Long? = { null }, open: () -> InputStream,
    ) {
        if (reply == null || reading != null || selectingBooks) return
        val task = Read(cancelProvider)
        val archive = backup
        val choice = book
        val batchRead = books != null
        val imageLimit = (if (artwork) 10 else 4) * 1024 * 1024
        reading = task
        try {
            worker.execute {
                var copy: Snapshot? = null
                val (value, issue) = try {
                    if (task.cancelled) null to null else open().use { input ->
                        task.stream = input
                        if (task.cancelled) return@use null to null
                        if (archive) {
                            val file = checkNotNull(createSnapshot).invoke()
                            val entry = files.inspect(file)
                            check(entry.size == 0L)
                            val owned = Snapshot(file, entry.key)
                            copy = owned
                            if (task.cancelled) return@use null to null
                            val limitMiB = when {
                                choice == null && file.extension == "backup" -> 2048L
                                choice?.name?.substringAfterLast('.')?.lowercase() in listOf("pdf", "txt", "md") -> 32L
                                else -> 128L
                            }
                            val expected = expectedSize()
                            val failure = file.outputStream().use {
                                bounded(task, input, it, limitMiB * 1024 * 1024, expected)
                            }
                            if (failure == null && !task.cancelled) {
                                val written = files.inspect(file)
                                check(written.key == entry.key && written.size > 0)
                                check(expected == null || written.size == expected)
                                owned.size = written.size
                            }
                            file.path to failure
                        } else {
                            val bytes = ByteArrayOutputStream()
                            val failure = bounded(task, input, bytes, imageLimit.toLong())
                            (if (failure == null) bytes.toByteArray() else null) to failure
                        }
                    }
                } catch (failure: Exception) {
                    val invalid = batchRead && failure is IllegalArgumentException
                    null to (if (invalid) "invalid" else "storage")
                } finally {
                    task.stream = null
                }
                // Retire partial files before Dart can ask for the next book.
                if (task.cancelled || issue != null) {
                    copy?.let(::discardFile)
                    copy = null
                }
                main.execute {
                    reading = null
                    if (task.cancelled || issue != null) {
                        copy?.let { discard(it) }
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
    fun release(path: String?, done: (() -> Unit)? = null) {
        val owned = snapshot
        if (owned == null || owned.file.path != path) {
            done?.invoke()
            return
        }
        snapshot = null
        discard(owned, done)
    }

    private fun discardFile(owned: Snapshot) {
        runCatching {
            val actual = files.inspect(owned.file)
            if (actual.key == owned.key && (owned.size == null || actual.size == owned.size)) {
                owned.file.delete()
            }
        }
    }

    private fun discard(owned: Snapshot, done: (() -> Unit)? = null) {
        val waitForCleanup = books != null || done != null
        retiring = waitForCleanup
        releaseReply = done
        val finish = Runnable {
            retiring = false
            val reply = releaseReply
            releaseReply = null
            reply?.invoke()
        }
        try {
            worker.execute {
                discardFile(owned)
                if (waitForCleanup) main.execute(finish)
            }
        } catch (_: RejectedExecutionException) {
            // The process may be shutting down. Never do disk I/O on main.
            finish.run()
        }
    }

    private fun bounded(
        task: Read, input: InputStream, output: OutputStream, limit: Long, expected: Long? = null,
    ): String? {
        if (expected != null && expected > limit) return "limit"
        val ceiling = expected ?: limit
        if (ceiling <= 0) return "invalid"
        val chunk = ByteArray(64 * 1024)
        var left = ceiling
        while (!task.cancelled) {
            val n = input.read(chunk, 0, minOf(chunk.size.toLong(), left + 1).toInt())
            if (task.cancelled) return null
            if (n < 0) return when {
                expected != null && left != 0L -> "storage"
                left == ceiling -> "invalid"
                else -> null
            }
            if (n == 0) return "storage"
            if (n > left) return if (ceiling == limit) "limit" else "storage"
            output.write(chunk, 0, n)
            left -= n
        }
        return null
    }

    // Opening the chooser pauses the activity. Only interrupt a read that
    // has already started, and never close a provider on the main thread.
    fun pause() {
        // A launched chooser has no session yet. After selection, stop
        // between books as well as during a read. Leave any file already
        // handed to the importer intact until releaseBook or endBooks.
        books?.interrupted = true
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
        books = null
        val pending = releaseReply
        releaseReply = null
        pending?.invoke()
        release(snapshot?.file?.path)
        pause()
        cancel()
    }

    companion object {
        const val BOOK_LIMIT = 50

        // The engine distinguishes portable backups by extension. Never
        // put the external display name into a local path.
        fun reviewSuffix(name: String) = if (name.endsWith(".nrb", true)) ".nrb" else ".backup"
    }
}
