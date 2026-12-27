package dev.nextreader.app.storage

import android.os.Process
import android.system.Os
import android.system.OsConstants
import android.system.StructStat
import java.io.File
import java.io.FileInputStream
import java.io.InputStream

internal fun StructStat.isPrivateRegular() =
    OsConstants.S_ISREG(st_mode) && st_nlink == 1L && st_uid == Process.myUid()

/** The cache is app-owned. Never follow or open a redirected, shared or
 * special file, even if the entry changes after the first inspection. */
internal object AndroidBackupStage : BackupStage {
    val manual = BackupTransfer.ManualStages(this, ::cacheKey)

    fun prepare(cache: File): String {
        require(cache.isAbsolute)
        val key = cacheKey(cache)
        val canonical = cache.canonicalFile
        require(cacheKey(canonical) == key)
        return canonical.path
    }

    private fun cacheKey(cache: File): Pair<Long, Long> {
        val dir = Os.lstat(cache.path)
        require(OsConstants.S_ISDIR(dir.st_mode) && dir.st_uid == Process.myUid())
        return dir.st_dev to dir.st_ino
    }

    private fun entry(file: File, stat: StructStat): BackupStage.Entry {
        require(stat.isPrivateRegular())
        val key = cacheKey(requireNotNull(file.parentFile)) to (stat.st_dev to stat.st_ino)
        return BackupStage.Entry(key, stat.st_size)
    }

    override fun inspect(file: File) = entry(file, Os.lstat(file.path))

    override fun open(
        file: File,
        consume: (input: InputStream, opened: BackupStage.Entry, detach: () -> Unit) -> Unit,
    ) {
        val flags = OsConstants.O_RDONLY or OsConstants.O_NOFOLLOW or OsConstants.O_NONBLOCK
        val fd = Os.open(file.path, flags, 0)
        try {
            val current = entry(file, Os.fstat(fd))
            FileInputStream(fd).use { input ->
                consume(input, current) {
                    check(file.delete())
                    check(Os.fstat(fd).st_nlink == 0L)
                }
            }
        } finally {
            // FileInputStream borrows a caller-provided descriptor on Android.
            if (fd.valid()) Os.close(fd)
        }
    }
}
