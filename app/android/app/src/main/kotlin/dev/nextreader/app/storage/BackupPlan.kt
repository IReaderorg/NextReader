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

    private fun current() = open() && captured === generation

    // A keyguard or profile read can finish after the activity closes.
    fun requireCurrent(permitted: () -> Boolean = { true }) =
        check(current() && permitted() && current())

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

internal data class SavedBackup(
    val row: PendingBackup,
    val publishedAt: Long,
    val size: Long,
    val generation: Long,
    val digest: String,
) {
    init {
        require(row.id > 0 && publishedAt > 0 && size in 1L..134217728L && generation > 0)
        require(digest.length == 64 && digest.all { it in '0'..'9' || it in 'a'..'f' })
    }

    // A provider read can block through worker cancellation or session loss.
    // Check authority after inspecting the replacement, just before Trash.
    fun canRetireFor(
        newest: SavedBackup, unchanged: (SavedBackup) -> Boolean, proceed: () -> Boolean,
    ) = row.id != newest.row.id && row.token != newest.row.token &&
        unchanged(newest) && proceed()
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
    val rolling: Boolean = false,
    val days: Int = 0,
    val mib: Int = 0,
    val copies: List<SavedBackup> = emptyList(),
) {
    init {
        require(hours in 6..168 && maximum in 1..30 && saved in 0..maximum)
        require(pending == null || (!failed && (rolling || saved < maximum)))
        require(days in setOf(0, 7, 30, 90, 180, 365))
        require(mib in setOf(0, 128, 256, 512, 1024, 2048))
        require(if (rolling) saved == copies.size else copies.isEmpty() && days == 0 && mib == 0)
        require(copies.distinctBy { it.row.id }.size == copies.size)
        require(copies.distinctBy { it.row.token }.size == copies.size)
        require(copies.zipWithNext().all { (a, b) -> a.publishedAt <= b.publishedAt })
    }

    val status get() = when {
        failed -> "interrupted"
        !rolling && saved == maximum -> "full"
        else -> "active"
    }

    fun accepts(worker: UUID, current: BackupLibrary) =
        status == "active" && pending == null && worker == job && current == library

    fun published(row: PendingBackup): BackupPlan {
        check(!rolling && row.id > 0 && row == pending)
        return copy(saved = saved + 1, pending = null)
    }

    fun interrupted() = copy(failed = true, pending = null)

    fun view() = mapOf(
        "state" to status, "hours" to hours, "maximum" to maximum,
        "saved" to saved, "covers" to covers,
    ) + if (rolling) mapOf(
        "rolling" to true, "days" to days, "mib" to mib,
        "trackedBytes" to copies.sumOf { it.size },
    ) else emptyMap()

    fun encode(sign: (ByteArray) -> ByteArray): ByteArray {
        val bytes = ByteArrayOutputStream()
        DataOutputStream(bytes).use {
            it.writeInt(if (rolling) ROTATING else VERSION)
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
            if (rolling) {
                it.writeInt(days)
                it.writeInt(mib)
                for (entry in copies) {
                    it.writeLong(entry.row.id)
                    it.writeLong(entry.row.token.mostSignificantBits)
                    it.writeLong(entry.row.token.leastSignificantBits)
                    it.writeLong(entry.publishedAt)
                    it.writeLong(entry.size)
                    it.writeLong(entry.generation)
                    it.writeUTF(entry.digest)
                }
            }
        }
        val record = bytes.toByteArray()
        return record + sign(record)
    }

    companion object {
        private const val VERSION = 1
        private const val ROTATING = 2
        private const val TAG = 32
        const val MAX_BYTES = 4096

        fun create(job: UUID, library: BackupLibrary, request: Map<*, *>): BackupPlan {
            require(request["consent"] == true && request["destination"] == "primaryDownloadsV1")
            val rolling = request["rolling"] == true
            require(!rolling || request["trashConsent"] == true)
            return BackupPlan(
                job, library, requireNotNull(request["hours"] as? Int),
                requireNotNull(request["maximum"] as? Int), requireNotNull(request["covers"] as? Boolean),
                rolling = rolling,
                days = if (rolling) requireNotNull(request["days"] as? Int) else 0,
                mib = if (rolling) requireNotNull(request["mib"] as? Int) else 0,
            )
        }

        fun decode(bytes: ByteArray, sign: (ByteArray) -> ByteArray): BackupPlan {
            require(bytes.size in (TAG + 1)..MAX_BYTES)
            val split = bytes.size - TAG
            val record = bytes.copyOf(split)
            require(MessageDigest.isEqual(bytes.copyOfRange(split, bytes.size), sign(record)))
            return DataInputStream(record.inputStream()).use {
                val version = it.readInt()
                require(version == VERSION || version == ROTATING)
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
                val rolling = version == ROTATING
                val days = if (rolling) it.readInt() else 0
                val mib = if (rolling) it.readInt() else 0
                require(saved in 0..30)
                val input = it
                val copies = if (!rolling) emptyList() else List(saved) {
                    SavedBackup(
                        PendingBackup(input.readLong(), UUID(input.readLong(), input.readLong())),
                        input.readLong(), input.readLong(), input.readLong(), input.readUTF(),
                    )
                }
                require(it.read() == -1)
                BackupPlan(job, library, hours, maximum, covers, saved, pending, failed,
                    rolling, days, mib, copies)
            }
        }
    }
}
