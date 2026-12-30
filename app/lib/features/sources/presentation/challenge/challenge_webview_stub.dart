import 'package:flutter/widgets.dart';

import 'challenge_webview_types.dart';

export 'challenge_webview_types.dart';

/// Let the page present its localized, non-interactive fallback without
/// installing a status timer for a browser that cannot exist on this client.
Future<ChallengeWebView> openChallengeWebView({
  required String url,
  required String userAgent,
  required VoidCallback onPageChanged,
  required bool render,
  required bool publicCapture,
}) async => throw UnsupportedError('source.webviewUnavailable');
