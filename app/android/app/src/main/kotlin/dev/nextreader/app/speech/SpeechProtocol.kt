package dev.nextreader.app.speech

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
) {
    val storageBook = if (slot.isEmpty()) book else ListeningPositions.currentBook(book)
    // The local controls still need the exact title. Only Media3 uses this value.
    val mediaTitle get() = if (remember) title else "Omnira"

    companion object {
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
            return Chapter(id, title.take(256), text, offset, book, remember, renderer, slot, mergeLimit)
        }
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
