package dev.nextreader.app

import org.junit.Assert.*
import org.junit.Test

class SourceSessionPageTest {
    private val start = "https://books.example.test/login"
    private val target = "https://books.example.test/read/one"
    private val sample = "example=a=b; Path=/read; Secure; HttpOnly"

    @Test
    fun rejectsAmbiguousOriginsAndNeverUsesSiblingOrParentGrants() {
        val page = SourceSessionPage.open(start, 0)!!
        assertEquals("https://books.example.test", page.origin)
        assertTrue(page.permits("https://BOOKS.example.test:443/read", 1))
        for (url in listOf(
            "http://books.example.test/", "file:///local", "about:blank",
            "https://books.example.test@other.example.test/", "https://@books.example.test/",
            "https://books.example.test\\@other.example.test/", "https://books.example.test./",
            "https://127.0.0.1/", "https://[::1]/", "https://localhost/", "https://host.local/",
            "https://books.example.test/#fragment", start + "a".repeat(4096),
        )) {
            assertNull(SourceSessionPage.open(url, 0))
        }
        for (url in listOf(
            "https://books.example.test.other.test/", "https://example.test/",
            "https://other.books.example.test/", "https://books.example.test:8443/",
        )) assertFalse(page.permits(url, 1))
    }

    @Test
    fun onlyAnExplicitConfirmationOfTheVisibleCurrentPageReadsTheProfileOnce() {
        var reads = 0
        val page = SourceSessionPage.open(start, 0)!!
        val first = page.started(start, 1)!!
        val second = page.started(target, 2)!!
        assertFalse(page.painted(first, start, 3))
        assertTrue(page.painted(second, target, 4))
        assertEquals(0, reads)
        val result = page.confirm(target, true, 5) { reads++; listOf(sample) }
        assertEquals(target, result?.get("finalUrl"))
        assertEquals(
            listOf(mapOf(
                "name" to "example", "value" to "a=b", "domain" to "books.example.test",
                "path" to "/read", "secure" to true,
            )),
            result?.get("cookies"),
        )
        assertNull(page.confirm(target, true, 6) { reads++; listOf(sample) })
        assertEquals(1, reads)
    }

    @Test
    fun revokedHiddenLoadingExpiredAndChangedPagesNeverReadCookies() {
        for (case in listOf("cancel", "hidden", "loading", "expired", "changed", "other", "reload")) {
            val page = SourceSessionPage.open(start, 0)!!
            val first = page.started(start, 1)!!
            if (case != "loading") assertTrue(page.painted(first, start, 2))
            if (case == "cancel") page.revoke()
            if (case == "reload") {
                page.started(start, 3)
                assertFalse(page.painted(first, start, 4))
            }
            val url = when (case) {
                "changed" -> target
                "other" -> "https://other.example.test/"
                else -> start
            }
            val now = if (case == "expired") SourceSessionPage.TIMEOUT_MS else 5L
            assertNull(page.confirm(url, case != "hidden", now) { error("unexpected read") })
            assertNull(page.started(start, 6))
        }
    }

    @Test
    fun onlyBoundedExactHostCookiesForTheFinalPathCanLeave() {
        for (invalid in listOf(
            listOf(sample, "other=x; Domain=.example.test; Path=/"),
            listOf(sample, "other=x; Domain=other.example.test; Path=/"),
            listOf(sample, "other=x; Path=/rea"),
            listOf(sample, "other=x; Path=/read/two"),
            listOf(sample, "__Host-example=x; Path=/read; Secure"),
            listOf(sample, "__Secure-example=x; Path=/"),
            listOf(sample, "bad=x\r\nInjected: value; Path=/"),
            listOf(sample, "example=y; Path=/read"),
            List(129) { "item$it=x; Path=/" },
            List(3) { "item$it=${"a".repeat(3000)}; Path=/" },
        )) {
            val page = SourceSessionPage.open(start, 0)!!
            val step = page.started(target, 1)!!
            assertTrue(page.painted(step, target, 2))
            assertNull(page.confirm(target, true, 3) { invalid })
        }
    }
}
