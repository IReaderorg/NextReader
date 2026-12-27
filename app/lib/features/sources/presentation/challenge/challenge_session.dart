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

WebViewChallengeSolution sessionResult(
  Uri approved,
  String finalUrl,
  Iterable<HarvestedCookie> cookies,
) {
  final uri = sessionLocation(finalUrl, approved: approved);
  if (uri == null) throw const FormatException();
  final scoped = <HarvestedCookie>[];
  for (final cookie in cookies) {
    final domain = cookie.domain.toLowerCase();
    if ((domain != approved.host && domain != '.${approved.host}') ||
        cookie.name.isEmpty ||
        cookie.value.isEmpty ||
        !cookie.path.startsWith('/')) {
      throw const FormatException();
    }
    scoped.add(
      HarvestedCookie(
        name: cookie.name,
        value: cookie.value,
        domain: approved.host,
        path: cookie.path,
        secure: cookie.secure,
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

const _channel = MethodChannel('dev.nextreader/source_session');

Future<WebViewChallengeSolution?> openAndroidSession(
  Uri approved, {
  required String title,
  required String confirm,
  required String cancel,
}) async {
  final Map<Object?, Object?>? result;
  try {
    result = await _channel.invokeMapMethod<Object?, Object?>('open', {
      'url': approved.toString(),
      'title': title,
      'confirm': confirm,
      'cancel': cancel,
    });
  } on MissingPluginException {
    throw UnsupportedError('source.webviewUnavailable');
  } on PlatformException catch (error) {
    if (error.code == 'unsupported') {
      throw UnsupportedError('source.webviewUnavailable');
    }
    throw const FormatException();
  }
  if (result == null) return null;
  final url = result['finalUrl'];
  final rows = result['cookies'];
  if (result.length != 2 || url is! String || rows is! List<Object?>) {
    throw const FormatException();
  }
  return sessionResult(
    approved,
    url,
    rows.map(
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
          ),
        _ => throw const FormatException(),
      },
    ),
  );
}
