package dev.nextreader.app.speech

import android.content.Context
import android.os.Bundle
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import java.io.DataInputStream
import java.io.File
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.TimeUnit

/** File synthesis only. A provider's own claim of locality is not a network
 * measurement. No voice names, language, bytes or text enter the report. */
internal fun SpeechProbe.localSynthesis(app: Context): String {
    val ready = ArrayBlockingQueue<Int>(1)
    val tts = onAppMain { TextToSpeech(app) { status -> ready.offer(status) } }
    try {
        val status = ready.poll(15, TimeUnit.SECONDS)
        val services = app.speechEngines()
        if (services.isEmpty()) return "blocked.service"
        if (status == null) return "blocked.timeout"
        if (status != TextToSpeech.SUCCESS) return "blocked.init"
        val engine = tts.defaultEngine ?: return "blocked.engine"
        if (engine !in services) return "blocked.unlisted"
        val defaultId = tts.voice?.name
        // The probe owns this TTS client and its fixed English phrase. Do not
        // change system settings or substitute a voice during reader playback.
        val choices = tts.voices.orEmpty().asSequence().take(4096)
            .filter { voice ->
                val info = voice.describe()
                !info.online && info.installed && info.id.isNotBlank() && info.id.length <= 512 &&
                    voice.locale.language.isNotBlank() && info.tag != "und"
            }
            .sortedWith(compareBy({ it.name != defaultId }, { it.locale.language != "en" }, { it.name }))
            .take(8).toList()
        if (choices.isEmpty()) return "blocked.local"
        var supported = false
        val approved = choices.firstNotNullOfOrNull { candidate ->
            val locale = candidate.locale
            val complete = when {
                locale.variant.isNotEmpty() -> TextToSpeech.LANG_COUNTRY_VAR_AVAILABLE
                locale.country.isNotEmpty() -> TextToSpeech.LANG_COUNTRY_AVAILABLE
                else -> TextToSpeech.LANG_AVAILABLE
            }
            if (tts.isLanguageAvailable(locale) < complete) return@firstNotNullOfOrNull null
            supported = true
            val required = candidate.describe()
            tts.applySelectedVoice(SpeechOptions(voice = required.id))?.takeIf { required.matches(it) }
        } ?: return if (supported) "blocked.selection" else "blocked.language"
        val events = ArrayBlockingQueue<String>(3)
        val id = "silent-synthesis"
        val listener = object : UtteranceProgressListener() {
            override fun onStart(utteranceId: String) {
                if (id == utteranceId) events.offer("start")
            }
            override fun onDone(utteranceId: String) {
                if (id == utteranceId) events.offer("done")
            }
            @Deprecated("Required by the Android speech callback contract")
            override fun onError(utteranceId: String) {
                if (id == utteranceId) events.offer("error")
            }
            override fun onError(utteranceId: String, errorCode: Int) {
                if (id == utteranceId) events.offer("error")
            }
        }
        check(tts.setOnUtteranceProgressListener(listener) == TextToSpeech.SUCCESS)
        val output = File.createTempFile("speech-check-", ".wav", app.cacheDir)
        try {
            if (tts.defaultEngine != engine || !approved.matches(tts.voice?.describe())) return "blocked.changed"
            check(tts.synthesizeToFile(TEST_PHRASE, Bundle(), output, id) == TextToSpeech.SUCCESS)
            check(events.poll(6, TimeUnit.SECONDS) == "start")
            check(events.poll(8, TimeUnit.SECONDS) == "done")
            check(output.length() in 45L..2_097_152L)
            DataInputStream(output.inputStream()).use {
                check(it.readInt() == 0x52494646) // RIFF
                it.readInt()
                check(it.readInt() == 0x57415645) // WAVE
            }
            return "passed"
        } finally {
            check(output.delete())
        }
    } finally {
        onAppMain { tts.shutdown() }
    }
}
