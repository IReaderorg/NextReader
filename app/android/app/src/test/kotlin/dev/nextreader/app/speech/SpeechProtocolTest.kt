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

    @Test
    fun networkVoicesRequireExplicitApprovalForThatEngineAndVoice() {
        val remote = DeviceVoice("cloud", "en-US", "English", true)
        val local = DeviceVoice("local", "en-US", "English", false)
        val unavailable = local.copy(id = "install", installed = false)
        val voices = listOf(remote, unavailable, local)
        assertEquals(local, SpeechOptions().selectVoice(voices, "cloud"))
        assertEquals(null, SpeechOptions().selectVoice(listOf(remote, unavailable), "cloud"))
        val choice = SpeechOptions().update(mapOf("engine" to "test.engine", "voice" to "cloud", "online" to true))
        assertEquals(remote, choice.selectVoice(voices, "local"))
        assertEquals(null, choice.update(mapOf("voice" to "changed")).selectVoice(voices, "local"))
        assertEquals(false, choice.update(mapOf("engine" to "other.engine")).online)
        assertEquals("", choice.update(mapOf("engine" to "other.engine")).voice)
        assertEquals(true, choice.update(mapOf("rate" to 1.2)).online)
        assertThrows(IllegalArgumentException::class.java) {
            SpeechOptions().update(mapOf("online" to true, "voice" to "cloud"))
        }
    }

    @Test
    fun initialOffsetIsOptionalAndMustPointToAReadablePosition() {
        val args = mapOf("id" to "chapter", "title" to "One", "text" to "🌸 First.\nSecond. ")
        assertEquals(10, Chapter.from(args + ("offset" to 10)).offset)
        for (offset in listOf(-1, 1, 17, 99, "5", 0.5, true)) {
            assertThrows(IllegalArgumentException::class.java) { Chapter.from(args + ("offset" to offset)) }
        }
    }
}
