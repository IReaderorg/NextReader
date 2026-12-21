package dev.nextreader.app.storage

import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.os.Build
import android.os.Bundle
import android.os.ParcelFileDescriptor
import android.provider.BaseColumns
import android.provider.MediaStore
import android.provider.MediaStore.MediaColumns
import androidx.annotation.RequiresApi
import java.io.InputStream
import java.security.DigestInputStream
import java.security.MessageDigest
import java.util.UUID

/** A single new pending document on primary storage. Never enumerate the
 * folder or replace a file by name. Non-verifiable rows are left untouched. */
@RequiresApi(29)
internal class BackupPublication(context: Context) {
    private val resolver = context.contentResolver
    private val packageName = context.packageName
    private val downloads = MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
    private val columns = arrayOf(
        BaseColumns._ID, MediaColumns.OWNER_PACKAGE_NAME, MediaColumns.RELATIVE_PATH,
        MediaColumns.DISPLAY_NAME, MediaColumns.IS_PENDING,
    )
    private val match = columns.joinToString(" AND ") { "$it=?" }
    private fun PendingBackup.uri() = ContentUris.withAppendedId(downloads, id)
    private fun PendingBackup.values() = arrayOf(id.toString(), packageName, PendingBackup.FOLDER, name, "1")

    @Suppress("DEPRECATION")
    private fun pending(entry: PendingBackup) = if (Build.VERSION.SDK_INT >= 30) {
        val filter = Bundle().apply { putInt(MediaStore.QUERY_ARG_MATCH_PENDING, MediaStore.MATCH_ONLY) }
        resolver.query(entry.uri(), columns, filter, null)
    } else {
        resolver.query(MediaStore.setIncludePending(entry.uri()), columns, null, null, null)
    }

    private fun verified(entry: PendingBackup): Boolean =
        pending(entry)?.use { cursor ->
            if (!cursor.moveToFirst() || cursor.count != 1) return@use false
            val row = BackupRow(
                cursor.getLong(0), cursor.getString(1), cursor.getString(2),
                cursor.getString(3), cursor.getInt(4) == 1,
            )
            entry.matches(row, packageName)
        } == true

    fun reserve(token: UUID): PendingBackup {
        val values = ContentValues().apply {
            put(MediaColumns.DISPLAY_NAME, PendingBackup.filename(token))
            put(MediaColumns.RELATIVE_PATH, PendingBackup.FOLDER)
            put(MediaColumns.MIME_TYPE, "application/octet-stream")
            put(MediaColumns.IS_PENDING, 1)
        }
        val uri = requireNotNull(resolver.insert(downloads, values))
        val row = PendingBackup(ContentUris.parseId(uri), token)
        check(row.id > 0 && row.uri() == uri && verified(row))
        return row
    }

    fun copy(row: PendingBackup, input: InputStream, size: Long, proceed: () -> Boolean) {
        check(proceed() && verified(row))
        // 'rw' keeps existing bytes intact. Refuse even a non-empty pending row.
        val descriptor = requireNotNull(resolver.openFileDescriptor(row.uri(), "rw"))
        ParcelFileDescriptor.AutoCloseOutputStream(descriptor).use { output ->
            check(descriptor.statSize == 0L)
            BackupTransfer.stream(input, size, output, proceed)
            output.fd.sync()
            check(descriptor.statSize == size)
        }
    }

    fun publish(row: PendingBackup, proceed: () -> Boolean) {
        check(verified(row) && proceed())
        val values = ContentValues().apply { put(MediaColumns.IS_PENDING, 0) }
        check(resolver.update(row.uri(), values, match, row.values()) == 1)
    }

    @RequiresApi(30)
    private fun generation(row: PendingBackup, size: Long): Long {
        val projection = columns + arrayOf(
            MediaColumns.IS_TRASHED, MediaColumns.SIZE, MediaColumns.GENERATION_MODIFIED,
        )
        return requireNotNull(resolver.query(row.uri(), projection, null, null, null)).use { cursor ->
            check(cursor.moveToFirst() && cursor.count == 1)
            check(cursor.getLong(0) == row.id && cursor.getString(1) == packageName &&
                cursor.getString(2) == PendingBackup.FOLDER && cursor.getString(3) == row.name &&
                cursor.getInt(4) == 0 && cursor.getInt(5) == 0 && cursor.getLong(6) == size)
            cursor.getLong(7)
        }
    }

    /** A published replacement must match the engine output byte for byte.
     * Re-read old candidates outside the grant monitor before requesting Trash. */
    @RequiresApi(30)
    fun inspect(row: PendingBackup, size: Long, digest: String, proceed: () -> Boolean): Long {
        val before = generation(row, size)
        check(before > 0 && proceed())
        val hash = MessageDigest.getInstance("SHA-256")
        val source = requireNotNull(resolver.openInputStream(row.uri()))
        DigestInputStream(source, hash).use { input ->
            val block = ByteArray(64 * 1024)
            var remaining = size
            while (remaining > 0) {
                check(proceed())
                val count = input.read(block, 0, minOf(block.size.toLong(), remaining).toInt())
                check(count > 0)
                remaining -= count
            }
            check(input.read() == -1)
        }
        check(hash.backupDigest() == digest && before == generation(row, size))
        return before
    }

    @RequiresApi(30)
    fun unchanged(entry: SavedBackup): Boolean =
        generation(entry.row, entry.size) == entry.generation

    @RequiresApi(30)
    fun trash(entry: SavedBackup, newest: SavedBackup) {
        check(entry.row.id != newest.row.id && entry.row.token != newest.row.token)
        check(generation(newest.row, newest.size) == newest.generation)
        val where = "$match AND ${MediaColumns.IS_TRASHED}=? AND ${MediaColumns.SIZE}=? " +
            "AND ${MediaColumns.GENERATION_MODIFIED}=?"
        val values = arrayOf(
            entry.row.id.toString(), packageName, PendingBackup.FOLDER, entry.row.name,
            "0", "0", entry.size.toString(), entry.generation.toString(),
        )
        val trash = ContentValues().apply { put(MediaColumns.IS_TRASHED, 1) }
        check(resolver.update(entry.row.uri(), trash, where, values) == 1)
    }

    fun discard(row: PendingBackup) {
        if (row.id > 0 && verified(row)) resolver.delete(row.uri(), match, row.values())
    }
}

internal fun MessageDigest.backupDigest(): String =
    digest().joinToString("") { (it.toInt() and 255).toString(16).padStart(2, '0') }
