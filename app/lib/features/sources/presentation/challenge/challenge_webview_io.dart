import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/widgets.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../../../platform/webview_environment_io.dart';
import '../../domain/webview_handoff.dart';
import 'challenge_webview_types.dart';
import 'challenge_session.dart';
import 'ios_session.dart';

export 'challenge_webview_types.dart';

class _InAppChallengeWebView implements ChallengeWebView, ChallengeNavigation {
  // A form can replace the content between a readiness poll and capture
  // without changing the URL. Apply the same guards inside both DOM reads.
  static const _privateFields =
      'input[type="password"],input[autocomplete~="current-password" i],'
      'input[autocomplete~="new-password" i],input[autocomplete~="one-time-code" i],'
      'input[autocomplete~="username" i]';
  static const _challengeControls =
      '#challenge-form,#challenge-running,#challenge-stage,#challenge-error-text,'
      '.cf-turnstile,iframe[src*="challenges.cloudflare.com"],#cf-please-wait';

  _InAppChallengeWebView({
    required this.url,
    required this.userAgent,
    required this.onPageChanged,
    required this.approved,
    required this.profile,
    required this.render,
    required this.publicCapture,
  });

  final String url;
  final String userAgent;
  final VoidCallback onPageChanged;
  final IsolatedWebProfile? profile;
  late final IosSession? _ios = defaultTargetPlatform == TargetPlatform.iOS
      ? IosSession(_notify)
      : null;
  final Uri approved;
  final bool render;
  final bool publicCapture;
  InAppWebViewController? _controller;
  bool _disposed = false;
  String? _selector;

  bool _allowed(WebUri? target) =>
      !_disposed &&
      sessionLocation(target?.rawValue, approved: approved) != null;

  @override
  Widget build(BuildContext context) {
    if (_ios case final ios?) {
      return ios.build(
        url,
        render ? userAgent : null,
        publicCapture: publicCapture,
      );
    }
    return InAppWebView(
      webViewEnvironment: profile!.environment,
      initialUrlRequest: URLRequest(url: WebUri(url)),
      initialSettings: InAppWebViewSettings(
        userAgent: render && userAgent.isNotEmpty ? userAgent : null,
        javaScriptEnabled: true,
        javaScriptBridgeEnabled: false,
        incognito: true,
        generalAutofillEnabled: false,
        passwordAutosaveEnabled: false,
        mediaPlaybackRequiresUserGesture: true,
        supportZoom: true,
        isInspectable: false,
        allowsBackForwardNavigationGestures: true,
        useShouldOverrideUrlLoading: true,
        transparentBackground: false,
      ),
      shouldOverrideUrlLoading: (_, action) async =>
          _allowed(action.request.url)
          ? NavigationActionPolicy.ALLOW
          : NavigationActionPolicy.CANCEL,
      onPermissionRequest: (_, request) async => PermissionResponse(
        resources: request.resources,
        action: PermissionResponseAction.DENY,
      ),
      onCreateWindow: (_, _) async => false,
      onWebViewCreated: (controller) {
        if (!_disposed) _controller = controller;
      },
      onLoadStart: _navigation,
      onLoadStop: _navigation,
      // Progress and title changes are common during a capture. The page
      // already polls for readiness, so only invalidate a replaced document.
      onUpdateVisitedHistory: (controller, pageUrl, isReload) =>
          _navigation(controller, pageUrl),
      onReceivedError: (controller, request, error) {
        if (request.isForMainFrame == true) _notify();
      },
    );
  }

  void _notify() {
    if (!_disposed) onPageChanged();
  }

  void _navigation(InAppWebViewController controller, WebUri? target) {
    if (_disposed) return;
    if (!_allowed(target)) {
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
  Future<({bool back, bool forward})> historyState() async {
    if (_ios case final ios?) {
      final flags = await ios.call<int>('history') ?? 0;
      return (back: flags & 1 != 0, forward: flags & 2 != 0);
    }
    final controller = await _ready();
    return (
      back: await controller.canGoBack(),
      forward: await controller.canGoForward(),
    );
  }

  @override
  Future<bool> forward() async {
    if (_ios case final ios?) return await ios.call<bool>('forward') == true;
    final controller = await _ready();
    if (!await controller.canGoForward() || _disposed) return false;
    await controller.goForward();
    return true;
  }

  @override
  Future<bool> back() async {
    if (_ios case final ios?) return await ios.call<bool>('back') == true;
    final controller = await _ready();
    if (!await controller.canGoBack() || _disposed) return false;
    await controller.goBack();
    return true;
  }

  @override
  Future<void> reload() async {
    if (_ios case final ios?) return ios.call<void>('reload');
    final controller = await _ready();
    await controller.reload();
  }

  @override
  Future<String> currentUrl() async {
    if (_ios case final ios?) {
      final current = await ios.call<String>('url');
      if (sessionLocation(current, approved: approved) == null) {
        throw const FormatException();
      }
      return current!;
    }
    final controller = await _ready();
    final current = await controller.getUrl();
    if (!_allowed(current)) throw const FormatException();
    return current!.rawValue;
  }

  Future<Object?> _evaluate(String script) async {
    if (_ios case final ios?) return ios.call<String>('evaluate', script);
    return (await _ready()).evaluateJavascript(source: script);
  }

  @override
  Future<ChallengePageStatus> status({String? waitSelector}) async {
    if (!render) throw UnsupportedError('source.unsupported');
    _selector = waitSelector;
    final selector = jsonEncode(waitSelector);
    final script =
        '''
(function () {
  try {
    if (document.readyState === 'loading' || location.href !== new URL(${jsonEncode(url)}).href ||
        document.querySelector(${jsonEncode(_privateFields)})) {
      return JSON.stringify({ ready: false, reason: 'waiting' });
    }
    var sel = $selector;
    if (sel && !document.querySelector(sel)) {
      return JSON.stringify({ ready: false, reason: 'waiting', title: document.title || '', url: location.href });
    }
    var title = document.title || '';
    var text = (document.body && document.body.innerText ? document.body.innerText : '').slice(0, 4000);
    var interstitial = document.querySelector(${jsonEncode(_challengeControls)});
    var pattern = /just a moment|checking your browser|verify you are human|attention required|ddos-guard|enable javascript and cookies/i;
    var challenge = !!interstitial || pattern.test(title) || pattern.test(text);
    return JSON.stringify({ ready: !challenge, reason: challenge ? 'challenge' : 'ready', title: title, url: location.href });
  } catch (e) {
    return JSON.stringify({ ready: false, reason: 'error', title: '', url: '' });
  }
})()
''';
    try {
      final decoded = _asMap(await _evaluate(script));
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
    if (!render) throw UnsupportedError('source.unsupported');
    // JSON APIs and plain-text endpoints render inside the browser's viewer;
    // their DOM is a generated <pre> wrapper, so submit the raw rendered text.
    final result = await _evaluate('''
(function () {
  try {
    if (location.href !== new URL(${jsonEncode(url)}).href || document.readyState === 'loading' ||
        document.querySelector(${jsonEncode(_privateFields)}) ||
        document.querySelector(${jsonEncode(_challengeControls)})) return '';
    var sel = ${jsonEncode(_selector)};
    if (sel && !document.querySelector(sel)) return '';
    function bounded(text) {
      return text.length <= 2097152 && new TextEncoder().encode(text).length <= 2097152 ? text : '';
    }
    var ct = (document.contentType || '').toLowerCase();
    var isHtml = ct === '' || ct.indexOf('html') !== -1;
    if ($publicCapture && ct !== 'text/html') return '';
    if (!isHtml) {
      var body = document.body;
      var text = body && typeof body.innerText === 'string' ? body.innerText : '';
      if (!text && document.documentElement && typeof document.documentElement.textContent === 'string') {
        text = document.documentElement.textContent;
      }
      if (text) return bounded(text);
    }
    return document.documentElement ? bounded(document.documentElement.outerHTML) : '';
  } catch (e) {
    return '';
  }
})()
''');
    return _asString(result);
  }

  @override
  Future<List<HarvestedCookie>> cookies() async {
    if (publicCapture) throw const FormatException();
    if (_ios case final ios?) return ios.cookies();
    final controller = await _ready();
    final current = await currentUrl();
    if (_disposed) throw const FormatException();
    final manager = CookieManager.instance(
      webViewEnvironment: profile!.environment,
    );
    final list = await manager.getCookies(
      url: WebUri(current),
      webViewController: controller,
    );
    final fallbackDomain = render ? approved.host : '';
    // A missing path in an isolated browser cannot justify widening a
    // session to the whole site. Its cookie lookup covered this URL only.
    final visiblePath = Uri.parse(current).path;
    final fallbackPath = render || visiblePath.isEmpty ? '/' : visiblePath;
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
            path: (cookie.path ?? '').isEmpty ? fallbackPath : cookie.path!,
            secure: cookie.isSecure ?? true,
            expiresAtUnix: cookie.expiresDate == null
                ? null
                : cookie.expiresDate! ~/ 1000,
          ),
    ];
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _controller = null;
    _ios?.dispose();
    unawaited(profile?.dispose());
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
  required bool render,
  required bool publicCapture,
}) async {
  final approved = sessionLocation(url, approved: Uri.tryParse(url));
  if (approved == null ||
      approved.hasFragment ||
      publicCapture && (!render || userAgent.isNotEmpty || approved.hasQuery)) {
    throw UnsupportedError('source.webviewUnavailable');
  }
  final profile = defaultTargetPlatform == TargetPlatform.iOS
      ? null
      : await IsolatedWebProfile.open();
  return _InAppChallengeWebView(
    url: url,
    userAgent: userAgent,
    onPageChanged: onPageChanged,
    approved: approved,
    profile: profile,
    render: render,
    publicCapture: publicCapture,
  );
}
