import 'package:material_ui/material_ui.dart';

import '../../bridge/api_client.dart' as api;
import 'domain/source.dart';
import 'domain/webview_handoff.dart';
import 'presentation/challenge/webview_challenge_page.dart';

export 'presentation/challenge/webview_challenge_page.dart'
    show sourceSiteLabels;

/// Navigator key owned by the root [MaterialApp] so the source backend can present
/// the verification screen above whatever route is currently visible.
final GlobalKey<NavigatorState> challengeNavigatorKey =
    GlobalKey<NavigatorState>(debugLabel: 'omnira-challenge');

const String _fallbackUserAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

/// Native implementation of [WebViewChallengeBridge]: opens [WebViewChallengePage]
/// with the same user agent the Rust HTTP client sends, so clearance cookies stay
/// valid for the source's direct requests.
class NativeWebViewChallengeBridge implements ScopedWebViewChallengeBridge {
  const NativeWebViewChallengeBridge();

  @override
  Future<WebViewChallengeSolution?> solveChallenge(
    WebViewChallengeRequest request,
  ) => _present(request);

  @override
  Future<WebViewChallengeSolution?> solveWhileCurrent(
    WebViewChallengeRequest request, {
    required Stream<void> changes,
    required bool Function() current,
    bool Function()? whilePresented,
  }) => _present(
    request,
    changes: changes,
    current: current,
    whilePresented: whilePresented,
  );

  Future<WebViewChallengeSolution?> _present(
    WebViewChallengeRequest request, {
    Stream<void>? changes,
    bool Function()? current,
    bool Function()? whilePresented,
  }) async {
    final navigator = challengeNavigatorKey.currentState;
    if (navigator == null) {
      throw const SourceFailure(
        SourceIssue.nativeVerification,
        operation: SourceOperation.verify,
      );
    }
    // A scoped public fetch and an isolated sign-in both use browser defaults.
    var userAgent = '';
    if (!request.sessionOnly && !request.renderedRead) {
      final explicit = request.userAgent?.trim();
      if (explicit != null && explicit.isNotEmpty) {
        userAgent = explicit;
      } else {
        try {
          userAgent = await api.wasmSourceUserAgent();
        } catch (_) {
          userAgent = _fallbackUserAgent;
        }
      }
      if (userAgent.trim().isEmpty) userAgent = _fallbackUserAgent;
    }
    if (!navigator.mounted) {
      throw const SourceFailure(
        SourceIssue.verification,
        operation: SourceOperation.verify,
      );
    }
    if (current?.call() == false) return null;
    return navigator.push<WebViewChallengeSolution?>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => WebViewChallengePage(
          request: request,
          userAgent: userAgent,
          // This page now covers its caller. It checks its own foreground
          // status and the original selection must still own the operation.
          current: whilePresented ?? current,
          changes: changes,
        ),
      ),
    );
  }
}
