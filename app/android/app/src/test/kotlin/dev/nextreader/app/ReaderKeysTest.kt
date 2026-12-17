package dev.nextreader.app

import org.junit.Assert.*
import org.junit.Test

class ReaderKeysTest {
    @Test fun onlyEnabledKeyPairsAreConsumedOnceUntilPause() {
        val events = mutableListOf<String>()
        val keys = ReaderKeys { events.add(it) }
        assertFalse(keys.press(true, 0))
        keys.enabled = true
        assertFalse(keys.release(true))
        assertFalse(keys.press(false, 1))
        assertTrue(keys.press(true, 0))
        assertTrue(keys.press(true, 1))
        assertTrue(keys.release(true))
        assertTrue(keys.press(false, 0))
        assertEquals(listOf("up", "down"), events)
        keys.enabled = false
        assertFalse(keys.release(false))
        assertFalse(keys.press(true, 0))
    }
}
