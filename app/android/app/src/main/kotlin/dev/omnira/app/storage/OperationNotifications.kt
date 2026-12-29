package dev.omnira.app.storage

import android.annotation.SuppressLint
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import dev.omnira.app.MainActivity
import dev.omnira.app.R
import java.util.Collections

internal object OperationNotificationSpec {
    const val CHANNEL_ID = "omnira_operations"
    const val BASE_ID = 4200
    const val SLOT_COUNT = 16
    private const val MAX_PROGRESS = 10_000

    private val KNOWN_SLOTS = mapOf(
        "downloads" to 0,
        "media_downloads" to 1,
        "library_update" to 2,
        "backup" to 3,
        "restore" to 4,
        "import" to 5,
        "export" to 6,
        "translation" to 7,
        "audio_cache" to 8,
        "background_backup" to 9,
        "background_library" to 10,
    )

    data class ProgressRange(val max: Int, val current: Int, val indeterminate: Boolean)

    fun notificationId(id: String): Int {
        KNOWN_SLOTS[id]?.let { return BASE_ID + it }
        val fallbackSlots = SLOT_COUNT - KNOWN_SLOTS.size
        val bucket = (id.hashCode() and 0x7fffffff) % fallbackSlots
        return BASE_ID + KNOWN_SLOTS.size + bucket
    }

    fun normalizeProgress(completed: Int, total: Int, indeterminate: Boolean): ProgressRange {
        if (indeterminate || total <= 0) return ProgressRange(0, 0, true)
        val clamped = completed.coerceIn(0, total)
        if (total <= MAX_PROGRESS) return ProgressRange(total, clamped, false)
        val scaled = ((clamped.toLong() * MAX_PROGRESS) / total.toLong()).toInt()
            .coerceIn(0, MAX_PROGRESS)
        return ProgressRange(MAX_PROGRESS, scaled, false)
    }

    fun sanitizeText(raw: String?, maxLength: Int = 140): String? {
        if (raw == null) return null
        val cleaned = buildString(raw.length.coerceAtMost(maxLength)) {
            for (ch in raw) {
                if (ch.code >= 0x20 && ch.code != 0x7f) {
                    append(ch)
                    if (length >= maxLength) break
                } else if (ch == '\n' || ch == '\t') {
                    append(' ')
                    if (length >= maxLength) break
                }
            }
        }.trim()
        return cleaned.ifEmpty { null }
    }
}

/**
 * Privacy-safe OS notifications for foreground and background long operations.
 * Callers supply only localized generic labels and numeric counts — never book
 * titles, source names, paths, or private content.
 */
internal class OperationNotifications(private val context: Context) {
    private val manager = NotificationManagerCompat.from(context)
    private val ongoingIds = Collections.synchronizedSet(mutableSetOf<Int>())

    fun allowed(): Boolean = runCatching {
        manager.areNotificationsEnabled() && (Build.VERSION.SDK_INT < Build.VERSION_CODES.O ||
            manager.getNotificationChannel(OperationNotificationSpec.CHANNEL_ID)?.importance !=
                NotificationManager.IMPORTANCE_NONE)
    }.getOrDefault(false)

    @SuppressLint("MissingPermission")
    fun show(
        id: String,
        status: String,
        channelName: String,
        title: String,
        detail: String?,
        completed: Int,
        total: Int,
        indeterminate: Boolean,
        notifyOnFinish: Boolean,
    ): Boolean {
        val safeId = OperationNotificationSpec.sanitizeText(id, 64) ?: return false
        val notifId = OperationNotificationSpec.notificationId(safeId)
        if (status == "cancelled") {
            clearById(notifId)
            return true
        }
        val safeTitle = OperationNotificationSpec.sanitizeText(title) ?: return false
        val safeDetail = OperationNotificationSpec.sanitizeText(detail)
        val safeChannel = OperationNotificationSpec.sanitizeText(channelName, 64) ?: "Operations"

        if (status == "completed" || status == "failed") {
            ongoingIds.remove(notifId)
            if (!notifyOnFinish) {
                clearById(notifId)
                return true
            }
        }
        if (!allowed()) {
            if (status == "running" || status == "paused") clearById(notifId)
            return false
        }

        return runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                manager.createNotificationChannel(
                    NotificationChannel(
                        OperationNotificationSpec.CHANNEL_ID,
                        safeChannel,
                        NotificationManager.IMPORTANCE_LOW,
                    ),
                )
            }
            val open = PendingIntent.getActivity(
                context,
                notifId,
                Intent(context, MainActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            val builder = NotificationCompat.Builder(context, OperationNotificationSpec.CHANNEL_ID)
                .setSmallIcon(R.drawable.omnira)
                .setContentTitle(safeTitle)
                .setContentIntent(open)
                .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
                .setOnlyAlertOnce(true)
            if (safeDetail != null) {
                builder.setContentText(safeDetail)
            }
            when (status) {
                "running" -> {
                    val range = OperationNotificationSpec.normalizeProgress(
                        completed,
                        total,
                        indeterminate,
                    )
                    builder
                        .setCategory(NotificationCompat.CATEGORY_PROGRESS)
                        .setOngoing(true)
                        .setAutoCancel(false)
                        .setProgress(range.max, range.current, range.indeterminate)
                        .setTimeoutAfter(300_000L)
                    ongoingIds.add(notifId)
                }
                "paused" -> {
                    val range = OperationNotificationSpec.normalizeProgress(
                        completed,
                        total,
                        indeterminate,
                    )
                    builder
                        .setCategory(NotificationCompat.CATEGORY_PROGRESS)
                        .setOngoing(false)
                        .setAutoCancel(false)
                        .setProgress(range.max, range.current, range.indeterminate)
                    ongoingIds.remove(notifId)
                }
                else -> {
                    builder
                        .setCategory(NotificationCompat.CATEGORY_STATUS)
                        .setOngoing(false)
                        .setAutoCancel(true)
                        .setProgress(0, 0, false)
                    ongoingIds.remove(notifId)
                }
            }
            if (!allowed()) return@runCatching false
            manager.notify(notifId, builder.build())
            true
        }.getOrDefault(false)
    }

    fun clear(id: String) {
        val safeId = OperationNotificationSpec.sanitizeText(id, 64) ?: return
        clearById(OperationNotificationSpec.notificationId(safeId))
    }

    fun clearOngoing() {
        val ids = synchronized(ongoingIds) { ongoingIds.toList() }
        for (notifId in ids) clearById(notifId)
    }

    fun clearAll() {
        for (offset in 0 until OperationNotificationSpec.SLOT_COUNT) {
            clearById(OperationNotificationSpec.BASE_ID + offset)
        }
    }

    private fun clearById(notifId: Int) {
        ongoingIds.remove(notifId)
        runCatching { manager.cancel(notifId) }
    }
}
