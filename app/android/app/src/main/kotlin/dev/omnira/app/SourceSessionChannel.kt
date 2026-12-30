package dev.omnira.app

import android.app.Activity
import android.app.Dialog
import android.content.pm.ApplicationInfo
import android.content.res.ColorStateList
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Rect
import android.graphics.Typeface
import android.graphics.drawable.ColorDrawable
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.net.http.SslError
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock.elapsedRealtime
import android.text.TextUtils
import android.util.Log
import android.view.Gravity
import android.view.KeyEvent
import android.view.View
import android.view.ViewGroup
import android.view.Window
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.view.WindowManager
import android.webkit.ClientCertRequest
import android.webkit.CookieManager
import android.webkit.HttpAuthHandler
import android.webkit.RenderProcessGoneDetail
import android.webkit.SslErrorHandler
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebStorage
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.Button
import android.widget.FrameLayout
import android.widget.ImageButton
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ProgressBar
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

/** A user-requested full-screen native WebView, separate from the reader's ordinary WebViews. */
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
            val page = SourceSessionPage.open(
                url,
                elapsedRealtime(),
                apiOrigin = apiOrigin as? String,
                expires = !browsing,
                allowSubdomains = browsing,
            )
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
                if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) {
                    visit.finish(unsupported = true)
                } else {
                    visit.show(url, title, confirm, cancel, label("back"), label("reload"), userAgent, args?.get("toolbar") as? Map<*, *>)
                }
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
        private var dialog: Dialog? = null
        private var step = 0L
        private var afterDraw: (() -> Unit)? = null
        private var actionButton: View? = null
        private var backButton: ImageButton? = null
        private var forwardButton: ImageButton? = null
        private var progressBar: ProgressBar? = null
        private var errorOverlay: LinearLayout? = null
        private var errorText: TextView? = null
        private var initialUrl: String = ""
        private var startedTargetLoad = false
        private var retriedBlankLoad = false
        private val upgradedRedirects = mutableSetOf<String>()
        private val debugBuild = (activity.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0

        private fun debugLog(event: String) {
            if (debugBuild) Log.d("OmniraWeb", event)
        }

        private fun showErrorOverlay(message: String) {
            main.post {
                errorText?.text = message
                errorOverlay?.visibility = View.VISIBLE
            }
        }

        private fun hideErrorOverlay() {
            main.post {
                errorOverlay?.visibility = View.GONE
            }
        }

        private fun enableAction(enabled: Boolean) {
            actionButton?.isEnabled = enabled
            actionButton?.alpha = if (enabled) 1f else 0.45f
        }

        private fun updateHistory(view: WebView) {
            backButton?.isEnabled = view.canGoBack()
            forwardButton?.isEnabled = view.canGoForward()
            for (control in listOfNotNull(backButton, forwardButton)) {
                control.alpha = if (control.isEnabled) 1f else 0.38f
            }
        }

        private fun navigating() {
            page.navigating()
            afterDraw = null
            enableAction(false)
        }

        private fun move(forward: Boolean = false): Boolean {
            val view = web ?: return false
            if (!resumed() || !view.hasWindowFocus() || !view.canGoBackOrForward(if (forward) 1 else -1)) return false
            val history = view.copyBackForwardList()
            val target = history.getItemAtIndex(history.currentIndex + (if (forward) 1 else -1))?.url
            if (!page.permits(target, elapsedRealtime())) return false
            navigating()
            if (forward) view.goForward() else view.goBack()
            return true
        }

        fun show(url: String, title: String, confirm: String, cancel: String, backLabel: String?, reloadLabel: String?, userAgent: String?, toolbar: Map<*, *>?) {
            initialUrl = url
            startedTargetLoad = false
            retriedBlankLoad = false
            upgradedRedirects.clear()
            val view = object : WebView(activity) {
                override fun onDraw(canvas: Canvas) {
                    super.onDraw(canvas)
                    val drawn = afterDraw ?: return
                    afterDraw = null
                    post { drawn() }
                }
            }
            web = view
            // Prefer an isolated WebView multi-profile when supported (Chromium 119+).
            // On older Android/MIUI WebViews without MULTI_PROFILE, fall back to an
            // ephemeral default WebView whose cookies, storage and cache are wiped
            // before loading and on close.
            val cookies: CookieManager = if (WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE)) {
                val isolated = runCatching {
                    WebViewCompat.setProfile(view, name)
                    val profile = WebViewCompat.getProfile(view)
                    check(profile.name == name)
                    assigned = true
                    profile.cookieManager
                }.getOrNull()
                isolated ?: run {
                    assigned = false
                    clearEphemeralDefault(view)
                    CookieManager.getInstance()
                }
            } else {
                clearEphemeralDefault(view)
                CookieManager.getInstance()
            }
            cookies.setAcceptCookie(true)
            // Allow third-party cookies in browse/publicCapture modes (no cookies ever leave
            // the browser in these modes) so Cloudflare Turnstile and CDN widgets work.
            cookies.setAcceptThirdPartyCookies(view, browsing || publicCapture)
            view.isSaveEnabled = false
            view.isSaveFromParentEnabled = false
            if (Build.VERSION.SDK_INT >= 26) view.importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
            if (Build.VERSION.SDK_INT >= 29) view.importantForContentCapture = View.IMPORTANT_FOR_CONTENT_CAPTURE_NO_EXCLUDE_DESCENDANTS
            view.settings.apply {
                // A site visit cannot hand off cookies, HTML or script output.
                // Keep the existing form-only policy for an approved sign-in.
                javaScriptEnabled = browsing || resource != null || page.apiOrigin != null
                if (resource != null && userAgent != null) {
                    userAgentString = userAgent
                } else if (browsing || publicCapture) {
                    // Remove the WebView "; wv)" token so Cloudflare/WAF pages treat it as a normal mobile browser.
                    userAgentString = userAgentString.replace("; wv)", ")")
                }
                domStorageEnabled = browsing || resource != null
                loadWithOverviewMode = true
                useWideViewPort = true
                builtInZoomControls = true
                displayZoomControls = false
                javaScriptCanOpenWindowsAutomatically = false
                allowContentAccess = false
                allowFileAccess = false
                mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
                cacheMode = if (browsing || publicCapture) WebSettings.LOAD_DEFAULT else WebSettings.LOAD_NO_CACHE
                setGeolocationEnabled(false)
                setSupportMultipleWindows(false)
            }
            view.webViewClient = this
            view.webChromeClient = object : WebChromeClient() {
                override fun onProgressChanged(webView: WebView?, newProgress: Int) {
                    if (web !== webView) return
                    val bar = progressBar ?: return
                    if (newProgress >= 100) {
                        bar.visibility = View.GONE
                    } else {
                        bar.visibility = View.VISIBLE
                        bar.progress = newProgress.coerceIn(5, 99)
                    }
                }
            }
            view.setDownloadListener { _, _, _, _, _ ->
                if (!browsing && !publicCapture) abort()
            }

            fun dp(value: Int) = (value * activity.resources.displayMetrics.density + 0.5f).toInt()
            fun color(key: String, fallback: Int) = (toolbar?.get(key) as? Number)?.toInt() ?: fallback
            val surfaceColor = color("surface", Color.WHITE)
            val ink = color("ink", Color.BLACK)
            val pillColor = color("pill", 0xFFE8EAED.toInt())
            val primaryColor = color("primary", 0xFF1A73E8.toInt())
            val onPrimaryColor = color("onPrimary", Color.WHITE)
            val dividerColor = (ink and 0x00ffffff) or 0x1F000000

            val displayOrigins = listOfNotNull(page.origin, page.apiOrigin).distinct().joinToString("\n")
            val origin = TextView(activity).apply {
                text = displayOrigins
                textDirection = View.TEXT_DIRECTION_LTR
                textAlignment = View.TEXT_ALIGNMENT_CENTER
                setTextColor(ink)
                textSize = 13f
                maxLines = if ('\n' in displayOrigins) 2 else 1
                ellipsize = TextUtils.TruncateAt.END
                background = GradientDrawable().apply {
                    cornerRadius = dp(20).toFloat()
                    setColor(pillColor)
                }
                setPadding(dp(12), dp(7), dp(12), dp(7))
            }
            val forwardLabel = (toolbar?.get("forward") as? String)?.takeIf { it.length in 1..256 } ?: ">"
            val resolvedBack = backLabel ?: cancel
            val resolvedReload = reloadLabel ?: "Reload"

            fun icon(label: String, image: Int, sizeDp: Int = 44, action: () -> Unit) = ImageButton(activity).apply {
                contentDescription = label
                if (Build.VERSION.SDK_INT >= 26) tooltipText = label
                setImageResource(image)
                setColorFilter(ink)
                scaleType = ImageView.ScaleType.CENTER_INSIDE
                filterTouchesWhenObscured = true
                background = RippleDrawable(
                    ColorStateList.valueOf((ink and 0x00ffffff) or 0x20000000),
                    null,
                    null,
                )
                setPadding(dp(10), dp(10), dp(10), dp(10))
                layoutParams = LinearLayout.LayoutParams(dp(sizeDp), dp(48))
                setOnClickListener { action() }
            }

            fun reload() {
                if (web !== view || !resumed() || !view.hasWindowFocus()) return
                val target = view.url
                hideErrorOverlay()
                upgradedRedirects.clear()
                navigating()
                if (target.isNullOrBlank() || target == "about:blank" || !page.permits(target, elapsedRealtime())) {
                    view.loadUrl(url)
                    return
                }
                view.reload()
            }

            val body = LinearLayout(activity).apply {
                orientation = LinearLayout.VERTICAL
                setBackgroundColor(surfaceColor)
                setOnApplyWindowInsetsListener { root, insets ->
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                        val bars = insets.getInsets(
                            WindowInsets.Type.systemBars() or
                                WindowInsets.Type.displayCutout() or
                                WindowInsets.Type.ime(),
                        )
                        root.setPadding(bars.left, bars.top, bars.right, bars.bottom)
                    } else {
                        @Suppress("DEPRECATION")
                        root.setPadding(
                            insets.systemWindowInsetLeft,
                            insets.systemWindowInsetTop,
                            insets.systemWindowInsetRight,
                            insets.systemWindowInsetBottom,
                        )
                    }
                    insets
                }

                // Single-row top browser bar: Close, Back, Forward, Origin pill, Reload
                val actions = LinearLayout(activity).apply {
                    orientation = LinearLayout.HORIZONTAL
                    gravity = Gravity.CENTER_VERTICAL
                    setBackgroundColor(surfaceColor)
                    setPadding(dp(2), dp(2), dp(2), dp(2))
                    addView(icon(cancel, R.drawable.web_close, 44) { finish() })
                    backButton = icon(resolvedBack, R.drawable.web_back, 40) { move(false) }
                    forwardButton = icon(forwardLabel, R.drawable.web_forward, 40) { move(true) }
                    addView(backButton)
                    addView(forwardButton)
                    updateHistory(view)
                    addView(
                        origin,
                        LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
                            marginStart = dp(4)
                            marginEnd = dp(4)
                        },
                    )
                    addView(icon(resolvedReload, R.drawable.web_reload, 44, ::reload))
                }
                addView(actions, ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)

                // Thin page-load progress indicator
                val progress = ProgressBar(activity, null, android.R.attr.progressBarStyleHorizontal).apply {
                    max = 100
                    progress = 10
                    progressTintList = ColorStateList.valueOf(primaryColor)
                    progressBackgroundTintList = ColorStateList.valueOf(dividerColor)
                    visibility = View.VISIBLE
                }
                progressBar = progress
                addView(progress, ViewGroup.LayoutParams.MATCH_PARENT, dp(3))

                // Subtle 1dp divider
                addView(
                    View(activity).apply { setBackgroundColor(dividerColor) },
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    dp(1),
                )

                // Full-height WebView container with explicit floating Fetch pill
                val content = FrameLayout(activity)
                content.addView(view, ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)

                // Visible inline error state so failed loads never appear as a blank white screen.
                val errMsg = TextView(activity).apply {
                    setTextColor(ink)
                    textSize = 14f
                    gravity = Gravity.CENTER
                    setPadding(dp(24), dp(12), dp(24), dp(16))
                }
                errorText = errMsg
                val retryBg = GradientDrawable().apply {
                    cornerRadius = dp(20).toFloat()
                    setColor(primaryColor)
                }
                val retryBtn = Button(activity).apply {
                    text = resolvedReload
                    isAllCaps = false
                    setTextColor(onPrimaryColor)
                    background = retryBg
                    setPadding(dp(24), dp(8), dp(24), dp(8))
                    setOnClickListener {
                        hideErrorOverlay()
                        reload()
                    }
                }
                val overlay = LinearLayout(activity).apply {
                    orientation = LinearLayout.VERTICAL
                    gravity = Gravity.CENTER
                    setBackgroundColor(surfaceColor)
                    visibility = View.GONE
                    addView(errMsg, ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
                    addView(retryBtn, ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT)
                }
                errorOverlay = overlay
                content.addView(overlay, ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)

                if (browsing || publicCapture) {
                    // Explicit user-triggered Fetch pill overlaid outside the page DOM.
                    val pillBg = GradientDrawable().apply {
                        cornerRadius = dp(24).toFloat()
                        setColor(primaryColor)
                    }
                    val ripple = RippleDrawable(
                        ColorStateList.valueOf((onPrimaryColor and 0x00ffffff) or 0x33000000),
                        pillBg,
                        pillBg,
                    )
                    val fetchPill = LinearLayout(activity).apply {
                        orientation = LinearLayout.HORIZONTAL
                        gravity = Gravity.CENTER_VERTICAL
                        isClickable = true
                        isFocusable = true
                        filterTouchesWhenObscured = true
                        contentDescription = confirm
                        if (Build.VERSION.SDK_INT >= 26) tooltipText = confirm
                        background = ripple
                        elevation = dp(6).toFloat()
                        minimumHeight = dp(48)
                        setPadding(dp(16), dp(10), dp(18), dp(10))
                        addView(
                            ImageView(activity).apply {
                                setImageResource(R.drawable.web_fetch)
                                setColorFilter(onPrimaryColor)
                                scaleType = ImageView.ScaleType.FIT_CENTER
                            },
                            LinearLayout.LayoutParams(dp(20), dp(20)).apply {
                                marginEnd = dp(8)
                            },
                        )
                        addView(
                            TextView(activity).apply {
                                text = confirm
                                setTextColor(onPrimaryColor)
                                textSize = 14f
                                typeface = Typeface.DEFAULT_BOLD
                                maxLines = 1
                                ellipsize = TextUtils.TruncateAt.END
                                maxWidth = dp(200)
                            },
                            LinearLayout.LayoutParams(
                                ViewGroup.LayoutParams.WRAP_CONTENT,
                                ViewGroup.LayoutParams.WRAP_CONTENT,
                            ),
                        )
                    }
                    actionButton = fetchPill
                    content.addView(
                        fetchPill,
                        FrameLayout.LayoutParams(
                            ViewGroup.LayoutParams.WRAP_CONTENT,
                            ViewGroup.LayoutParams.WRAP_CONTENT,
                            Gravity.BOTTOM or Gravity.END,
                        ).apply {
                            marginEnd = dp(16)
                            bottomMargin = dp(16)
                        },
                    )
                }

                addView(content, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))

                if (!browsing && !publicCapture) {
                    // Explicit consent/action footer for sign-in and verification handoff.
                    addView(
                        View(activity).apply { setBackgroundColor(dividerColor) },
                        ViewGroup.LayoutParams.MATCH_PARENT,
                        dp(1),
                    )
                    val footer = LinearLayout(activity).apply {
                        orientation = LinearLayout.VERTICAL
                        setBackgroundColor(surfaceColor)
                        setPadding(dp(16), dp(10), dp(16), dp(12))
                        addView(
                            TextView(activity).apply {
                                text = title
                                setTextColor((ink and 0x00ffffff) or 0xBF000000.toInt())
                                textSize = 12f
                                maxLines = 2
                                ellipsize = TextUtils.TruncateAt.END
                            },
                            LinearLayout.LayoutParams(
                                ViewGroup.LayoutParams.MATCH_PARENT,
                                ViewGroup.LayoutParams.WRAP_CONTENT,
                            ).apply {
                                bottomMargin = dp(8)
                            },
                        )
                        val btnBg = GradientDrawable().apply {
                            cornerRadius = dp(24).toFloat()
                            setColor(primaryColor)
                        }
                        val confirmBtn = Button(activity).apply {
                            text = confirm
                            isAllCaps = false
                            setTextColor(onPrimaryColor)
                            textSize = 14f
                            typeface = Typeface.DEFAULT_BOLD
                            filterTouchesWhenObscured = true
                            background = RippleDrawable(
                                ColorStateList.valueOf((onPrimaryColor and 0x00ffffff) or 0x33000000),
                                btnBg,
                                btnBg,
                            )
                        }
                        actionButton = confirmBtn
                        addView(confirmBtn, ViewGroup.LayoutParams.MATCH_PARENT, dp(48))
                    }
                    addView(footer, ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
                }
            }

            val prompt = Dialog(activity, R.style.NormalTheme).apply {
                requestWindowFeature(Window.FEATURE_NO_TITLE)
                setContentView(
                    body,
                    ViewGroup.LayoutParams(
                        ViewGroup.LayoutParams.MATCH_PARENT,
                        ViewGroup.LayoutParams.MATCH_PARENT,
                    ),
                )
                setCancelable(true)
                setOnCancelListener { finish() }
                setOnDismissListener { finish() }
                setOnKeyListener { _, key, event ->
                    key == KeyEvent.KEYCODE_BACK && event.action == KeyEvent.ACTION_UP &&
                        !event.isCanceled && move()
                }
            }
            dialog = prompt
            val window = checkNotNull(prompt.window)
            if (!browsing && !publicCapture) {
                window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
            }
            window.setBackgroundDrawable(ColorDrawable(surfaceColor))
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                val r = Color.red(surfaceColor)
                val g = Color.green(surfaceColor)
                val b = Color.blue(surfaceColor)
                val lightSurface = (0.299 * r + 0.587 * g + 0.114 * b) > 140
                val mask = WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS or
                    WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS
                window.insetsController?.setSystemBarsAppearance(if (lightSurface) mask else 0, mask)
            }
            prompt.show()
            window.clearFlags(WindowManager.LayoutParams.FLAG_ALT_FOCUSABLE_IM)
            window.setLayout(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
            body.requestApplyInsets()
            enableAction(false)

            checkNotNull(actionButton).apply {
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
            if (page.expires) {
                main.postDelayed({ finish() }, SourceSessionPage.TIMEOUT_MS)
            }
            debugLog("loadUrl start browsing=$browsing publicCapture=$publicCapture assigned=$assigned")
            view.post {
                if (web === view && !startedTargetLoad) {
                    view.loadUrl(url)
                }
            }
        }

        private fun clearEphemeralDefault(view: WebView?) {
            runCatching {
                val cm = CookieManager.getInstance()
                cm.removeAllCookies(null)
                cm.flush()
            }
            runCatching { WebStorage.getInstance().deleteAllData() }
            runCatching { view?.clearCache(true) }
            runCatching { view?.clearFormData() }
            runCatching { view?.clearHistory() }
        }

        private fun confirmed(view: WebView, url: String?, visible: Boolean): Map<String, Any>? =
            page.confirm(url, visible, elapsedRealtime()) {
                val targetUrl = checkNotNull(url)
                val manager = if (assigned) {
                    val isolated = WebViewCompat.getProfile(view)
                    check(isolated.name == name)
                    isolated.cookieManager
                } else {
                    CookieManager.getInstance()
                }
                if (WebViewFeature.isFeatureSupported(WebViewFeature.GET_COOKIE_INFO)) {
                    CookieManagerCompat.getCookieInfo(manager, targetUrl)
                } else {
                    SourceSessionPage.legacyCookieLines(manager.getCookie(targetUrl))
                }
            }

        // Legacy rendered pages can leave the browser only on a user gesture
        // at the exact approved resource. Never return an intervening form.
        private fun render(view: WebView, current: String, visible: () -> Boolean) {
            val generation = step
            enableAction(false)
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
                    enableAction(true)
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
            val targetUrl = request.url.toString()
            if (request.isForMainFrame) {
                val now = elapsedRealtime()
                if (page.permits(targetUrl, now)) {
                    val sameDocAnchor = '#' in targetUrl &&
                        targetUrl.substringBefore('#') == view.url?.substringBefore('#')
                    if (!sameDocAnchor) navigating()
                    return false
                }
                val upgraded = if (browsing || publicCapture) page.upgradeHttpRedirect(targetUrl, now) else null
                if (upgraded != null && upgradedRedirects.add(upgraded)) {
                    debugLog("upgraded http redirect to https host=${request.url.host} path=${request.url.path}")
                    navigating()
                    view.post { if (web === view) view.loadUrl(upgraded) }
                    return true
                }
                debugLog("blocked override mainFrame scheme=${request.url.scheme} host=${request.url.host} path=${request.url.path}")
                if (browsing || publicCapture) {
                    progressBar?.visibility = View.GONE
                    showErrorOverlay("Blocked redirect to ${request.url.scheme ?: "unknown"}://${request.url.host ?: "unknown"}")
                } else {
                    abort()
                }
                return true
            }
            return !SourceSessionPage.isPublicHttps(targetUrl)
        }

        override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
            val targetUrl = request.url.toString()
            val method = request.method
            if (request.isForMainFrame) {
                if ((method == "GET" || method == "POST") &&
                    page.permits(targetUrl, elapsedRealtime())) return null
                debugLog("blocked mainFrame method=$method host=${request.url.host}")
                if (browsing || publicCapture) {
                    showErrorOverlay("Redirected outside ${page.origin} (${request.url.host ?: "unknown"})")
                } else {
                    abort()
                }
                return WebResourceResponse(
                    "text/plain", "utf-8", 403, "Blocked", emptyMap(), ByteArrayInputStream(byteArrayOf()),
                )
            }
            // Allow public HTTPS subresources (CSS, JS, images, fonts, challenge scripts)
            // while blocking cleartext HTTP, file/content schemes and local/private hosts.
            if ((method == "GET" || method == "POST" || method == "HEAD" || method == "OPTIONS") &&
                SourceSessionPage.isPublicHttps(targetUrl)) return null
            debugLog("blocked subresource method=$method scheme=${request.url.scheme} host=${request.url.host}")
            return WebResourceResponse(
                "text/plain", "utf-8", 403, "Blocked", emptyMap(), ByteArrayInputStream(byteArrayOf()),
            )
        }

        override fun onReceivedSslError(view: WebView, handler: SslErrorHandler, error: SslError) {
            debugLog("onReceivedSslError primaryError=${error.primaryError}")
            handler.cancel()
            progressBar?.visibility = View.GONE
            if (browsing || publicCapture) {
                navigating()
                showErrorOverlay("SSL error (${error.primaryError})")
            } else {
                abort()
            }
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
            if (!request.isForMainFrame) return
            val desc = error.description?.toString().orEmpty()
            debugLog("onReceivedError code=${error.errorCode} desc=$desc")
            progressBar?.visibility = View.GONE
            if (browsing || publicCapture) {
                navigating()
                updateHistory(view)
                showErrorOverlay(if (desc.isNotBlank()) desc else "Connection error (${error.errorCode})")
            } else {
                abort()
            }
        }

        override fun onReceivedHttpError(view: WebView, request: WebResourceRequest, error: WebResourceResponse) {
            if (request.isForMainFrame) {
                debugLog("onReceivedHttpError status=${error.statusCode} host=${request.url.host}")
            }
            // Let a human handle an interstitial. The host still rejects a
            // challenge response or a submission for a different resource.
            if (request.isForMainFrame && !browsing && resource == null && page.apiOrigin == null) abort()
        }

        override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
            debugLog("onRenderProcessGone didCrash=${detail.didCrash()}")
            abort()
            return true
        }

        override fun onPageStarted(view: WebView, url: String?, favicon: Bitmap?) {
            val permitted = page.permits(url, elapsedRealtime())
            debugLog("onPageStarted permitted=$permitted isBlank=${url == "about:blank"}")
            if (url == "about:blank" && !startedTargetLoad) return
            if (permitted) startedTargetLoad = true
            hideErrorOverlay()
            enableAction(false)
            afterDraw = null
            progressBar?.visibility = View.VISIBLE
            progressBar?.progress = 15
            updateHistory(view)
            step = page.started(url, elapsedRealtime()) ?: return abort()
        }

        override fun onPageFinished(view: WebView, url: String?) {
            if ((url.isNullOrBlank() || url == "about:blank") && !startedTargetLoad) {
                debugLog("onPageFinished initial about:blank retried=$retriedBlankLoad")
                if (!retriedBlankLoad && initialUrl.isNotEmpty()) {
                    retriedBlankLoad = true
                    view.post {
                        if (web === view && !startedTargetLoad) {
                            view.loadUrl(initialUrl)
                        }
                    }
                }
                return
            }
            val permitted = page.permits(url, elapsedRealtime())
            val finUri = android.net.Uri.parse(url ?: "")
            val curUri = android.net.Uri.parse(view.url ?: "")
            debugLog("onPageFinished permitted=$permitted sameUrl=${url == view.url} finScheme=${finUri.scheme} finHost=${finUri.host} curScheme=${curUri.scheme} curHost=${curUri.host}")
            progressBar?.visibility = View.GONE
            if (!permitted) {
                if (browsing || publicCapture) {
                    navigating()
                    updateHistory(view)
                    return
                }
                return abort()
            }
            if (web !== view || url != view.url) return
            updateHistory(view)
            try {
                view.postVisualStateCallback(step, object : WebView.VisualStateCallback() {
                    override fun onComplete(requestId: Long) {
                        debugLog("visualStateComplete req=$requestId step=$step")
                        if (web !== view || requestId != step) return
                        afterDraw = {
                            val painted = page.painted(requestId, url, elapsedRealtime())
                            debugLog("afterDraw painted=$painted")
                            if (web === view && url == view.url && painted) {
                                enableAction(resource == null || page.sameResource(resource, url))
                                updateHistory(view)
                            }
                        }
                        view.invalidate()
                    }
                })
            } catch (_: RuntimeException) {
                if (browsing || publicCapture) navigating() else abort()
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
            if (!assigned) clearEphemeralDefault(view)
            runCatching { view?.destroy() }
            val removed = !assigned || runCatching { ProfileStore.getInstance().deleteProfile(name) }.getOrDefault(false)
            if (unsupported || (!removed && !browsing && !publicCapture)) result.error("unsupported", null, null)
            else result.success(reply.takeIf { resumed() && !page.expired(elapsedRealtime()) })
        }
    }
}
