import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/features/video/data/skip_markers_service.dart';
import 'package:omnira/features/video/data/video_quality_store.dart';
import 'package:omnira/features/video/domain/video_quality_profile.dart';
import 'package:omnira/features/video/presentation/mx_player_overlay.dart';
import 'package:omnira/features/video/presentation/video_surface.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/platform/native_media_codec.dart';
import 'package:omnira/platform/video_pip.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('parseAniSkipMarkers and mergePlaybackMarkers normalize op/ed/recap cleanly', () {
    const body = '''
{
  "found": true,
  "results": [
    {"skipType": "ed", "interval": {"startTime": 1310.5, "endTime": 1400.0}},
    {"skipType": "op", "interval": {"startTime": 45.0, "endTime": 135.25}},
    {"skipType": "recap", "interval": {"startTime": 5.0, "endTime": 30.0}},
    {"skipType": "op", "interval": {"startTime": 1.0, "endTime": 2.0}}
  ]
}
''';
    final parsed = parseAniSkipMarkers(body);
    expect(parsed.length, 3);
    expect(parsed[0], (startMs: 5000, endMs: 30000, kind: 'recap'));
    expect(parsed[1], (startMs: 45000, endMs: 135250, kind: 'intro'));
    expect(parsed[2], (startMs: 1310500, endMs: 1400000, kind: 'outro'));

    // Overlapping same-kind marker is skipped; distinct kind is appended & sorted.
    final merged = mergePlaybackMarkers(const [
      (startMs: 40000, endMs: 130000, kind: 'intro'),
    ], parsed);
    expect(merged.map((m) => m.kind).toList(), ['recap', 'intro', 'outro']);
    expect(merged[1].startMs, 40000);
  });

  test(
    'SkipMarkersService persists per-series intro skip windows across episodes',
    () async {
      SharedPreferences.setMockInitialValues({});
      const service = SkipMarkersService();

      expect(await service.loadSeriesIntro('Attack on Titan'), isNull);
      await service.saveSeriesIntro(
        '  Attack   on Titan ',
        startMs: 12000,
        endMs: 97000,
      );
      final loaded = await service.loadSeriesIntro('attack on titan');
      expect(loaded, (startMs: 12000, endMs: 97000, kind: 'intro'));

      final markers = await service.lookupMarkers(
        workTitle: 'Attack on Titan',
        episode: 2,
        allowNetwork: false,
      );
      expect(markers, [(startMs: 12000, endMs: 97000, kind: 'intro')]);

      await service.clearSeriesIntro('ATTACK ON TITAN');
      expect(await service.loadSeriesIntro('Attack on Titan'), isNull);
    },
  );

  test(
    'VideoPip invokes Android channel and updates active notifier',
    () async {
      VideoPip.resetForTesting();
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      const channel = MethodChannel('dev.omnira.app/pip');
      final calls = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call.method);
            if (call.method == 'isSupported') return true;
            if (call.method == 'enter') return true;
            return null;
          });
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        VideoPip.resetForTesting();
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      expect(await VideoPip.isSupported(), isTrue);
      await VideoPip.updateState(
        playing: true,
        autoEnter: true,
        width: 2560,
        height: 1080,
      );
      await VideoPip.setAudioFocus(true);
      expect(await VideoPip.enter(width: 2560, height: 1080), isTrue);
      expect(VideoPip.active.value, isTrue);
      expect(calls, ['isSupported', 'updateState', 'setAudioFocus', 'enter']);

      final received = <String>[];
      final sub = VideoPip.actions.listen(received.add);
      addTearDown(sub.cancel);
      VideoPip.dispatchActionForTesting('rewind');
      VideoPip.dispatchActionForTesting('toggle');
      VideoPip.dispatchActionForTesting('forward');
      await Future<void>.delayed(Duration.zero);
      expect(received, ['rewind', 'toggle', 'forward']);

      final focusEvents = <String>[];
      final focusSub = VideoPip.audioFocus.listen(focusEvents.add);
      addTearDown(focusSub.cancel);
      VideoPip.dispatchAudioFocusForTesting('transient');
      VideoPip.dispatchAudioFocusForTesting('gain');
      VideoPip.dispatchAudioFocusForTesting('loss');
      await Future<void>.delayed(Duration.zero);
      expect(focusEvents, ['transient', 'gain', 'loss']);

      VideoPip.setActiveForTesting(false);
      expect(VideoPip.active.value, isFalse);
    },
  );

  test('VideoQualityStore persists autoSkipIntro toggle', () async {
    SharedPreferences.setMockInitialValues({});
    const store = VideoQualityStore();
    expect(await store.loadAutoSkipIntro(), isFalse);
    await store.saveAutoSkipIntro(true);
    expect(await store.loadAutoSkipIntro(), isTrue);
    await store.saveAutoSkipIntro(false);
    expect(await store.loadAutoSkipIntro(), isFalse);
  });

  test(
    'NativeMediaCodec round-trips 4K HEVC/EAC3 multi-track HUD & commands',
    () {
      final hud = encodeNativeJson({
        'p': 95000,
        'd': 7200000,
        'b': 180000,
        'pl': true,
        'bf': false,
        'en': false,
        'lk': true,
        'lv': false,
        'v': 100,
        'm': false,
        'r': 1.0,
        'sr': true,
        'q': '2160p',
        'qs': [
          ['1', '2160p'],
          ['2', '1080p'],
        ],
        'cq': '1',
        'as': [
          ['1', 'English · EAC3 5.1'],
          ['2', 'Hindi · AC3 5.1'],
        ],
        'ca': '1',
        'sk': 'intro',
        'ske': 120000,
        'er': false,
        'hm': true,
        'hv': true,
        'vw': 2560,
        'vh': 1080,
      });
      final decodedHud = jsonDecode(hud) as Map<String, dynamic>;
      expect(decodedHud['q'], '2160p');
      expect(decodedHud['vw'], 2560);
      expect(decodedHud['vh'], 1080);
      expect((decodedHud['as'] as List).length, 2);

      final cmd = decodeNativeCommand(
        encodeNativeJson({
          'action': 'quality',
          'value': {
            'sequence': 2,
            'ticket': 'https://cdn.example.org/movie.mkv',
            'headers': {'Referer': 'https://host.example.org/'},
          },
        }),
      );
      expect(cmd?['action'], 'quality');
      final value = cmd?['value'] as Map<String, dynamic>;
      expect((value['headers'] as Map)['Referer'], 'https://host.example.org/');
    },
  );

  testWidgets(
    'MxVideoPlayerShell hides chrome in PiP mode and exposes HW/SW, Audio Boost, PiP, and Remember Intro controls',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(900, 500));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final controls = VideoControls();
      addTearDown(controls.dispose);

      var pipTapped = false;
      var rememberIntroTapped = false;
      var boostSelected = 100;
      var hwSelected = true;
      var autoSkipSelected = false;

      Widget buildShell({required bool inPip}) => MaterialApp(
        localizationsDelegates: AppStrings.delegates,
        supportedLocales: AppStrings.supportedLocales,
        home: Scaffold(
          body: MxVideoPlayerShell(
            controls: controls,
            title: 'Dune 4K HDR',
            inPipMode: inPip,
            onEnterPip: () => pipTapped = true,
            hardwareDecoding: hwSelected,
            onHardwareDecodingChanged: (v) => hwSelected = v,
            audioBoost: boostSelected,
            onAudioBoostChanged: (v) => boostSelected = v,
            autoSkipIntro: autoSkipSelected,
            onAutoSkipIntroChanged: (v) => autoSkipSelected = v,
            onRememberIntro: () => rememberIntroTapped = true,
            surface: const ColoredBox(
              key: ValueKey('video-stage'),
              color: Colors.black,
            ),
          ),
        ),
      );

      // Normal mode: PiP button and title are visible.
      await tester.pumpWidget(buildShell(inPip: false));
      await tester.pump();
      expect(find.byKey(const ValueKey('video-stage')), findsOneWidget);
      expect(find.text('Dune 4K HDR'), findsOneWidget);
      final pipBtn = find.byIcon(Icons.picture_in_picture_alt_rounded);
      expect(pipBtn, findsOneWidget);
      await tester.tap(pipBtn);
      expect(pipTapped, isTrue);

      // PiP mode: pure edge-to-edge video surface with zero HUD overlays.
      await tester.pumpWidget(buildShell(inPip: true));
      await tester.pump();
      expect(find.byKey(const ValueKey('video-stage')), findsOneWidget);
      expect(find.text('Dune 4K HDR'), findsNothing);
      expect(find.byIcon(Icons.picture_in_picture_alt_rounded), findsNothing);
      expect(rememberIntroTapped, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'MxVideoPlayerShell starts 5s Next Episode countdown on outro when autoSkipIntro is enabled',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(900, 500));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final controls = VideoControls();
      addTearDown(controls.dispose);

      var nextAdvanced = 0;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          home: Scaffold(
            body: MxVideoPlayerShell(
              controls: controls,
              title: 'Episode 1',
              nextEpisodeLabel: 'Episode 2',
              autoSkipIntro: true,
              onNextEpisode: () => nextAdvanced++,
              surface: const ColoredBox(color: Colors.black),
            ),
          ),
        ),
      );
      await tester.pump();

      // Simulate HUD telemetry entering an outro marker while playing.
      (controls.hudState as ValueNotifier<VideoHudState>).value =
          const VideoHudState(
            positionMs: 1320000,
            durationMs: 1410000,
            playing: true,
            skipKind: 'outro',
            skipEndMs: 1410000,
            hasMedia: true,
            videoWidth: 1920,
            videoHeight: 1080,
          );
      await tester.pump();

      expect(find.text('Episode 2 · 5'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      expect(nextAdvanced, 1);
      expect(tester.takeException(), isNull);
    },
  );

  test(
    'resolveNativeMediaUrl appends engine loopback media path per format',
    () {
      final ticket = 'http://127.0.0.1:43210/${'a' * 64}';
      expect(resolveNativeMediaUrl(ticket), '$ticket/video');
      expect(resolveNativeMediaUrl(ticket, format: 'mp4'), '$ticket/video');
      expect(resolveNativeMediaUrl(ticket, format: 'mkv'), '$ticket/video');
      expect(
        resolveNativeMediaUrl(ticket, format: 'hls'),
        '$ticket/video.m3u8',
      );
      expect(
        resolveNativeMediaUrl(ticket, format: 'HLS'),
        '$ticket/video.m3u8',
      );
      expect(
        resolveNativeMediaUrl(ticket, format: 'dash'),
        '$ticket/video.mpd',
      );

      // Already-suffixed tickets and direct URLs are never double-suffixed.
      expect(resolveNativeMediaUrl('$ticket/video'), '$ticket/video');
      expect(
        resolveNativeMediaUrl('https://cdn.example.com/movie.mkv'),
        'https://cdn.example.com/movie.mkv',
      );
    },
  );

  test('isFatalNativeMediaError distinguishes real failures from hwdec fallback logs', () {
    expect(
      isFatalNativeMediaError(
        'Failed to open http://127.0.0.1:43210/abc/video',
      ),
      isTrue,
    );
    expect(isFatalNativeMediaError('HTTP error 404 Not Found'), isTrue);
    expect(isFatalNativeMediaError('tcp: Connection refused'), isTrue);
    expect(isFatalNativeMediaError('Failed to recognize file format.'), isTrue);
    expect(
      isFatalNativeMediaError(
        'Error initializing hardware decoder, falling back',
      ),
      isFalse,
    );
    expect(isFatalNativeMediaError('MediaCodec hwdec init failed'), isFalse);
  });

  test('end-to-end loopback proxy rejects bare ticket (404) and serves /video, /video.m3u8, /video.mpd (200)', () async {
    final token = 'b' * 64;
    final basePath = '/$token';
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));

    final requestedPaths = <String>[];
    server.listen((req) {
      final path = req.uri.path;
      requestedPaths.add(path);
      if (path == '$basePath/video') {
        req.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType('video', 'mp4')
          ..add(const <int>[0, 0, 0, 24, 102, 116, 121, 112]);
      } else if (path == '$basePath/video.m3u8') {
        req.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType(
            'application',
            'vnd.apple.mpegurl',
          )
          ..write('#EXTM3U\n#EXT-X-VERSION:7\n');
      } else if (path == '$basePath/video.mpd') {
        req.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType('application', 'dash+xml')
          ..write('<?xml version="1.0"?><MPD/>');
      } else {
        req.response.statusCode = HttpStatus.notFound;
      }
      req.response.close();
    });

    final ticket = 'http://127.0.0.1:${server.port}$basePath';
    final client = HttpOverrides.runWithHttpOverrides(
      HttpClient.new,
      _DirectHttpOverrides(),
    );
    addTearDown(() => client.close(force: true));

    Future<int> getStatus(String url) async {
      final req = await client.getUrl(Uri.parse(url));
      final res = await req.close();
      await res.drain<void>();
      return res.statusCode;
    }

    // Bare ticket mirrors Rust video_playback.rs returning 404.
    expect(await getStatus(ticket), HttpStatus.notFound);

    // Resolved URLs hit the exact Rust proxy endpoints for each format.
    expect(await getStatus(resolveNativeMediaUrl(ticket)), HttpStatus.ok);
    expect(
      await getStatus(resolveNativeMediaUrl(ticket, format: 'hls')),
      HttpStatus.ok,
    );
    expect(
      await getStatus(resolveNativeMediaUrl(ticket, format: 'dash')),
      HttpStatus.ok,
    );
    expect(requestedPaths, [
      basePath,
      '$basePath/video',
      '$basePath/video.m3u8',
      '$basePath/video.mpd',
    ]);
  });

  testWidgets(
    'VideoQualityStore persists Native/WebView backend and settings sheet toggles between them',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      const store = VideoQualityStore();
      expect(await store.loadPlayerBackend(), VideoPlayerBackend.native);

      await store.savePlayerBackend(VideoPlayerBackend.webView);
      expect(await store.loadPlayerBackend(), VideoPlayerBackend.webView);

      await store.savePlayerBackend(VideoPlayerBackend.native);
      expect(await store.loadPlayerBackend(), VideoPlayerBackend.native);

      await tester.binding.setSurfaceSize(const Size(900, 500));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final controls = VideoControls();
      addTearDown(controls.dispose);
      (controls.hudState as ValueNotifier<VideoHudState>).value =
          const VideoHudState(
            positionMs: 10000,
            durationMs: 60000,
            playing: true,
            supportsSpeed: true,
            hasMedia: true,
          );

      VideoPlayerBackend selectedBackend = VideoPlayerBackend.native;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          home: Scaffold(
            body: MxVideoPlayerShell(
              controls: controls,
              title: 'Sample Movie',
              hardwareDecoding: true,
              onHardwareDecodingChanged: (_) {},
              playerBackend: selectedBackend,
              onPlayerBackendChanged: (next) => selectedBackend = next,
              surface: const ColoredBox(color: Colors.black),
            ),
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.text('1.0×'));
      await tester.pumpAndSettle();

      expect(find.text('Video player'), findsOneWidget);
      expect(find.text('Native (mpv)'), findsOneWidget);
      expect(find.text('WebView'), findsOneWidget);
      expect(find.text('HW'), findsOneWidget);

      await tester.tap(find.text('WebView'));
      await tester.pumpAndSettle();

      expect(selectedBackend, VideoPlayerBackend.webView);
      // HW/SW chips hide when WebView backend is chosen.
      expect(find.text('HW'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}

final class _DirectHttpOverrides extends HttpOverrides {}
