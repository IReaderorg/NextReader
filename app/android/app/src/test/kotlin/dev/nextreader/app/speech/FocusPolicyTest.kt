package dev.nextreader.app.speech

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class FocusPolicyTest {
    @Test
    fun repeatedPlayWhileFocusIsSuspendedWaitsForGainAndPauseCancelsIt() {
        val focus = FocusPolicy()
        assertTrue(focus.requestPlay())
        focus.interrupt(transient = true, wasPlaying = true)
        assertTrue(focus.pendingResume)
        assertFalse(focus.requestPlay())
        focus.interrupt(transient = true, wasPlaying = false)
        assertFalse(focus.requestPlay())
        assertTrue(focus.resumeOnGain())
        assertFalse(focus.resumeOnGain())
        assertTrue(focus.requestPlay())

        focus.interrupt(transient = true, wasPlaying = true)
        assertFalse(focus.requestPlay())
        focus.userPaused()
        assertFalse(focus.pendingResume)
        assertFalse(focus.resumeOnGain())
        assertTrue(focus.requestPlay())
        focus.interrupt(transient = true, wasPlaying = true)
        focus.interrupt(transient = false, wasPlaying = false)
        assertFalse(focus.resumeOnGain())
    }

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
