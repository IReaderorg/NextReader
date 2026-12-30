package dev.omnira.app.storage

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.os.BatteryManager
import android.os.Build
import androidx.annotation.Keep
import androidx.core.content.ContextCompat
import androidx.work.Worker
import androidx.work.WorkerParameters
import java.util.concurrent.atomic.AtomicBoolean

@Keep
internal class DownloadWorker(context: Context, params: WorkerParameters) : Worker(context, params) {
    private val run = DownloadSchedule.token()
    private val stopped = AtomicBoolean()
    private val network = context.getSystemService(ConnectivityManager::class.java)
    private val battery = context.getSystemService(BatteryManager::class.java)
    private val alerts = DownloadNotifications(applicationContext) {
        !isStopped && !stopped.get()
    }
    private lateinit var policy: DownloadPolicy
    private lateinit var selected: Network
    private var device = ""

    private val power = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) = interrupt()
    }

    private fun powerAllowed() = policy.allowsPower({ battery?.isCharging == true }) {
        // Before P, WorkManager and the low-battery receiver own this check.
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) false else {
            val status = applicationContext.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
            status?.getBooleanExtra(BatteryManager.EXTRA_BATTERY_LOW, true)
        }
    }

    private fun accepts(caps: NetworkCapabilities?) = caps != null && policy.accepts(
        caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) &&
            caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED),
        caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI),
        caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR),
        caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN),
        device,
    )

    private val watch = object : ConnectivityManager.NetworkCallback() {
        override fun onLost(network: Network) {
            if (network == selected) interrupt()
        }

        override fun onAvailable(network: Network) {
            if (network != selected) interrupt()
        }

        override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) {
            if (network == selected && !accepts(caps)) interrupt()
        }

        override fun onLinkPropertiesChanged(network: Network, properties: LinkProperties) {
            if (network == selected && policy.wifi && properties.interfaceName != device) interrupt()
        }
    }

    private fun interrupt() {
        // Connectivity, power and WorkManager can all stop the same run.
        // Keep every later checkpoint closed after the first interruption.
        if (!stopped.compareAndSet(false, true)) return
        if (DownloadSchedule.active.accepts(run)) NativeDownloads.interrupt(run)
    }

    override fun onStopped() = interrupt()

    private fun ready(): Boolean {
        val manager = network ?: return false
        if (isStopped || stopped.get() || !DownloadSchedule.active.accepts(run) ||
            DownloadSchedule.policy(applicationContext) != policy ||
            !powerAllowed() ||
            manager.activeNetwork != selected ||
            !accepts(manager.getNetworkCapabilities(selected)) ||
            (policy.wifi && manager.getLinkProperties(selected)?.interfaceName != device)
        ) return false
        return !isStopped && !stopped.get() && DownloadSchedule.active.accepts(run)
    }

    /** Called on the worker thread before each Rust checkpoint attempt. */
    @Keep
    fun proceed(): Boolean = runCatching {
        // Reconcile progress at the existing bounded native checkpoints.
        // Quiet hours and OS permission can change during a single slice.
        policy.checkpoint(::ready) { alerts.progress(policy, run) }
    }.getOrDefault(false)

    override fun doWork(): Result {
        if (isStopped) return Result.success()
        if (!NativeDownloads.available) return Result.failure()
        if (!DownloadSchedule.active.claim(run)) return Result.retry()
        var registered = false
        var watchingPower = false
        var done = false
        try {
            policy = DownloadSchedule.admit(applicationContext, run)
                ?: return Result.success()
            if (!policy.acceptsRequest(tags)) {
                // A stale request proves nothing about charging or battery.
                // Hand off only the current plan's already authorized rows.
                DownloadSchedule.recover(applicationContext)
                return Result.success()
            }
            val manager = network ?: return defer()
            selected = manager.activeNetwork ?: return defer()
            if (policy.wifi) {
                device = manager.getLinkProperties(selected)?.interfaceName ?: return defer()
            }
            if (!accepts(manager.getNetworkCapabilities(selected))) return defer()
            if (policy.charging || policy.battery) {
                ContextCompat.registerReceiver(applicationContext, power, IntentFilter().apply {
                    if (policy.charging) addAction(Intent.ACTION_POWER_DISCONNECTED)
                    if (policy.battery) addAction(Intent.ACTION_BATTERY_LOW)
                }, ContextCompat.RECEIVER_NOT_EXPORTED)
                watchingPower = true
                if (!powerAllowed()) return defer()
            }
            manager.registerDefaultNetworkCallback(watch)
            registered = true
            if (isStopped || stopped.get() || !DownloadSchedule.active.accepts(run)) return defer()
            val result = NativeDownloads.runSlice(
                applicationContext.filesDir.absolutePath, policy.epoch, run, policy.wifi, device, this,
            )
            if (isStopped || !DownloadSchedule.active.accepts(run)) return Result.success()
            return when (result) {
                NativeDownloads.COMPLETE -> {
                    done = true
                    Result.success()
                }
                NativeDownloads.CONTINUE -> {
                    DownloadSchedule.next(applicationContext, run, policy)
                    Result.success()
                }
                NativeDownloads.IDLE -> Result.success()
                NativeDownloads.RETRY -> defer()
                else -> defer(failure = true)
            }
        } catch (_: Exception) {
            return defer(failure = true)
        } finally {
            if (registered) runCatching { network?.unregisterNetworkCallback(watch) }
            if (watchingPower) runCatching { applicationContext.unregisterReceiver(power) }
            runCatching {
                if (done && !stopped.get() && DownloadSchedule.active.accepts(run) &&
                    policy == DownloadSchedule.policy(applicationContext)
                ) {
                    alerts.complete(policy, run)
                }
            }
            // A failed final policy read must still release the progress slot.
            // A delivered completion already relinquished it.
            alerts.clearProgress()
            DownloadSchedule.active.release(run)
        }
    }

    // Older Android versions may wake Wi-Fi work on any connection.
    // Waiting for constraints or another Rust slice never pauses the user.
    private fun defer(failure: Boolean = false): Result {
        if (isStopped || !DownloadSchedule.active.accepts(run)) return Result.success()
        val fallback = if (runAttemptCount < 4) Result.retry() else Result.failure()
        if (!::policy.isInitialized || !policy.acceptsRequest(tags)) return fallback
        return runCatching {
            val failed = failure && !stopped.get()
            if (DownloadSchedule.retry(applicationContext, run, policy, tags, failed)) Result.retry()
            else Result.success()
        }.getOrDefault(fallback)
    }
}
