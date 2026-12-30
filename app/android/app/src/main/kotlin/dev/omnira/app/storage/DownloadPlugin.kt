package dev.omnira.app.storage

import android.Manifest
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.core.content.ContextCompat
import dev.omnira.app.unregisterActivityResult
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

// Main thread only. Reserve the reply before queuing the scheduling command,
// so stopping or disabling can also retire a prompt that has not launched yet.
internal class NotificationPrompts(
    private val launch: ((Boolean) -> Unit) -> (() -> Unit),
    private val allowed: () -> Boolean,
) {
    private var pending: Request? = null

    fun begin(library: Boolean, reply: (Boolean, String?) -> Unit): Request? {
        if (pending != null) return null
        return Request(library, reply).also { pending = it }
    }

    fun cancel(library: Boolean? = null) {
        val request = pending ?: return
        if (library == null || library == request.library) request.finish(false)
    }

    fun stop() {
        pending?.stop()
    }

    inner class Request(val library: Boolean, private var reply: ((Boolean, String?) -> Unit)?) {
        private var unregister: (() -> Unit)? = null
        private var stopped = false

        fun stop() {
            stopped = true
            // Retire a permission request, but don't roll back a saved download
            // policy. If its command is still queued, wait for the real result.
            if (library || unregister != null) finish(!library)
        }

        fun finish(value: Boolean, error: String? = null) {
            if (pending !== this) return
            pending = null
            val complete = reply
            reply = null
            val release = unregister
            unregister = null
            // Retire the reply before either platform call can fail or reenter.
            // A successful policy save says nothing about OS authorization.
            val released = release == null || unregisterActivityResult(release)
            val accepted = if (library && value && release != null) {
                try {
                    released && allowed()
                } catch (_: Exception) {
                    false
                }
            } else value
            complete?.invoke(accepted, error)
        }

        fun prompt() {
            if (pending !== this) return
            // The download policy was already saved. Only a library permission
            // request needs an affirmative OS result and an enabled channel.
            if (stopped) return finish(!library)
            var immediate: Boolean? = null
            val release = try {
                launch { granted ->
                    if (pending === this) {
                        if (unregister == null) immediate = immediate ?: granted
                        else finish(!library || granted)
                    }
                }
            } catch (_: Exception) {
                finish(!library)
                return
            }
            if (pending !== this) {
                unregisterActivityResult(release)
                return
            }
            unregister = release
            if (stopped) finish(!library) else immediate?.let { finish(!library || it) }
        }
    }
}

/** UI calls reach the existing notification channel. No database or scheduler
 * access runs on the activity thread. Missing authorization is never a grant. */
internal class DownloadPlugin(
    private val context: Context,
    messenger: BinaryMessenger,
    requestPermission: ((Boolean) -> Unit) -> (() -> Unit),
) {
    private val channel = MethodChannel(messenger, "dev.omnira.app/notifications")
    private val main = Handler(Looper.getMainLooper())
    private val operations = OperationNotifications(context)
    private val prompts = NotificationPrompts(requestPermission) { DownloadNotifications(context).allowed() }
    private var closed = false
    private var activitySession = 0L
    private val operationReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (closed || intent.action != OperationNotificationSpec.COMMAND) return
            if (intent.data?.schemeSpecificPart == "queueChanged") {
                channel.invokeMethod("onDownloadQueueChanged", null)
                return
            }
            val tap = OperationNotificationSpec.tap(intent) ?: return
            channel.invokeMethod(
                "onOperationAction",
                mapOf("id" to tap.id, "controlId" to tap.token, "action" to tap.command),
            )
        }
    }

    init {
        // Only this live Flutter engine can own these transient controls.
        // Restartable scheduled jobs have a separate, durable receiver.
        ContextCompat.registerReceiver(
            context, operationReceiver,
            IntentFilter(OperationNotificationSpec.COMMAND).apply {
                addDataScheme(OperationNotificationSpec.SCHEME)
            },
            ContextCompat.RECEIVER_NOT_EXPORTED,
        )
        channel.setMethodCallHandler { call, result ->
            val session = activitySession
            val editor = call.arguments as? Map<*, *>
            when (call.method) {
                "showOperationNotification" -> {
                    val payload = editor
                    if (payload == null) {
                        result.success(false)
                    } else {
                        val shown = operations.show(
                            id = payload["id"] as? String ?: "",
                            status = payload["status"] as? String ?: "running",
                            channelName = payload["channel"] as? String ?: "",
                            title = payload["title"] as? String ?: "",
                            detail = payload["detail"] as? String,
                            completed = (payload["completed"] as? Number)?.toInt() ?: 0,
                            total = (payload["total"] as? Number)?.toInt() ?: 0,
                            indeterminate = payload["indeterminate"] as? Boolean ?: true,
                            notifyOnFinish = payload["notifyOnFinish"] as? Boolean ?: true,
                            controlId = payload["controlId"] as? String,
                            actions = payload["actions"] as? Map<*, *>,
                        )
                        result.success(shown)
                    }
                    return@setMethodCallHandler
                }
                "clearOperationNotification" -> {
                    (editor?.get("id") as? String)?.let { operations.clear(it) }
                    result.success(true)
                    return@setMethodCallHandler
                }
                "clearAllOperationNotifications" -> {
                    operations.clearAll()
                    result.success(true)
                    return@setMethodCallHandler
                }
                "requestOperationNotificationPermission" -> {
                    if (!canRequestNotifications()) {
                        result.success(operations.allowed())
                        return@setMethodCallHandler
                    }
                    val permissionRequest = prompts.begin(library = true) { value, error ->
                        if (error == null) result.success(value) else result.success(false)
                    }
                    if (permissionRequest == null) {
                        result.success(operations.allowed())
                    } else {
                        permissionRequest.prompt()
                    }
                    return@setMethodCallHandler
                }
            }
            val ask = call.method == "configureBackgroundPolicy" && editor?.get("requestPermission") == true
            val library = call.method == "requestLibraryNotifications"
            when (call.method) {
                "configureBackgroundPolicy" -> prompts.cancel(library = false)
                "disableLibrarySchedule" -> prompts.cancel(library = true)
            }
            val request = if (ask || library) prompts.begin(library) { value, error ->
                if (error == null) result.success(value) else result.error(error, null, null)
            } else null
            DownloadSchedule.commands.execute {
                val response = runCatching {
                    when (call.method) {
                        "supportsDownloadScheduling" -> NativeDownloads.available
                        "downloadNotificationsAllowed" -> DownloadNotifications(context).allowed()
                        "workerNotificationLabels" -> {
                            ScheduledProgress.localize(context, requireNotNull(editor))
                            true
                        }
                        "downloadPolicy" -> DownloadSchedule.policy(context)?.settings()
                            ?: mapOf("backgroundSchedulingApproved" to false)
                        "configureBackgroundPolicy" -> {
                            DownloadSchedule.configure(context, requireNotNull(editor))
                            true
                        }
                        "recoverSchedules" -> {
                            // Startup only reconciles existing grants. A failure in
                            // either scheduler must not skip the other one.
                            val downloads = runCatching { DownloadSchedule.recover(context) }
                            val library = runCatching { LibrarySchedule.recover(context) }
                            downloads.isSuccess && library.isSuccess
                        }
                        "scheduleDownloadQueue" -> DownloadSchedule.dispatch(context, editor?.get("labels") as? Map<*, *>)
                        "librarySchedule" -> LibrarySchedule.load(context)
                        "prepareLibrarySchedule" -> LibrarySchedule.prepare(context, requireNotNull(editor))
                        "requestLibraryNotifications" -> DownloadNotifications(context).allowed()
                        "saveLibrarySchedule" -> {
                            LibrarySchedule.save(context, requireNotNull(editor))
                            true
                        }
                        "disableLibrarySchedule" -> {
                            LibrarySchedule.disable(context)
                            true
                        }
                        else -> null
                    }
                }
                main.post {
                    val error = if (response.isFailure) {
                        (response.exceptionOrNull() as? ScheduleError)?.code ?: "downloads.storage"
                    } else null
                    when {
                        closed -> Unit
                        // A long scheduling command can outlive the activity
                        // that requested Settings. Launch only from its turn
                        // on the main looper, alongside permission prompts.
                        call.method == "openNotificationSettings" -> result.success(
                            session == activitySession && DownloadNotifications(context).openOsSettings(),
                        )
                        error != null && request != null -> request.finish(false, error)
                        error != null -> result.error(error, null, null)
                        response.getOrNull() == null -> result.notImplemented()
                        request != null && (ask || response.getOrNull() == false) &&
                            canRequestNotifications() -> request.prompt()
                        request != null -> request.finish(response.getOrNull() == true)
                        else -> result.success(response.getOrNull())
                    }
                }
            }
        }
    }

    // A user-disabled channel needs Settings. Requesting the same runtime
    // permission again cannot enable it.
    private fun canRequestNotifications(): Boolean = Build.VERSION.SDK_INT >= 33 &&
        ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) !=
            PackageManager.PERMISSION_GRANTED

    fun stop() {
        activitySession++
        prompts.stop()
    }

    fun close() {
        if (closed) return
        context.unregisterReceiver(operationReceiver)
        channel.setMethodCallHandler(null)
        closed = true
        main.removeCallbacksAndMessages(null)
        prompts.cancel()
        operations.clearOngoing()
    }
}
