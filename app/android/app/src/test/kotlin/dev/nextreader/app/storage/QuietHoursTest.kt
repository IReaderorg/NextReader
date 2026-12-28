package dev.nextreader.app.storage

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class QuietHoursTest {
    @Test
    fun checkpointsReuseOnlyTheWindowAndPublicationAlwaysReadsAgain() {
        var revision = 1L
        var reads = 0
        val hours = intArrayOf(22 * 60, 8 * 60)
        val window = NotificationWindow({ revision }) {
            reads++
            hours
        }
        assertTrue(window.allows { 21 * 60 })
        hours[0] = 23 * 60
        assertFalse(window.allows { 22 * 60 })
        assertTrue(window.allows { 8 * 60 })
        assertEquals(1, reads)
        revision++
        assertTrue(window.allows { 22 * 60 })
        assertEquals(2, reads)
        hours[0] = 22 * 60
        assertFalse(window.allows(fresh = true) { 22 * 60 })
        assertEquals(3, reads)
    }

    @Test
    fun privateUnavailableAndChangingPoliciesSuppressAlerts() {
        var revision = 1L
        var hours: IntArray? = intArrayOf()
        val window = NotificationWindow({ revision }) {
            if (revision == 2L) revision++
            hours
        }
        assertTrue(window.allows { 720 })
        revision = 0L
        assertFalse(window.allows { 720 })
        revision = 2L
        assertFalse(window.allows { 720 })
        hours = null
        assertFalse(window.allows { 720 })
        // A temporary read error must not suppress the rest of the run.
        hours = intArrayOf()
        assertTrue(window.allows { 720 })
        revision++
        hours = intArrayOf(1440, 0)
        assertFalse(window.allows { 720 })
        revision++
        hours = intArrayOf()
        assertTrue(window.allows { 720 })
    }

    @Test
    fun notificationCannotSurviveAChangedPolicyOrQuietBoundaryWhilePosting() {
        val runs = DownloadRuns()
        assertTrue(runs.claim(31L))
        var revision = 1L
        var minute = 599
        var reads = 0
        val window = NotificationWindow({ revision }) {
            reads++
            intArrayOf(600, 615)
        }
        val permitted = { window.stillAllowed { minute } }
        assertFalse(permitted())
        for (changePolicy in listOf(true, false)) {
            assertTrue(window.allows(fresh = true) { minute })
            var visible = false
            assertFalse(runs.postNotification(31L, post = {
                visible = true
                if (changePolicy) revision++ else minute = 600
            }, retract = { visible = false }, running = permitted))
            assertFalse(visible)
            assertTrue(runs.accepts(31L))
        }
        assertEquals(2, reads)
    }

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
