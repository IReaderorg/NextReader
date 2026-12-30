import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../domain/webview_handoff.dart';

/// A MethodChannel for a single WKWebView. No global cookie store is consulted.
final class IosSession {
  IosSession(this.onChanged);

  static const _view = 'dev.omnira.app/source_webview';
  final VoidCallback onChanged;
  final _ready = Completer<MethodChannel>();
  MethodChannel? _channel;
  bool _closed = false;

  Widget build(String url, String? agent, {required bool publicCapture}) =>
      UiKitView(
        viewType: _view,
        creationParamsCodec: const StandardMessageCodec(),
        creationParams: {
          'url': url,
          'render': agent != null,
          'agent': ?agent,
          'publicCapture': publicCapture,
        },
        onPlatformViewCreated: (id) {
          final channel = MethodChannel('$_view/$id');
          if (_closed || _ready.isCompleted) {
            unawaited(_release(channel));
            return;
          }
          _channel = channel;
          channel.setMethodCallHandler((call) async {
            if (!_closed && call.method == 'changed') onChanged();
          });
          _ready.complete(channel);
        },
      );

  Future<T?> call<T>(String method, [String? script]) async {
    final channel = await _ready.future.timeout(const Duration(seconds: 8));
    if (_closed) throw const FormatException();
    final result = await channel.invokeMethod<T>(method, script);
    if (_closed) throw const FormatException();
    return result;
  }

  Future<List<HarvestedCookie>> cookies() async {
    final rows = await call<List<Object?>>('cookies');
    if (rows == null || rows.length > 128) throw const FormatException();
    return rows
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
                expiresAtUnix: row['expiry'] as int?,
              ),
            _ => throw const FormatException(),
          },
        )
        .toList(growable: false);
  }

  Future<void> _release(MethodChannel channel) async {
    channel.setMethodCallHandler(null);
    try {
      await channel.invokeMethod<void>('dispose');
    } on MissingPluginException {
      // The native view has already been removed by the platform.
    } on PlatformException {
      // No cookie or URL state is shared with subsequent visits.
    }
  }

  void dispose() {
    _closed = true;
    if (_channel case final channel?) unawaited(_release(channel));
    _channel = null;
  }
}
