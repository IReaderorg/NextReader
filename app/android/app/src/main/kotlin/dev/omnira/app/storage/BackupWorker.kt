package dev.omnira.app.storage

import android.content.Context
import android.os.ParcelFileDescriptor
import android.os.Build
import android.os.SystemClock
import androidx.annotation.Keep
import androidx.annotation.RequiresApi
import androidx.work.WorkManager
import androidx.work.Worker
import androidx.work.WorkerParameters
import java.security.DigestInputStream
import java.security.MessageDigest

@Keep
internal object NativeBackup {
    val available: Boolean by lazy {
        runCatching {
            System.loadLibrary("omnira_engine")
            protocol() == 1
        }.getOrDefault(false)
    }

    private external fun protocol(): Int
    external fun expired(entries: LongArray, maximum: Int, days: Int, mib: Int, now: Long): Int
    external fun create(root: String, covers: Boolean, worker: BackupWorker): Boolean
}

@Keep
@RequiresApi(29)
internal class BackupWorker(context: Context, params: WorkerParameters) : Worker(context, params) {
    private var deadline = 0L
    private val session = WorkerSession()
    private var nextPrivacyCheck = 0L
    private var sessionPaused = false
    @Volatile private var withdrawn = false
    private lateinit var plan: BackupPlan
    private val progress = ScheduledProgress(context, "background_backup")

    fun withdraw() { withdrawn = true }

    @Keep
    fun proceed(): Boolean = progress.current && allowed() && progress.current

    private fun allowed(): Boolean = session.checkpoint({
        !isStopped && !withdrawn && !sessionPaused && SystemClock.elapsedRealtime() < deadline
    }) {
        if (!BackupSchedule.allowed(applicationContext, session)) sessionPaused = true
        !sessionPaused
    }

    // Keep cancellation cheap on every buffer. Publication and retirement
    // always use proceed() directly, regardless of the streaming cadence.
    private fun streaming(): Boolean {
        val now = SystemClock.elapsedRealtime()
        if (isStopped || withdrawn || now >= deadline) return false
        if (now < nextPrivacyCheck) return true
        if (!proceed()) return false
        nextPrivacyCheck = now + 250L
        return true
    }

    @Keep
    fun deliver(fd: Int, bytes: Long): Boolean = runCatching {
        check(fd >= 0 && bytes in 1L..128L * 1024 * 1024)
        // Only an anonymous snapshot can be abandoned safely. Retire the
        // notification controls atomically before reserving a visible file.
        check(progress.beginPublication())
        val media = BackupPublication(applicationContext)
        val row = BackupSchedule.reserve(this, plan, media)
        val hash = if (plan.rolling) MessageDigest.getInstance("SHA-256") else null
        ParcelFileDescriptor.AutoCloseInputStream(ParcelFileDescriptor.fromFd(fd)).use { stream ->
            val source = if (hash == null) stream else DigestInputStream(stream, hash)
            media.copy(row, source, bytes, ::streaming)
        }
        if (hash != null && Build.VERSION.SDK_INT >= 30) {
            rotate(media, row, bytes, hash.backupDigest())
        } else {
            BackupSchedule.publish(this, plan, row, media)
        }
        true
    }.getOrDefault(false)

    @RequiresApi(30)
    private fun rotate(media: BackupPublication, row: PendingBackup, bytes: Long, digest: String) {
        val expected = plan.copy(pending = row)
        BackupSchedule.publishRolling(this, expected, row, media)
        val generation = media.inspect(row, bytes, digest, ::streaming)
        val newest = SavedBackup(row, System.currentTimeMillis(), bytes, generation, digest)
        val all = plan.copies + newest
        check(all.distinctBy { it.row.id }.size == all.size)
        val entries = LongArray(all.size * 2) { index ->
            val entry = all[index / 2]
            if (index % 2 == 0) entry.publishedAt else entry.size
        }
        val expired = NativeBackup.expired(entries, plan.maximum, plan.days, plan.mib, newest.publishedAt)
        check(expired in 0 until all.size)
        val retained = all.drop(expired)
        // A missing or replaced retained item must not count as a good copy.
        for (old in retained.dropLast(1)) check(proceed() && media.unchanged(old))
        for (old in plan.copies.take(expired)) {
            check(media.inspect(old.row, old.size, old.digest, ::streaming) == old.generation)
        }
        for (old in plan.copies.take(expired)) {
            BackupSchedule.trash(this, expected, old, newest, media)
        }
        BackupSchedule.completeRolling(this, expected, retained)
    }

    override fun doWork(): Result {
        // A locked screen or temporary private session is not an interrupted
        // publication. Retry later without opening the library or journal.
        if (isStopped || !BackupSchedule.allowed(applicationContext, session)) return Result.retry()
        deadline = SystemClock.elapsedRealtime() + 180_000L
        val completed = try {
            runCatching {
                plan = BackupSchedule.begin(this) ?: return Result.success()
                check(NativeBackup.available && proceed())
                progress.start()
                while (progress.ready(::allowed)) {
                    // A pause disposes the anonymous snapshot. Resume always
                    // starts a new consistent snapshot under the same grant.
                    if (NativeBackup.create(applicationContext.filesDir.canonicalPath, plan.covers, this)) {
                        return@runCatching true
                    }
                    if (progress.current) break
                }
                false
            }.getOrDefault(false)
        } finally {
            progress.close()
        }
        if (!completed) {
            // End only this occurrence on cancel or pause timeout. A pending
            // journal entry still follows the existing interrupted-write path.
            val skipped = progress.cancelled || progress.paused
            val retryPlan = if (::plan.isInitialized && (skipped || isStopped || sessionPaused)) plan else null
            if (runCatching { BackupSchedule.finish(this, retryPlan) }.getOrDefault(false)) {
                return if (skipped) Result.success() else Result.retry()
            }
            // Cancelling by the worker ID cannot affect a newer approval.
            WorkManager.getInstance(applicationContext).cancelWorkById(id)
        }
        return Result.success()
    }
}
