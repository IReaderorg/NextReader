package dev.nextreader.app.storage

import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.IOException
import java.io.InputStream

/** Force changes between inspections without racing real filesystem calls. */
class BackupStageTest {
    @get:Rule val folder = TemporaryFolder()
    private val stage = ".nextreader-" + "7".repeat(32) + ".tmp"
    private val name = "NextReader-2026-12-17T230645851121.nrb"

    private class Files(size: Long = 3) : BackupStage {
        val expected = BackupStage.Entry(1L to 2L, size)
        var opened = expected
        var latest = expected
        var closed = false
        var detached = false
        var deny = false
        private var initial = true

        override fun inspect(file: File) = if (initial) expected else latest

        override fun open(
            file: File,
            consume: (input: InputStream, opened: BackupStage.Entry, detach: () -> Unit) -> Unit,
        ) {
            initial = false
            object : InputStream() {
                override fun read(): Int = error("Unexpected read")
                override fun close() { closed = true }
            }.use { input ->
                consume(input, opened) {
                    check(!closed && !detached)
                    if (deny) throw IOException()
                    detached = true
                }
            }
        }
    }

    @Test fun changingParentFileSizeOrDescriptorRefusesTransferAndCleanup() {
        for (replacement in listOf(
            BackupStage.Entry(7L to 2L, 3),
            BackupStage.Entry(1L to 8L, 3),
            BackupStage.Entry(1L to 2L, 4),
        )) {
            for (beforeOpen in listOf(true, false)) {
                val files = Files()
                if (beforeOpen) files.opened = replacement else files.latest = replacement
                assertThrows(IllegalArgumentException::class.java) {
                    BackupTransfer.useStaged(folder.root, name, stage, files) { _, _ -> fail() }
                }
                assertTrue(files.closed)
                assertFalse(files.detached)
            }
        }
    }

    @Test fun failedDetachClosesBeforeAnyProviderCanOpen() {
        val files = Files().apply { deny = true }
        assertThrows(IOException::class.java) {
            BackupTransfer.useStaged(folder.root, name, stage, files) { _, _ -> fail() }
        }
        assertTrue(files.closed)
        assertFalse(files.detached)
    }

    @Test fun discardWithoutAWriterDetachesAndClosesWithoutReading() {
        val files = Files()
        BackupTransfer.useStaged(folder.root, name, stage, files) { _, _ -> }
        assertTrue(files.detached)
        assertTrue(files.closed)
    }

    @Test fun invalidLengthConsumesOnlyTheVerifiedFileWithoutReadingIt() {
        for (invalid in listOf(0L, 128L * 1024 * 1024 + 1)) {
            val files = Files(invalid)
            assertThrows(IllegalArgumentException::class.java) {
                BackupTransfer.useStaged(folder.root, name, stage, files) { _, _ -> fail() }
            }
            assertTrue(files.closed)
            assertTrue(files.detached)
        }
    }

    @Test fun providerFailureCannotRemoveAReplacementAtTheOldName() {
        val files = Files()
        val failure = SecurityException()
        val result = assertThrows(SecurityException::class.java) {
            BackupTransfer.useStaged(folder.root, name, stage, files) { _, _ ->
                assertTrue(files.detached)
                assertFalse(files.closed)
                files.latest = BackupStage.Entry(1L to 8L, 3)
                throw failure
            }
        }
        assertSame(failure, result)
        assertTrue(files.closed)
        assertNotEquals(files.expected, files.latest)
    }
}
