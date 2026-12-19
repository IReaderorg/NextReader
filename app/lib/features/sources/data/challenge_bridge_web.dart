import '../domain/webview_handoff.dart';

/// The server may complete verification before returning. A browser client
/// has no native WebView for an unresolved handoff.
WebViewChallengeBridge createChallengeBridge() =>
    const UnsupportedWebViewChallengeBridge();
