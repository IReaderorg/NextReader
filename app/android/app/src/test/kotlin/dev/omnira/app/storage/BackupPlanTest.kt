package dev.omnira.app.storage

import android.content.Intent
import org.junit.Assert.*
import org.junit.Test
import java.util.UUID
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

class BackupPlanTest {
    private val job = UUID.randomUUID()
    private val device = BackupLibrary(12L, 3L, 1024L)
    private val input = mapOf(
        "consent" to true, "destination" to "primaryDownloadsV1",
        "hours" to 24, "maximum" to 2, "covers" to false,
    )
    private val plan = BackupPlan.create(job, device, input)

    @Test fun temporarySelectionCannotAddPersistentAccessAndRetryTakesOnlyMissingFlags() {
        val temporary = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
        val durable = temporary or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION
        for (held in 0..3) {
            val key = "temporary-$held"
            val first = PendingFolderGrant(key)
            val taken = mutableListOf<Int>()
            val released = mutableListOf<Int>()
            fun select(grant: PendingFolderGrant, flags: Int) = grant.persist(
                missing = { BackupFolders.missingAccess(held, flags) },
                take = { if (it != 0) taken.add(it) },
                release = { released.add(it) },
            )
            if (held == temporary) select(first, temporary)
            else assertThrows(IllegalArgumentException::class.java) { select(first, temporary) }
            first.cancel()
            assertTrue(taken.isEmpty())
            assertTrue(released.isEmpty())

            val next = PendingFolderGrant(key)
            select(next, durable)
            next.cancel()
            val missing = temporary and held.inv()
            val expected = if (missing == 0) emptyList() else listOf(missing)
            assertEquals(expected, taken)
            assertEquals(expected, released)
        }
    }

    @Test fun retiringPickerReleasesOnlyItsNewAccessBeforeAnotherOwnerCanClaimTheTree() {
        val first = PendingFolderGrant("tree")
        val second = PendingFolderGrant("tree")
        var held = 1 // Existing read-only permission.
        fun persist(grant: PendingFolderGrant) = grant.persist(
            missing = { 3 and held.inv() },
            take = { held = 3 },
            release = { bits ->
                held = held and bits.inv()
            },
        )
        persist(first)
        assertThrows(IllegalStateException::class.java) { persist(second) }
        first.cancel()
        assertEquals(1, held)
        persist(second)
        second.commit()
        first.cancel()
        assertEquals(3, held)
    }

    @Test fun failedTreeValidationDoesNotRevokeAnExistingGrant() {
        for (prior in 0..3) {
            val grant = PendingFolderGrant("test-$prior")
            var held = prior
            assertThrows(IllegalStateException::class.java) {
                grant.persist({ 3 and held.inv() }, { held = 3; error("verification") }) {
                    held = held and it.inv()
                }
            }
            grant.cancel()
            assertEquals(prior, held)
        }
    }

    @Test fun failedFolderDeliveryRetainsOwnershipUntilOnlyTheNewFlagsAreReleased() {
        val grant = PendingFolderGrant("delivery")
        val retry = PendingFolderGrant("delivery")
        var held = 1
        var queued: Runnable? = null
        grant.persist({ 2 }, { held = 3 }, { held = held and it.inv() })
        grant.deliver({ queued = it }) { error("activity detached") }
        assertEquals(3, held)
        assertThrows(IllegalStateException::class.java) { retry.persist({ 0 }, {}, {}) }
        checkNotNull(queued).run()
        assertEquals(1, held)

        retry.persist({ 2 }, { held = 3 }, { held = held and it.inv() })
        var delivered = 0
        retry.deliver({ throw AssertionError("unexpected release") }) { delivered++ }
        checkNotNull(queued).run()
        retry.cancel()
        assertEquals(1, delivered)
        assertEquals(3, held)
    }

    @Test fun queuedReleaseReadsOnlyTheCurrentPermissionsOnce() {
        for (mask in 0..3) {
            var reads = 0
            val released = mutableListOf<Int>()
            val grant = PendingFolderGrant("mask-$mask")
            val revoke = checkNotNull(grant.reserveRelease({ reads++; mask }) { released.add(it) })
            assertEquals(0, reads)
            revoke()
            revoke()
            assertEquals(1, reads)
            if (mask == 0) assertTrue(released.isEmpty()) else assertEquals(listOf(mask), released)
        }
    }

    @Test fun queuedReleaseOwnsTheTreeUntilItRunsEvenAfterItsActivityCloses() {
        var held = true
        val revoke = checkNotNull(PendingFolderGrant("queued").reserveRelease({ 3 }) { held = false })
        val retry = PendingFolderGrant("queued")
        assertThrows(IllegalStateException::class.java) { retry.persist({ 0 }, {}, {}) }
        retry.cancel()
        assertTrue(held)
        revoke()
        assertFalse(held)
        retry.persist({ 3 }, { held = true }, {})
        retry.commit()
        revoke()
        assertTrue(held)
    }

    @Test fun failedReleaseDoesNotBlockReselectingTheTree() {
        val revoke = checkNotNull(PendingFolderGrant("failed").reserveRelease({ 2 }) { error("revoked") })
        assertThrows(IllegalStateException::class.java) { revoke() }
        var released = 0
        val retry = checkNotNull(PendingFolderGrant("failed").reserveRelease({ 2 }) { released = it })
        retry()
        assertEquals(2, released)
        val next = PendingFolderGrant("failed")
        next.persist({ 3 }, {}, {})
        next.commit()
    }

    @Test fun manualStopPreservesLibraryUpdatesWhileLockAndRestoreWithdrawBothGrants() {
        val stopped = mutableListOf<String>()
        fun stop(method: String) = stopScheduledWork(
            method,
            disableLibrary = { stopped += "updates" },
            revokeBackups = { stopped += "backups" },
        )
        stop("stopBackups")
        assertEquals(listOf("backups"), stopped)
        stopped.clear()
        stop("revokeBackups")
        assertEquals(listOf("updates", "backups"), stopped)
    }

    @Test fun combinedWithdrawalAttemptsBothGrantsAndPropagatesFailures() {
        var backupsStopped = false
        assertThrows(IllegalStateException::class.java) {
            stopScheduledWork("revokeBackups", { error("updates") }, { backupsStopped = true })
        }
        assertTrue(backupsStopped)
        var updatesStopped = false
        assertThrows(IllegalStateException::class.java) {
            stopScheduledWork("revokeBackups", { updatesStopped = true }, { error("backups") })
        }
        assertTrue(updatesStopped)
    }

    @Test fun delayedApprovalsCannotOutliveTheirActivityOrOvertakeRevocation() {
        var open = true
        val detached = BackupApproval { open }
        open = false
        assertThrows(IllegalStateException::class.java) { detached.requireCurrent() }

        // Two activities may have separate executors. A slow folder copy
        // keeps the first approval queued while the second one revokes.
        val queued = BackupApproval { true }
        queued.requireCurrent()
        BackupApproval.invalidate()
        assertThrows(IllegalStateException::class.java) { queued.requireCurrent() }
        val fresh = BackupApproval { true }
        fresh.requireCurrent()
        assertThrows(IllegalStateException::class.java) { queued.requireCurrent() }
    }

    @Test fun backupApprovalCannotOutliveItsFinalPrivacyCheck() {
        var open = true
        val approval = BackupApproval { open }
        assertThrows(IllegalStateException::class.java) {
            approval.requireCurrent {
                open = false
                true
            }
        }
        val fresh = BackupApproval { true }
        assertThrows(IllegalStateException::class.java) { fresh.requireCurrent { false } }
        fresh.requireCurrent { true }
        assertThrows(IllegalStateException::class.java) {
            fresh.requireCurrent {
                BackupApproval.invalidate()
                true
            }
        }
    }

    @Test fun noApprovalCanBeInferredOrRedirected() {
        for (invalid in listOf(
            mapOf("autoBackupEnabled" to true), input - "consent", input - "covers",
            input + ("destination" to "other"), input + ("consent" to false),
            input + ("maximum" to 0), input + ("maximum" to 31),
            input + ("hours" to 5), input + ("hours" to 169),
        )) {
            assertThrows(IllegalArgumentException::class.java) {
                BackupPlan.create(job, device, invalid)
            }
        }
        assertTrue(plan.accepts(job, device))
        assertFalse(plan.accepts(UUID.randomUUID(), device))
        assertFalse(plan.accepts(job, device.copy(inode = 1025L)))
        assertFalse(plan.accepts(job, device.copy(device = 4L)))
        assertFalse(plan.accepts(job, device.copy(update = 13L)))
    }

    @Test fun interruptedCopiesRequireAnExactPendingRowAndNeverResumeByThemselves() {
        val token = UUID.randomUUID()
        val unbound = PendingBackup(0L, token)
        val interrupted = plan.copy(pending = unbound)
        assertFalse(interrupted.accepts(job, device))
        assertThrows(IllegalStateException::class.java) { interrupted.published(unbound) }
        val pending = PendingBackup(89L, token)
        val writing = plan.copy(pending = pending)
        assertFalse(writing.accepts(job, device))
        val row = BackupRow(89L, "app", "Download/Omnira Backups/", pending.name, true)
        assertTrue(pending.matches(row, "app"))
        assertFalse(unbound.matches(row.copy(id = 0L), "app"))
        assertFalse(pending.matches(row.copy(owner = "other"), "app"))
        assertFalse(pending.matches(row.copy(owner = null), "app"))
        assertFalse(pending.matches(row.copy(id = 90L), "app"))
        assertFalse(pending.matches(row.copy(name = "prior.nrb"), "app"))
        assertFalse(pending.matches(row.copy(folder = "Download/"), "app"))
        assertFalse(pending.matches(row.copy(pending = false), "app"))
        assertFalse(writing.interrupted().accepts(job, device))
        val one = writing.published(pending)
        assertTrue(one.accepts(job, device))
        assertEquals(1, one.saved)
        val other = PendingBackup(91L, UUID.randomUUID())
        assertThrows(IllegalStateException::class.java) { writing.published(other) }
        val full = one.copy(pending = other).published(other)
        assertFalse(full.accepts(job, device))
        assertEquals("full", full.status)
        assertEquals(2, full.saved)
    }

    @Test fun interruptionDuringReplacementInspectionKeepsTheOlderCopy() {
        val old = SavedBackup(PendingBackup(20L, UUID.randomUUID()), 10L, 3L, 1L, "a".repeat(64))
        val newest = SavedBackup(PendingBackup(21L, UUID.randomUUID()), 11L, 4L, 2L, "b".repeat(64))
        var allowed = true
        assertFalse(old.canRetireFor(newest, { checked ->
            assertEquals(newest, checked)
            allowed = false
            true
        }) { allowed })
        assertFalse(allowed)
        assertFalse(old.canRetireFor(newest, { false }) { true })
        for (same in listOf(
            newest.copy(row = newest.row.copy(id = old.row.id)),
            newest.copy(row = newest.row.copy(token = old.row.token)),
        )) {
            assertFalse(old.canRetireFor(same, { error("Same document") }) { true })
        }
        assertTrue(old.canRetireFor(newest, { it == newest }) { true })
    }

    @Test fun stopDuringTheLastSessionCheckCannotRetireAnOlderCopy() {
        val old = SavedBackup(PendingBackup(20L, UUID.randomUUID()), 10L, 3L, 1L, "a".repeat(64))
        val newest = SavedBackup(PendingBackup(21L, UUID.randomUUID()), 11L, 4L, 2L, "b".repeat(64))
        val session = WorkerSession()
        var running = true
        assertFalse(old.canRetireFor(newest, { it == newest }) {
            session.checkpoint({ running }) {
                running = false
                true
            }
        })
        assertFalse(session.checkpoint({ running }) { error("Stopped worker queried the profile") })
        assertFalse(session.checkpoint({ true }) { false })
        assertTrue(session.checkpoint({ true }) { true })
    }

    @Test fun interruptedCopiesStopBeforeTheNextChunkAndRejectWrongSizes() {
        val source = ByteArray(128 * 1024) { 42 }
        val received = java.io.ByteArrayOutputStream()
        assertThrows(java.io.IOException::class.java) {
            BackupTransfer.stream(source.inputStream(), source.size.toLong(), received) {
                received.size() == 0
            }
        }
        assertEquals(64 * 1024, received.size())
        for (size in listOf(source.size - 1L, source.size + 1L)) {
            assertThrows(java.io.IOException::class.java) {
                BackupTransfer.stream(source.inputStream(), size, java.io.ByteArrayOutputStream())
            }
        }
    }

    @Test fun truncatedCopiedAndEditedMarkersNeverAuthenticate() {
        fun sign(bytes: ByteArray, fixture: Byte = 1): ByteArray =
            Mac.getInstance("HmacSHA256").run {
                init(SecretKeySpec(ByteArray(32) { fixture }, "HmacSHA256"))
                doFinal(bytes)
            }
        val prior = plan.copy(pending = PendingBackup(12L, UUID.randomUUID()))
        val bytes = prior.encode { sign(it) }
        assertEquals(prior, BackupPlan.decode(bytes) { sign(it) })
        assertThrows(IllegalArgumentException::class.java) {
            BackupPlan.decode(bytes) { sign(it, 2) }
        }
        for (invalid in listOf(
            bytes.copyOf(8), bytes + 0.toByte(), ByteArray(4096),
            bytes.clone().apply { this[16] = (this[16].toInt() xor 1).toByte() },
        )) {
            assertThrows(IllegalArgumentException::class.java) {
                BackupPlan.decode(invalid) { sign(it) }
            }
        }
    }
}
