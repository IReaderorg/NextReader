@TestOn('windows')
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart' show MethodChannel, SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/features/sources/domain/source_video.dart';
import 'package:omnira/features/video/presentation/mx_player_overlay.dart';
import 'package:omnira/features/video/presentation/subtitle_controls.dart';
import 'package:omnira/features/video/presentation/video_player_page.dart';
import 'package:omnira/features/video/presentation/video_surface.dart';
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

  testWidgets('a slow frame commits only the last drag on the same item', (
    tester,
  ) async {
    final seeks = <int>[];
    final surface = await _attach(tester, const VideoPlayerPage.local(), (cmd) {
      if (cmd['action'] == 'seek') seeks.add(cmd['value'] as int);
    });
    surface.onItem();
    surface.onText('hud:{"hm":true,"p":9000,"d":100000,"lf":2}');
    await tester.pump();
    final s = tester.element(find.byType(MxVideoPlayerShell)).l10n;
    final bar = tester.getRect(
      find.byWidgetPredicate(
        (w) => w is Semantics && w.properties.label == s.playerPosition,
      ),
    );
    Offset at(double fraction) =>
        Offset(bar.left + bar.width * fraction, bar.center.dy);
    Future<TestGesture> drag() async {
      final gesture = await tester.startGesture(at(.1));
      await tester.pump(const Duration(milliseconds: 180));
      expect(seeks, isEmpty);
      await gesture.moveTo(at(.4));
      await gesture.moveTo(at(.8));
      return gesture;
    }

    final first = await drag();
    // No paint between the last movement and release.
    await first.up();
    expect(seeks, [80000]);
    seeks.clear();
    await tester.pump();
    final cancelled = await drag();
    await cancelled.cancel();
    await tester.pump();
    expect(seeks, isEmpty);
    expect(find.text('00:09'), findsOneWidget);

    final changed = await drag();
    surface.onItem();
    await changed.up();
    await tester.pump();
    expect(seeks, isEmpty);
    final interrupted = await drag();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await interrupted.up();
    await tester.pump();
    expect(seeks, isEmpty);
    await tester.tapAt(at(.25));
    await tester.pump();
    expect(seeks, [25000]);
    seeks.clear();
    final resizing = await drag();
    addTearDown(tester.view.resetPhysicalSize);
    tester.view.physicalSize = tester.view.physicalSize.flipped;
    await resizing.up();
    await tester.pump();
    expect(seeks, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'resumed playback hides controls without rebuilding the surface',
    (tester) async {
      final decoder = await _attach(
        tester,
        const VideoPlayerPage.local(),
        (_) {},
      );
      decoder.onItem();
      void sample(int at, bool playing) =>
          decoder.onText('hud:{"hm":true,"pl":$playing,"d":100000,"p":$at}');
      sample(1000, true);
      await tester.pump();
      VideoSurface surface() =>
          tester.widget<VideoSurface>(find.byType(VideoSurface));
      final playing = surface();
      for (final at in [2000, 3000, 4000]) {
        sample(at, true);
        await tester.pump();
        expect(surface(), same(playing));
      }
      expect(find.text('00:04'), findsOneWidget);
      sample(4000, false);
      await tester.pump();
      sample(4000, true);
      await tester.pump();
      final pause = find.byIcon(Icons.pause_rounded).hitTestable();
      expect(pause, findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
      await tester.pump(const Duration(milliseconds: 250));
      expect(pause, findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets('a speed choice cannot carry over to a replacement item', (
    tester,
  ) async {
    final rates = <Object?>[];
    final decoder = await _attach(tester, const VideoPlayerPage.local(), (cmd) {
      if (cmd['action'] == 'setSpeed') rates.add(cmd['value']);
    });
    void pick() {
      decoder.onItem();
      decoder.onText('hud:{"hm":true,"lf":2,"sr":true,"r":1}');
    }

    pick();
    await _settle(tester);
    await _tap(tester, find.text('1.0×'));
    pick();
    await _tap(tester, find.text('1.5×'));
    expect(rates, isEmpty);
    await _tap(tester, find.text('1.0×'));
    await _tap(tester, find.text('1.5×'));
    expect(rates, [1.5]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('track sheets act only on the still-current decoder and menu', (
    tester,
  ) async {
    final sent = <String>[];
    final decoder = await _attach(tester, const VideoPlayerPage.local(), (
      command,
    ) {
      final action = command['action'] as String;
      if (action == 'view') {
        final view = command['value'] as Map<String, dynamic>;
        sent.add(view['active'] == true ? 'active' : 'inactive');
      } else if (action == 'selectAudio' || action == 'selectQuality') {
        sent.add(action);
      }
    });
    void hud({String audio = 'Second voice', String quality = '1080p'}) {
      final payload = jsonEncode({
        'hm': true,
        'lf': 2,
        'ca': 'a0',
        'as': [
          ['a0', 'Main voice'],
          ['a1', audio],
        ],
        'cq': 'v0',
        'qs': [
          ['v0', '720p'],
          ['v1', quality],
        ],
      });
      decoder.onText('hud:$payload');
    }

    decoder.onItem();
    hud();
    await _settle(tester);
    final s = tester.element(find.byType(MxVideoPlayerShell)).l10n;
    final audio = find.byTooltip(s.videoAudioTrack);
    await _tap(tester, audio);
    hud(audio: 'Commentary');
    await _tap(tester, find.text('Second voice'));
    expect(sent, isNot(contains('selectAudio')));

    await _tap(tester, find.text('720p'));
    hud(quality: '480p');
    await _tap(tester, find.text('1080p'));
    expect(sent, isNot(contains('selectQuality')));

    await _tap(tester, audio);
    decoder.onItem();
    hud(quality: '480p');
    await _tap(tester, find.text('Second voice'));
    expect(sent, isNot(contains('selectAudio')));

    await _tap(tester, audio);
    hud(quality: '480p');
    sent.clear();
    await _tap(tester, find.text('Second voice'));
    expect(sent, ['active', 'selectAudio']);
    await _tap(tester, find.text('720p'));
    sent.clear();
    await _tap(tester, find.text('480p'));
    expect(sent, ['active', 'selectQuality']);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'a local video turn preserves the live decoder, position and pause control',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.display.size = const Size(412, 860);
      tester.view.physicalSize = const Size(412, 860);
      final messenger = tester.binding.defaultBinaryMessenger;
      final orientations = <List<String>>[];
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'SystemChrome.setPreferredOrientations') {
          orientations.add(List<String>.from(call.arguments as List));
        }
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(SystemChannels.platform, null);
        tester.view.resetPhysicalSize();
        tester.view.display.resetSize();
        tester.view.resetDevicePixelRatio();
      });
      final commands = <String>[];
      final surface = await _attach(
        tester,
        const VideoPlayerPage.local(),
        (command) => commands.add(command['action'] as String),
      );
      expect(orientations, isEmpty);
      surface.onItem();
      surface.onText('hud:{"lf":2,"hm":true,"hv":false,"pl":true}');
      await tester.pump();
      expect(orientations, isEmpty);
      expect(find.byTooltip('Switch to portrait'), findsNothing);
      surface.onItem();
      surface.onText(
        'hud:{"lf":2,"li":1,"hm":true,"hv":true,"pl":true,"d":93000,"p":38000}',
      );
      await tester.pump();
      expect(orientations.single, [
        'DeviceOrientation.landscapeLeft',
        'DeviceOrientation.landscapeRight',
      ]);
      final decoder = tester.state(find.byType(PlatformVideoSurface));
      final controls = tester
          .widget<MxVideoPlayerShell>(find.byType(MxVideoPlayerShell))
          .controls;
      commands.clear();
      tester.view.physicalSize = const Size(860, 412);
      await tester.pump();
      await tester.tap(find.byTooltip('Switch to portrait'));
      await tester.pump();
      tester.view.physicalSize = const Size(412, 860);
      await tester.pump();
      expect(orientations.last, ['DeviceOrientation.portraitUp']);
      expect(tester.state(find.byType(PlatformVideoSurface)), same(decoder));
      expect(controls.hudState.value.positionMs, 38000);
      expect(controls.hudState.value.playing, isTrue);
      expect(commands, isEmpty);
      await tester.tap(find.byIcon(Icons.pause_rounded));
      await tester.pump();
      expect(commands, ['toggle']);
      surface.onItem();
      surface.onText('hud:{"lf":2,"hm":true,"hv":false}');
      await tester.pump();
      expect(orientations.last, isEmpty);
      expect(find.byTooltip('Switch to landscape'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(orientations, hasLength(3));
    },
    variant: TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets(
    'turning preserves the open caption panel until the source is revoked',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.display.size = const Size(412, 860);
      tester.view.physicalSize = const Size(412, 860);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.display.resetSize();
        tester.view.resetDevicePixelRatio();
      });
      final grants = StreamController<void>.broadcast();
      addTearDown(grants.close);
      var approved = true;
      var releases = 0;
      final stream = _choice('Film', 'first.example.org', expired: true);
      final commands = <String>[];
      final surface = await _attach(
        tester,
        VideoPlayerPage.source(
          title: 'Film',
          edition: stream,
          editions: [stream],
          lease: PlaybackLease('synthetic', () async {
            releases++;
          }),
          redirectAccess: (current: () => approved, changes: grants.stream),
          switchEdition: null,
          previewEdition: null,
        ),
        (message) => commands.add(message['action'] as String),
      );
      surface.onText('hud:{"d":93000,"p":38000,"pl":true}');
      await tester.pump();
      final s = tester.element(find.byType(VideoPlayerPage)).l10n;
      final decoder = tester.state(find.byType(PlatformVideoSurface));
      final controls = tester
          .widget<MxVideoPlayerShell>(find.byType(MxVideoPlayerShell))
          .controls;
      await _tap(tester, find.byTooltip(s.videoCaptions));
      final panel = tester.state(find.byType(SubtitlePanel));
      expect(find.text(s.videoCaptionFile), findsOneWidget);
      commands.clear();
      tester.view.physicalSize = const Size(860, 412);
      await _settle(tester);
      expect(tester.state(find.byType(SubtitlePanel)), same(panel));
      expect(tester.state(find.byType(PlatformVideoSurface)), same(decoder));
      expect(controls.hudState.value.positionMs, 38000);
      expect(controls.hudState.value.playing, isTrue);
      expect(commands, isNot(contains('quality')));
      expect(commands, isNot(contains('seek')));
      expect(releases, 0);

      approved = false;
      grants.add(null);
      await _settle(tester);
      expect(find.byType(SubtitlePanel), findsNothing);
      expect(find.text(s.videoPermission), findsOneWidget);
      expect(find.byType(PlatformVideoSurface), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(releases, 1);
    },
    variant: TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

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
      var interactive = false;
      final activeSwaps = <bool>[];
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
          if (message['action'] == 'view') {
            interactive =
                (message['value'] as Map<String, dynamic>)['active'] == true;
          }
          if (message['action'] == 'quality') {
            activeSwaps.add(interactive);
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
      expect(activeSwaps, [true]);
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
    'dismissing a refresh keeps a new offer with the old ID selectable',
    (tester) async {
      final old = _choice(
        'HD',
        'first.example.org',
        lookup: true,
        expired: true,
      );
      final replacement = _choice('HD', 'second.example.org');
      var options = [old];
      final opened = <String>[], closed = <String>[];
      var swap = 0;
      final surface = await _attach(
        tester,
        VideoPlayerPage.source(
          title: 'Episode',
          edition: old,
          editions: options,
          episodeOptions: (
            choices: () => options,
            refresh: (_, current) async {
              if (!current()) return false;
              options = [replacement];
              return true;
            },
          ),
          lease: PlaybackLease('original', () async => closed.add('original')),
          previewEdition: (choice, {bool refresh = false}) async {
            if (refresh) {
              throw const PlaybackFailure(PlaybackIssue.expired, null);
            }
            return choice;
          },
          switchEdition: (choice) async {
            opened.add(choice.host);
            return PlaybackLease(
              'replacement',
              () async => closed.add('replacement'),
            );
          },
        ),
        (message) {
          if (message['action'] == 'quality') {
            final payload = message['value'] as Map<String, dynamic>;
            expect(payload['keepTrack'], isFalse);
            swap = payload['sequence'] as int;
          }
        },
      );
      final s = tester.element(find.byType(VideoPlayerPage)).l10n;
      surface.onText('failure:0');
      await _settle(tester);
      await _tap(tester, find.text(s.videoReload));
      await _tap(tester, find.text(s.videoLoadEpisodes));
      final row = find.widgetWithText(ListTile, 'HD');
      expect(tester.widget<ListTile>(row).enabled, isTrue);
      Navigator.pop(tester.element(row));
      await _settle(tester);
      expect(opened, isEmpty);
      await _tap(tester, find.byTooltip(s.videoRemoteControls));
      await _tap(tester, find.text(s.playerSwitch));
      expect(tester.widget<ListTile>(row).enabled, isTrue);
      await _tap(tester, row);
      expect(opened, [replacement.host]);
      expect(closed, isEmpty);
      expect(swap, greaterThan(0));
      surface.onStatus(swap);
      await _settle(tester);
      expect(closed, ['original']);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('a replaced server cannot finish an earlier manual preview', (
    tester,
  ) async {
    final original = _choice('Original', 'first.example.org');
    final offered = _choice('Backup', 'second.example.org');
    final replacement = _choice('Backup', 'third.example.org');
    var choices = [original, offered];
    final preview = Completer<PlaybackEdition>();
    final requests = <String>[], opened = <String>[], closed = <String>[];
    final surface = await _attach(
      tester,
      VideoPlayerPage.source(
        title: 'Episode',
        edition: original,
        editions: choices,
        episodeOptions: (choices: () => choices, refresh: null),
        lease: PlaybackLease('current', () async => closed.add(original.host)),
        previewEdition: (choice, {bool refresh = false}) {
          requests.add(choice.host);
          return preview.future;
        },
        switchEdition: (choice) async {
          opened.add(choice.host);
          return PlaybackLease('next', () async => closed.add(choice.host));
        },
      ),
      (_) {},
    );
    final s = tester.element(find.byType(VideoPlayerPage)).l10n;
    await _tap(tester, find.byTooltip(s.videoRemoteControls));
    await _tap(tester, find.text(s.playerSwitch));
    await _tap(tester, find.text('Backup'));
    expect(requests, [offered.host]);
    choices = [original, replacement];
    preview.complete(offered);
    await _settle(tester);
    expect(opened, isEmpty);
    expect(closed, isEmpty);
    expect(
      tester.widget<PlatformVideoSurface>(find.byType(PlatformVideoSurface)),
      same(surface),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    expect(closed, [original.host]);
  });

  testWidgets(
    'changing to a non-seekable stream still requires a restart decision',
    (tester) async {
      final first = _choice('Current', 'first.example.org');
      final restart = _choice('Linear', 'second.example.org', seekable: false);
      final opened = <String>[];
      var sequence = 0;
      var interactive = false;
      final activeSwaps = <bool>[];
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
          if (message['action'] == 'view') {
            interactive =
                (message['value'] as Map<String, dynamic>)['active'] == true;
          }
          if (message['action'] == 'quality') {
            activeSwaps.add(interactive);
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
      expect(activeSwaps, [true]);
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
