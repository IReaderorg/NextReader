package dev.omnira.app.storage

import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import dev.omnira.app.MainActivity
import dev.omnira.app.R

internal object OperationNotificationSpec {
    const val COMMAND = "dev.omnira.app.operation.CONTROL"
    const val WORKER_COMMAND = "dev.omnira.app.operation.WORKER"
    const val SCHEME = "omnira-operation"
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

    data class Tap(val id: String, val token: String, val command: String)

    fun receiver(id: String): String = when (id) {
        "background_backup", "background_library" -> WORKER_COMMAND
        else -> COMMAND
    }

    // A paused periodic worker has no other Resume control. Swiping it away
    // ends this occurrence only, using the same phase-bound button.
    fun cancelOnDismiss(id: String, status: String, command: String): Boolean =
        status == "paused" && command == "cancel" && receiver(id) == WORKER_COMMAND

    fun tap(intent: Intent): Tap? {
        val data = intent.data ?: return null
        if (data.scheme != SCHEME || data.fragment != null) return null
        return tap(
            intent.action, data.schemeSpecificPart, intent.getStringExtra("id"),
            intent.getStringExtra("controlId"), intent.getStringExtra("action"),
        )
    }

    // Immutable notification identity is split across the receiver, URI and
    // extras. The current job still checks its own token and allowed phase.
    fun tap(action: String?, target: String?, id: String?, token: String?, command: String?): Tap? {
        if (id == null || id != sanitizeText(id, 64) || receiver(id) != action ||
            token.isNullOrBlank() || token.length > 64 ||
            command == null || (command != "pause" && command != "resume" && command != "cancel") ||
            target != "$token-$command"
        ) return null
        return Tap(id, token, command)
    }

    fun buttons(status: String, token: String?, labels: Map<*, *>?): Map<String, String> {
        if (token.isNullOrBlank() || token.length > 64 || labels == null) return emptyMap()
        val toggle = when (status) {
            "running" -> "pause"
            "paused" -> "resume"
            else -> return emptyMap()
        }
        return buildMap {
            for (key in listOf(toggle, "cancel")) {
                sanitizeText(labels[key] as? String, 80)?.let { put(key, it) }
            }
        }
    }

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

// A denied or failed replacement must retire the old controls, while a prior
// completion still belongs to the user until a new post actually succeeds.
internal class OperationPosts(
    private val allowed: () -> Boolean,
    private val slots: MutableMap<Int, Any> = mutableMapOf(),
    private val cancel: (Int) -> Unit,
) {
    private val owner = Any()
    private val active = mutableSetOf<Int>()

    fun replace(id: Int, ongoing: Boolean, deliver: () -> Boolean): Boolean = synchronized(slots) {
        // A replacement may claim the same Android ID while its predecessor
        // is still shutting down. Only its first successful post takes it.
        if (id in active && slots[id] !== owner) return@synchronized false
        val posted = runCatching { allowed() && deliver() }.getOrDefault(false)
        if (posted) {
            slots[id] = owner
            active.add(id)
        }
        if (!posted || !allowed()) {
            if (id in active) clear(id)
            return@synchronized false
        }
        if (!ongoing) {
            active.remove(id)
            slots.remove(id)
        }
        true
    }

    fun clear(id: Int) {
        synchronized(slots) {
            val holder = slots[id]
            if (holder !== owner && (holder != null || id in active)) return
            runCatching { cancel(id) }.onSuccess {
                active.remove(id)
                slots.remove(id)
            }
        }
    }

    fun clearOngoing() = synchronized(slots) { active.toList().forEach(::clear) }
}

/**
 * Privacy-safe OS notifications for foreground and background long operations.
 * Callers supply only localized generic labels and numeric counts — never book
 * titles, source names, paths, or private content.
 */
internal class OperationNotifications(
    private val context: Context,
    slots: MutableMap<Int, Any> = mutableMapOf(),
) {
    private val manager = NotificationManagerCompat.from(context)
    private val posts = OperationPosts(::allowed, slots) { manager.cancel(it) }

    fun allowed(): Boolean = runCatching {
        manager.areNotificationsEnabled() && (Build.VERSION.SDK_INT < Build.VERSION_CODES.O ||
            manager.getNotificationChannel(OperationNotificationSpec.CHANNEL_ID)?.importance !=
                NotificationManager.IMPORTANCE_NONE)
    }.getOrDefault(false)

    internal fun buildNotification(
        id: String,
        status: String,
        channelName: String,
        title: String,
        detail: String?,
        completed: Int,
        total: Int,
        indeterminate: Boolean,
        controlId: String? = null,
        actions: Map<*, *>? = null,
        forForegroundService: Boolean = false,
    ): Notification? {
        val safeId = OperationNotificationSpec.sanitizeText(id, 64) ?: return null
        val safeTitle = OperationNotificationSpec.sanitizeText(title) ?: return null
        val notifId = OperationNotificationSpec.notificationId(safeId)
        val safeDetail = OperationNotificationSpec.sanitizeText(detail)
        val safeChannel = OperationNotificationSpec.sanitizeText(channelName, 64) ?: "Operations"
        val buttons = OperationNotificationSpec.buttons(status, controlId, actions)
        val ongoing = status == "running" || (status == "paused" && buttons.isNotEmpty())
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
        for ((command, label) in buttons) {
            // Android ignores extras when it compares PendingIntents. The
            // data URI is opaque and changes with each task and phase.
            val action = Intent(OperationNotificationSpec.receiver(safeId))
                .setPackage(context.packageName)
                .setData(Uri.fromParts(OperationNotificationSpec.SCHEME, "$controlId-$command", null))
                .putExtra("id", safeId)
                .putExtra("controlId", controlId)
                .putExtra("action", command)
            val tap = PendingIntent.getBroadcast(context, notifId, action, PendingIntent.FLAG_IMMUTABLE)
            builder.addAction(R.drawable.omnira, label, tap)
            if (OperationNotificationSpec.cancelOnDismiss(safeId, status, command)) {
                builder.setDeleteIntent(tap)
            }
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
                if (forForegroundService) {
                    builder.setForegroundServiceBehavior(
                        NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE,
                    )
                } else {
                    builder.setTimeoutAfter(300_000L)
                }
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
                // This paused action has no owner once its Flutter engine
                // detaches. Dismiss stale controls with running alerts.
                if (ongoing) builder.setTimeoutAfter(300_000L)
            }
            else -> {
                builder
                    .setCategory(NotificationCompat.CATEGORY_STATUS)
                    .setOngoing(false)
                    .setAutoCancel(true)
                    .setProgress(0, 0, false)
            }
        }
        return builder.build()
    }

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
        controlId: String? = null,
        actions: Map<*, *>? = null,
    ): Boolean {
        val safeId = OperationNotificationSpec.sanitizeText(id, 64) ?: return false
        val notifId = OperationNotificationSpec.notificationId(safeId)
        if (status == "cancelled" || (!notifyOnFinish && (status == "completed" || status == "failed"))) {
            posts.clear(notifId)
            return true
        }
        val buttons = OperationNotificationSpec.buttons(status, controlId, actions)
        val ongoing = status == "running" || (status == "paused" && buttons.isNotEmpty())
        return posts.replace(notifId, ongoing) {
            val notification = buildNotification(
                id = safeId,
                status = status,
                channelName = channelName,
                title = title,
                detail = detail,
                completed = completed,
                total = total,
                indeterminate = indeterminate,
                controlId = controlId,
                actions = actions,
                forForegroundService = false,
            ) ?: return@replace false
            if (!allowed()) return@replace false
            manager.notify(notifId, notification)
            true
        }
    }

    fun clear(id: String) {
        val safeId = OperationNotificationSpec.sanitizeText(id, 64) ?: return
        posts.clear(OperationNotificationSpec.notificationId(safeId))
    }

    fun clearOngoing() = posts.clearOngoing()

    fun clearAll() {
        for (offset in 0 until OperationNotificationSpec.SLOT_COUNT) {
            posts.clear(OperationNotificationSpec.BASE_ID + offset)
        }
    }
}
