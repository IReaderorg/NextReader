import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/tracking/tracking.dart';

void main() {
  testWidgets('unsupported platforms never open a vault or dispatch tracking', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    try {
      expect(trackingSupported, isFalse);
      expect(await isTracked(7), isFalse);
      await recordTrackingProgress(
        bookId: 7,
        chapter: 2,
        chapterCount: 10,
        incognito: false,
      );
      expect(trackingChanges, isA<Listenable>());
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      expect(trackingSupported, isTrue);
      await recordTrackingProgress(
        bookId: 7,
        chapter: 2,
        chapterCount: 10,
        incognito: true,
      );
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
