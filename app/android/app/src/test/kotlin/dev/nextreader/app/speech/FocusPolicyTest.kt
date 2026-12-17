package dev.nextreader.app.speech

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class FocusPolicyTest {
    @Test
    fun onlyTransientInterruptionsPermitOneAutomaticResume() {
        val focus = FocusPolicy()
        focus.interrupt(transient = true, wasPlaying = true)
        assertTrue(focus.resumeOnGain())
        assertFalse(focus.resumeOnGain())

        focus.interrupt(transient = true, wasPlaying = true)
        focus.userPaused()
        assertFalse(focus.resumeOnGain())
        focus.interrupt(transient = true, wasPlaying = false)
        assertFalse(focus.resumeOnGain())
        focus.interrupt(transient = false, wasPlaying = true)
        assertFalse(focus.resumeOnGain())
    }
}
