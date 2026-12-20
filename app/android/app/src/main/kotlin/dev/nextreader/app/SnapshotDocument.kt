package dev.nextreader.app

import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException

/** Transport and render lifecycle of one offline view. Rust owns the document. */
internal class SnapshotDocument {
    private enum class Phase { EMPTY, LOADING, STARTED, FINISHED, VISIBLE, CLOSED }
    private var phase = Phase.EMPTY
    private var initial: ByteArray? = null

    @Synchronized
    fun accept(bytes: ByteArray?): String? {
        if (phase != Phase.EMPTY || bytes == null || bytes.size !in 1..2 * 1024 * 1024) {
            revoke()
            return null
        }
        return try {
            val text = Charsets.UTF_8.newDecoder().decode(ByteBuffer.wrap(bytes)).toString()
            initial = bytes
            phase = Phase.LOADING
            text
        } catch (_: CharacterCodingException) {
            revoke()
            null
        }
    }

    // Some WebView providers intercept their own initial loadDataWithBaseURL
    // request off the main thread. Only serve the bytes accepted above.
    @Synchronized
    fun takeMainFrame(top: Boolean, method: String, scheme: String?): ByteArray? {
        val bytes = initial
        initial = null
        if (bytes == null || !top || method != "GET" || scheme != "data" ||
            (phase != Phase.LOADING && phase != Phase.STARTED)
        ) {
            revoke()
            return null
        }
        return bytes
    }

    // Both the base and history URL are null. The renderer must never leave
    // its local blank page. This URL grants no authority over a source.
    @Synchronized
    private fun advance(url: String?, expected: Phase, next: Phase): Boolean {
        phase = if (url == "about:blank" && phase == expected) next else Phase.CLOSED
        if (phase != Phase.STARTED) initial = null
        return phase == next
    }

    fun started(url: String?) = advance(url, Phase.LOADING, Phase.STARTED)

    fun finished(url: String?) = advance(url, Phase.STARTED, Phase.FINISHED)

    fun painted(url: String?, visible: Boolean) =
        advance(url.takeIf { visible }, Phase.FINISHED, Phase.VISIBLE)

    @Synchronized
    fun current(url: String?, visible: Boolean): Boolean {
        if (!visible || url != "about:blank") revoke()
        return phase == Phase.VISIBLE
    }

    @Synchronized
    fun revoke() {
        initial = null
        phase = Phase.CLOSED
    }
}
