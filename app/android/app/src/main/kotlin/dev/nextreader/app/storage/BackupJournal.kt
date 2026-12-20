package dev.nextreader.app.storage

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import android.util.AtomicFile
import java.io.DataInputStream
import java.io.File
import java.security.KeyStore
import javax.crypto.KeyGenerator
import javax.crypto.Mac

/** Only an approved enrollment may create a key. Copies restored to a
 * different installation cannot authenticate, even if they include a marker.
 * All access is serialized by BackupSchedule. */
internal class BackupJournal(private val context: Context) {
    private val marker = File(context.noBackupFilesDir, "local-backup.v1")
    private val file = AtomicFile(marker)
    private val keys by lazy { KeyStore.getInstance(STORE).apply { load(null) } }

    @Suppress("DEPRECATION")
    fun identity(): BackupLibrary {
        val update = context.packageManager.getPackageInfo(context.packageName, 0).lastUpdateTime
        val db = requireNotNull(regular(File(context.filesDir, "library.sqlite3")))
        check(db.st_size > 0)
        return BackupLibrary(update, db.st_dev, db.st_ino)
    }

    private fun regular(path: File) = try {
        Os.lstat(path.path).also {
            check(it.isPrivateRegular())
        }
    } catch (failure: ErrnoException) {
        if (failure.errno != OsConstants.ENOENT) throw failure
        null
    }

    private fun checked(): Boolean {
        val main = regular(marker)
        val old = regular(File(marker.path + ".bak"))
        val next = regular(File(marker.path + ".new"))
        return main != null || old != null || next != null
    }

    private fun tag(bytes: ByteArray) = Mac.getInstance(KeyProperties.KEY_ALGORITHM_HMAC_SHA256).run {
        init(requireNotNull(keys.getKey(ALIAS, null)))
        doFinal(bytes)
    }

    fun read(): BackupPlan? {
        if (!checked()) {
            check(!keys.containsAlias(ALIAS))
            return null
        }
        val bytes = DataInputStream(file.openRead()).use { input ->
            val size = requireNotNull(regular(marker)).st_size
            require(size in 1L..BackupPlan.MAX_BYTES.toLong())
            ByteArray(size.toInt()).also {
                input.readFully(it)
                check(input.read() == -1)
            }
        }
        return BackupPlan.decode(bytes, ::tag)
    }

    fun enroll(plan: BackupPlan) {
        check(!keys.containsAlias(ALIAS))
        KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_HMAC_SHA256, STORE).apply {
            init(KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_SIGN).build())
            generateKey()
        }
        write(plan)
    }

    fun write(plan: BackupPlan) {
        checked()
        val bytes = plan.encode(::tag)
        val output = file.startWrite()
        try {
            output.write(bytes)
            file.finishWrite(output)
        } catch (failure: Exception) {
            file.failWrite(output)
            throw failure
        }
        check(read() == plan)
    }

    fun revoke() {
        if (keys.containsAlias(ALIAS)) keys.deleteEntry(ALIAS)
        check(!keys.containsAlias(ALIAS))
        checked()
        file.delete()
        check(!checked())
    }

    private companion object {
        const val STORE = "AndroidKeyStore"
        const val ALIAS = "nextreader.localBackup.v1"
    }
}
