package dev.nextreader.app

import org.junit.Assert.*
import org.junit.Test

class ReaderBrightnessTest {
    @Test fun onlyAVisibleWindowAcceptsBoundedValuesAndRestoresItsOriginalLevel() {
        var level = -1f
        val writes = mutableListOf<Float>()
        val reader = ReaderBrightness({ level }) {
            level = it
            writes.add(it)
        }
        assertTrue(reader.update(null))
        assertFalse(reader.update(25, active = false))
        assertFalse(reader.update(0, active = false))
        for (invalid in listOf(51, 100, -1)) {
            assertFalse(reader.update(invalid, active = true))
        }
        assertTrue(writes.isEmpty())
        assertTrue(reader.update(50, active = true))
        assertTrue(reader.update(10, active = true))
        assertTrue(reader.update(9, active = true))
        assertTrue(reader.update(0, active = true))
        assertTrue(reader.update(null))
        assertTrue(reader.update(null))
        assertEquals(listOf(.5f, .1f, .09f, 0f, -1f), writes)

        level = .65f
        assertTrue(reader.update(25, active = true))
        assertTrue(reader.update(null))
        assertEquals(.65f, level, 0f)
    }

    @Test fun anIgnoredOverrideDoesNotReportSuccess() {
        val reader = ReaderBrightness({ -1f }) {}
        assertFalse(reader.update(25, active = true))
        assertTrue(reader.update(null))
    }

    @Test fun aFailedWriteOrReleaseKeepsTheOriginalLevelForRecovery() {
        var level = -1f
        var reject = false
        val reader = ReaderBrightness({ level }) {
            if (reject) throw IllegalStateException()
            level = it
        }
        assertTrue(reader.update(30, active = true))
        reject = true
        assertFalse(reader.update(20, active = true))
        assertFalse(reader.update(null))
        reject = false
        assertTrue(reader.update(null))
        assertEquals(-1f, level, 0f)
    }
}
