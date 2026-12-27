package dev.nextreader.app

import android.content.Intent
import org.junit.Assert.*
import org.junit.Test

class ReaderDeepLinksTest {
    private val book = "nextreader://book/4"
    private val chapter = "nextreader://reader/4/2"

    @Test fun recreationPreservesAnUntakenLaunchButNeverReplaysAConsumedOne() {
        val cold = ReaderDeepLinks(Intent.ACTION_VIEW, book, wasConsumed = false)
        val restored = ReaderDeepLinks(Intent.ACTION_VIEW, book, cold.consumed)
        assertEquals(book, restored.take())
        assertNull(restored.take())
        assertNull(ReaderDeepLinks(Intent.ACTION_VIEW, book, restored.consumed).take())
    }

    @Test fun newViewsSupersedeTheLaunchAndEachTapCanOpenTheSameDestination() {
        val links = ReaderDeepLinks(Intent.ACTION_VIEW, book, wasConsumed = false)
        repeat(2) {
            assertEquals(chapter, links.receive(Intent.ACTION_VIEW, chapter, attached = true))
            assertNull(links.take())
        }
        // Neither the original launch nor the latest setIntent may be replayed.
        assertNull(ReaderDeepLinks(Intent.ACTION_VIEW, book, links.consumed).take())
        assertNull(ReaderDeepLinks(Intent.ACTION_VIEW, chapter, links.consumed).take())
    }

    @Test fun pendingReplacementNeverRearmsTheOriginalLaunchOnRecreation() {
        val links = ReaderDeepLinks(Intent.ACTION_VIEW, book, wasConsumed = false)
        fun restored(uri: String) = ReaderDeepLinks(Intent.ACTION_VIEW, uri, links.skipLaunchOnRestore)
        assertEquals(book, restored(book).take())
        assertNull(links.receive(Intent.ACTION_VIEW, chapter, attached = false))
        assertFalse(links.consumed)
        // No URI is saved to distinguish a restored launch from setIntent.
        assertNull(restored(book).take())
        assertNull(restored(chapter).take())
        // An engine reattachment in the same activity keeps the replacement.
        assertEquals(chapter, links.take())
        assertNull(links.take())
        assertEquals(chapter, links.receive(Intent.ACTION_VIEW, chapter, attached = true))
        assertNull(restored(book).take())
    }

    @Test fun newViewsWaitForTheCurrentReadersInitialRequest() {
        val links = ReaderDeepLinks(Intent.ACTION_VIEW, book, wasConsumed = false)
        fun receive(uri: String) = links.receive(Intent.ACTION_VIEW, uri, attached = links.listening)

        assertNull(receive(chapter))
        assertFalse(links.consumed)
        assertEquals(chapter, links.take())
        assertEquals(book, receive(book))
        assertTrue(links.consumed)

        links.detach()
        assertNull(receive(book))
        assertNull(receive(chapter))
        assertFalse(links.consumed)
        assertEquals(chapter, links.take())
        assertNull(links.take())
        assertEquals(chapter, receive(chapter))
    }

    @Test fun sharesAndImportsNeverBecomeNavigationOrConsumeAPendingView() {
        val links = ReaderDeepLinks(Intent.ACTION_MAIN, null, wasConsumed = false)
        assertNull(links.receive(Intent.ACTION_VIEW, chapter, attached = false))
        for ((action, data) in listOf(
            Intent.ACTION_SEND to book,
            Intent.ACTION_VIEW to "content://example.org/book.epub",
        )) {
            val cold = ReaderDeepLinks(action, data, wasConsumed = false)
            assertNull(ReaderDeepLinks(action, data, cold.consumed).take())
            assertNull(cold.take())
            assertNull(links.receive(action, data, attached = true))
        }
        assertEquals(chapter, links.take())
        assertNull(links.take())
    }
}
