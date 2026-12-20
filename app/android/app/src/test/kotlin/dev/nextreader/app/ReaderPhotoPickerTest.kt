package dev.nextreader.app

import org.junit.Assert.*
import org.junit.Test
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
    private val replies = mutableListOf<Pair<ByteArray?, String?>>()
    private var launches = 0
    private val picker = ReaderPhotoPicker(worker, main) { launches++ }
    private fun start() = picker.pick { bytes, error -> replies.add(bytes to error) }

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
        assertArrayEquals(byteArrayOf(3, 5), replies.last().first)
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
                maximum -> assertEquals(size, bytes!!.size)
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
        picker.cancel("paper.invalid")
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
}
