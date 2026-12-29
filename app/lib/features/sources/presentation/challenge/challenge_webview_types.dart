import 'package:flutter/widgets.dart';

import '../../domain/webview_handoff.dart';

/// Snapshot of the page currently shown in a verification WebView.
class ChallengePageStatus {
  const ChallengePageStatus({
    required this.url,
    required this.title,
    required this.ready,
    required this.reason,
  });

  final String url;
  final String title;

  /// True when the interstitial/verification page is gone and real content is shown.
  final bool ready;

  /// `ready`, `challenge`, `waiting`, `error` or `unavailable`.
  final String reason;
}

/// Browser history is optional on platforms with native back handling.
abstract interface class ChallengeHistory {
  /// False means the user is on the first page.
  Future<bool> back();
}

/// Thin wrapper over a platform WebView (WebView2 on Windows, Android WebView
/// on Android) used to pass a Cloudflare/WAF or JS-rendered page.
abstract class ChallengeWebView {
  /// Embeds the native browser in the page.
  Widget build(BuildContext context);

  Future<void> reload();

  /// Inspects the current document for challenge interstitials or [waitSelector].
  Future<ChallengePageStatus> status({String? waitSelector});

  /// Returns the serialized rendered document (`document.documentElement.outerHTML`).
  Future<String> documentHtml();

  Future<String> currentUrl();

  /// All cookies the browser holds for the current site, including HttpOnly ones.
  Future<List<HarvestedCookie>> cookies();

  void dispose();
}

/// Opens the platform WebView for [url]. [onPageChanged] fires on navigation,
/// load and progress events so the page can refresh its status line.
Future<ChallengeWebView> openChallengeWebView({
  required String url,
  required String userAgent,
  required VoidCallback onPageChanged,
}) {
  throw UnsupportedError('Native WebView is not available on this platform.');
}
