package dev.nextreader.app.speech

import java.security.MessageDigest

/** Private, bounded, least-recently-used positions. Store only validated
 * digests and UTF-16 offsets. Never persist chapter identifiers or names. */
internal class ListeningPositions {
    private val entries = linkedMapOf<String, PlaybackSession.Bookmark>()
    val any get() = entries.isNotEmpty()

    fun get(book: String) = entries[book]

    fun save(book: String, point: PlaybackSession.Bookmark?) {
        if (!validBook(book)) return
        entries.remove(book)
        if (point == null || !digest(point.key) || point.offset !in 1 until 2_000_000) return
        if (entries.size == LIMIT) entries.remove(entries.keys.first())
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

        fun key(chapter: Chapter): String {
            val hash = MessageDigest.getInstance("SHA-256")
            hash.update("${chapter.title.length}:${chapter.title}".toByteArray())
            val bytes = hash.digest(chapter.text.toByteArray())
            return buildString(64) {
                for (byte in bytes) {
                    append(HEX[(byte.toInt() ushr 4) and 15])
                    append(HEX[byte.toInt() and 15])
                }
            }
        }

        fun decode(value: String): ListeningPositions {
            val result = ListeningPositions()
            if (value.length > 10_240) return result
            for (line in value.lineSequence().take(LIMIT)) {
                val parts = line.split(' ', limit = 4)
                if (parts.size != 3) continue
                val book = if (parts[0] == "-") "" else parts[0]
                val offset = parts[2].toIntOrNull() ?: continue
                result.save(book, PlaybackSession.Bookmark(parts[1], offset))
            }
            return result
        }
    }
}
