package dev.nextreader.app.speech

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class PlaybackSessionTest {
    private val chapter = Chapter("a", "Morning", "One sentence.\nNext line.")

    @Test
    fun playbackCanPauseWhileEngineIsInitializingAndFinishOnce() {
        val playback = PlaybackSession(chapter)
        assertEquals("preparing", playback.phase)
        playback.pause()
        playback.ready = true
        assertNull(playback.next())
        assertEquals("paused", playback.phase)
        playback.resume()
        val first = requireNotNull(playback.next())
        assertEquals("speaking", playback.phase)
        assertTrue(playback.complete(first.id))
        assertFalse(playback.complete(first.id))
        assertEquals("Next line.", playback.next()?.text)
        assertTrue(playback.progress > 0)
        playback.pause()
        assertFalse(playback.complete(first.id))
    }

    @Test
    fun repeatedPlayDoesNotQueueTwiceAndSnapshotDoesNotExposeText() {
        val playback = PlaybackSession(chapter)
        playback.ready = true
        val first = requireNotNull(playback.next())
        assertNull(playback.next())
        assertFalse(playback.snapshot().containsKey("text"))
        assertEquals("Morning", playback.snapshot()["title"])
        assertTrue(playback.complete(first.id))
        val second = requireNotNull(playback.next())
        assertTrue(playback.complete(second.id))
        assertNull(playback.next())
        assertEquals("idle",playback.phase)
        assertEquals(1.0,playback.progress,0.001)
    }
}
