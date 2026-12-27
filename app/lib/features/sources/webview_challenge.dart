import 'package:material_ui/material_ui.dart';

import '../../bridge/api_client.dart' as api;
import 'domain/source.dart';
import 'domain/webview_handoff.dart';
import 'presentation/challenge/webview_challenge_page.dart';

/// Navigator key owned by the root [MaterialApp] so the source backend can present
/// the verification screen above whatever route is currently visible.
final GlobalKey<NavigatorState> challengeNavigatorKey =
    GlobalKey<NavigatorState>(debugLabel: 'nextreader-challenge');

const String _fallbackUserAgent = 'Mozilla/5.0 (compatible; Omnira/1.0)';

/// Native implementation of [WebViewChallengeBridge]: opens [WebViewChallengePage]
/// with the same user agent the Rust HTTP client sends, so clearance cookies stay
/// valid for the source's direct requests.
class NativeWebViewChallengeBridge implements WebViewChallengeBridge {
  const NativeWebViewChallengeBridge();

  @override
  Future<WebViewChallengeSolution?> solveChallenge(
    WebViewChallengeRequest request,
  ) async {
    final navigator = challengeNavigatorKey.currentState;
    if (navigator == null) {
      throw const SourceFailure(
        SourceIssue.nativeVerification,
        operation: SourceOperation.verify,
      );
    }
    // An isolated sign-in uses the native browser's own user agent.
    var userAgent = '';
    if (!request.sessionOnly) {
      try {
        userAgent = await api.wasmSourceUserAgent();
      } catch (_) {
        userAgent = _fallbackUserAgent;
      }
      if (userAgent.trim().isEmpty) userAgent = _fallbackUserAgent;
    }
    if (!navigator.mounted) {
      throw const SourceFailure(
        SourceIssue.verification,
        operation: SourceOperation.verify,
      );
    }
    return navigator.push<WebViewChallengeSolution?>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) =>
            WebViewChallengePage(request: request, userAgent: userAgent),
      ),
    );
  }
}
