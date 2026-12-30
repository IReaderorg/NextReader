import 'package:flutter/services.dart';

import '../../domain/webview_handoff.dart';

/// The host approves a clean start URL. A site may navigate within that
/// HTTPS origin, but its query and fragment never leave the browser bridge.
Uri? sessionLocation(String? value, {Uri? approved}) {
  if (value == null ||
      value.length > 4096 ||
      RegExp(r'[\x00-\x20\\\x7f]').hasMatch(value)) {
    return null;
  }
  final uri = Uri.tryParse(value);
  if (uri == null ||
      !uri.isScheme('https') ||
      uri.host.isEmpty ||
      uri.host.contains('%') ||
      uri.userInfo.isNotEmpty ||
      uri.authority.contains('@') ||
      uri.port < 1 ||
      uri.port > 65535) {
    return null;
  }
  if (approved == null
      ? uri.hasQuery || uri.hasFragment
      : uri.origin != approved.origin) {
    return null;
  }
  return uri;
}

/// A verification may navigate within one origin, but rendered content
/// belongs only to the requested document, including its complete query.
bool requestedContentPage(Uri approved, String location) {
  final page = sessionLocation(location, approved: approved);
  return page != null &&
      !page.hasFragment &&
      (page.path.isEmpty ? '/' : page.path) ==
          (approved.path.isEmpty ? '/' : approved.path) &&
      page.hasQuery == approved.hasQuery &&
      page.query == approved.query;
}

WebViewChallengeSolution sessionResult(
  Uri approved,
  String finalUrl,
  Iterable<HarvestedCookie> cookies, {
  String? apiOrigin,
}) {
  final uri = sessionLocation(finalUrl, approved: approved);
  if (uri == null ||
      (apiOrigin != null &&
          !WebViewChallengeRequest.validApiOrigin(approved, apiOrigin))) {
    throw const FormatException();
  }
  final path = uri.path.isEmpty ? '/' : uri.path;
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  final scoped = <HarvestedCookie>[];
  for (final cookie in cookies) {
    final domain = cookie.domain.toLowerCase();
    final scope = cookie.path;
    final expiry = cookie.expiresAtUnix;
    if ((domain != approved.host && domain != '.${approved.host}') ||
        scoped.length >= 128 ||
        cookie.name.isEmpty ||
        cookie.value.isEmpty ||
        (expiry != null && expiry <= now) ||
        !scope.startsWith('/') ||
        !path.startsWith(scope) ||
        (path.length != scope.length &&
            !scope.endsWith('/') &&
            path[scope.length] != '/') ||
        (cookie.name.startsWith('__Host-') &&
            (domain.startsWith('.') || scope != '/' || !cookie.secure))) {
      throw const FormatException();
    }
    scoped.add(
      HarvestedCookie(
        name: cookie.name,
        value: cookie.value,
        // The leading dot is evidence from the browser. A target on a child
        // host does not turn an ordinary host-only cookie into a Domain one.
        domain: apiOrigin == null ? approved.host : domain,
        path: cookie.path,
        secure: cookie.secure,
        expiresAtUnix: expiry,
      ),
    );
  }
  if (scoped.isEmpty) throw const FormatException();
  return WebViewChallengeSolution(
    finalUrl: '${uri.origin}${uri.path}',
    html: '',
    cookies: scoped,
  );
}

const _channel = MethodChannel('dev.omnira/source_session');

int _nextVisit = 0;
String newAndroidVisit() => (++_nextVisit).toString();

Future<void> closeAndroidVisit(String visit) async {
  try {
    await _channel.invokeMethod<void>('close', {'visit': visit});
  } on MissingPluginException {
    // No native window exists.
  } on PlatformException {
    // Activity teardown may already have dismissed the isolated window.
  }
}

Future<Map<Object?, Object?>?> _openAndroid(
  Uri approved, {
  required bool visitOnly,
  required String title,
  required String confirm,
  required String cancel,
  String? visit,
  String? back,
  String? reload,
  Map<String, Object>? toolbar,
  String? apiOrigin,
  bool render = false,
  bool publicCapture = false,
  String? selector,
  String? userAgent,
}) async {
  if (publicCapture &&
      (!render ||
          visitOnly ||
          userAgent != null ||
          (selector?.length ?? 0) > 512)) {
    throw const FormatException();
  }
  if (apiOrigin != null &&
      (render ||
          visitOnly ||
          !WebViewChallengeRequest.validApiOrigin(approved, apiOrigin))) {
    throw const FormatException();
  }
  try {
    return await _channel.invokeMapMethod<Object?, Object?>(
      visitOnly
          ? 'browse'
          : render
          ? 'render'
          : 'open',
      {
        'url': approved.toString(),
        'title': title,
        'confirm': confirm,
        'cancel': cancel,
        'visit': ?visit,
        'back': ?back,
        'reload': ?reload,
        'toolbar': ?toolbar,
        'apiOrigin': ?apiOrigin,
        if (publicCapture) 'publicCapture': true,
        if (render && selector != null) 'selector': selector,
        if (render && userAgent != null) 'agent': userAgent,
      },
    );
  } on MissingPluginException {
    throw UnsupportedError('source.webviewUnavailable');
  } on PlatformException catch (error) {
    if (error.code == 'unsupported') {
      throw UnsupportedError('source.webviewUnavailable');
    }
    throw const FormatException();
  }
}

Future<bool> openAndroidSite(
  Uri approved, {
  required String title,
  required String confirm,
  required String cancel,
  required String visit,
  required String back,
  String? reload,
  Map<String, Object>? toolbar,
}) async {
  final result = await _openAndroid(
    approved,
    visitOnly: true,
    title: title,
    confirm: confirm,
    cancel: cancel,
    visit: visit,
    back: back,
    reload: reload,
    toolbar: toolbar,
  );
  if (result == null) return false;
  if (result.length != 1 || result['visited'] != true) {
    throw const FormatException();
  }
  return true;
}

Future<WebViewChallengeSolution?> openAndroidSession(
  Uri approved, {
  required String title,
  required String confirm,
  required String cancel,
  String? visit,
  String? back,
  String? reload,
  Map<String, Object>? toolbar,
  String? apiOrigin,
  bool render = false,
  bool publicCapture = false,
  String? selector,
  String? userAgent,
}) async {
  final result = await _openAndroid(
    approved,
    visitOnly: false,
    render: render,
    publicCapture: publicCapture,
    selector: selector,
    userAgent: userAgent,
    title: title,
    confirm: confirm,
    cancel: cancel,
    visit: visit,
    back: back,
    reload: reload,
    toolbar: toolbar,
    apiOrigin: apiOrigin,
  );
  if (result == null) return null;
  final url = result['finalUrl'];
  final rows = result['cookies'];
  if (result.length != (render ? 3 : 2) ||
      url is! String ||
      rows is! List<Object?> ||
      (publicCapture && rows.isNotEmpty)) {
    throw const FormatException();
  }
  final cookies = rows
      .map(
        (row) => switch (row) {
          {
            'name': final String name,
            'value': final String value,
            'domain': final String domain,
            'path': final String path,
            'secure': final bool secure,
          } =>
            HarvestedCookie(
              name: name,
              value: value,
              domain: domain,
              path: path,
              secure: secure,
              expiresAtUnix: switch (row['expiresAtUnix']) {
                null => null,
                final int seconds => seconds,
                _ => throw const FormatException(),
              },
            ),
          _ => throw const FormatException(),
        },
      )
      .toList(growable: false);
  if (!render) {
    return sessionResult(approved, url, cookies, apiOrigin: apiOrigin);
  }
  final html = result['html'];
  if (!requestedContentPage(approved, url) ||
      html is! String ||
      html.trim().isEmpty ||
      html.length > 2 * 1024 * 1024) {
    throw const FormatException();
  }
  return WebViewChallengeSolution(finalUrl: url, html: html, cookies: cookies);
}
