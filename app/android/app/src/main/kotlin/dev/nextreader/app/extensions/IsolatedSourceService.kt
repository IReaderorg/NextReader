package dev.nextreader.app.extensions

import android.app.Service
import android.content.Intent
import android.os.Binder
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Parcel
import android.os.ParcelFileDescriptor
import android.os.Process
import androidx.annotation.Keep

/** This process accepts only a fresh socket and a cancellation token. Never a path or PID. */
class IsolatedSourceService : Service() {
    private val main = Handler(Looper.getMainLooper())
    private var active = false

    private val endpoint = object : Binder() {
        override fun onTransact(code: Int, data: Parcel, reply: Parcel?, flags: Int): Boolean {
            if (code != START && code != CANCEL) return super.onTransact(code, data, reply, flags)
            data.enforceInterface(DESCRIPTOR)
            val caller = getCallingUid()
            if (!isIsolatedCaller(applicationInfo.uid, caller, Process.myUid(), isolated())) return false
            val token = data.readLong()
            if (code == CANCEL) {
                if (owner.owns(caller, token)) exitWorker()
                return true
            }
            val socket = ParcelFileDescriptor.CREATOR.createFromParcel(data)
            if (!owner.acquire(caller, Process.myUid(), token)) {
                socket.close()
                return false
            }
            main.post {
                active = true
                main.postDelayed({ exitWorker() }, WORKER_DEADLINE_MS)
                Thread(null, { serve(socket) }, "source-runtime", 4L shl 20).start()
            }
            return true
        }
    }

    override fun onBind(intent: Intent?): IBinder = endpoint

    override fun onUnbind(intent: Intent?): Boolean {
        if (active) exitWorker()
        return false
    }

    private fun serve(socket: ParcelFileDescriptor) {
        socket.use {
            // Load first. A failed library load leaves Kotlin owning and closing the socket.
            val native = NativeWorker
            traceWorker(this, "native start")
            val status = native.run(it.detachFd())
            traceWorker(this, "native return $status")
        }
        // Wait for the application to finish reading the terminal frame and unbind.
    }

    private fun isolated(): Boolean? =
        if (Build.VERSION.SDK_INT >= 28) Process.isIsolated() else null

    private fun exitWorker() {
        // Always self-terminate. The client never provides a process identifier.
        if (Process.myUid() != applicationInfo.uid && isolated() != false) {
            Process.killProcess(Process.myPid())
        }
    }

    companion object {
        // Process lifetime, so a rebound service cannot execute a second plugin.
        private val owner = WorkerOwner()
        internal const val DESCRIPTOR = "dev.nextreader.app.extensions.worker.v1"
        internal const val START = IBinder.FIRST_CALL_TRANSACTION
        internal const val CANCEL = START + 1
        private const val WORKER_DEADLINE_MS = 16_000L
    }
}

@Keep
internal object NativeWorker {
    init {
        System.loadLibrary("nextreader_js_host")
    }

    external fun run(fd: Int): Int
}
