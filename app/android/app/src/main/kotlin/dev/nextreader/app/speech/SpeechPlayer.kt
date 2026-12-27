package dev.nextreader.app.speech

import android.os.Looper
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.Player
import androidx.media3.common.SimpleBasePlayer
import androidx.media3.common.util.UnstableApi
import com.google.common.util.concurrent.Futures
import com.google.common.util.concurrent.ListenableFuture

/** Maps speech to a real Media3 session, without playing a silent audio track. */
@UnstableApi
internal class SpeechPlayer(
    private val setPlaying: (Boolean) -> Unit,
    private val seek: (Boolean) -> Unit,
    private val stopPlayback: () -> Unit,
) : SimpleBasePlayer(Looper.getMainLooper()) {
    private val defaults = Player.Commands.Builder().addAll(
        Player.COMMAND_PLAY_PAUSE,
        Player.COMMAND_STOP,
        Player.COMMAND_RELEASE,
        Player.COMMAND_GET_METADATA,
        Player.COMMAND_GET_CURRENT_MEDIA_ITEM,
        Player.COMMAND_GET_TIMELINE,
    ).build()
    private var commands = defaults
    private var chapterId: String? = null
    private var mediaTitle: String? = null
    private var description: Pair<MediaItem, MediaMetadata>? = null
    private var paragraphWindow: SpeechQueue.ParagraphWindow? = null
    private var items: List<MediaItemData> = emptyList()
    private var status: String = "idle"
    private var suspended = false

    private fun createMedia(chapter: Chapter): Pair<MediaItem, MediaMetadata> {
        val metadata = MediaMetadata.Builder()
            .setTitle(chapter.mediaTitle)
            .setArtist("Omnira")
            .setMediaType(MediaMetadata.MEDIA_TYPE_AUDIO_BOOK_CHAPTER)
            .build()
        val media = MediaItem.Builder()
            .setMediaId(chapter.id)
            .setMediaMetadata(metadata)
            .build()
        return media to metadata
    }

    fun update(playback: PlaybackSession?, resumeOnFocus: Boolean = false) {
        val chapter = playback?.chapter
        val target = playback?.window
        val nextStatus = playback?.phase ?: "idle"
        val nextSuspended = nextStatus == "paused" && resumeOnFocus
        val windowChanged = target != paragraphWindow
        val chapterChanged = chapter?.id != chapterId || chapter?.mediaTitle != mediaTitle
        // Word offsets and utterance boundaries within one paragraph do not
        // change Media3's playlist, commands or playback state.
        if (playback != null && !chapterChanged && !windowChanged &&
            nextStatus == status && nextSuspended == suspended) return
        if (chapter == null || target == null) {
            description = null
            items = emptyList()
        } else if (chapterChanged || windowChanged) {
            val (media, metadata) = description?.takeUnless { chapterChanged }
                ?: createMedia(chapter).also { description = it }
            // A paragraph step normally keeps two of the three immutable
            // items. Only reuse entries with the same chapter and exact start.
            val oldStarts = if (chapterChanged) null else paragraphWindow?.starts
            val previousItems = items
            items = target.starts.map { start ->
                val previous = oldStarts?.indexOf(start) ?: -1
                if (previous >= 0) return@map previousItems[previous]
                MediaItemData.Builder("${chapter.id}:$start")
                    .setMediaItem(media)
                    .setMediaMetadata(metadata)
                    .build()
            }
        }
        chapterId = chapter?.id
        mediaTitle = chapter?.mediaTitle
        if (windowChanged) {
            // The window index and its neighbors determine both skip commands.
            paragraphWindow = target
            commands = defaults.buildUpon().apply {
                if (playback?.canPrevious == true) {
                    add(Player.COMMAND_SEEK_TO_PREVIOUS)
                    add(Player.COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM)
                }
                if (playback?.canNext == true) {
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

    override fun handleRelease(): ListenableFuture<*> = Futures.immediateVoidFuture()
}
