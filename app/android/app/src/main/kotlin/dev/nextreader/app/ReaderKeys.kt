package dev.nextreader.app

/** Consume only pairs started while this reader was in the foreground. */
internal class ReaderKeys(private val emit: (String) -> Unit) {
    private val held = mutableSetOf<Boolean>()
    var enabled = false
        set(value) {
            if (!value) held.clear()
            field = value
        }

    fun press(up: Boolean, repeat: Int): Boolean {
        if (!enabled) return false
        if (repeat == 0 && held.add(up)) emit(if (up) "up" else "down")
        return up in held
    }

    fun release(up: Boolean) = held.remove(up)
}
