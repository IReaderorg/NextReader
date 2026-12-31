import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/features/sources/domain/source_video.dart';
import 'package:omnira/features/video/presentation/video_player_page.dart';
import 'package:omnira/l10n/app_strings.dart';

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
}
