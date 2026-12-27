package dev.nextreader.app.storage

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** UI calls reach the existing notification channel. No database or scheduler
 * access runs on the activity thread. Missing authorization is never a grant. */
internal class DownloadPlugin(
    private val context: Context,
    messenger: BinaryMessenger,
    private val requestPermission: () -> Unit,
) {
    private val channel = MethodChannel(messenger, "dev.nextreader.app/notifications")
    private val main = Handler(Looper.getMainLooper())
    private var waiting: MethodChannel.Result? = null
    private var libraryPermission = false
    private var closed = false

    init {
        channel.setMethodCallHandler { call, result ->
            val editor = call.arguments as? Map<*, *>
            val ask = call.method == "configureBackgroundPolicy" && editor?.get("requestPermission") == true
            DownloadSchedule.commands.execute {
                val response = runCatching {
                    when (call.method) {
                        "openNotificationSettings" -> DownloadNotifications(context).openOsSettings()
                        "supportsDownloadScheduling" -> NativeDownloads.available
                        "downloadNotificationsAllowed" -> DownloadNotifications(context).allowed()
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
                        "scheduleDownloadQueue" -> DownloadSchedule.dispatch(context)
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
                    when {
                        closed -> Unit
                        response.isFailure -> result.error(
                            (response.exceptionOrNull() as? ScheduleError)?.code ?: "downloads.storage",
                            null, null,
                        )
                        response.getOrNull() == null -> result.notImplemented()
                        (ask || (call.method == "requestLibraryNotifications" && response.getOrNull() == false)) &&
                            waiting == null && canRequestNotifications() -> {
                            libraryPermission = !ask
                            waiting = result
                            runCatching(requestPermission).onFailure { permissionResult() }
                        }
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

    fun permissionResult() {
        // Refusing notifications does not revoke scheduling. Flutter refreshes
        // the actual OS permission state after the request returns.
        waiting?.success(!libraryPermission || (!closed && DownloadNotifications(context).allowed()))
        libraryPermission = false
        waiting = null
    }

    fun close() {
        channel.setMethodCallHandler(null)
        closed = true
        permissionResult()
    }
}
