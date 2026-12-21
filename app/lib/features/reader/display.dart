import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../platform/display.dart';

export '../../platform/display.dart' show ScreenWakeSupport;

/// Only the foreground reader may hold the request. The platform decides
/// whether to grant it and can revoke it at any time.
class DisplayRequest {
  DisplayRequest({this.onUnavailable, this.onBrightnessUnavailable});

  final VoidCallback? onUnavailable;
  final VoidCallback? onBrightnessUnavailable;
  static DisplayRequest? _owner;
  static DisplayRequest? _brightnessOwner;
  static int _brightnessRevision = 0;
  int? _brightness;
  bool _active = false;
  int _revision = 0;

  static ScreenWakeSupport get support => DeviceDisplay.screenSupport;
  static bool get supportsBrightness => DeviceDisplay.supportsBrightness;

  static DisplayRequest? _immersiveOwner;

  void update(bool enabled, {int? brightness, bool immersive = false}) {
    if (immersive != identical(this, _immersiveOwner)) {
      _immersiveOwner = immersive ? this : null;
      unawaited(DeviceDisplay.readerImmersive(immersive));
    }
    _updateBrightness(brightness);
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

  // Brightness and wake requests are independent. Send releases immediately,
  // including when the preceding platform reply has not arrived yet.
  void _updateBrightness(int? value) {
    if (!supportsBrightness || value == _brightness) return;
    _brightness = value;
    if (value != null) {
      _brightnessOwner = this;
    } else if (identical(_brightnessOwner, this)) {
      _brightnessOwner = null;
    } else {
      return;
    }
    unawaited(_applyBrightness(value, ++_brightnessRevision));
  }

  Future<void> _applyBrightness(int? value, int revision) async {
    Future<bool> send(int? percent) async {
      try {
        return await DeviceDisplay.readerBrightness(percent);
      } on WindowBrightnessFailure {
        return false;
      }
    }

    if (await send(value) || revision != _brightnessRevision) return;
    // A failed write may have left an earlier level in force. Request the
    // original level once, without retrying on every unrelated rebuild.
    unawaited(send(null));
    if (value != null) onBrightnessUnavailable?.call();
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
