package dev.nextreader.app.speech

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class ListeningPositionsTest {
    private val first = "a".repeat(64)
    private val second = "b".repeat(64)
    private val chapter = Chapter("one", "Private title", "First sentence. Second one.", book = first)

    @Test
    fun aDuplicateCaptionAndTextCannotResumeAnotherOrdinalOrClaimAnOlderPoint() {
        val positions = ListeningPositions()
        val previous = PlaybackSession(chapter.copy(offset = 4)).bookmark
        positions.save(first, previous)
        val current = chapter.copy(slot = "c".repeat(64))
        val next = chapter.copy(slot = "d".repeat(64))
        assertEquals(4, positions.previous(current))
        assertNull(positions.previous(current.copy(remember = false)))
        assertNull(positions.previous(current.copy(book = second)))
        assertNull(positions.previous(current.copy(text = "Edited")))
        assertNull(positions.saved(current, previous))
        assertEquals(0, PlaybackSession(current, previous).bookmark.offset)
        val now = PlaybackSession(current.copy(offset = 7)).bookmark
        positions.save(current, now)
        val restored = ListeningPositions.decode(positions.encode())
        fun resume(part: Chapter) =
            PlaybackSession(part, restored.saved(part, previous)).bookmark.offset
        assertEquals(7, resume(current.copy(id = "fresh-session")))
        assertEquals(0, resume(next))
        assertEquals(0, resume(current.copy(remember = false)))
        assertEquals(0, resume(current.copy(text = "Edited")))
        restored.save(current.copy(remember = false), null)
        assertEquals(7, resume(current))
        restored.save(current, null)
        assertEquals(0, resume(current))
        assertEquals(previous, restored.get(first))
        assertEquals(4, restored.previous(current))
    }

    @Test
    fun olderPointValidationRejectsInvalidOffsetsAndScopes() {
        val positions = ListeningPositions()
        val current = chapter.copy(slot = second, text = "A🌊 B")
        val key = ListeningPositions.key(current.copy(slot = ""))
        for (invalid in listOf(2, 3, 5, 90)) {
            positions.save(first, PlaybackSession.Bookmark(key, invalid))
            assertNull(positions.previous(current))
        }
        positions.save(first, PlaybackSession.Bookmark(key, 4))
        repeat(63) { positions.save(it.toString(16).padStart(64, '0'), positions.get(first)) }
        positions.save(current, PlaybackSession(current.copy(offset = 4)).bookmark)
        assertEquals(4, positions.previous(current))
        assertEquals(64, positions.encode().lines().size)
        val args = mapOf("id" to "test", "title" to "Title", "text" to "A", "book" to first)
        assertEquals(second, Chapter.from(args + ("slot" to second)).slot)
        assertThrows(IllegalArgumentException::class.java) {
            Chapter.from(args + ("slot" to "bad"))
        }
        assertThrows(IllegalArgumentException::class.java) {
            Chapter.from(args + mapOf("slot" to second, "remember" to false))
        }
        assertThrows(IllegalArgumentException::class.java) {
            Chapter.from(args - "book" + ("slot" to second))
        }
    }

    @Test
    fun aScopedResumeSurvivesAnotherBookAndCannotCrossBooksOrChangedContent() {
        val marks = ListeningPositions()
        val player = PlaybackSession(chapter.copy(offset = 4))
        marks.save(first, player.bookmark)
        marks.save(second, player.bookmark.copy(offset = 11))
        val storage = marks.encode()
        assertFalse(storage.contains(chapter.title))
        assertFalse(storage.contains(chapter.text))
        val restored = ListeningPositions.decode(storage)
        assertEquals(4, restored.get(first)?.offset)
        assertEquals(11, restored.get(second)?.offset)
        assertNull(restored.get("c".repeat(64)))
        assertEquals(0, PlaybackSession(chapter.copy(text = "Edited"), restored.get(first)).bookmark.offset)
        val changed = PlaybackSession(chapter.copy(text = "FB"), restored.get(first))
        val sameHash = PlaybackSession(chapter.copy(text = "Ea"))
        assertFalse(changed.bookmark.key == sameHash.bookmark.key)
        restored.save(first, null)
        assertNull(restored.get(first))
        assertTrue(restored.any)
        restored.save(second, null)
        assertFalse(restored.any)
    }

    @Test
    fun recentlyUsedPositionsAreBoundedAndMalformedStorageIsIgnored() {
        val marks = ListeningPositions()
        val point = PlaybackSession(chapter.copy(offset = 5)).bookmark
        fun book(index: Int) = index.toString(16).padStart(64, '0')
        repeat(66) { marks.save(book(it), point) }
        assertNull(marks.get(book(1)))
        assertEquals(point, marks.get(book(2)))
        assertEquals(point, ListeningPositions.decode(marks.encode()).get(book(65)))
        assertFalse(ListeningPositions.decode("invalid bad -2").any)
        assertFalse(ListeningPositions.decode(" ".repeat(20_000)).any)
        val inputs = mapOf("id" to "one", "text" to "Day", "title" to "Chapter", "book" to first)
        assertThrows(IllegalArgumentException::class.java) { Chapter.from(inputs + ("book" to "Title")) }
        assertFalse(PlaybackSession(Chapter.from(inputs + ("remember" to false))).canSavePosition)
    }
}
