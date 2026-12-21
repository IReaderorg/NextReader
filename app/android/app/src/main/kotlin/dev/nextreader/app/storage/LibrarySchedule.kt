package dev.nextreader.app.storage

import android.content.Context
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.PowerManager
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.NetworkType
import androidx.work.PeriodicWorkRequest
import androidx.work.WorkManager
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

internal object LibrarySchedule {
    private const val NAME = "nextreader_library_refresh"
    private const val GRANT = 1
    private const val REVOKE = 2
    private const val ENROLLED = 3
    private const val PREPARE = 4
    private var draft: Pair<LibraryPlan, Int>? = null
    val active = DownloadRuns()

    private fun prefs(context: Context) = context.getSharedPreferences(NAME, Context.MODE_PRIVATE)

    fun allowed(context: Context) = BackupSchedule.allowed(context) &&
        context.getSystemService(PowerManager::class.java)?.isInteractive == true

    fun current(context: Context): LibraryPlan? {
        val values = prefs(context).all
        val epoch = values["epoch"] as? Long ?: return null
        return LibraryPlan.read(epoch, values)
    }

    @Synchronized
    fun load(context: Context): Map<String, Any> {
        val plan = current(context) ?: return mapOf("enabled" to false)
        if (allowed(context) && plan.control(context, ENROLLED) != 1) {
            disable(context)
            return mapOf("enabled" to false)
        }
        return plan.options() + ("sourceCount" to prefs(context).getInt("sourceCount", 0))
    }

    @Synchronized
    fun prepare(context: Context, editor: Map<*, *>): Map<String, Any> {
        draft = null
        if (!allowed(context)) throw ScheduleError("unavailable")
        val plan = LibraryPlan.read(DownloadSchedule.token(), editor)
        val count = plan.control(context, PREPARE)
        if (count < 1) throw ScheduleError("unavailable")
        draft = plan to count
        return plan.options() + mapOf("fingerprint" to plan.epoch.toString(), "sourceCount" to count)
    }

    private fun stop(context: Context) {
        active.withdraw().takeIf { it > 0 }?.let { NativeDownloads.interrupt(it) }
        DownloadNotifications(context).clearLibrary()
    }

    @Synchronized
    fun disable(context: Context) {
        draft = null
        val plan = current(context) ?: return
        stop(context)
        plan.control(context, REVOKE)
        check(prefs(context).edit().clear().commit())
        WorkManager.getInstance(context).cancelUniqueWork(NAME)
    }

    @Synchronized
    fun save(context: Context, editor: Map<*, *>) {
        val (plan, count) = draft ?: throw ScheduleError("changed")
        draft = null
        if (!allowed(context) || editor["approved"] != true ||
            editor["fingerprint"] != plan.epoch.toString() || LibraryPlan.read(plan.epoch, editor) != plan
        ) throw ScheduleError("changed")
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
        val constraints = Constraints.Builder().setRequiresCharging(plan.charging)
        if (plan.wifi) {
            val request = NetworkRequest.Builder().addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
                .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET).build()
            constraints.setRequiredNetworkRequest(request, NetworkType.CONNECTED)
        } else constraints.setRequiredNetworkType(NetworkType.CONNECTED)
        val job = PeriodicWorkRequest.Builder(LibraryWorker::class.java, plan.hours.toLong(), TimeUnit.HOURS)
            .addTag(plan.tag).setConstraints(constraints.build())
            .setInitialDelay(plan.hours.toLong(), TimeUnit.HOURS).build()
        stop(context)
        if (plan.control(context, GRANT) != 1) throw ScheduleError("changed")
        try {
            check(allowed(context) && edit.commit())
            WorkManager.getInstance(context).enqueueUniquePeriodicWork(
                NAME, ExistingPeriodicWorkPolicy.CANCEL_AND_REENQUEUE, job,
            ).result.get(8, TimeUnit.SECONDS)
        } catch (failure: Exception) {
            prefs(context).edit().clear().commit()
            plan.control(context, REVOKE)
            throw failure
        }
    }

    @Synchronized
    fun completed(context: Context, plan: LibraryPlan, id: Long) {
        if (!plan.notify || !active.accepts(id) || !allowed(context) || current(context) != plan) return
        val prefs = prefs(context)
        DownloadNotifications(context).library(
            prefs.getString("channel", null) ?: return,
            prefs.getString("done", null) ?: return,
        )
    }
}
