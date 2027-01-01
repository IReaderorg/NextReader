import 'dart:async';

import 'package:flutter/foundation.dart'
    show
        TargetPlatform,
        ValueListenable,
        ValueNotifier,
        defaultTargetPlatform,
        kIsWeb;
import 'package:flutter/services.dart';

/// Platform bridge for Android Picture-in-Picture (PiP) video playback,
/// Android 12+ auto-enter on Home swipe, and PiP remote playback controls.
final class VideoPip {
  VideoPip._();

  static const _channel = MethodChannel('dev.omnira.app/pip');
  static final ValueNotifier<bool> _active = ValueNotifier<bool>(false);
  static final StreamController<String> _actions =
      StreamController<String>.broadcast();
  static final StreamController<String> _audioFocus =
      StreamController<String>.broadcast();
  static bool _initialized = false;
  static bool? _supportedCache;

  /// Emits `true` while the app is hosted inside a Picture-in-Picture window.
  static ValueListenable<bool> get active => _active;

  /// Broadcasts remote control actions tapped inside the PiP window:
  /// `'rewind'`, `'toggle'`, or `'forward'`.
  static Stream<String> get actions => _actions.stream;

  /// Broadcasts Android AudioManager focus transitions:
  /// `'gain'`, `'transient'`, or `'loss'`.
  static Stream<String> get audioFocus => _audioFocus.stream;

  static void _ensureListener() {
    if (_initialized) return;
    _initialized = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onPipChanged') {
        _active.value = call.arguments == true;
      } else if (call.method == 'onPipAction' && call.arguments is String) {
        _actions.add(call.arguments as String);
      } else if (call.method == 'onAudioFocus' && call.arguments is String) {
        _audioFocus.add(call.arguments as String);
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

  /// Updates Android PiP params (Play/Pause RemoteAction icon + Android 12+
  /// `setAutoEnterEnabled` on Home swipe). Call with `autoEnter: false` when
  /// paused or leaving the player so Home swipe won't shrink non-video screens.
  static Future<void> updateState({
    required bool playing,
    required bool autoEnter,
    int width = 16,
    int height = 9,
  }) async {
    if (!await isSupported()) return;
    try {
      await _channel.invokeMethod<void>('updateState', {
        'playing': playing,
        'autoEnter': autoEnter,
        'width': width,
        'height': height,
      });
    } catch (_) {}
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

  /// Requests or abandons Android media audio focus so phone calls and other
  /// audio apps cleanly pause and resume video playback.
  static Future<void> setAudioFocus(bool active) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    _ensureListener();
    try {
      await _channel.invokeMethod<void>('setAudioFocus', active);
    } catch (_) {}
  }

  /// Test hook to simulate PiP transitions in widget tests.
  static void setActiveForTesting(bool value) {
    _active.value = value;
  }

  /// Test hook to simulate a PiP RemoteAction button press.
  static void dispatchActionForTesting(String action) {
    _actions.add(action);
  }

  /// Test hook to simulate an Android AudioManager focus change.
  static void dispatchAudioFocusForTesting(String event) {
    _audioFocus.add(event);
  }

  static void resetForTesting() {
    _active.value = false;
    _supportedCache = null;
  }
}
