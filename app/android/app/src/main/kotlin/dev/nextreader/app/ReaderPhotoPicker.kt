package dev.nextreader.app

import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.util.concurrent.Executor
import java.util.concurrent.RejectedExecutionException

/** One transient selection per activity. Only the worker touches the document. */
internal class ReaderPhotoPicker(
    private val worker: Executor,
    private val main: Executor,
    launch: () -> Unit,
) {
    private class Read(val cancelProvider: () -> Unit) {
        @Volatile var cancelled = false
        @Volatile var stream: InputStream? = null
    }

    private var chooser: (() -> Unit)? = launch
    private var reply: ((ByteArray?, String?) -> Unit)? = null
    private var reading: Read? = null

    fun pick(result: (ByteArray?, String?) -> Unit) {
        val launch = chooser ?: return result(null, "paper.unavailable")
        if (reply != null || reading != null) return result(null, "paper.busy")
        reply = result
        try {
            launch()
        } catch (_: Exception) {
            cancel("paper.unavailable")
        }
    }

    private fun finish(bytes: ByteArray?, issue: String?) {
        val result = reply ?: return
        reply = null
        result(bytes, issue)
    }

    fun cancel(issue: String? = null) {
        if (reading == null) finish(null, issue)
    }

    fun read(cancelProvider: () -> Unit, open: () -> InputStream) {
        if (reply == null || reading != null) return
        val task = Read(cancelProvider)
        reading = task
        try {
            worker.execute {
                val (bytes, issue) = try {
                    if (task.cancelled) null to null else open().use { input ->
                        task.stream = input
                        bounded(task, input)
                    }
                } catch (_: Exception) {
                    null to "paper.storage"
                } finally {
                    task.stream = null
                }
                main.execute {
                    if (reading === task) {
                        reading = null
                        if (!task.cancelled) finish(bytes, issue)
                    }
                }
            }
        } catch (_: RejectedExecutionException) {
            reading = null
            cancel("paper.unavailable")
        }
    }

    private fun bounded(task: Read, input: InputStream): Pair<ByteArray?, String?> {
        val chunk = ByteArray(64 * 1024)
        val output = ByteArrayOutputStream()
        while (!task.cancelled) {
            val left = 4 * 1024 * 1024 - output.size()
            val n = input.read(chunk, 0, minOf(chunk.size, left + 1))
            if (n < 0) {
                if (output.size() == 0) return null to "paper.invalid"
                return output.toByteArray() to null
            }
            if (n == 0) return null to "paper.storage"
            if (n > left) return null to "paper.limit"
            output.write(chunk, 0, n)
        }
        return null to null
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
        pause()
        cancel()
    }
}
