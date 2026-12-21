package dev.nextreader.app.translation

import androidx.annotation.Keep
import com.google.mlkit.genai.common.FeatureStatus
import com.google.mlkit.genai.prompt.Generation
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeout
import java.util.concurrent.atomic.AtomicBoolean

/** AICore owns the model. Never start a download during generation. */
internal object NanoTranslation {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private val managing = AtomicBoolean()

    fun status(download: Boolean, result: MethodChannel.Result) {
        if (!managing.compareAndSet(false, true)) {
            result.success("busy")
            return
        }
        scope.launch {
            val status = try {
                withTimeout(if (download) 1_800_000L else 30_000L) {
                    val client = Generation.getClient()
                    try {
                        var state = client.checkStatus()
                        if (download && state == FeatureStatus.DOWNLOADABLE) {
                            client.download().collect { }
                            state = client.checkStatus()
                        }
                        when (state) {
                            FeatureStatus.AVAILABLE -> "ready"
                            FeatureStatus.DOWNLOADABLE -> "missing"
                            FeatureStatus.DOWNLOADING -> "downloading"
                            else -> "unavailable"
                        }
                    } finally {
                        client.close()
                    }
                }
            } catch (_: Exception) {
                "unavailable"
            } catch (_: LinkageError) {
                "unavailable"
            } finally {
                managing.set(false)
            }
            result.success(status)
        }
    }

    fun begin(prompt: String): DeviceBatch = NanoBatch(prompt)
}

@Keep
private class NanoBatch(prompt: String) : DeviceBatch {
    @Volatile private var output: Array<String>? = null
    private val generation = CoroutineScope(Dispatchers.Default).launch {
        try {
            val client = Generation.getClient()
            try {
                if (client.checkStatus() != FeatureStatus.AVAILABLE) return@launch
                val text = client.generateContent(prompt).candidates.firstOrNull()?.text?.trim()
                if (!text.isNullOrBlank() && text.length <= 8192) output = arrayOf(text)
            } finally {
                client.close()
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            output = emptyArray()
        } catch (_: LinkageError) {
            output = emptyArray()
        } finally {
            if (output == null) output = emptyArray()
        }
    }

    override fun poll(): Array<String>? = output
    override fun close() = generation.cancel()
}
