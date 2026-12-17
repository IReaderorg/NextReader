package dev.nextreader.app.speech

import java.util.concurrent.atomic.AtomicLong

/** Main-thread cursor. A callback may arrive after stop(), even for a different chapter. */
internal class SpeechQueue(private val text: String) {
    data class Utterance(val id: String, val text: String, val start: Int)

    private var active: Utterance? = null
    var offset = 0
        private set
    val finished: Boolean get() = offset >= text.length

    init {
        skipSpace()
    }

    fun begin(): Utterance {
        check(!finished)
        val end = boundary()
        return Utterance(ids.incrementAndGet().toString(), text.substring(offset, end), offset)
            .also { active = it }
    }

    // Keep each utterance short, so even engines without range events can resume.
    private fun boundary(): Int {
        val end = minOf(text.length, offset + 320)
        var boundary = end
        for (i in offset until end) {
            if (text[i] == '\n' || text[i] == '\r') return i
            if (text[i].isWhitespace()) boundary = i
        }
        if (end == text.length) return end
        if (text[boundary - 1].isHighSurrogate()) boundary--
        return boundary
    }

    fun markRange(id: String, start: Int): Boolean {
        val part = active ?: return false
        if (id != part.id || start !in part.text.indices) return false
        offset = part.start + start
        return true
    }

    fun interrupt() {
        active = null
    }

    fun complete(id: String): Boolean {
        val part = active ?: return false
        if (part.id != id) return false
        offset = part.start + part.text.length
        active = null
        skipSpace()
        return true
    }

    private fun skipSpace() {
        while (!finished && text[offset].isWhitespace()) offset++
    }

    private companion object {
        val ids = AtomicLong()
    }
}
