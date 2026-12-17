package dev.nextreader.app.extensions

import java.io.IOException
import java.util.concurrent.CancellationException
import java.util.concurrent.CompletableFuture
import java.util.concurrent.TimeUnit

/** APIs 24–27 have no public Process.isIsolated(). Check both UIDs on every API. */
internal fun isIsolatedCaller(
    appUid: Int,
    callerUid: Int,
    workerUid: Int,
    isolated: Boolean?,
): Boolean = callerUid == appUid && appUid != workerUid && isolated != false

internal fun canBindWorker(
    enabled: Boolean,
    exported: Boolean,
    isolated: Boolean,
    separateProcess: Boolean,
): Boolean = enabled && !exported && isolated && separateProcess

/** One reply slot for one fetch. A delayed Dart callback cannot complete another fetch. */
internal class PendingReply<T> {
    private val result = CompletableFuture<T>()

    fun complete(value: T): Boolean = result.complete(value)

    fun cancel() {
        result.cancel(false)
    }

    fun await(remainingMs: Long): T = try {
        result.get(remainingMs, TimeUnit.MILLISECONDS)
    } catch (_: CancellationException) {
        throw IOException("Source operation cancelled")
    } finally {
        cancel()
    }
}
