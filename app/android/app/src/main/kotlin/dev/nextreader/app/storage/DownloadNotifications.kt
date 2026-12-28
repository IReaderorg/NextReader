package dev.nextreader.app.storage

import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import dev.nextreader.app.MainActivity
import dev.nextreader.app.R
import java.util.Calendar

/** One worker can reuse a stable window, never a previous clock decision. */
internal class NotificationWindow(
    private val revision: () -> Long,
    private val read: () -> IntArray?,
) {
    private data class Snapshot(val revision: Long, val hours: List<Int>)
    private var cached: Snapshot? = null

    fun allows(fresh: Boolean = false, minute: () -> Int): Boolean {
        val current = revision()
        if (current <= 0L) return false
        if (fresh || cached?.revision != current) {
            cached = null
            val hours = read()?.toList() ?: return false
            if (revision() != current) return false
            cached = Snapshot(current, hours)
        }
        return permits(minute)
    }

    // Do not join a different privacy or quiet-hours revision during IPC.
    fun stillAllowed(minute: () -> Int): Boolean =
        cached?.revision == revision() && permits(minute)

    private fun permits(minute: () -> Int): Boolean {
        val hours = cached?.hours ?: return false
        return hours.isEmpty() || (hours.size == 2 && hours.all { it in 0 until 1440 } &&
            !quietAt(hours[0], hours[1], minute()))
    }
}

/** Never send titles, source names, paths or private content to System UI. */
internal class DownloadNotifications(
    private val context: Context,
    private val workerRunning: () -> Boolean = { true },
) {
    companion object {
        private const val CHANNEL_ID = "nextreader_downloads"
        private const val ID = 4102
        private const val LIBRARY_ID = 4103
    }

    private val manager = NotificationManagerCompat.from(context)
    // This instance belongs to one worker. A suppressed progress post never
    // replaces the previous completion, so cleanup must leave that alert alone.
    private var progressVisible = false

    fun allowed(): Boolean = runCatching {
        manager.areNotificationsEnabled() && (Build.VERSION.SDK_INT < Build.VERSION_CODES.O ||
            manager.getNotificationChannel(CHANNEL_ID)?.importance != NotificationManager.IMPORTANCE_NONE)
    }.getOrDefault(false)

    fun clear() {
        runCatching {
            manager.cancel(ID)
            progressVisible = false
        }
    }

    fun clearProgress() {
        if (progressVisible) clear()
    }

    private fun ongoing() = context.getSystemService(NotificationManager::class.java)
        ?.activeNotifications?.firstOrNull {
            it.id == ID && it.tag == null && (it.notification.flags and Notification.FLAG_ONGOING_EVENT) != 0
        }?.notification

    // A previous process may have died before its worker's finally block.
    // Keep a genuine completion alert until the user dismisses it.
    fun clearInterrupted() {
        runCatching { if (ongoing() != null) clear() }
    }

    private fun pauseIntent(run: Long) = Intent(context, DownloadPauseReceiver::class.java)
        .setAction("${context.packageName}.downloads.pause.$run").putExtra("run", run)

    fun hasPause(run: Long): Boolean {
        // Never create a replacement token while authenticating a cold tap.
        val pause = PendingIntent.getBroadcast(
            context, ID, pauseIntent(run), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_NO_CREATE,
        ) ?: return false
        return ongoing()?.actions?.any { it.actionIntent == pause } == true
    }

    // The Rust profile owns the policy. Android supplies only the local clock.
    // Recheck just before posting, including after building the channel.
    private val window = NotificationWindow(NativeDownloads::alertRevision) {
        NativeDownloads.quietHours(context.filesDir.absolutePath)
    }

    private fun minute(): Int {
        val local = Calendar.getInstance()
        return local.get(Calendar.HOUR_OF_DAY) * 60 + local.get(Calendar.MINUTE)
    }

    private fun canPost(fresh: Boolean = false): Boolean = allowed() && runCatching {
        NativeDownloads.available && window.allows(fresh, ::minute)
    }.getOrDefault(false)

    // The run owner checks this on both sides of notify(). Reuse the fresh
    // window, without opening the profile again or stopping the actual work.
    private val running = {
        workerRunning() && runCatching { window.stillAllowed(::minute) }.getOrDefault(false)
    }

    fun clearLibrary() {
        runCatching { manager.cancel(LIBRARY_ID) }
    }

    fun library(channel: String, done: String, run: Long) {
        if (canPost()) runCatching {
            show(LIBRARY_ID, notification(channel).setContentTitle(done).setAutoCancel(true), run)
        }
    }

    fun progress(policy: DownloadPolicy, run: Long) {
        if (!policy.progress || !canPost()) {
            clearProgress()
            return
        }
        if (progressVisible) return
        val pause = PendingIntent.getBroadcast(
            context, ID,
            // Extras are ignored when Android matches a PendingIntent.
            pauseIntent(run).putExtra("epoch", policy.epoch),
            PendingIntent.FLAG_IMMUTABLE,
        )
        progressVisible = show(
            ID,
            notification(policy.labels.channel)
                .setContentTitle(policy.labels.running)
                .setProgress(0, 0, true)
                .setOngoing(true)
                // Allow the two-minute native slice and its cleanup to finish.
                .setTimeoutAfter(180_000L)
                .addAction(R.drawable.nextreader, policy.labels.pause, pause),
            run,
        )
    }

    fun complete(policy: DownloadPolicy, run: Long) {
        if (policy.complete && canPost()) {
            val posted = runCatching {
                show(ID, notification(policy.labels.channel).setContentTitle(policy.labels.done)
                    .setAutoCancel(true), run)
            }.getOrDefault(false)
            if (posted) {
                progressVisible = false
                return
            }
        }
        clearProgress()
    }

    @SuppressLint("MissingPermission")
    private fun show(id: Int, builder: NotificationCompat.Builder, run: Long): Boolean {
        val notice = builder.build()
        // Channel creation and building can race with a permission or policy change.
        if (!canPost(fresh = true)) return false
        val post = { manager.notify(id, notice) }
        // A stop or privacy transition can arrive during notification IPC,
        // before the worker releases its slot. Retract only that worker's alert.
        return if (id == LIBRARY_ID) {
            LibrarySchedule.active.postNotification(run, post, ::clearLibrary, running)
        } else {
            DownloadSchedule.active.postNotification(run, post, ::clear, running)
        }
    }

    private fun notification(channel: String): NotificationCompat.Builder {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.createNotificationChannel(
                NotificationChannel(CHANNEL_ID, channel, NotificationManager.IMPORTANCE_LOW),
            )
        }
        val open = PendingIntent.getActivity(
            context, ID, Intent(context, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        return NotificationCompat.Builder(context, CHANNEL_ID)
            .setSmallIcon(R.drawable.nextreader)
            .setContentIntent(open)
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .setOnlyAlertOnce(true)
    }

    fun openOsSettings(): Boolean = runCatching {
        val intent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
            }
        } else {
            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", context.packageName, null))
        }
        context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        true
    }.getOrDefault(false)
}

/** Only the live run or its exact surviving notification may pause the queue. */
class DownloadPauseReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val run = intent.getLongExtra("run", 0)
        val epoch = intent.getLongExtra("epoch", 0)
        val live = DownloadSchedule.active.requestPause(run)
        if (live) {
            NativeDownloads.interrupt(run)
        } else if (epoch <= 0L || !DownloadSchedule.active.reserveInterruptedPause(run)) {
            return
        }
        val pending = goAsync()
        DownloadSchedule.commands.execute {
            try {
                runCatching {
                    DownloadSchedule.pause(context.applicationContext, run, if (live) null else epoch)
                }
            } finally {
                DownloadSchedule.active.finishPause(run)
                pending.finish()
            }
        }
    }
}
