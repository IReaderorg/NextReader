package dev.nextreader.app.storage

import android.content.Context
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import androidx.annotation.Keep
import androidx.work.Worker
import androidx.work.WorkerParameters
import java.util.concurrent.atomic.AtomicBoolean

@Keep
internal class DownloadWorker(context: Context, params: WorkerParameters) : Worker(context, params) {
    private val run = DownloadSchedule.token()
    private val stopped = AtomicBoolean()
    private val network = context.getSystemService(ConnectivityManager::class.java)
    private val alerts = DownloadNotifications(applicationContext)
    private lateinit var policy: DownloadPolicy
    private lateinit var selected: Network
    private var device = ""
    private var visible = false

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
        stopped.set(true)
        if (DownloadSchedule.active.accepts(run)) NativeDownloads.interrupt(run)
    }

    override fun onStopped() = interrupt()

    /** Called on the worker thread before each Rust checkpoint attempt. */
    @Keep
    fun proceed(): Boolean {
        val manager = network ?: return false
        if (isStopped || stopped.get() || !DownloadSchedule.active.accepts(run) ||
            DownloadSchedule.policy(applicationContext) != policy ||
            manager.activeNetwork != selected ||
            !accepts(manager.getNetworkCapabilities(selected)) ||
            (policy.wifi && manager.getLinkProperties(selected)?.interfaceName != device)
        ) return false
        if (!visible) {
            runCatching { alerts.progress(policy, run) }
            visible = true
        }
        return true
    }

    override fun doWork(): Result {
        if (isStopped || !NativeDownloads.available) return Result.failure()
        if (!DownloadSchedule.active.claim(run)) return Result.retry()
        var registered = false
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
            val manager = network ?: return retryOrPause()
            selected = manager.activeNetwork ?: return retryOrPause()
            if (policy.wifi) {
                device = manager.getLinkProperties(selected)?.interfaceName ?: return retryOrPause()
            }
            if (!accepts(manager.getNetworkCapabilities(selected))) return retryOrPause()
            manager.registerDefaultNetworkCallback(watch)
            registered = true
            val result = NativeDownloads.runSlice(
                applicationContext.filesDir.absolutePath, policy.epoch, run, policy.wifi, device, this,
            )
            if (isStopped) return Result.success()
            return when (result) {
                NativeDownloads.COMPLETE -> {
                    done = true
                    Result.success()
                }
                NativeDownloads.CONTINUE -> {
                    DownloadSchedule.enqueue(applicationContext, policy)
                    Result.success()
                }
                NativeDownloads.IDLE -> Result.success()
                else -> retryOrPause()
            }
        } catch (_: Exception) {
            return retryOrPause()
        } finally {
            if (registered) runCatching { network?.unregisterNetworkCallback(watch) }
            runCatching {
                if (done && !stopped.get() && DownloadSchedule.active.accepts(run) &&
                    policy == DownloadSchedule.policy(applicationContext)
                ) {
                    alerts.complete(policy)
                } else if (visible) alerts.clear()
            }
            DownloadSchedule.active.release(run)
        }
    }

    private fun retryOrPause(): Result {
        if (isStopped) return Result.success()
        if (runAttemptCount < 4) return Result.retry()
        if (!::policy.isInitialized || !policy.acceptsRequest(tags)) return Result.success()
        return runCatching {
            DownloadSchedule.pause(applicationContext, run, policy)
            Result.success()
        }.getOrElse { Result.failure() }
    }
}
