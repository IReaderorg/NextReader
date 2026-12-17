package dev.nextreader.app.speech

internal data class Chapter(val id: String, val title: String, val text: String) {
    companion object {
        fun from(args: Map<*, *>): Chapter {
            val id = args["id"] as? String
            val title = args["title"] as? String
            val text = args["text"] as? String
            require(!id.isNullOrBlank() && id.length <= 128)
            require(title != null)
            require(text != null && text.length <= 2_000_000 && text.isNotBlank()) {
                "Choose a non-empty chapter under two million characters."
            }
            return Chapter(id, title.take(256), text)
        }
    }
}

internal data class SpeechOptions(
    val rate: Float = 1f,
    val voice: String = "",
    val minutes: Int = 0,
    val pitch: Float = 1f,
) {
    fun update(args: Map<*, *>): SpeechOptions {
        val result = copy(
            rate = (args["rate"] as? Number)?.toFloat() ?: rate,
            pitch = (args["pitch"] as? Number)?.toFloat() ?: pitch,
            voice = args["voice"] as? String ?: voice,
            minutes = args["minutes"] as? Int ?: minutes,
        )
        require(result.rate in 0.5f..2f && result.pitch in 0.5f..2f)
        require(result.minutes in 0..120 && result.voice.length <= 512)
        return result
    }
}
