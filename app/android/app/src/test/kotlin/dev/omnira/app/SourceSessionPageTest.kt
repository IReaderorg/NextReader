package dev.omnira.app

import org.junit.Assert.*
import org.junit.Test

class SourceSessionPageTest {
    private val start = "https://books.example.test/login"
    private val target = "https://books.example.test/read/one"
    private val sample = "example=a=b; Path=/read; Secure; HttpOnly"
    private val api = "https://api.books.example.test"

    @Test
    fun aReviewedApiIsNotANavigationGrant() {
        val page = SourceSessionPage.open(start, 0, apiOrigin = api)!!
        assertEquals(api, page.apiOrigin)
        assertTrue(page.permits(target, 1))
        assertFalse(page.permits(api, 1))
        assertNotNull(SourceSessionPage.open(start, 0, apiOrigin = page.origin))
        for (invalid in listOf(
            "$api/", "$api/path", "$api?query", "$api#fragment", "$api:8443",
            "https://api.example.test", "https://api.books.example.test.other.test",
            "https://deep.api.books.example.test", "http://api.books.example.test",
            "https://user@api.books.example.test",
        )) assertNull(SourceSessionPage.open(start, 0, apiOrigin = invalid))
    }

    @Test
    fun onlyBrowserDomainProvenanceAndUnexpiredCookiesSurviveApiReview() {
        fun capture(vararg lines: String): Map<String, Any>? {
            val page = SourceSessionPage.open(start, 0, apiOrigin = api)!!
            val step = page.started(target, 1)!!
            assertTrue(page.painted(step, target, 2))
            return page.confirm(target, true, 4000) { lines.toList() }
        }
        val parent = "parent=x; Domain=.books.example.test; Path=/read; Secure"
        val host = "host=x; Domain=books.example.test; Path=/; Secure"
        val reply = capture(
            sample,
            host,
            "$parent; Expires=Thu, 01 Jan 2099 00:00:00 GMT",
        )!!
        val cookies = reply["cookies"] as List<*>
        assertEquals("books.example.test", (cookies[0] as Map<*, *>)["domain"])
        assertEquals("books.example.test", (cookies[1] as Map<*, *>)["domain"])
        assertEquals(".books.example.test", (cookies[2] as Map<*, *>)["domain"])
        assertEquals(4070908800L, (cookies[2] as Map<*, *>)["expiresAtUnix"])
        assertEquals(setOf("cookies", "finalUrl"), reply.keys)
        for (line in listOf(
            "$parent; Domain=books.example.test", "$parent; domain=.other.example.test",
            "$parent; Expires=Wed, 09 Jun 2021 10:18:14 GMT",
            "$parent; Expires=unknown", "$parent; Max-Age=0", "$parent; Max-Age=1",
            "$parent; Max-Age=90; Max-Age=120", "$parent; Max-Age=9223372036854775807",
            "$parent; Path=/", "other=x; Domain=api.books.example.test; Path=/; Secure",
            "other=x; Path=/private; Secure", "__Host-other=x; Domain=.books.example.test; Path=/; Secure",
        )) assertNull(capture(line))
    }

    @Test
    fun aRenderedPageRequiresTheSamePathAndExactQuery() {
        val page = SourceSessionPage.open(start, 0)!!
        val expected = "$target?id=1"
        assertTrue(page.sameResource(expected, "https://BOOKS.example.test:443/read/one?id=1"))
        assertFalse(page.sameResource(expected, "$target?id=2"))
        assertFalse(page.sameResource(expected, start))
        assertFalse(page.sameResource(expected, "$expected#private"))
        assertFalse(page.sameResource(expected, "https://other.example.test/read/one?id=1"))
        assertFalse(page.sameResource(expected, null))
    }

    @Test
    fun aPlainVisitCannotBeReusedForSessionCapture() {
        val page = SourceSessionPage.open(start, 0)!!
        val step = page.started(target, 1)!!
        assertTrue(page.painted(step, target, 2))
        assertTrue(page.visited(target, true, 3))
        assertNull(page.confirm(target, true, 4) { error("No profile read after closing") })
        assertFalse(page.visited(target, true, 5))
    }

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
    fun legacyCookieLinesFallbackValidatesHostCookiesStrictly() {
        assertEquals(emptyList<String>(), SourceSessionPage.legacyCookieLines(null))
        assertEquals(emptyList<String>(), SourceSessionPage.legacyCookieLines("   "))
        val lines = SourceSessionPage.legacyCookieLines("cf_clearance=abc123; session=xyz=1; invalid; empty=")
        assertEquals(
            listOf("cf_clearance=abc123; Path=/; Secure", "session=xyz=1; Path=/; Secure"),
            lines,
        )
        val page = SourceSessionPage.open(start, 0)!!
        val step = page.started(target, 1)!!
        assertTrue(page.painted(step, target, 2))
        val result = page.confirm(target, true, 3) { lines }!!
        val cookies = result["cookies"] as List<*>
        assertEquals(2, cookies.size)
        assertEquals("cf_clearance", (cookies[0] as Map<*, *>)["name"])
        assertEquals("books.example.test", (cookies[0] as Map<*, *>)["domain"])
        assertEquals("/", (cookies[0] as Map<*, *>)["path"])
    }

    @Test
    fun backOrReloadRetiresLateDrawAndFetchBeforeTheNextPageStarts() {
        val page = requireNotNull(SourceSessionPage.open(target, 0))
        val old = requireNotNull(page.started(target, 1))
        assertTrue(page.painted(old, target, 2))
        assertTrue(page.readyFor(old, target, 3))
        assertFalse(page.painted(old, target, 4)) // A duplicate draw must not re-enable Fetch.

        page.navigating()
        assertFalse(page.readyFor(old, target, 5))
        assertFalse(page.painted(old, target, 6))
        val fresh = requireNotNull(page.started(target, 7))
        assertFalse(page.readyFor(fresh, target, 8))
        assertTrue(page.painted(fresh, target, 9))
        assertFalse(page.readyFor(old, target, 10))
        assertFalse(page.readyFor(fresh, start, 10))
        assertTrue(page.readyFor(fresh, target, 10))
        page.revoke()
        assertFalse(page.readyFor(fresh, target, 11))

        val expiring = requireNotNull(SourceSessionPage.open(target, 0))
        val step = requireNotNull(expiring.started(target, 1))
        assertTrue(expiring.painted(step, target, 2))
        assertFalse(expiring.readyFor(step, target, SourceSessionPage.TIMEOUT_MS))
    }

    @Test
    fun navigationBeforeFirstDrawCannotAcknowledgeThePreviousDocument() {
        val page = requireNotNull(SourceSessionPage.open(start, 0))
        val first = requireNotNull(page.started(start, 1))
        page.navigating()
        assertFalse(page.painted(first, start, 2))
        assertNull(page.confirm(start, true, 3) { error("stale page read cookies") })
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

    @Test
    fun publicHttpsSubresourcesAllowCdnsAndBlockLocalOrCleartext() {
        for (allowed in listOf(
            "https://cdn.books.example.test/app.css",
            "https://challenges.cloudflare.com/turnstile/v0/api.js",
            "https://static.example.org/icons.svg#arrow",
        )) {
            assertTrue(allowed, SourceSessionPage.isPublicHttps(allowed))
        }
        for (blocked in listOf(
            null,
            "",
            "http://cdn.books.example.test/app.css",
            "file:///etc/hosts",
            "content://dev.omnira.app/file",
            "https://127.0.0.1/secret",
            "https://[::1]/secret",
            "https://localhost/secret",
            "https://router.local/secret",
            "https://user@cdn.books.example.test/app.css",
        )) {
            assertFalse(blocked.toString(), SourceSessionPage.isPublicHttps(blocked))
        }
    }

    @Test
    fun browseModeAllowsSameSiteSubdomainsAnchorsAndNeverAutoExpires() {
        val page = SourceSessionPage.open(
            "https://books.example.test/home",
            0,
            expires = false,
            allowSubdomains = true,
        )!!
        assertFalse(page.expires)
        assertFalse(page.expired(SourceSessionPage.TIMEOUT_MS * 100))
        assertTrue(page.permits("https://books.example.test/novel/1#chapters", SourceSessionPage.TIMEOUT_MS * 100))
        assertTrue(page.permits("https://www.books.example.test/novel/1", 10))
        assertTrue(page.permits("https://m.books.example.test/ch/2", 10))
        for (blocked in listOf(
            "https://books.example.test.evil.test/",
            "https://otherbooks.example.test/",
            "https://example.test/",
            "https://books.example.test:8443/novel/1",
            "http://books.example.test/novel/1",
        )) {
            assertFalse(blocked, page.permits(blocked, 10))
        }

        val wwwStart = SourceSessionPage.open(
            "https://www.books.example.test/",
            0,
            expires = false,
            allowSubdomains = true,
        )!!
        assertTrue(wwwStart.permits("https://books.example.test/novel/1", 10))
        assertTrue(wwwStart.permits("https://m.books.example.test/novel/1", 10))
        assertFalse(wwwStart.permits("https://example.test/", 10))

        assertEquals(
            "https://books.example.test/home",
            page.upgradeHttpRedirect("http://books.example.test/home", 10),
        )
        assertEquals(
            "https://www.books.example.test/home",
            page.upgradeHttpRedirect("http://www.books.example.test/home", 10),
        )
        assertNull(page.upgradeHttpRedirect("https://books.example.test/home", 10))
        assertNull(page.upgradeHttpRedirect("http://evil.example.test/home", 10))
        assertNull(page.upgradeHttpRedirect("http://127.0.0.1/home", 10))
    }
}
