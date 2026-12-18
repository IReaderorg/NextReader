import '../domain/webview_handoff.dart';
import '../webview_challenge.dart';

/// Native platforms present the in-app WebView verification screen.
WebViewChallengeBridge createChallengeBridge() =>
    const NativeWebViewChallengeBridge();
