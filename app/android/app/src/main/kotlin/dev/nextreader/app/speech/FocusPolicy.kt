package dev.nextreader.app.speech

/** An explicit pause, a timer expiry or lost audio output cancels auto-resume. */
internal class FocusPolicy {
    var pendingResume = false
        private set
    private var suspended = false

    fun interrupt(transient: Boolean, wasPlaying: Boolean) {
        suspended = transient
        pendingResume = transient && (wasPlaying || pendingResume)
    }

    /** A registered focus request can still be temporarily suspended. */
    fun requestPlay(): Boolean {
        if (suspended) pendingResume = true
        return !suspended
    }

    fun userPaused() {
        suspended = false
        pendingResume = false
    }

    fun resumeOnGain(): Boolean {
        suspended = false
        return pendingResume.also { pendingResume = false }
    }
}
