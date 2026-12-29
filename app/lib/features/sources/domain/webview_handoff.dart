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
  });

  final String name;
  final String value;
  final String domain;
  final String path;
  final bool secure;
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
  });

  final String url;
  final String? waitSelector;
  final int? timeoutMs;
  final String? readScope;

  /// Only a matching Rust-issued receipt can authorize automatic HTML delivery.
  /// Explicit site visits never use this path to deliver content.
  bool matchesRead(String receipt) =>
      readScope != null &&
      receipt.startsWith('read1.$readScope.') &&
      receipt.length == 'read1.$readScope.'.length + 32;

  /// Set only by the trusted receipt returned after the host checks approval.
  /// A guest cannot select a cookie handoff using its own challenge payload.
  final bool sessionOnly;

  WebViewChallengeRequest forReceipt(String receipt) {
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
