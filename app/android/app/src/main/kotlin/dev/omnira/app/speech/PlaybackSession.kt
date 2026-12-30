package dev.omnira.app.speech

import java.util.UUID

/** The plugin and service share the main looper. Only the opaque request ID
 * crosses Android's service boundary, even for a restart of the same chapter. */
internal class PlaybackStarts {
    var pending: PendingPlayback? = null
        private set

    fun submit(chapter: Chapter, launch: (String) -> Unit) {
        val next = PendingPlayback(chapter)
        launch(next.requestId) // A rejected start must leave the previous request intact.
        pending = next
    }

    fun take(requestId: String?): PendingPlayback? {
        if (requestId == null || pending?.requestId != requestId) return null
        return cancel()
    }

    fun cancel(): PendingPlayback? = pending.also { pending = null }
}

/** A start command can be paused or have its successor staged before Android
 * delivers it to the service. Keeping them together discards both on Stop. */
internal class PendingPlayback(val chapter: Chapter) {
    val requestId = UUID.randomUUID().toString()
    var playWhenReady = true
    private var queued: Chapter? = null
    private var positionCleared = false

    fun forgetPosition() {
        positionCleared = true
    }

    fun snapshot() = mapOf(
        "id" to chapter.id,
        "title" to chapter.title,
        "offset" to (chapter.offset ?: 0),
        "phase" to if (playWhenReady) "preparing" else "paused",
    )

    fun enqueue(after: String, next: Chapter?) {
        if (chapter.id == after) queued = next
    }

    fun open(saved: PlaybackSession.Bookmark?, ready: Boolean, focus: FocusPolicy): PlaybackSession {
        val session = PlaybackSession(chapter, saved.takeUnless { positionCleared })
        if (positionCleared) session.forgetPosition()
        session.ready = ready
        session.enqueue(chapter.id, queued)
        if (!playWhenReady || !focus.requestPlay()) session.pause()
        return session
    }
}

/** Single-owner session. All mutation happens on the service main looper. */
internal class PlaybackSession(val chapter: Chapter, resume: Bookmark? = null) {
    // The stored position never includes prose, a title, or a Dart-isolate-specific ID.
    data class Bookmark(val key: String, val offset: Int)

    private val key = if (chapter.remember) ListeningPositions.key(chapter) else ""
    private val queue = SpeechQueue(chapter.text, chapter.offset ?: resume?.takeIf {
        chapter.remember && (it.key == key || chapter.slot.isEmpty() && it.key ==
            "${chapter.title.hashCode()}:${chapter.text.length}:${chapter.text.hashCode()}")
    }?.offset ?: 0, chapter.mergeLimit)
    var canSavePosition = chapter.remember
        private set

    fun forgetPosition() {
        canSavePosition = false
    }

    // An initial offset, even an explicit one, is not evidence of playback.
    // A failed start must not overwrite another chapter's bookmark in this book.
    private var cursorConfirmed = false
    fun checkpoint(afterFailure: Boolean): Bookmark? =
        if (canSavePosition && (!afterFailure || cursorConfirmed)) bookmark else null

    val bookmark get() = Bookmark(key, queue.offset)
    val canPrevious get() = queue.canPrevious
    val canNext get() = queue.canNext
    val window get() = queue.window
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
        return PlaybackSession(target.copy(mergeLimit = chapter.mergeLimit)).also {
            it.ready = ready
            if (!playWhenReady) it.pause()
        }
    }

    fun enqueue(afterId: String, next: Chapter?) {
        if (chapter.id != afterId || next?.id == chapter.id) return
        // Only Start carries the grouping preference. Both pending and live
        // enqueues must use that session's limit, including offline zero.
        queued = next?.copy(mergeLimit = chapter.mergeLimit)
    }

    fun enqueueLocal(afterId: String, next: Chapter?): Boolean {
        if (chapter.id != afterId) return false
        if (next == null) {
            clearLocal()
            return true
        }
        if (phase != "speaking" || queued != null || chapter.id == next.id ||
            chapter.renderer != null || next.renderer != null ||
            chapter.slot.isEmpty() || next.slot.isEmpty() || !chapter.remember || !next.remember ||
            chapter.book.isEmpty() || chapter.book != next.book) return false
        queued = next.copy(localOnly = true, mergeLimit = chapter.mergeLimit)
        return true
    }

    fun clearLocal() {
        if (queued?.localOnly == true) queued = null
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
        cursorConfirmed = true
        currentId = null
        preparingAudio = false
        return true
    }

    fun seekTo(id: String, offset: Int): Boolean {
        if (chapter.id != id || !queue.seekTo(offset)) return false
        cursorConfirmed = true
        currentId = null
        preparingAudio = false
        return true
    }

    fun seek(forward: Boolean): Boolean {
        if (!queue.seek(forward)) return false
        cursorConfirmed = true
        currentId = null
        preparingAudio = false
        return true
    }

    fun active(id: String): Boolean = id == currentId

    fun mark(id: String, offset: Int): Boolean {
        if (!queue.markRange(id, offset)) return false
        cursorConfirmed = true
        return true
    }

    // Each event owns fresh fields so the service can append its two values
    // without copying the full cursor map on every range update.
    fun snapshot(deadline: Long = 0L, now: Long = 0L) = LinkedHashMap<String, Any>(16).apply {
        put("offset", queue.offset)
        put("mergedEnd", queue.mergedEnd)
        put("remainingMs", (deadline - now).coerceIn(0L, 7_200_000L).toInt())
        put("phase", phase)
        put("id", chapter.id)
        put("title", chapter.title)
        put("progress", progress)
        put("canPrevious", canPrevious)
        put("canNext", canNext)
    }
}
