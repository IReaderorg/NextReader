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
import android.os.SystemClock
import androidx.annotation.Keep
import androidx.core.content.ContextCompat
import androidx.work.Worker
import androidx.work.WorkerParameters
import java.util.concurrent.atomic.AtomicBoolean

/** WorkManager constraints are just a wake signal. The observer checks the
 * actual device and policy again before each request and commit. */
@Keep
internal class LibraryWorker(context: Context, params: WorkerParameters) : Worker(context, params) {
    private val run = DownloadSchedule.token()
    private val session = WorkerSession()
    private val stopped = AtomicBoolean()
    private val manager = context.getSystemService(ConnectivityManager::class.java)
    private val battery = context.getSystemService(BatteryManager::class.java)
    private lateinit var selected: Network
    private lateinit var plan: LibraryPlan
    private var device = ""
    private var deadline = 0L

    private fun interrupt() {
        // Screen, network and WorkManager callbacks can race for this run.
        if (!stopped.compareAndSet(false, true)) return
        if (LibrarySchedule.active.accepts(run)) NativeDownloads.interrupt(run)
    }

    override fun onStopped() = interrupt()

    private val screen = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) = interrupt()
    }
    private val network = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) {
            if (network != selected) interrupt()
        }
        override fun onLost(network: Network) {
            if (network == selected) interrupt()
        }
        override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) {
            if (network == selected && !accepts(caps)) interrupt()
        }
        override fun onLinkPropertiesChanged(network: Network, properties: LinkProperties) {
            if (network == selected && plan.wifi && properties.interfaceName != device) interrupt()
        }
    }

    private fun accepts(caps: NetworkCapabilities?) = caps != null &&
        caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) &&
        caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) &&
        (!plan.wifi || (device.isNotBlank() && caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) &&
            !caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) &&
            !caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)))

    @Keep
    fun proceed(): Boolean = runCatching {
        val connectivity = manager ?: return false
        session.checkpoint({
            !isStopped && !stopped.get() && SystemClock.elapsedRealtime() < deadline &&
                LibrarySchedule.active.accepts(run)
        }) {
            LibrarySchedule.allowed(applicationContext, session) &&
                LibrarySchedule.current(applicationContext) == plan &&
                (!plan.charging || battery?.isCharging == true) &&
                connectivity.activeNetwork == selected &&
                accepts(connectivity.getNetworkCapabilities(selected)) &&
                (!plan.wifi || connectivity.getLinkProperties(selected)?.interfaceName == device)
        }
    }.getOrDefault(false)

    private fun later(): Result {
        if (isStopped || runAttemptCount >= 4) return Result.success()
        if (::plan.isInitialized && !LibrarySchedule.active.accepts(run)) return Result.success()
        val current = runCatching { LibrarySchedule.current(applicationContext) }.getOrNull()
        return if (current != null && current.tag in tags) Result.retry() else Result.success()
    }

    override fun doWork(): Result {
        val context = applicationContext
        if (isStopped || !NativeDownloads.available) return Result.success()
        if (!LibrarySchedule.active.claim(run)) return later()
        var watchingScreen = false
        var watchingNetwork = false
        val progressNotice = OperationNotifications(context)
        try {
            plan = LibrarySchedule.admit(context, run, tags) ?: return Result.success()
            if (!LibrarySchedule.allowed(context, session)) return later()
            val connectivity = manager ?: return later()
            selected = connectivity.activeNetwork ?: return later()
            if (plan.wifi) device = connectivity.getLinkProperties(selected)?.interfaceName ?: return later()
            ContextCompat.registerReceiver(context, screen, IntentFilter(Intent.ACTION_SCREEN_OFF).apply {
                if (plan.charging) addAction(Intent.ACTION_POWER_DISCONNECTED)
            }, ContextCompat.RECEIVER_NOT_EXPORTED)
            watchingScreen = true
            connectivity.registerDefaultNetworkCallback(network)
            watchingNetwork = true
            deadline = SystemClock.elapsedRealtime() + 180_000L
            if (plan.notify && DownloadNotifications(context, ::proceed).allowed()) {
                val label = LibrarySchedule.runningLabel(context)
                if (label != null) {
                    progressNotice.show(
                        id = "background_library",
                        status = "running",
                        channelName = label.first,
                        title = label.second,
                        detail = null,
                        completed = 0,
                        total = 0,
                        indeterminate = true,
                        notifyOnFinish = false,
                    )
                }
            }
            while (proceed()) {
                when (NativeDownloads.periodicSlice(
                    context.filesDir.absolutePath, plan.epoch, run, plan.wifi, device, this,
                )) {
                    NativeDownloads.COMPLETE -> {
                        // The refresh is committed. A blocked or broken
                        // notification must never repeat it.
                        runCatching { LibrarySchedule.completed(context, plan, run, ::proceed) }
                        return Result.success()
                    }
                    NativeDownloads.IDLE -> return Result.success()
                    NativeDownloads.CONTINUE -> continue
                    NativeDownloads.RETRY -> return later()
                    else -> return Result.success()
                }
            }
            return later()
        } catch (_: Exception) {
            return later()
        } finally {
            progressNotice.clear("background_library")
            if (watchingNetwork) runCatching { manager?.unregisterNetworkCallback(network) }
            if (watchingScreen) runCatching { context.unregisterReceiver(screen) }
            LibrarySchedule.active.release(run)
        }
    }
}
