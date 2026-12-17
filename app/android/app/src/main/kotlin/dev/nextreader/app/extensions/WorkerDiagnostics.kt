package dev.nextreader.app.extensions

import android.content.Context
import android.content.pm.ApplicationInfo
import android.system.ErrnoException
import android.util.Log

/** Debug-only stage and error codes. Never log messages, payloads, URLs or tokens. */
internal fun traceWorker(context: Context, stage: String, error: Throwable? = null) {
    if (context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE == 0) return
    val errno = (error?.cause as? ErrnoException)?.errno
    val suffix = if (error == null) "" else " " + error.javaClass.simpleName + (errno?.let { " errno=$it" } ?: "")
    Log.d("NRSourceWorker", stage + suffix)
}
