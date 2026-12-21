package dev.nextreader.app.storage

import android.annotation.SuppressLint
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
import org.json.JSONObject

/** Never send titles, source names, paths or private content to System UI. */
internal class DownloadNotifications(private val context: Context) {
    companion object {
        private const val CHANNEL_ID = "nextreader_downloads"
        private const val ID = 4102
        private const val LIBRARY_ID = 4103
    }

    private val manager = NotificationManagerCompat.from(context)

    fun allowed(): Boolean {
        if (!manager.areNotificationsEnabled()) return false
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return true
        return manager.getNotificationChannel(CHANNEL_ID)?.importance != NotificationManager.IMPORTANCE_NONE
    }

    fun clear() = manager.cancel(ID)

    // Same persisted editor record read by SharedPreferencesPlatformSettingsStore.
    // No scheduler grant is required to suppress optional alerts. Read at post
    // time so a time-zone change or a running transfer cannot reuse stale hours.
    private fun canPost(): Boolean = allowed() && runCatching {
        val raw = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            .getString("flutter.platform.automation.v1", null) ?: return@runCatching true
        if (raw.length > 16_384) return@runCatching false
        val policy = JSONObject(raw)
        if (!policy.optBoolean("quietHoursEnabled", false)) return@runCatching true
        fun minute(prefix: String, fallback: Int) =
            policy.optInt(prefix + "Hour", fallback).coerceIn(0, 23) * 60 +
                policy.optInt(prefix + "Minute", 0).coerceIn(0, 59)
        val local = Calendar.getInstance()
        !quietAt(
            minute("quietStart", 22), minute("quietEnd", 8),
            local.get(Calendar.HOUR_OF_DAY) * 60 + local.get(Calendar.MINUTE),
        )
    }.getOrDefault(false)

    fun clearLibrary() = manager.cancel(LIBRARY_ID)

    @SuppressLint("MissingPermission")
    fun library(channel: String, done: String) {
        if (canPost()) runCatching {
            manager.notify(LIBRARY_ID, notification(channel).setContentTitle(done).setAutoCancel(true).build())
        }
    }

    fun progress(policy: DownloadPolicy, run: Long) {
        if (!policy.progress || !canPost()) return
        val pause = PendingIntent.getBroadcast(
            context, run.toInt(),
            Intent(context, DownloadPauseReceiver::class.java).putExtra("run", run),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        show(
            notification(policy.labels.channel)
                .setContentTitle(policy.labels.running)
                .setProgress(0, 0, true)
                .setOngoing(true)
                .addAction(R.drawable.nextreader, policy.labels.pause, pause),
        )
    }

    fun complete(policy: DownloadPolicy) {
        if (policy.complete && canPost()) {
            show(notification(policy.labels.channel).setContentTitle(policy.labels.done).setAutoCancel(true))
        } else clear()
    }

    @SuppressLint("MissingPermission")
    private fun show(builder: NotificationCompat.Builder) {
        // Permission and channel state can change after the initial check.
        if (canPost()) runCatching { manager.notify(ID, builder.build()) } else clear()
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

/** The immutable action only pauses the still-active run. No exported controls. */
class DownloadPauseReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val run = intent.getLongExtra("run", 0)
        if (!DownloadSchedule.active.accepts(run)) return
        val pending = goAsync()
        DownloadSchedule.commands.execute {
            try {
                runCatching { DownloadSchedule.pause(context.applicationContext, run) }
            } finally {
                pending.finish()
            }
        }
    }
}
