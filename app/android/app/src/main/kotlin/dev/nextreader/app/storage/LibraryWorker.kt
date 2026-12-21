package dev.nextreader.app.storage

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.SharedPreferences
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
    private val stopped = AtomicBoolean()
    private val manager = context.getSystemService(ConnectivityManager::class.java)
    private val battery = context.getSystemService(BatteryManager::class.java)
    private lateinit var selected: Network
    private lateinit var plan: LibraryPlan
    private var device = ""
    private var deadline = 0L

    private fun interrupt() {
        stopped.set(true)
        if (LibrarySchedule.active.accepts(run)) NativeDownloads.interrupt(run)
    }

    override fun onStopped() = interrupt()

    private val screen = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) = interrupt()
    }
    private val privacy = SharedPreferences.OnSharedPreferenceChangeListener { _, key ->
        if (key == null || key == "flutter.incognito") interrupt()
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
        !isStopped && !stopped.get() && SystemClock.elapsedRealtime() < deadline &&
            LibrarySchedule.active.accepts(run) && LibrarySchedule.allowed(applicationContext) &&
            LibrarySchedule.current(applicationContext) == plan &&
            (!plan.charging || battery?.isCharging == true) &&
            connectivity.activeNetwork == selected &&
            accepts(connectivity.getNetworkCapabilities(selected)) &&
            (!plan.wifi || connectivity.getLinkProperties(selected)?.interfaceName == device)
    }.getOrDefault(false)

    private fun later() = if (!isStopped && runAttemptCount < 4) Result.retry() else Result.success()

    override fun doWork(): Result {
        val context = applicationContext
        if (isStopped || !NativeDownloads.available) return Result.success()
        if (!LibrarySchedule.active.claim(run)) return later()
        val prefs = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        try {
            plan = LibrarySchedule.current(context) ?: return Result.success()
            if (plan.tag !in tags) return Result.success()
            if (!LibrarySchedule.allowed(context)) return later()
            val connectivity = manager ?: return later()
            selected = connectivity.activeNetwork ?: return later()
            if (plan.wifi) device = connectivity.getLinkProperties(selected)?.interfaceName ?: return later()
            ContextCompat.registerReceiver(context, screen, IntentFilter(Intent.ACTION_SCREEN_OFF).apply {
                if (plan.charging) addAction(Intent.ACTION_POWER_DISCONNECTED)
            }, ContextCompat.RECEIVER_NOT_EXPORTED)
            prefs.registerOnSharedPreferenceChangeListener(privacy)
            connectivity.registerDefaultNetworkCallback(network)
            deadline = SystemClock.elapsedRealtime() + 180_000L
            while (proceed()) {
                when (NativeDownloads.periodicSlice(
                    context.filesDir.absolutePath, plan.epoch, run, plan.wifi, device, this,
                )) {
                    NativeDownloads.COMPLETE -> {
                        if (proceed()) LibrarySchedule.completed(context, plan, run)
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
            runCatching { manager?.unregisterNetworkCallback(network) }
            runCatching { context.unregisterReceiver(screen) }
            prefs.unregisterOnSharedPreferenceChangeListener(privacy)
            LibrarySchedule.active.release(run)
        }
    }
}
