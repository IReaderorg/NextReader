package dev.omnira.app.storage

import android.content.Context
import android.os.PowerManager
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.PeriodicWorkRequest
import androidx.work.WorkInfo
import androidx.work.WorkManager
import androidx.work.WorkQuery
import java.util.concurrent.TimeUnit

internal class ScheduleError(val code: String) : Exception()

internal data class LibraryPlan(
    val epoch: Long, val hours: Int, val wifi: Boolean, val charging: Boolean,
    val filter: Int, val skipEmpty: Boolean, val queueNew: Boolean, val notify: Boolean,
) {
    val tag get() = "library.refresh.$epoch"

    fun options() = mapOf(
        "enabled" to true, "intervalHours" to hours, "wifiOnly" to wifi,
        "charging" to charging, "completed" to filter, "skipEmpty" to skipEmpty,
        "queueNew" to queueNew, "notifications" to notify,
    )

    fun control(context: Context, action: Int): Int {
        check(NativeDownloads.available)
        val result = NativeDownloads.periodicControl(
            context.filesDir.absolutePath, epoch, action, filter, skipEmpty, queueNew,
        )
        check(result >= 0)
        return result
    }

    companion object {
        fun read(epoch: Long, values: Map<*, *>): LibraryPlan {
            fun flag(key: String) = requireNotNull(values[key] as? Boolean)
            val hours = values["intervalHours"] as Int
            val filter = values["completed"] as Int
            require(epoch > 0 && hours in listOf(1, 2, 3, 6, 12, 24, 48, 168) && filter in 0..2)
            return LibraryPlan(epoch, hours, flag("wifiOnly"), flag("charging"), filter,
                flag("skipEmpty"), flag("queueNew"), flag("notifications"))
        }
    }
}

// The review may span a notification prompt. A new public session after a
// private-mode transition must obtain its own review, even for identical options.
internal class LibraryReview(val plan: LibraryPlan, val count: Int, val session: WorkerSession) {
    fun accepts(editor: Map<*, *>, allowed: (WorkerSession) -> Boolean): Boolean =
        allowed(session) && editor["approved"] == true &&
            editor["fingerprint"] == plan.epoch.toString() && LibraryPlan.read(plan.epoch, editor) == plan
}

internal object LibrarySchedule {
    private const val NAME = "omnira_library_refresh"
    private const val GRANT = 1
    private const val REVOKE = 2
    private const val ENROLLED = 3
    private const val PREPARE = 4
    private const val TIMEOUT = 8L
    private var draft: LibraryReview? = null
    val active = DownloadRuns()
    private val scheduled = WorkQuery.Builder.fromUniqueWorkNames(listOf(NAME))
        .addStates(listOf(WorkInfo.State.ENQUEUED, WorkInfo.State.BLOCKED, WorkInfo.State.RUNNING))
        .build()

    private fun prefs(context: Context) = context.getSharedPreferences(NAME, Context.MODE_PRIVATE)

    fun allowed(context: Context, session: WorkerSession = WorkerSession()) = runCatching {
        deviceSessionAllowed(context, session) &&
            context.getSystemService(PowerManager::class.java)?.isInteractive == true
    }.getOrDefault(false)

    fun current(context: Context): LibraryPlan? {
        val values = prefs(context).all
        val epoch = values["epoch"] as? Long ?: return null
        return LibraryPlan.read(epoch, values)
    }

    private fun request(plan: LibraryPlan) =
        PeriodicWorkRequest.Builder(LibraryWorker::class.java, plan.hours.toLong(), TimeUnit.HOURS)
            .addTag(plan.tag)
            .setConstraints(transferConstraints(plan.wifi, plan.charging))
            .setInitialDelay(plan.hours.toLong(), TimeUnit.HOURS)
            .build()

    private fun schedule(context: Context, job: PeriodicWorkRequest) {
        WorkManager.getInstance(context).enqueueUniquePeriodicWork(
            NAME, ExistingPeriodicWorkPolicy.CANCEL_AND_REENQUEUE, job,
        ).result.get(TIMEOUT, TimeUnit.SECONDS)
    }

    // A process can die between saving an approved plan and registering its
    // job. Preserve the cadence of an existing match. Never issue a grant.
    @Synchronized
    fun recover(context: Context): LibraryPlan? {
        val plan = current(context) ?: return null
        if (!allowed(context)) return plan
        if (plan.control(context, ENROLLED) != 1) {
            disable(context)
            return null
        }
        val jobs = WorkManager.getInstance(context).getWorkInfos(scheduled).get(TIMEOUT, TimeUnit.SECONDS)
        if (jobs.none { plan.tag in it.tags } && allowed(context)) schedule(context, request(plan))
        return plan
    }

    @Synchronized
    fun admit(context: Context, id: Long, tags: Set<String>): LibraryPlan? {
        if (!active.accepts(id)) return null
        val plan = current(context)
        if (plan == null) {
            cancel(context)
            return null
        }
        if (plan.tag !in tags) {
            recover(context)
            return null
        }
        return plan
    }

    @Synchronized
    fun load(context: Context): Map<String, Any> {
        val plan = recover(context) ?: return mapOf("enabled" to false)
        return plan.options() + ("sourceCount" to prefs(context).getInt("sourceCount", 0))
    }

    @Synchronized
    fun prepare(context: Context, editor: Map<*, *>): Map<String, Any> {
        draft = null
        val session = WorkerSession()
        if (!allowed(context, session)) throw ScheduleError("unavailable")
        val plan = LibraryPlan.read(DownloadSchedule.token(), editor)
        val count = plan.control(context, PREPARE)
        if (count < 1 || !allowed(context, session)) throw ScheduleError("unavailable")
        draft = LibraryReview(plan, count, session)
        return plan.options() + mapOf("fingerprint" to plan.epoch.toString(), "sourceCount" to count)
    }

    private fun stop(context: Context) {
        active.withdraw().takeIf { it > 0 }?.let { NativeDownloads.interrupt(it) }
        DownloadNotifications(context).clearLibrary()
    }

    private fun cancel(context: Context) {
        runCatching { WorkManager.getInstance(context).cancelUniqueWork(NAME) }
    }

    @Synchronized
    fun disable(context: Context) {
        draft = null
        stop(context)
        try {
            current(context)?.control(context, REVOKE)
        } finally {
            cancel(context)
            check(prefs(context).edit().clear().commit())
        }
    }

    @Synchronized
    fun save(context: Context, editor: Map<*, *>) {
        val review = draft ?: throw ScheduleError("changed")
        draft = null
        if (!review.accepts(editor) { allowed(context, it) }) throw ScheduleError("changed")
        val plan = review.plan
        val count = review.count
        if (plan.notify && !DownloadNotifications(context).allowed()) throw ScheduleError("permission")
        fun label(key: String) = if (!plan.notify) "" else requireNotNull(
            (editor[key] as? String)?.takeIf { it.isNotBlank() && it.length <= 160 },
        )
        val edit = prefs(context).edit().clear().putLong("epoch", plan.epoch)
            .putInt("sourceCount", count).putString("channel", label("channel")).putString("done", label("done"))
        plan.options().forEach { (key, value) ->
            when (value) {
                is Boolean -> edit.putBoolean(key, value)
                is Int -> edit.putInt(key, value)
                else -> error("library.invalid")
            }
        }
        val job = request(plan)
        stop(context)
        if (plan.control(context, GRANT) != 1) throw ScheduleError("changed")
        try {
            check(allowed(context, review.session) && edit.commit())
            schedule(context, job)
        } catch (failure: Exception) {
            cancel(context)
            prefs(context).edit().clear().commit()
            plan.control(context, REVOKE)
            throw failure
        }
    }

    fun runningLabel(context: Context): Pair<String, String>? {
        val store = prefs(context)
        val channel = store.getString("channel", null)?.takeIf { it.isNotBlank() } ?: return null
        val running = store.getString("running", null)?.takeIf { it.isNotBlank() } ?: channel
        return channel to running
    }

    @Synchronized
    fun completed(context: Context, plan: LibraryPlan, id: Long, running: () -> Boolean) {
        // Keep the original worker session even when private mode has already
        // been switched off again. A new session cannot authorize this alert.
        if (!plan.notify || !active.accepts(id) || !running() || current(context) != plan) return
        val prefs = prefs(context)
        DownloadNotifications(context, running).library(
            prefs.getString("channel", null) ?: return,
            prefs.getString("done", null) ?: return,
            id,
        )
    }
}
