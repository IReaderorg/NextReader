package dev.nextreader.app.translation

import io.flutter.plugin.common.MethodChannel

/** The API 24 build has no GenAI SDK dependency. */
internal object NanoTranslation {
    fun status(download: Boolean, result: MethodChannel.Result) = result.success("basic")
    fun begin(prompt: String): DeviceBatch? = null
}
