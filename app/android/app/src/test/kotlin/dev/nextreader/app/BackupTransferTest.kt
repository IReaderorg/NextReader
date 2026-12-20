package dev.nextreader.app

import dev.nextreader.app.storage.BackupDocument
import dev.nextreader.app.storage.BackupTransfer
import dev.nextreader.app.storage.JvmBackupStage
import org.junit.Assert.*
import org.junit.Assume.assumeNoException
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.nio.file.FileSystemException
import java.nio.file.Files

class BackupTransferTest {
    @get:Rule val folder = TemporaryFolder()
    private val verified = { _: Long -> true }
    private val stage = ".nextreader-" + "7".repeat(32) + ".tmp"
    private val name = "NextReader-2026-12-17T230645851121.nrb"

    @Test fun onlyOwnedStagingNamesAndCompleteDocumentsAreAccepted() {
        assertTrue(BackupTransfer.valid(name, stage))
        assertFalse(BackupTransfer.valid("../$name", stage))
        assertFalse(BackupTransfer.valid(name,"../$stage"))
        assertFalse(BackupTransfer.valid("book.nrb",stage))
        val sink = ByteArrayOutputStream()
        var discarded = 0
        BackupTransfer.copy("abc".byteInputStream(),3, verified, {sink}) {discarded++}
        assertEquals("abc", sink.toString())
        assertEquals(0, discarded)
        assertThrows(IOException::class.java){
            BackupTransfer.copy("abc".byteInputStream(),4, verified, {ByteArrayOutputStream()}) {discarded++}
        }
        assertThrows(IOException::class.java){
            BackupTransfer.copy("abc".byteInputStream(),3, verified, {throw IOException()}) {discarded++}
        }
        assertEquals(2, discarded)
    }

    @Test fun invalidSizesNeverOpenOrDeleteAProviderDocument() {
        for (invalid in listOf(0L, 128L * 1024 * 1024 + 1)) {
            var opened = false
            var deleted = false
            assertThrows(IllegalArgumentException::class.java) {
                BackupTransfer.copy("abc".byteInputStream(), invalid, verified, {
                    opened = true
                    ByteArrayOutputStream()
                }) { deleted = true }
            }
            assertFalse(opened)
            assertFalse(deleted)
        }
    }

    @Test fun onlyAnIdentifiedEmptyNewDocumentCanBeOpened() {
        for (row in listOf(
            null, BackupDocument("other", name, true, 0),
            BackupDocument("id", "other", true, 0),
            BackupDocument("id", name, false, 0),
            BackupDocument("id", name, true, null),
            BackupDocument("id", name, true, -1),
            BackupDocument("id", name, true, 1),
        )) {
            val source = "abc".byteInputStream()
            assertThrows(IllegalArgumentException::class.java) {
                BackupTransfer.copy(
                    source, 3, { row?.matches("id", name, it) == true },
                    { error("Opened an unverified document") }, { fail() },
                )
            }
            assertEquals(3, source.available())
        }
    }

    @Test fun successfulCloseConfirmsOnlyTheSameCompleteDocument() {
        val initial = BackupDocument("id", name, true, 0)
        val complete = BackupDocument("id", name, true, 3)
        for (finalRow in listOf(
            complete, initial, null, BackupDocument("id", name, true, null),
            BackupDocument("id", name, true, 2), BackupDocument("id", name, true, 4),
            BackupDocument("other", name, true, 3), BackupDocument("id", "other", true, 3),
            BackupDocument("id", name, false, 3),
        )) {
            var closed = false
            var opens = 0
            val checks = mutableListOf<Long>()
            val output = object : ByteArrayOutputStream() {
                override fun close() { closed = true }
            }
            val copy = {
                BackupTransfer.copy(
                    "abc".byteInputStream(), 3,
                    { bytes ->
                        checks.add(bytes)
                        val row = if (closed) finalRow else initial
                        row?.matches("id", name, bytes) == true
                    },
                    { opens++; output }, { fail("Never discard after delivery") },
                )
            }
            if (finalRow === complete) copy()
            else {
                val notice = assertThrows(IOException::class.java) { copy() }
                assertEquals("backup.unconfirmed", notice.message)
            }
            assertEquals(1, opens)
            assertTrue(closed)
            assertEquals(listOf(0L, 3L), checks)
            assertEquals("abc", output.toString())
        }
    }

    @Test fun anUncertainFlushCloseOrQueryNeverDeletesOrRetriesTheDeliveredBytes() {
        for (phase in listOf("flush", "close", "query")) {
            val failure = IOException("provider")
            var closed = false
            var opens = 0
            val output = object : ByteArrayOutputStream() {
                override fun flush() {
                    if (phase == "flush") throw failure
                }
                override fun close() {
                    closed = true
                    if (phase == "close") throw failure
                }
            }
            val notice = assertThrows(IOException::class.java) {
                BackupTransfer.copy(
                    "abc".byteInputStream(), 3,
                    { bytes ->
                        if (phase == "query" && bytes > 0) throw failure
                        true
                    },
                    { opens++; output }, { fail("Never delete an uncertain delivery") },
                )
            }
            assertEquals("backup.unconfirmed", notice.message)
            assertSame(failure, notice.cause)
            assertEquals(1, opens)
            assertTrue(closed)
            assertEquals("abc", output.toString())
        }
    }

    @Test fun aFailedWriteOnlyDiscardsTheMatchingPartialDocument() {
        val initial = BackupDocument("id", name, true, 0)
        val ours = BackupDocument("id", name, true, 3)
        for (afterFailure in listOf(
            ours, null, initial, BackupDocument("other", name, true, 3),
            BackupDocument("id", "other", true, 3), BackupDocument("id", name, true, 4),
        )) {
            var deleted = false
            var current: BackupDocument? = initial
            val output = ByteArrayOutputStream()
            assertThrows(IOException::class.java) {
                BackupTransfer.copy(
                    "abc".byteInputStream(), 4, { current?.matches("id", name, it) == true },
                    { current = afterFailure; output }, { deleted = true },
                )
            }
            assertEquals("abc", output.toString())
            assertEquals(afterFailure === ours, deleted)
        }
    }

    @Test fun aGrowingSourceCannotWritePastTheDeclaredLength() {
        val source = "abcdef".byteInputStream()
        val sink = ByteArrayOutputStream()
        var discarded = false
        assertThrows(IOException::class.java) {
            BackupTransfer.copy(source, 3, verified, { sink }) { discarded = true }
        }
        assertEquals("abc", sink.toString())
        assertEquals(2, source.available()) // one byte checked for growth
        assertTrue(discarded)
    }

    @Test fun theWorkerReleasesTheStageWithoutAFlutterCallback() {
        val file = folder.newFile(stage)
        val other = folder.newFile("unrelated")
        val bytes = ByteArray(70_000) { it.toByte() }
        file.writeBytes(bytes)
        val sink = ByteArrayOutputStream()
        BackupTransfer.useStaged(folder.root, name, stage, JvmBackupStage) { source, size ->
            assertEquals(bytes.size.toLong(), size)
            BackupTransfer.copy(source, size, verified, { sink }) { fail() }
        }
        assertArrayEquals(bytes, sink.toByteArray())
        assertFalse(file.exists())

        file.writeBytes(bytes)
        val revoked = SecurityException()
        val failure = assertThrows(SecurityException::class.java) {
            BackupTransfer.useStaged(folder.root, name, stage, JvmBackupStage) { _, _ -> throw revoked }
        }
        assertSame(revoked, failure)
        assertFalse(file.exists())
        assertTrue(other.isFile)
    }

    @Test fun invalidHandoffsNeverConsumeAnUnrelatedFile() {
        val cache = folder.newFolder("cache")
        val outside = folder.newFile(stage)
        val file = File(cache, stage).apply { writeText("archive") }
        for ((target, staging) in listOf(
            name to "../$stage", name to file.absolutePath, "../$name" to stage
        )) {
            assertThrows(IllegalArgumentException::class.java) {
                BackupTransfer.useStaged(cache, target, staging, JvmBackupStage) { _, _ -> fail() }
            }
        }
        assertTrue(outside.isFile)
        assertEquals("archive", file.readText())
        file.writeBytes(byteArrayOf())
        assertThrows(IllegalArgumentException::class.java) {
            BackupTransfer.useStaged(cache, name, stage, JvmBackupStage) { _, _ -> fail() }
        }
        assertFalse(file.exists())
    }

    @Test fun redirectedStagesAreNeitherReadNorDeleted() {
        val cache = folder.newFolder("cache")
        val outside = folder.newFile("private").apply { writeText("kept") }
        val link = File(cache, stage).toPath()
        try {
            Files.createSymbolicLink(link, outside.toPath())
        } catch (failure: FileSystemException) {
            if (File.separatorChar != '\\') throw failure
            // Some Windows test accounts lack symbolic link privileges.
            assumeNoException(failure)
        }
        assertThrows(IllegalArgumentException::class.java) {
            BackupTransfer.useStaged(cache, name, stage, JvmBackupStage) { _, _ -> fail() }
        }
        assertTrue(Files.isSymbolicLink(link))
        assertEquals("kept", outside.readText())
    }

    @Test fun aRedirectedCacheIsNeverAdoptedAsTheStagingDirectory() {
        val other = folder.newFolder("other")
        val outside = File(other, stage).apply { writeText("kept") }
        val link = File(folder.root, "cache").toPath()
        try {
            Files.createSymbolicLink(link, other.toPath())
        } catch (failure: FileSystemException) {
            if (File.separatorChar != '\\') throw failure
            assumeNoException(failure)
        }
        try {
            assertThrows(IllegalArgumentException::class.java) {
                BackupTransfer.useStaged(link.toFile(), name, stage, JvmBackupStage) { _, _ -> fail() }
            }
            assertTrue(Files.isSymbolicLink(link))
            assertEquals("kept", outside.readText())
        } finally {
            Files.deleteIfExists(link)
        }
    }
}
