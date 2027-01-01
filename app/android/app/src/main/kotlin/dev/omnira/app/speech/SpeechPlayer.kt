package dev.omnira.app.speech

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.Player
import androidx.media3.common.SimpleBasePlayer
import androidx.media3.common.util.UnstableApi
import com.google.common.util.concurrent.Futures
import com.google.common.util.concurrent.ListenableFuture
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors

/** Maps speech to a real Media3 session, without playing a silent audio track. */
@UnstableApi
internal class SpeechPlayer(
    private val setPlaying: (Boolean) -> Unit,
    private val seek: (Boolean) -> Unit,
    private val stopPlayback: () -> Unit,
) : SimpleBasePlayer(Looper.getMainLooper()) {
    private val main = Handler(Looper.getMainLooper())
    private val artworkExecutor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "omnira-tts-art").apply { isDaemon = true }
    }
    private val defaults = Player.Commands.Builder().addAll(
        Player.COMMAND_PLAY_PAUSE,
        Player.COMMAND_STOP,
        Player.COMMAND_RELEASE,
        Player.COMMAND_GET_METADATA,
        Player.COMMAND_GET_CURRENT_MEDIA_ITEM,
        Player.COMMAND_GET_TIMELINE,
    ).build()
    private var commands = defaults
    private var currentChapter: Chapter? = null
    private var chapterId: String? = null
    private var mediaTitle: String? = null
    private var mediaBookTitle: String? = null
    private var artworkSource: ByteArray? = null
    private var artworkBytes: ByteArray? = null
    private var artworkGeneration = 0L
    private var lastSubtitleUpdate = 0L
    private var paragraphWindow: SpeechQueue.ParagraphWindow? = null
    private var canPrevious = false
    private var canNext = false
    private var items: List<MediaItemData> = emptyList()
    private var status: String = "idle"
    private var suspended = false

    private fun prepareArtwork(raw: ByteArray?): ByteArray? {
        if (raw == null || raw.isEmpty()) return null
        return runCatching {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(raw, 0, raw.size, bounds)
            val width = bounds.outWidth
            val height = bounds.outHeight
            if (width <= 0 || height <= 0) return@runCatching null
            var sample = 1
            val maxDim = 256
            while ((width / sample) > maxDim * 2 || (height / sample) > maxDim * 2) {
                sample *= 2
            }
            val decoded = BitmapFactory.decodeByteArray(
                raw,
                0,
                raw.size,
                BitmapFactory.Options().apply { inSampleSize = sample },
            ) ?: return@runCatching null
            val scaled = try {
                val longest = maxOf(decoded.width, decoded.height)
                if (longest > maxDim) {
                    val ratio = maxDim.toFloat() / longest.toFloat()
                    Bitmap.createScaledBitmap(
                        decoded,
                        (decoded.width * ratio).toInt().coerceAtLeast(1),
                        (decoded.height * ratio).toInt().coerceAtLeast(1),
                        true,
                    )
                } else {
                    decoded
                }
            } finally {
                // Recycled below if a separate scaled bitmap was created.
            }
            try {
                val out = ByteArrayOutputStream()
                if (!scaled.compress(Bitmap.CompressFormat.JPEG, 75, out)) null
                else out.toByteArray().takeIf { it.isNotEmpty() }
            } finally {
                if (scaled !== decoded) scaled.recycle()
                decoded.recycle()
            }
        }.getOrNull()
    }

    private fun createMedia(
        chapter: Chapter,
        target: SpeechQueue.ParagraphWindow,
        artwork: ByteArray?,
    ): Pair<MediaItem, MediaMetadata> {
        val subtitle = notificationSubtitle(
            chapter,
            target.currentParagraph,
            target.totalParagraphs,
        )
        val metadata = MediaMetadata.Builder()
            .setTitle(chapter.mediaTitle)
            .setArtist(subtitle)
            .setSubtitle(subtitle)
            .apply {
                val book = chapter.mediaBookTitle
                if (book.isNotEmpty()) setAlbumTitle(book)
                if (artwork != null) {
                    setArtworkData(artwork, MediaMetadata.PICTURE_TYPE_FRONT_COVER)
                }
            }
            .setMediaType(MediaMetadata.MEDIA_TYPE_AUDIO_BOOK_CHAPTER)
            .build()
        val media = MediaItem.Builder()
            .setMediaId(chapter.id)
            .setMediaMetadata(metadata)
            .build()
        return media to metadata
    }

    private fun buildItems(
        chapter: Chapter,
        target: SpeechQueue.ParagraphWindow,
        artwork: ByteArray?,
    ): List<MediaItemData> {
        val (activeMedia, activeMetadata) = createMedia(chapter, target, artwork)
        // Attach cover artwork only to the active item so Media3 does not
        // serialize duplicate cover payloads across Binder for prev/next slots.
        val (neighborMedia, neighborMetadata) = if (artwork != null && target.starts.size > 1) {
            createMedia(chapter, target, null)
        } else {
            activeMedia to activeMetadata
        }
        return target.starts.mapIndexed { idx, start ->
            val current = idx == target.index
            MediaItemData.Builder("${chapter.id}:$start")
                .setMediaItem(if (current) activeMedia else neighborMedia)
                .setMediaMetadata(if (current) activeMetadata else neighborMetadata)
                .build()
        }
    }

    fun update(playback: PlaybackSession?, resumeOnFocus: Boolean = false) {
        val chapter = playback?.chapter
        val target = playback?.window
        val nextStatus = playback?.phase ?: "idle"
        val nextSuspended = nextStatus == "paused" && resumeOnFocus
        val nextPrev = playback?.canPrevious == true
        val nextNext = playback?.canNext == true
        val windowChanged = target != paragraphWindow
        val nextCover = chapter?.mediaCover
        val coverChanged = (nextCover == null) != (artworkSource == null) ||
            (nextCover != null && artworkSource != null && !nextCover.contentEquals(artworkSource))
        val chapterChanged = chapter?.id != chapterId ||
            chapter?.mediaTitle != mediaTitle ||
            chapter?.mediaBookTitle != mediaBookTitle ||
            coverChanged
        val navChanged = nextPrev != canPrevious ||
            nextNext != canNext ||
            target?.index != paragraphWindow?.index
        val stateChanged = nextStatus != status || nextSuspended != suspended
        // Word offsets and utterance boundaries within one paragraph do not
        // change Media3's playlist, commands or playback state.
        if (playback != null && !chapterChanged && !windowChanged && !stateChanged && !navChanged) {
            return
        }
        // Throttle paragraph-counter-only subtitle updates so rapid short
        // dialogue paragraphs do not trigger SystemUI notification IPC storms.
        val now = SystemClock.elapsedRealtime()
        if (playback != null && !chapterChanged && !stateChanged && !navChanged &&
            now - lastSubtitleUpdate < 2_500L) {
            return
        }
        currentChapter = chapter
        if (chapter == null || target == null) {
            artworkGeneration++
            artworkSource = null
            artworkBytes = null
            items = emptyList()
        } else if (chapterChanged || windowChanged) {
            if (coverChanged) {
                val gen = ++artworkGeneration
                artworkSource = nextCover
                artworkBytes = null
                if (nextCover != null) {
                    val coverCopy = nextCover
                    artworkExecutor.execute {
                        val prepared = prepareArtwork(coverCopy)
                        main.post {
                            if (gen != artworkGeneration) return@post
                            val activeChapter = currentChapter ?: return@post
                            val activeWindow = paragraphWindow ?: return@post
                            artworkBytes = prepared
                            if (prepared != null) {
                                items = buildItems(activeChapter, activeWindow, prepared)
                                invalidateState()
                            }
                        }
                    }
                }
            }
            items = buildItems(chapter, target, artworkBytes)
            lastSubtitleUpdate = now
        }
        chapterId = chapter?.id
        mediaTitle = chapter?.mediaTitle
        mediaBookTitle = chapter?.mediaBookTitle
        if (windowChanged || navChanged) {
            // The window index and its neighbors determine both skip commands.
            paragraphWindow = target
            canPrevious = nextPrev
            canNext = nextNext
            commands = defaults.buildUpon().apply {
                if (nextPrev) {
                    add(Player.COMMAND_SEEK_TO_PREVIOUS)
                    add(Player.COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM)
                }
                if (nextNext) {
                    add(Player.COMMAND_SEEK_TO_NEXT)
                    add(Player.COMMAND_SEEK_TO_NEXT_MEDIA_ITEM)
                }
            }.build()
        }
        status = nextStatus
        suspended = nextSuspended
        invalidateState()
    }

    override fun getState(): State {
        val mode = when (status) {
            "preparing" -> Player.STATE_BUFFERING
            "paused", "speaking" -> Player.STATE_READY
            else -> Player.STATE_IDLE
        }
        return State.Builder()
            .setAvailableCommands(commands)
            .setPlaylist(items)
            .apply { this@SpeechPlayer.paragraphWindow?.let { setCurrentMediaItemIndex(it.index) } }
            .setPlaybackState(mode)
            .setPlaybackSuppressionReason(
                if (suspended) Player.PLAYBACK_SUPPRESSION_REASON_TRANSIENT_AUDIO_FOCUS_LOSS
                else Player.PLAYBACK_SUPPRESSION_REASON_NONE,
            )
            .setPlayWhenReady(
                suspended || status == "preparing" || status == "speaking",
                Player.PLAY_WHEN_READY_CHANGE_REASON_USER_REQUEST,
            ).build()
    }

    override fun handleSetPlayWhenReady(playWhenReady: Boolean): ListenableFuture<*> {
        setPlaying(playWhenReady)
        return Futures.immediateVoidFuture()
    }

    override fun handleSeek(
        mediaItemIndex: Int,
        positionMs: Long,
        seekCommand: Int,
    ): ListenableFuture<*> {
        when (seekCommand) {
            Player.COMMAND_SEEK_TO_PREVIOUS,
            Player.COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM -> seek(false)
            Player.COMMAND_SEEK_TO_NEXT,
            Player.COMMAND_SEEK_TO_NEXT_MEDIA_ITEM -> seek(true)
        }
        return Futures.immediateVoidFuture()
    }

    override fun handleStop(): ListenableFuture<*> {
        stopPlayback()
        return Futures.immediateVoidFuture()
    }

    override fun handleRelease(): ListenableFuture<*> {
        artworkGeneration++
        artworkExecutor.shutdownNow()
        return Futures.immediateVoidFuture()
    }
}
