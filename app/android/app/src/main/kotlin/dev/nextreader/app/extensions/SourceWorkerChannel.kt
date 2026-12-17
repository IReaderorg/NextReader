package dev.nextreader.app.extensions

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.Closeable
import java.util.concurrent.CancellationException
import java.util.concurrent.TimeoutException

/** Registration and disposal are owned by the Flutter engine's lifecycle. */
class SourceWorkerChannel(context: Context, messenger: BinaryMessenger) : Closeable {
    private val client = IsolatedSourceClient(context)
    private val main = Handler(Looper.getMainLooper())
    private val channel = MethodChannel(messenger, "dev.nextreader.app/source_worker")
    private val running = mutableMapOf<String, Operation>()

    init {
        channel.setMethodCallHandler(::handle)
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "available" -> return result.success(client.available())
            "run", "cancel" -> Unit
            else -> return result.notImplemented()
        }
        try {
            val args = requireNotNull(call.arguments as? Map<*, *>)
            val id = requireNotNull(args["id"] as? String)
            require(validId.matches(id))
            if (call.method == "cancel") {
                val operation = running[id]
                operation?.close()
                return result.success(operation != null)
            }
            if (id in running) return result.error("busy", "Operation already running", null)
            val request = requireNotNull(args["request"] as? ByteArray)
            val origins = requireNotNull(args["origins"] as? List<*>)
            require(origins.size <= 32)
            val grants = origins.map { requireNotNull(it as? String) }.toSet()
            val operation = Operation(id, result)
            operation.start(request, grants)
            running[id] = operation
        } catch (failure: Exception) {
            result.fail(failure)
        }
    }

    private inner class Operation(
        val id: String,
        val result: MethodChannel.Result,
    ) : Closeable {
        private lateinit var session: Closeable
        private var pending: PendingReply<WorkerReply?>? = null

        fun start(request: ByteArray, grants: Set<String>) {
            session = client.execute(request, grants, ::fetch) { event ->
                if (running.remove(id) === this) {
                    pending?.cancel()
                    event.fold(result::success) { result.fail(it) }
                }
            }
        }

        // Called only on the transport thread. Flutter must be invoked on main.
        private fun fetch(request: WorkerFetch): WorkerReply? {
            val deadline = SystemClock.elapsedRealtime() + request.remainingMs
            val response = PendingReply<WorkerReply?>()
            main.post {
                val left = deadline - SystemClock.elapsedRealtime()
                if (running[id] !== this || left < 1) {
                    response.cancel()
                    return@post
                }
                pending = response
                val args = mapOf(
                    "id" to id,
                    "serial" to request.serial,
                    "url" to request.url,
                    "method" to request.method,
                    "headers" to request.headers,
                    "body" to request.body,
                    "remainingMs" to left.toInt(),
                    "maxBytes" to request.maxBytes,
                )
                try {
                    channel.invokeMethod("fetch", args, FetchResult(response))
                } catch (_: Exception) {
                    response.complete(null)
                }
            }
            return response.await((deadline - SystemClock.elapsedRealtime()).coerceAtLeast(0))
        }

        override fun close() {
            pending?.cancel()
            session.close()
        }
    }

    private class FetchResult(private val reply: PendingReply<WorkerReply?>) : MethodChannel.Result {
        override fun success(result: Any?) {
            reply.complete(runCatching {
                val args = requireNotNull(result as? Map<*, *>)
                val status = requireNotNull(args["status"] as? Int)
                val body = requireNotNull(args["body"] as? String)
                val headers = requireNotNull(args["headers"] as? Map<*, *>)
                require(headers.size <= 3)
                WorkerReply(
                    status,
                    headers.entries.associate { (k, v) ->
                        requireNotNull(k as? String) to requireNotNull(v as? String)
                    },
                    body,
                )
            }.getOrNull())
        }

        override fun error(code: String, message: String?, details: Any?) {
            reply.complete(null)
        }

        override fun notImplemented() {
            reply.complete(null)
        }
    }

    private fun MethodChannel.Result.fail(error: Throwable) {
        val code = when (error) {
            is CancellationException, is InterruptedException -> "cancelled"
            is TimeoutException -> "timeout"
            is UnsupportedOperationException -> "unavailable"
            is IllegalArgumentException -> "invalid"
            is IllegalStateException -> "busy"
            else -> "worker"
        }
        this.error(code, "Source operation failed", null)
    }

    override fun close() {
        channel.setMethodCallHandler(null)
        running.values.toList().forEach { it.close() }
        running.clear()
    }

    private companion object {
        val validId = Regex("[a-zA-Z0-9_-]{1,96}")
    }
}
