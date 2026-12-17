package dev.nextreader.app.extensions

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Parcel
import android.os.ParcelFileDescriptor
import android.os.Process
import android.os.SystemClock
import android.system.Os
import android.system.OsConstants
import java.io.Closeable
import java.io.IOException
import java.util.UUID
import java.util.concurrent.CancellationException
import java.util.concurrent.Semaphore
import java.util.concurrent.TimeoutException

/** A different socket, cancellation token and disposable process for every operation. */
class IsolatedSourceClient(context: Context) {
    private val app = context.applicationContext
    private val main = Handler(Looper.getMainLooper())
    private val component = ComponentName(app, IsolatedSourceService::class.java)

    fun available(): Boolean {
        if (!Process.is64Bit() || "arm64-v8a" !in Build.SUPPORTED_64_BIT_ABIS) return false
        val service = runCatching {
            @Suppress("DEPRECATION")
            app.packageManager.getServiceInfo(component, 0)
        }.getOrNull() ?: return false
        return canBindWorker(
            service.enabled, service.exported,
            service.flags and ServiceInfo.FLAG_ISOLATED_PROCESS != 0,
            service.processName != app.applicationInfo.processName,
        )
    }

    /** Call on the main thread. The broker runs on a dedicated, interruptible I/O thread. */
    fun execute(
        request: ByteArray,
        approvedOrigins: Set<String>,
        broker: (WorkerFetch) -> WorkerReply?,
        onDone: (Result<ByteArray>) -> Unit,
    ): Closeable {
        check(Looper.myLooper() == main.looper)
        require(request.size in 1..Frames.MAX_FRAME)
        val budget = BrokerBudget(approvedOrigins)
        if (!available()) throw UnsupportedOperationException()
        if (!permits.tryAcquire()) throw IllegalStateException("Source worker busy")
        val session = Session(request, budget, broker, onDone)
        session.start()
        return session
    }

    private inner class Session(
        private val request: ByteArray,
        private val budget: BrokerBudget,
        private val broker: (WorkerFetch) -> WorkerReply?,
        private val onDone: (Result<ByteArray>) -> Unit,
    ) : ServiceConnection, Closeable {
        private val instance = UUID.randomUUID()
        private val token = instance.leastSignificantBits
        private val deadline = SystemClock.elapsedRealtime() + DEADLINE_MS
        private val watchdog = Runnable { fail(TimeoutException()) }
        @Volatile private var stage = "bind"
        private var bound = false
        private var done = false
        private var binder: IBinder? = null
        private var socket: ParcelFileDescriptor? = null
        private var io: Thread? = null

        fun start() {
            val intent = Intent().setComponent(component)
            main.postDelayed(watchdog, DEADLINE_MS)
            try {
                bound = if (Build.VERSION.SDK_INT >= 29) {
                    val name = instance.toString().replace("-", "")
                    app.bindIsolatedService(intent, Context.BIND_AUTO_CREATE, name, app.mainExecutor, this)
                } else {
                    app.bindService(intent, this, Context.BIND_AUTO_CREATE)
                }
                if (!bound) main.post { fail(IOException("Could not bind source service")) }
            } catch (failure: Exception) {
                main.post { fail(failure) }
            }
        }

        override fun onServiceConnected(name: ComponentName, service: IBinder) {
            if (done || binder != null) return
            binder = service
            try {
                stage = "create socket"
                val (local, peer) = ParcelFileDescriptor.createSocketPair()
                socket = local
                stage = "pass socket"
                peer.use { transact(service, IsolatedSourceService.START, it) }
                io = Thread({
                    val result = runCatching { exchange(local) }
                    main.post { finish(result) }
                }, "source-transport").also { it.start() }
            } catch (failure: Exception) {
                fail(failure)
            }
        }

        private fun exchange(local: ParcelFileDescriptor): ByteArray {
            stage = "open streams"
            val write = ParcelFileDescriptor.dup(local.fileDescriptor)
            ParcelFileDescriptor.AutoCloseOutputStream(write).use { output ->
                ParcelFileDescriptor.AutoCloseInputStream(local).use { input ->
                    val frames = Frames(input, output)
                    stage = "send request"
                    frames.write(request)
                    while (true) {
                        stage = "receive frame"
                        val frame = frames.read()
                        stage = "parse frame"
                        val event = WorkerEvents.fetchOrTerminal(frame) ?: return frame
                        stage = "check grants"
                        budget.authorize(event)
                        val now = SystemClock.elapsedRealtime()
                        val stopAt = minOf(deadline, now + event.remainingMs) - 20
                        if (now >= stopAt) throw TimeoutException()
                        stage = "await broker"
                        val reply = broker(event.copy(remainingMs = (stopAt - now).toInt()))
                        if (SystemClock.elapsedRealtime() >= stopAt) throw TimeoutException()
                        if (reply != null) budget.accept(reply)
                        stage = "send reply"
                        frames.write(WorkerEvents.response(event, reply))
                    }
                }
            }
        }

        private fun transact(service: IBinder, command: Int, peer: ParcelFileDescriptor? = null) {
            val data = Parcel.obtain()
            try {
                data.writeInterfaceToken(IsolatedSourceService.DESCRIPTOR)
                data.writeLong(token)
                peer?.writeToParcel(data, 0)
                if (!service.transact(command, data, null, IBinder.FLAG_ONEWAY)) throw IOException()
            } finally {
                data.recycle()
            }
        }

        override fun onNullBinding(name: ComponentName) = fail(IOException("Invalid worker binding"))
        override fun onBindingDied(name: ComponentName) = fail(IOException("Worker binding lost"))
        override fun onServiceDisconnected(name: ComponentName) {
            // Once the socket is active, its stream is authoritative. Binder
            // death can race a complete terminal frame already in the kernel.
            traceWorker(app, "disconnected during $stage")
            if (io == null) fail(IOException("Worker exited"))
        }

        override fun close() {
            if (Looper.myLooper() == main.looper) fail(CancellationException())
            else main.post { fail(CancellationException()) }
        }

        private fun fail(error: Throwable) = finish(Result.failure(error))

        private fun finish(result: Result<ByteArray>) {
            if (done) return
            done = true
            traceWorker(app, if (result.isSuccess) "completed" else "failed during $stage", result.exceptionOrNull())
            main.removeCallbacks(watchdog)
            if (result.isFailure) {
                runCatching { binder?.let { transact(it, IsolatedSourceService.CANCEL) } }
                io?.interrupt()
                runCatching { socket?.let { Os.shutdown(it.fileDescriptor, OsConstants.SHUT_RDWR) } }
            }
            runCatching { socket?.close() }
            if (bound) runCatching { app.unbindService(this) }
            permits.release()
            onDone(result)
        }
    }

    companion object {
        private const val DEADLINE_MS = 15_000L
        private val permits = Semaphore(if (Build.VERSION.SDK_INT >= 29) 2 else 1)
    }
}
