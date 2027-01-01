package dev.omnira.app.translation

import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import dev.omnira.app.R
import dev.omnira.app.storage.OperationNotificationSpec
import dev.omnira.app.storage.OperationNotifications

internal data class TranslationForegroundPayload(
    val channelName: String,
    val title: String,
    val detail: String?,
    val completed: Int,
    val total: Int,
    val indeterminate: Boolean,
    val controlId: String?,
    val actions: Map<*, *>?,
)

/**
 * Pure-Kotlin lifecycle coordinator for [TranslationForegroundService].
 * Handles the Android 8+ 5-second startForeground contract even if stop()
 * arrives before onStartCommand(), prevents duplicate startForegroundService
 * IPCs while already running, and ensures settled notifications (paused,
 * completed, failed) are never overwritten by a late service startup.
 */
internal class TranslationForegroundCoordinator {
    private var desired: TranslationForegroundPayload? = null
    private var lastNonNull: TranslationForegroundPayload? = null
    private var running = false
    private var startPending = false
    private var removeOnStop = true
    private var repostAfterPendingStop: (() -> Unit)? = null

    val isActive: Boolean
        @Synchronized get() = running || startPending

    @Synchronized
    fun startOrUpdate(
        payload: TranslationForegroundPayload,
        startService: () -> Boolean,
        updateRunning: (TranslationForegroundPayload) -> Unit,
    ): Boolean {
        desired = payload
        lastNonNull = payload
        repostAfterPendingStop = null
        if (running) {
            updateRunning(payload)
            return true
        }
        if (startPending) {
            return true
        }
        startPending = true
        val started = runCatching { startService() }.getOrDefault(false)
        if (!started) {
            startPending = false
            desired = null
        }
        return started
    }

    @Synchronized
    fun stop(
        removeNotification: Boolean,
        demoteRunning: (Boolean) -> Unit,
        repostAfterStop: (() -> Unit)? = null,
    ) {
        desired = null
        removeOnStop = removeNotification
        if (running) {
            running = false
            startPending = false
            repostAfterPendingStop = null
            demoteRunning(removeNotification)
            return
        }
        if (startPending) {
            repostAfterPendingStop = if (removeNotification) null else repostAfterStop
        }
    }

    /**
     * Returns true when the service should stay running in the foreground, or
     * false when it has already been stopped before startup completed.
     */
    @Synchronized
    fun onServiceStartCommand(
        promote: (TranslationForegroundPayload?) -> Unit,
        demoteAndStop: (Boolean) -> Unit,
    ): Boolean {
        startPending = false
        val active = desired
        if (active == null) {
            // Android requires startForeground() after startForegroundService()
            // even if stop() arrived first. Promote briefly, remove the
            // transient foreground slot, then replay any settled notification.
            promote(lastNonNull)
            val replay = repostAfterPendingStop
            repostAfterPendingStop = null
            demoteAndStop(true)
            replay?.invoke()
            return false
        }
        running = true
        promote(active)
        return true
    }

    @Synchronized
    fun onServiceTimeout(demoteAndStop: (Boolean) -> Unit) {
        desired = null
        running = false
        startPending = false
        repostAfterPendingStop = null
        demoteAndStop(false)
    }

    @Synchronized
    fun onServiceDestroyed() {
        running = false
        startPending = false
        desired = null
        repostAfterPendingStop = null
    }
}

/**
 * Data-sync foreground service that keeps long-running chapter translations
 * alive when the screen turns off or Android Doze restricts background work.
 * Shares slot [OperationNotificationSpec.notificationId] ("translation") so
 * only one notification with Pause / Resume / Cancel controls is ever shown.
 */
class TranslationForegroundService : Service() {
    private var wakeLock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        instance = this
        val keepRunning = coordinator.onServiceStartCommand(
            promote = { payload ->
                val notification = buildForegroundNotification(payload)
                val serviceType = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
                } else {
                    0
                }
                ServiceCompat.startForeground(this, NOTIF_ID, notification, serviceType)
            },
            demoteAndStop = { removeNotification ->
                demoteAndStopSelf(removeNotification)
            },
        )
        if (keepRunning) {
            refreshWakeLock()
        }
        return START_NOT_STICKY
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        coordinator.onServiceTimeout { removeNotification ->
            demoteAndStopSelf(removeNotification)
        }
    }

    override fun onDestroy() {
        releaseWakeLock()
        if (instance === this) {
            instance = null
        }
        coordinator.onServiceDestroyed()
        super.onDestroy()
    }

    @SuppressLint("MissingPermission")
    private fun updateInPlace(payload: TranslationForegroundPayload) {
        val notification = buildForegroundNotification(payload)
        runCatching { NotificationManagerCompat.from(this).notify(NOTIF_ID, notification) }
        refreshWakeLock()
    }

    private fun demoteAndStopSelf(removeNotification: Boolean) {
        releaseWakeLock()
        val mode = if (removeNotification) {
            ServiceCompat.STOP_FOREGROUND_REMOVE
        } else {
            ServiceCompat.STOP_FOREGROUND_DETACH
        }
        runCatching { ServiceCompat.stopForeground(this, mode) }
        stopSelf()
    }

    private fun buildForegroundNotification(payload: TranslationForegroundPayload?): Notification {
        if (payload != null) {
            OperationNotifications(applicationContext).buildNotification(
                id = SLOT_ID,
                status = "running",
                channelName = payload.channelName,
                title = payload.title,
                detail = payload.detail,
                completed = payload.completed,
                total = payload.total,
                indeterminate = payload.indeterminate,
                controlId = payload.controlId,
                actions = payload.actions,
                forForegroundService = true,
            )?.let { return it }
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            NotificationManagerCompat.from(this).createNotificationChannel(
                NotificationChannel(
                    OperationNotificationSpec.CHANNEL_ID,
                    "Operations",
                    NotificationManager.IMPORTANCE_LOW,
                ),
            )
        }
        return NotificationCompat.Builder(this, OperationNotificationSpec.CHANNEL_ID)
            .setSmallIcon(R.drawable.omnira)
            .setCategory(NotificationCompat.CATEGORY_PROGRESS)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
            .build()
    }

    private fun refreshWakeLock() {
        runCatching {
            val power = getSystemService(PowerManager::class.java) ?: return
            val lock = wakeLock ?: power.newWakeLock(
                PowerManager.PARTIAL_WAKE_LOCK,
                WAKE_LOCK_TAG,
            ).apply {
                setReferenceCounted(false)
                wakeLock = this
            }
            // Bounded timeout refreshed on each progress update so a stalled or
            // killed process can never leak a permanent wake lock.
            lock.acquire(WAKE_LOCK_TIMEOUT_MS)
        }
    }

    private fun releaseWakeLock() {
        val lock = wakeLock ?: return
        wakeLock = null
        runCatching {
            if (lock.isHeld) lock.release()
        }
    }

    companion object {
        internal const val SLOT_ID = "translation"
        private val NOTIF_ID = OperationNotificationSpec.notificationId(SLOT_ID)
        private const val WAKE_LOCK_TAG = "omnira:translation"
        private const val WAKE_LOCK_TIMEOUT_MS = 20L * 60L * 1000L

        private val coordinator = TranslationForegroundCoordinator()
        @Volatile
        private var instance: TranslationForegroundService? = null

        internal fun startOrUpdate(
            context: Context,
            payload: TranslationForegroundPayload,
        ): Boolean {
            return coordinator.startOrUpdate(
                payload = payload,
                startService = {
                    ContextCompat.startForegroundService(
                        context.applicationContext,
                        Intent(context.applicationContext, TranslationForegroundService::class.java),
                    )
                    true
                },
                updateRunning = { updated ->
                    instance?.updateInPlace(updated)
                },
            )
        }

        internal fun stop(
            removeNotification: Boolean,
            repostAfterStop: (() -> Unit)? = null,
        ) {
            coordinator.stop(
                removeNotification = removeNotification,
                demoteRunning = { remove ->
                    instance?.demoteAndStopSelf(remove)
                },
                repostAfterStop = repostAfterStop,
            )
        }
    }
}
