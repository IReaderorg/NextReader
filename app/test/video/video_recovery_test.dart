@TestOn('windows')
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/features/sources/domain/source_video.dart';
import 'package:omnira/features/video/presentation/video_player_page.dart';
import 'package:omnira/features/video/presentation/video_surface_io.dart';
import 'package:omnira/l10n/app_strings.dart';

part 'video_player_fallback_cases.dart';

PlaybackEdition _choice(
  String id,
  String host, {
  bool expired = false,
  bool lookup = false,
  bool adaptive = false,
  bool seekable = true,
}) => (
  id: id,
  lookup: lookup ? (token: 'synthetic', page: 0) : null,
  label: id,
  host: host,
  server: null,
  language: 'en',
  edition: null,
  codec: null,
  format: adaptive ? 'hls' : 'webm',
  resolution: 720,
  audioOnly: false,
  deferred: false,
  adaptive: adaptive,
  seekable: seekable,
  live: false,
  replay: false,
  expiresAt: expired ? DateTime.fromMillisecondsSinceEpoch(1000) : null,
  castAllowed: false,
  downloadAllowed: false,
  subtitles: const <String>[],
  subtitleDownloads: const <int, String>{},
);

// Hold Windows profile creation before it can access a directory or open a
// WebView. Drive only the existing decoder callbacks with synthetic leases.
Future<PlatformVideoSurface> _attach(
  WidgetTester tester,
  VideoPlayerPage page,
  void Function(Map<String, dynamic>) command,
) async {
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  final messenger = tester.binding.defaultBinaryMessenger;
  final path = Completer<String?>();
  messenger.setMockMethodCallHandler(channel, (_) => path.future);
  addTearDown(() {
    path.complete(null);
    messenger.setMockMethodCallHandler(channel, null);
  });
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  addTearDown(
    () => tester.binding.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    ),
  );
  await tester.pumpWidget(MaterialApp(home: page));
  final surface = tester.widget<PlatformVideoSurface>(
    find.byType(PlatformVideoSurface),
  );
  surface.onReady(
    (raw) async => command(jsonDecode(raw) as Map<String, dynamic>),
  );
  await tester.pump();
  return surface;
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.tap(target);
  await _settle(tester);
}

void main() {
  _fallbackCases();

  testWidgets(
    'adaptive playback never labels the peak as the current resolution',
    (tester) async {
      final stream = _choice('Automatic', 'first.example.org', adaptive: true);
      await _attach(
        tester,
        VideoPlayerPage.source(
          title: 'Programme',
          edition: stream,
          editions: [stream],
          lease: PlaybackLease('synthetic', () async {}),
          switchEdition: null,
          previewEdition: null,
        ),
        (_) {},
      );
      await _settle(tester);
      expect(find.text('Programme'), findsOneWidget);
      expect(find.text('HLS · en'), findsOneWidget);
      expect(find.textContaining('720p'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'expiry offers link then episode refresh and keeps the old ticket until decoder commit',
    (tester) async {
      final initial = _choice(
        'Original',
        'first.example.org',
        lookup: true,
        expired: true,
      );
      final other = _choice('Alternative', 'second.example.org');
      final moved = _choice('Alternative', 'third.example.org');
      final preview = <(String, bool)>[];
      final opened = <String>[], closed = <String>[];
      var refreshes = 0, swap = 0;
      var options = [initial];
      final surface = await _attach(
        tester,
        VideoPlayerPage.source(
          title: 'Episode',
          edition: initial,
          editions: options,
          episodeOptions: (
            choices: () => options,
            refresh: (owner, current) async {
              expect(current(), isTrue);
              refreshes++;
              options = [other];
              return true;
            },
          ),
          lease: PlaybackLease(
            'synthetic-first',
            () async => closed.add('first'),
          ),
          previewEdition: (choice, {bool refresh = false}) async {
            preview.add((choice.id, refresh));
            if (choice.id == initial.id) {
              throw const PlaybackFailure(PlaybackIssue.expired, 'private');
            }
            return moved;
          },
          switchEdition: (choice) async {
            opened.add(choice.host);
            return PlaybackLease(
              'synthetic-third',
              () async => closed.add('third'),
            );
          },
        ),
        (message) {
          if (message['action'] == 'quality') {
            final payload = message['value'] as Map<String, dynamic>;
            expect(payload['seekable'], isTrue);
            expect(payload['keepTrack'], isFalse);
            swap = payload['sequence'] as int;
          }
        },
      );
      final s = tester.element(find.byType(VideoPlayerPage)).l10n;
      surface.onText('failure:0');
      await _settle(tester);
      expect(preview, isEmpty);
      expect(opened, isEmpty);
      await _tap(tester, find.text(s.videoReload));
      expect(preview, [('Original', true)]);
      expect(refreshes, 0);
      expect(find.textContaining('private'), findsNothing);
      await _tap(tester, find.text(s.videoLoadEpisodes));
      expect(refreshes, 1);
      expect(opened, isEmpty);
      await _tap(tester, find.text('Alternative'));
      expect(preview, [('Original', true), ('Alternative', false)]);
      expect(find.byType(AlertDialog), findsNothing);
      expect(opened, [moved.host]);
      expect(swap, greaterThan(0));
      expect(closed, isEmpty);
      surface.onStatus(swap);
      await _settle(tester);
      expect(closed, ['first']);
      expect(
        tester.widget<PlatformVideoSurface>(find.byType(PlatformVideoSurface)),
        same(surface),
      );
      surface.onText('failure:0');
      await _settle(tester);
      expect(preview, hasLength(2));
      expect(find.byType(SnackBar), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(closed, ['first', 'third']);
    },
  );

  testWidgets(
    'changing to a non-seekable stream still requires a restart decision',
    (tester) async {
      final first = _choice('Current', 'first.example.org');
      final restart = _choice('Linear', 'second.example.org', seekable: false);
      final opened = <String>[];
      var sequence = 0;
      final surface = await _attach(
        tester,
        VideoPlayerPage.source(
          title: 'Episode',
          edition: first,
          editions: [first, restart],
          lease: PlaybackLease('first', () async {}),
          previewEdition: (choice, {bool refresh = false}) async => choice,
          switchEdition: (choice) async {
            opened.add(choice.id);
            return PlaybackLease('second', () async {});
          },
        ),
        (message) {
          if (message['action'] == 'quality') {
            final payload = message['value'] as Map<String, dynamic>;
            expect(payload['seekable'], isFalse);
            sequence = payload['sequence'] as int;
          }
        },
      );
      final s = tester.element(find.byType(VideoPlayerPage)).l10n;
      Future<void> choose() async {
        await _tap(tester, find.byTooltip(s.videoRemoteControls));
        await _tap(tester, find.text(s.playerSwitch));
        await _tap(tester, find.text(restart.label));
        expect(find.text(s.playerRestartWarning), findsOneWidget);
        expect(opened, isEmpty);
        expect(sequence, 0);
      }

      await choose();
      await _tap(
        tester,
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.widgetWithText(TextButton, s.cancel),
        ),
      );
      expect(opened, isEmpty);
      await choose();
      await _tap(tester, find.widgetWithText(FilledButton, s.play));
      expect(opened, [restart.id]);
      expect(sequence, greaterThan(0));
      surface.onStatus(sequence);
      await _settle(tester);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('leaving the foreground retires a pending backup selection', (
    tester,
  ) async {
    final first = _choice('Current', 'first.example.org');
    final spare = _choice('Spare', 'second.example.org');
    final delayed = Completer<PlaybackEdition>();
    var attempts = 0;
    final surface = await _attach(
      tester,
      VideoPlayerPage.source(
        title: 'Episode',
        edition: first,
        editions: [first, spare],
        lease: PlaybackLease('first', () async {}),
        previewEdition: (choice, {bool refresh = false}) async {
          attempts++;
          return delayed.future;
        },
        switchEdition: (choice) async => fail('The backup selection expired'),
      ),
      (_) {},
    );
    final s = tester.element(find.byType(VideoPlayerPage)).l10n;
    await _tap(tester, find.byTooltip(s.videoRemoteControls));
    await _tap(tester, find.text(s.videoFallback));
    await _tap(tester, find.text('Spare'));
    expect(attempts, 1);
    expect(find.byType(AlertDialog), findsNothing);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    delayed.complete(spare);
    await _settle(tester);
    expect(find.byType(AlertDialog), findsNothing);
    surface.onStatus(0);
    await _settle(tester);
    expect(attempts, 1);
    expect(find.text(s.playerSwitch), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final moved in [false, true]) {
    testWidgets(
      moved
          ? 'a changed backup host stops automatic switching'
          : 'a backup is consumed once without an extra lookup',
      (tester) async {
        final first = _choice('Current', 'first.example.org');
        final spare = _choice('Spare', 'second.example.org', lookup: true);
        final previews = <bool>[], opened = <String>[], closed = <String>[];
        var authorized = true, sequence = 0;
        final changes = StreamController<void>.broadcast(sync: true);
        addTearDown(changes.close);
        final surface = await _attach(
          tester,
          VideoPlayerPage.source(
            title: 'Episode',
            edition: first,
            editions: [first, spare],
            redirectAccess: (
              current: () => authorized,
              changes: changes.stream,
            ),
            lease: PlaybackLease('first', () async => closed.add('first')),
            previewEdition: (choice, {bool refresh = false}) async {
              previews.add(refresh);
              return moved && previews.length > 1
                  ? _choice('Spare', 'moved.example.org', lookup: true)
                  : spare;
            },
            switchEdition: (choice) async {
              opened.add(choice.host);
              return PlaybackLease('second', () async => closed.add('second'));
            },
          ),
          (message) {
            if (message['action'] == 'quality') {
              sequence =
                  (message['value'] as Map<String, dynamic>)['sequence'] as int;
            }
          },
        );
        final s = tester.element(find.byType(VideoPlayerPage)).l10n;
        await _selectBackup(tester, spare);
        expect(opened, isEmpty);
        expect(previews, [false]);
        surface.onStatus(0);
        await _settle(tester);
        expect(previews, [false, false]);
        expect(closed, isEmpty);
        if (moved) {
          expect(opened, isEmpty);
          expect(sequence, 0);
          expect(find.text(s.playerSwitch), findsOneWidget);
        } else {
          expect(opened, [spare.host]);
          expect(sequence, greaterThan(0));
          surface.onStatus(sequence);
          await _settle(tester);
          expect(closed, ['first']);
          surface.onText('failure:$sequence');
          await _settle(tester);
        }
        expect(previews, [false, false]);
        final stale = tester
            .widget<SnackBarAction>(find.byType(SnackBarAction))
            .onPressed;
        authorized = false;
        changes.add(null);
        await _settle(tester);
        expect(find.byType(SnackBarAction), findsNothing);
        stale();
        await _settle(tester);
        expect(previews, [false, false]);
        expect(opened, moved ? isEmpty : [spare.host]);
        expect(closed, moved ? ['first'] : ['first', 'second']);
        expect(find.byType(AlertDialog), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
