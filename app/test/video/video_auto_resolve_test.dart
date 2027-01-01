import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/features/sources/domain/source_video.dart';
import 'package:omnira/features/video/data/online_subtitles.dart';
import 'package:omnira/features/video/data/video_quality_store.dart';
import 'package:omnira/features/video/domain/video_quality_profile.dart';
import 'package:omnira/features/video/presentation/video_player_page.dart';
import 'package:omnira/features/video/presentation/video_surface_io.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:shared_preferences/shared_preferences.dart';

PlaybackEdition _stream(String id, String server, int resolution) => (
  id: id,
  lookup: null,
  label: '$server ${resolution}p',
  host: '$id.example.org',
  server: server,
  language: 'en',
  edition: null,
  codec: 'HEVC',
  format: 'mp4',
  resolution: resolution,
  audioOnly: false,
  deferred: false,
  adaptive: false,
  seekable: true,
  live: false,
  replay: false,
  expiresAt: null,
  castAllowed: false,
  downloadAllowed: false,
  subtitles: const ['English', 'Spanish'],
  subtitleDownloads: const <int, String>{},
);

class _TestLease implements PlaybackLease {
  _TestLease(this.address);

  @override
  final String address;

  @override
  bool closing = false;

  @override
  bool get canReviewRedirect => false;

  @override
  Future<void> close() async {
    closing = true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets(
    'VideoPlayerPage.autoResolve skips dead first stream, auto-starts working stream, and streams remaining sources live into Sources sheet',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(900, 500));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final controller = StreamController<VideoAutoResolveSnapshot>();
      addTearDown(controller.close);

      final deadStream = _stream('dead-1', 'Bollyflix [Dead]', 1080);
      final workingStream = _stream('ok-1', 'Bollyflix [FAST CLOUD]', 1080);
      final lateStream = _stream('late-4k', '4KHDHub [Hub-Cloud]', 2160);
      final triedIds = <String>[];

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          home: VideoPlayerPage.autoResolve(
            title: 'Dune',
            autoResolve: () => controller.stream,
            previewEdition: (edition, {bool refresh = false}) async => edition,
            switchEdition: (edition) async {
              triedIds.add(edition.id);
              if (edition.id == deadStream.id) {
                throw const PlaybackFailure(PlaybackIssue.unavailable, null);
              }
              return _TestLease('https://${edition.host}/video.mp4');
            },
          ),
        ),
      );
      await tester.pump();

      // Initially resolving providers with dark spinner.
      controller.add((
        streams: const [],
        resolvedProviders: 1,
        totalProviders: 3,
        done: false,
        error: null,
      ));
      await tester.pump();
      expect(find.textContaining('1'), findsWidgets);

      // Provider 2 yields deadStream + workingStream -> auto-skips deadStream
      // and starts playing workingStream!
      controller.add((
        streams: [deadStream, workingStream],
        resolvedProviders: 2,
        totalProviders: 3,
        done: false,
        error: null,
      ));
      await tester.pump();
      await tester.pump();

      expect(triedIds, [deadStream.id, workingStream.id]);

      // Provider 3 finishes in the background with a 4K stream.
      controller.add((
        streams: [lateStream, deadStream, workingStream],
        resolvedProviders: 3,
        totalProviders: 3,
        done: true,
        error: null,
      ));
      await tester.pump();

      // Open the CloudStream-style Sources & Subtitles sheet from the player HUD.
      final sourcesBtn = find.byIcon(Icons.layers_rounded);
      expect(sourcesBtn, findsOneWidget);
      await tester.tap(sourcesBtn);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      // Both Sources and Subtitles columns appear in landscape with all streams!
      expect(find.text('Sources'), findsOneWidget);
      expect(find.text('Subtitles'), findsOneWidget);
      expect(find.text('4KHDHub [Hub-Cloud] 2160p'), findsOneWidget);
      expect(find.text('Bollyflix [FAST CLOUD] 1080p'), findsOneWidget);
      expect(find.text('English'), findsOneWidget);
      expect(find.text('Apply'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  test('rankVideoStreams respects VideoQualityCap and matchesQualityFilter buckets', () {
    final s4k = _stream('4k', 'Hub', 2160);
    final s1080 = _stream('1080', 'GDFlix', 1080);
    final s720 = _stream('720', 'Hexload', 720);
    final s480 = _stream('480', 'Vinovo', 480);

    // Auto puts highest resolution first.
    expect(
      rankVideoStreams([s480, s720, s4k, s1080]).map((e) => e.id).toList(),
      ['4k', '1080', '720', '480'],
    );

    // 1080p cap puts 1080p first, then 720p, 480p, and 4K as last-resort fallback.
    expect(
      rankVideoStreams([
        s4k,
        s480,
        s1080,
        s720,
      ], cap: VideoQualityCap.fhd1080).map((e) => e.id).toList(),
      ['1080', '720', '480', '4k'],
    );

    expect(matchesQualityFilter(s4k, VideoQualityFilter.uhd4k), isTrue);
    expect(matchesQualityFilter(s1080, VideoQualityFilter.fhd1080), isTrue);
    expect(matchesQualityFilter(s720, VideoQualityFilter.hd720), isTrue);
    expect(matchesQualityFilter(s480, VideoQualityFilter.sd), isTrue);
    expect(matchesQualityFilter(s4k, VideoQualityFilter.fhd1080), isFalse);
  });

  test('VideoHostHealth circuit-breaker demotes failing hosts and recovers on success', () {
    final fast = _stream('fast-1', 'Bollyflix', 1080);
    final flaky = _stream('flaky-1', 'Hub', 1080);

    VideoHostHealth.recordSuccess(fast.host);
    VideoHostHealth.recordSuccess(flaky.host);

    // Trigger 2 failures on flaky host -> enters circuit-breaker cooldown.
    VideoHostHealth.recordFailure(flaky.host);
    VideoHostHealth.recordFailure(flaky.host);
    expect(VideoHostHealth.penalty(flaky.host), lessThan(0));

    final ranked = rankVideoStreams([flaky, fast]);
    expect(ranked.first.id, fast.id);
    expect(ranked.last.id, flaky.id);

    // A subsequent success clears the penalty immediately.
    VideoHostHealth.recordSuccess(flaky.host);
    expect(VideoHostHealth.penalty(flaky.host), 0);
  });

  test(
    'parseSubtitleText parses both SRT and WebVTT with HTML tag stripping',
    () {
      const srt = '''
1
00:00:01,000 --> 00:00:03,500
Hello <i>world</i>!

2
00:01:02,250 --> 00:01:05,000
Second line
continues here
''';
      final srtCues = parseSubtitleText(srt);
      expect(srtCues.length, 2);
      expect(srtCues[0].startMs, 1000);
      expect(srtCues[0].endMs, 3500);
      expect(srtCues[0].text, 'Hello world!');
      expect(srtCues[1].startMs, 62250);
      expect(srtCues[1].text, 'Second line\ncontinues here');

      const vtt = '''
WEBVTT

00:02.000 --> 00:04.750 align:middle
<b>Cue one</b>
''';
      final vttCues = parseSubtitleText(vtt);
      expect(vttCues.length, 1);
      expect(vttCues[0].startMs, 2000);
      expect(vttCues[0].endMs, 4750);
      expect(vttCues[0].text, 'Cue one');
    },
  );

  test('matchPreferredSubtitleTrack and matchesOnlineSubtitleLanguage match aliases and Off', () {
    const tracks = ['Spanish (ES)', 'Farsi / Persian', 'English (CC)'];
    expect(matchPreferredSubtitleTrack(tracks, null), isNull);
    expect(matchPreferredSubtitleTrack(tracks, 'off'), -1);
    expect(matchPreferredSubtitleTrack(tracks, 'fa'), 1);
    expect(matchPreferredSubtitleTrack(tracks, 'en'), 2);
    expect(matchPreferredSubtitleTrack(tracks, 'ja'), isNull);

    expect(matchesOnlineSubtitleLanguage('fa', 'Persian', 'fa'), isTrue);
    expect(matchesOnlineSubtitleLanguage('per', 'Farsi', 'fa'), isTrue);
    expect(matchesOnlineSubtitleLanguage('en', 'English', 'fa'), isFalse);
    expect(matchesOnlineSubtitleLanguage('en', 'English', 'off'), isFalse);
  });

  test('VideoQualityStore persists quality cap, subtitle language, HW decoding, and audio boost', () async {
    SharedPreferences.setMockInitialValues({});
    const store = VideoQualityStore();

    expect(await store.load(), VideoQualityCap.auto);
    expect(await store.loadPreferredSubtitleLanguage(), isNull);
    expect(await store.loadHardwareDecoding(), isTrue);
    expect(await store.loadAudioBoost(), 100);

    await store.save(VideoQualityCap.fhd1080);
    await store.savePreferredSubtitleLanguage('FA');
    await store.saveHardwareDecoding(false);
    await store.saveAudioBoost(175);

    expect(await store.load(), VideoQualityCap.fhd1080);
    expect(await store.loadPreferredSubtitleLanguage(), 'fa');
    expect(await store.loadHardwareDecoding(), isFalse);
    expect(await store.loadAudioBoost(), 175);

    await store.savePreferredSubtitleLanguage(null);
    expect(await store.loadPreferredSubtitleLanguage(), isNull);
  });

  testWidgets(
    'VideoPlayerPage.autoResolve auto-advances across dead backups on mid-playback decoder failure',
    (tester) async {
      VideoHostHealth.resetForTesting();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.binding.setSurfaceSize(const Size(900, 500));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final controller = StreamController<VideoAutoResolveSnapshot>();
      addTearDown(controller.close);

      final s1 = _stream('stream-1', 'Server A', 1080);
      final s2 = _stream('stream-2', 'Server B', 720);
      final s3 = _stream('stream-3', 'Server C', 480);
      final triedIds = <String>[];
      final leases = <String, _TestLease>{};

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          home: VideoPlayerPage.autoResolve(
            title: 'Blade Runner',
            autoResolve: () => controller.stream,
            previewEdition: (edition, {bool refresh = false}) async => edition,
            switchEdition: (edition) async {
              triedIds.add(edition.id);
              if (edition.id == s2.id) {
                throw const PlaybackFailure(PlaybackIssue.unavailable, null);
              }
              final lease = _TestLease(
                'http://127.0.0.1:45678/${edition.id.padRight(64, '0').substring(0, 64)}',
              );
              leases[edition.id] = lease;
              return lease;
            },
          ),
        ),
      );
      await tester.pump();

      controller.add((
        streams: [s1, s2, s3],
        resolvedProviders: 3,
        totalProviders: 3,
        done: true,
        error: null,
      ));
      await tester.pump();
      await tester.pump();

      expect(triedIds, [s1.id]);

      // Attach a fake decoder command bridge on the mounted PlatformVideoSurface.
      final surface = tester.widget<PlatformVideoSurface>(
        find.byType(PlatformVideoSurface),
      );
      final openedTickets = <String>[];
      surface.onReady((raw) async {
        final cmd = jsonDecode(raw) as Map<String, dynamic>;
        if (cmd['action'] == 'quality') {
          final value = cmd['value'] as Map<String, dynamic>;
          openedTickets.add(value['ticket'] as String);
          surface.onStatus(value['sequence'] as int);
        }
      });
      await tester.pump();

      // Simulate s1 failing mid-playback inside NativeMediaSurface.
      surface.onText('failure:0');
      await tester.pump();
      await tester.pump();
      await tester.pump();

      // Should skip dead s2 and automatically switch to s3 while closing s1.
      expect(triedIds, [s1.id, s2.id, s3.id]);
      expect(openedTickets, [leases[s3.id]!.address]);
      expect(leases[s1.id]!.closing, isTrue);
      expect(leases[s3.id]!.closing, isFalse);
      expect(tester.takeException(), isNull);
    },
  );
}
