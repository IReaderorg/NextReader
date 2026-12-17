import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../platform/display.dart';

/// Requests are ordered by the Flutter method channel. Only the foreground
/// reader holds a request. Never bypass an explicit system screen lock.
class DisplayRequest {
  bool _active = false;

  void update(bool enabled) {
    if (enabled == _active || kIsWeb) return;
    _active = enabled;
    unawaited(keepScreenOn(enabled));
  }

  static Future<bool> keepScreenOn(bool active) =>
      DeviceDisplay.keepScreenOn(active);
}
