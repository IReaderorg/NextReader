package dev.omnira.app.speech

/** A replacement Flutter engine may attach before the old one detaches.
 * Retire its event stream first, then use its own channel for renderer release. */
internal class SpeechChannels<C : Any, E : Any>(private val retire: () -> Unit) {
    var channel: C? = null
        private set
    var events: E? = null
        private set

    fun owns(owner: C): Boolean = channel === owner

    fun attach(owner: C) {
        if (owns(owner)) return
        channel?.let(::detach)
        channel = owner
    }

    fun detach(owner: C) {
        if (!owns(owner)) return
        events = null
        try {
            retire()
        } finally {
            channel = null
        }
    }

    fun listen(owner: C, stream: E?): Boolean {
        if (!owns(owner)) return false
        events = stream
        return true
    }
}

internal data class Chapter(
    val id: String,
    val title: String,
    val text: String,
    val offset: Int? = null,
    val book: String = "",
    val remember: Boolean = true,
    val renderer: String? = null,
    val slot: String = "",
    val mergeLimit: Int = 0,
    // Set only by the guarded local queue, never by a start request.
    val localOnly: Boolean = false,
    val bookTitle: String = "",
    val chapterTitle: String = "",
    val cover: ByteArray? = null,
    val bookId: Int? = null,
    val chapterIndex: Int? = null,
) {
    val storageBook = if (slot.isEmpty()) book else ListeningPositions.currentBook(book)
    // The local controls still need the exact title. Only Media3 uses these values.
    val mediaTitle get() = if (!remember) "Omnira" else chapterTitle.ifBlank { title }
    val mediaBookTitle get() = if (!remember) "" else bookTitle.trim()
    val mediaCover get() = if (!remember) null else cover

    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is Chapter) return false
        return id == other.id &&
            title == other.title &&
            text == other.text &&
            offset == other.offset &&
            book == other.book &&
            remember == other.remember &&
            renderer == other.renderer &&
            slot == other.slot &&
            mergeLimit == other.mergeLimit &&
            localOnly == other.localOnly &&
            bookTitle == other.bookTitle &&
            chapterTitle == other.chapterTitle &&
            bookId == other.bookId &&
            chapterIndex == other.chapterIndex &&
            ((cover == null && other.cover == null) ||
                (cover != null && other.cover != null && cover.contentEquals(other.cover)))
    }

    override fun hashCode(): Int {
        var result = id.hashCode()
        result = 31 * result + title.hashCode()
        result = 31 * result + text.hashCode()
        result = 31 * result + (offset ?: 0)
        result = 31 * result + book.hashCode()
        result = 31 * result + remember.hashCode()
        result = 31 * result + (renderer?.hashCode() ?: 0)
        result = 31 * result + slot.hashCode()
        result = 31 * result + mergeLimit
        result = 31 * result + localOnly.hashCode()
        result = 31 * result + bookTitle.hashCode()
        result = 31 * result + chapterTitle.hashCode()
        result = 31 * result + (bookId ?: 0)
        result = 31 * result + (chapterIndex ?: 0)
        result = 31 * result + (cover?.contentHashCode() ?: 0)
        return result
    }

    companion object {
        private const val MAX_COVER_BYTES = 4 * 1024 * 1024

        fun from(args: Map<*, *>): Chapter {
            val id = args["id"] as? String
            val title = args["title"] as? String
            val text = args["text"] as? String
            require(!id.isNullOrBlank() && id.length <= 128)
            require(title != null)
            require(text != null && text.length <= 2_000_000 && text.isNotBlank()) {
                "Choose a non-empty chapter under two million characters."
            }
            val offset = if ("offset" in args) requireNotNull(args["offset"] as? Int) else null
            require(offset == null || SpeechQueue.validOffset(text, offset))
            val book = if ("book" in args) requireNotNull(args["book"] as? String) else ""
            val remember = if ("remember" in args) requireNotNull(args["remember"] as? Boolean) else true
            require(ListeningPositions.validBook(book))
            val renderer = if ("renderer" in args) requireNotNull(args["renderer"] as? String) else null
            require(renderer == null || renderer.matches(Regex("[0-9a-f]{32}")))
            val slot = if ("slot" in args) {
                val value = requireNotNull(args["slot"] as? String)
                require(remember && book.isNotEmpty() && value.isNotEmpty() &&
                    ListeningPositions.validBook(value))
                value
            } else ""
            val mergeLimit = (args["mergeLimit"] as? Int ?: 0).coerceIn(0, 300)
            val bookTitle = if (remember) (args["bookTitle"] as? String ?: "").take(256) else ""
            val chapterTitle = if (remember) (args["chapterTitle"] as? String ?: "").take(256) else ""
            val rawCover = if (remember) args["cover"] as? ByteArray else null
            val cover = rawCover?.takeIf { it.isNotEmpty() && it.size <= MAX_COVER_BYTES }
            val bookId = if (remember) (args["bookId"] as? Number)?.toInt()?.takeIf { it > 0 } else null
            val chapterIndex = if (remember && bookId != null) {
                (args["chapterIndex"] as? Number)?.toInt()?.takeIf { it >= 0 }
            } else null
            return Chapter(
                id = id,
                title = title.take(256),
                text = text,
                offset = offset,
                book = book,
                remember = remember,
                renderer = renderer,
                slot = slot,
                mergeLimit = mergeLimit,
                bookTitle = bookTitle,
                chapterTitle = chapterTitle,
                cover = cover,
                bookId = bookId,
                chapterIndex = chapterIndex,
            )
        }
    }
}

internal fun ttsSessionUri(chapter: Chapter?): String {
    val bookId = chapter?.takeIf { it.remember }?.bookId
    return if (bookId != null && bookId > 0) {
        val chapterIdx = chapter.chapterIndex ?: 0
        "omnira://tts/$bookId/$chapterIdx"
    } else {
        "omnira://tts"
    }
}

internal fun notificationSubtitle(
    chapter: Chapter,
    currentParagraph: Int,
    totalParagraphs: Int,
): String {
    if (!chapter.remember) return "Omnira"
    val progress = if (totalParagraphs > 0 && currentParagraph > 0) {
        "$currentParagraph / $totalParagraphs"
    } else {
        ""
    }
    val book = chapter.mediaBookTitle
    return when {
        progress.isNotEmpty() && book.isNotEmpty() -> "$progress · $book"
        progress.isNotEmpty() -> progress
        book.isNotEmpty() -> book
        else -> "Omnira"
    }
}

/** A voice name alone cannot identify its provider. Only an unbound
 * preference may use Android's default client. */
internal fun acceptsSpeechClient(requested: String, explicit: String?, fellBack: Boolean): Boolean =
    !fellBack && (if (requested.isEmpty()) explicit == null else explicit == requested)

internal data class DeviceVoice(
    val id: String,
    val tag: String,
    val language: String,
    val online: Boolean,
    val installed: Boolean = true,
) {
    fun matches(actual: DeviceVoice?): Boolean =
        actual != null && id == actual.id && tag == actual.tag &&
            installed && actual.installed && online == actual.online
}

internal data class SpeechOptions(
    val rate: Float = 1f,
    val voice: String = "",
    val minutes: Int = 0,
    val pitch: Float = 1f,
    val engine: String = "",
    val online: Boolean = false,
) {
    /** Never consent implicitly to sending prose through a network voice. */
    fun selectVoice(choices: List<DeviceVoice>, defaultId: String?): DeviceVoice? {
        val available = choices.filter { it.installed }
        if (voice.isNotEmpty()) {
            return available.firstOrNull { it.id == voice && (!it.online || online && engine.isNotEmpty()) }
        }
        val preferred = choices.firstOrNull { it.id == defaultId }
        return preferred?.takeIf { it.installed && !it.online }
            ?: available.firstOrNull { !it.online && (preferred == null || it.tag == preferred.tag) }
    }

    fun update(args: Map<*, *>): SpeechOptions {
        val selected = args["engine"] as? String ?: engine
        val id = args["voice"] as? String ?: if (engine == selected) voice else ""
        val result = copy(
            rate = (args["rate"] as? Number)?.toFloat() ?: rate,
            pitch = (args["pitch"] as? Number)?.toFloat() ?: pitch,
            engine = selected,
            voice = id,
            online = args["online"] as? Boolean ?: (online && selected == engine && id == voice),
            minutes = args["minutes"] as? Int ?: minutes,
        )
        require(result.rate in 0.5f..2f && result.pitch in 0.5f..2f)
        require(result.minutes in 0..120 && result.voice.length <= 512)
        require(result.engine.length <= 255 && (!result.online || selected.isNotBlank() && id.isNotBlank()))
        return result
    }
}
