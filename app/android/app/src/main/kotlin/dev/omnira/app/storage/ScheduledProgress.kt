package dev.omnira.app.storage

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import androidx.core.content.ContextCompat
import java.util.UUID
import java.util.concurrent.Semaphore
import java.util.concurrent.TimeUnit

/** One WorkManager execution, never the entire recurring schedule. An old tap
 * cannot cancel a newer run or cross a pause/resume or publication boundary. */
internal class WorkerActions {
    @Volatile var token = UUID.randomUUID().toString()
        private set
    @Volatile var paused = false
        private set
    @Volatile var cancelled = false
        private set
    private var publishing = false

    @Synchronized
    fun act(expected: String?, action: String?): Boolean {
        if (cancelled || publishing || token != expected) return false
        when {
            action == "cancel" -> cancelled = true
            action == "pause" && !paused -> paused = true
            action == "resume" && paused -> paused = false
            else -> return false
        }
        token = UUID.randomUUID().toString()
        return true
    }

    fun current(expected: String): Boolean = expected == token && !paused && !cancelled

    // A paused occurrence can wait only while it still has a resume control.
    // Leave it paused so the worker skips just this run and never auto-resumes.
    fun canContinue(hasResume: () -> Boolean): Boolean = !cancelled && (!paused || hasResume())

    @Synchronized
    fun publish(expected: String): Boolean {
        if (publishing || !current(expected)) return false
        publishing = true
        return true
    }
}

/** Receives actions without a Flutter engine. Waits only outside JNI calls,
 * with no open database or file transaction and the original worker deadline. */
internal class ScheduledProgress(
    private val context: Context,
    private val id: String,
    private val interrupt: () -> Unit = {},
) : BroadcastReceiver() {
    companion object {
        private const val FILE = "worker_notification_labels"
        // WorkManager cancels asynchronously. Share only the two periodic
        // notification slots, never a worker, activity or persisted identity.
        private val slots = mutableMapOf<Int, Any>()
        private val keys = listOf(
            "pause", "paused", "resume", "cancel", "backup", "createBackup", "updateLibrary",
        )

        fun localize(context: Context, labels: Map<*, *>) {
            val edit = context.getSharedPreferences(FILE, Context.MODE_PRIVATE).edit()
            for (key in keys) {
                val label = OperationNotificationSpec.sanitizeText(labels[key] as? String) ?: return
                edit.putString(key, label)
            }
            edit.apply()
        }
    }

    private val actions = WorkerActions()
    private val wake = Semaphore(0)
    private val notifications = OperationNotifications(context, slots)
    private var labels: Map<String, *> = emptyMap<String, String>()
    private var channel = ""
    private var title = ""
    private var listening = false
    private var showing = false
    private var attempt = actions.token
    val cancelled get() = actions.cancelled
    val paused get() = actions.paused
    val current get() = actions.current(attempt)

    @Synchronized
    fun start(library: Pair<String, String>? = null) {
        // A missing permission, locale cache or receiver must never fail a job.
        runCatching {
            if (!notifications.allowed()) return
            labels = context.getSharedPreferences(FILE, Context.MODE_PRIVATE).all
            channel = library?.first ?: labels["backup"] as? String ?: return
            title = if (library == null) labels["createBackup"] as? String ?: return
                else labels["updateLibrary"] as? String ?: library.second
            ContextCompat.registerReceiver(
                context, this, IntentFilter(OperationNotificationSpec.WORKER_COMMAND).apply {
                    addDataScheme(OperationNotificationSpec.SCHEME)
                }, ContextCompat.RECEIVER_NOT_EXPORTED,
            )
            listening = true
            render()
        }
    }

    private fun render(controls: Boolean = true) {
        showing = notifications.show(
            id = id, status = if (paused) "paused" else "running", channelName = channel,
            title = title, detail = if (paused) labels["paused"] as? String else null,
            completed = 0, total = 0, indeterminate = true, notifyOnFinish = false,
            controlId = if (controls) actions.token else null, actions = labels,
        )
    }

    @Synchronized
    override fun onReceive(context: Context, intent: Intent) {
        if (!listening || !showing || intent.action != OperationNotificationSpec.WORKER_COMMAND) return
        val tap = OperationNotificationSpec.tap(intent) ?: return
        if (tap.id != id || !actions.act(tap.token, tap.command)) return
        if (paused || cancelled) runCatching { interrupt() }
        if (cancelled) {
            showing = false
            notifications.clear(id)
        } else render()
        wake.release()
    }

    // Serialize with onReceive so we see the result of the paused replacement.
    @Synchronized
    private fun canWait(): Boolean {
        if (actions.canContinue { showing && notifications.allowed() }) return true
        showing = false
        return false
    }

    fun ready(allowed: () -> Boolean): Boolean {
        while (!cancelled && allowed()) {
            attempt = actions.token
            if (current) return true
            if (!canWait()) return false
            wake.tryAcquire(1L, TimeUnit.SECONDS)
        }
        return false
    }

    @Synchronized
    fun beginPublication(): Boolean {
        if (!actions.publish(attempt)) return false
        if (showing) render(controls = false)
        return true
    }

    @Synchronized
    fun close() {
        if (listening) runCatching { context.unregisterReceiver(this) }
        notifications.clearOngoing()
        listening = false
        showing = false
    }
}
