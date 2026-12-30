package dev.omnira.app.storage

/** Minute of local day. Equal boundaries intentionally silence the full day. */
internal fun quietAt(start: Int, end: Int, now: Int): Boolean =
    if (start < end) now in start until end else now >= start || now < end

internal data class DownloadLabels(
    val channel: String,
    val running: String,
    val done: String,
    val pause: String,
    val paused: String? = null,
    val resume: String? = null,
    val cancel: String? = null,
) {
    companion object {
        fun from(values: Map<*, *>): DownloadLabels {
            fun label(key: String) = (values[key] as? String)
                ?.takeIf { it.isNotBlank() && it.length <= 160 }
                ?: throw IllegalArgumentException("downloads.labels")
            // Existing approvals predate the extra buttons. Keep them valid
            // and refresh labels at the next foreground dispatch.
            fun optional(key: String) = if (values.containsKey(key)) label(key) else null
            return DownloadLabels(
                label("channel"), label("running"), label("done"), label("pause"),
                optional("paused"), optional("resume"), optional("cancel"),
            )
        }
    }
}

/** Withdrawing the current policy retires its controls immediately. The
 * execution slot stays occupied until that worker finishes its cleanup. */
internal class DownloadRuns {
    private var active = 0L
    private var withdrawn = false
    private var pausing = 0L
    private var cold = true

    @Synchronized
    fun claim(id: Long): Boolean {
        if (id <= 0L || active != 0L || pausing != 0L) return false
        cold = false
        active = id
        withdrawn = false
        return true
    }

    @Synchronized
    fun accepts(id: Long) = id > 0L && active == id && !withdrawn && pausing == 0L

    @Synchronized
    fun idle() = active == 0L && pausing == 0L

    // Notification IPC must not hold the lock used by the Pause receiver.
    // The worker owns the notification slot until its finally block releases it.
    fun postNotification(
        id: Long, post: () -> Unit, retract: () -> Unit, running: () -> Boolean = { true },
    ): Boolean {
        if (!running() || !accepts(id)) return false
        post()
        if (running() && accepts(id)) return true
        if (synchronized(this) { active == id }) retract()
        return false
    }

    // Reserve the notification tap before queuing the database command.
    // Cleanup can finish in the meantime, but a successor cannot start.
    @Synchronized
    fun requestPause(id: Long): Boolean {
        if (!accepts(id)) return false
        pausing = id
        return true
    }

    // Reserve the empty slot before WorkManager can start a replacement.
    // This alone grants no authority to pause anything in storage.
    @Synchronized
    fun reserveInterruptedPause(id: Long): Boolean {
        if (!cold || id <= 0L || pausing != 0L) return false
        pausing = id
        return true
    }

    @Synchronized
    fun retireInterruptedPause(preserveReservation: Boolean = false): Boolean {
        if (!cold) return true
        if (preserveReservation && pausing != 0L) return false
        cold = false
        pausing = 0L
        return true
    }

    @Synchronized
    fun pausing(id: Long) = id > 0L && pausing == id

    @Synchronized
    fun finishPause(id: Long) {
        if (pausing != id) return
        pausing = 0L
        if (active == id) withdrawn = true
    }

    @Synchronized
    fun withdraw(sameApproval: Boolean = false): Long {
        // A live Pause tap can be queued behind a policy edit. Keep its slot
        // until the command runs, even if the interrupted worker has exited.
        if (cold || !sameApproval) pausing = 0L
        cold = false
        withdrawn = true
        return active
    }

    @Synchronized
    fun release(id: Long) {
        if (active == id) active = 0L
    }
}

/** Only an actual opt-in on this installation can create a restartable epoch. */
internal data class DownloadPolicy(
    val epoch: Long,
    val wifi: Boolean,
    val charging: Boolean,
    val battery: Boolean,
    val progress: Boolean,
    val complete: Boolean,
    val labels: DownloadLabels,
) {
    val enabled: Boolean get() = epoch > 0L

    fun acceptsInterruptedPause(approval: Long, firstWake: Boolean, posted: () -> Boolean) =
        firstWake && enabled && progress && approval == epoch && posted()

    // Persist only the constraints in WorkManager. A request can outlive
    // the process between saving a policy edit and replacing the old work.
    val constraintTag get() = "omnira.downloads.v1:$wifi:$charging:$battery"

    fun acceptsRequest(tags: Set<String>) = enabled && constraintTag in tags

    inline fun allowsPower(chargingNow: () -> Boolean, batteryLow: () -> Boolean?): Boolean =
        (!charging || chargingNow()) && (!battery || batteryLow() == false)

    // Notification IPC can outlast the network or power state used to enter
    // the checkpoint. Do not rely on delivery of a delayed system callback.
    inline fun checkpoint(ready: () -> Boolean, postProgress: () -> Unit): Boolean {
        if (!ready()) return false
        if (!progress) return true
        runCatching { postProgress() }
        return ready()
    }

    fun settings() = mapOf(
        "backgroundDownloadScheduling" to enabled,
        "backgroundSchedulingApproved" to enabled,
        "wifiOnlyDownloads" to wifi,
        "chargingOnlyBackground" to charging,
        "pauseOnLowBattery" to battery,
        "downloadProgressNotifications" to progress,
        "downloadCompleteNotifications" to complete,
    )

    fun accepts(
        validated: Boolean,
        wireless: Boolean,
        mobile: Boolean,
        vpn: Boolean,
        device: String?,
    ): Boolean = enabled && validated &&
        (!wifi || (wireless && !mobile && !vpn && !device.isNullOrBlank()))

    companion object {
        fun from(values: Map<*, *>, previous: DownloadPolicy?, issue: () -> Long): DownloadPolicy {
            val requested = requireNotNull(values["backgroundDownloadScheduling"] as? Boolean) &&
                values["backgroundSchedulingApproved"] == true
            if (previous?.enabled == true) {
                require(values["backgroundSchedulingApproved"] is Boolean)
            }
            val epoch = when {
                !requested -> 0L
                previous != null && previous.enabled -> previous.epoch
                else -> {
                    require(values["grantScheduling"] == true)
                    issue().also { require(it > 0L) }
                }
            }
            return read(epoch, values, values["labels"] as? Map<*, *> ?: emptyMap<String, String>())
        }

        fun read(epoch: Long, values: Map<*, *>, labels: Map<*, *>): DownloadPolicy {
            require(epoch >= 0L)
            fun flag(key: String) = requireNotNull(values[key] as? Boolean)
            return DownloadPolicy(
                epoch,
                flag("wifiOnlyDownloads"),
                flag("chargingOnlyBackground"),
                flag("pauseOnLowBattery"),
                flag("downloadProgressNotifications"),
                flag("downloadCompleteNotifications"),
                DownloadLabels.from(labels),
            )
        }
    }
}
