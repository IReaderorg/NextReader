package dev.nextreader.app.storage

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class QuietHoursTest {
    @Test
    fun overnightIncludesStartAndExcludesEnd() {
        val start = 22 * 60 + 15
        val end = 8 * 60 + 30
        assertFalse(quietAt(start, end, start - 1))
        assertTrue(quietAt(start, end, start))
        assertTrue(quietAt(start, end, 1439))
        assertTrue(quietAt(start, end, 0))
        assertTrue(quietAt(start, end, end - 1))
        assertFalse(quietAt(start, end, end))
    }

    @Test
    fun daytimeAndAllDayWindows() {
        assertFalse(quietAt(600, 615, 599))
        assertTrue(quietAt(600, 615, 600))
        assertTrue(quietAt(600, 615, 614))
        assertFalse(quietAt(600, 615, 615))
        assertTrue(quietAt(0, 0, 0))
        assertTrue(quietAt(720, 720, 1439))
    }
}
