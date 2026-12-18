package dev.nextreader.app.speech

/** Thread-safe random access for platform media decoders. No book audio on disk. */
internal class WaveBuffer(bytes: ByteArray) {
    @Volatile private var data = bytes
    val size: Long get() = data.size.toLong()

    fun readAt(position: Long, buffer: ByteArray, offset: Int, count: Int): Int {
        val source = data
        if (position < 0 || position >= source.size || offset !in 0..buffer.size || count < 0) return -1
        val start = position.toInt()
        val length = minOf(count, source.size - start, buffer.size - offset)
        source.copyInto(buffer, offset, start, start + length)
        return length
    }

    fun close() {
        data = ByteArray(0)
    }
}
