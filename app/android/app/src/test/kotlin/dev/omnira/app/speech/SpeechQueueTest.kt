package dev.omnira.app.speech

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class SpeechQueueTest {
    @Test
    fun mediaWindowPointsToRealNeighborsAndNeverExposesTheWholeChapter() {
        val text = "  First\n\n 🌿Second\nThird\u2028Fourth"
        val starts = listOf("First", "🌿Second", "Third", "Fourth").map { text.indexOf(it) }
        val queue = SpeechQueue(text)
        assertEquals(starts.take(2), queue.window.starts)
        assertEquals(0, queue.window.index)
        assertEquals(1, queue.window.currentParagraph)
        assertEquals(4, queue.window.totalParagraphs)
        assertTrue(queue.seek(true))
        assertEquals(starts.take(3), queue.window.starts)
        assertEquals(1, queue.window.index)
        assertEquals(2, queue.window.currentParagraph)
        assertEquals(4, queue.window.totalParagraphs)
        val part = queue.begin()
        assertTrue(queue.markRange(part.id, 2))
        assertEquals(starts.take(3), queue.window.starts)
        assertTrue(queue.complete(part.id))
        assertEquals(starts.drop(1), queue.window.starts)
        assertEquals(1, queue.window.index)
        assertEquals(3, queue.window.currentParagraph)
        assertTrue(queue.seek(true))
        assertEquals(starts.takeLast(2), queue.window.starts)
        assertEquals(1, queue.window.index)
        assertEquals(4, queue.window.currentParagraph)
        assertFalse(queue.seek(true))
        assertTrue(queue.seek(false))
        assertEquals(starts.drop(1), queue.window.starts)
        assertEquals(3, queue.window.currentParagraph)
        assertEquals(listOf(0), SpeechQueue("Only one").window.starts)
        assertEquals(1, SpeechQueue("Only one").window.currentParagraph)
        assertEquals(1, SpeechQueue("Only one").window.totalParagraphs)
    }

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

    @Test
    fun paragraphNavigationInvalidatesCallbacksAndSkipsBlankLines() {
        val queue = SpeechQueue("First.\r\n\r\n   Second.\n Next.")
        val first = queue.begin()
        assertTrue(queue.canNext)
        assertFalse(queue.canPrevious)
        assertTrue(queue.seek(forward = true))
        assertFalse(queue.complete(first.id))
        assertEquals("Second.", queue.begin().text)
        assertTrue(queue.canPrevious)
        assertTrue(queue.seek(forward = true))
        assertFalse(queue.canNext)
        assertFalse(queue.seek(forward = true))
        assertEquals("Next.", queue.begin().text)
        assertTrue(queue.seek(forward = false))
        assertEquals("Second.", queue.begin().text)
    }

    @Test
    fun restoringBadOffsetsAndLateRangeCallbacksIsSafe() {
        val queue = SpeechQueue("A🌲BC", 2)
        val part = queue.begin()
        assertEquals("🌲BC", part.text)
        assertTrue(queue.markRange(part.id, 2))
        assertFalse(queue.markRange(part.id, 0))
        assertFalse(queue.markRange(part.id, 1))
        assertEquals(3, queue.offset)
        assertEquals("abc", SpeechQueue("abc", 31).begin().text)
    }

    @Test
    fun unicodeParagraphSeparatorsUseTheSameCursorAsReaderTaps() {
        val queue = SpeechQueue("One.\u2028\u2029 Two.\nThird")
        assertEquals("One.", queue.begin().text)
        assertTrue(queue.seek(true))
        assertEquals("Two.", queue.begin().text)
        assertTrue(queue.seek(false))
        assertEquals("One.", queue.begin().text)
    }
}
