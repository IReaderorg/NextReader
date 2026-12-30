package dev.omnira.app.storage

import androidx.work.ExistingWorkPolicy
import dev.omnira.app.launchNotificationPermission
import dev.omnira.app.storage.NativeDownloads.Notice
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
    fun libraryApprovalCannotCrossAPrivateModeRoundTrip() {
        val plan = LibraryPlan(42L, 6, true, false, 0, false, false, true)
        val approved = plan.options() + mapOf("approved" to true, "fingerprint" to "42")
        val original = WorkerSession()
        val review = LibraryReview(plan, 2, original)
        assertTrue(review.accepts(approved) { it === original })
        assertFalse(review.accepts(approved - "approved") { true })
        assertFalse(review.accepts(approved + ("fingerprint" to "43")) { true })
        assertFalse(review.accepts(approved + ("wifiOnly" to false)) { true })

        // The device is public again, but the prior session is no longer eligible.
        val current = WorkerSession()
        assertFalse(review.accepts(approved) { it === current })
        assertTrue(LibraryReview(plan, 2, current).accepts(approved) { it === current })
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
    fun stoppedOrReplacedOwnerCannotCompleteAnExplicitRetry() {
        val callbacks = mutableListOf<(Boolean) -> Unit>()
        val replies = mutableListOf<Boolean>()
        var released = 0
        var reads = 0
        fun owner() = NotificationPrompts({ deliver ->
            callbacks.add(deliver)
            val release: () -> Unit = { released++ }
            release
        }) {
            reads++
            true
        }
        fun ask(owner: NotificationPrompts) {
            checkNotNull(owner.begin(library = true) { value, error ->
                assertNull(error)
                replies.add(value)
            }).prompt()
        }

        val first = owner()
        ask(first)
        first.cancel()
        first.cancel()
        ask(first)
        callbacks[0](true)
        assertEquals(listOf(false), replies)
        assertEquals(1, released)
        first.cancel()
        val replacement = owner()
        ask(replacement)
        callbacks[1](true)
        assertEquals(listOf(false, false), replies)
        assertEquals(0, reads)
        callbacks[2](true)
        assertEquals(listOf(false, false, true), replies)
        assertEquals(1, reads)
        assertEquals(3, released)
    }

    @Test
    fun failedLaunchAndDenialReleaseTheSlotWithoutAssumingPermission() {
        val replies = mutableListOf<Boolean>()
        var attempts = 0
        var released = 0
        lateinit var deliver: (Boolean) -> Unit
        val prompts = NotificationPrompts({ callback ->
            attempts++
            if (attempts == 1) throw IllegalStateException("covered")
            deliver = callback
            val release: () -> Unit = { released++ }
            release
        }) { true }
        fun request() = checkNotNull(prompts.begin(library = true) { value, error ->
            assertNull(error)
            replies.add(value)
        }).prompt()

        request()
        assertEquals(listOf(false), replies)
        request()
        val denied = deliver
        denied(false)
        assertEquals(listOf(false, false), replies)
        assertEquals(1, released)
        request()
        denied(true)
        assertEquals(2, replies.size)
        deliver(true)
        assertEquals(listOf(false, false, true), replies)
        assertEquals(2, released)
    }

    @Test
    fun notificationFailuresRetireTheReplyBeforePlatformCallbacksCanReenter() {
        val replies = mutableListOf<Pair<Boolean, String?>>()
        val callbacks = mutableListOf<(Boolean) -> Unit>()
        var releases = 0
        var reads = 0
        val prompts = NotificationPrompts({ deliver ->
            callbacks.add(deliver)
            val release: () -> Unit = {
                releases++
                deliver(true)
                if (releases == 2 || releases == 3) throw IllegalStateException("detached")
            }
            release
        }) {
            reads++
            if (reads == 1) throw SecurityException("unavailable")
            true
        }
        fun begin(library: Boolean = true) = checkNotNull(prompts.begin(library) { value, error ->
            replies.add(value to error)
        })

        begin().prompt()
        callbacks[0](true)
        begin().prompt()
        callbacks[0](true)
        callbacks[1](true)
        assertEquals(listOf(false to null, false to null), replies)
        assertEquals(1, reads)
        begin().prompt()
        prompts.cancel()
        callbacks[2](true)
        assertEquals(false to null, replies.last())
        begin().prompt()
        callbacks[3](true)
        assertEquals(true to null, replies.last())
        assertEquals(4, releases)
        assertEquals(2, reads)
        begin().finish(false, "downloads.storage")
        assertEquals(false to "downloads.storage", replies.last())
        assertEquals(5, replies.size)
    }

    @Test
    fun operationPermissionChecksItsOwnChannelAndSurvivesLibraryDisable() {
        var enabled = false
        val replies = mutableListOf<Boolean>()
        val callbacks = mutableListOf<(Boolean) -> Unit>()
        val prompts = NotificationPrompts({ deliver ->
            callbacks.add(deliver)
            val release: () -> Unit = {}
            release
        }) { error("unrelated download channel") }
        fun ask() = checkNotNull(prompts.operation({ enabled }) { value, error ->
            assertNull(error)
            replies.add(value)
        }).prompt()

        ask()
        callbacks.single()(true)
        assertEquals(listOf(false), replies)
        enabled = true
        ask()
        prompts.cancel(library = true)
        prompts.cancel(library = false)
        assertEquals(1, replies.size)
        callbacks.last()(true)
        ask()
        prompts.stop()
        callbacks.last()(true)
        assertEquals(listOf(false, true, false), replies)
    }

    @Test
    fun immediateResultStillReleasesOnceAndDistinguishesSavedPolicyFromPermission() {
        var released = 0
        val replies = mutableListOf<Boolean>()
        val prompts = NotificationPrompts({ deliver ->
            deliver(true)
            val release: () -> Unit = {
                released++
                throw IllegalStateException("detached")
            }
            release
        }) {
            fail("No authorization lookup after failed detach")
            true
        }
        for (library in listOf(true, false)) {
            checkNotNull(prompts.begin(library) { value, error ->
                assertNull(error)
                replies.add(value)
            }).prompt()
        }
        assertEquals(listOf(false, true), replies)
        assertEquals(2, released)
    }

    @Test
    fun stoppingRetiresOnlyThePromptAndPreservesTheActualDownloadSaveResult() {
        val replies = mutableListOf<Pair<Boolean, String?>>()
        val callbacks = mutableListOf<(Boolean) -> Unit>()
        var releases = 0
        val prompts = NotificationPrompts({ deliver ->
            callbacks.add(deliver)
            val release: () -> Unit = { releases++ }
            release
        }) { error("stopping never authorizes alerts") }
        fun begin(library: Boolean = false) = checkNotNull(prompts.begin(library) { value, error ->
            replies.add(value to error)
        })

        val queued = begin()
        prompts.stop()
        assertTrue(replies.isEmpty())
        queued.prompt()
        assertEquals(listOf(true to null), replies)
        assertTrue(callbacks.isEmpty())

        val failed = begin()
        prompts.stop()
        failed.finish(false, "downloads.storage")
        assertEquals(false to "downloads.storage", replies.last())

        begin().prompt()
        prompts.stop()
        assertEquals(true to null, replies.last())
        assertEquals(1, releases)
        begin(library = true).prompt()
        callbacks.first()(true)
        assertEquals(3, replies.size)
        prompts.stop()
        callbacks.last()(true)
        assertEquals(4, replies.size)
        assertEquals(false to null, replies.last())
        assertEquals(2, releases)
    }

    @Test
    fun disablingRetiresQueuedAndLaunchedPromptsButDenialKeepsTheSavedPolicy() {
        val replies = mutableListOf<Boolean>()
        val callbacks = mutableListOf<(Boolean) -> Unit>()
        val prompts = NotificationPrompts({ deliver ->
            callbacks.add(deliver)
            val release: () -> Unit = {}
            release
        }) { error("a download response is not a notification grant") }
        fun begin() = checkNotNull(prompts.begin(library = false) { value, error ->
            assertNull(error)
            replies.add(value)
        })

        val queued = begin()
        prompts.cancel(library = false)
        queued.prompt()
        assertTrue(callbacks.isEmpty())
        begin().prompt()
        prompts.cancel(library = false)
        callbacks.single()(true)
        assertEquals(listOf(false, false), replies)
        begin().prompt()
        callbacks.last()(false)
        assertEquals(listOf(false, false, true), replies)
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
    fun alertEditRetainsBackoffAndRecoversOnlyAfterRestoringItsOwnSchedule() {
        val current = DownloadPolicy.from(request, null) { 18 }
        val edited = current.copy(complete = true)
        val events = mutableListOf<String>()
        val failure = IllegalStateException("replacement failed")
        val caught = assertThrows(IllegalStateException::class.java) {
            edited.applyEdit(current, restore = { events.add("restore") }, recover = {
                events.add("recover")
                error("still unavailable")
            }) { replace ->
                assertFalse(replace)
                assertNull(edited.wakeMode(listOf(setOf(current.constraintTag))))
                events.add("withdraw")
                throw failure
            }
        }
        assertSame(failure, caught)
        assertEquals(listOf("withdraw", "restore", "recover"), events)
        events.clear()
        edited.applyEdit(current, { fail() }, { events.add("unexpected") }) { replace ->
            assertFalse(replace)
            assertEquals(ExistingWorkPolicy.APPEND_OR_REPLACE, edited.wakeMode(emptyList()))
        }
        assertTrue(events.isEmpty())
    }

    @Test
    fun failedApprovalConstraintOrStorageChangesNeverWakeTheOldSelection() {
        val current = DownloadPolicy.from(request, null) { 18 }
        var wakes = 0
        for (policy in listOf(
            current.copy(epoch = 0), current.copy(epoch = 19), current.copy(wifi = false),
            current.copy(charging = true), current.copy(battery = false),
        )) {
            var restored = false
            assertThrows(IllegalStateException::class.java) {
                policy.applyEdit(current, { restored = true }, { wakes++ }) { replace ->
                    assertTrue(replace)
                    error("scheduler unavailable")
                }
            }
            assertTrue(restored)
        }
        assertThrows(IllegalStateException::class.java) {
            current.copy(progress = false).applyEdit(current, { error("storage") }, { wakes++ }) {
                error("scheduler unavailable")
            }
        }
        assertEquals(0, wakes)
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
    fun downloadReceiverRejectsWrongPackageRunAndApprovalBeforeReservation() {
        val app = "dev.omnira.app.probe"
        for (command in Notice.entries) {
            val action = "$app.downloads.${command.key}.42"
            assertEquals(action, command.actionFor(app, 42))
            assertEquals(command, downloadTap(app, action, 42, 7))
            assertNull(downloadTap(app, action, 41, 7))
            assertNull(downloadTap(app, action, 42, 0))
            assertNull(downloadTap(app, action, 42, -1))
            assertNull(downloadTap("dev.omnira.app", action, 42, 7))
            assertNull(downloadTap(app, action + "0", 42, 7))
        }
        assertNull(downloadTap(app, "$app.downloads.pause.0", 0, 7))
        assertNull(downloadTap(app, "$app.downloads.resumeAll.42", 42, 7))
        assertNull(downloadTap(app, null, 42, 7))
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
    fun notificationResumeKeepsThePausedJobsAndButtonUntilSchedulingSucceeds() {
        val policy = DownloadPolicy.from(request, null) { 18 }
        val events = mutableListOf<String>()
        var fail = true
        fun resume() = policy.applyPausedAction(
            18, Notice.RESUME, posted = { true },
            schedule = {
                events.add("wake")
                if (fail) error("scheduler unavailable")
            },
            commit = { events.add("resume") },
            dismiss = { events.add("dismiss") },
        )
        assertThrows(IllegalStateException::class.java) { resume() }
        assertEquals(listOf("wake"), events)
        fail = false
        resume()
        assertEquals(listOf("wake", "wake", "resume", "dismiss"), events)
    }

    @Test
    fun pausedNotificationCanStillCancelAfterWakeSucceedsButResumeWriteFails() {
        val policy = DownloadPolicy.from(request, null) { 18 }
        var posted = true
        var wakes = 0
        val accepted = mutableListOf<Notice>()
        fun tap(command: Notice) = policy.applyPausedAction(
            18, command, posted = { posted },
            schedule = { wakes++ },
            commit = {
                if (command == Notice.RESUME) error("downloads.storage")
                accepted.add(command)
            },
            dismiss = { posted = false },
        )

        assertThrows(IllegalStateException::class.java) { tap(Notice.RESUME) }
        assertTrue(posted)
        assertEquals(1, wakes)
        assertTrue(accepted.isEmpty())
        tap(Notice.CANCEL_PAUSED)
        assertFalse(posted)
        tap(Notice.RESUME)
        assertEquals(listOf(Notice.CANCEL_PAUSED), accepted)
        assertEquals(1, wakes)
    }

    @Test
    fun pausedNotificationValidatesItsApprovalAndCancelNeverWakesTheWorker() {
        val policy = DownloadPolicy.from(request, null) { 18 }
        val events = mutableListOf<String>()
        fun tap(command: Notice, epoch: Long = 18, posted: Boolean = true) =
            policy.applyPausedAction(
                epoch, command, posted = { posted },
                schedule = { fail("unexpected wake") },
                commit = { events.add(command.key) },
                dismiss = { events.add("dismiss") },
            )
        tap(Notice.RESUME, epoch = 17)
        tap(Notice.RESUME, posted = false)
        tap(Notice.CANCEL)
        tap(Notice.PAUSE)
        assertTrue(events.isEmpty())
        tap(Notice.CANCEL_PAUSED)
        assertEquals(listOf(Notice.CANCEL_PAUSED.key, "dismiss"), events)
    }

    @Test
    fun coldPauseSurvivesAnUnreadableQueueAndRetriesOnlyForItsApproval() {
        val policy = DownloadPolicy.from(request, null) { 18 }
        var marker = 0L
        var pauses = 0
        fun recover(current: DownloadPolicy): Boolean = current.applyPause(
            requested = false,
            remembered = { marker },
            persist = {
                marker = it
                true
            },
            pending = { true },
            pause = { pauses++ },
        )

        assertThrows(IllegalStateException::class.java) {
            policy.applyPause(
                requested = true,
                remembered = { marker },
                persist = {
                    marker = it
                    true
                },
                pending = {
                    assertEquals(policy.epoch, marker)
                    error("downloads.migration")
                },
                pause = { pauses++ },
            )
        }
        assertEquals(policy.epoch, marker)
        assertFalse(recover(policy.copy(epoch = 19)))
        assertEquals(0, pauses)
        assertTrue(recover(policy))
        assertEquals(0L, marker)
        assertFalse(recover(policy))
        assertEquals(1, pauses)
    }

    @Test
    fun completedQueueRetiresColdPauseAndAStorageFailureStillTriesTheNativePause() {
        val policy = DownloadPolicy.from(request, null) { 18 }
        var marker = 0L
        var pauses = 0
        fun requestPause(pending: Boolean, save: Boolean) = policy.applyPause(
            requested = true,
            remembered = { marker },
            persist = { value ->
                if (!save && value != 0L) error("storage unavailable")
                marker = value
                true
            },
            pending = { pending },
            pause = { pauses++ },
        )
        assertFalse(requestPause(pending = false, save = true))
        assertEquals(0L, marker)
        assertEquals(0, pauses)
        assertTrue(requestPause(pending = true, save = false))
        assertEquals(1, pauses)
    }

    @Test
    fun passiveStartupRecoveryLeavesAnAlreadyReservedTapForAuthentication() {
        val runs = DownloadRuns()
        assertTrue(runs.reserveInterruptedPause(42))
        // The commands executor is still finishing startup, but onReceive
        // already reserved this action before its database command was queued.
        assertFalse(runs.retireInterruptedPause(preserveReservation = true))
        assertTrue(runs.pausing(42))
        assertFalse(runs.claim(43))
        assertFalse(runs.accepts(42))
        // A rejected tap does not leave the slot occupied or grant a pause.
        runs.finishPause(42)
        assertTrue(runs.retireInterruptedPause(preserveReservation = true))
        assertFalse(runs.reserveInterruptedPause(42))
        assertTrue(runs.claim(43))
        assertTrue(runs.accepts(43))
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
    fun lowBatteryGuardRequiresAnAvailableReadingOnSupportedDevices() {
        val policy = DownloadPolicy.from(request, null) { 18 }
        assertFalse(policy.allowsPower({ true }) { null })
        assertFalse(policy.allowsPower({ true }) { true })
        assertTrue(policy.allowsPower({ false }) { false })
        assertFalse(policy.copy(charging = true).allowsPower({ false }) { false })
        assertTrue(policy.copy(battery = false).allowsPower({ false }) {
            error("battery guard disabled")
        })
    }

    @Test
    fun aPauseOrRevocationDuringPostingRetractsTheLateNotification() {
        for (pause in listOf(false, true)) {
            val runs = DownloadRuns()
            assertTrue(runs.claim(42))
            var visible = false
            assertFalse(runs.postNotification(42, post = {
                if (pause) assertTrue(runs.requestPause(42))
                else assertEquals(42L, runs.withdraw())
                // The OS finishes posting after cancellation has already run.
                visible = true
            }, retract = {
                assertTrue(visible)
                visible = false
            }))
            assertFalse(visible)
            assertFalse(runs.claim(43))
            if (pause) runs.finishPause(42)
            runs.release(42)
            assertTrue(runs.claim(43))
            assertTrue(runs.postNotification(43, { visible = true }, { fail() }))
            assertFalse(runs.postNotification(42, { fail() }, { fail() }))
            assertTrue(visible)
        }
    }

    @Test
    fun refreshCompletionCannotOutliveItsWorkerOrOriginalPrivacySession() {
        val runs = DownloadRuns()
        assertTrue(runs.claim(42))
        var stopped = false
        var epoch = 1L
        val running = { !stopped && epoch == 1L }
        var visible = false
        for (stop in listOf(false, true)) {
            epoch = 1L
            stopped = false
            assertFalse(runs.postNotification(42, post = {
                visible = true
                // A stop or a private-mode round trip need not release the run slot.
                if (stop) stopped = true else epoch++
            }, retract = { visible = false }, running = running))
            assertTrue(runs.accepts(42))
            assertFalse(visible)
            assertFalse(runs.postNotification(42, { fail() }, { fail() }, running))
        }
    }

    @Test
    fun lateCleanupLeavesTheReplacementNotificationAlone() {
        val runs = DownloadRuns()
        assertTrue(runs.claim(42))
        assertFalse(runs.postNotification(42, post = {
            runs.release(42)
            assertTrue(runs.claim(43))
        }, retract = { fail() }))
        assertTrue(runs.accepts(43))
    }

    @Test
    fun progressDeliveryCannotGrantAStaleCheckpoint() {
        val policy = DownloadPolicy.from(request, null) { 18 }
        var ready = true
        var posts = 0
        assertFalse(policy.checkpoint({ ready }) {
            posts++
            // The active network can change before Android delivers onLost.
            ready = false
        })
        assertFalse(policy.checkpoint({ ready }) { posts++ })
        assertEquals(1, posts)
        ready = true
        assertTrue(policy.checkpoint({ ready }) { error("notification unavailable") })
        assertTrue(policy.copy(progress = false).checkpoint({ ready }) { posts++ })
        assertEquals(1, posts)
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
