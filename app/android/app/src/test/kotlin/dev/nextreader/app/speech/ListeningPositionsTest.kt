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
