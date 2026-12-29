package dev.omnira.app

import java.net.HttpCookie
import java.net.URI
import java.net.URISyntaxException

/** One approved HTTPS origin. Rust still owns the grant, receipt and final import. */
internal class SourceSessionPage private constructor(val origin: String, private val opened: Long) {
    companion object {
        const val TIMEOUT_MS = 180_000L
        private val local = listOf(".localhost", ".local", ".internal", ".home", ".home.arpa", ".lan", ".onion")

        fun open(url: String?, now: Long): SourceSessionPage? =
            originOf(url)?.let { SourceSessionPage(it, now) }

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

    }

    @Volatile private var revoked = false
    private var generation = 0L
    private var loading: String? = null
    private var ready = false

    fun expired(now: Long) = now - opened !in 0L until TIMEOUT_MS

    fun permits(url: String?, now: Long): Boolean =
        !revoked && !expired(now) && originOf(url) == origin

    fun sameResource(expected: String, actual: String?): Boolean {
        if (originOf(expected) != origin || originOf(actual) != origin || actual == null) return false
        val from = URI(expected)
        val to = URI(actual)
        return from.rawPath.ifEmpty { "/" } == to.rawPath.ifEmpty { "/" } && from.rawQuery == to.rawQuery
    }

    fun started(url: String?, now: Long): Long? {
        ready = false
        if (!permits(url, now)) {
            revoke()
            return null
        }
        loading = url
        generation += 1
        return generation
    }

    fun painted(step: Long, url: String?, now: Long): Boolean {
        if (step != generation || loading != url || !permits(url, now)) return false
        ready = true
        return true
    }

    fun revoke() {
        revoked = true
    }

    /** A plain visit only acknowledges the currently visible page. */
    fun visited(url: String?, visible: Boolean, now: Long): Boolean {
        val approved = visible && ready && loading == url && permits(url, now)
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
            mapOf("name" to name, "value" to value, "domain" to domain, "path" to scope, "secure" to cookie.secure)
        }
        return mapOf("finalUrl" to url, "cookies" to cookies)
    }
}
