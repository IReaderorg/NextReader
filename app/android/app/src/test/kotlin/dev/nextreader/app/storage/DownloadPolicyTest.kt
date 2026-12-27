package dev.nextreader.app.storage

import androidx.work.ExistingWorkPolicy
import dev.nextreader.app.launchNotificationPermission
import org.junit.Assert.*
import org.junit.Test

class DownloadPolicyTest {
    private val request = mapOf(
        "backgroundDownloadScheduling" to true,
        "backgroundSchedulingApproved" to true,
        "grantScheduling" to true,
        "wifiOnlyDownloads" to true,
        "chargingOnlyBackground" to false,
        "pauseOnLowBattery" to true,
        "downloadProgressNotifications" to true,
        "downloadCompleteNotifications" to false,
        "labels" to mapOf(
            "channel" to "Descargas", "running" to "Descargando",
            "done" to "Listo", "pause" to "Pausar todo",
        ),
    )

    @Test
    fun legacyOrRestoredPreferencesCannotGrantExecution() {
        val legacy = request - "backgroundSchedulingApproved"
        assertFalse(DownloadPolicy.from(legacy, null) { error("no grant") }.enabled)
        val restored = request + ("grantScheduling" to false)
        assertThrows(IllegalArgumentException::class.java) {
            DownloadPolicy.from(restored, null) { error("no grant") }
        }
        assertThrows(IllegalArgumentException::class.java) {
            DownloadPolicy.from(request - "wifiOnlyDownloads", null) { 11 }
        }
        assertThrows(IllegalArgumentException::class.java) {
            DownloadPolicy.from(request, null) { 0 }
        }
    }

    @Test
    fun delayedNotificationRequestRequiresForegroundAndAllowsAFreshRetry() {
        val launches = mutableListOf<String>()
        fun request(
            resumed: Boolean = true,
            focused: Boolean = true,
            finishing: Boolean = false,
            destroyed: Boolean = false,
        ) {
            launchNotificationPermission(resumed, focused, finishing, destroyed) { launches.add(it) }
        }

        // DownloadPlugin completes its pending result on a failed launch.
        assertThrows(IllegalStateException::class.java) { request(resumed = false) }
        assertThrows(IllegalStateException::class.java) { request(focused = false) }
        assertThrows(IllegalStateException::class.java) { request(finishing = true) }
        assertThrows(IllegalStateException::class.java) { request(destroyed = true) }
        assertTrue(launches.isEmpty())
        request()
        assertEquals(listOf(android.Manifest.permission.POST_NOTIFICATIONS), launches)
    }

    @Test
    fun notificationChangesDoNotBroadenAuthorization() {
        val first = DownloadPolicy.from(request, null) { 18 }
        val update = request + mapOf(
            "grantScheduling" to false, "downloadCompleteNotifications" to true,
        )
        val next = DownloadPolicy.from(update, first) { error("retained") }
        assertEquals(first.epoch, next.epoch)
        assertTrue(next.complete)
        assertTrue(next.wifi)
        assertFalse(next.charging)
        assertTrue(next.battery)
        assertEquals("Descargando", next.labels.running)
        val off = DownloadPolicy.from(update + ("backgroundDownloadScheduling" to false), next) { 19 }
        assertFalse(off.enabled)
        assertEquals(0L, off.epoch)
        assertThrows(IllegalArgumentException::class.java) {
            DownloadPolicy.from(update, off) { 19 }
        }
    }

    @Test
    fun wakingAnOldRequestCannotBypassTheNewBatteryOrChargingRequirements() {
        val old = DownloadPolicy.from(
            request + ("pauseOnLowBattery" to false), null,
        ) { 18 }
        val tags = setOf("DownloadWorker", old.constraintTag)
        val edited = request + ("grantScheduling" to false)
        val charging = DownloadPolicy.from(
            edited + mapOf("chargingOnlyBackground" to true, "pauseOnLowBattery" to false),
            old,
        ) { error("same grant") }
        val battery = DownloadPolicy.from(edited, old) { error("same grant") }
        assertTrue(old.acceptsRequest(tags))
        assertFalse(charging.acceptsRequest(tags))
        assertFalse(battery.acceptsRequest(tags))
        assertFalse(old.copy(wifi = false).acceptsRequest(tags))
        assertFalse(old.copy(epoch = 0).acceptsRequest(tags))
        assertFalse(old.acceptsRequest(setOf("DownloadWorker")))
        assertTrue(charging.acceptsRequest(setOf(charging.constraintTag)))
        assertTrue(battery.acceptsRequest(setOf(battery.constraintTag)))
        assertTrue(old.copy(complete = true).acceptsRequest(tags))
        assertEquals(old.constraintTag, old.copy(epoch = 1).constraintTag)
    }

    @Test
    fun recoveryAfterSavingRelaxedConstraintsReplacesTheOldPrerequisite() {
        val old = DownloadPolicy.from(
            request + ("chargingOnlyBackground" to true), null,
        ) { 18 }
        val predecessor = setOf("DownloadWorker", old.constraintTag)
        for (next in listOf(
            old.copy(charging = false),
            old.copy(wifi = false),
            old.copy(battery = false),
        )) {
            val current = setOf(next.constraintTag)
            assertEquals(ExistingWorkPolicy.REPLACE, next.wakeMode(listOf(predecessor)))
            // A matching blocked successor cannot run until the old head is eligible.
            assertEquals(ExistingWorkPolicy.REPLACE, next.wakeMode(listOf(current, predecessor)))
        }
        assertEquals(ExistingWorkPolicy.REPLACE, old.wakeMode(listOf(emptySet())))
    }

    @Test
    fun aColdWakeCannotSpendTheSliceBudgetBeforeTheProfileIsAvailable() {
        var failures = 0
        fun retry(failed: Boolean, pending: () -> Boolean) =
            retryPendingSlice(failed, pending) { failures++ }

        // The JNI PENDING command throws on a pre-upgrade schema. Preserve
        // the worker's bounded fallback rather than treating this as idle.
        repeat(4) {
            assertThrows(IllegalStateException::class.java) {
                retry(true) { error("downloads.storage") }
            }
        }
        assertFalse(retry(true) { false }) // already completed or withdrawn
        assertFalse(retry(false) { false })
        assertTrue(retry(false) { true }) // constraint delay, no failed slice
        assertEquals(0, failures)
        assertFalse(retry(true) { true }) // the first genuine failure
        assertEquals(1, failures)
    }

    @Test
    fun recoveryPreservesMatchingBackoffAndWakesWhenOnlyTheFinishingWorkerRemains() {
        val active = DownloadPolicy.from(request, null) { 18 }
        val waiting = listOf(setOf(active.constraintTag))
        assertNull(active.wakeMode(waiting))
        assertNull(active.copy(complete = true).wakeMode(waiting))
        assertNull(active.copy(epoch = 0).wakeMode(waiting))
        assertNull(active.copy(epoch = 0).wakeMode(emptyList()))
        assertEquals(ExistingWorkPolicy.APPEND_OR_REPLACE, active.wakeMode(emptyList()))
    }

    @Test
    fun coldPauseReservesTheSlotButNeedsTheSameApprovalAndSurvivingAction() {
        val runs = DownloadRuns()
        val policy = DownloadPolicy.from(request, null) { 18 }
        assertFalse(runs.requestPause(42))
        assertFalse(runs.reserveInterruptedPause(0))
        assertTrue(runs.reserveInterruptedPause(42))
        assertTrue(runs.pausing(42))
        assertFalse(runs.accepts(42))
        assertFalse(runs.claim(43))
        assertFalse(runs.reserveInterruptedPause(43))
        assertFalse(policy.acceptsInterruptedPause(18, true) { false })
        assertFalse(policy.acceptsInterruptedPause(19, true) { true })
        assertFalse(policy.acceptsInterruptedPause(18, false) { true })
        assertFalse(policy.copy(progress = false).acceptsInterruptedPause(18, true) { true })
        assertFalse(policy.copy(epoch = 0).acceptsInterruptedPause(0, true) { true })
        assertTrue(policy.acceptsInterruptedPause(18, true) { true })
        runs.finishPause(42)
        assertTrue(runs.claim(43))
        assertFalse(runs.reserveInterruptedPause(42))
        assertTrue(runs.accepts(43))
        runs.release(43)
        assertFalse(runs.reserveInterruptedPause(42))
    }

    @Test
    fun aFreshDispatchRetiresOnlyColdReservations() {
        val runs = DownloadRuns()
        assertTrue(runs.reserveInterruptedPause(42))
        runs.retireInterruptedPause()
        assertFalse(runs.pausing(42))
        assertFalse(runs.reserveInterruptedPause(42))
        assertTrue(runs.claim(43))
        assertTrue(runs.requestPause(43))
        runs.retireInterruptedPause()
        assertTrue(runs.pausing(43))
    }

    @Test
    fun withdrawalRetiresAnInterruptedPauseWithoutBlockingTheReplacement() {
        val runs = DownloadRuns()
        assertTrue(runs.reserveInterruptedPause(42))
        assertEquals(0L, runs.withdraw())
        assertFalse(runs.pausing(42))
        assertFalse(runs.reserveInterruptedPause(42))
        assertTrue(runs.claim(43))
        runs.finishPause(42)
        assertTrue(runs.accepts(43))
        assertTrue(runs.requestPause(43))
        assertFalse(runs.accepts(43))
    }

    @Test
    fun policyEditCannotDropALivePauseQueuedBehindIt() {
        for (released in listOf(false, true)) {
            val runs = DownloadRuns()
            assertTrue(runs.claim(42))
            assertTrue(runs.requestPause(42))
            if (released) runs.release(42)
            runs.withdraw(sameApproval = true)
            if (!released) runs.release(42)
            assertTrue(runs.pausing(42))
            assertFalse(runs.claim(43))
            runs.finishPause(42)
            assertTrue(runs.claim(43))
            assertTrue(runs.requestPause(43))
            runs.withdraw(sameApproval = false)
            assertFalse(runs.pausing(43))
        }
    }

    @Test
    fun aWithdrawnWorkerCannotPauseTheReplacementOrReleaseItsSlot() {
        val runs = DownloadRuns()
        assertFalse(runs.accepts(0))
        assertTrue(runs.claim(42))
        assertTrue(runs.accepts(42))
        assertEquals(42L, runs.withdraw())
        assertFalse(runs.accepts(42))
        assertFalse(runs.claim(43))
        runs.release(42)
        assertTrue(runs.claim(43))
        runs.release(42)
        assertFalse(runs.accepts(42))
        assertTrue(runs.accepts(43))
        runs.release(43)
        assertFalse(runs.accepts(43))
    }

    @Test
    fun wifiIsAValidatedUnambiguousTransportNotAMeteringFlag() {
        val only = DownloadPolicy.from(request, null) { 9 }
        assertTrue(only.accepts(true, true, false, false, "wlan0"))
        assertFalse(only.accepts(false, true, false, false, "wlan0"))
        assertFalse(only.accepts(true, true, true, false, "wlan0"))
        assertFalse(only.accepts(true, true, false, true, "tun0"))
        assertFalse(only.accepts(true, false, false, false, "eth0"))
        assertFalse(only.accepts(true, true, false, false, null))
        assertFalse(only.accepts(true, true, false, false, ""))
        assertTrue(only.copy(wifi = false).accepts(true, false, true, false, null))
    }
}
