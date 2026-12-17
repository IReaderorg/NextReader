import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/speech/speech_services.dart';

void main() {
  test('narration is limited to the two native speech engines', () {
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    for (final platform in TargetPlatform.values) {
      debugDefaultTargetPlatformOverride = platform;
      expect(
        speechSupported,
        !kIsWeb &&
            {TargetPlatform.android, TargetPlatform.windows}.contains(platform),
        reason: platform.name,
      );
    }
  });
}
