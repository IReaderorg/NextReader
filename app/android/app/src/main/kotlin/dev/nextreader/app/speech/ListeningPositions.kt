package dev.nextreader.app.speech

import java.security.MessageDigest

/** Private, bounded, least-recently-used positions. Store only validated
 * digests and UTF-16 offsets. Never persist chapter identifiers or names. */
internal class ListeningPositions {
    private val entries = linkedMapOf<String, PlaybackSession.Bookmark>()
    private var incomplete = false
    val any get() = entries.isNotEmpty()

    fun get(book: String) = entries[book]

    fun saved(chapter: Chapter, legacy: PlaybackSession.Bookmark?): PlaybackSession.Bookmark? {
        if (!chapter.remember) return null
        return entries[chapter.storageBook] ?: legacy?.takeIf { chapter.slot.isEmpty() }
    }

    fun hasPrevious(book: String) = digest(book) && entries.containsKey(book)

    // An automatic start is safe only when every position can be attributed.
    fun hasBookPosition(book: String) = !digest(book) || incomplete ||
        "" in entries || book in entries || (any && currentBook(book) in entries)

    // Explicit, read-only recovery of a book-scoped v2 position. The engine
    // still has to identify the heading in the current library snapshot.
    fun previous(chapter: Chapter): Int? {
        if (!chapter.remember || chapter.slot.isEmpty() || chapter.title.length >= 256) return null
        val point = entries[chapter.book] ?: return null
        return point.offset.takeIf {
            SpeechQueue.validOffset(chapter.text, it) &&
                point.key == fingerprint(chapter.title, chapter.text)
        }
    }

    fun save(chapter: Chapter, point: PlaybackSession.Bookmark?) {
        if (!chapter.remember) return
        save(chapter.storageBook, point, chapter.book.takeIf { chapter.slot.isNotEmpty() })
    }

    fun save(book: String, point: PlaybackSession.Bookmark?, preserve: String? = null) {
        if (!validBook(book)) return
        entries.remove(book)
        if (point == null || !digest(point.key) || point.offset !in 1 until 2_000_000) return
        if (entries.size == LIMIT) entries.remove(entries.keys.first { it != preserve })
        entries[book] = point
    }

    fun encode() = entries.entries.joinToString("\n") { (book, point) ->
        "${book.ifEmpty { "-" }} ${point.key} ${point.offset}"
    }

    companion object {
        private const val LIMIT = 64
        private const val HEX = "0123456789abcdef"
        private fun digest(value: String) = value.length == 64 && value.all { it in HEX }
        fun validBook(value: String) = value.isEmpty() || digest(value)

        fun currentBook(book: String) = fingerprint("nextreader:speech:v3", book)

        fun key(chapter: Chapter) = fingerprint(chapter.slot + chapter.title, chapter.text)

        private fun fingerprint(title: String, text: String): String {
            val hash = MessageDigest.getInstance("SHA-256")
            hash.update("${title.length}:$title".toByteArray())
            val bytes = hash.digest(text.toByteArray())
            return buildString(64) {
                for (byte in bytes) {
                    append(HEX[(byte.toInt() ushr 4) and 15])
                    append(HEX[byte.toInt() and 15])
                }
            }
        }

        fun decode(value: String): ListeningPositions {
            val result = ListeningPositions()
            if (value.isEmpty()) return result
            if (value.length > 10_240) {
                result.incomplete = true
                return result
            }
            var rows = 0
            for (line in value.lineSequence()) {
                rows++
                if (rows > LIMIT) break
                val parts = line.split(' ', limit = 4)
                if (parts.size != 3) continue
                val book = if (parts[0] == "-") "" else parts[0]
                val offset = parts[2].toIntOrNull() ?: continue
                result.save(book, PlaybackSession.Bookmark(parts[1], offset))
            }
            // Tolerant recovery still keeps usable entries for explicit resume.
            result.incomplete = result.entries.size != rows
            return result
        }
    }
}
