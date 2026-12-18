import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../../domain/webview_handoff.dart';
import 'challenge_webview_types.dart';

export 'challenge_webview_types.dart';

WebViewEnvironment? _windowsEnvironment;

Future<WebViewEnvironment?> _ensureEnvironment() async {
  if (!Platform.isWindows) return null;
  final existing = _windowsEnvironment;
  if (existing != null) return existing;
  final support = await getApplicationSupportDirectory();
  final folder = path.join(support.path, 'challenge_webview');
  await Directory(folder).create(recursive: true);
  final created = await WebViewEnvironment.create(
    settings: WebViewEnvironmentSettings(userDataFolder: folder),
  );
  _windowsEnvironment = created;
  return created;
}

class _InAppChallengeWebView implements ChallengeWebView {
  _InAppChallengeWebView({
    required this.url,
    required this.userAgent,
    required this.onPageChanged,
    this.environment,
  });

  final String url;
  final String userAgent;
  final VoidCallback onPageChanged;
  final WebViewEnvironment? environment;
  InAppWebViewController? _controller;
  bool _disposed = false;

  @override
  Widget build(BuildContext context) {
    return InAppWebView(
      webViewEnvironment: environment,
      initialUrlRequest: URLRequest(url: WebUri(url)),
      initialSettings: InAppWebViewSettings(
        userAgent: userAgent,
        javaScriptEnabled: true,
        mediaPlaybackRequiresUserGesture: true,
        supportZoom: true,
        isInspectable: false,
        allowsBackForwardNavigationGestures: true,
        useShouldOverrideUrlLoading: false,
        transparentBackground: false,
      ),
      onWebViewCreated: (controller) {
        _controller = controller;
      },
      onLoadStart: (controller, pageUrl) => _notify(),
      onLoadStop: (controller, pageUrl) => _notify(),
      onProgressChanged: (controller, progress) => _notify(),
      onTitleChanged: (controller, title) => _notify(),
      onUpdateVisitedHistory: (controller, pageUrl, isReload) => _notify(),
      onReceivedError: (controller, request, error) => _notify(),
    );
  }

  void _notify() {
    if (!_disposed) onPageChanged();
  }

  Future<InAppWebViewController> _ready() async {
    for (var i = 0; i < 80; i++) {
      final controller = _controller;
      if (controller != null) return controller;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    throw StateError('The verification browser is not ready yet.');
  }

  @override
  Future<void> reload() async {
    final controller = await _ready();
    await controller.reload();
  }

  @override
  Future<String> currentUrl() async {
    final controller = await _ready();
    final current = await controller.getUrl();
    return current?.toString() ?? url;
  }

  @override
  Future<ChallengePageStatus> status({String? waitSelector}) async {
    final controller = await _ready();
    final selector = jsonEncode(waitSelector);
    final script =
        '''
(function () {
  try {
    var sel = $selector;
    if (sel && !document.querySelector(sel)) {
      return JSON.stringify({ ready: false, reason: 'waiting', title: document.title || '', url: location.href });
    }
    var title = document.title || '';
    var text = (document.body && document.body.innerText ? document.body.innerText : '').slice(0, 4000);
    var interstitial = document.querySelector('#challenge-form, #challenge-running, #challenge-stage, #challenge-error-text, .cf-turnstile, iframe[src*="challenges.cloudflare.com"], #cf-please-wait');
    var pattern = /just a moment|checking your browser|verify you are human|attention required|ddos-guard|enable javascript and cookies/i;
    var challenge = !!interstitial || pattern.test(title) || pattern.test(text);
    return JSON.stringify({ ready: !challenge, reason: challenge ? 'challenge' : 'ready', title: title, url: location.href });
  } catch (e) {
    return JSON.stringify({ ready: false, reason: 'error', title: '', url: '' });
  }
})()
''';
    try {
      final decoded = _asMap(
        await controller.evaluateJavascript(source: script),
      );
      if (decoded == null) {
        return ChallengePageStatus(
          url: url,
          title: '',
          ready: false,
          reason: 'error',
        );
      }
      return ChallengePageStatus(
        url: (decoded['url'] as String?) ?? url,
        title: (decoded['title'] as String?) ?? '',
        ready: decoded['ready'] == true,
        reason: (decoded['reason'] as String?) ?? 'challenge',
      );
    } catch (_) {
      return ChallengePageStatus(
        url: url,
        title: '',
        ready: false,
        reason: 'error',
      );
    }
  }

  @override
  Future<String> documentHtml() async {
    final controller = await _ready();
    // JSON APIs and plain-text endpoints render inside the browser's viewer;
    // their DOM is a generated <pre> wrapper, so submit the raw rendered text.
    final result = await controller.evaluateJavascript(
      source: '''
(function () {
  try {
    var ct = (document.contentType || '').toLowerCase();
    var isHtml = ct === '' || ct.indexOf('html') !== -1;
    if (!isHtml) {
      var body = document.body;
      var text = body && typeof body.innerText === 'string' ? body.innerText : '';
      if (!text && document.documentElement && typeof document.documentElement.textContent === 'string') {
        text = document.documentElement.textContent;
      }
      if (text) return text;
    }
    return document.documentElement ? document.documentElement.outerHTML : '';
  } catch (e) {
    return '';
  }
})()
''',
    );
    return _asString(result);
  }

  @override
  Future<List<HarvestedCookie>> cookies() async {
    final controller = await _ready();
    final current = (await controller.getUrl())?.toString() ?? url;
    final manager = environment != null
        ? CookieManager.instance(webViewEnvironment: environment)
        : CookieManager.instance();
    final list = await manager.getCookies(url: WebUri(current));
    final fallbackDomain = Uri.parse(current).host;
    return [
      for (final cookie in list)
        if (cookie.name.isNotEmpty &&
            cookie.value != null &&
            cookie.value.toString().isNotEmpty)
          HarvestedCookie(
            name: cookie.name,
            value: cookie.value.toString(),
            domain: (cookie.domain ?? '').isNotEmpty
                ? cookie.domain!
                : fallbackDomain,
            path: (cookie.path ?? '/').isEmpty ? '/' : cookie.path!,
            secure: cookie.isSecure ?? true,
          ),
    ];
  }

  @override
  void dispose() {
    _disposed = true;
  }
}

Map<String, dynamic>? _asMap(dynamic value) {
  if (value is Map) {
    return {
      for (final entry in value.entries) entry.key.toString(): entry.value,
    };
  }
  if (value is String) {
    final decoded = _decodeJson(value);
    if (decoded is Map) return _asMap(decoded);
  }
  return null;
}

dynamic _decodeJson(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  try {
    return jsonDecode(trimmed);
  } on FormatException {
    return raw;
  }
}

String _asString(dynamic value) {
  if (value == null) return '';
  if (value is String) {
    final trimmed = value.trim();
    if (trimmed.startsWith('"') && trimmed.endsWith('"')) {
      final decoded = _decodeJson(trimmed);
      if (decoded is String) return decoded;
    }
    return value;
  }
  return value.toString();
}

Future<ChallengeWebView> openChallengeWebView({
  required String url,
  required String userAgent,
  required VoidCallback onPageChanged,
}) async {
  final environment = await _ensureEnvironment();
  return _InAppChallengeWebView(
    url: url,
    userAgent: userAgent,
    onPageChanged: onPageChanged,
    environment: environment,
  );
}
