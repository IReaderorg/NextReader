package dev.omnira.app.speech

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class PlaybackSessionTest {
    @Test
    fun stoppedDeliveryCannotConsumeTheSameChapterAfterRestart() {
        val starts = PlaybackStarts()
        lateinit var old: String
        starts.submit(chapter.copy(renderer = "a".repeat(32))) { old = it }
        assertEquals("a".repeat(32), starts.cancel()?.chapter?.renderer)
        assertNull(starts.take(old))

        lateinit var current: String
        starts.submit(chapter) { current = it }
        val paused = requireNotNull(starts.pending)
        paused.playWhenReady = false
        assertNull(starts.take(old))
        assertNull(starts.take(null))
        assertSame(paused, starts.pending)
        val delivered = requireNotNull(starts.take(current))
        assertSame(paused, delivered)
        assertNull(starts.take(current))
        assertNull(starts.pending)
        val session = delivered.open(null, ready = true, focus = FocusPolicy())
        assertNull(session.next())
        session.resume()
        assertEquals("One sentence.", session.next()?.text)
    }

    @Test
    fun onlyAcceptedReplacementsRetireEarlierStartCommands() {
        val starts = PlaybackStarts()
        lateinit var old: String
        starts.submit(chapter) { old = it }
        val original = requireNotNull(starts.pending)
        val next = Chapter("next", "Two", "More.")
        lateinit var rejected: String
        assertThrows(IllegalStateException::class.java) {
            starts.submit(next) {
                rejected = it
                error("Start rejected")
            }
        }
        assertNull(starts.take(rejected))
        assertSame(original, starts.pending)
        lateinit var replacement: String
        starts.submit(next) { replacement = it }
        assertNull(starts.take(old))
        assertEquals(next, starts.take(replacement)?.chapter)
    }

    @Test
    fun localSuccessorRequiresThePlayingScopedBookAndCanBeRevokedIndependently() {
        val first = chapter.copy(book = "a".repeat(64), slot = "b".repeat(64), mergeLimit = 72)
        val next = first.copy(id = "next", text = "Bonjour", slot = "c".repeat(64))
        val session = PlaybackSession(first)
        assertFalse(session.enqueueLocal(first.id, next))
        session.ready = true
        assertFalse(session.enqueueLocal("old", next))
        assertFalse(session.enqueueLocal(first.id, next.copy(book = "d".repeat(64))))
        assertFalse(session.enqueueLocal(first.id, next.copy(slot = "")))
        assertFalse(session.enqueueLocal(first.id, next.copy(renderer = "a".repeat(32))))
        session.pause()
        assertFalse(session.enqueueLocal(first.id, next))
        session.resume()
        assertTrue(session.enqueueLocal(first.id, next))
        assertFalse(session.enqueueLocal(first.id, next.copy(id = "other")))
        assertTrue(session.enqueueLocal(first.id, null))
        assertTrue(session.enqueueLocal(first.id, next.copy(mergeLimit = 0)))
        while (true) {
            val part = session.next() ?: break
            assertTrue(session.complete(part.id))
        }
        assertEquals(next.copy(localOnly = true), session.takeNextChapter())
        assertNull(session.takeNextChapter())
    }

    @Test
    fun clearingLocalSuccessorsDoesNotClearOrdinaryPlayback() {
        val session = PlaybackSession(chapter)
        session.ready = true
        val next = Chapter("next", "Two", "More.")
        session.enqueue(chapter.id, next)
        session.clearLocal()
        while (true) {
            val part = session.next() ?: break
            assertTrue(session.complete(part.id))
        }
        assertEquals(next, session.takeNextChapter())
    }

    @Test
    fun acceptedStartReportsChapterAndPauseWithoutProseOrRendererData() {
        val pending = PendingPlayback(chapter.copy(offset = 4, renderer = "a".repeat(32)))
        assertEquals(
            mapOf("id" to "a", "title" to "Morning", "offset" to 4, "phase" to "preparing"),
            pending.snapshot(),
        )
        pending.playWhenReady = false
        assertEquals("paused", pending.snapshot()["phase"])
    }

    @Test
    fun aPauseBeforeServiceDeliveryPreventsSpeakingAndRetainsOnlyTheMatchingNextChapter() {
        val focus = FocusPolicy()
        val start = PendingPlayback(chapter)
        val next = Chapter("next", "Two", "More.")
        start.enqueue("a", next)
        start.enqueue("obsolete", null)
        start.playWhenReady = false
        val session = start.open(null, ready = true, focus = focus)
        assertEquals("paused", session.phase)
        assertNull(session.next())
        session.resume()
        while (true) {
            val part = session.next() ?: break
            assertTrue(session.complete(part.id))
        }
        assertEquals(next, session.takeNextChapter())
    }

    @Test
    fun aReplacementDuringTemporaryFocusLossAlsoWaitsForGain() {
        val focus = FocusPolicy()
        focus.interrupt(transient = true, wasPlaying = true)
        val waiting = PendingPlayback(chapter).open(null, ready = false, focus = focus)
        waiting.ready = true
        assertEquals("paused", waiting.phase)
        assertNull(waiting.next())
        assertTrue(focus.resumeOnGain())
        waiting.resume()
        assertEquals("One sentence.", waiting.next()?.text)
    }

    @Test
    fun pendingServerAudioDoesNotAccrueListeningTime() {
        val session = PlaybackSession(Chapter("one", "Read", "First\nLater"))
        session.ready = true
        val part = requireNotNull(session.next())
        session.preparingAudio = true
        assertEquals("preparing", session.phase)
        session.pause()
        assertEquals("paused", session.phase)
        session.resume()
        assertEquals("speaking", session.phase)
        assertEquals(false, session.complete(part.id))
        session.next()
        session.preparingAudio = true
        session.seek(true)
        assertEquals("speaking", session.phase)
    }

    private val chapter = Chapter("a", "Morning", "One sentence.\nNext line.")

    @Test
    fun failedStartKeepsPreviousBookPositionUntilPlaybackOrAnExplicitSeekMovesIt() {
        val first = chapter.copy(book = "a".repeat(64), slot = "b".repeat(64), offset = 4)
        val other = first.copy(id = "b", slot = "c".repeat(64))
        val positions = ListeningPositions()
        val saved = PlaybackSession(first).bookmark
        positions.save(first, saved)
        for (offset in listOf(null, 2)) {
            val target = other.copy(offset = offset)
            val session = PlaybackSession(target, positions.saved(target, null))
            assertNull(session.checkpoint(afterFailure = true)) // Engine unavailable.
            session.ready = true
            val part = requireNotNull(session.next()) // Focus can still be denied.
            assertFalse(session.mark("obsolete", 1))
            session.pause()
            assertFalse(session.complete(part.id))
            session.checkpoint(afterFailure = true)?.let { positions.save(target, it) }
            assertEquals(saved, positions.saved(first, null))
            assertEquals(session.bookmark, session.checkpoint(afterFailure = false))
            assertTrue(session.seekTo(target.id, 0))
            assertEquals(0, session.checkpoint(afterFailure = true)?.offset)
        }

        val playing = PlaybackSession(other.copy(offset = null)).apply { ready = true }
        val part = requireNotNull(playing.next())
        assertTrue(playing.mark(part.id, 4))
        assertEquals(4, playing.checkpoint(afterFailure = true)?.offset)
        val noRanges = PlaybackSession(other.copy(offset = null)).apply { ready = true }
        assertTrue(noRanges.complete(requireNotNull(noRanges.next()).id))
        assertEquals(noRanges.bookmark, noRanges.checkpoint(afterFailure = true))
        noRanges.forgetPosition()
        assertNull(noRanges.checkpoint(afterFailure = true))
    }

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

    @Test
    fun onlyMatchingChapterMayResumeAndSeekWhilePaused() {
        val original = PlaybackSession(chapter)
        original.ready = true
        val first = requireNotNull(original.next())
        original.mark(first.id, 4)
        original.pause()
        val recovered = PlaybackSession(chapter, original.bookmark)
        assertEquals(4, recovered.bookmark.offset)
        assertEquals(0, PlaybackSession(chapter.copy(text = "Different text"), original.bookmark).bookmark.offset)
        recovered.ready = true
        assertEquals("sentence.", recovered.next()?.text)
        recovered.pause()
        assertTrue(recovered.seek(forward = true))
        assertEquals("paused", recovered.phase)
        assertNull(recovered.next())
        assertEquals(true, recovered.snapshot()["canPrevious"])
        recovered.resume()
        assertEquals("Next line.", recovered.next()?.text)
    }

    @Test
    fun clearingResumeBeforeServiceDeliveryRetiresOnlyThatAcceptedStart() {
        val starts = PlaybackStarts()
        val saved = PlaybackSession(chapter.copy(offset = 4)).bookmark
        starts.submit(chapter) {}
        val pending = requireNotNull(starts.pending)
        pending.playWhenReady = false
        pending.forgetPosition()

        val current = requireNotNull(starts.take(pending.requestId))
            .open(saved, ready = true, focus = FocusPolicy())
        assertEquals("paused", current.phase)
        assertEquals(0, current.bookmark.offset)
        current.resume()
        val part = requireNotNull(current.next())
        assertEquals("One sentence.", part.text)
        assertTrue(current.mark(part.id, 4))
        current.pause()
        assertNull(current.checkpoint(afterFailure = false))
        assertNull(current.checkpoint(afterFailure = true))

        starts.submit(chapter.copy(offset = 4)) {}
        val next = requireNotNull(starts.pending).open(null, ready = true, focus = FocusPolicy())
        assertEquals(4, next.checkpoint(afterFailure = false)?.offset)
    }

    @Test
    fun clearingResumeDoesNotStopPlaybackOrSaveAgainOnPause() {
        val session = PlaybackSession(chapter).apply { ready = true }
        val first = requireNotNull(session.next())
        session.mark(first.id, 4)
        assertTrue(session.canSavePosition)
        session.forgetPosition()
        assertFalse(session.canSavePosition)
        assertTrue(session.complete(first.id))
        session.pause()
        assertFalse(session.canSavePosition)
        assertTrue(PlaybackSession(chapter).canSavePosition)
    }

    @Test
    fun autoNextKeepsGroupingAcrossServiceDeliveryAndInterruptedHeadsetSkip() {
        val first = chapter.copy(mergeLimit = 72)
        val second = Chapter("b", "Afternoon", "First.\nSecond.")
        for (early in listOf(true, false)) {
            val focus = FocusPolicy()
            val pending = PendingPlayback(first)
            if (early) pending.enqueue(first.id, second)
            val current = pending.open(null, ready = true, focus = focus)
            if (!early) current.enqueue(first.id, second)
            val retired = requireNotNull(current.next())
            focus.interrupt(transient = true, wasPlaying = current.playWhenReady)
            current.pause()
            assertTrue(current.seek(forward = true))
            assertFalse(current.complete(retired.id))
            assertNull(current.takeNextChapter())
            assertNull(current.next())
            assertTrue(focus.resumeOnGain())
            current.resume()
            val resumed = requireNotNull(current.next())
            assertEquals("Next line.", resumed.text)
            assertFalse(current.complete(retired.id))
            assertTrue(current.complete(resumed.id))
            val following = requireNotNull(current.takeNextChapter())
            assertEquals(second.copy(mergeLimit = 72), following)
            val next = PlaybackSession(following).apply { ready = true }
            assertEquals(second.text, next.next()?.text)
            assertNull(current.takeNextChapter())
        }
    }

    @Test
    fun automaticQueueCannotEnableMergingWhenTheCurrentSessionDisabledIt() {
        val session = PlaybackSession(chapter).apply { ready = true }
        session.enqueue(chapter.id, chapter.copy(id = "b", mergeLimit = 300))
        while (true) {
            val part = session.next() ?: break
            assertTrue(session.complete(part.id))
        }
        val next = PlaybackSession(requireNotNull(session.takeNextChapter())).apply { ready = true }
        assertEquals("One sentence.", next.next()?.text)
    }

    @Test
    fun queueConsumesOneMatchingChapterOnlyAfterNaturalCompletion() {
        val current = PlaybackSession(chapter).apply { ready = true }
        val following = Chapter("b", "Afternoon", "More prose.")
        current.enqueue("stale", following)
        assertNull(current.takeNextChapter())
        current.enqueue(chapter.id, following)
        assertNull(current.takeNextChapter())
        current.enqueue(chapter.id, null)
        current.enqueue(chapter.id, following)
        current.enqueue("stale", null)
        while (true) {
            val part = current.next() ?: break
            assertTrue(current.complete(part.id))
        }
        assertEquals(following, current.takeNextChapter())
        assertNull(current.takeNextChapter())
    }

    @Test
    fun visibleOffsetTracksUtf16AndRemainingTimerCannotGoNegative() {
        val playback = PlaybackSession(Chapter("x", "Rain", "🌧 Sky.\nGround."))
        playback.ready = true
        val id = requireNotNull(playback.next()).id
        assertTrue(playback.mark(id, 3))
        assertEquals(3, playback.snapshot(80L, 50L)["offset"])
        assertEquals(30, playback.snapshot(80L, 50L)["remainingMs"])
        assertEquals(0, playback.snapshot(80L, 90L)["remainingMs"])
        assertEquals(0, playback.snapshot()["remainingMs"])
    }

    @Test
    fun replacingTheCurrentChapterRequiresItsIdAndRetainsPauseButDropsQueuedText() {
        val active = PlaybackSession(chapter).apply { ready = true }
        val utterance = checkNotNull(active.next())
        val target = Chapter("b", "Next", "New text.")
        active.enqueue(chapter.id, chapter.copy(id = "extra"))
        assertNull(active.replace("stale", target))
        assertNull(active.replace(chapter.id, chapter))
        assertTrue(active.active(utterance.id))
        active.pause()
        val replacement = checkNotNull(active.replace(chapter.id, target))
        assertEquals("paused", replacement.phase)
        assertNull(replacement.next())
        assertFalse(replacement.complete(utterance.id))
        replacement.resume()
        val text = checkNotNull(replacement.next())
        assertEquals("New text.", text.text)
        assertTrue(replacement.complete(text.id))
        assertNull(replacement.takeNextChapter())
    }

    @Test
    fun lateCompletionAfterALiveSwitchCannotFinishTheReplacementOrConsumeItsSuccessor() {
        val current = PlaybackSession(chapter).apply { ready = true }
        val previous = requireNotNull(current.next())
        val target = Chapter("b", "Next", "New text.")
        val replacement = requireNotNull(current.replace(chapter.id, target))
        current.pause()
        val next = Chapter("c", "Last", "More prose.")
        replacement.enqueue(target.id, next)
        val active = requireNotNull(replacement.next())

        assertFalse(replacement.complete(previous.id))
        assertTrue(replacement.active(active.id))
        assertEquals(0, replacement.bookmark.offset)
        assertNull(replacement.takeNextChapter())
        assertTrue(replacement.complete(active.id))
        assertEquals(next, replacement.takeNextChapter())
        assertNull(replacement.takeNextChapter())
    }

    @Test
    fun tapSeekRequiresExactChapterAndValidUtf16AndKeepsPause() {
        val tapped = Chapter("tap", "Testing", "First\n🪶 paragraph.\nLast.  ", offset = 6)
        val session = PlaybackSession(tapped).apply { ready = true }
        val first = requireNotNull(session.next())
        assertEquals("🪶 paragraph.", first.text)
        assertFalse(session.seekTo("stale", 0))
        assertFalse(session.seekTo("tap", 7)) // Inside the surrogate pair.
        assertFalse(session.seekTo("tap", -1))
        assertFalse(session.seekTo("tap", tapped.text.length))
        assertFalse(session.seekTo("tap", tapped.text.lastIndex))
        assertTrue(session.active(first.id))
        assertTrue(session.seekTo("tap", 0))
        assertFalse(session.complete(first.id))
        assertEquals("First", session.next()?.text)
        session.pause()
        assertTrue(session.seekTo("tap", tapped.text.indexOf("Last")))
        assertEquals("paused", session.phase)
        assertNull(session.next())
        session.resume()
        assertEquals("Last.  ", session.next()?.text)
    }
}
