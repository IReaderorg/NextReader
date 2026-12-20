package dev.nextreader.app.storage

import android.content.Context
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import androidx.annotation.Keep
import androidx.annotation.RequiresApi
import androidx.work.WorkManager
import androidx.work.Worker
import androidx.work.WorkerParameters

@Keep
internal object NativeBackup {
    val available: Boolean by lazy {
        runCatching {
            System.loadLibrary("nextreader_engine")
            protocol() == 1
        }.getOrDefault(false)
    }

    private external fun protocol(): Int
    external fun create(root: String, covers: Boolean, worker: BackupWorker): Boolean
}

@Keep
@RequiresApi(29)
internal class BackupWorker(context: Context, params: WorkerParameters) : Worker(context, params) {
    private var deadline = 0L
    @Volatile private var withdrawn = false
    private lateinit var plan: BackupPlan

    fun withdraw() { withdrawn = true }

    @Keep
    fun proceed() = !isStopped && !withdrawn && SystemClock.elapsedRealtime() < deadline

    @Keep
    fun deliver(fd: Int, bytes: Long): Boolean = runCatching {
        check(fd >= 0 && bytes in 1L..128L * 1024 * 1024)
        val media = BackupPublication(applicationContext)
        val row = BackupSchedule.reserve(this, plan, media)
        ParcelFileDescriptor.AutoCloseInputStream(ParcelFileDescriptor.fromFd(fd)).use {
            media.copy(row, it, bytes, ::proceed)
        }
        BackupSchedule.publish(this, plan, row, media)
        true
    }.getOrDefault(false)

    override fun doWork(): Result {
        deadline = SystemClock.elapsedRealtime() + 180_000L
        val completed = runCatching {
            plan = requireNotNull(BackupSchedule.begin(this))
            check(NativeBackup.available && proceed())
            NativeBackup.create(applicationContext.filesDir.canonicalPath, plan.covers, this)
        }.getOrDefault(false)
        if (!completed) {
            runCatching { BackupSchedule.finish(this) }
            // Cancelling by the worker ID cannot affect a newer approval.
            WorkManager.getInstance(applicationContext).cancelWorkById(id)
        }
        return Result.success()
    }
}
