package dev.nextreader.app

import dev.nextreader.app.storage.BackupTransfer
import org.junit.Assert.*
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.io.IOException

class BackupTransferTest {
    @Test fun onlyOwnedStagingNamesAndCompleteDocumentsAreAccepted() {
        val stage = ".nextreader-" + "7".repeat(32) + ".tmp"
        val name = "NextReader-2026-12-17T230645851121.nrb"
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
}
