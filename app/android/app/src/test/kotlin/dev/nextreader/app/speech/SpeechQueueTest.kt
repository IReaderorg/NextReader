package dev.nextreader.app.speech

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class SpeechQueueTest {
    @Test
    fun staleCallbacksCannotAdvanceAReplayedOrStoppedUtterance() {
        val queue = SpeechQueue("One two.\nThird paragraph.")
        val first = queue.begin()
        assertEquals("One two.", first.text)
        assertTrue(queue.markRange(first.id, 4))
        queue.interrupt()
        assertFalse(queue.complete(first.id))

        val replay = queue.begin()
        assertEquals("two.", replay.text)
        assertFalse(queue.complete(first.id))
        assertTrue(queue.complete(replay.id))
        val last = queue.begin()
        assertEquals("Third paragraph.", last.text)
        assertTrue(queue.complete(last.id))
        assertTrue(queue.finished)
    }

    @Test
    fun longChaptersAreSplitWithoutBreakingSurrogatesOrRepeatedCallbacks() {
        val text = "t".repeat(319) + "🌲" + "z".repeat(4000)
        val queue = SpeechQueue(text)
        val spoken = StringBuilder()
        while (!queue.finished) {
            val part = queue.begin()
            assertTrue(part.text.length in 1..320)
            assertFalse(part.text.last().isHighSurrogate())
            spoken.append(part.text)
            assertTrue(queue.complete(part.id))
            assertFalse(queue.complete(part.id))
        }
        assertEquals(text, spoken.toString())
    }
}
