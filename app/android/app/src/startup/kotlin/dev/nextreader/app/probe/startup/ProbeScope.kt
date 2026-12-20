package dev.nextreader.app.probe.startup

import android.Manifest
import android.annotation.TargetApi
import android.content.Context
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.os.Build
import android.os.Process
import android.system.Os
import android.system.OsConstants
import java.io.File
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.nio.file.StandardOpenOption
import java.security.MessageDigest

internal const val PACKAGE = "dev.nextreader.app.probe.startup"
internal val token = Regex("[0-9a-f]{32}")

/** Only this profile target includes the marker, code and manifest. */
@TargetApi(28)
internal class ProbeScope(private val context: Context, owner: String, mode: String) {
    private val marker: File
    private val stamp: ByteArray
    private val database: File
    val existing: Boolean

    init {
        check(Build.VERSION.SDK_INT >= 28 && context.packageName == PACKAGE)
        val info = context.applicationInfo
        check(Process.myUid() == info.uid)
        check(info.flags and ApplicationInfo.FLAG_TEST_ONLY != 0)
        check(info.flags and ApplicationInfo.FLAG_ALLOW_BACKUP == 0)
        check(context.checkSelfPermission(Manifest.permission.INTERNET) == PackageManager.PERMISSION_DENIED)
        check(context.contentResolver.persistedUriPermissions.isEmpty())
        val pm = context.packageManager
        @Suppress("DEPRECATION")
        val installed = pm.getPackageInfo(
            PACKAGE,
            PackageManager.GET_META_DATA or PackageManager.GET_SIGNING_CERTIFICATES or PackageManager.GET_PERMISSIONS,
        )
        check(installed.requestedPermissions?.contains(Manifest.permission.INTERNET) != true)
        val metadata = checkNotNull(installed.applicationInfo?.metaData)
        check(token.matches(owner) && metadata.getString("nextreader.startup") == "startup-v1-" + owner)
        val signer = checkNotNull(installed.signingInfo?.apkContentsSigners?.singleOrNull())
        val root = context.dataDir.canonicalFile
        check(root.name == PACKAGE && context.filesDir.canonicalFile == File(root, "files"))
        check(context.noBackupFilesDir.canonicalFile == File(root, "no_backup"))
        marker = File(context.noBackupFilesDir.canonicalFile, "reader-startup-v1")
        database = File(context.filesDir.canonicalFile, "library.sqlite3")
        check(!File(context.filesDir, "wasm_sources/registry.json").exists())
        val scope = listOf("nextreader.startup.v1", PACKAGE, installed.longVersionCode, info.uid, root.path)
        stamp = MessageDigest.getInstance("SHA-256").apply {
            update(scope.joinToString("\u0000").toByteArray(Charsets.UTF_8))
            update(signer.toByteArray())
        }.digest()
        existing = database.exists()
        if (mode == "seed" || mode == "resume") {
            check(!marker.exists() && marker.canonicalFile == marker)
            check(mode == "resume" || !existing)
        } else {
            check(regular(marker) == stamp.size.toLong() && regular(database) > 0L)
            check(marker.readBytes().contentEquals(stamp))
        }
        if (mode == "seed" || mode == "resume" || mode == "check") {
            check(database.canonicalFile == database)
            if (existing) check(regular(database) > 0L)
            for (suffix in listOf("-wal", "-shm", "-journal")) {
                val sidecar = File(database.path + suffix)
                check(sidecar.canonicalFile == sidecar)
                if (sidecar.exists()) {
                    check(existing && suffix != "-journal")
                    regular(sidecar)
                }
            }
        }
    }

    private fun regular(file: File): Long {
        check(file.absoluteFile == file.canonicalFile)
        val info = Os.lstat(file.path)
        check(OsConstants.S_ISREG(info.st_mode) && info.st_nlink == 1L)
        return info.st_size
    }

    fun contains(path: String): Boolean =
        File(path).canonicalFile == database && database.canonicalFile == database

    /** Called after the engine has reopened and verified every fixture row. */
    fun seal() {
        check(regular(database) > 0L && context.contentResolver.persistedUriPermissions.isEmpty())
        FileChannel.open(marker.toPath(), StandardOpenOption.CREATE_NEW, StandardOpenOption.WRITE).use { output ->
            val bytes = ByteBuffer.wrap(stamp)
            while (bytes.hasRemaining()) check(output.write(bytes) > 0)
            output.force(true)
        }
    }
}
