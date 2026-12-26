import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/video/presentation/video_surface.dart';
import 'package:nextreader/features/video/presentation/video_surface_io.dart'
    if (dart.library.js_interop) 'package:nextreader/features/video/presentation/video_surface_web.dart';

void main() {
  testWidgets(
    'only a committed quality can wait for history and flush its settled seek',
    (tester) async {
      final controls = VideoControls();
      addTearDown(controls.disposeSleep);
      final positions = <int>[];
      final ticket = 'http://127.0.0.1:1234/${'a' * 64}';
      Map<String, dynamic> view = {};
      var request = 0;
      PlatformVideoSurface decoder() => tester.widget<PlatformVideoSurface>(
        find.byType(PlatformVideoSurface),
      );

      Future<void> show({
        String? address,
        bool pending = false,
        bool save = false,
      }) => tester.pumpWidget(
        MaterialApp(
          home: VideoSurface(
            address: address,
            controls: controls,
            progressPending: pending,
            onProgress: save ? (at, _, _) => positions.add(at) : null,
            onItem: () {},
            onSeek: (_) {},
            onFailedStream: () => fail('Unexpected stream failure'),
            onUnavailable: () {},
          ),
        ),
      );

      // Start with an empty document. Only the fake transport sees the ticket.
      await show();
      decoder().onReady((raw) async {
        final message = jsonDecode(raw) as Map<String, dynamic>;
        final Object? value = message['value'];
        switch (message['action']) {
          case 'view':
            view = value as Map<String, dynamic>;
          case 'quality':
            final quality = value as Map<String, dynamic>;
            decoder().onStatus(quality['sequence'] as int);
          case 'flush':
            request = value as int;
        }
      });
      expect(await controls.changeQuality(ticket, null, true), isTrue);
      await show(address: ticket, pending: true);
      expect(view['pendingHistory'], 1);
      expect(view['progress'], isFalse);
      decoder().onProgress('[1,1000,90000,0,0]');
      expect(positions, isEmpty);

      await show(address: ticket, save: true);
      expect(view.containsKey('pendingHistory'), isFalse);
      expect(view['progress'], isTrue);
      decoder().onProgress('[0,2000,90000,0,0]');
      expect(positions, isEmpty);
      var finished = false;
      final flush = controls.flushProgress().then((_) => finished = true);
      expect(request, greaterThan(0));
      decoder().onProgress('[0,41000,90000,0,$request]');
      await tester.pump(const Duration(milliseconds: 200));
      expect(finished, isFalse);
      decoder().onProgress('[1,62000,90000,0,$request]');
      await flush;
      expect(positions, [62000]);

      final stalled = controls.flushProgress();
      await tester.pump(const Duration(milliseconds: 351));
      await stalled;
      decoder().onProgress('[1,71000,90000,0,$request]');
      expect(positions, [62000]);
      await show(address: ticket, pending: true);
      await show(address: ticket);
      expect(view.containsKey('pendingHistory'), isFalse);
      expect(view['progress'], isFalse);
    },
  );
}
