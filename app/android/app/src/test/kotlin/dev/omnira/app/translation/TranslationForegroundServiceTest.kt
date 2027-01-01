package dev.omnira.app.translation

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class TranslationForegroundServiceTest {
    private fun payload(completed: Int, total: Int = 5) = TranslationForegroundPayload(
        channelName = "Translation",
        title = "Background translation",
        detail = "$completed / $total",
        completed = completed,
        total = total,
        indeterminate = false,
        controlId = "tok-$completed",
        actions = mapOf("pause" to "Pause", "cancel" to "Cancel"),
    )

    @Test
    fun startsOncePromotesUpdatesInPlaceAndDemotesCleanly() {
        val coordinator = TranslationForegroundCoordinator()
        var starts = 0
        val promoted = mutableListOf<TranslationForegroundPayload?>()
        val updated = mutableListOf<TranslationForegroundPayload>()
        val demoted = mutableListOf<Boolean>()

        assertTrue(
            coordinator.startOrUpdate(
                payload(0),
                startService = { starts++; true },
                updateRunning = { updated.add(it) },
            ),
        )
        assertEquals(1, starts)
        assertTrue(coordinator.isActive)

        // Second update while start is still pending does not re-issue startForegroundService.
        assertTrue(
            coordinator.startOrUpdate(
                payload(1),
                startService = { starts++; true },
                updateRunning = { updated.add(it) },
            ),
        )
        assertEquals(1, starts)
        assertTrue(updated.isEmpty())

        // Service receives onStartCommand and promotes with the latest payload.
        assertTrue(
            coordinator.onServiceStartCommand(
                promote = { promoted.add(it) },
                demoteAndStop = { demoted.add(it) },
            ),
        )
        assertEquals(listOf(payload(1)), promoted)
        assertTrue(demoted.isEmpty())

        // Subsequent progress updates happen in-place without calling startService again.
        assertTrue(
            coordinator.startOrUpdate(
                payload(2),
                startService = { starts++; true },
                updateRunning = { updated.add(it) },
            ),
        )
        assertEquals(1, starts)
        assertEquals(listOf(payload(2)), updated)

        // Pausing or finishing detaches foreground service without removing the notification slot.
        coordinator.stop(
            removeNotification = false,
            demoteRunning = { demoted.add(it) },
        )
        assertEquals(listOf(false), demoted)
        assertFalse(coordinator.isActive)
    }

    @Test
    fun stopBeforeStartCommandStillSatisfiesForegroundContractAndReplaysSettledNotice() {
        val coordinator = TranslationForegroundCoordinator()
        val events = mutableListOf<String>()

        assertTrue(
            coordinator.startOrUpdate(
                payload(0),
                startService = { events.add("start"); true },
                updateRunning = { events.add("update") },
            ),
        )
        // Translation finishes before onStartCommand runs.
        coordinator.stop(
            removeNotification = false,
            demoteRunning = { events.add("demote:$it") },
            repostAfterStop = { events.add("repost") },
        )
        assertEquals(listOf("start"), events)

        // Android invokes onStartCommand; it must still call startForeground, then stop + replay.
        val keepRunning = coordinator.onServiceStartCommand(
            promote = { events.add("promote:${it?.completed}") },
            demoteAndStop = { events.add("stop:$it") },
        )
        assertFalse(keepRunning)
        assertFalse(coordinator.isActive)
        assertEquals(listOf("start", "promote:0", "stop:true", "repost"), events)
    }

    @Test
    fun cancelBeforeStartCommandDoesNotReplayAnySettledNotice() {
        val coordinator = TranslationForegroundCoordinator()
        val events = mutableListOf<String>()

        assertTrue(
            coordinator.startOrUpdate(
                payload(0),
                startService = { events.add("start"); true },
                updateRunning = { events.add("update") },
            ),
        )
        coordinator.stop(
            removeNotification = true,
            demoteRunning = { events.add("demote:$it") },
            repostAfterStop = { events.add("should-not-run") },
        )
        val keepRunning = coordinator.onServiceStartCommand(
            promote = { events.add("promote") },
            demoteAndStop = { events.add("stop:$it") },
        )
        assertFalse(keepRunning)
        assertEquals(listOf("start", "promote", "stop:true"), events)
    }

    @Test
    fun failedStartForegroundServiceResetsStateSoCallerFallsBackCleanly() {
        val coordinator = TranslationForegroundCoordinator()
        assertFalse(
            coordinator.startOrUpdate(
                payload(0),
                startService = { throw IllegalStateException("ForegroundServiceStartNotAllowedException") },
                updateRunning = {},
            ),
        )
        assertFalse(coordinator.isActive)

        // A later retry when back in foreground succeeds cleanly.
        var starts = 0
        assertTrue(
            coordinator.startOrUpdate(
                payload(1),
                startService = { starts++; true },
                updateRunning = {},
            ),
        )
        assertEquals(1, starts)
        assertTrue(coordinator.isActive)
    }

    @Test
    fun onTimeoutDetachesForegroundServiceAndReleasesActiveState() {
        val coordinator = TranslationForegroundCoordinator()
        val demoted = mutableListOf<Boolean>()

        assertTrue(
            coordinator.startOrUpdate(
                payload(3),
                startService = { true },
                updateRunning = {},
            ),
        )
        assertTrue(
            coordinator.onServiceStartCommand(
                promote = {},
                demoteAndStop = {},
            ),
        )
        coordinator.onServiceTimeout { demoted.add(it) }
        assertEquals(listOf(false), demoted)
        assertFalse(coordinator.isActive)
    }
}
