package dev.nextreader.app

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.View
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import java.io.ByteArrayInputStream

/** No URL, web session, credentials or bridge into the document. */
internal class BookSnapshotFactory(private val messenger: BinaryMessenger) : PlatformViewFactory(null) {
    companion object {
        const val TYPE = "dev.nextreader.app/book_snapshot"
    }

    override fun create(context: Context, viewId: Int, args: Any?): PlatformView =
        BookSnapshot(context, MethodChannel(messenger, "$TYPE/$viewId"))
}

private class BookSnapshot(context: Context, private val channel: MethodChannel) : PlatformView {
    private val host = FrameLayout(context).apply {
        isSaveEnabled = false
        isSaveFromParentEnabled = false
        if (Build.VERSION.SDK_INT >= 26) {
            importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
        }
    }
    private val main = Handler(Looper.getMainLooper())
    private val document = SnapshotDocument()
    private var web: WebView? = null
    private var pending: MethodChannel.Result? = null
    private var closed = false
    @Volatile private var blocked = false

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "show" -> {
                    val projection = document.accept(call.arguments as? ByteArray)
                    if (projection == null) {
                        result.success(false)
                        close()
                    } else {
                        pending = result
                        try {
                            display(projection)
                        } catch (_: RuntimeException) {
                            // No WebView provider or the surface could not be created.
                            close()
                        }
                    }
                }
                "current" -> {
                    val view = web
                    val valid = view != null && document.current(view.url, visible(view))
                    result.success(valid)
                    if (!valid) close()
                }
                "release" -> {
                    close(notify = false)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun getView(): View = host

    override fun dispose() = close(notify = false)

    private fun visible(view: WebView) =
        !blocked && view.isAttachedToWindow && view.isShown &&
            view.windowVisibility == View.VISIBLE && view.width > 0 && view.height > 0

    // Revoke immediately, even during detachment or an off-thread resource
    // callback. Only remove the child on the main loop, outside that callback.
    private fun block() {
        blocked = true
        main.post { close() }
    }

    private fun display(projection: String) {
        val view = object : WebView(host.context) {
            var readyToDraw = false

            override fun onDraw(canvas: Canvas) {
                super.onDraw(canvas)
                if (!readyToDraw) return
                readyToDraw = false
                main.post { drawn(this) }
            }

            override fun onDetachedFromWindow() {
                if (web === this) block()
                super.onDetachedFromWindow()
            }

            override fun onWindowVisibilityChanged(visibility: Int) {
                super.onWindowVisibilityChanged(visibility)
                if (web === this && visibility != View.VISIBLE) block()
            }
        }
        web = view
        view.isSaveEnabled = false
        view.settings.apply {
            javaScriptEnabled = false
            domStorageEnabled = false
            allowFileAccess = false
            allowContentAccess = false
            blockNetworkLoads = true
            blockNetworkImage = true
            loadsImagesAutomatically = false
            cacheMode = WebSettings.LOAD_NO_CACHE
            setGeolocationEnabled(false)
            setSupportMultipleWindows(false)
            builtInZoomControls = true
            displayZoomControls = false
        }
        view.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(webView: WebView, request: WebResourceRequest): Boolean {
                close()
                return true
            }

            override fun shouldInterceptRequest(
                webView: WebView,
                request: WebResourceRequest,
            ): WebResourceResponse {
                document.takeMainFrame(request.isForMainFrame, request.method, request.url.scheme)?.let {
                    return WebResourceResponse("text/html", "utf-8", ByteArrayInputStream(it))
                }
                block()
                return WebResourceResponse(
                    "text/plain", "utf-8", 403, "Blocked", emptyMap(), ByteArrayInputStream(byteArrayOf()),
                )
            }

            override fun onReceivedError(webView: WebView, request: WebResourceRequest, error: WebResourceError) = close()

            override fun onRenderProcessGone(webView: WebView, detail: RenderProcessGoneDetail): Boolean {
                close()
                return true
            }

            override fun onPageStarted(webView: WebView, url: String?, favicon: Bitmap?) {
                if (!document.started(url)) close()
            }

            override fun onPageFinished(webView: WebView, url: String?) {
                if (!document.finished(url)) return close()
                // Page finish alone does not mean this frame is on screen.
                try {
                    view.postVisualStateCallback(0, object : WebView.VisualStateCallback() {
                        override fun onComplete(requestId: Long) {
                            if (web !== view) return
                            view.readyToDraw = true
                            view.invalidate()
                        }
                    })
                } catch (_: RuntimeException) {
                    close()
                }
            }
        }
        host.addView(view)
        // The only allowed input is Rust's escaped, fixed-tag UTF-8 rendering.
        // No base URL, navigation, external resources or source document.
        view.loadDataWithBaseURL(null, projection, "text/html", "UTF-8", null)
    }

    private fun drawn(view: WebView) {
        if (web !== view) return
        if (!document.painted(view.url, visible(view))) return close()
        pending?.success(true)
        pending = null
    }

    private fun close(notify: Boolean = true) {
        if (closed) return
        closed = true
        document.revoke()
        channel.setMethodCallHandler(null)
        pending?.success(false)
        pending = null
        if (notify) channel.invokeMethod("invalid", null)
        val view = web ?: return
        web = null
        host.visibility = View.INVISIBLE
        host.removeView(view)
        main.post { view.destroy() }
    }
}
