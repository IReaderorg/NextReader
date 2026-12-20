package dev.nextreader.app.speech

import android.Manifest
import android.app.Activity
import android.app.Application
import android.app.Instrumentation
import android.content.Context
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.os.Process
import dev.nextreader.app.storage.BackupDocumentProbe
import java.io.DataInputStream
import java.io.File
import java.security.MessageDigest
import java.util.Locale

internal const val TEST_PHRASE = "One.\nTwo.\nThree."
private const val DOCUMENT_REQUEST = "documents:"
private const val CONTROLS_REQUEST = "controls:"

/** Debug-only instrumentation. This source set is never packaged in the reader.
 * It opens no activity, reader profile, system controller or speech service. */
class SpeechProbe : Instrumentation() {
    override fun onCreate(arguments: Bundle?) {
        super.onCreate(arguments)
        start()
    }

    override fun onStart() {
        val result = runCatching {
            waitForIdleSync()
            val app = targetContext
            val run = identity(app)
            val (proof, mode) = consume(app.cacheDir, run)
            if (mode == DOCUMENT_REQUEST) {
                val status = if (Build.VERSION.SDK_INT >= 29) {
                    "verified.${BackupDocumentProbe.run(app)}"
                } else "blocked.api"
                return@runCatching Bundle().apply {
                    putString("documents", "$run:$proof:$status")
                }
            }
            val controlsOnly = mode == CONTROLS_REQUEST
            SilentControls(this).verify(app, run, focusChecks = controlsOnly)
            if (controlsOnly) {
                return@runCatching Bundle().apply {
                    putString("controls", "$run:$proof:focus.v1")
                }
            }
            check(mode.isEmpty())
            val status = localSynthesis(app)
            Bundle().apply {
                putString("speech", "$run:$proof:controls:$status")
            }
        }
        finish(if (result.isSuccess) Activity.RESULT_OK else Activity.RESULT_CANCELED,
            result.getOrElse { Bundle() })
    }

    @Suppress("DEPRECATION")
    private fun identity(app: Context): String {
        val expected = "dev.nextreader.app.probe.voice"
        check(Build.VERSION.SDK_INT >= 28 && app.packageName == expected)
        check(context.packageName == expected && Application.getProcessName() == expected)
        val info = app.packageManager.getApplicationInfo(expected, PackageManager.GET_META_DATA)
        check(info.uid == Process.myUid() && info.processName == expected)
        check(info.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0)
        check(info.flags and ApplicationInfo.FLAG_TEST_ONLY != 0)
        check(app.checkSelfPermission(Manifest.permission.INTERNET) == PackageManager.PERMISSION_DENIED)
        val root = app.cacheDir.canonicalPath
        check(root == "/data/user/0/$expected/cache" || root == "/data/data/$expected/cache")
        val owner = requireNotNull(info.metaData?.getString("nextreader.speech"))
        return requireNotNull(Regex("speech-v1-([a-f0-9]{32})").matchEntire(owner)).groupValues[1]
    }

    private fun consume(cache: File, run: String): Pair<String, String> {
        val ticket = File(cache.canonicalFile, "speech-$run.json")
        check(ticket.canonicalFile == ticket && ticket.isFile)
        val length = ticket.length()
        // Distinct lengths let older runners reject unfamiliar requests.
        val mode = listOf("", DOCUMENT_REQUEST, CONTROLS_REQUEST).single { length == 65L + it.length }
        val bytes = ByteArray(length.toInt() - 1)
        DataInputStream(ticket.inputStream()).use {
            it.readFully(bytes)
            check(it.read() == 10 && it.read() == -1)
        }
        check(bytes.copyOfRange(0, mode.length).contentEquals(mode.toByteArray()))
        check(bytes.takeLast(64).all { it.toInt().toChar() in "0123456789abcdef" })
        check(ticket.delete())
        val proof = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") {
            "%02x".format(Locale.ROOT, it.toInt() and 255)
        }
        return proof to mode
    }
}

internal fun <T> Instrumentation.onAppMain(block: () -> T): T {
    var result: Result<T>? = null
    runOnMainSync { result = runCatching(block) }
    return checkNotNull(result).getOrThrow()
}
