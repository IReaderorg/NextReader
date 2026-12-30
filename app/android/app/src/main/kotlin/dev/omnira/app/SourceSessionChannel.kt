package dev.omnira.app

import android.app.Activity
import android.app.AlertDialog
import android.content.DialogInterface
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Rect
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock.elapsedRealtime
import android.view.KeyEvent
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.webkit.ClientCertRequest
import android.webkit.HttpAuthHandler
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import androidx.webkit.CookieManagerCompat
import androidx.webkit.ProfileStore
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayInputStream
import java.util.UUID
import org.json.JSONObject
import org.json.JSONTokener

/** A user-requested native form, separate from the reader's ordinary WebViews. */
internal class SourceSessionChannel(
    private val activity: Activity,
    messenger: BinaryMessenger,
    private val resumed: () -> Boolean,
) {
    private val channel = MethodChannel(messenger, "dev.omnira/source_session")
    private var active: Handoff? = null

    init {
        channel.setMethodCallHandler { call, result ->
            val visitId = (call.arguments as? Map<*, *>)?.get("visit") as? String
            if (call.method == "close") {
                if (!visitId.isNullOrBlank()) active?.takeIf { it.id == visitId }?.finish()
                return@setMethodCallHandler result.success(null)
            }
            val browsing = call.method == "browse"
            val rendered = call.method == "render"
            if (!browsing && !rendered && call.method != "open") {
                return@setMethodCallHandler result.notImplemented()
            }
            if (active != null || !resumed() || !activity.hasWindowFocus()) {
                return@setMethodCallHandler result.success(null)
            }
            val args = call.arguments as? Map<*, *>
            fun label(key: String) = (args?.get(key) as? String)?.takeIf { it.isNotBlank() && it.length <= 256 }
            val url = args?.get("url") as? String
            val apiOrigin = args?.get("apiOrigin")
            if (apiOrigin != null && (apiOrigin !is String || browsing || rendered)) {
                return@setMethodCallHandler result.error("invalid", null, null)
            }
            val page = SourceSessionPage.open(url, elapsedRealtime(), apiOrigin = apiOrigin as? String)
            val title = label("title")
            val confirm = label("confirm")
            val cancel = label("cancel")
            if (page == null || url == null || title == null || confirm == null || cancel == null) {
                return@setMethodCallHandler result.error("invalid", null, null)
            }
            val waitFor = args?.get("selector") as? String
            val userAgent = args?.get("agent") as? String
            val publicCapture = args?.get("publicCapture") == true
            if (visitId != null && (visitId.isBlank() || visitId.length > 64) ||
                publicCapture && (!rendered || userAgent != null) ||
                (browsing || rendered) && visitId == null ||
                waitFor != null && (!rendered || waitFor.length > 512 || waitFor.any(Char::isISOControl)) ||
                userAgent != null && (!rendered || userAgent.length !in 1..512 || userAgent.any(Char::isISOControl))
            ) {
                return@setMethodCallHandler result.error("invalid", null, null)
            }
            val visit = Handoff(page, result, visitId, browsing, if (rendered) url else null, waitFor, publicCapture)
            active = visit
            try {
                if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N ||
                    !WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE) ||
                    !browsing && !publicCapture && !WebViewFeature.isFeatureSupported(WebViewFeature.GET_COOKIE_INFO)
                ) visit.finish(unsupported = true) else visit.show(url, title, confirm, cancel, label("back"), label("reload"), userAgent)
            } catch (_: RuntimeException) {
                visit.finish(unsupported = true)
            } catch (_: LinkageError) {
                visit.finish(unsupported = true)
            }
        }
    }

    fun cancel() {
        active?.finish()
    }

    fun close() {
        channel.setMethodCallHandler(null)
        cancel()
    }

    private inner class Handoff(
        val page: SourceSessionPage, val result: MethodChannel.Result,
        val id: String?, private val browsing: Boolean,
        private val resource: String?, private val selector: String?,
        private val publicCapture: Boolean,
    ) : WebViewClient() {
        private val main = Handler(Looper.getMainLooper())
        private val name = "omnira-session-" + UUID.randomUUID()
        private var assigned = false
        private var web: WebView? = null
        private var dialog: AlertDialog? = null
        private var step = 0L
        private var afterDraw: (() -> Unit)? = null
        private val button get() = dialog?.getButton(DialogInterface.BUTTON_POSITIVE)

        private fun navigating() {
            page.navigating()
            afterDraw = null
            button?.isEnabled = false
        }

        private fun back(): Boolean {
            val view = web ?: return false
            if (!resumed() || !view.canGoBack()) return false
            val history = view.copyBackForwardList()
            val target = history.getItemAtIndex(history.currentIndex - 1)?.url
            if (!page.permits(target, elapsedRealtime())) return false
            navigating()
            view.goBack()
            return true
        }

        fun show(url: String, title: String, confirm: String, cancel: String, backLabel: String?, reloadLabel: String?, userAgent: String?) {
            val view = object : WebView(activity) {
                override fun onDraw(canvas: Canvas) {
                    super.onDraw(canvas)
                    val drawn = afterDraw ?: return
                    afterDraw = null
                    post { drawn() }
                }
            }
            web = view
            // Set the profile before any WebView use. Loading it via
            // ProfileStore.getOrCreateProfile would prevent deletion.
            assigned = true
            WebViewCompat.setProfile(view, name)
            val profile = WebViewCompat.getProfile(view)
            check(profile.name == name)
            profile.cookieManager.setAcceptThirdPartyCookies(view, false)
            view.isSaveEnabled = false
            view.isSaveFromParentEnabled = false
            if (Build.VERSION.SDK_INT >= 26) view.importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
            if (Build.VERSION.SDK_INT >= 29) view.importantForContentCapture = View.IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS
            view.settings.apply {
                // A site visit cannot hand off cookies, HTML or script output.
                // Keep the existing form-only policy for an approved sign-in.
                javaScriptEnabled = browsing || resource != null || page.apiOrigin != null
                if (resource != null && userAgent != null) userAgentString = userAgent
                domStorageEnabled = false
                javaScriptCanOpenWindowsAutomatically = false
                allowContentAccess = false
                allowFileAccess = false
                mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
                cacheMode = WebSettings.LOAD_NO_CACHE
                setGeolocationEnabled(false)
                setSupportMultipleWindows(false)
            }
            view.webViewClient = this
            view.setDownloadListener { _, _, _, _, _ -> abort() }
            val displayOrigins = listOfNotNull(page.origin, page.apiOrigin).distinct().joinToString("\n")
            val origin = TextView(activity).apply {
                text = displayOrigins
                textDirection = View.TEXT_DIRECTION_LTR
                textAlignment = View.TEXT_ALIGNMENT_CENTER
            }
            val body = LinearLayout(activity).apply {
                orientation = LinearLayout.VERTICAL
                val actions = LinearLayout(activity).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = android.view.Gravity.CENTER_VERTICAL
                    addView(origin, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
                    if (reloadLabel != null) addView(Button(activity).apply {
                        text = reloadLabel
                        isAllCaps = false
                        filterTouchesWhenObscured = true
                        setOnClickListener {
                            if (web !== view || !resumed() || !view.hasWindowFocus() ||
                                !page.permits(view.url, elapsedRealtime())) return@setOnClickListener
                            navigating()
                            view.reload()
                        }
                    })
                }
                addView(actions, ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
                addView(view, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
            }
            val prompt = AlertDialog.Builder(activity)
                .setTitle(title)
                .setView(body)
                .setPositiveButton(confirm, null)
                .apply { if (backLabel != null) setNeutralButton(backLabel, null) }
                .setNegativeButton(cancel) { _, _ -> finish() }
                .setOnCancelListener { finish() }
                .create()
            dialog = prompt
            val window = checkNotNull(prompt.window)
            window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
            prompt.setOnDismissListener { finish() }
            prompt.setOnKeyListener { _, key, event ->
                key == KeyEvent.KEYCODE_BACK && event.action == KeyEvent.ACTION_UP &&
                    !event.isCanceled && back()
            }
            prompt.show()
            prompt.getButton(DialogInterface.BUTTON_NEUTRAL)?.apply {
                isEnabled = false
                filterTouchesWhenObscured = true
                setOnClickListener { back() }
            }
            window.clearFlags(WindowManager.LayoutParams.FLAG_ALT_FOCUSABLE_IM)
            window.setLayout(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
            checkNotNull(button).apply {
                isEnabled = false
                filterTouchesWhenObscured = true
                setOnClickListener {
                    fun visible(): Boolean {
                        val area = Rect()
                        val layout = origin.layout
                        return isShown && resumed() && prompt.isShowing && view.hasWindowFocus() &&
                            view.isShown && view.width > 0 && view.height > 0 &&
                            layout != null && layout.height <= origin.height - origin.compoundPaddingTop - origin.compoundPaddingBottom &&
                            origin.getGlobalVisibleRect(area) && area.height() == origin.height &&
                            area.width() == origin.width && origin.text == displayOrigins
                    }
                    try {
                        val current = view.url
                        if (web !== view || !page.readyFor(step, current, elapsedRealtime())) return@setOnClickListener
                        if (browsing) {
                            val done = page.visited(current, visible(), elapsedRealtime())
                            finish(if (done) mapOf("visited" to true) else null)
                            return@setOnClickListener
                        }
                        if (resource != null) {
                            if (!visible() || !page.sameResource(resource, current)) return@setOnClickListener
                            render(view, checkNotNull(current), ::visible)
                        } else {
                            finish(confirmed(view, current, visible()))
                        }
                    } catch (_: RuntimeException) {
                        finish(unsupported = true)
                    } catch (_: LinkageError) {
                        finish(unsupported = true)
                    }
                }
            }
            main.postDelayed({ finish() }, SourceSessionPage.TIMEOUT_MS)
            view.loadUrl(url)
        }

        private fun confirmed(view: WebView, url: String?, visible: Boolean): Map<String, Any>? =
            page.confirm(url, visible, elapsedRealtime()) {
                val isolated = WebViewCompat.getProfile(view)
                check(isolated.name == name)
                CookieManagerCompat.getCookieInfo(isolated.cookieManager, checkNotNull(url))
            }

        // Legacy rendered pages can leave the browser only on a user gesture
        // at the exact approved resource. Never return an intervening form.
        private fun render(view: WebView, current: String, visible: () -> Boolean) {
            val generation = step
            button?.isEnabled = false
            val script = """
                (function () {
                  try {
                    const selector = ${JSONObject.quote(selector ?: "")};
                    if (document.readyState === 'loading' || location.href !== ${JSONObject.quote(current)} ||
                        (selector && !document.querySelector(selector)) ||
                        ($publicCapture && document.contentType !== 'text/html') ||
                        document.querySelector('input[type=password],input[autocomplete~="username" i],input[autocomplete~="one-time-code" i],input[autocomplete~="current-password" i],input[autocomplete~="new-password" i],#challenge-form,#challenge-running,#challenge-stage,#challenge-error-text,.cf-turnstile,iframe[src*="challenges.cloudflare.com"],#cf-please-wait')) return '';
                    const html = !document.contentType || document.contentType.includes('html');
                    const text = html ? document.documentElement.outerHTML : document.body.innerText;
                    return text.length <= 2097152 && new TextEncoder().encode(text).length <= 2097152 ? text : '';
                  } catch (_) { return ''; }
                })()
            """.trimIndent()
            view.evaluateJavascript(script) { raw ->
                if (web !== view || view.url != current ||
                    !page.readyFor(generation, current, elapsedRealtime())
                ) return@evaluateJavascript
                val html = runCatching {
                    if (raw == null || raw.length > 12_582_914) null else JSONTokener(raw).nextValue() as? String
                }.getOrNull()
                if (html.isNullOrBlank() || html.toByteArray().size > 2_097_152) {
                    button?.isEnabled = true
                    return@evaluateJavascript
                }
                try {
                    if (publicCapture) {
                        val approved = page.visited(current, visible(), elapsedRealtime())
                        finish(if (approved) mapOf("finalUrl" to current, "cookies" to emptyList<String>(), "html" to html) else null)
                    } else {
                        finish(confirmed(view, current, visible())?.plus("html" to html))
                    }
                } catch (_: RuntimeException) {
                    finish(unsupported = true)
                } catch (_: LinkageError) {
                    finish(unsupported = true)
                }
            }
        }

        private fun abort() {
            page.revoke()
            main.post { finish() }
        }

        override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
            if (web !== view) return true
            if (page.permits(request.url.toString(), elapsedRealtime())) {
                if (request.isForMainFrame) navigating()
                return false
            }
            if (request.isForMainFrame && !browsing) abort()
            return true
        }

        override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
            if ((request.method == "GET" || request.method == "POST") &&
                page.permits(request.url.toString(), elapsedRealtime())) return null
            if (request.isForMainFrame) abort()
            return WebResourceResponse(
                "text/plain", "utf-8", 403, "Blocked", emptyMap(), ByteArrayInputStream(byteArrayOf()),
            )
        }

        override fun onReceivedClientCertRequest(view: WebView, request: ClientCertRequest) {
            request.ignore()
            abort()
        }

        override fun onReceivedHttpAuthRequest(view: WebView, handler: HttpAuthHandler, host: String?, realm: String?) {
            handler.cancel()
            abort()
        }

        override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
            if (request.isForMainFrame) abort()
        }

        override fun onReceivedHttpError(view: WebView, request: WebResourceRequest, error: WebResourceResponse) {
            // Let a human handle an interstitial. The host still rejects a
            // challenge response or a submission for a different resource.
            if (request.isForMainFrame && !browsing && resource == null && page.apiOrigin == null) abort()
        }

        override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
            abort()
            return true
        }

        override fun onPageStarted(view: WebView, url: String?, favicon: Bitmap?) {
            button?.isEnabled = false
            afterDraw = null
            step = page.started(url, elapsedRealtime()) ?: return abort()
        }

        override fun onPageFinished(view: WebView, url: String?) {
            if (!page.permits(url, elapsedRealtime())) return abort()
            if (web !== view || url != view.url) return
            try {
                view.postVisualStateCallback(step, object : WebView.VisualStateCallback() {
                    override fun onComplete(requestId: Long) {
                        if (web !== view || requestId != step) return
                        afterDraw = {
                            if (web === view && url == view.url && page.painted(requestId, url, elapsedRealtime())) {
                                button?.isEnabled = resource == null || page.sameResource(resource, url)
                                dialog?.getButton(DialogInterface.BUTTON_NEUTRAL)?.isEnabled = view.canGoBack()
                            }
                        }
                        view.invalidate()
                    }
                })
            } catch (_: RuntimeException) {
                abort()
            }
        }

        fun finish(reply: Map<String, Any>? = null, unsupported: Boolean = false) {
            if (active !== this) return
            active = null
            page.revoke()
            main.removeCallbacksAndMessages(null)
            afterDraw = null
            val view = web
            web = null
            runCatching { dialog?.dismiss() }
            dialog = null
            runCatching { (view?.parent as? ViewGroup)?.removeView(view) }
            runCatching { view?.destroy() }
            val removed = !assigned || runCatching { ProfileStore.getInstance().deleteProfile(name) }.getOrDefault(false)
            if (unsupported || !removed) result.error("unsupported", null, null)
            else result.success(reply.takeIf { resumed() && !page.expired(elapsedRealtime()) })
        }
    }
}
