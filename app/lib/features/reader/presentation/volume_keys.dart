import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../../platform/display.dart';

/// Only an opted-in, foreground reader may consume volume key presses.
final class ReaderVolumeKeys {
  ReaderVolumeKeys(this.onKey);
  final ValueChanged<bool> onKey;
  static const _channel = DeviceDisplay.channel;
  static ReaderVolumeKeys? _owner;
  bool _requested = false;
  bool _ready = false;
  bool _closed = false;
  int _revision = 0;

  Future<void> update(bool enabled) async {
    if (_closed ||
        kIsWeb ||
        defaultTargetPlatform != TargetPlatform.android ||
        _requested == enabled) {
      return;
    }
    _requested = enabled;
    _ready = false;
    final revision = ++_revision;
    if (enabled) {
      _owner = this;
      _channel.setMethodCallHandler(_receive);
    } else if (identical(_owner, this)) {
      _release();
    } else {
      return;
    }
    final approved = await DeviceDisplay.volumeNavigation(enabled);
    if (_closed ||
        revision != _revision ||
        !enabled ||
        !identical(_owner, this)) {
      return;
    }
    _ready = approved;
    if (!approved) _release();
  }

  Future<Object?> _receive(MethodCall event) async {
    if (_ready &&
        !_closed &&
        identical(_owner, this) &&
        event.method == 'volumeKey') {
      final key = event.arguments;
      if (key == 'up' || key == 'down') onKey(key == 'up');
    }
    return null;
  }

  void _release() {
    _channel.setMethodCallHandler(null);
    _owner = null;
  }

  Future<void> dispose() {
    final done = update(false);
    _closed = true;
    return done;
  }
}
