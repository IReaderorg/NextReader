package dev.omnira.app.storage

import androidx.annotation.Keep

/** Same cdylib and queue as Flutter. No second database or engine process. */
@Keep
internal object NativeDownloads {
    const val ARM = 1
    const val PAUSE = 2
    const val CAN_ENABLE = 3
    const val PENDING = 4
    const val REVOKE = 5

    const val IDLE = 0
    const val COMPLETE = 1
    const val CONTINUE = 2
    const val RETRY = 3

    val available: Boolean by lazy {
        runCatching {
            System.loadLibrary("omnira_engine")
            protocol() == 1
        }.getOrDefault(false)
    }

    private external fun protocol(): Int

    external fun session(root: String, previous: Long): Long

    external fun alertRevision(): Long

    external fun quietHours(root: String): IntArray?

    private external fun control(root: String, epoch: Long, action: Int): Int

    enum class Notice(val code: Int, val key: String) {
        PAUSE(1, "pause"), RESUME(2, "resume"), CANCEL(3, "cancel"), CANCEL_PAUSED(4, "cancelPaused");

        val paused get() = this == RESUME || this == CANCEL_PAUSED
    }

    private external fun noticeControl(root: String, epoch: Long, run: Long, action: Int): Int

    fun notice(root: String, epoch: Long, run: Long, action: Notice): Boolean {
        check(available)
        return when (noticeControl(root, epoch, run, action.code)) {
            0 -> false
            1 -> true
            else -> error("downloads.storage")
        }
    }

    fun command(root: String, epoch: Long, action: Int): Boolean {
        check(available)
        return when (control(root, epoch, action)) {
            0 -> false
            1 -> true
            else -> error("downloads.storage")
        }
    }

    external fun interrupt(id: Long)

    external fun periodicControl(
        root: String, epoch: Long, action: Int, filter: Int, skipEmpty: Boolean, queueNew: Boolean,
    ): Int

    external fun periodicSlice(
        root: String, epoch: Long, id: Long, wifiOnly: Boolean, device: String, observer: LibraryWorker,
    ): Int

    external fun runSlice(
        root: String,
        epoch: Long,
        id: Long,
        wifiOnly: Boolean,
        device: String,
        observer: DownloadWorker,
    ): Int
}
