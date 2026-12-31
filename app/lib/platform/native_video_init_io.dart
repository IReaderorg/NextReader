import 'dart:io';

import 'package:media_kit/media_kit.dart';

bool _ready = false;

/// True when native libmpv (media_kit) initialized cleanly on this platform.
bool get nativeVideoAvailable => _ready;

/// Initializes libmpv once at app startup. Falls back silently to WebView if
/// native libraries are unavailable (e.g., headless unit test environments).
void ensureNativeVideoReady() {
  if (_ready || Platform.environment.containsKey('FLUTTER_TEST')) return;
  try {
    MediaKit.ensureInitialized();
    _ready = true;
  } catch (_) {
    _ready = false;
  }
}
