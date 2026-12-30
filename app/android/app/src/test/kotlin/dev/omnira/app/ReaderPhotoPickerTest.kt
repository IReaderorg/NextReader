package dev.omnira.app

import org.junit.Assert.*
import dev.omnira.app.storage.JvmBackupStage
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.ByteArrayInputStream
import java.io.IOException
import java.io.InputStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executor
import java.util.concurrent.Executors
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.TimeUnit

class ReaderPhotoPickerTest {
    private class Queue : Executor {
        private val waiting = ArrayDeque<Runnable>()
        override fun execute(command: Runnable) { waiting.add(command) }
        fun drain() {
            while (waiting.isNotEmpty()) waiting.removeFirst().run()
        }
    }

    private val worker = Queue()
    private val main = Queue()
    private val replies = mutableListOf<Pair<Any?, String?>>()
    private var launches = 0
    @get:Rule val folder = TemporaryFolder()
    private val selections = mutableListOf<Boolean>()
    private val picker = ReaderPhotoPicker(worker, main, JvmBackupStage) {
        launches++
        selections.add(it)
    }
    private fun start() = picker.pick { bytes, error -> replies.add(bytes to error) }

    @Test fun replacedChooserCannotDeliverToTheNextDocumentOrBookRequest() {
        for (kind in listOf("document", "books", "folder")) {
            val old = ReaderDocumentResult<String>(kind)
            val fresh = ReaderDocumentResult<String>(kind)
            assertNotEquals(old.key, fresh.key)
            old.launch({ fail("Detached owner received a document") }) {}
            old.detach()
            val selected = mutableListOf<String>()
            fresh.launch({ selected.add(it) }) {}
            old.deliver("stale")
            assertTrue(selected.isEmpty())
            fresh.deliver("current")
            fresh.deliver("duplicate")
            assertEquals(listOf("current"), selected)
        }
    }

    @Test fun bothRecipientsAreDisarmedEvenWhenTheFirstUnregisterFails() {
        val document = ReaderDocumentResult<String>("document")
        val books = ReaderDocumentResult<List<String>>("books")
        document.launch({ fail("Detached document") }) {}
        books.launch({ fail("Detached books") }) {}
        var releases = 0
        detachReaderPickers(
            document, books,
            {
                releases++
                books.deliver(listOf("stale"))
                throw IllegalStateException("detached")
            },
            {
                releases++
                document.deliver("stale")
                throw IllegalStateException("detached")
            },
        )
        assertEquals(2, releases)
    }

    @Test fun failedDocumentLaunchCanRetryAndChooserPausePreservesCancellation() {
        val result = ReaderDocumentResult<String?>("document")
        assertThrows(IllegalStateException::class.java) {
            result.launch({ fail("Failed launch retained its recipient") }) { error("no chooser") }
        }
        start()
        result.launch({ uri ->
            assertNull(uri)
            picker.cancel()
        }) { picker.pause() }
        assertTrue(replies.isEmpty())
        result.deliver(null)
        assertEquals(null to null, replies.single())
    }

    @Test fun chooserPauseIsExpectedAndDuplicateRequestsCannotStealTheResult() {
        start()
        picker.pause()
        start()
        assertEquals(1, launches)
        assertEquals("paper.busy", replies.single().second)
        var opens = 0
        picker.read({}) {
            opens++
            byteArrayOf(3, 5).inputStream()
        }
        picker.read({}) { error("Repeated result") }
        start()
        assertEquals(0, opens)
        assertEquals("paper.busy", replies.last().second)
        worker.drain()
        assertEquals(1, opens)
        assertEquals(2, replies.size)
        main.drain()
        assertArrayEquals(byteArrayOf(3, 5), replies.last().first as ByteArray)
        assertNull(replies.last().second)
        start()
        picker.cancel()
        picker.cancel()
        assertEquals(4, replies.size)
        assertEquals(null to null, replies.last())
    }

    @Test fun unknownLengthStopsAtTheFirstByteOverTheLimitAndClosesEveryStream() {
        val maximum = 4 * 1024 * 1024
        for (size in listOf(0, maximum, maximum + 4000)) {
            var consumed = 0
            var closed = false
            start()
            picker.read({}) {
                object : InputStream() {
                    override fun read(): Int = error("Use bounded chunks")
                    override fun read(bytes: ByteArray, offset: Int, length: Int): Int {
                        if (consumed == size) return -1
                        val n = minOf(length, size - consumed, 13001)
                        consumed += n
                        return n
                    }
                    override fun close() { closed = true }
                }
            }
            worker.drain()
            main.drain()
            assertTrue(closed)
            assertEquals(minOf(size, maximum + 1), consumed)
            val (bytes, issue) = replies.last()
            when (size) {
                0 -> assertEquals("paper.invalid", issue)
                maximum -> assertEquals(size, (bytes as ByteArray).size)
                else -> assertEquals("paper.limit", issue)
            }
        }
    }

    @Test fun interruptingAReadCancelsTheProviderAndDiscardsTheLateBytes() {
        var canceled = 0
        var opened = false
        start()
        picker.read({ canceled++ }) {
            opened = true
            ByteArrayInputStream(byteArrayOf(7))
        }
        picker.pause()
        picker.pause()
        worker.drain()
        main.drain()
        assertEquals(1, canceled)
        assertFalse(opened)
        assertEquals(null to null, replies.single())

        start()
        picker.read({}) { byteArrayOf(8).inputStream() }
        worker.drain()
        picker.close()
        worker.drain()
        main.drain()
        assertEquals(2, replies.size)
        assertEquals(null to null, replies.last())
        start()
        assertEquals("paper.unavailable", replies.last().second)
    }

    @Test fun providerAndLaunchFailuresHaveStableCodesAndNeverRevealPrivateInput() {
        start()
        picker.read({}) { throw IOException("private document") }
        worker.drain()
        main.drain()
        assertEquals(null to "paper.storage", replies.single())
        start()
        picker.cancel("invalid")
        assertEquals(null to "paper.invalid", replies.last())
        val broken = ReaderPhotoPicker(worker, main) { throw SecurityException("private") }
        broken.pick { bytes, error -> replies.add(bytes to error) }
        assertEquals(null to "paper.unavailable", replies.last())
        val rejected = ReaderPhotoPicker(Executor { throw RejectedExecutionException() }, main) {}
        rejected.pick { bytes, error -> replies.add(bytes to error) }
        rejected.read({}) { error("Worker unavailable") }
        assertEquals(null to "paper.unavailable", replies.last())
    }

    @Test fun aBlockedProviderIsCancelledAndClosedWithoutWaitingOnTheMainThread() {
        val executor = Executors.newFixedThreadPool(2)
        val completions = LinkedBlockingQueue<Runnable>()
        val entered = CountDownLatch(1)
        val closed = CountDownLatch(1)
        val cancelled = CountDownLatch(1)
        val request = ReaderPhotoPicker(executor, Executor { completions.add(it) }) {}
        try {
            request.pick { bytes, error -> replies.add(bytes to error) }
            request.read({ cancelled.countDown() }) {
                object : InputStream() {
                    override fun read(): Int {
                        entered.countDown()
                        closed.await()
                        return -1
                    }
                    override fun close() { closed.countDown() }
                }
            }
            assertTrue(entered.await(5, TimeUnit.SECONDS))
            request.pause()
            assertEquals(null to null, replies.single())
            assertTrue(cancelled.await(5, TimeUnit.SECONDS))
            assertTrue(closed.await(5, TimeUnit.SECONDS))
            requireNotNull(completions.poll(5, TimeUnit.SECONDS)).run()
            assertEquals(1, replies.size)
        } finally {
            closed.countDown()
            executor.shutdownNow()
        }
    }

    @Test fun closingDuringSelectionDropsTheResultWithoutOpeningTheDocument() {
        start()
        picker.close()
        picker.read({}) { error("Stale document") }
        worker.drain()
        main.drain()
        assertEquals(null to null, replies.single())
    }

    private fun backup() = picker.pick(backup = true) { path, issue -> replies.add(path to issue) }

    @Test fun oneReviewUsesOnePrivateSnapshotAndCannotDeleteAnotherSelection() {
        for ((name, suffix) in listOf(
            "next.NRB" to ".nrb", "old.pb.gz" to ".backup", "older.zip" to ".backup",
            "next.nrb.tmp" to ".backup", "private/path.nrb" to ".nrb",
        )) {
            assertEquals(suffix, ReaderPhotoPicker.reviewSuffix(name))
        }
        backup()
        picker.pause()
        start()
        assertEquals(listOf(true), selections)
        assertEquals("paper.busy", replies.single().second)
        val data = ByteArray(65_537) { it.toByte() }
        var snapshots = 0
        picker.read({}, { snapshots++; folder.newFile("snapshot.nrb") }) { data.inputStream() }
        assertEquals(0, snapshots)
        worker.drain()
        main.drain()
        val path = replies.last().first as String
        assertEquals(1, snapshots)
        val file = File(path)
        assertArrayEquals(data, file.readBytes())
        backup()
        assertEquals("restore.busy", replies.last().second)
        picker.release("another")
        worker.drain()
        assertTrue(file.exists())
        picker.release(path)
        worker.drain()
        assertFalse(file.exists())
        start()
        assertEquals(listOf(true, false), selections)
        picker.cancel()
        assertEquals(null to null, replies.last())
    }

    @Test fun onlyTheMatchingForegroundRestoreCanStopTheRead() {
        val id = "ab".repeat(16)
        picker.pickBackup(id) { file, error -> replies.add(file to error) }
        picker.read({}, { folder.newFile("input.backup") }) { error("Stopped before provider open") }
        picker.cancelBackup("cd".repeat(16))
        assertTrue(replies.isEmpty())
        picker.cancelBackup(id)
        worker.drain()
        main.drain()
        assertEquals(null to null, replies.single())
        assertTrue(folder.root.listFiles()!!.isEmpty())
    }

    @Test fun advertisedBackupSizesAreCheckedAsLongsBeforeCopyingAnyBytes() {
        for ((suffix, limitMiB) in listOf("backup" to 2048L, "nrb" to 128L)) {
            var closed = false
            backup()
            picker.read({}, { folder.newFile("input.$suffix") }, { limitMiB * 1024 * 1024 + 1 }) {
                object : InputStream() {
                    override fun read(): Int = throw AssertionError("Oversized provider was read")
                    override fun close() { closed = true }
                }
            }
            worker.drain()
            main.drain()
            assertTrue(closed)
            assertEquals(null to "restore.limit", replies.last())
            assertTrue(folder.root.listFiles()!!.isEmpty())
        }
    }

    @Test fun prematureEndOrGrowthCannotProduceAReviewedBackupAndAnExactRetrySucceeds() {
        val content = byteArrayOf(1, 2, 3)
        for (size in listOf(4L, 2L)) {
            backup()
            picker.read({}, { folder.newFile("input.nrb") }, { size }) { content.inputStream() }
            worker.drain()
            main.drain()
            assertEquals(null to "restore.storage", replies.last())
            assertTrue(folder.root.listFiles()!!.isEmpty())
        }
        backup()
        picker.read({}, { folder.newFile("input.nrb") }, { 3L }) { content.inputStream() }
        worker.drain()
        main.drain()
        val path = replies.last().first as String
        assertNull(replies.last().second)
        assertArrayEquals(content, File(path).readBytes())
        picker.release(path)
        worker.drain()
        assertTrue(folder.root.listFiles()!!.isEmpty())
    }

    @Test fun partialTextIsNotImportedAndDoesNotPoisonTheFollowingBook() {
        picker.pickBooks({}) { value, issue -> replies.add(value to issue) }
        picker.selectedBooks(2) { index ->
            picker.book!!.name = "item.txt"
            picker.read({}, { folder.newFile("book.upload") }, { 4L }) {
                ByteArray(if (index == 0) 2 else 4).inputStream()
            }
        }
        val token = (replies.single().first as Map<*, *>)["token"] as String
        picker.stageBook(token, 0) { value, issue -> replies.add(value to issue) }
        worker.drain()
        main.drain()
        assertEquals(null to "book.storage", replies.last())
        assertTrue(folder.root.listFiles()!!.isEmpty())
        picker.stageBook(token, 1) { value, issue -> replies.add(value to issue) }
        worker.drain()
        main.drain()
        val book = replies.last().first as Map<*, *>
        assertEquals("item.txt", book["name"])
        assertEquals(4L, File(book["path"] as String).length())
        picker.endBooks(token) { _, issue -> assertNull(issue) }
        worker.drain()
        main.drain()
        assertTrue(folder.root.listFiles()!!.isEmpty())
    }

    @Test fun cancellationWhileOpeningDoesNotQueryOrStageTheLateDocument() {
        val id = "ab".repeat(16)
        var closed = false
        picker.pickBackup(id) { path, issue -> replies.add(path to issue) }
        picker.read({}, { throw AssertionError("Cancelled selection staged") }) {
            picker.cancelBackup(id)
            object : ByteArrayInputStream(byteArrayOf(1)) {
                override fun close() { closed = true }
            }
        }
        worker.drain()
        main.drain()
        assertTrue(closed)
        assertEquals(null to null, replies.single())
        assertTrue(folder.root.listFiles()!!.isEmpty())
    }

    @Test fun backupOverflowStopsAtOneExtraByteAndRemovesThePartialSnapshot() {
        val maximum = 128 * 1024 * 1024
        var consumed = 0
        var closed = false
        backup()
        picker.read({}, { folder.newFile() }) {
            object : InputStream() {
                override fun read(): Int = error("Use chunks")
                override fun read(bytes: ByteArray, offset: Int, length: Int): Int {
                    val n = minOf(length, maximum + 4000 - consumed)
                    if (n == 0) return -1
                    consumed += n
                    return n
                }
                override fun close() { closed = true }
            }
        }
        worker.drain()
        main.drain()
        worker.drain()
        assertEquals(maximum + 1, consumed)
        assertTrue(closed)
        assertEquals(null to "restore.limit", replies.single())
        assertTrue(folder.root.listFiles()!!.isEmpty())
    }

    @Test fun cancellationFailureAndActivityTeardownRetireEveryOwnedSnapshot() {
        backup()
        picker.cancel()
        assertEquals(null to null, replies.last())
        backup()
        picker.read({}, { folder.newFile() }) { byteArrayOf().inputStream() }
        worker.drain()
        main.drain()
        worker.drain()
        assertEquals(null to "restore.invalid", replies.last())
        backup()
        picker.read({}, { folder.newFile() }) {
            object : ByteArrayInputStream(byteArrayOf(1)) {
                override fun close() { throw IOException("private") }
            }
        }
        worker.drain()
        main.drain()
        worker.drain()
        assertEquals(null to "restore.storage", replies.last())
        backup()
        picker.read({}, { folder.newFile() }) { byteArrayOf(2).inputStream() }
        worker.drain()
        picker.pause()
        main.drain()
        worker.drain()
        assertEquals(null to null, replies.last())
        assertTrue(folder.root.listFiles()!!.isEmpty())
        backup()
        picker.read({}, { folder.newFile() }) { byteArrayOf(3).inputStream() }
        worker.drain()
        main.drain()
        assertEquals(1,folder.root.listFiles()!!.size)
        picker.close()
        worker.drain()
        assertTrue(folder.root.listFiles()!!.isEmpty())
    }

    @Test fun replacedReviewIsNeverDiscardedByPathAlone() {
        backup()
        picker.read({}, { folder.newFile("active") }) { byteArrayOf(1).inputStream() }
        worker.drain()
        main.drain()
        val path = replies.single().first as String
        val file = File(path)
        val previous = File(folder.root, "moved")
        assertTrue(file.renameTo(previous))
        file.writeText("kept")
        picker.release(path)
        worker.drain()
        assertEquals("kept", file.readText())
        assertArrayEquals(byteArrayOf(1), previous.readBytes())
    }
}
