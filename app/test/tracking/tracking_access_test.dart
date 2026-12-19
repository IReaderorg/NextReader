import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/tracking/tracking.dart';

import 'tracking_fixture.dart';

void main() {
  testWidgets('unsupported platforms never open a vault or dispatch tracking', (
    tester,
  ) async {
    final previous = testTrackingService;
    final service = TrackingFixture();
    testTrackingService = service;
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
      expect(service.calls, isEmpty);
      expect(service.lookups, isEmpty);
      await recordTrackingProgress(
        bookId: 7,
        chapter: 2,
        chapterCount: 10,
        incognito: false,
      );
      expect(service.calls, ['record']);
    } finally {
      testTrackingService = previous;
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
