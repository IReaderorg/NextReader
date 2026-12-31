import 'dart:convert';

import 'source.dart';

/// Cookie harvested from a native WebView challenge (e.g. Cloudflare `cf_clearance`)
/// to merge into a WASM source's isolated Rust cookie jar.
class HarvestedCookie {
  const HarvestedCookie({
    required this.name,
    required this.value,
    required this.domain,
    this.path = '/',
    this.secure = true,
    this.expiresAtUnix,
  });

  final String name;
  final String value;
  final String domain;
  final String path;
  final bool secure;
  final int? expiresAtUnix;
}

/// Marker the Rust source host embeds in errors when a WASM source calls its
/// `webview_fetch` import and no rendered page has been provided yet.
const String webViewRequiredMarker = 'OMNIRA_WEBVIEW_REQUIRED:';

/// A page a WASM source asked the host to load through a native WebView
/// (Cloudflare/WAF challenge or JS-rendered content).
class WebViewChallengeRequest {
  const WebViewChallengeRequest({
    required this.url,
    this.waitSelector,
    this.timeoutMs,
    this.readScope,
    this.sessionOnly = false,
    this.userAgent,
  }) : apiOrigin = null,
       renderedRead = false;

  WebViewChallengeRequest._rendered(WebViewChallengeRequest request)
    : url = request.url,
      waitSelector = request.waitSelector,
      timeoutMs = request.timeoutMs,
      readScope = request.readScope,
      sessionOnly = false,
      renderedRead = true,
      apiOrigin = null,
      userAgent = request.userAgent;

  const WebViewChallengeRequest._verification({
    required this.url,
    required this.readScope,
    required this.apiOrigin,
  }) : sessionOnly = true,
       renderedRead = false,
       waitSelector = null,
       timeoutMs = null,
       userAgent = null;

  const WebViewChallengeRequest._copy({
    required this.url,
    required this.waitSelector,
    required this.timeoutMs,
    required this.readScope,
    required this.apiOrigin,
    required this.sessionOnly,
    required this.renderedRead,
    required this.userAgent,
  });

  final String url;
  final String? waitSelector;
  final int? timeoutMs;
  final String? readScope;
  final String? userAgent;

  WebViewChallengeRequest withUserAgent(String? customUserAgent) =>
      WebViewChallengeRequest._copy(
        url: url,
        waitSelector: waitSelector,
        timeoutMs: timeoutMs,
        readScope: readScope,
        apiOrigin: apiOrigin,
        sessionOnly: sessionOnly,
        renderedRead: renderedRead,
        userAgent: customUserAgent,
      );

  /// Set only by a scoped host receipt. Never taken from a guest marker.
  final String? apiOrigin;

  static final _verificationReceipt = RegExp(
    r'^verify1\.([0-9a-f]{32})\.[0-9a-f]{32}\|([^|]+)$',
  );
  static final _label = RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$');

  /// Defense at the native boundary. Rust still approves the target and
  /// checks the installation, current read, and grants before using cookies.
  static bool validApiOrigin(Uri site, String value) {
    if (value.length > 280 ||
        !site.isScheme('https') ||
        site.host.isEmpty ||
        site.host.contains('%') ||
        site.userInfo.isNotEmpty ||
        site.hasFragment) {
      return false;
    }
    final api = Uri.tryParse(value);
    if (api == null ||
        !api.isScheme('https') ||
        api.host.isEmpty ||
        api.port != site.port ||
        api.port < 1 ||
        api.port > 65535 ||
        api.origin != value) {
      return false;
    }
    if (site.origin == value) return true;
    final suffix = '.${site.host}';
    return api.host.endsWith(suffix) &&
        _label.hasMatch(api.host.substring(0, api.host.length - suffix.length));
  }

  String? _verifiedOrigin(String receipt) {
    if (readScope == null || receipt.length > 360) return null;
    final match = _verificationReceipt.firstMatch(receipt);
    if (match == null || match[1] != readScope) return null;
    final target = match[2]!;
    if (apiOrigin != null && apiOrigin != target) return null;
    final site = Uri.tryParse(url);
    return site != null && validApiOrigin(site, target) ? target : null;
  }

  /// Guest strings never select capture mode. A host receipt binds a single
  /// user-initiated Fetch to the interrupted command.
  final bool renderedRead;
  static final _readReceipt = RegExp(r'^read1\.([0-9a-f]{32})\.[0-9a-f]{32}$');
  bool matchesRead(String receipt) {
    if (receipt.startsWith('verify1')) return _verifiedOrigin(receipt) != null;
    return !sessionOnly &&
        readScope != null &&
        _readReceipt.firstMatch(receipt)?[1] == readScope;
  }

  /// Set only by the trusted receipt returned after the host checks approval.
  /// A guest cannot select a cookie handoff using its own challenge payload.
  final bool sessionOnly;

  WebViewChallengeRequest forReceipt(String receipt) {
    if (receipt.startsWith('read1')) {
      if (!matchesRead(receipt)) throw const FormatException();
      return WebViewChallengeRequest._rendered(this);
    }
    if (receipt.startsWith('verify1')) {
      final target = _verifiedOrigin(receipt);
      if (target == null) throw const FormatException();
      return WebViewChallengeRequest._verification(
        url: url,
        readScope: readScope,
        apiOrigin: target,
      );
    }
    if (!receipt.startsWith('session1.')) return this;
    return WebViewChallengeRequest(url: url, sessionOnly: true);
  }

  /// Extracts a pending native-WebView request from any host or source error
  /// text, including errors a WASM source wrapped with its own message.
  static WebViewChallengeRequest? tryParse(Object? error) {
    final text = error?.toString() ?? '';
    final start = text.indexOf(webViewRequiredMarker);
    if (start < 0) return null;
    final payload = text.substring(start + webViewRequiredMarker.length);
    final open = payload.indexOf('{');
    final close = payload.lastIndexOf('}');
    if (open < 0 || close <= open) return null;
    try {
      final decoded = jsonDecode(payload.substring(open, close + 1));
      if (decoded is! Map) return null;
      final url = decoded['url'];
      if (url is! String || url.trim().isEmpty) return null;
      final selector = decoded['wait_selector'];
      final timeout = decoded['timeout_ms'];
      final scope = decoded['read_scope'];
      if (scope != null &&
          (scope is! String ||
              scope.length != 32 ||
              !RegExp(r'^[0-9a-f]+$').hasMatch(scope))) {
        return null;
      }
      return WebViewChallengeRequest(
        url: url.trim(),
        waitSelector: selector is String && selector.trim().isNotEmpty
            ? selector
            : null,
        timeoutMs: timeout is num ? timeout.toInt() : null,
        readScope: scope as String?,
      );
    } on FormatException {
      return null;
    }
  }

  Uri get uri => Uri.parse(url);

  String get host {
    final parsed = Uri.tryParse(url);
    return parsed != null &&
            (parsed.isScheme('https') || parsed.isScheme('http'))
        ? parsed.host
        : '';
  }
}

/// Result of a native WebView verification session: the rendered page plus the
/// cookies the browser accumulated for the site.
class WebViewChallengeSolution {
  const WebViewChallengeSolution({
    required this.finalUrl,
    required this.html,
    required this.cookies,
  });

  final String finalUrl;
  final String html;
  final List<HarvestedCookie> cookies;
}

/// Platform contract for solving CSR/Cloudflare challenges and feeding cookies
/// back into the Rust WASM source host.
abstract interface class WebViewChallengeBridge {
  /// Opens a native WebView for [request]. Resolves to the verified page, or
  /// `null` when the user cancels.
  Future<WebViewChallengeSolution?> solveChallenge(
    WebViewChallengeRequest request,
  );
}

/// An explicit session review must close when its originating action expires.
abstract interface class ScopedWebViewChallengeBridge
    implements WebViewChallengeBridge {
  Future<WebViewChallengeSolution?> solveWhileCurrent(
    WebViewChallengeRequest request, {
    required Stream<void> changes,
    required bool Function() current,
    bool Function()? whilePresented,
  });
}

class UnsupportedWebViewChallengeBridge implements WebViewChallengeBridge {
  const UnsupportedWebViewChallengeBridge();

  @override
  Future<WebViewChallengeSolution?> solveChallenge(
    WebViewChallengeRequest request,
  ) async => throw const SourceFailure(
    SourceIssue.nativeVerification,
    operation: SourceOperation.verify,
  );
}
