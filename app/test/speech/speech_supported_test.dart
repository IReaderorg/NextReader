import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnira/features/speech/speech_services.dart';

void main() {
  test('narration is available on web, Android, iOS and Windows', () {
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    const native = {
      TargetPlatform.android,
      TargetPlatform.iOS,
      TargetPlatform.windows,
    };
    for (final platform in TargetPlatform.values) {
      debugDefaultTargetPlatformOverride = platform;
      final supported = kIsWeb || native.contains(platform);
      expect(speechSupported, supported, reason: platform.name);
      expect(speechServersSupported, supported, reason: platform.name);
    }
  });
}
