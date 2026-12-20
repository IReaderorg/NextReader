package dev.nextreader.app.storage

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

/** Android persists scheduling constraints, never the books or the queue. */
internal object DownloadSchedule {
    private const val NAME = "nextreader_downloads"
    private const val TIMEOUT = 8L
    private val random by lazy { SecureRandom() }
    val commands = Executors.newSingleThreadExecutor()
    val active = DownloadRuns()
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
    fun admit(context: Context, id: Long): DownloadPolicy? =
        policy(context)?.takeIf { it.enabled && active.accepts(id) }

    private fun save(context: Context, policy: DownloadPolicy?) {
        val edit = preferences(context).edit().clear()
        if (policy != null) {
            edit.putLong("epoch", policy.epoch)
            policy.settings().forEach { (key, value) -> edit.putBoolean(key, value) }
            edit.putString("channel", policy.labels.channel)
                .putString("running", policy.labels.running)
                .putString("done", policy.labels.done)
                .putString("pause", policy.labels.pause)
        }
        check(edit.commit())
    }

    private fun control(context: Context, policy: DownloadPolicy, action: Int) =
        NativeDownloads.command(context.filesDir.absolutePath, policy.epoch, action)

    @Synchronized
    fun configure(context: Context, editor: Map<*, *>) {
        val old = policy(context)
        val next = DownloadPolicy.from(editor, old, ::token)
        if (next == old) return
        if (next.enabled && old?.enabled != true) {
            check(control(context, next, NativeDownloads.CAN_ENABLE))
        }
        try {
            if (old?.enabled == true) {
                val id = active.withdraw()
                if (id > 0) NativeDownloads.interrupt(id)
                if (!next.enabled) control(context, old, NativeDownloads.REVOKE)
            }
            save(context, next)
            if (old?.enabled == true) {
                if (next.enabled && control(context, next, NativeDownloads.PENDING)) {
                    enqueue(context, next, replace = true)
                } else {
                    cancel(context)
                }
            }
        } catch (failure: Exception) {
            save(context, old)
            throw failure
        }
    }

    /** This foreground operation is the only handoff of newly selected work. */
    @Synchronized
    fun dispatch(context: Context): Boolean {
        val current = policy(context)?.takeIf { it.enabled } ?: return false
        if (control(context, current, NativeDownloads.ARM)) enqueue(context, current)
        return true
    }

    /** Reconcile a process interruption between committing and scheduling.
     * A stale WorkManager request or app startup can never approve new work. */
    @Synchronized
    fun recover(context: Context) {
        val current = policy(context)?.takeIf { it.enabled } ?: return
        if (control(context, current, NativeDownloads.PENDING)) enqueue(context, current)
    }

    @Synchronized
    fun pause(context: Context, id: Long, expected: DownloadPolicy? = null) {
        if (!active.accepts(id)) return
        val current = policy(context)?.takeIf { it.enabled } ?: return
        if (expected != null && current != expected) return
        NativeDownloads.interrupt(id)
        control(context, current, NativeDownloads.PAUSE)
        cancel(context)
    }

    private fun cancel(context: Context) {
        WorkManager.getInstance(context).cancelUniqueWork(NAME)
        DownloadNotifications(context).clear()
    }

    @Synchronized
    fun enqueue(context: Context, current: DownloadPolicy, replace: Boolean = false) {
        if (!current.enabled || policy(context) != current) return
        val work = WorkManager.getInstance(context)
        val mode = if (replace) {
            ExistingWorkPolicy.REPLACE
        } else {
            val requests = work.getWorkInfos(waiting).get(TIMEOUT, TimeUnit.SECONDS)
            current.wakeMode(requests.map { it.tags }) ?: return
        }
        val constraints = Constraints.Builder()
            .setRequiresBatteryNotLow(current.battery)
            .setRequiresCharging(current.charging)
        if (current.wifi) {
            val request = NetworkRequest.Builder()
                .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
                .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                .build()
            constraints.setRequiredNetworkRequest(request, NetworkType.CONNECTED)
        } else {
            constraints.setRequiredNetworkType(NetworkType.CONNECTED)
        }
        val job = OneTimeWorkRequest.Builder(DownloadWorker::class.java)
            .addTag(current.constraintTag)
            .setConstraints(constraints.build())
            .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30L, TimeUnit.SECONDS)
            .build()
        work.enqueueUniqueWork(NAME, mode, job).result.get(TIMEOUT, TimeUnit.SECONDS)
    }
}
