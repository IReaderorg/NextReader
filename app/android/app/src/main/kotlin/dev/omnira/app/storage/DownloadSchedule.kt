package dev.omnira.app.storage

import android.content.Context
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequest
import androidx.work.WorkInfo
import androidx.work.WorkManager
import androidx.work.WorkQuery
import dev.omnira.app.storage.NativeDownloads.Notice
import java.security.SecureRandom
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

// A matching request will see the committed selection, including after a
// process restart. A stale prerequisite can keep even a matching successor
// blocked forever if, for example, the user no longer requires charging.
internal fun DownloadPolicy.wakeMode(waiting: List<Set<String>>): ExistingWorkPolicy? = when {
    !enabled -> null
    waiting.isEmpty() -> ExistingWorkPolicy.APPEND_OR_REPLACE
    waiting.all { acceptsRequest(it) } -> null
    else -> ExistingWorkPolicy.REPLACE
}

// An alert edit can interrupt a running slice, but must not reset the backoff
// of an already queued successor. If the edit fails, reconcile only after a
// durable rollback and only for the same approval and transfer constraints.
internal inline fun DownloadPolicy.applyEdit(
    previous: DownloadPolicy?,
    restore: () -> Unit,
    recover: () -> Unit,
    edit: (replace: Boolean) -> Unit,
) {
    val sameSchedule = enabled && previous != null && epoch == previous.epoch &&
        constraintTag == previous.constraintTag
    try {
        edit(!sameSchedule)
    } catch (failure: Exception) {
        restore()
        if (sameSchedule) runCatching(recover)
        throw failure
    }
}

// A cold worker can fail to open a profile awaiting foreground migration.
// Let a failed PENDING read reach DownloadWorker's bounded fallback. Only
// charge a failed slice against a confirmed, still-owned queue.
internal inline fun retryPendingSlice(
    failed: Boolean, pending: () -> Boolean, recordFailure: () -> Unit,
): Boolean {
    if (!pending()) return false
    if (!failed) return true
    recordFailure()
    return false
}

// The tap has already been authenticated. A cold profile can still need a
// foreground migration, so record the decision before even reading PENDING.
// A failing read or PAUSE keeps the marker for this enrollment's next wake.
internal inline fun DownloadPolicy.applyPause(
    requested: Boolean,
    remembered: () -> Long,
    persist: (Long) -> Boolean,
    pending: () -> Boolean,
    pause: () -> Unit,
): Boolean {
    if (!enabled) return false
    if (requested) {
        // Still try the durable Rust pause if writing preferences fails.
        runCatching { persist(epoch) }
    } else if (remembered() != epoch) return false
    val needed = pending()
    if (needed) pause()
    check(persist(0L))
    return needed
}

// The caller holds the same lock as admit(). A new worker cannot see an
// empty queue between this wake and the Rust transaction. If scheduling
// fails, both the paused rows and their retryable notification survive.
internal inline fun DownloadPolicy.applyPausedAction(
    approval: Long,
    command: Notice,
    posted: () -> Boolean,
    schedule: () -> Unit,
    commit: () -> Unit,
    dismiss: () -> Unit,
) {
    if (!command.paused || !enabled || !progress || approval != epoch || !posted()) return
    if (command == Notice.RESUME) schedule()
    commit()
    dismiss()
}

// WorkManager falls back to CONNECTED where a Wi-Fi request cannot be
// expressed. Both workers still enforce the selected interface themselves.
internal fun transferConstraints(wifi: Boolean, charging: Boolean, battery: Boolean = false): Constraints {
    val constraints = Constraints.Builder()
        .setRequiresBatteryNotLow(battery)
        .setRequiresCharging(charging)
    if (wifi) {
        val request = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
            .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .build()
        constraints.setRequiredNetworkRequest(request, NetworkType.CONNECTED)
    } else constraints.setRequiredNetworkType(NetworkType.CONNECTED)
    return constraints.build()
}

/** Android persists scheduling constraints, never the books or the queue. */
internal object DownloadSchedule {
    private const val NAME = "omnira_downloads"
    private const val TIMEOUT = 8L
    private const val PAUSE_EPOCH = "pauseEpoch"
    private const val FAILED_SLICE = "omnira.downloads.failed."
    private const val MAX_RETRIES = 4
    private val random by lazy { SecureRandom() }
    val commands = Executors.newSingleThreadExecutor()
    val active = DownloadRuns()
    private var firstWake = true
    // RUNNING may already have read an empty queue. Preserve the final
    // wake in that window. Exclude all historical finished requests.
    private val waiting = WorkQuery.Builder.fromUniqueWorkNames(listOf(NAME))
        .addStates(listOf(WorkInfo.State.ENQUEUED, WorkInfo.State.BLOCKED))
        .build()

    fun token(): Long = (random.nextLong() and Long.MAX_VALUE).coerceAtLeast(1L)

    private fun preferences(context: Context) =
        context.getSharedPreferences(NAME, Context.MODE_PRIVATE)

    fun policy(context: Context): DownloadPolicy? {
        val values = preferences(context).all
        if (values.isEmpty()) return null
        return DownloadPolicy.read(requireNotNull(values["epoch"] as? Long), values, values)
    }

    // Serialize the initial policy read with configure. Once admitted, the
    // worker must still recheck cancellation and connectivity per attempt.
    @Synchronized
    fun admit(context: Context, id: Long): DownloadPolicy? {
        clearInterrupted(context)
        val current = policy(context)?.takeIf { it.enabled && active.accepts(id) } ?: return null
        finishPause(context, current)
        return current
    }

    private fun clearInterrupted(context: Context, preserveReservation: Boolean = false) {
        if (!firstWake || !active.retireInterruptedPause(preserveReservation)) return
        firstWake = false
        DownloadNotifications(context).clearInterrupted()
    }

    private fun save(context: Context, policy: DownloadPolicy?) {
        val prefs = preferences(context)
        val edit = prefs.edit().clear()
        if (policy != null) {
            edit.putLong("epoch", policy.epoch)
            if (policy.enabled && prefs.getLong(PAUSE_EPOCH, 0L) == policy.epoch) {
                edit.putLong(PAUSE_EPOCH, policy.epoch)
            }
            policy.settings().forEach { (key, value) -> edit.putBoolean(key, value) }
            edit.putString("channel", policy.labels.channel)
                .putString("running", policy.labels.running)
                .putString("done", policy.labels.done)
                .putString("pause", policy.labels.pause)
                .putString("paused", policy.labels.paused)
                .putString("resume", policy.labels.resume)
                .putString("cancel", policy.labels.cancel)
        }
        check(edit.commit())
    }

    private fun control(context: Context, policy: DownloadPolicy, action: Int) =
        NativeDownloads.command(context.filesDir.absolutePath, policy.epoch, action)

    // Keep an interrupted pause tied to the exact device approval. PAUSE is
    // idempotent and only affects the already enrolled rows. Finish it before
    // allowing a new selection to acquire the same owner.
    private fun finishPause(
        context: Context, current: DownloadPolicy, requested: Boolean = false, interrupted: Boolean = false,
        run: Long = 0L, command: Notice = Notice.PAUSE,
    ): Boolean {
        val prefs = preferences(context)
        var changed = false
        current.applyPause(
            requested = requested,
            remembered = { prefs.getLong(PAUSE_EPOCH, 0L) },
            persist = { epoch ->
                if (epoch == 0L) prefs.edit().remove(PAUSE_EPOCH).commit()
                else prefs.edit().putLong(PAUSE_EPOCH, epoch).commit()
            },
            pending = { !interrupted || control(context, current, NativeDownloads.PENDING) },
            pause = {
                // A failed cancel can be retried from the app. Only a safe
                // pause may be replayed without its original notification.
                changed = if (run == 0L) control(context, current, NativeDownloads.PAUSE)
                else NativeDownloads.notice(context.filesDir.absolutePath, current.epoch, run, command)
            },
        )
        return changed
    }

    @Synchronized
    fun configure(context: Context, editor: Map<*, *>) {
        val old = policy(context)
        val next = DownloadPolicy.from(editor, old, ::token)
        if (old?.enabled == true && next.enabled) finishPause(context, old)
        if (next == old) return
        clearInterrupted(context)
        if (next.enabled && old?.enabled != true) {
            check(control(context, next, NativeDownloads.CAN_ENABLE))
        }
        next.applyEdit(old, restore = { save(context, old) }, recover = { recover(context) }) { replace ->
            if (old?.enabled == true) {
                val id = active.withdraw(sameApproval = old.epoch == next.epoch)
                if (id > 0) NativeDownloads.interrupt(id)
                if (!next.enabled) control(context, old, NativeDownloads.REVOKE)
            }
            save(context, next)
            if (old?.enabled == true) {
                if (next.enabled && control(context, next, NativeDownloads.PENDING)) {
                    enqueue(context, next, replace = replace)
                } else {
                    cancel(context)
                }
            }
            if (!next.enabled || !next.progress) DownloadNotifications(context).clearPaused()
        }
    }

    /** This foreground operation is the only handoff of newly selected work. */
    @Synchronized
    fun dispatch(context: Context, labels: Map<*, *>? = null): Boolean {
        var current = policy(context)?.takeIf { it.enabled } ?: return false
        // A notification from the last process cannot authorize a pause of
        // a new selection, even if the device approval is unchanged.
        clearInterrupted(context)
        finishPause(context, current)
        if (labels != null && active.idle()) {
            val localized = DownloadLabels.from(labels)
            if (localized != current.labels) {
                current = current.copy(labels = localized)
                save(context, current)
            }
        }
        if (control(context, current, NativeDownloads.ARM)) enqueue(context, current, foreground = true)
        return true
    }

    /** Reconcile a process interruption between committing and scheduling.
     * A stale WorkManager request or app startup can never approve new work. */
    @Synchronized
    fun recover(context: Context) {
        val current = policy(context) ?: return
        // Startup can already be queued when the receiver reserves a cold
        // tap. Leave the posted action available for the receiver to verify.
        // A scheduled worker cannot claim the slot until the tap is resolved.
        clearInterrupted(context, preserveReservation = true)
        if (!current.enabled) return
        finishPause(context, current)
        if (control(context, current, NativeDownloads.PENDING)) enqueue(context, current)
    }

    @Synchronized
    fun pause(context: Context, id: Long, interruptedEpoch: Long?, command: Notice) {
        if (!active.pausing(id)) return
        if (command.paused) return
        val current = policy(context)?.takeIf { it.enabled } ?: return
        val alerts = DownloadNotifications(context)
        if (interruptedEpoch != null) {
            if (!current.acceptsInterruptedPause(interruptedEpoch, firstWake) { alerts.hasAction(id, command) }) return
            firstWake = false
        }
        var cancelWork = true
        try {
            cancelWork = finishPause(
                context, current, requested = true, interrupted = interruptedEpoch != null,
                run = id, command = command,
            )
            if (cancelWork && command == Notice.PAUSE) runCatching { alerts.paused(current, id) }
        } finally {
            // A completed queue needs neither a durable pause nor cancellation.
            if (cancelWork) cancel(context) else DownloadNotifications(context).clearInterrupted()
            if (interruptedEpoch != null) active.retireInterruptedPause()
        }
    }

    @Synchronized
    fun pausedAction(context: Context, run: Long, epoch: Long, command: Notice) {
        val current = policy(context) ?: return
        val alerts = DownloadNotifications(context)
        current.applyPausedAction(
            epoch, command,
            posted = { alerts.hasAction(run, command) },
            // Do not reset another job's backoff or enroll a new selection.
            // Rust still checks the exact run and source before resuming.
            schedule = { enqueue(context, current) },
            commit = { NativeDownloads.notice(context.filesDir.absolutePath, epoch, run, command) },
            dismiss = alerts::clearPaused,
        )
    }

    private fun cancel(context: Context) {
        // The queue is already paused or revoked. A scheduler error cannot
        // undo that decision, and a delayed worker still has to pass admit.
        runCatching { WorkManager.getInstance(context).cancelUniqueWork(NAME) }
        DownloadNotifications(context).clear()
    }

    private fun pending(context: Context, id: Long, current: DownloadPolicy) =
        active.accepts(id) && policy(context) == current &&
            control(context, current, NativeDownloads.PENDING)

    @Synchronized
    fun next(context: Context, id: Long, current: DownloadPolicy) {
        if (pending(context, id, current)) enqueue(context, current)
    }

    // WorkManager's attempt count also includes constraint interruptions.
    // Carry only the number of failed slices to a delayed successor.
    private fun failures(tags: Set<String>) = (1..MAX_RETRIES).firstOrNull { "$FAILED_SLICE$it" in tags } ?: 0

    @Synchronized
    fun retry(context: Context, id: Long, current: DownloadPolicy, tags: Set<String>, failed: Boolean): Boolean {
        if (!active.accepts(id) || policy(context) != current) return false
        val work = WorkManager.getInstance(context)
        // A foreground request may already have scheduled a fresh selection.
        if (work.getWorkInfos(waiting).get(TIMEOUT, TimeUnit.SECONDS).isNotEmpty()) return false
        return retryPendingSlice(failed, { pending(context, id, current) && active.accepts(id) }) {
            val attempts = failures(tags)
            if (attempts < MAX_RETRIES) {
                submit(work, ExistingWorkPolicy.APPEND_OR_REPLACE, current, attempts + 1)
            } else {
                control(context, current, NativeDownloads.PAUSE)
                cancel(context)
            }
        }
    }

    @Synchronized
    fun enqueue(
        context: Context, current: DownloadPolicy, replace: Boolean = false, foreground: Boolean = false,
    ) {
        if (!current.enabled || policy(context) != current) return
        val work = WorkManager.getInstance(context)
        val mode = if (replace) {
            ExistingWorkPolicy.REPLACE
        } else {
            val requests = work.getWorkInfos(waiting).get(TIMEOUT, TimeUnit.SECONDS)
            // An explicit add or resume need not wait for an old backoff.
            if (foreground && requests.any {
                it.state == WorkInfo.State.ENQUEUED && (it.runAttemptCount > 0 || failures(it.tags) > 0)
            }) {
                ExistingWorkPolicy.REPLACE
            } else current.wakeMode(requests.map { it.tags }) ?: return
        }
        submit(work, mode, current)
    }

    private fun submit(work: WorkManager, mode: ExistingWorkPolicy, current: DownloadPolicy, attempt: Int = 0) {
        val job = OneTimeWorkRequest.Builder(DownloadWorker::class.java)
            .addTag(current.constraintTag)
            .setConstraints(transferConstraints(current.wifi, current.charging, current.battery))
            .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30L, TimeUnit.SECONDS)
        if (attempt > 0) job.addTag("$FAILED_SLICE$attempt")
            .setInitialDelay(30L shl (attempt - 1), TimeUnit.SECONDS)
        work.enqueueUniqueWork(NAME, mode, job.build()).result.get(TIMEOUT, TimeUnit.SECONDS)
    }
}
