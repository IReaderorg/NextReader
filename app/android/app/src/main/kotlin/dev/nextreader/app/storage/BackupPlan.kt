package dev.nextreader.app.storage

import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.security.MessageDigest
import java.util.UUID

/** Capture on the channel thread, then validate under BackupSchedule's
 * monitor. An activity may still have queued work after its engine closes.
 * A later withdrawal from any engine also retires these in-process requests. */
internal class BackupApproval(private val open: () -> Boolean) {
    private val captured = generation

    fun requireCurrent() = check(open() && captured === generation)

    companion object {
        @Volatile private var generation = Any()

        fun invalidate() { generation = Any() }
    }
}

/** Device-private grant, independent of restored preferences and manual trees. */
internal data class BackupLibrary(val update: Long, val device: Long, val inode: Long) {
    init { require(update > 0 && device >= 0 && inode > 0) }
}

internal data class BackupRow(
    val id: Long, val owner: String?, val folder: String?, val name: String?, val pending: Boolean,
)

internal data class PendingBackup(val id: Long, val token: UUID) {
    // Zero reserves an attempt before entering the provider. It gives no
    // authority to open, publish or clean up any row.
    init { require(id >= 0) }
    val name get() = filename(token)

    fun matches(row: BackupRow, owner: String) =
        id > 0 && row.pending && row.id == id && row.owner == owner &&
            row.folder == FOLDER && row.name == name

    companion object {
        const val FOLDER = "Download/NextReader Backups/"
        fun filename(token: UUID) = "NextReader-$token.nrb"
    }
}

internal data class BackupPlan(
    val job: UUID,
    val library: BackupLibrary,
    val hours: Int,
    val maximum: Int,
    val covers: Boolean,
    val saved: Int = 0,
    val pending: PendingBackup? = null,
    val failed: Boolean = false,
) {
    init {
        require(hours in 6..168 && maximum in 1..30 && saved in 0..maximum)
        require(pending == null || (!failed && saved < maximum))
    }

    val status get() = when {
        failed -> "interrupted"
        saved == maximum -> "full"
        else -> "active"
    }

    fun accepts(worker: UUID, current: BackupLibrary) =
        status == "active" && pending == null && worker == job && current == library

    fun published(row: PendingBackup): BackupPlan {
        check(row.id > 0 && row == pending)
        return copy(saved = saved + 1, pending = null)
    }

    fun interrupted() = copy(failed = true, pending = null)

    fun view() = mapOf(
        "state" to status, "hours" to hours, "maximum" to maximum,
        "saved" to saved, "covers" to covers,
    )

    fun encode(sign: (ByteArray) -> ByteArray): ByteArray {
        val bytes = ByteArrayOutputStream()
        DataOutputStream(bytes).use {
            it.writeInt(VERSION)
            it.writeLong(job.mostSignificantBits)
            it.writeLong(job.leastSignificantBits)
            it.writeLong(library.update)
            it.writeLong(library.device)
            it.writeLong(library.inode)
            it.writeInt(hours)
            it.writeInt(maximum)
            it.writeBoolean(covers)
            it.writeInt(saved)
            it.writeBoolean(failed)
            it.writeBoolean(pending != null)
            if (pending != null) {
                it.writeLong(pending.id)
                it.writeLong(pending.token.mostSignificantBits)
                it.writeLong(pending.token.leastSignificantBits)
            }
        }
        val record = bytes.toByteArray()
        return record + sign(record)
    }

    companion object {
        private const val VERSION = 1
        private const val TAG = 32
        const val MAX_BYTES = 256

        fun create(job: UUID, library: BackupLibrary, request: Map<*, *>): BackupPlan {
            require(request["consent"] == true && request["destination"] == "primaryDownloadsV1")
            return BackupPlan(
                job, library, requireNotNull(request["hours"] as? Int),
                requireNotNull(request["maximum"] as? Int), requireNotNull(request["covers"] as? Boolean),
            )
        }

        fun decode(bytes: ByteArray, sign: (ByteArray) -> ByteArray): BackupPlan {
            require(bytes.size in (TAG + 1)..MAX_BYTES)
            val split = bytes.size - TAG
            val record = bytes.copyOf(split)
            require(MessageDigest.isEqual(bytes.copyOfRange(split, bytes.size), sign(record)))
            return DataInputStream(record.inputStream()).use {
                require(it.readInt() == VERSION)
                val job = UUID(it.readLong(), it.readLong())
                val library = BackupLibrary(it.readLong(), it.readLong(), it.readLong())
                val hours = it.readInt()
                val maximum = it.readInt()
                val covers = it.readBoolean()
                val saved = it.readInt()
                val failed = it.readBoolean()
                val pending = if (it.readBoolean()) {
                    PendingBackup(it.readLong(), UUID(it.readLong(), it.readLong()))
                } else null
                require(it.read() == -1)
                BackupPlan(job, library, hours, maximum, covers, saved, pending, failed)
            }
        }
    }
}
