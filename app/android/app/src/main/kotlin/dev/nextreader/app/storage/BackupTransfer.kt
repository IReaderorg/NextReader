package dev.nextreader.app.storage

import java.io.IOException
import java.io.InputStream
import java.io.OutputStream

/** Only accept names created by the reader. Never take paths from a channel. */
internal object BackupTransfer {
    private val archive = Regex("""NextReader-[0-9T-]{15,32}\.nrb""")
    private val staged = Regex("""\.nextreader-[a-f0-9]{32}\.tmp""")
    fun valid(name: String, staging: String) = archive.matches(name) && staged.matches(staging)

    fun copy(source: InputStream, size: Long, open: () -> OutputStream, discard: () -> Unit) {
        try {
            source.use { input ->
                open().use { output ->
                    if (input.copyTo(output, 64 * 1024) != size) throw IOException("Incomplete backup")
                    output.flush()
                }
            }
        } catch (failure: Exception) {
            // Remove only the new document created by this operation.
            runCatching { discard() }
            throw failure
        }
    }
}
