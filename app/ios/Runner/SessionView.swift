import Flutter
import UIKit
import WebKit

final class SessionFactory: NSObject, FlutterPlatformViewFactory {
  let messenger: FlutterBinaryMessenger

  init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
    super.init()
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    FlutterStandardMessageCodec.sharedInstance()
  }

  func create(withFrame frame: CGRect, viewIdentifier viewId: Int64, arguments args: Any?)
    -> FlutterPlatformView {
    SessionView(frame: frame, id: viewId, arguments: args as? [String: Any] ?? [String: Any](), messenger: messenger)
  }
}

/// The plugin's cookie manager reads the default store even for a private web view.
/// Keep navigation and cookie capture in the same nonpersistent store instead.
final class SessionView: NSObject, FlutterPlatformView, WKNavigationDelegate, WKUIDelegate {
  private let browser: WKWebView
  private let channel: FlutterMethodChannel
  private let approved: URL?
  private let render: Bool
  private let publicCapture: Bool
  private var revision = 0
  private var closed = false
  private var observation: NSKeyValueObservation?

  init(frame: CGRect, id: Int64, arguments: [String: Any], messenger: FlutterBinaryMessenger) {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    config.preferences.javaScriptCanOpenWindowsAutomatically = false
    browser = WKWebView(frame: frame, configuration: config)
    channel = FlutterMethodChannel(name: "dev.omnira.app/source_webview/\(id)", binaryMessenger: messenger)
    approved = (arguments["url"] as? String).flatMap { URL(string: $0) }
    render = arguments["render"] as? Bool == true
    publicCapture = arguments["publicCapture"] as? Bool == true
    super.init()
    browser.navigationDelegate = self
    browser.uiDelegate = self
    browser.allowsBackForwardNavigationGestures = true
    browser.allowsLinkPreview = false
    if render, let agent = arguments["agent"] as? String, !agent.isEmpty,
       agent.utf8.count <= 512, !agent.contains("\n"), !agent.contains("\r") {
      browser.customUserAgent = agent
    }
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { return result(Self.invalid) }
      self.handle(call, result: result)
    }
    observation = browser.observe(\.url, options: [.new]) { [weak self] _, _ in self?.changed() }
    if let page = approved, page.fragment == nil, Self.allows(page, approved: page) {
      browser.load(URLRequest(url: page, cachePolicy: .reloadIgnoringLocalCacheData))
    }
  }

  func view() -> UIView { browser }

  private static var invalid: FlutterError {
    FlutterError(code: "source.session", message: nil, details: nil)
  }

  static func allows(_ url: URL?, approved: URL?) -> Bool {
    guard let page = url, approved != nil,
          let scheme = page.scheme?.lowercased(), (scheme == "https" || scheme == "http"),
          let host = page.host?.lowercased(), !host.isEmpty,
          page.user == nil, page.password == nil,
          page.absoluteString.utf8.count <= 4096,
          (1...65535).contains(page.port ?? (scheme == "https" ? 443 : 80)) else { return false }
    return true
  }

  // WKWebView may add "/" at the site root or omit the default port.
  // Preserve the document identity, including scheme, host, port, encoded path and query bytes.
  static func requestedPage(_ page: URL, approved: URL?) -> Bool {
    guard let approved = approved, allows(page, approved: approved),
          let scheme = page.scheme?.lowercased(),
          let expectedScheme = approved.scheme?.lowercased(),
          scheme == expectedScheme,
          let host = page.host?.lowercased(),
          let expectedHost = approved.host?.lowercased(),
          host == expectedHost,
          (page.port ?? (scheme == "https" ? 443 : 80)) ==
            (approved.port ?? (expectedScheme == "https" ? 443 : 80)),
          approved.user == nil, approved.password == nil,
          approved.fragment == nil, page.fragment == nil,
          let actual = URLComponents(url: page, resolvingAgainstBaseURL: false),
          let original = URLComponents(url: approved, resolvingAgainstBaseURL: false)
    else { return false }
    let path = actual.percentEncodedPath
    let expected = original.percentEncodedPath
    return (path.isEmpty ? "/" : path) == (expected.isEmpty ? "/" : expected) &&
      actual.percentEncodedQuery == original.percentEncodedQuery
  }

  private func changed() {
    if closed { return }
    revision &+= 1
    channel.invokeMethod("changed", arguments: nil)
  }

  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
               decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
    guard !closed, let target = action.targetFrame else { return decisionHandler(.cancel) }
    if !target.isMainFrame {
      let scheme = action.request.url?.scheme?.lowercased()
      return decisionHandler(
        scheme == "https" || scheme == "http" || action.request.url?.absoluteString == "about:blank"
          ? .allow
          : .cancel
      )
    }
    decisionHandler(Self.allows(action.request.url, approved: approved) ? .allow : .cancel)
  }

  func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
               decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
    let allowed = !closed && response.canShowMIMEType &&
      (!response.isForMainFrame || Self.allows(response.response.url, approved: approved))
    decisionHandler(allowed ? .allow : .cancel)
  }

  func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
               initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
               decisionHandler: @escaping (WKPermissionDecision) -> Void) {
    decisionHandler(.deny)
  }

  func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { changed() }
  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { changed() }
  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { changed() }
  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
               withError error: Error) { changed() }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    if call.method == "dispose" {
      closed = true
      observation = nil
      channel.setMethodCallHandler(nil)
      browser.stopLoading()
      browser.navigationDelegate = nil
      browser.uiDelegate = nil
      return result(nil)
    }
    guard !closed, UIApplication.shared.applicationState == .active else { return result(Self.invalid) }
    switch call.method {
    case "reload":
      if browser.url == nil, let page = approved, Self.allows(page, approved: approved) {
        browser.load(URLRequest(url: page))
      } else {
        browser.reload()
      }
      return result(nil)
    case "history":
      return result((browser.canGoBack ? 1 : 0) | (browser.canGoForward ? 2 : 0))
    case "forward":
      guard let next = browser.backForwardList.forwardItem,
            Self.allows(next.url, approved: approved) else { return result(false) }
      return result(browser.goForward() != nil)
    case "back":
      return result(browser.canGoBack && browser.goBack() != nil)
    default: break
    }
    guard let page = browser.url, !browser.isLoading, Self.allows(page, approved: approved)
    else { return result(Self.invalid) }
    let token = revision
    let current = { [weak self] in
      guard let self = self else { return false }
      return !self.closed && self.revision == token && self.browser.url == page &&
        !self.browser.isLoading && UIApplication.shared.applicationState == .active
    }
    switch call.method {
    case "url":
      result(page.absoluteString)
    case "evaluate":
      // The app sends only the bounded readiness and content scripts used
      // by the other native platforms. Sign-in views never execute these.
      guard render, Self.requestedPage(page, approved: approved), let script = call.arguments as? String,
            script.utf8.count <= 65536 else { return result(Self.invalid) }
      browser.evaluateJavaScript(script, in: nil, in: .defaultClient) { response in
        guard current(), case .success(let value) = response,
              let text = value as? String, text.utf8.count <= 2_097_152 else { return result(Self.invalid) }
        result(text)
      }
    case "cookies":
      guard !publicCapture, !render || Self.requestedPage(page, approved: approved)
      else { return result(Self.invalid) }
      browser.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
        guard current(), let rows = Self.applicable(cookies, to: page) else { return result(Self.invalid) }
        result(rows)
      }
    default: result(FlutterMethodNotImplemented)
    }
  }

  // An empty store is valid for a rendered page. Reject an over-limit capture
  // through the channel so Dart cannot submit the page with its cookies lost.
  static func applicable(_ cookies: [HTTPCookie], to page: URL) -> [[String: Any]]? {
    guard let scheme = page.scheme?.lowercased(), (scheme == "https" || scheme == "http"),
          let host = page.host?.lowercased() else { return nil }
    let path = URLComponents(url: page, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? ""
    let target = path.isEmpty ? "/" : path
    var rows = [[String: Any]]()
    for cookie in cookies {
      let domain = cookie.domain.lowercased()
      let scope = cookie.path
      guard (domain == host || domain == "." + host), scope.hasPrefix("/"),
            (target == scope || target.hasPrefix(scope.hasSuffix("/") ? scope : scope + "/")),
            cookie.expiresDate.map({ $0 > Date() }) ?? true else { continue }
      if rows.count >= 128 || cookie.name.utf8.count + cookie.value.utf8.count > 8192 { return nil }
      var row: [String: Any] = [
        "name": cookie.name, "value": cookie.value, "domain": domain,
        "path": scope, "secure": cookie.isSecure
      ]
      if let expiry = cookie.expiresDate { row["expiry"] = Int64(expiry.timeIntervalSince1970) }
      rows.append(row)
    }
    return rows
  }

  deinit { channel.setMethodCallHandler(nil) }
}
