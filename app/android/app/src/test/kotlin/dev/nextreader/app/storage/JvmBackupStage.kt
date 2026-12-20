package dev.nextreader.app.storage

import java.io.File
import java.io.InputStream
import java.nio.channels.Channels
import java.nio.channels.FileChannel
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import java.nio.file.StandardOpenOption.READ
import java.nio.file.attribute.BasicFileAttributes

/** Standalone JDK adapter. Android uses lstat and the open descriptor instead. */
internal object JvmBackupStage : BackupStage {
    override fun inspect(file: File): BackupStage.Entry {
        val path = file.toPath()
        val dir = Files.readAttributes(path.parent, BasicFileAttributes::class.java, NOFOLLOW_LINKS)
        require(dir.isDirectory && !dir.isSymbolicLink && !dir.isOther)
        val info = Files.readAttributes(path, BasicFileAttributes::class.java, NOFOLLOW_LINKS)
        require(info.isRegularFile && !info.isSymbolicLink && !info.isOther)
        if ("unix" in path.fileSystem.supportedFileAttributeViews()) {
            require(Files.getAttribute(path, "unix:nlink", NOFOLLOW_LINKS) == 1)
        }
        // Some Windows providers do not supply a fileKey.
        val parent = dir.fileKey() ?: dir.creationTime()
        return BackupStage.Entry(parent to (info.fileKey() ?: info.creationTime()), info.size())
    }

    override fun open(
        file: File,
        consume: (input: InputStream, opened: BackupStage.Entry, detach: () -> Unit) -> Unit,
    ) {
        FileChannel.open(file.toPath(), READ, NOFOLLOW_LINKS).use { channel ->
            val current = inspect(file).copy(size = channel.size())
            Channels.newInputStream(channel).use { input ->
                consume(input, current) { Files.delete(file.toPath()) }
            }
        }
    }
}
