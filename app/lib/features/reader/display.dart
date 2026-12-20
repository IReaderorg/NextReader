import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../platform/display.dart';

export '../../platform/display.dart' show ScreenWakeSupport;

/// Only the foreground reader may hold the request. The platform decides
/// whether to grant it and can revoke it at any time.
class DisplayRequest {
  DisplayRequest({this.onUnavailable});

  final VoidCallback? onUnavailable;
  static DisplayRequest? _owner;
  bool _active = false;
  int _revision = 0;

  static ScreenWakeSupport get support => DeviceDisplay.screenSupport;

  void update(bool enabled) {
    if (enabled == _active) return;
    _active = enabled;
    final revision = ++_revision;
    if (enabled) {
      if (support != ScreenWakeSupport.available) return;
      _owner = this;
    } else if (identical(_owner, this)) {
      _owner = null;
    } else {
      return;
    }
    unawaited(_apply(enabled, revision));
  }

  Future<void> _apply(bool enabled, int revision) async {
    void unavailable() {
      if (_active && revision == _revision && identical(_owner, this)) {
        onUnavailable?.call();
      }
    }

    try {
      final granted = await DeviceDisplay.keepScreenOn(
        enabled,
        onReleased: unavailable,
      );
      if (!granted) unavailable();
    } on ScreenWakeFailure {
      unavailable();
    }
  }

  static Future<bool> keepScreenOn(bool active) =>
      DeviceDisplay.keepScreenOn(active);
}
