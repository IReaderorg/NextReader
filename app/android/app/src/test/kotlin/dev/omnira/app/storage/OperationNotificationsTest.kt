package dev.omnira.app.storage

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class OperationNotificationsTest {
    @Test
    fun permissionLossAndFailedReplacementsRetireOnlyTheirOwnProgress() {
        var allowed = true
        val cleared = mutableListOf<Int>()
        val posts = OperationPosts({ allowed }) { cleared.add(it) }
        val library = OperationNotificationSpec.notificationId("background_library")
        val backup = OperationNotificationSpec.notificationId("background_backup")
        assertTrue(posts.replace(library, ongoing = true) { true })
        assertTrue(posts.replace(backup, ongoing = true) { true })
        allowed = false
        var attempted = false
        assertFalse(posts.replace(library, ongoing = false) { attempted = true; true })
        assertFalse(attempted)
        assertEquals(listOf(library), cleared)
        allowed = true
        assertFalse(posts.replace(backup, ongoing = true) { throw SecurityException() })
        assertEquals(listOf(library, backup), cleared)

        assertTrue(posts.replace(library, ongoing = true) { true })
        assertFalse(posts.replace(library, ongoing = false) {
            allowed = false // The channel was blocked during notification IPC.
            true
        })
        assertEquals(listOf(library, backup, library), cleared)
        posts.clearOngoing()
        assertEquals(3, cleared.size)
    }

    @Test
    fun aDeliveredCompletionSurvivesDetachAndASuppressedReplacement() {
        val cleared = mutableListOf<Int>()
        val posts = OperationPosts({ true }) { cleared.add(it) }
        val id = OperationNotificationSpec.notificationId("downloads")
        assertTrue(posts.replace(id, ongoing = true) { true })
        assertTrue(posts.replace(id, ongoing = false) { true })
        assertFalse(posts.replace(id, ongoing = true) { false })
        posts.clearOngoing()
        assertTrue(cleared.isEmpty())
    }

    @Test
    fun notificationLossEndsAPausedOccurrenceWithoutResumingOrBlockingOtherRuns() {
        val actions = WorkerActions()
        val attempt = actions.token
        assertTrue(actions.canContinue { error("running without notifications is supported") })
        assertTrue(actions.act(attempt, "pause"))
        assertTrue(actions.canContinue { true })
        assertFalse(actions.canContinue { false })
        assertTrue(actions.paused)
        assertFalse(actions.current(attempt))
        assertFalse(actions.publish(attempt))
        val next = WorkerActions()
        assertFalse(next.act(actions.token, "resume"))
        assertTrue(next.canContinue { false })
    }

    @Test
    fun receiverRoutesUseThePostedTaskAndPhaseBeforeChangingAWorker() {
        val spec = OperationNotificationSpec
        val worker = WorkerActions()
        val token = worker.token
        val id = "background_library"
        val target = "$token-pause"
        fun receive(
            action: String = spec.WORKER_COMMAND, task: String = id,
            control: String = token, button: String = "pause", data: String = target,
        ): Boolean {
            val tap = spec.tap(action, data, task, control, button) ?: return false
            return tap.id == id && worker.act(tap.token, tap.command)
        }
        assertFalse(receive(action = spec.COMMAND))
        assertFalse(receive(task = "background_backup"))
        assertFalse(receive(task = "library_update"))
        assertFalse(receive(data = "queueChanged"))
        assertFalse(receive(button = "cancel"))
        assertFalse(receive(control = WorkerActions().token))
        assertTrue(worker.current(token))
        assertTrue(receive())
        assertFalse(receive(button = "cancel", data = "$token-cancel"))
        val next = worker.token
        assertTrue(receive(control = next, button = "resume", data = "$next-resume"))
        assertTrue(worker.current(worker.token))
    }

    @Test
    fun flutterAndWorkerNotificationButtonsCannotCrossReceivers() {
        val spec = OperationNotificationSpec
        val task = "media_downloads"
        val token = "123-1"
        for (command in listOf("pause", "resume", "cancel")) {
            val target = "$token-$command"
            val tap = requireNotNull(spec.tap(spec.COMMAND, target, task, token, command))
            assertEquals(task, tap.id)
            assertEquals(token, tap.token)
            assertEquals(command, tap.command)
            assertNull(spec.tap(spec.WORKER_COMMAND, target, task, token, command))
            assertNull(spec.tap(spec.COMMAND, target, "background_backup", token, command))
            assertNull(spec.tap(spec.COMMAND, null, task, token, command))
        }
        assertNull(spec.tap(spec.COMMAND, "$token-retry", task, token, "retry"))
        assertNull(spec.tap(spec.COMMAND, "-pause", task, "", "pause"))
    }

    @Test
    fun workerButtonsCannotCrossPauseResumeOrAnotherRun() {
        val controls = WorkerActions()
        val first = controls.token
        assertFalse(controls.act(WorkerActions().token, "pause"))
        assertFalse(controls.act(first, "resume"))
        assertTrue(controls.act(first, "pause"))
        assertFalse(controls.current(first))
        val paused = controls.token
        assertFalse(controls.publish(paused))
        assertFalse(controls.act(first, "cancel"))
        assertTrue(controls.act(paused, "resume"))
        assertFalse(controls.current(first))
        assertTrue(controls.current(controls.token))
        assertFalse(controls.act(paused, "cancel"))
        assertTrue(controls.act(controls.token, "cancel"))
        assertTrue(controls.cancelled)
        assertFalse(controls.current(controls.token))
        assertFalse(controls.act(controls.token, "resume"))
    }

    @Test
    fun backupPublicationCannotBeInterruptedByLateActions() {
        val controls = WorkerActions()
        val current = controls.token
        assertTrue(controls.publish(current))
        assertFalse(controls.act(current, "pause"))
        assertFalse(controls.act(current, "cancel"))
        assertFalse(controls.publish(current))
        assertTrue(controls.current(current))
    }

    @Test
    fun buttonsArePhaseBoundAndInvalidActionsAreNeverShown() {
        val labels = mapOf(
            "pause" to "Pausa", "resume" to "Seguir", "cancel" to "Cancelar",
            "retry" to "Retry",
        )
        val spec = OperationNotificationSpec
        assertEquals(listOf("pause", "cancel"), spec.buttons("running", "123-1", labels).keys.toList())
        assertEquals(listOf("resume", "cancel"), spec.buttons("paused", "123-2", labels).keys.toList())
        assertTrue(spec.buttons("completed", "123-1", labels).isEmpty())
        assertTrue(spec.buttons("running", null, labels).isEmpty())
        assertTrue(spec.buttons("running", "123-1", mapOf("pause" to " ")).isEmpty())
    }

    @Test
    fun knownOperationIdsMapToDistinctSlotsOutsideDownloadWorkerRange() {
        val known = listOf(
            "downloads",
            "media_downloads",
            "library_update",
            "backup",
            "restore",
            "import",
            "export",
            "translation",
            "audio_cache",
            "background_backup",
            "background_library",
        )
        val ids = known.map(OperationNotificationSpec::notificationId)
        assertEquals(known.size, ids.toSet().size)
        for (id in ids) {
            assertTrue(id in OperationNotificationSpec.BASE_ID until OperationNotificationSpec.BASE_ID + OperationNotificationSpec.SLOT_COUNT)
            assertNotEquals(4102, id)
            assertNotEquals(4103, id)
        }
    }

    @Test
    fun unknownOperationIdsStayWithinReservedSlotRange() {
        val custom = OperationNotificationSpec.notificationId("custom-op-123")
        assertTrue(custom in OperationNotificationSpec.BASE_ID until OperationNotificationSpec.BASE_ID + OperationNotificationSpec.SLOT_COUNT)
    }

    @Test
    fun progressNormalizationHandlesIndeterminateClampingAndScaling() {
        val ind = OperationNotificationSpec.normalizeProgress(5, 0, false)
        assertTrue(ind.indeterminate)
        assertEquals(0, ind.max)
        assertEquals(0, ind.current)

        val normal = OperationNotificationSpec.normalizeProgress(3, 10, false)
        assertFalse(normal.indeterminate)
        assertEquals(10, normal.max)
        assertEquals(3, normal.current)

        val clamped = OperationNotificationSpec.normalizeProgress(50, 10, false)
        assertEquals(10, clamped.current)

        val scaled = OperationNotificationSpec.normalizeProgress(25_000, 100_000, false)
        assertFalse(scaled.indeterminate)
        assertEquals(10_000, scaled.max)
        assertEquals(2_500, scaled.current)
    }

    @Test
    fun sanitizeTextStripsControlCharactersAndBoundsLength() {
        assertNull(OperationNotificationSpec.sanitizeText("   \n\t  "))
        assertEquals("Downloading 3/10", OperationNotificationSpec.sanitizeText("Downloading\n3/10\u0000"))
        assertEquals("a".repeat(20), OperationNotificationSpec.sanitizeText("a".repeat(50), maxLength = 20))
    }
}
