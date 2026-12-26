package dev.nextreader.app.translation

import androidx.annotation.Keep
import com.google.android.gms.tasks.Task
import com.google.android.gms.tasks.Tasks
import com.google.mlkit.common.model.RemoteModelManager
import com.google.mlkit.nl.translate.TranslateLanguage
import com.google.mlkit.nl.translate.TranslateRemoteModel
import com.google.mlkit.nl.translate.Translation
import com.google.mlkit.nl.translate.Translator
import com.google.mlkit.nl.translate.TranslatorOptions
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/** The channel handles language codes and model consent only. No library
 * text or provider credentials cross it. Rust workers call begin via JNI. */
@Keep
object DeviceTranslation {
    private external fun bindNative(): Boolean

    // The channel and JNI workers run on different threads. Keep removal
    // exclusive across both, without holding the monitor during SDK calls.
    private enum class Use { READ, DOWNLOAD, REMOVE }
    private var users = 0
    private var change: Use? = null

    @Synchronized
    private fun acquire(use: Use): Boolean {
        if (change == Use.REMOVE || (use == Use.REMOVE && users != 0) ||
            (use == Use.DOWNLOAD && change != null)) return false
        if (use != Use.READ) change = use
        users++
        return true
    }

    @Synchronized
    private fun release(use: Use) {
        users--
        if (use != Use.READ) change = null
    }

    private fun <T> report(
        result: MethodChannel.Result,
        use: Use,
        start: () -> Task<T>,
        unavailable: Any? = "unavailable",
        success: (Task<T>) -> Any?,
    ) {
        if (!acquire(use)) {
            result.success(if (use == Use.REMOVE) "busy" else unavailable)
            return
        }
        try {
            start().addOnCompleteListener { task ->
                val value = try {
                    if (task.isSuccessful) success(task) else unavailable
                } catch (_: Exception) {
                    unavailable
                } finally {
                    release(use)
                }
                result.success(value)
            }
        } catch (_: Exception) {
            release(use)
            result.success(unavailable)
        }
    }

    private val bound by lazy {
        try {
            System.loadLibrary("nextreader_engine")
            bindNative()
        } catch (_: LinkageError) {
            false
        } catch (_: Exception) {
            false
        }
    }

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        if (call.method == "bind") {
            result.success(bound)
            return
        }
        try {
            when (call.method) {
                "installedLanguages", "removeLanguage" -> return packs(call, result)
                "status", "download" -> Unit
                else -> return result.notImplemented()
            }
            val source = call.argument<String>("source").orEmpty()
            val target = call.argument<String>("target").orEmpty()
            val pair = languages(source, target)
            if (pair == null) {
                result.success("unsupported")
                return
            }
            if (!bound) {
                result.success("unavailable")
                return
            }
            if (call.argument<Boolean>("nano") == true) {
                val download = call.method == "download"
                if (download && call.argument<Boolean>("approved") != true) {
                    result.success("unavailable")
                    return
                }
                NanoTranslation.status(download, result)
                return
            }
            if (call.method == "status") {
                report(result, Use.READ, { installed(pair) }) {
                    if (it.result == true) "ready" else "missing"
                }
                return
            }
            if (call.argument<Boolean>("approved") != true) {
                result.success("unavailable")
                return
            }
            report(result, Use.DOWNLOAD, { download(pair) }) { "ready" }
        } catch (_: Exception) {
            result.success(if (call.method == "installedLanguages") null else "unavailable")
        }
    }

    private fun download(pair: Pair<String, String>): Task<Void> {
        val client = translator(pair)
        return try {
            client.downloadModelIfNeeded().addOnCompleteListener { closeClient(client) }
        } catch (failure: Exception) {
            closeClient(client)
            throw failure
        }
    }

    private fun removable(code: String): String? = code.takeIf {
        it.length == 2 && it.all { letter -> letter in 'a'..'z' } &&
            it != TranslateLanguage.ENGLISH && TranslateLanguage.fromLanguageTag(it) == it
    }

    private fun packs(call: MethodCall, result: MethodChannel.Result) {
        val list = call.method == "installedLanguages"
        if (!bound || call.argument<Boolean>("nano") == true) {
            result.success(if (list) null else "unavailable")
            return
        }
        if (list) {
            report(result, Use.READ, {
                RemoteModelManager.getInstance().getDownloadedModels(TranslateRemoteModel::class.java)
            }, unavailable = null) { task ->
                task.result.mapNotNull { removable(it.language) }.distinct().sorted()
            }
            return
        }
        if (call.argument<Boolean>("approved") != true) {
            result.success("unavailable")
            return
        }
        val code = removable(call.argument<String>("language").orEmpty())
        if (code == null) {
            result.success("unsupported")
            return
        }
        report(result, Use.REMOVE, { remove(code) }) {
            if (it.result == false) "missing" else "unavailable"
        }
    }

    private fun remove(code: String): Task<Boolean> {
        val manager = RemoteModelManager.getInstance()
        val model = TranslateRemoteModel.Builder(code).build()
        // A stale selection or an unconfirmed delete is not a successful removal.
        return manager.isModelDownloaded(model).continueWithTask { before ->
            check(before.isSuccessful && before.result == true)
            manager.deleteDownloadedModel(model)
        }.continueWithTask { deleted ->
            check(deleted.isSuccessful)
            manager.isModelDownloaded(model)
        }
    }

    private fun languages(source: String, target: String): Pair<String, String>? {
        if (source.length != 2 || target.length != 2) return null
        val from = TranslateLanguage.fromLanguageTag(source) ?: return null
        val to = TranslateLanguage.fromLanguageTag(target) ?: return null
        return if (from != to) Pair(from, to) else null
    }

    private fun installed(pair: Pair<String, String>): Task<Boolean> {
        val manager = RemoteModelManager.getInstance()
        // English is bundled. ML Kit stores the remaining language packs individually.
        val checks = listOf(pair.first, pair.second)
            .filter { it != TranslateLanguage.ENGLISH }
            .map { manager.isModelDownloaded(TranslateRemoteModel.Builder(it).build()) }
        return Tasks.whenAll(checks).continueWith { task ->
            check(task.isSuccessful)
            checks.all { it.result == true }
        }
    }

    private fun translator(pair: Pair<String, String>): Translator =
        Translation.getClient(TranslatorOptions.Builder()
            .setSourceLanguage(pair.first)
            .setTargetLanguage(pair.second)
            .build())

    fun begin(source: String, target: String, texts: Array<String>, nano: Boolean): DeviceBatch? {
        val pair = languages(source, target) ?: return null
        if (texts.size !in 1..32 || texts.sumOf { it.length } > 2000) return null
        if (nano) return NanoTranslation.begin(texts.singleOrNull() ?: return null)
        if (!acquire(Use.READ)) return null
        var client: Translator? = null
        return try {
            val active = translator(pair)
            client = active
            LanguageBatch(active, installed(pair), texts) { release(Use.READ) }
        } catch (_: Exception) {
            client?.let(::closeClient)
            release(Use.READ)
            null
        }
    }
}

private fun closeClient(client: Translator) {
    try {
        client.close()
    } catch (_: Exception) {
        // A cleanup error must not strand the model lease or expose input text.
    }
}

@Keep
interface DeviceBatch {
    fun poll(): Array<String>?
    fun close()
}

/** Poll only on a Rust worker. At most one SDK operation is pending per batch.
 * The SDK cannot abort a running translate task. Closing prevents all further
 * submissions and suppresses publication of any late result. */
@Keep
class LanguageBatch(
    private val translator: Translator,
    private val ready: Task<Boolean>,
    private val input: Array<String>,
    private val release: () -> Unit,
) : DeviceBatch {
    private var current: Task<String>? = null
    private val output = ArrayList<String>(input.size)
    private var closed = false

    @Synchronized
    override fun poll(): Array<String>? {
        if (closed) return emptyArray()
        if (!ready.isComplete) return null
        if (!ready.isSuccessful || ready.result != true) return emptyArray()
        val task = current
        if (task != null) {
            if (!task.isComplete) return null
            if (!task.isSuccessful) return emptyArray()
            val value = task.result
            if (value.isBlank() || value.length > 8192) return emptyArray()
            output.add(value)
            if (output.size == input.size) return output.toTypedArray()
        }
        current = translator.translate(input[output.size])
        return null
    }

    @Synchronized
    override fun close() {
        if (closed) return
        closed = true
        // Rust can time out or cancel while the SDK is still reading a pack.
        // Hold only the client and release callback until that task settles.
        val pending: Task<*> = current ?: ready
        val client = translator
        val done = release
        if (pending.isComplete) {
            closeClient(client)
            done()
        } else {
            pending.addOnCompleteListener {
                closeClient(client)
                done()
            }
        }
    }
}
