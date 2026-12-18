package dev.nextreader.app.speech

/** Single-owner session. All mutation happens on the service main looper. */
internal class PlaybackSession(val chapter: Chapter, resume: Bookmark? = null) {
    // The stored position never includes prose, a title, or a Dart-isolate-specific ID.
    data class Bookmark(val key: String, val offset: Int)

    private val key = if (chapter.remember) ListeningPositions.key(chapter) else ""
    private val queue = SpeechQueue(chapter.text, chapter.offset ?: resume?.takeIf {
        chapter.remember && (it.key == key || it.key ==
            "${chapter.title.hashCode()}:${chapter.text.length}:${chapter.text.hashCode()}")
    }?.offset ?: 0)
    var canSavePosition = chapter.remember
        private set

    fun forgetPosition() {
        canSavePosition = false
    }

    val bookmark get() = Bookmark(key, queue.offset)
    val canPrevious get() = queue.canPrevious
    val canNext get() = queue.canNext
    private var queued: Chapter? = null
    private var currentId: String? = null
    var preparingAudio: Boolean = false
    var ready: Boolean = false
    var playWhenReady = true
        private set
    val phase: String
        get() = when {
            queue.finished -> "idle"
            !playWhenReady -> "paused"
            !ready || preparingAudio -> "preparing"
            else -> "speaking"
        }
    val progress: Double get() = queue.offset.toDouble() / chapter.text.length

    /** Commit a manual jump only while the expected chapter still owns playback. */
    fun replace(afterId: String, target: Chapter): PlaybackSession? {
        if (chapter.id != afterId || chapter.id == target.id || queue.finished) return null
        return PlaybackSession(target).also {
            it.ready = ready
            if (!playWhenReady) it.pause()
        }
    }

    fun enqueue(afterId: String, next: Chapter?) {
        if (chapter.id == afterId && next?.id != chapter.id) queued = next
    }

    fun takeNextChapter(): Chapter? {
        if (!queue.finished) return null
        return queued.also { queued = null }
    }

    fun pause() {
        playWhenReady = false
        currentId = null
        preparingAudio = false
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
        preparingAudio = false
        return true
    }

    fun seekTo(id: String, offset: Int): Boolean {
        if (chapter.id != id || !queue.seekTo(offset)) return false
        currentId = null
        preparingAudio = false
        return true
    }

    fun seek(forward: Boolean): Boolean {
        if (!queue.seek(forward)) return false
        currentId = null
        preparingAudio = false
        return true
    }

    fun active(id: String): Boolean = id == currentId

    fun mark(id: String, offset: Int): Boolean = queue.markRange(id, offset)

    fun snapshot(deadline: Long = 0L, now: Long = 0L) = mapOf(
        "offset" to queue.offset,
        "remainingMs" to (deadline - now).coerceIn(0L, 7_200_000L).toInt(),
        "phase" to phase,
        "id" to chapter.id,
        "title" to chapter.title,
        "progress" to progress,
        "canPrevious" to canPrevious,
        "canNext" to canNext,
    )
}
