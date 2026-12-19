package dev.nextreader.app.probe.startup

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.os.SystemClock
import android.view.MotionEvent
import dev.nextreader.app.MainActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

private fun nowUs() = SystemClock.elapsedRealtimeNanos() / 1000L

private data class Run(
    val owner: String,
    val nonce: String,
    val mode: String,
    val iteration: Int,
    val warm: Boolean,
    val origin: Long,
)

// The handoff can only be consumed by this process, once, on the main thread.
private object Handoff {
    var pending: Run? = null
    var destroyed = false
}

class StartupActivity : MainActivity() {
    private var active: Run? = null
    private var scope: ProbeScope? = null
    private var channel: MethodChannel? = null
    private var guardUs = 0L
    private var handingOff = false

    override fun onCreate(savedInstanceState: Bundle?) {
        val begin = nowUs()
        active = runCatching {
            check(savedInstanceState == null && intent.data == null && intent.clipData == null)
            val request = if (intent.getBooleanExtra("warm", false)) {
                val previous = checkNotNull(Handoff.pending)
                check(Handoff.destroyed && previous.warm && previous.nonce == intent.getStringExtra("nonce"))
                Handoff.pending = null
                previous
            } else {
                check(Handoff.pending == null)
                Run(
                    checkNotNull(intent.getStringExtra("startupOwner")),
                    checkNotNull(intent.getStringExtra("nonce")),
                    checkNotNull(intent.getStringExtra("mode")),
                    intent.getIntExtra("iteration", -1),
                    false,
                    Process.getStartElapsedRealtime() * 1000L,
                )
            }
            check(token.matches(request.nonce))
            when (request.mode) {
                "seed", "resume", "check" -> check(request.iteration == 0 && !request.warm)
                "measure" -> check(request.iteration in 1..10)
                else -> error("invalid mode")
            }
            scope = ProbeScope(this, request.owner, request.mode)
            request
        }.getOrNull()
        // The Flutter host receives no external routes, data or shell flags.
        intent = Intent(this, StartupActivity::class.java)
        guardUs = nowUs() - begin
        super.onCreate(savedInstanceState)
        if (active == null) finish()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val run = active ?: return
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, PACKAGE).apply {
            setMethodCallHandler { call, result ->
                if (active !== run || handingOff) {
                    result.error("denied", null, null)
                    return@setMethodCallHandler
                }
                if (call.method == "location") {
                    val args = call.arguments as? Map<*, *>
                    val path = args?.get("path") as? String
                    result.success(args?.get("owner") == run.owner && path != null &&
                        runCatching { checkNotNull(scope).contains(path) }.getOrDefault(false))
                    return@setMethodCallHandler
                }
                if (call.arguments != run.owner) {
                    result.error("denied", null, null)
                    return@setMethodCallHandler
                }
                when (call.method) {
                    "open" -> result.success(
                        mapOf(
                            "nonce" to run.nonce, "mode" to run.mode, "iteration" to run.iteration,
                            "existing" to checkNotNull(scope).existing,
                            "condition" to if (run.warm) "warm" else "cold", "guardUs" to guardUs,
                        ),
                    )
                    "clock" -> result.success(nowUs() - run.origin)
                    "seal" -> {
                        val ok = run.mode in setOf("seed", "resume") &&
                            runCatching { checkNotNull(scope).seal() }.isSuccess
                        result.success(ok)
                    }
                    "warm" -> {
                        if (run.mode != "measure" || run.warm || isFinishing || !hasWindowFocus()) {
                            result.error("interrupted", null, null)
                        } else {
                            handingOff = true
                            Handoff.destroyed = false
                            Handoff.pending = run
                            result.success(true)
                            startActivity(Intent(this@StartupActivity, HandoffActivity::class.java))
                            finish()
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        active = null
        super.onNewIntent(Intent(this, StartupActivity::class.java))
        finish()
    }

    // Reject real touches. The harness injects only Flutter-local pointer events.
    override fun dispatchTouchEvent(event: MotionEvent): Boolean {
        active = null
        finish()
        return true
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        channel?.setMethodCallHandler(null)
        channel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onDestroy() {
        super.onDestroy()
        if (handingOff) Handoff.destroyed = true
        active = null
        scope = null
    }
}

/** Keep only the isolated package foregrounded. No home/settings intents. */
class HandoffActivity : Activity() {
    private val handler = Handler(Looper.getMainLooper())
    private var remaining = 100

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState != null || Handoff.pending == null) {
            finish()
        } else {
            handler.postDelayed(::restart, 500)
        }
    }

    private fun restart() {
        if (isFinishing || isDestroyed) return
        if (!Handoff.destroyed || !hasWindowFocus()) {
            if (--remaining > 0) handler.postDelayed(::restart, 50) else finish()
            return
        }
        val run = Handoff.pending ?: return finish()
        val reader = Intent(this, StartupActivity::class.java)
            .putExtra("warm", true).putExtra("nonce", run.nonce)
        Handoff.pending = run.copy(warm = true, origin = nowUs())
        startActivity(reader)
        finish()
    }

    override fun onDestroy() {
        handler.removeCallbacksAndMessages(null)
        super.onDestroy()
    }
}
