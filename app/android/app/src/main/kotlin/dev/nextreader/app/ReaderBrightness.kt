package dev.nextreader.app

/** Remember the Activity window's own override only while the reader owns it. */
internal class ReaderBrightness(
    private val read: () -> Float,
    private val write: (Float) -> Unit,
) {
    private var original: Float? = null

    fun update(percent: Int?, active: Boolean = false): Boolean {
        if (percent != null && (!active || percent !in 0..50)) return false
        val target = percent?.let { it / 100f } ?: original ?: return true
        return try {
            if (original == null) original = read()
            write(target)
            val applied = read() == target
            if (percent == null && applied) original = null
            applied
        } catch (_: RuntimeException) {
            // Keep the original value for the next release attempt.
            false
        }
    }
}
