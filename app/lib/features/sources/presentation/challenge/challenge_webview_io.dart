import 'dart:async';
import 'dart:convert';
import 'dart:io' show Directory, FileSystemException, Platform;

import 'package:flutter/widgets.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../../../platform/webview_environment_io.dart';
import '../../domain/webview_handoff.dart';
import 'challenge_webview_types.dart';
import 'challenge_session.dart';

export 'challenge_webview_types.dart';

class _InAppChallengeWebView implements ChallengeWebView {
  _InAppChallengeWebView({
    required this.url,
    required this.userAgent,
    required this.onPageChanged,
    this.environment,
    this.session,
  });

  final String url;
  final String userAgent;
  final VoidCallback onPageChanged;
  final WebViewEnvironment? environment;
  InAppWebViewController? _controller;
  final ({Uri approved, Directory folder})? session;
  bool _disposed = false;

  bool _allowed(WebUri? target) =>
      !_disposed &&
      sessionLocation(target?.rawValue, approved: session!.approved) != null;

  @override
  Widget build(BuildContext context) {
    final isolated = session != null;
    return InAppWebView(
      webViewEnvironment: environment,
      initialUrlRequest: URLRequest(url: WebUri(url)),
      initialSettings: InAppWebViewSettings(
        userAgent: isolated ? null : userAgent,
        javaScriptEnabled: true,
        javaScriptBridgeEnabled: !isolated,
        incognito: isolated,
        generalAutofillEnabled: !isolated,
        passwordAutosaveEnabled: false,
        mediaPlaybackRequiresUserGesture: true,
        supportZoom: true,
        isInspectable: false,
        allowsBackForwardNavigationGestures: true,
        useShouldOverrideUrlLoading: isolated,
        transparentBackground: false,
      ),
      shouldOverrideUrlLoading: isolated
          ? (_, action) async => _allowed(action.request.url)
                ? NavigationActionPolicy.ALLOW
                : NavigationActionPolicy.CANCEL
          : null,
      onPermissionRequest: isolated
          ? (_, request) async => PermissionResponse(
              resources: request.resources,
              action: PermissionResponseAction.DENY,
            )
          : null,
      onWebViewCreated: (controller) {
        if (!_disposed) _controller = controller;
      },
      onLoadStart: _navigation,
      onLoadStop: _navigation,
      onProgressChanged: isolated ? null : (controller, progress) => _notify(),
      onTitleChanged: isolated ? null : (controller, title) => _notify(),
      onUpdateVisitedHistory: (controller, pageUrl, isReload) =>
          _navigation(controller, pageUrl),
      onReceivedError: (controller, request, error) => _notify(),
    );
  }

  void _notify() {
    if (!_disposed) onPageChanged();
  }

  void _navigation(InAppWebViewController controller, WebUri? target) {
    if (_disposed) return;
    if (session != null && !_allowed(target)) {
      unawaited(controller.stopLoading().catchError((Object _) {}));
    }
    _notify();
  }

  Future<InAppWebViewController> _ready() async {
    for (var i = 0; i < 80 && !_disposed; i++) {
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
    if (session != null && !_allowed(current)) throw const FormatException();
    return current?.toString() ?? url;
  }

  @override
  Future<ChallengePageStatus> status({String? waitSelector}) async {
    if (session != null) throw UnsupportedError('source.unsupported');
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
    if (session != null) throw UnsupportedError('source.unsupported');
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
    final current = await currentUrl();
    if (_disposed || (session != null && environment == null)) {
      throw const FormatException();
    }
    final manager = environment != null
        ? CookieManager.instance(webViewEnvironment: environment)
        : CookieManager.instance();
    final list = await manager.getCookies(
      url: WebUri(current),
      webViewController: session == null ? null : controller,
    );
    final fallbackDomain = session == null ? Uri.parse(current).host : '';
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
    if (_disposed) return;
    _disposed = true;
    _controller = null;
    if (session case final scope?) {
      unawaited(_discardSession(scope.folder, environment));
    }
  }
}

Future<void> _discardSession(
  Directory folder,
  WebViewEnvironment? environment,
) async {
  try {
    await environment?.dispose();
  } catch (_) {
    // Still remove only the directory this operation created.
  }
  // WebView2 can keep its profile locked briefly after the view closes.
  for (var attempt = 0; attempt < 6; attempt++) {
    try {
      await folder.delete(recursive: true);
      return;
    } on FileSystemException {
      if (attempt == 5) return;
      await Future<void>.delayed(Duration(milliseconds: 100 << attempt));
    }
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
  final environment = await ReaderWebProfile.challenge.open();
  return _InAppChallengeWebView(
    url: url,
    userAgent: userAgent,
    onPageChanged: onPageChanged,
    environment: environment,
  );
}

Future<ChallengeWebView> openSessionWebView({
  required String url,
  required String userAgent,
  required VoidCallback onPageChanged,
}) async {
  final approved = sessionLocation(url);
  if (!Platform.isWindows ||
      approved == null ||
      Platform.environment.containsKey('WEBVIEW2_USER_DATA_FOLDER') ||
      PlatformInAppWebViewController.debugLoggingSettings.enabled) {
    throw UnsupportedError('source.webviewUnavailable');
  }
  final folder = await Directory.systemTemp.createTemp('omnira-session-');
  WebViewEnvironment? environment;
  try {
    environment = await WebViewEnvironment.create(
      settings: WebViewEnvironmentSettings(userDataFolder: folder.path),
    );
    // Older runtimes silently ignore the InPrivate controller option.
    if (!await environment.isInterfaceSupported(
      WebViewInterface.ICoreWebView2Environment10,
    )) {
      throw UnsupportedError('source.webviewUnavailable');
    }
    return _InAppChallengeWebView(
      url: url,
      userAgent: userAgent,
      onPageChanged: onPageChanged,
      environment: environment,
      session: (approved: approved, folder: folder),
    );
  } catch (_) {
    await _discardSession(folder, environment);
    throw UnsupportedError('source.webviewUnavailable');
  }
}
