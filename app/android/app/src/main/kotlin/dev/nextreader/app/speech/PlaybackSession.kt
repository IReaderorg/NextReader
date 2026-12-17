package dev.nextreader.app.speech

/** Single-owner session. All mutation happens on the service main looper. */
internal class PlaybackSession(val chapter: Chapter) {
    private val queue = SpeechQueue(chapter.text)
    private var currentId: String? = null
    var ready: Boolean = false
    var playWhenReady = true
        private set
    val phase: String
        get() = when {
            queue.finished -> "idle"
            !playWhenReady -> "paused"
            !ready -> "preparing"
            else -> "speaking"
        }
    val progress: Double get() = queue.offset.toDouble() / chapter.text.length

    fun pause() {
        playWhenReady = false
        currentId = null
        queue.interrupt()
    }

    fun resume() {
        playWhenReady = true
    }

    fun next(): SpeechQueue.Utterance? {
        if (phase != "speaking" || currentId != null) return null
        return queue.begin().also { currentId = it.id }
    }

    fun complete(id: String): Boolean {
        if (!queue.complete(id)) return false
        currentId = null
        return true
    }

    fun active(id: String): Boolean = id == currentId

    fun mark(id: String, offset: Int): Boolean = queue.markRange(id, offset)

    fun snapshot() = mapOf(
        "phase" to phase,
        "id" to chapter.id,
        "title" to chapter.title,
        "progress" to progress,
    )
}
