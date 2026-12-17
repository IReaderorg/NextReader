import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Requests are ordered by the Flutter method channel. Only the foreground
/// reader holds a request. Never bypass an explicit system screen lock.
class DisplayRequest {
  static const _channel = MethodChannel('dev.nextreader.app/display');
  bool _active = false;

  void update(bool enabled) {
    if (enabled == _active || kIsWeb) return;
    _active = enabled;
    unawaited(keepScreenOn(enabled));
  }

  static Future<bool> keepScreenOn(bool active) async {
    try {
      return await _channel.invokeMethod<bool>('keepScreenOn', active) ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }
}
