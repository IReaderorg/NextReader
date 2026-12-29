package dev.omnira.app.speech

import java.util.concurrent.atomic.AtomicLong

/** Main-thread cursor. A callback may arrive after stop(), even for a different chapter. */
internal class SpeechQueue(
    private val text: String,
    resumeAt: Int = 0,
    private val mergeLimit: Int = 0,
) {
    data class Utterance(val id: String, val text: String, val start: Int)
    data class ParagraphWindow(
        val starts: List<Int>,
        val index: Int,
        val currentParagraph: Int = 0,
        val totalParagraphs: Int = 0,
    )
    lateinit var window: ParagraphWindow
        private set

    private val paragraphStarts: IntArray = indexParagraphs(text)
    val totalParagraphs: Int get() = paragraphStarts.size

    private var active: Utterance? = null
    var mergedEnd = 0
        private set
    var offset = resumeAt.takeIf { it in text.indices } ?: 0
        private set
    val finished: Boolean get() = offset >= text.length

    private var previous = -1
    private var next = text.length
    val canNext: Boolean get() = next < text.length
    val canPrevious: Boolean get() = previous >= 0

    init {
        if (offset > 0 && text[offset].isLowSurrogate()) offset--
        skipSpace()
        if (finished && resumeAt != 0) {
            offset = 0
            skipSpace()
        }
        locateParagraph()
    }

    private fun Char.endsParagraph() = this == '\r' || this == '\n' || this == '\u2028' || this == '\u2029'

    private fun indexParagraphs(source: String): IntArray {
        val starts = ArrayList<Int>()
        var fresh = true
        for (i in source.indices) {
            val ch = source[i]
            if (ch.endsParagraph()) {
                fresh = true
            } else if (fresh && !ch.isWhitespace()) {
                starts.add(i)
                fresh = false
            }
        }
        return starts.toIntArray()
    }

    private fun paragraphNumberAt(start: Int): Int {
        if (paragraphStarts.isEmpty()) return 0
        val found = paragraphStarts.binarySearch(start)
        return if (found >= 0) found + 1 else (-found - 1).coerceIn(1, paragraphStarts.size)
    }

    // Cache neighbors per paragraph. Word callbacks must never rescan an entire chapter.
    private fun locateParagraph() {
        fun startOfParagraph(at: Int): Int {
            var start = at
            while (start > 0 && !text[start - 1].endsParagraph()) start--
            while (start < text.length && text[start].isWhitespace()) start++
            return start
        }
        val start = startOfParagraph(offset)
        var before = start - 1
        while (before >= 0 && text[before].isWhitespace()) before--
        previous = if (before < 0) -1 else startOfParagraph(before)
        next = offset
        while (next < text.length && !text[next].endsParagraph()) next++
        while (next < text.length && text[next].isWhitespace()) next++
        // Media3 checks timeline neighbors before it dispatches a seek.
        // Reuse the cursor's boundaries without sending prose to the session.
        window = ParagraphWindow(
            starts = buildList(3) {
                if (canPrevious) add(previous)
                add(start)
                if (canNext) add(next)
            },
            index = if (canPrevious) 1 else 0,
            currentParagraph = paragraphNumberAt(start),
            totalParagraphs = paragraphStarts.size,
        )
    }

    fun seek(forward: Boolean): Boolean {
        val target = if (forward) next else previous
        return seekTo(target)
    }

    fun seekTo(target: Int): Boolean {
        if (!validOffset(text, target)) return false
        interrupt()
        offset = target
        locateParagraph()
        return true
    }

    fun begin(): Utterance {
        check(!finished)
        val firstEnd = boundary()
        val end = clipEnd(firstEnd)
        mergedEnd = if (end > firstEnd) end else 0
        return Utterance(ids.incrementAndGet().toString(), text.substring(offset, end), offset)
            .also { active = it }
    }

    // Keep each utterance short, so even engines without range events can resume.
    private fun boundary(): Int {
        val end = minOf(text.length, offset + 320)
        var boundary = end
        for (i in offset until end) {
            if (text[i].endsParagraph()) return i
            if (text[i].isWhitespace()) boundary = i
        }
        if (end == text.length) return end
        if (text[boundary - 1].isHighSurrogate()) boundary--
        return boundary
    }

    // Append only whole paragraphs, without rewriting separators. Engines
    // reporting word boundaries therefore keep absolute UTF-16 offsets.
    private fun clipEnd(firstEnd: Int): Int {
        val limit = minOf(text.length, offset + mergeLimit.coerceIn(0, 300))
        var end = firstEnd
        var i = end
        while (i < limit) {
            while (i < limit && text[i].isWhitespace()) i++
            if (i == limit) break
            while (i < limit && !text[i].endsParagraph()) i++
            if (i < text.length && !text[i].endsParagraph()) break
            end = i
        }
        return end
    }

    fun markRange(id: String, start: Int): Boolean {
        val part = active ?: return false
        if (id != part.id || start !in part.text.indices) return false
        if (part.start + start < offset || part.text[start].isLowSurrogate()) return false
        if (part.text[start].isWhitespace()) return false
        mergedEnd = 0
        offset = part.start + start
        if (offset >= next) locateParagraph()
        return true
    }

    fun interrupt() {
        mergedEnd = 0
        active = null
    }

    fun complete(id: String): Boolean {
        val part = active ?: return false
        if (part.id != id) return false
        offset = part.start + part.text.length
        active = null
        mergedEnd = 0
        skipSpace()
        if (offset >= next && !finished) locateParagraph()
        return true
    }

    private fun skipSpace() {
        while (!finished && text[offset].isWhitespace()) offset++
    }

    companion object {
        private val ids = AtomicLong()
        fun validOffset(text: String, target: Int): Boolean =
            target in text.indices && !text[target].isLowSurrogate() && !text[target].isWhitespace()
    }
}
