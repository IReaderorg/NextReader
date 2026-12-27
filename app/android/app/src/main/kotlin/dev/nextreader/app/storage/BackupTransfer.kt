package dev.nextreader.app.storage

import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream

/** All input bytes were handed to the provider. The document may already exist. */
internal class BackupWriteUnconfirmed(cause: Exception) : IOException("backup.unconfirmed", cause)

/** Platform file operations for one app-private staged backup. The key must
 * identify the containing directory and file independently of their names. */
internal interface BackupStage {
    data class Entry(val key: Any, val size: Long)
    fun inspect(file: File): Entry
    fun open(file: File, consume: (input: InputStream, opened: Entry, detach: () -> Unit) -> Unit)
}

/** Snapshot of one provider-created document, never a directory listing. */
internal class BackupDocument(
    private val id: String?, private val name: String?,
    private val file: Boolean, private val bytes: Long?,
) {
    fun matches(expectedId: String, expectedName: String, written: Long) =
        file && expectedId.isNotBlank() && id == expectedId &&
            name == expectedName && bytes == written
}

/** Only accept names created by the reader. Never take paths from a channel. */
internal object BackupTransfer {
    private class SourceGrew : IOException("Incomplete backup")

    private const val MAX_BYTES = 128L * 1024 * 1024
    private val archive = Regex("""NextReader-[0-9T-]{15,32}\.nrb""")
    private val staged = Regex("""\.nextreader-[a-f0-9]{32}\.tmp""")
    fun valid(name: String, staging: String) = archive.matches(name) && staged.matches(staging)

    // One owner across Activity replacements. The OS releases the lock at process
    // death. Keep it outside the evictable cache and across the Rust write.
    class ManualStages(
        private val files: BackupStage,
        private val directoryKey: (File) -> Any,
    ) : java.io.Closeable {
        private var owner: java.io.RandomAccessFile? = null
        private var identity: Any? = null
        private var origin: Pair<Any, BackupStage.Entry>? = null
        private var lock: java.nio.channels.FileLock? = null

        private fun directory(cache: File): File {
            require(cache.isAbsolute)
            val root = cache.canonicalFile
            require(directoryKey(cache) == directoryKey(root))
            return File(root, "nextreader-manual-backups")
        }

        @Synchronized fun current(cache: File): File {
            val dir = directory(cache)
            check(lock?.isValid == true && directoryKey(dir) == identity)
            return dir
        }

        @Synchronized fun prepare(cache: File, privateDir: File): File {
            val dir = directory(cache)
            val marker = File(privateDir, "nextreader-manual-backups.lock")
            val rootKey = directoryKey(cache)
            if (owner != null) {
                check(lock?.isValid == true && origin == (rootKey to files.inspect(marker)))
                // Only a fresh prepare may recover an evicted directory. An existing
                // child must still match, and live attempts must never be swept.
                if (dir.mkdir()) identity = directoryKey(dir)
                return current(cache)
            }
            if (!marker.exists()) {
                check(!dir.exists()) // Never adopt a pre-existing directory.
                marker.createNewFile()
            }
            val key = files.inspect(marker)
            check(key.size == 0L)
            val handle = java.io.RandomAccessFile(marker, "rw")
            try {
                val claim = checkNotNull(handle.channel.tryLock())
                check(files.inspect(marker) == key)
                check(dir.mkdir() || dir.isDirectory)
                val expected = directoryKey(dir)
                for (stage in checkNotNull(dir.list())) {
                    if (!staged.matches(stage)) continue
                    check(directoryKey(dir) == expected)
                    try {
                        consume(File(dir, stage), files) { _, _ -> }
                    } catch (_: Exception) {
                        // Missing, redirected or unverifiable. Never retry by path.
                    }
                }
                check(directoryKey(dir) == expected)
                origin = rootKey to key
                identity = expected
                lock = claim
                owner = handle
                return dir
            } finally {
                if (owner == null) handle.close()
            }
        }

        @Synchronized override fun close() {
            owner?.close()
            lock = null
            owner = null
        }
    }

    fun useStaged(
        cache: File, name: String, staging: String, files: BackupStage,
        transfer: (InputStream, Long) -> Unit,
    ) {
        require(cache.isAbsolute && valid(name, staging))
        consume(File(cache, staging), files, transfer)
    }

    private fun consume(
        file: File, files: BackupStage, transfer: (InputStream, Long) -> Unit,
    ) {
        val expected = files.inspect(file)
        files.open(file) { input, opened, detach ->
            require(opened == expected && files.inspect(file) == opened)
            // Never reopen or delete the name after handing the descriptor to
            // a provider. Even an invalid length consumes only this exact file.
            detach()
            require(opened.size in 1L..MAX_BYTES)
            transfer(input, opened.size)
        }
    }

    fun copy(
        source: InputStream, size: Long, verified: (Long) -> Boolean,
        open: () -> OutputStream, discard: () -> Unit,
    ) {
        require(size in 1L..MAX_BYTES && verified(0))
        var written = 0L
        var lastWriteStarted = false
        try {
            open().use { output ->
                // Providers can accept the last buffer and still throw. An
                // EOF read can also fail after the declared bytes arrived.
                copyBytes(source, size, output, { true }, { lastWriteStarted = true }) {
                    written = it
                }
                output.flush()
            }
            // Providers can defer updates until close or report unknown size.
            // Neither case grants permission to discard or retry this document.
            check(verified(size))
        } catch (failure: Exception) {
            // Only a positive extra byte proves the bounded copy is partial.
            if (lastWriteStarted && failure !is SourceGrew) throw BackupWriteUnconfirmed(failure)
            // A replacement or unverifiable partial document is not ours to delete.
            runCatching { if (verified(written)) discard() }
            throw failure
        }
    }

    fun stream(source: InputStream, size: Long, output: OutputStream, proceed: () -> Boolean = { true }) {
        copyBytes(source, size, output, proceed) {}
        output.flush()
    }

    private fun copyBytes(
        source: InputStream, size: Long, output: OutputStream,
        proceed: () -> Boolean, beforeLastWrite: () -> Unit = {}, progress: (Long) -> Unit,
    ) {
        require(size in 1L..MAX_BYTES)
        val buffer = ByteArray(64 * 1024)
        var remaining = size
        while (remaining > 0) {
            if (!proceed()) throw IOException("Cancelled")
            val count = source.read(buffer, 0, minOf(remaining, buffer.size.toLong()).toInt())
            if (count <= 0) throw IOException("Incomplete backup")
            if (count.toLong() == remaining) beforeLastWrite()
            output.write(buffer, 0, count)
            remaining -= count
            progress(size - remaining)
        }
        if (source.read() != -1) throw SourceGrew()
    }
}
