package dev.nextreader.app.extensions

import java.io.IOException
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class WorkerServiceTest {
    @Test
    fun isolationCheckRequiresAppOwnerAndDistinctChildUid() {
        assertFalse(isIsolatedCaller(1, 1, 1, true))
        assertFalse(isIsolatedCaller(1, 2, 3, true))
        assertFalse(isIsolatedCaller(1, 1, 2, false))
        assertTrue(isIsolatedCaller(1, 1, 2, true))
        assertTrue(isIsolatedCaller(1, 1, 2, null))
    }

    @Test
    fun workerMustAlwaysUseSeparateProcessAndPrivateManifestDeclaration() {
        assertFalse(canBindWorker(enabled = true, exported = true, isolated = true, separateProcess = true))
        assertFalse(canBindWorker(enabled = true, exported = false, isolated = false, separateProcess = true))
        assertFalse(canBindWorker(enabled = true, exported = false, isolated = true, separateProcess = false))
        assertFalse(canBindWorker(enabled = false, exported = false, isolated = true, separateProcess = true))
        assertTrue(canBindWorker(enabled = true, exported = false, isolated = true, separateProcess = true))
    }

    @Test
    fun onlyFirstReplyWinsAndLateCallbacksAreIgnored() {
        val reply = PendingReply<String>()
        assertTrue(reply.complete("first"))
        assertFalse(reply.complete("second"))
        assertEquals("first", reply.await(2))
        val expired = PendingReply<String>()
        assertThrows(TimeoutException::class.java) { expired.await(1) }
        assertFalse(expired.complete("late"))
        val cancelled = PendingReply<String>()
        cancelled.cancel()
        assertFalse(cancelled.complete("late"))
        assertThrows(IOException::class.java) { cancelled.await(TimeUnit.SECONDS.toMillis(1)) }
    }
}
