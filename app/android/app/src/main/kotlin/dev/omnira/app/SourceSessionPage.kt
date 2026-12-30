package dev.omnira.app

import java.net.HttpCookie
import java.net.URI
import java.net.URISyntaxException
import java.text.ParsePosition
import java.text.SimpleDateFormat
import java.util.Locale
import java.util.TimeZone

/** One approved HTTPS origin. Rust still owns the grant, receipt and final import. */
internal class SourceSessionPage private constructor(
    val origin: String,
    private val opened: Long,
    val apiOrigin: String?,
    val expires: Boolean,
    private val allowSubdomains: Boolean,
) {
    private val browseBaseHost: String by lazy {
        URI(origin).host.lowercase().removePrefix("www.")
    }
    private val originPort: Int by lazy {
        val port = URI(origin).port
        if (port == -1) 443 else port
    }

    companion object {
        const val TIMEOUT_MS = 180_000L
        private val local = listOf(".localhost", ".local", ".internal", ".home", ".home.arpa", ".lan", ".onion")

        fun open(
            url: String?,
            now: Long,
            apiOrigin: String? = null,
            expires: Boolean = true,
            allowSubdomains: Boolean = false,
        ): SourceSessionPage? {
            val origin = originOf(url) ?: return null
            if (apiOrigin != null) {
                if (apiOrigin != originOf(apiOrigin)) return null
                val site = URI(origin)
                val api = URI(apiOrigin)
                if (site.port != api.port ||
                    (site.host != api.host && api.host.substringAfter('.', "") != site.host)
                ) return null
            }
            // A reviewed API is a recipient only. The WebView remains confined
            // to the displayed site, including on Back and redirects.
            return SourceSessionPage(origin, now, apiOrigin, expires, allowSubdomains)
        }

        /** Public HTTPS check for subresources (CSS, JS, images, fonts, challenge frames). */
        fun isPublicHttps(url: String?): Boolean {
            if (url == null) return false
            return originOf(url.substringBefore('#')) != null
        }

        /** Convert CookieManager.getCookie() output into host-only Set-Cookie lines when GET_COOKIE_INFO is unavailable. */
        fun legacyCookieLines(raw: String?): List<String> {
            if (raw.isNullOrBlank()) return emptyList()
            return raw.split(';')
                .map(String::trim)
                .filter { '=' in it && it.substringBefore('=').isNotBlank() && it.substringAfter('=').isNotBlank() }
                .map { "$it; Path=/; Secure" }
        }

        private fun originOf(url: String?): String? {
            if (url == null || url.length !in 1..4096 || url.any { it !in '!'..'~' || it == '\\' }) return null
            val uri = try { URI(url) } catch (_: URISyntaxException) { return null }
            val host = uri.host?.lowercase() ?: return null
            if (!uri.scheme.equals("https", true) || uri.rawUserInfo != null || uri.rawFragment != null ||
                host.length > 253 || '.' !in host || host.substringAfterLast('.').firstOrNull()?.isLetter() != true ||
                host.split('.').any { it.length !in 1..63 || it.startsWith('-') || it.endsWith('-') ||
                    it.any { c -> !c.isLetterOrDigit() && c != '-' } } ||
                local.any { host.endsWith(it) }) return null
            val port = uri.port
            if (port != -1 && port !in 1..65535) return null
            val authority = if (port == -1) host else "$host:$port"
            if (!authority.equals(uri.rawAuthority, true)) return null
            return if (port == 443) "https://$host" else "https://$authority"
        }

        private fun expiresAt(value: String): Long? {
            val parser = SimpleDateFormat("EEE, dd MMM yyyy HH:mm:ss 'GMT'", Locale.US).apply {
                timeZone = TimeZone.getTimeZone("GMT")
                isLenient = false
            }
            val input = value.replace('-', ' ')
            val pos = ParsePosition(0)
            val date = parser.parse(input, pos) ?: return null
            return if (pos.index == input.length) date.time / 1000L else null
        }

        private fun attributes(line: String): Map<String, String>? {
            val values = mutableMapOf<String, String>()
            for (attribute in line.split(';').drop(1)) {
                val key = attribute.substringBefore('=').trim().lowercase()
                if (key != "domain" && key != "path" && key != "expires" && key != "max-age") continue
                val value = attribute.substringAfter('=', "").trim()
                if (value.isEmpty() || values.put(key, value) != null) return null
            }
            return values
        }

    }

    @Volatile private var revoked = false
    private var generation = 0L
    private var loading: String? = null
    private var ready = false

    fun expired(now: Long) = expires && now - opened !in 0L until TIMEOUT_MS

    fun permits(url: String?, now: Long): Boolean {
        if (revoked || expired(now) || url == null) return false
        if (!allowSubdomains) return originOf(url) == origin
        val candidateOrigin = originOf(url.substringBefore('#')) ?: return false
        if (candidateOrigin == origin) return true
        val uri = try { URI(candidateOrigin) } catch (_: URISyntaxException) { return false }
        val host = uri.host?.lowercase() ?: return false
        val port = if (uri.port == -1) 443 else uri.port
        if (port != originPort || '.' !in browseBaseHost) return false
        return host == browseBaseHost || host.endsWith(".$browseBaseHost")
    }

    /** Upgrade a same-site http:// redirect to https:// when the upgraded URL is permitted. */
    fun upgradeHttpRedirect(url: String?, now: Long): String? {
        if (url == null || !url.startsWith("http://", ignoreCase = true)) return null
        val upgraded = "https://" + url.substring(7)
        return upgraded.takeIf { permits(it, now) }
    }

    fun sameResource(expected: String, actual: String?): Boolean {
        if (originOf(expected) != origin || originOf(actual) != origin || actual == null) return false
        val from = URI(expected)
        val to = URI(actual)
        return from.rawPath.ifEmpty { "/" } == to.rawPath.ifEmpty { "/" } && from.rawQuery == to.rawQuery
    }

    // Back and reload can leave queued draw or Fetch callbacks before
    // onPageStarted, even when the next document has the very same URL.
    fun navigating() {
        ready = false
        loading = null
    }

    fun started(url: String?, now: Long): Long? {
        navigating()
        if (!permits(url, now)) {
            revoke()
            return null
        }
        loading = url
        generation += 1
        return generation
    }

    fun painted(step: Long, url: String?, now: Long): Boolean {
        if (ready || step != generation || loading != url || !permits(url, now)) return false
        ready = true
        return true
    }

    fun readyFor(step: Long, url: String?, now: Long): Boolean =
        ready && step == generation && loading == url && permits(url, now)

    fun revoke() {
        revoked = true
    }

    /** A plain visit only acknowledges the currently visible page. */
    fun visited(url: String?, visible: Boolean, now: Long): Boolean {
        val approved = visible && readyFor(generation, url, now)
        revoke()
        return approved
    }

    fun confirm(
        url: String?, visible: Boolean, now: Long, read: () -> List<String>,
    ): Map<String, Any>? {
        if (!visited(url, visible, now) || url == null) return null
        val target = URI(url)
        val host = target.host.lowercase()
        val path = target.rawPath.ifEmpty { "/" }
        val epoch = System.currentTimeMillis() / 1000L
        // The fresh browser profile did not exist before the dialog opened.
        // Never reset a relative Max-Age to its full lifetime at confirmation.
        val earliest = epoch - (now - opened + 999L) / 1000L
        val lines = read()
        if (lines.size > 128) return null
        val keys = mutableSetOf<Pair<String, String>>()
        var size = 0
        var header = 0
        val cookies = lines.map { line ->
            size += line.length
            if (line.length > 8192 || size > 65536 || line.any { it !in ' '..'~' }) return null
            val cookie = try {
                HttpCookie.parse(line).singleOrNull() ?: return null
            } catch (_: IllegalArgumentException) {
                return null
            }
            val attributes = attributes(line) ?: return null
            if (!attributes["domain"].equals(cookie.domain, ignoreCase = true) ||
                attributes["path"] != cookie.path
            ) return null
            val absolute = attributes["expires"]?.let { expiresAt(it) ?: return null }
            val relative = attributes["max-age"]?.let {
                val age = it.toLongOrNull() ?: return null
                if (age <= 0 || age > Long.MAX_VALUE - earliest) return null
                earliest + age
            }
            val expiry = when {
                absolute == null -> relative
                relative == null -> absolute
                else -> minOf(absolute, relative)
            }
            if (expiry != null && expiry <= epoch) return null
            // Preserve the browser's leading dot only for a Domain cookie.
            // Never derive one from the API recipient or an absent attribute.
            val domain = cookie.domain ?: host
            val scope = cookie.path ?: if (path == "/") "/" else return null
            val name = cookie.name
            val value = cookie.value ?: return null
            if (!domain.removePrefix(".").equals(host, true) ||
                !scope.startsWith('/') || scope.length > 1024 || scope.any { it in ";\\?#" } ||
                !path.startsWith(scope) ||
                path.length != scope.length && !scope.endsWith('/') && path[scope.length] != '/' ||
                name.length !in 1..256 || value.length !in 1..4096 ||
                name.any { !it.isLetterOrDigit() && it !in "!#$%&'*+-.^_|`~" } ||
                value.any { it !in '!'..'~' || it in ";,\"\\" } ||
                !keys.add(name to scope) ||
                name.startsWith("__Secure-") && !cookie.secure ||
                name.startsWith("__Host-") && (!cookie.secure || scope != "/" || domain.startsWith('.'))
            ) return null
            header += name.length + 1 + value.length + if (keys.size == 1) 0 else 2
            if (header > 8192) return null
            buildMap<String, Any> {
                put("name", name)
                put("value", value)
                put("domain", domain)
                put("path", scope)
                put("secure", cookie.secure)
                if (expiry != null) put("expiresAtUnix", expiry)
            }
        }
        return mapOf("finalUrl" to url, "cookies" to cookies)
    }
}
