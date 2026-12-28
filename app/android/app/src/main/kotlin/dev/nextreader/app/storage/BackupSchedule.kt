package dev.nextreader.app.storage

import android.app.KeyguardManager
import android.content.Context
import android.os.Build
import android.os.UserManager
import androidx.annotation.RequiresApi
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.PeriodicWorkRequest
import androidx.work.WorkManager
import java.util.UUID
import java.util.concurrent.TimeUnit

// A worker keeps its original session across checkpoints. A private-mode
// transition invalidates it even if the user switches back before the next one.
internal class WorkerSession {
    private var epoch = 0L

    // Keyguard, profile and connectivity checks can block across a stop or
    // deadline. A successful reply must still belong to this invocation.
    inline fun checkpoint(running: () -> Boolean, permitted: () -> Boolean): Boolean =
        running() && permitted() && running()

    fun allowed(context: Context): Boolean {
        if (!NativeDownloads.available) return false
        val current = NativeDownloads.session(context.filesDir.absolutePath, epoch)
        if (current <= 0L) return false
        epoch = current
        return true
    }
}

// UserManager stays unlocked after the first unlock following boot.
// Both workers also require the current keyguard and privacy state.
internal fun deviceSessionAllowed(context: Context, session: WorkerSession): Boolean = runCatching {
    val guard = requireNotNull(context.getSystemService(KeyguardManager::class.java))
    Build.VERSION.SDK_INT >= Build.VERSION_CODES.N &&
        context.getSystemService(UserManager::class.java)?.isUserUnlocked == true &&
        !guard.isDeviceLocked && !guard.isKeyguardLocked &&
        session.allowed(context)
}.getOrDefault(false)

/** WorkManager and the platform bridge use the default app process. The
 * monitor covers grants, revocation and publication, never archive encoding
 * or copying the contents of a file. No request has application input data. */
@RequiresApi(29)
internal object BackupSchedule {
    private const val NAME = "nextreader_local_backup"
    private const val TIMEOUT = 8L
    private var active: BackupWorker? = null

    // App lock enrollment separately revokes the durable journal key.
    fun allowed(context: Context, session: WorkerSession = WorkerSession()): Boolean =
        deviceSessionAllowed(context, session)

    private fun library(context: Context): BackupLibrary {
        check(context.getSystemService(UserManager::class.java)?.isUserUnlocked == true)
        return BackupJournal(context).identity()
    }

    @Synchronized
    fun status(context: Context): Map<String, Any>? {
        val journal = BackupJournal(context)
        val current = runCatching { journal.read() }.getOrElse {
            return mapOf("state" to "interrupted")
        }
        if (current == null) return if (NativeBackup.available) mapOf("state" to "off") else null
        if (current.status != "active") return current.view()
        if (current.pending != null && active?.id != current.job) {
            return interrupt(context, current).view()
        }
        // A timeout reading WorkManager is not evidence that a job stopped.
        // Let the status caller offer retry without withdrawing a live grant.
        val info = WorkManager.getInstance(context).getWorkInfoById(current.job)
            .get(TIMEOUT, TimeUnit.SECONDS)
        val valid = runCatching {
            info != null && !info.state.isFinished &&
                current.library == library(context) && NativeBackup.available
        }.getOrDefault(false)
        if (!valid) return interrupt(context, current).view()
        return current.view()
    }

    @Synchronized
    fun approve(context: Context, request: Map<*, *>, approval: BackupApproval) {
        val session = WorkerSession()
        approval.requireCurrent { allowed(context, session) && NativeBackup.available }
        val journal = BackupJournal(context)
        check(journal.read()?.status != "active")
        val hours = requireNotNull(request["hours"] as? Int)
        val job = PeriodicWorkRequest.Builder(BackupWorker::class.java, hours.toLong(), TimeUnit.HOURS)
            .setConstraints(Constraints.Builder().setRequiresStorageNotLow(true).build())
            .build()
        val plan = BackupPlan.create(job.id, library(context), request)
        require(!plan.rolling || Build.VERSION.SDK_INT >= 30)
        approval.requireCurrent { allowed(context, session) }
        revoke(context)
        try {
            journal.enroll(plan)
            WorkManager.getInstance(context)
                .enqueueUniquePeriodicWork(NAME, ExistingPeriodicWorkPolicy.CANCEL_AND_REENQUEUE, job)
                .result.get(TIMEOUT, TimeUnit.SECONDS)
        } catch (failure: Exception) {
            revoke(context)
            throw failure
        }
    }

    @Synchronized
    fun revoke(context: Context) {
        // Even a withdrawal with no stored plan invalidates queued approvals.
        BackupApproval.invalidate()
        val journal = BackupJournal(context)
        val stored = runCatching { journal.read() }
        if (stored.isSuccess && stored.getOrNull() == null && active == null) return
        val job = stored.getOrNull()?.job ?: active?.id
        active?.withdraw()
        active = null
        // Removing the non-exportable key is the durable cutoff. Revocation
        // must not depend on a delivery or asynchronous cancellation callback.
        try {
            journal.revoke()
        } finally {
            stored.getOrNull()?.pending?.let { row ->
                runCatching { BackupPublication(context).discard(row) }
            }
            // Cancellation is asynchronous. A later approval reuses NAME,
            // but never the withdrawn job's ID.
            runCatching {
                val manager = WorkManager.getInstance(context)
                if (job != null) manager.cancelWorkById(job) else manager.cancelUniqueWork(NAME)
            }
        }
    }

    private fun interrupt(context: Context, plan: BackupPlan): BackupPlan {
        active?.withdraw()
        active = null
        val stopped = plan.interrupted()
        val journal = BackupJournal(context)
        try {
            journal.write(stopped)
        } catch (failure: Exception) {
            journal.revoke()
            throw failure
        } finally {
            plan.pending?.let { row -> runCatching { BackupPublication(context).discard(row) } }
            WorkManager.getInstance(context).cancelWorkById(plan.job)
        }
        return stopped
    }

    @Synchronized
    fun begin(worker: BackupWorker): BackupPlan? {
        // Two invocations of the same periodic request share its ID. A late
        // invocation must not cancel the owner still publishing or cleaning up.
        if (active?.id == worker.id) return null
        val context = worker.applicationContext
        val plan = BackupJournal(context).read()
        if (plan == null || plan.job != worker.id || plan.status != "active") {
            WorkManager.getInstance(context).cancelWorkById(worker.id)
            return null
        }
        if (active != null) return null
        if (!runCatching { plan.accepts(worker.id, library(context)) }.getOrDefault(false)) {
            interrupt(context, plan)
            return null
        }
        active = worker
        return plan
    }

    private fun checkCurrent(worker: BackupWorker, expected: BackupPlan): BackupJournal {
        check(active === worker && worker.proceed() && worker.id == expected.job)
        val context = worker.applicationContext
        val journal = BackupJournal(context)
        check(journal.read() == expected && expected.library == library(context))
        return journal
    }

    @Synchronized
    fun reserve(worker: BackupWorker, plan: BackupPlan, media: BackupPublication): PendingBackup {
        val journal = checkCurrent(worker, plan)
        val token = UUID.randomUUID()
        journal.write(plan.copy(pending = PendingBackup(0L, token)))
        val row = media.reserve(token)
        try {
            journal.write(plan.copy(pending = row))
        } catch (failure: Exception) {
            runCatching { media.discard(row) }
            throw failure
        }
        return row
    }

    @Synchronized
    @RequiresApi(30)
    fun publishRolling(worker: BackupWorker, expected: BackupPlan, row: PendingBackup, media: BackupPublication) {
        checkCurrent(worker, expected)
        check(expected.rolling && expected.pending == row)
        media.publish(row, worker::proceed)
        // Keep the journal pending until verification and retirement finish.
        // Recovery can only discard a still-pending document, never this copy.
    }

    @Synchronized
    @RequiresApi(30)
    fun trash(worker: BackupWorker, expected: BackupPlan, old: SavedBackup, newest: SavedBackup, media: BackupPublication) {
        checkCurrent(worker, expected)
        check(expected.rolling && newest.row == expected.pending && old in expected.copies)
        media.trash(old, newest, worker::proceed)
    }

    @Synchronized
    fun completeRolling(worker: BackupWorker, expected: BackupPlan, retained: List<SavedBackup>) {
        val journal = checkCurrent(worker, expected)
        check(expected.rolling && retained.last().row == expected.pending)
        journal.write(expected.copy(pending = null, saved = retained.size, copies = retained))
        active = null
    }

    @Synchronized
    fun publish(worker: BackupWorker, plan: BackupPlan, row: PendingBackup, media: BackupPublication) {
        val expected = plan.copy(pending = row)
        val journal = checkCurrent(worker, expected)
        val next = expected.published(row)
        media.publish(row, worker::proceed)
        journal.write(next)
        if (next.status == "full") {
            WorkManager.getInstance(worker.applicationContext).cancelWorkById(next.job)
        }
        active = null
    }

    @Synchronized
    fun finish(worker: BackupWorker, retryPlan: BackupPlan?): Boolean {
        if (active !== worker) return false
        active = null
        val context = worker.applicationContext
        val plan = BackupJournal(context).read() ?: return false
        if (plan.job != worker.id || plan.status != "active") return false
        // Only the anonymous Rust snapshot can be abandoned and retried.
        // Even a zero-ID reservation can mean the provider received a write.
        if (plan.pending == null && plan == retryPlan) return true
        interrupt(context, plan)
        return false
    }
}
