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
import java.util.concurrent.atomic.AtomicBoolean

/** The channel handles language codes and model consent only. No library
 * text or provider credentials cross it. Rust workers call begin via JNI. */
@Keep
object DeviceTranslation {
    private external fun bindNative(): Boolean
    private val downloading = AtomicBoolean()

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
        if (call.method != "status" && call.method != "download") {
            result.notImplemented()
            return
        }
        try {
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
                installed(pair).addOnCompleteListener { task ->
                    result.success(when {
                        !task.isSuccessful -> "unavailable"
                        task.result == true -> "ready"
                        else -> "missing"
                    })
                }
                return
            }
            if (call.argument<Boolean>("approved") != true || !downloading.compareAndSet(false, true)) {
                result.success("unavailable")
                return
            }
            var client: Translator? = null
            try {
                val translator = translator(pair)
                client = translator
                translator.downloadModelIfNeeded().addOnCompleteListener { task ->
                    translator.close()
                    downloading.set(false)
                    result.success(if (task.isSuccessful) "ready" else "unavailable")
                }
            } catch (_: Exception) {
                downloading.set(false)
                client?.close()
                result.success("unavailable")
            }
        } catch (_: Exception) {
            result.success("unavailable")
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
        val ready = installed(pair)
        return LanguageBatch(translator(pair), ready, texts)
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
) : DeviceBatch {
    private var current: Task<String>? = null
    private val output = ArrayList<String>(input.size)

    override fun poll(): Array<String>? {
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

    override fun close() {
        translator.close()
    }
}
