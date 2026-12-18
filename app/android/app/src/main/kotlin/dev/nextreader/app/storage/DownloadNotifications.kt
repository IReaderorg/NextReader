package dev.nextreader.app.storage

import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.os.Build
import android.provider.Settings
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import dev.nextreader.app.R

/** Manages Android OS download progress notifications and notification channel settings. */
internal class DownloadNotifications(private val context: Context) {
    companion object {
        private const val CHANNEL_ID = "nextreader_downloads"
        private const val NOTIFICATION_ID = 4102
    }

    private var progressEnabled: Boolean = true
    private var completeEnabled: Boolean = true

    fun configure(progress: Boolean, complete: Boolean) {
        progressEnabled = progress
        completeEnabled = complete
        ensureChannel()
    }

    fun showProgress(title: String, completed: Int, total: Int) {
        if (total <= 0) {
            NotificationManagerCompat.from(context).cancel(NOTIFICATION_ID)
            return
        }
        val done = completed >= total
        if (done && !completeEnabled) {
            NotificationManagerCompat.from(context).cancel(NOTIFICATION_ID)
            return
        }
        if (!done && !progressEnabled) return

        ensureChannel()
        val builder = NotificationCompat.Builder(context, CHANNEL_ID)
            .setSmallIcon(R.drawable.nextreader)
            .setContentTitle(if (done) "Download complete" else "Downloading chapters")
            .setContentText("$title ($completed / $total)")
            .setOngoing(!done)
            .setOnlyAlertOnce(true)
            .setAutoCancel(done)
        if (!done) {
            builder.setProgress(total, completed.coerceIn(0, total), false)
        }
        runCatching {
            NotificationManagerCompat.from(context).notify(NOTIFICATION_ID, builder.build())
        }
    }

    fun openOsSettings(): Boolean {
        return runCatching {
            val intent = Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            context.startActivity(intent)
            true
        }.getOrDefault(false)
    }

    private fun ensureChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            ?: return
        if (manager.getNotificationChannel(CHANNEL_ID) != null) return
        val channel = NotificationChannel(
            CHANNEL_ID,
            "Chapter Downloads",
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = "Progress and completion alerts for offline chapter downloads"
        }
        manager.createNotificationChannel(channel)
    }
}
