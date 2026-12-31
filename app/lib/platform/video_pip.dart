import 'package:flutter/foundation.dart'
    show TargetPlatform, ValueListenable, ValueNotifier, defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart';

/// Platform bridge for Android Picture-in-Picture (PiP) video playback.
final class VideoPip {
  VideoPip._();

  static const _channel = MethodChannel('dev.omnira.app/pip');
  static final ValueNotifier<bool> _active = ValueNotifier<bool>(false);
  static bool _initialized = false;
  static bool? _supportedCache;

  /// Emits `true` while the app is hosted inside a Picture-in-Picture window.
  static ValueListenable<bool> get active => _active;

  static void _ensureListener() {
    if (_initialized) return;
    _initialized = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onPipChanged') {
        _active.value = call.arguments == true;
      }
    });
  }

  /// True on Android O+ devices that support Picture-in-Picture.
  static Future<bool> isSupported() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return false;
    }
    _ensureListener();
    if (_supportedCache != null) return _supportedCache!;
    try {
      final supported = await _channel.invokeMethod<bool>('isSupported');
      _supportedCache = supported == true;
      return _supportedCache!;
    } catch (_) {
      return false;
    }
  }

  /// Enters Picture-in-Picture mode with the requested aspect ratio.
  static Future<bool> enter({int width = 16, int height = 9}) async {
    if (!await isSupported()) return false;
    try {
      final entered = await _channel.invokeMethod<bool>('enter', {
        'width': width,
        'height': height,
      });
      if (entered == true) _active.value = true;
      return entered == true;
    } catch (_) {
      return false;
    }
  }

  /// Test hook to simulate PiP transitions in widget tests.
  static void setActiveForTesting(bool value) {
    _active.value = value;
  }

  static void resetForTesting() {
    _active.value = false;
    _supportedCache = null;
  }
}
