import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart' show ReadingScope;
import 'package:nextreader/features/video/presentation/caption_appearance.dart';
import 'package:nextreader/features/video/presentation/subtitle_controls.dart';
import 'package:nextreader/features/video/presentation/video_player_page.dart';
import 'package:nextreader/features/video/presentation/video_surface.dart';
import 'package:nextreader/features/video/presentation/video_surface_io.dart'
    if (dart.library.js_interop) 'package:nextreader/features/video/presentation/video_surface_web.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets(
    'a visible web frame keeps input on blur, hidden players reject it',
    (tester) async {
      final controls = VideoControls();
      addTearDown(controls.disposeSleep);
      final lifecycle = tester.binding.handleAppLifecycleStateChanged;
      lifecycle(AppLifecycleState.resumed);
      addTearDown(() => lifecycle(AppLifecycleState.resumed));
      final actions = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: VideoSurface(
            address: null,
            controls: controls,
            onItem: () {},
            onAction: actions.add,
            onSeek: (_) {},
            onFailedStream: () => fail('Unexpected stream failure'),
            onUnavailable: () => fail('Unexpected decoder failure'),
          ),
        ),
      );
      final decoder = tester.widget<PlatformVideoSurface>(
        find.byType(PlatformVideoSurface),
      );
      Map<String, dynamic> view = {};
      decoder.onReady((raw) async {
        final message = jsonDecode(raw) as Map<String, dynamic>;
        if (message['action'] == 'view') {
          view = message['value'] as Map<String, dynamic>;
        }
      });
      expect(view['active'], isTrue);
      lifecycle(AppLifecycleState.inactive);
      expect(view['active'], kIsWeb);
      expect(view['onStage'], isTrue);
      lifecycle(AppLifecycleState.hidden);
      expect(view['active'], isFalse);
      expect(view['onStage'], isFalse);
      decoder.onAction!('captions');
      expect(actions, isEmpty);
      lifecycle(AppLifecycleState.inactive);
      expect(view['active'], isFalse);
      lifecycle(AppLifecycleState.resumed);
      expect(view['active'], isTrue);
      decoder.onAction!('captions');
      expect(actions, ['captions']);
    },
  );

  testWidgets(
    'a quality reply while hidden cannot replace the playing stream',
    (tester) async {
      final controls = VideoControls();
      addTearDown(controls.disposeSleep);
      final lifecycle = tester.binding.handleAppLifecycleStateChanged;
      lifecycle(AppLifecycleState.resumed);
      addTearDown(() => lifecycle(AppLifecycleState.resumed));
      final positions = <int>[];
      final commands = <String>[];
      final styles = <Object?>[];
      var sequence = 0;
      PlatformVideoSurface decoder() => tester.widget<PlatformVideoSurface>(
        find.byType(PlatformVideoSurface),
      );

      Future<void> show([String? address]) => tester.pumpWidget(
        MaterialApp(
          home: VideoSurface(
            address: address,
            controls: controls,
            onProgress: (at, _, _) => positions.add(at),
            onItem: () {},
            onSeek: (_) {},
            onFailedStream: () => fail('Unexpected stream failure'),
            onUnavailable: () {},
          ),
        ),
      );

      // Keep both tickets inside the synthetic transport.
      await show();
      decoder().onReady((raw) async {
        final message = jsonDecode(raw) as Map<String, dynamic>;
        final action = message['action'] as String;
        final Object? value = message['value'];
        if (action == 'quality') {
          sequence = (value as Map<String, dynamic>)['sequence'] as int;
        }
        if (action == 'captionStyle') styles.add(value);
        if (action != 'view') commands.add(action);
      });
      final ticket = 'http://127.0.0.1:1234/${'a' * 64}';
      final first = controls.changeQuality(ticket, null, true);
      final original = sequence;
      decoder().onStatus(original);
      expect(await first, isTrue);
      await show(ticket);
      decoder().onProgress('[$original,24000,90000,0,0]');
      commands.clear();

      final pending = controls.changeQuality(
        'http://127.0.0.1:1234/${'b' * 64}',
        null,
        true,
        current: () => videoPageFocused,
      );
      final replacement = sequence;
      expect(replacement, greaterThan(original));
      lifecycle(AppLifecycleState.inactive);
      lifecycle(AppLifecycleState.hidden);
      decoder().onStatus(replacement);
      expect(await pending, isFalse);
      lifecycle(AppLifecycleState.inactive);
      lifecycle(AppLifecycleState.resumed);

      const style = (size: CaptionSize.large, contrast: CaptionContrast.yellow);
      await controls.styleCaptions(style);
      decoder().onProgress('[$original,43000,90000,0,0]');
      decoder().onStatus(replacement);
      decoder().onProgress('[$replacement,2000,90000,0,0]');
      await tester.pump();
      expect(commands, ['quality', 'cancelQuality', 'captionStyle']);
      expect(positions, [24000, 43000]);
      expect(controls.appearance, style);
      expect(styles, [
        [style.size.index, style.contrast.index],
      ]);
    },
  );

  testWidgets('only saved caption choices reach a reopened local player', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.binding.setSurfaceSize(const Size(640, 1150));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});
    final store = await SharedPreferences.getInstance();
    final reading = ReadingPreferences(store, restoreFont: false);
    addTearDown(reading.dispose);
    final controls = VideoControls();
    addTearDown(controls.disposeSleep);
    final captions = SubtitleControls(controls);
    addTearDown(captions.dispose);
    final styles = <Object?>[];
    Future<void> send(String raw) async {
      final message = jsonDecode(raw) as Map<String, dynamic>;
      if (message['action'] == 'captionStyle') styles.add(message['value']);
    }

    PlatformVideoSurface decoder() =>
        tester.widget<PlatformVideoSurface>(find.byType(PlatformVideoSurface));

    // Keep the platform transport synthetic while the real sheet edits
    // the connected surface. A native decoder is not required in this test.
    final surface = VideoSurface(
      address: null,
      controls: controls,
      onItem: () {},
      onSeek: captions.seek,
      onFailedStream: () => fail('Unexpected stream failure'),
      onUnavailable: () {},
    );
    Future<void> show({bool panel = false}) => tester.pumpWidget(
      ReadingScope(
        preferences: reading,
        child: MaterialApp(
          home: Scaffold(
            body: Stack(
              fit: StackFit.expand,
              children: [
                surface,
                if (panel)
                  Material(
                    child: SubtitlePanel(
                      controls: captions,
                      lease: null,
                      languages: const [],
                      transcript: const [],
                      canSaveAppearance: (context) =>
                          identical(ReadingScope.maybeOf(context), reading) &&
                          !reading.incognito,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );

    await show();
    decoder().onReady(send);
    await show(panel: true);
    final s = tester.element(find.byType(SubtitlePanel)).l10n;
    Future<void> tap(String label) async {
      final target = find.text(label);
      await tester.ensureVisible(target);
      await tester.tap(target);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    await tap(s.appearance);
    await tap(s.listeningCaptionLarge);
    await tap(s.listeningCaptionYellow);
    final chosen = [CaptionSize.large.index, CaptionContrast.yellow.index];
    expect(styles.last, chosen);
    expect(
      (reading.captionSize, reading.captionContrast),
      ('standard', 'standard'),
    );
    await tap(s.listeningCaptionSaveDefault);
    expect((reading.captionSize, reading.captionContrast), ('large', 'yellow'));
    await tap(s.listeningCaptionExtraLarge);
    expect(styles.last, [
      CaptionSize.extraLarge.index,
      CaptionContrast.yellow.index,
    ]);

    await tester.pumpWidget(const SizedBox.shrink());
    await store.reload();
    final reopened = ReadingPreferences(store, restoreFont: false);
    addTearDown(reopened.dispose);
    expect(
      (reopened.captionSize, reopened.captionContrast),
      ('large', 'yellow'),
    );
    styles.clear();
    await tester.pumpWidget(
      ReadingScope(
        preferences: reopened,
        child: const MaterialApp(home: VideoPlayerPage.local()),
      ),
    );
    decoder().onReady(send);
    await tester.pump();
    expect(styles, [chosen]);
  });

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
