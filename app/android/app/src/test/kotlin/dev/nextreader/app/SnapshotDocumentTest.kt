package dev.nextreader.app

import org.junit.Assert.*
import org.junit.Test

class SnapshotDocumentTest {
    private val page = "<p>Example &amp; مثال</p>"

    @Test
    fun internalDataRequestIsServedOnceFromTheAcceptedProjection() {
        for (startFirst in listOf(false, true)) {
            val doc = SnapshotDocument()
            doc.accept(page.toByteArray())
            if (startFirst) assertTrue(doc.started("about:blank"))
            assertArrayEquals(page.toByteArray(), doc.takeMainFrame(true, "GET", "data"))
            if (!startFirst) assertTrue(doc.started("about:blank"))
            assertTrue(doc.finished("about:blank"))
            assertTrue(doc.painted("about:blank", true))
            assertNull(doc.takeMainFrame(true, "GET", "data"))
            assertFalse(doc.current("about:blank", true))
        }
    }

    @Test
    fun repeatedForeignAndNestedRequestsRevokeThePage() {
        for ((top, method, scheme) in listOf(
            Triple(false, "GET", "data"), Triple(true, "POST", "data"),
            Triple(true, "GET", "https"), Triple(true, "GET", "file"),
        )) {
            val doc = SnapshotDocument()
            doc.accept(page.toByteArray())
            assertNull(doc.takeMainFrame(top, method, scheme))
            assertNull(doc.takeMainFrame(true, "GET", "data"))
            assertFalse(doc.started("about:blank"))
        }
        val twice = SnapshotDocument()
        twice.accept(page.toByteArray())
        assertNotNull(twice.takeMainFrame(true, "GET", "data"))
        assertNull(twice.takeMainFrame(true, "GET", "data"))
        assertFalse(twice.started("about:blank"))
    }

    @Test
    fun boundedProjectionIsSingleUseAndRequiresAVisibleFrame() {
        val doc = SnapshotDocument()
        assertEquals(page, doc.accept(page.toByteArray()))
        assertFalse(doc.current("about:blank", true))
        assertTrue(doc.started("about:blank"))
        assertTrue(doc.finished("about:blank"))
        assertFalse(doc.current("about:blank", true))
        assertTrue(doc.painted("about:blank", true))
        assertTrue(doc.current("about:blank", true))
        assertNull(doc.accept(page.toByteArray()))
        assertFalse(doc.current("about:blank", true))
    }

    @Test
    fun emptyMalformedOrOversizedInputAlwaysClosesTheView() {
        for (invalid in listOf(null, byteArrayOf(), byteArrayOf(-61, 40), ByteArray(2 * 1024 * 1024 + 1))) {
            val doc = SnapshotDocument()
            assertNull(doc.accept(invalid))
            assertNull(doc.accept(page.toByteArray()))
            assertFalse(doc.started("about:blank"))
        }
    }

    @Test
    fun anyNavigationOrMissingFrameRevokesTheOnlyPage() {
        for (url in listOf(null, "data:text/html,different", "https://books.invalid", "about:blank#extra")) {
            val doc = SnapshotDocument()
            doc.accept(page.toByteArray())
            assertFalse(doc.started(url))
            assertFalse(doc.started("about:blank"))
            assertFalse(doc.painted("about:blank", true))
        }
        val doc = SnapshotDocument()
        doc.accept(page.toByteArray())
        assertTrue(doc.started("about:blank"))
        assertTrue(doc.finished("about:blank"))
        assertFalse(doc.painted("about:blank", false))
        assertFalse(doc.painted("about:blank", true))
    }

    @Test
    fun repeatedStartsLateFramesAndHiddenSurfacesCannotReviveTheSession() {
        val doc = SnapshotDocument()
        doc.accept(page.toByteArray())
        assertTrue(doc.started("about:blank"))
        assertFalse(doc.started("about:blank"))
        assertFalse(doc.finished("about:blank"))
        val another = SnapshotDocument()
        another.accept(page.toByteArray())
        another.started("about:blank")
        another.finished("about:blank")
        another.revoke()
        assertFalse(another.painted("about:blank", true))
        val ready = SnapshotDocument()
        ready.accept(page.toByteArray())
        ready.started("about:blank")
        ready.finished("about:blank")
        ready.painted("about:blank", true)
        assertFalse(ready.current("about:blank", false))
        assertFalse(ready.current("about:blank", true))
    }
}
