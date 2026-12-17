package dev.nextreader.app.speech

/** An explicit pause, a timer expiry or lost audio output cancels auto-resume. */
internal class FocusPolicy {
    private var pendingResume = false

    fun interrupt(transient: Boolean, wasPlaying: Boolean) {
        pendingResume = transient && (wasPlaying || pendingResume)
    }

    fun userPaused() {
        pendingResume = false
    }

    fun resumeOnGain(): Boolean = pendingResume.also { pendingResume = false }
}
