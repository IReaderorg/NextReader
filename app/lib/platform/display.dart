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
  static const channel = MethodChannel('dev.omnira.app/display');
  static Future<Object?> Function(MethodCall)? _keyHandler;
  static ValueChanged<List<int>?>? _accentHandler;
  static int _accentGeneration = 0;

  static Future<void> readerImmersive(bool enabled) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await channel.invokeMethod<void>('readerImmersive', enabled);
    } on MissingPluginException {
      // The host may not support hiding system bars.
    } on PlatformException {
      // A detached window cannot change its bars.
    }
  }

  static void _listen() {
    channel.setMethodCallHandler(
      _keyHandler == null && _accentHandler == null ? null : _receive,
    );
  }

  static Future<Object?> _receive(MethodCall call) async {
    if (call.method == 'systemAccentsChanged') {
      _accentGeneration++;
      _accentHandler?.call(_accents(call.arguments));
      return null;
    }
    return _keyHandler?.call(call);
  }

  static List<int>? _accents(Object? raw) {
    if (raw is! List || raw.length != 6 || raw.any((n) => n is! int)) {
      return null;
    }
    return [for (final value in raw.cast<int>()) value.toUnsigned(32)];
  }

  static void handleVolumeKeys(Future<Object?> Function(MethodCall)? receive) {
    _keyHandler = receive;
    _listen();
  }

  static Future<void> watchAccents(ValueChanged<List<int>?>? changed) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    final generation = ++_accentGeneration;
    _accentHandler = changed;
    _listen();
    if (changed == null) return;
    Object? result;
    try {
      result = await channel.invokeMethod<Object?>('systemAccents');
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    }
    if (generation == _accentGeneration) changed(_accents(result));
  }

  static Future<bool> secureScreen(bool enabled) =>
      _flag('secureScreen', enabled);

  /// Only the short-lived loopback address created by the playback engine
  /// reaches the native chooser. Never pass a source or reader URL here.
  static Future<bool> openMediaPlayer(
    String address, {
    required bool audioOnly,
  }) async {
    if (kIsWeb ||
        (defaultTargetPlatform != TargetPlatform.android &&
            defaultTargetPlatform != TargetPlatform.windows)) {
      return false;
    }
    try {
      return await channel.invokeMethod<bool>(
            audioOnly ? 'openAudioPlayer' : 'openVideoPlayer',
            address,
          ) ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  static ScreenWakeSupport get screenSupport =>
      browserWakeLock?.support ??
      switch (defaultTargetPlatform) {
        TargetPlatform.android ||
        TargetPlatform.iOS ||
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
