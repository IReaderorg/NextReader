package dev.nextreader.app.speech

import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.speech.tts.TextToSpeech
import android.speech.tts.Voice
import io.flutter.plugin.common.MethodChannel

/** Android can consult the default engine if the requested package fails
 * to bind. The lookup may happen inside the superclass constructor. */
private class SelectedSpeechEngine(
    context: Context,
    val requested: String,
    listener: TextToSpeech.OnInitListener,
) : TextToSpeech(context, listener, requested) {
    @Volatile private lateinit var fallback: Unit
    val fellBack get() = ::fallback.isInitialized

    override fun getDefaultEngine(): String? {
        fallback = Unit
        return null
    }
}

internal fun Context.speechClient(engine: String, listener: TextToSpeech.OnInitListener): TextToSpeech =
    if (engine.isEmpty()) TextToSpeech(this, listener) else SelectedSpeechEngine(this, engine, listener)

internal fun TextToSpeech.matchesEngine(engine: String): Boolean {
    val selected = this as? SelectedSpeechEngine
    return acceptsSpeechClient(engine, selected?.requested, selected?.fellBack == true)
}

internal val Voice.hasInstalledData: Boolean
    get() = TextToSpeech.Engine.KEY_FEATURE_NOT_INSTALLED !in features.orEmpty()

internal fun Voice.describe() = DeviceVoice(
    name, locale.toLanguageTag(), locale.displayName, isNetworkConnectionRequired,
    hasInstalledData,
)

/** Selection belongs to this TTS client only. Reject an unexpected fallback,
 * a missing voice or an engine that changed the voice's network requirement. */
internal fun TextToSpeech.applySelectedVoice(options: SpeechOptions): DeviceVoice? {
    if (!matchesEngine(options.engine)) return null
    val choices = voices.orEmpty()
    val selected = options.selectVoice(choices.map { it.describe() }, voice?.name) ?: return null
    val target = choices.singleOrNull { it.name == selected.id } ?: return null
    if (setVoice(target) != TextToSpeech.SUCCESS) return null
    return selected.takeIf { it.matches(voice?.describe()) && matchesEngine(options.engine) }
}

@Suppress("DEPRECATION")
internal fun Context.speechEngines(): Map<String, String> {
    val intent = Intent(TextToSpeech.Engine.INTENT_ACTION_TTS_SERVICE)
    return packageManager.queryIntentServices(intent, 0)
        .filter { it.serviceInfo?.exported == true && it.serviceInfo.enabled }
        .associate { it.serviceInfo.packageName to it.loadLabel(packageManager).toString().take(128) }
}

/** A silent, short-lived client. Browsing one engine never interrupts a playing one. */
internal class VoiceCatalog(private val context: Context) {
    private val main = Handler(Looper.getMainLooper())
    private var client: TextToSpeech? = null
    private var reply: MethodChannel.Result? = null
    private val timeout = Runnable { finish(null) }

    private fun installIntent(engine: String) = Intent(TextToSpeech.Engine.ACTION_INSTALL_TTS_DATA)
        .setPackage(engine).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)

    fun install(engine: String) {
        require(engine in context.speechEngines())
        context.startActivity(installIntent(engine))
    }

    fun close() {
        main.removeCallbacks(timeout)
        val previous = client
        client = null
        reply = null
        runCatching { previous?.shutdown() }
    }

    private fun finish(data: Map<String, Any>?) {
        val result = reply ?: return
        close()
        if (data != null) result.success(data)
        else result.error("no_voices", "Could not load voices. Check Android speech settings.", null)
    }

    fun load(requested: String, result: MethodChannel.Result) {
        if (reply != null) finish(null)
        val engines = context.speechEngines()
        reply = result
        if (engines.isEmpty()) {
            finish(null)
            return
        }
        if (requested.isNotEmpty() && requested !in engines) {
            // Keep the removed selection visible so even a single remaining
            // provider can be chosen explicitly. Never query it as a fallback.
            finish(mapOf(
                "engines" to (engines + (requested to requested)),
                "engine" to requested,
                "canInstall" to false,
                "voices" to emptyList<Any>(),
            ))
            return
        }
        main.postDelayed(timeout, 12_000)
        try {
            client = context.speechClient(requested) { status ->
                main.post {
                    if (reply !== result) return@post
                    val data = runCatching {
                        val tts = checkNotNull(client)
                        val engine = requested.ifEmpty { tts.defaultEngine.orEmpty() }
                        val voices = if (status == TextToSpeech.SUCCESS && tts.matchesEngine(requested)) {
                            tts.voices.orEmpty().takeIf { tts.matchesEngine(requested) }.orEmpty()
                        } else emptySet()
                        mapOf(
                            "engines" to engines,
                            "engine" to engine,
                            "canInstall" to (engine in engines &&
                                installIntent(engine).resolveActivity(context.packageManager) != null),
                            "voices" to voices.asSequence().filter { it.name.length in 1..512 }
                                .take(4096).map { it.describe() }.map {
                                    mapOf("id" to it.id, "tag" to it.tag, "language" to it.language,
                                        "online" to it.online, "installed" to it.installed)
                                }.toList(),
                        )
                    }.getOrNull()
                    finish(data)
                }
            }
        } catch (_: RuntimeException) {
            finish(null)
        }
    }
}
