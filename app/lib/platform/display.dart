import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'browser_wake_lock.dart';
import 'browser_wake_lock_stub.dart'
    if (dart.library.js_interop) 'browser_wake_lock_web.dart';

export 'browser_wake_lock.dart' show ScreenWakeFailure, ScreenWakeSupport;

final class WindowBrightnessFailure implements Exception {
  const WindowBrightnessFailure(this.operation, this.cause);
  final String operation;
  final Object cause;
}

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

  static bool get supportsBrightness =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// A null level releases only the override owned by the reading window.
  static Future<bool> readerBrightness(int? percent) async {
    if (!supportsBrightness) return false;
    try {
      return await channel.invokeMethod<bool>('readerBrightness', percent) ??
          false;
    } catch (error, stack) {
      Error.throwWithStackTrace(
        WindowBrightnessFailure(percent == null ? 'restore' : 'apply', error),
        stack,
      );
    }
  }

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
