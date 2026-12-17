package dev.nextreader.app.speech

import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test

class SpeechProtocolTest {
    @Test
    fun chapterInputIsBoundedAndBlankMessagesFailBeforeStartingService() {
        val valid = mapOf("id" to "abc", "title" to "Dawn", "text" to "There was light.")
        assertEquals(Chapter("abc", "Dawn", "There was light."), Chapter.from(valid))
        for (invalid in listOf("", "  ", "x".repeat(2_000_001))) {
            assertThrows(IllegalArgumentException::class.java) {
                Chapter.from(valid + ("text" to invalid))
            }
        }
    }

    @Test
    fun partialControlsMergeAndRejectUnsafeValues() {
        val settings = SpeechOptions(voice = "A")
        assertEquals(SpeechOptions(1.5f, "A", 15), settings.update(mapOf("rate" to 1.5, "minutes" to 15)))
        assertThrows(IllegalArgumentException::class.java) { settings.update(mapOf("rate" to Double.NaN)) }
        assertThrows(IllegalArgumentException::class.java) { settings.update(mapOf("minutes" to -1)) }
    }

    @Test
    fun pitchIsPreservedAcrossSpeedChanges() {
        val options = SpeechOptions().update(mapOf("pitch" to 0.9))
        assertEquals(0.9f, options.update(mapOf("rate" to 1.3)).pitch)
        assertThrows(IllegalArgumentException::class.java) { options.update(mapOf("pitch" to 9)) }
    }
}
