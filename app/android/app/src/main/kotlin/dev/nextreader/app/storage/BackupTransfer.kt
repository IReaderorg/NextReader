package dev.nextreader.app.storage

import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream

/** Only accept names created by the reader. Never take paths from a channel. */
internal object BackupTransfer {
    private val archive = Regex("""NextReader-[0-9T-]{15,32}\.nrb""")
    private val staged = Regex("""\.nextreader-[a-f0-9]{32}\.tmp""")
    fun valid(name: String, staging: String) = archive.matches(name) && staged.matches(staging)

    // The activity can close before the worker replies to Flutter.
    fun useStaged(cache: File, name: String, staging: String, transfer: (InputStream, Long) -> Unit) {
        require(valid(name, staging))
        val file = File(cache.canonicalFile, staging)
        require(file.isFile && file.canonicalFile == file.absoluteFile)
        var removed = false
        try {
            val size = file.length()
            require(size in 1L..128L * 1024 * 1024)
            file.inputStream().use { input ->
                // Android retains the open descriptor after unlink. Even a
                // process exit during a long provider copy leaves no cache entry.
                removed = file.delete()
                transfer(input, size)
            }
        } finally {
            if (!removed) runCatching {
                if (file.isFile && file.canonicalFile == file.absoluteFile) file.delete()
            }
        }
    }

    fun copy(source: InputStream, size: Long, open: () -> OutputStream, discard: () -> Unit) {
        try {
            open().use { output ->
                val buffer = ByteArray(64 * 1024)
                var remaining = size
                while (remaining > 0) {
                    val count = source.read(buffer, 0, minOf(remaining, buffer.size.toLong()).toInt())
                    if (count <= 0) throw IOException("Incomplete backup")
                    output.write(buffer, 0, count)
                    remaining -= count
                }
                if (source.read() != -1) throw IOException("Incomplete backup")
                output.flush()
            }
        } catch (failure: Exception) {
            // Remove only the new document created by this operation.
            runCatching { discard() }
            throw failure
        }
    }
}
