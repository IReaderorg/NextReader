import '../domain/source.dart';
import '../domain/webview_handoff.dart';

/// The browser build cannot drive a native WebView for the server, so the
/// verification step is reported clearly instead of failing obscurely.
WebViewChallengeBridge createChallengeBridge() => const _WebChallengeBridge();

final class _WebChallengeBridge implements WebViewChallengeBridge {
  const _WebChallengeBridge();

  @override
  Future<WebViewChallengeSolution?> solveChallenge(
    WebViewChallengeRequest request,
  ) async {
    throw SourceFailure(
      '${request.host} requires browser verification (Cloudflare or a similar '
      'challenge), which only the desktop and mobile apps can complete. '
      'Open this source in the native app, or choose another source.',
    );
  }
}
