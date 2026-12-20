import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'browser_wake_lock.dart';
import 'browser_wake_lock_stub.dart'
    if (dart.library.js_interop) 'browser_wake_lock_web.dart';

export 'browser_wake_lock.dart' show ScreenWakeFailure, ScreenWakeSupport;

/// Serialize window requests on a single channel while leaving each policy
/// (privacy, reading and key navigation) in the feature that owns it.
abstract final class DeviceDisplay {
  static const channel = MethodChannel('dev.nextreader.app/display');
  static Future<bool> secureScreen(bool enabled) =>
      _flag('secureScreen', enabled);
  static ScreenWakeSupport get screenSupport =>
      browserWakeLock?.support ??
      switch (defaultTargetPlatform) {
        TargetPlatform.android ||
        TargetPlatform.windows => ScreenWakeSupport.available,
        _ => ScreenWakeSupport.unsupported,
      };

  static Future<bool> keepScreenOn(bool enabled, {VoidCallback? onReleased}) =>
      browserWakeLock?.update(enabled, onReleased: onReleased) ??
      _flag('keepScreenOn', enabled);

  static Future<bool> volumeNavigation(bool enabled) =>
      _flag('volumeNavigation', enabled);
  static Future<bool> _flag(String method, bool enabled) async {
    try {
      return await channel.invokeMethod<bool>(method, enabled) ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }
}
