package dev.nextreader.app.extensions

import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.EOFException
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class WorkerBoundaryTest {
    @Test
    fun networkByteOrderAndUtf8ArePreserved() {
        val payload = "雪".encodeToByteArray()
        val bytes = ByteArrayOutputStream()
        Frames(ByteArrayInputStream(byteArrayOf()), bytes).write(payload)
        assertArrayEquals(byteArrayOf(0, 0, 0, 3) + payload, bytes.toByteArray())
        assertArrayEquals(payload, Frames(bytes.toByteArray().inputStream(), bytes).read())
    }

    @Test
    fun invalidLengthsAreRejectedBeforeAllocation() {
        for (length in listOf(-1, 0, Frames.MAX_FRAME + 1)) {
            val bytes = java.nio.ByteBuffer.allocate(4).putInt(length).array()
            assertThrows(IllegalArgumentException::class.java) {
                Frames(bytes.inputStream(), ByteArrayOutputStream()).read()
            }
        }
        assertThrows(EOFException::class.java) {
            Frames(byteArrayOf(0, 0, 0, 1).inputStream(), ByteArrayOutputStream()).read()
        }
        assertThrows(IllegalArgumentException::class.java) {
            Frames(byteArrayOf().inputStream(), ByteArrayOutputStream()).write(ByteArray(Frames.MAX_FRAME + 1))
        }
    }

    @Test
    fun onlyApprovedOriginsAndStrictlyIncreasingSerialsPass() {
        val budget = BrokerBudget(setOf(ORIGIN))
        val request = WorkerFetch(1, "$ORIGIN/search", "GET", mapOf("accept" to "text/html"), null, 1200, 100)
        for (bad in listOf(
            request.copy(url = "https://catalog.example.org.evil.com/"),
            request.copy(url = "https://catalog.example.org@evil.com/"),
            request.copy(url = "https://catalog.example.org:8080/"),
            request.copy(url = "http://catalog.example.org/"),
            request.copy(url = "https://127.0.0.1/"),
            request.copy(method = "DELETE"),
            request.copy(body = "no body for GET"),
            request.copy(headers = mapOf("authorization" to "forbidden")),
            request.copy(headers = mapOf("accept" to "a\r\nbad")),
            request.copy(maxBytes = 3 shl 20),
            request.copy(remainingMs = 99999),
            request.copy(serial = 2),
        )) {
            assertThrows(IllegalArgumentException::class.java) { budget.authorize(bad) }
        }
        budget.authorize(request)
        assertThrows(IllegalArgumentException::class.java) { budget.authorize(request) }
        assertThrows(IllegalArgumentException::class.java) { budget.accept(WorkerReply(302, emptyMap(), "")) }
        assertThrows(IllegalArgumentException::class.java) {
            budget.accept(WorkerReply(200, emptyMap(), "雪".repeat(34)))
        }
        budget.accept(WorkerReply(200, emptyMap(), "ok"))
        assertEquals(2, budget.transferred)
    }

    @Test
    fun workerIsNeverSharedAndCancellationRequiresTheOriginalOwner() {
        val owner = WorkerOwner()
        assertFalse(owner.acquire(123, 123, 11))
        assertTrue(owner.acquire(123, 456, 11))
        assertFalse(owner.acquire(123, 456, 12))
        assertFalse(owner.owns(123, 12))
        assertFalse(owner.owns(789, 11))
        assertTrue(owner.owns(123, 11))
    }

    private companion object {
        const val ORIGIN = "https://catalog.example.org"
    }
}
