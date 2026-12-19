package dev.nextreader.app

import dev.nextreader.app.storage.BackupTransfer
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
    private val stage = ".nextreader-" + "7".repeat(32) + ".tmp"
    private val name = "NextReader-2026-12-17T230645851121.nrb"

    @Test fun onlyOwnedStagingNamesAndCompleteDocumentsAreAccepted() {
        assertTrue(BackupTransfer.valid(name, stage))
        assertFalse(BackupTransfer.valid("../$name", stage))
        assertFalse(BackupTransfer.valid(name,"../$stage"))
        assertFalse(BackupTransfer.valid("book.nrb",stage))
        val sink = ByteArrayOutputStream()
        var discarded = 0
        BackupTransfer.copy("abc".byteInputStream(),3, {sink}) {discarded++}
        assertEquals("abc", sink.toString())
        assertEquals(0, discarded)
        assertThrows(IOException::class.java){
            BackupTransfer.copy("abc".byteInputStream(),4, {ByteArrayOutputStream()}) {discarded++}
        }
        assertThrows(IOException::class.java){
            BackupTransfer.copy("abc".byteInputStream(),3, {throw IOException()}) {discarded++}
        }
        assertEquals(2, discarded)
    }

    @Test fun aGrowingSourceCannotWritePastTheDeclaredLength() {
        val source = "abcdef".byteInputStream()
        val sink = ByteArrayOutputStream()
        var discarded = false
        assertThrows(IOException::class.java) {
            BackupTransfer.copy(source, 3, { sink }) { discarded = true }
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
        BackupTransfer.useStaged(folder.root, name, stage) { source, size ->
            assertEquals(bytes.size.toLong(), size)
            BackupTransfer.copy(source, size, { sink }) { fail() }
        }
        assertArrayEquals(bytes, sink.toByteArray())
        assertFalse(file.exists())

        file.writeBytes(bytes)
        val revoked = SecurityException()
        val failure = assertThrows(SecurityException::class.java) {
            BackupTransfer.useStaged(folder.root, name, stage) { _, _ -> throw revoked }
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
                BackupTransfer.useStaged(cache, target, staging) { _, _ -> fail() }
            }
        }
        assertTrue(outside.isFile)
        assertEquals("archive", file.readText())
        file.writeBytes(byteArrayOf())
        assertThrows(IllegalArgumentException::class.java) {
            BackupTransfer.useStaged(cache, name, stage) { _, _ -> fail() }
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
            BackupTransfer.useStaged(cache, name, stage) { _, _ -> fail() }
        }
        assertTrue(Files.isSymbolicLink(link))
        assertEquals("kept", outside.readText())
    }
}
