package dev.nextreader.app.storage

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
        val row = BackupRow(89L, "app", "Download/NextReader Backups/", pending.name, true)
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
