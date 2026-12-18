import 'package:flutter/widgets.dart';

import '../../domain/webview_handoff.dart';
import 'challenge_webview_types.dart';

export 'challenge_webview_types.dart';

/// Web previews have no native WebView; the challenge page explains this.
class _UnsupportedChallengeWebView implements ChallengeWebView {
  _UnsupportedChallengeWebView(this.onPageChanged);

  final VoidCallback onPageChanged;

  @override
  Widget build(BuildContext context) => const Center(
    child: Padding(
      padding: EdgeInsets.all(24),
      child: Text(
        'Verification needs the Windows or Android app. Open NextReader on a '
        'device to pass this challenge.',
        textAlign: TextAlign.center,
      ),
    ),
  );

  @override
  Future<void> reload() async {}

  @override
  Future<ChallengePageStatus> status({String? waitSelector}) async =>
      const ChallengePageStatus(
        url: '',
        title: '',
        ready: false,
        reason: 'unavailable',
      );

  @override
  Future<String> documentHtml() async => '';

  @override
  Future<String> currentUrl() async => '';

  @override
  Future<List<HarvestedCookie>> cookies() async => const [];

  @override
  void dispose() {}
}

Future<ChallengeWebView> openChallengeWebView({
  required String url,
  required String userAgent,
  required VoidCallback onPageChanged,
}) async => _UnsupportedChallengeWebView(onPageChanged);
