import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/gestures.dart' show kDoubleTapMinTime;
import 'package:flutter/services.dart' show LogicalKeyboardKey, MethodChannel;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/chapter_body.dart' show ReadingScope;
import 'package:omnira/features/downloads/domain/source_library.dart';
import 'package:omnira/features/downloads/download_services.dart';
import 'package:omnira/features/sources/domain/registry.dart';
import 'package:omnira/features/sources/domain/source.dart';
import 'package:omnira/features/sources/domain/source_preferences.dart';
import 'package:omnira/features/sources/domain/source_video.dart';
import 'package:omnira/features/sources/domain/wasm_backend.dart';
import 'package:omnira/features/video/presentation/caption_appearance.dart';
import 'package:omnira/features/video/presentation/source_video_action.dart';
import 'package:omnira/features/video/presentation/subtitle_controls.dart';
import 'package:omnira/features/video/presentation/mx_player_overlay.dart';
import 'package:omnira/features/video/presentation/video_document.dart';
import 'package:omnira/features/video/presentation/video_player_options.dart';
import 'package:omnira/features/video/presentation/video_player_page.dart';
import 'package:omnira/features/video/presentation/video_surface.dart';
import 'package:omnira/features/video/presentation/video_surface_io.dart'
    if (dart.library.js_interop) 'package:omnira/features/video/presentation/video_surface_web.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

PlaybackEdition _option(
  String id,
  String label, {
  List<String> subtitles = const ['es'],
  bool deferred = false,
  String host = 'media.example.test',
  String? server,
  DateTime? expiresAt,
  ({String token, int page})? lookup,
}) => (
  id: id,
  lookup: lookup,
  label: label,
  host: host,
  server: server,
  language: 'es',
  edition: null,
  codec: null,
  format: deferred ? null : 'webm',
  resolution: null,
  audioOnly: false,
  deferred: deferred,
  adaptive: false,
  seekable: true,
  live: false,
  replay: false,
  expiresAt: expiresAt,
  castAllowed: false,
  downloadAllowed: false,
  subtitles: subtitles,
  subtitleDownloads: const {},
);

class _Downloads extends Fake implements SourceLibrary {
  _Downloads(this.registry);
  @override
  final SourceRegistry registry;
}

class _Media extends Fake
    implements SourceRepository, VideoSource, VideoOptionSource {
  final source = Source(
    id: 'test.media',
    name: 'Media',
    base: Uri.https('media.example.test', '/'),
    language: 'es',
    version: 1,
    sha256: 'a' * 64,
  );
  int lookups = 0;
  final attempts = <String>[];
  final attemptedIds = <String>[];

  @override
  Future<List<InstalledSource>> load() async => [
    InstalledSource(source, null, true),
  ];

  @override
  Future<List<PlaybackEpisode>> videos(Source source, Uri book) async => [
    (
      key: 'film',
      title: 'Film',
      season: null,
      episode: null,
      broadcast: null,
      choices: [_option('server', 'Studio', deferred: true)],
    ),
  ];

  @override
  Stream<List<PlaybackEdition>> videoOptions(
    Source source,
    Uri book,
    PlaybackEdition server, {
    required Future<bool> Function(String, List<String>) approve,
  }) => Stream.value([
    _option('hd', ++lookups == 1 ? 'HD 1' : 'HD 2'),
    _option('sd', 'SD'),
  ]);

  @override
  Future<PlaybackLease> playVideo(
    Source source,
    Uri book,
    PlaybackEdition choice, {
    required bool consent,
  }) async {
    expect(consent, isTrue);
    attempts.add(choice.label);
    attemptedIds.add(choice.id);
    throw PlaybackFailure(
      attempts.length == 1 ? PlaybackIssue.expired : PlaybackIssue.permission,
      null,
    );
  }
}

class _CatalogMedia extends _Media
    implements PlaybackCatalogSource, SourcePreferenceStore, WasmSourceBackend {
  int catalogs = 0;
  int settingsReads = 0;
  List<String>? catalogOrigins;
  List<String> lookupOrigins = const ['https://resolver.example.test'];
  String? lookupSource;
  Completer<void>? waitForLookup;
  bool failLookup = false;
  final requestedServers = <String>[];
  bool emptyLookup = false;
  PlaybackFailure? lookupFailure;

  @override
  Future<void> save(List<InstalledSource> entries) async {}

  @override
  Future<SourcePreferences?> sourcePreferences(Source source) async {
    settingsReads++;
    return null;
  }

  @override
  Future<PlaybackCatalog> videoCatalog(Source source, Uri book) async => (
    episodes: const <PlaybackEpisode>[],
    review: (
      token: 'b' * 64,
      sourceId: source.id,
      origins: catalogOrigins ?? source.effectiveOrigins,
      audioOnly: false,
    ),
  );

  @override
  Stream<List<PlaybackEpisode>> resolveVideoCatalog(
    Source source,
    Uri book,
    PlaybackCatalogReview review, {
    required Future<bool> Function(String, List<String>) approve,
  }) async* {
    if (!await approve(review.sourceId, review.origins)) return;
    catalogs++;
    yield [
      (
        key: 'one',
        title: 'First',
        season: 1,
        episode: 1,
        broadcast: null,
        choices: [
          _option(
            'one-a',
            'Studio',
            deferred: true,
            server: 'Studio',
            host: 'resolver.example.test',
          ),
          _option('one-b', 'Other', deferred: true, host: ''),
        ],
      ),
      (
        key: 'two',
        title: 'Second',
        season: 1,
        episode: 2,
        broadcast: null,
        choices: const <PlaybackEdition>[],
      ),
    ];
  }

  @override
  Stream<List<PlaybackEdition>> videoOptions(
    Source source,
    Uri book,
    PlaybackEdition server, {
    required Future<bool> Function(String, List<String>) approve,
  }) async* {
    if (waitForLookup case final gate?) await gate.future;
    if (!await approve(lookupSource ?? source.id, lookupOrigins)) return;
    lookups++;
    requestedServers.add(server.id);
    if (lookupFailure case final failure?) throw failure;
    if (emptyLookup) {
      yield const <PlaybackEdition>[];
      return;
    }
    if (failLookup) throw const PlaybackFailure(PlaybackIssue.busy, null);
    yield [_option('sd', 'SD', host: 'stream.example.test')];
  }
}

class _FilmServers extends _CatalogMedia {
  _FilmServers(this.servers);

  final List<PlaybackEdition> servers;
  final planned = <String>[];
  final paused = <String, Completer<void>>{};

  @override
  Stream<List<PlaybackEpisode>> resolveVideoCatalog(
    Source source,
    Uri book,
    PlaybackCatalogReview review, {
    required Future<bool> Function(String, List<String>) approve,
  }) async* {
    if (!await approve(review.sourceId, review.origins)) return;
    yield [
      (
        key: 'movie',
        title: 'Film',
        season: null,
        episode: null,
        broadcast: null,
        choices: servers,
      ),
    ];
  }

  @override
  Stream<List<PlaybackEdition>> videoOptions(
    Source source,
    Uri book,
    PlaybackEdition server, {
    required Future<bool> Function(String, List<String>) approve,
  }) async* {
    planned.add(server.id);
    final origins = ['https://${server.host}'];
    if (server.id == 'extra') origins.add('https://other.example.test');
    if (!await approve(source.id, origins)) return;
    requestedServers.add(server.id);
    if (paused[server.id] case final gate?) await gate.future;
    if (server.id == 'menu') {
      yield [
        _option('direct', 'Direct SD'),
        _option('denied', 'North', deferred: true, host: 'north.example.test'),
        _option('south', 'South', deferred: true, host: 'south.example.test'),
      ];
      return;
    }
    if (server.id == 'delegate') {
      if (!await approve('media.extractor', ['https://other.example.test'])) {
        return;
      }
      requestedServers.add('extractor');
    }
    if (server.id == 'denied') {
      throw const PlaybackFailure(PlaybackIssue.permission, 'private');
    }
    if (server.id == 'miss' || server.id.startsWith('miss-')) return;
    final quality = _option(server.id, '${server.label} HD');
    yield [quality, quality];
  }
}

class _NestedRetry extends _FilmServers {
  _NestedRetry()
    : super([
        _option('menu', 'Studio', deferred: true),
        _option('original', 'Original'),
      ]);

  int menus = 0;

  @override
  Stream<List<PlaybackEdition>> videoOptions(
    Source source,
    Uri book,
    PlaybackEdition server, {
    required Future<bool> Function(String, List<String>) approve,
  }) async* {
    if (!await approve(source.id, ['https://media.example.test'])) return;
    requestedServers.add(server.id);
    if (server.id == 'menu') {
      if (++menus == 2) {
        throw const PlaybackFailure(PlaybackIssue.permission, null);
      }
      yield [_option('child', 'Mirror', deferred: true)];
      if (menus == 1) {
        throw const PlaybackFailure(PlaybackIssue.unavailable, null);
      }
      return;
    }
    yield [_option('resolved', 'Mirror HD')];
  }
}

// One server whose menu lists six extractors. The last one is itself a
// link page that hands off to a player one level further down.
class _NestedMenus extends _FilmServers {
  _NestedMenus()
    : super([
        _option('menu', 'Studio', deferred: true, host: 'menu.example.test'),
      ]);

  @override
  Stream<List<PlaybackEdition>> videoOptions(
    Source source,
    Uri book,
    PlaybackEdition server, {
    required Future<bool> Function(String, List<String>) approve,
  }) async* {
    if (!await approve(source.id, ['https://${server.host}'])) return;
    requestedServers.add(server.id);
    switch (server.id) {
      case 'menu':
        yield [
          for (var n = 1; n <= 6; n++)
            _option(
              'mirror-$n',
              'Mirror $n',
              deferred: true,
              host: 'm$n.example.test',
            ),
        ];
      case 'mirror-6':
        yield [
          _option(
            'deep',
            'Player',
            deferred: true,
            host: 'player.example.test',
          ),
        ];
      default:
        yield [_option('${server.id}-hd', '${server.label} HD')];
    }
  }
}

class _CaptionBackups extends _FilmServers {
  _CaptionBackups()
    : super([
        _option('first', 'First', subtitles: ['en', 'es']),
        _option(
          'other',
          'Other',
          host: 'backup.example.test',
          subtitles: ['ES', 'en'],
        ),
      ]);

  @override
  Future<PlaybackLease> playVideo(
    Source source,
    Uri book,
    PlaybackEdition choice, {
    required bool consent,
  }) async {
    expect(consent, isTrue);
    attemptedIds.add(choice.id);
    if (choice.id == 'first') {
      throw const PlaybackFailure(PlaybackIssue.expired, null);
    }
    return PlaybackLease('synthetic-lease', () async {});
  }
}

class _LongSeries extends _FilmServers {
  _LongSeries() : super(const []);

  @override
  Stream<List<PlaybackEpisode>> resolveVideoCatalog(
    Source source,
    Uri book,
    PlaybackCatalogReview review, {
    required Future<bool> Function(String, List<String>) approve,
  }) async* {
    if (!await approve(review.sourceId, review.origins)) return;
    yield [
      for (var episode = 1; episode <= 600; episode++)
        (
          key: 'chapter-$episode',
          title: 'Chapter $episode',
          season: 1,
          episode: episode,
          broadcast: null,
          choices: [
            for (var n = 1; n <= 7; n++)
              _option(
                '$episode-$n',
                'Provider $episode-$n',
                deferred: true,
                host: 'site$n.example.test',
              ),
          ],
        ),
    ];
  }
}

class _RecoveryMedia extends _CatalogMedia {
  bool failBeforeStream = false;
  bool catalogExpired = false;
  bool partial = false;
  Completer<void>? latePage;

  @override
  Stream<List<PlaybackEpisode>> resolveVideoCatalog(
    Source source,
    Uri book,
    PlaybackCatalogReview review, {
    required Future<bool> Function(String, List<String>) approve,
  }) async* {
    if (!await approve(review.sourceId, review.origins)) return;
    catalogs++;
    PlaybackEdition server(String id, String title) =>
        _option(id, title, deferred: true, host: 'resolver.example.test');
    yield [
      (
        key: 'one',
        title: 'First',
        season: 1,
        episode: 1,
        broadcast: null,
        choices: [server('a', 'Studio'), server('b', 'Other')],
      ),
      (
        key: 'two',
        title: 'Second',
        season: 1,
        episode: 2,
        broadcast: null,
        choices: [server('a', 'Later')],
      ),
    ];
  }

  @override
  Stream<List<PlaybackEdition>> videoOptions(
    Source source,
    Uri book,
    PlaybackEdition server, {
    required Future<bool> Function(String, List<String>) approve,
  }) {
    if (failBeforeStream) {
      throw const PlaybackFailure(PlaybackIssue.busy, 'private');
    }
    Stream<List<PlaybackEdition>> read() async* {
      if (!await approve(source.id, lookupOrigins)) return;
      requestedServers.add(server.id);
      if (catalogExpired) {
        throw const PlaybackFailure(PlaybackIssue.expired, null);
      }
      if (emptyLookup && server.id == 'b') {
        yield const <PlaybackEdition>[];
        return;
      }
      final early = server.id == 'b' && partial;
      final label = server.id == 'a'
          ? 'Studio HD'
          : early
          ? 'Early SD'
          : 'Other HD';
      yield [
        _option(
          early ? 'early' : server.id,
          label,
          lookup: (token: 'synthetic', page: 0),
        ),
      ];
      if (server.id == 'a' && latePage != null) {
        await latePage!.future;
        yield [_option('late', 'Late')];
      }
      if (early) {
        throw const PlaybackFailure(
          PlaybackIssue.unavailable,
          'private',
          sourceIssue: SourceIssue.network,
        );
      }
    }

    return read();
  }
}

Future<SourceRegistry> _mountCatalog(
  WidgetTester tester,
  _Media media, {
  bool inline = false,
  Future<int?> Function(List<String>)? historyEpisode,
}) async {
  final lifecycle = tester.binding.handleAppLifecycleStateChanged;
  lifecycle(AppLifecycleState.resumed);
  addTearDown(() => lifecycle(AppLifecycleState.resumed));
  final registry = SourceRegistry(media);
  await tester.pumpWidget(
    DownloadScope(
      downloads: _Downloads(registry),
      child: MaterialApp(
        home: Scaffold(
          body: SourceVideoAction.forSource(
            inline: inline,
            historyEpisode: historyEpisode,
            match: (
              source: media.source,
              book: (
                title: 'Show',
                author: '',
                url: media.source.base.resolve('/show'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return registry;
}

class _Guide extends _Media {
  int reads = 0;

  @override
  Future<List<PlaybackEpisode>> videos(Source source, Uri book) async {
    final upcoming = ++reads == 1;
    return [
      (
        key: 'programme',
        title: 'Programme',
        season: null,
        episode: null,
        broadcast: (
          kind: 'tv',
          channel: 'Channel',
          startsAt: upcoming
              ? DateTime.now().add(const Duration(minutes: 1))
              : null,
          endsAt: null,
          replayUntil: null,
          state: upcoming ? 'upcoming' : 'live',
          liveAllowed: false,
          seekAllowed: false,
        ),
        choices: const <PlaybackEdition>[],
      ),
    ];
  }
}

Future<void> _openManualServers(WidgetTester tester, {String? episode}) async {
  final s = tester.element(find.byType(Scaffold).last).l10n;
  if (episode != null) {
    final row = find.widgetWithText(ListTile, episode);
    final btn = find.descendant(
      of: row,
      matching: find.byIcon(Icons.dns_outlined),
    );
    if (btn.evaluate().isNotEmpty) {
      await tester.ensureVisible(btn.first);
      await tester.tap(btn.first);
      await tester.pumpAndSettle();
      return;
    }
  }
  final iconBtns = find.byIcon(Icons.dns_outlined);
  if (iconBtns.evaluate().isNotEmpty) {
    await tester.ensureVisible(iconBtns.first);
    await tester.tap(iconBtns.first);
    await tester.pumpAndSettle();
    return;
  }
  final tile = find.widgetWithText(ExpansionTile, s.sources);
  if (tile.evaluate().isNotEmpty) {
    await tester.ensureVisible(tile.first);
    await tester.tap(tile.first);
    await tester.pumpAndSettle();
  }
}

void main() {
  testWidgets('inline episodes stay on Details and require a catalog tap', (
    tester,
  ) async {
    final media = _CatalogMedia();
    await _mountCatalog(tester, media, inline: true);
    final details = tester.element(find.byType(SourceVideoAction));
    final route = ModalRoute.of(details);
    expect(media.catalogs, 0);
    await tester.tap(find.text(details.l10n.videoLoadEpisodes));
    await tester.pumpAndSettle();
    expect(route!.isCurrent, isTrue);
    expect(find.byType(Scaffold), findsOneWidget);
    expect(find.text('First'), findsOneWidget);
    expect(find.text('Second'), findsOneWidget);
    expect(media.catalogs, 1);
    expect(media.lookups, 0);
    await _openManualServers(tester, episode: 'First');
    await tester.tap(find.text('Studio').first);
    await tester.pumpAndSettle();
    expect(media.requestedServers, ['one-a']);
    expect(find.text('SD'), findsOneWidget);
    expect(find.text('Other'), findsOneWidget);
    expect(route.isCurrent, isTrue);
    expect(media.attempts, isEmpty);
  });

  testWidgets('inline local choices show immediately, before any playback', (
    tester,
  ) async {
    final media = _Media();
    await _mountCatalog(tester, media, inline: true);
    await _openManualServers(tester);
    expect(find.text('Studio'), findsOneWidget);
    expect(media.lookups, 0);
    expect(media.attempts, isEmpty);
    expect(find.byType(Scaffold), findsOneWidget);
  });

  testWidgets(
    'Details gives repeated and unnamed caption slots distinct labels',
    (tester) async {
      final media = _FilmServers([
        _option('film', 'Cinema', subtitles: ['es', '', 'es']),
      ]);
      await _mountCatalog(tester, media, inline: true);
      final s = tester.element(find.byType(SourceVideoAction)).l10n;
      await tester.tap(find.text(s.videoLoadEpisodes));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip(s.videoCaptions));
      await tester.pumpAndSettle();
      expect(
        find.text(s.offlineTrackLabel(s.formatNumber(1), 'es')),
        findsOneWidget,
      );
      expect(
        find.text(s.offlineCaptionTrack(s.formatNumber(2))),
        findsOneWidget,
      );
      final third = s.offlineTrackLabel(s.formatNumber(3), 'es');
      await tester.tap(find.text(third));
      await tester.pumpAndSettle();
      expect(find.text(s.videoSubtitleList(third)), findsOneWidget);
      expect(media.attempts, isEmpty);
      expect(media.requestedServers, isEmpty);
    },
  );

  testWidgets(
    'one tap tries different servers before more copies and stops on denial',
    (tester) async {
      final media = _FilmServers([
        _option('a', 'Film HD', host: 'one.example.test'),
        _option('b', 'Film SD', host: 'one.example.test'),
        _option('c', 'Film HQ', host: 'two.example.test'),
        _option(
          'd',
          'Unresolved',
          deferred: true,
          host: 'resolver.example.test',
        ),
        _option('e', 'Expired', expiresAt: DateTime(2000)),
      ]);
      await _mountCatalog(tester, media);
      final s = tester.element(find.byType(SourceVideoAction)).l10n;
      Future<void> tap(Finder target) async {
        await tester.ensureVisible(target);
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await tap(find.text(s.videoServers));
      expect(media.attempts, isEmpty);
      await _openManualServers(tester);
      await tap(find.text(s.videoPlayWithBackups));
      expect(find.byType(AlertDialog), findsNothing);
      // The first lease expires. The second refuses permission. No further
      // stream or unapproved resolver should be contacted.
      expect(media.attempts, ['Film HD', 'Film HQ']);
      expect(media.attemptedIds, ['a', 'c']);
      expect(find.text(s.videoPermission), findsOneWidget);
      expect(media.requestedServers, isEmpty);
    },
  );

  testWidgets(
    'an expired first server preserves caption Off and a later choice on reopen',
    (tester) async {
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      final messenger = tester.binding.defaultBinaryMessenger;
      final path = Completer<String?>();
      messenger.setMockMethodCallHandler(channel, (_) => path.future);
      addTearDown(() {
        path.complete(null);
        messenger.setMockMethodCallHandler(channel, null);
      });
      final media = _CaptionBackups();
      await _mountCatalog(tester, media, inline: true);
      final s = tester.element(find.byType(SourceVideoAction)).l10n;
      Future<void> tap(Finder target) async {
        await tester.ensureVisible(target);
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await tap(find.text(s.videoLoadEpisodes));
      for (final (name, index) in [(s.off, -1), ('es', 0)]) {
        await tap(find.byTooltip(s.videoCaptions).first);
        await tap(find.text(name).last);
        final start = find.text(s.videoPlayWithBackups);
        await tester.ensureVisible(start);
        await tester.tap(start);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        final player = find.byType(VideoPlayerPage);
        final page = tester.widget<VideoPlayerPage>(player);
        expect(page.edition?.id, 'other');
        expect(page.initialTrack, index);
        Navigator.of(tester.element(player)).pop();
        await tester.pumpAndSettle();
      }
      expect(media.attemptedIds, ['first', 'other', 'first', 'other']);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test('caption slots are local to their edition and ambiguous replacements stay off', () {
    int? remap(List<String> from, List<String> to) {
      final edition = _option('other', 'Other', subtitles: to);
      return VideoPlayerPage.source(
        initialTrack: 0,
        initialTrackLabels: from,
        title: 'Film',
        edition: edition,
        editions: [edition],
        lease: PlaybackLease('synthetic-lease', () async {}),
        switchEdition: null,
        previewEdition: null,
      ).initialTrack;
    }

    expect(remap(['en_US', 'es'], ['fr', 'EN-us']), 1);
    expect(remap(['es'], ['es-MX', 'es-ES']), -1);
    expect(remap(['es'], ['ES', 'es']), -1);
    expect(remap(['es', 'ES'], ['es']), -1);
    expect(remap(['es'], []), -1);
  });

  testWidgets('one usable choice keeps single-tap playback', (tester) async {
    final media = _FilmServers([
      _option('a', 'Film HD'),
      _option('a', 'Film HD'),
      _option('b', 'Lookup only', deferred: true),
      _option('c', 'Expired', expiresAt: DateTime(2000)),
    ]);
    await _mountCatalog(tester, media);
    final s = tester.element(find.byType(SourceVideoAction)).l10n;
    await tester.tap(find.text(s.videoServers));
    await tester.pumpAndSettle();
    expect(find.text(s.videoPlayWithBackups), findsNothing);
  });

  testWidgets('one server review keeps partial results on one episode', (
    tester,
  ) async {
    final media = _RecoveryMedia()..partial = true;
    await _mountCatalog(tester, media);
    final s = tester.element(find.byType(SourceVideoAction)).l10n;
    Future<void> tap(Finder target) async {
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    await tap(find.text(s.videoServers));
    await _openManualServers(tester, episode: 'First');
    await tap(find.text(s.videoTryServers));
    expect(find.byType(AlertDialog), findsNothing);
    expect(media.requestedServers, ['a', 'b']);
    expect(find.text('Studio HD'), findsOneWidget);
    expect(find.text('Early SD'), findsOneWidget);
    expect(find.text(s.downloadNetwork), findsOneWidget);
    media.partial = false;
    await tap(find.text(s.retry));
    expect(media.requestedServers, ['a', 'b', 'b']);
    expect(find.text('Studio HD'), findsOneWidget);
    expect(find.text('Other HD'), findsOneWidget);
    expect(find.text('Early SD'), findsNothing);
    expect(media.attempts, isEmpty);
  });

  testWidgets('film group is bounded and follows trusted extractor hops', (
    tester,
  ) async {
    final media = _FilmServers([
      _option('hidden', 'Hidden', deferred: true, host: ''),
      _option('expired', 'Expired', deferred: true, expiresAt: DateTime(2000)),
      for (final id in ['miss', 'extra', 'delegate', 'ok', 'last', 'sixth'])
        _option(id, id, deferred: true, host: '$id.example.test'),
    ]);
    await _mountCatalog(tester, media);
    final s = tester.element(find.byType(SourceVideoAction)).l10n;
    await tester.tap(find.text(s.videoServers));
    await tester.pumpAndSettle();
    await _openManualServers(tester);
    await tester.tap(find.text(s.videoTryServers));
    await tester.pumpAndSettle();
    // Only the first page of five servers is searched. A plan naming a
    // second destination and an extractor hand-off are both followed.
    expect(media.planned, ['miss', 'extra', 'delegate', 'ok', 'last']);
    expect(
      media.requestedServers,
      unorderedEquals(['miss', 'extra', 'delegate', 'extractor', 'ok', 'last']),
    );
    expect(find.byType(AlertDialog), findsNothing);
    for (final label in ['extra HD', 'delegate HD', 'ok HD', 'last HD']) {
      expect(find.text(label), findsOneWidget);
    }
    expect(find.text(s.videoReviewServer), findsNothing);
    expect(find.text(s.videoNoStream), findsOneWidget);
    expect(media.attempts, isEmpty);
  });

  testWidgets('later groups probe only the visible page directly', (
    tester,
  ) async {
    final media = _FilmServers([
      for (var n = 1; n <= 11; n++)
        _option(
          'lookup-$n',
          'Service $n',
          deferred: true,
          host: 'r$n.example.test',
        ),
    ]);
    await _mountCatalog(tester, media);
    final s = tester.element(find.byType(SourceVideoAction)).l10n;
    Future<void> tap(Finder target) async {
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    await tap(find.text(s.videoServers));
    await _openManualServers(tester);
    await tap(find.byTooltip(s.listeningNextGroup));
    await tap(find.byTooltip(s.listeningNextGroup));
    await tap(find.text(s.videoTryServers));
    expect(find.byType(AlertDialog), findsNothing);
    expect(media.requestedServers, ['lookup-11']);
    expect(find.text('Service 11 HD'), findsOneWidget);
    expect(media.attempts, isEmpty);
  });

  testWidgets('five failed lookups leave the rest available without retries', (
    tester,
  ) async {
    final media = _FilmServers([
      for (var n = 1; n <= 5; n++)
        _option('miss-$n', 'Provider $n', deferred: true),
      _option('sixth', 'Another', deferred: true, host: 'next.example.test'),
    ]);
    await _mountCatalog(tester, media);
    final s = tester.element(find.byType(SourceVideoAction)).l10n;
    Future<void> resolve() async {
      await tester.tap(find.text(s.videoTryServers));
      await tester.pumpAndSettle();
    }

    await tester.tap(find.text(s.videoServers));
    await tester.pumpAndSettle();
    await _openManualServers(tester);
    await resolve();
    expect(media.requestedServers, [for (var n = 1; n <= 5; n++) 'miss-$n']);
    expect(find.text(s.retry), findsNWidgets(5));
    await resolve();
    expect(media.requestedServers, [
      for (var n = 1; n <= 5; n++) 'miss-$n',
      'sixth',
    ]);
    expect(find.text('Another HD'), findsOneWidget);
    expect(find.text(s.videoTryServers), findsNothing);
    final retry = find.descendant(
      of: find.widgetWithText(ListTile, 'Provider 1'),
      matching: find.text(s.retry),
    );
    await tester.ensureVisible(retry);
    await tester.pumpAndSettle();
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(media.requestedServers, hasLength(7));
    expect(media.requestedServers.last, 'miss-1');
    expect(find.text('Another HD'), findsOneWidget);
    expect(media.attempts, isEmpty);
  });

  testWidgets('numbered direct mirrors play only the selected group', (
    tester,
  ) async {
    const title = '1080p · 900 MB';
    final media = _FilmServers([
      for (var n = 1; n <= 7; n++) _option('mirror-$n', title),
    ]);
    await _mountCatalog(tester, media);
    final s = tester.element(find.byType(SourceVideoAction)).l10n;
    await tester.tap(find.text(s.videoServers));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(s.listeningNextGroup));
    await tester.pumpAndSettle();
    expect(media.attempts, isEmpty);
    for (final number in [6, 7]) {
      expect(
        find.text(s.readerOptionValue(s.formatNumber(number), title)),
        findsOneWidget,
      );
    }
    await tester.tap(find.text(s.videoPlayWithBackups));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(media.attemptedIds, ['mirror-6', 'mirror-7']);
    expect(media.planned, isEmpty);
  });

  testWidgets('History locates the exact episode only after catalog approval', (
    tester,
  ) async {
    final media = _LongSeries();
    var matches = 0;
    await _mountCatalog(
      tester,
      media,
      historyEpisode: (keys) async {
        matches++;
        expect(keys, hasLength(600));
        return keys.indexOf('chapter-570');
      },
    );
    final s = tester.element(find.byType(SourceVideoAction)).l10n;
    expect(matches, 0);
    await tester.tap(find.text(s.videoServers));
    await tester.pumpAndSettle();
    expect(matches, 1);
    expect(find.widgetWithText(ListTile, 'Chapter 570'), findsOneWidget);
    await _openManualServers(tester, episode: 'Chapter 570');
    expect(find.text('Provider 570-1'), findsOneWidget);
    expect(media.planned, isEmpty);
    expect(media.attemptedIds, isEmpty);
    expect(find.byType(VideoPlayerPage), findsNothing);
  });

  testWidgets('offscreen episodes never join a filtered server review', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final media = _LongSeries();
    await _mountCatalog(tester, media);
    final s = tester.element(find.byType(SourceVideoAction)).l10n;
    await tester.tap(find.text(s.videoServers));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ListTile, 'Chapter 600'), findsNothing);
    await tester.enterText(find.byType(TextField), 'Chapter 600');
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ListTile, 'Chapter 600'), findsOneWidget);
    await _openManualServers(tester, episode: 'Chapter 600');
    await tester.tap(find.byTooltip(s.listeningNextGroup));
    await tester.pumpAndSettle();
    await tester.tap(find.text(s.videoTryServers));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(media.requestedServers, ['600-6', '600-7']);
    await tester.enterText(find.byType(TextField), 'Chapter 599');
    await tester.pumpAndSettle();
    expect(find.text('Provider 600-6 HD'), findsNothing);
    expect(find.widgetWithText(ListTile, 'Chapter 599'), findsOneWidget);
    expect(media.planned, ['600-6', '600-7']);
    expect(media.attempts, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('four destinations stream separately and cancel together', (
    tester,
  ) async {
    const ids = ['first', 'second', 'third', 'fourth', 'fifth'];
    final media = _FilmServers([
      for (final id in ids)
        _option(id, id, deferred: true, host: '$id.example.test'),
    ]);
    for (final id in ids) {
      media.paused[id] = Completer<void>();
    }
    await _mountCatalog(tester, media);
    final s = tester.element(find.byType(SourceVideoAction)).l10n;
    await tester.tap(find.text(s.videoServers));
    await tester.pumpAndSettle();
    await _openManualServers(tester);
    await tester.tap(find.text(s.videoTryServers));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(find.byType(AlertDialog), findsNothing);
    expect(media.requestedServers, ids.take(4));
    media.paused['second']!.complete();
    await tester.pump();
    await tester.pump();
    expect(find.text('second HD'), findsOneWidget);
    expect(media.requestedServers, ids);
    await tester.tap(find.byTooltip(s.cancel));
    for (final id in ['first', 'third', 'fourth', 'fifth']) {
      media.paused[id]!.complete();
    }
    await tester.pumpAndSettle();
    for (final id in ['first', 'third', 'fourth', 'fifth']) {
      expect(find.text('$id HD'), findsNothing);
    }
    expect(find.text('second HD'), findsOneWidget);
    expect(media.planned, ids);
    expect(media.attempts, isEmpty);
  });

  testWidgets('watch follows every extractor menu below a server', (
    tester,
  ) async {
    final media = _NestedMenus();
    await _mountCatalog(tester, media);
    final s = tester.element(find.byType(SourceVideoAction)).l10n;
    await tester.tap(find.text(s.videoServers));
    await tester.pumpAndSettle();
    final watch = find.text(s.videoWatch);
    await tester.ensureVisible(watch);
    await tester.pumpAndSettle();
    await tester.tap(watch);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    // All six children of the menu and the player behind the sixth one
    // are looked up, without any approval prompt.
    expect(find.byType(AlertDialog), findsNothing);
    expect(
      media.requestedServers,
      unorderedEquals([
        'menu',
        for (var n = 1; n <= 6; n++) 'mirror-$n',
        'deep',
      ]),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('denied origin is skipped without blocking another server', (
    tester,
  ) async {
    final media = _FilmServers([
      _option('denied', 'Closed', deferred: true),
      _option('second', 'Same site', deferred: true),
      _option('ok', 'Open', deferred: true, host: 'open.example.test'),
    ]);
    await _mountCatalog(tester, media);
    final s = tester.element(find.byType(SourceVideoAction)).l10n;
    await tester.tap(find.text(s.videoServers));
    await tester.pumpAndSettle();
    await _openManualServers(tester);
    await tester.tap(find.text(s.videoTryServers));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(media.requestedServers, ['denied', 'ok']);
    expect(find.text('Same site'), findsOneWidget);
    expect(find.text('Open HD'), findsOneWidget);
    expect(find.text(s.videoPermission), findsOneWidget);
    expect(find.textContaining('private'), findsNothing);
    expect(find.text(s.videoTryServers), findsNothing);
    expect(media.attempts, isEmpty);
  });

  testWidgets('a selected extractor keeps direct and other episode choices', (
    tester,
  ) async {
    final media = _FilmServers([
      _option('menu', 'Studio', deferred: true),
      _option('original', 'Original', deferred: true),
    ]);
    await _mountCatalog(tester, media);
    final s = tester.element(find.byType(SourceVideoAction)).l10n;
    Future<void> pick(String label) async {
      final target = find.text(label);
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    await pick(s.videoServers);
    await _openManualServers(tester);
    await pick('Studio');
    expect(media.requestedServers, ['menu']);
    expect(find.text('Direct SD'), findsOneWidget);
    expect(find.text(s.videoTryServers), findsNothing);
    await pick('North');
    expect(find.text(s.videoPermission), findsOneWidget);
    await pick('South');
    expect(media.requestedServers, ['menu', 'denied', 'south']);
    expect(find.text('South HD'), findsOneWidget);
    expect(find.text('Direct SD'), findsOneWidget);
    expect(find.text('North'), findsOneWidget);
    expect(find.text('Original'), findsOneWidget);
    expect(media.attempts, isEmpty);
  });

  testWidgets('denying a partial parent retry retires only its child choices', (
    tester,
  ) async {
    final media = _NestedRetry();
    await _mountCatalog(tester, media);
    final s = tester.element(find.byType(SourceVideoAction)).l10n;
    Future<void> choose(String label) async {
      final row = find.text(label);
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      await tester.tap(row);
      await tester.pumpAndSettle();
    }

    await choose(s.videoServers);
    await _openManualServers(tester);
    await choose('Studio');
    await choose('Mirror');
    expect(find.text('Mirror HD'), findsOneWidget);
    await choose(s.retry);
    expect(find.text(s.videoPermission), findsOneWidget);
    expect(find.text('Mirror HD'), findsNothing);
    await choose('Studio');
    expect(find.text('Original'), findsOneWidget);
    expect(find.text('Mirror HD'), findsNothing);
    expect(media.requestedServers, ['menu', 'child', 'menu', 'menu']);
    await choose('Mirror');
    expect(find.text('Mirror HD'), findsOneWidget);
    expect(media.requestedServers.last, 'child');
    expect(media.attempts, isEmpty);
  });

  testWidgets('duplicate server rows produce one lookup and one quality', (
    tester,
  ) async {
    final first = _option('first', 'First', deferred: true);
    final media = _FilmServers([
      first,
      first,
      _option('second', 'Second', deferred: true),
    ]);
    await _mountCatalog(tester, media);
    final s = tester.element(find.byType(SourceVideoAction)).l10n;
    await tester.tap(find.text(s.videoServers));
    await tester.pumpAndSettle();
    await _openManualServers(tester);
    await tester.tap(find.text(s.videoTryServers));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(media.requestedServers, ['first', 'second']);
    expect(find.text('First HD'), findsOneWidget);
    expect(find.text('Second HD'), findsOneWidget);
    expect(media.attempts, isEmpty);
  });

  testWidgets('cancelling a server group stops later lookups and updates', (
    tester,
  ) async {
    final gate = Completer<void>();
    final media = _RecoveryMedia()..latePage = gate;
    await _mountCatalog(tester, media);
    final s = tester.element(find.byType(SourceVideoAction)).l10n;
    await tester.tap(find.text(s.videoServers));
    await tester.pumpAndSettle();
    await _openManualServers(tester, episode: 'First');
    await tester.tap(find.text(s.videoTryServers));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text(s.videoServerProgress(1, 2)), findsOneWidget);
    expect(find.text('Studio HD'), findsOneWidget);
    expect(media.requestedServers, ['a']);
    await tester.tap(find.byTooltip(s.cancel));
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('Studio HD'), findsOneWidget);
    expect(find.text('Other'), findsOneWidget);
    expect(find.text('Late'), findsNothing);
    expect(media.requestedServers, ['a']);
    expect(media.attempts, isEmpty);
  });

  testWidgets(
    'partial server retries cannot replace another episode or server',
    (tester) async {
      final media = _RecoveryMedia()..partial = true;
      await _mountCatalog(tester, media);
      final s = tester.element(find.byType(SourceVideoAction)).l10n;
      Future<void> tap(String title) async {
        await tester.ensureVisible(find.text(title));
        await tester.pumpAndSettle();
        await tester.tap(find.text(title));
        await tester.pumpAndSettle();
      }

      await tap(s.videoServers);
      await _openManualServers(tester, episode: 'First');
      await tap('Studio');
      await tap('Other');
      expect(find.text('Studio HD'), findsOneWidget);
      expect(find.text('Early SD'), findsOneWidget);
      expect(find.text(s.downloadNetwork), findsOneWidget);
      expect(find.textContaining('private'), findsNothing);
      media.partial = false;
      await tap(s.retry);
      expect(find.text('Studio HD'), findsOneWidget);
      expect(find.text('Early SD'), findsNothing);
      expect(find.text('Other HD'), findsOneWidget);
      await _openManualServers(tester, episode: 'Second');
      expect(find.text('Later'), findsOneWidget);
      expect(find.text('Studio HD'), findsOneWidget);
      expect(media.requestedServers, ['a', 'b', 'b']);
      expect(media.catalogs, 1);
      expect(media.attempts, isEmpty);
    },
  );

  testWidgets('an empty retry retires only the previous server page', (
    tester,
  ) async {
    final media = _RecoveryMedia()..partial = true;
    await _mountCatalog(tester, media);
    final s = tester.element(find.byType(SourceVideoAction)).l10n;
    Future<void> pick(String label) async {
      final tile = find.text(label);
      await tester.ensureVisible(tile);
      await tester.pumpAndSettle();
      await tester.tap(tile);
      await tester.pumpAndSettle();
    }

    await pick(s.videoServers);
    await _openManualServers(tester, episode: 'First');
    await pick('Studio');
    await pick('Other');
    expect(find.text('Early SD'), findsOneWidget);
    media.emptyLookup = true;
    await pick(s.retry);
    expect(find.text('Early SD'), findsNothing);
    expect(find.text('Studio HD'), findsOneWidget);
    expect(media.requestedServers, ['a', 'b', 'b']);
    expect(media.attempts, isEmpty);
  });

  testWidgets(
    'a failed stream setup releases the picker for a different server',
    (tester) async {
      final media = _RecoveryMedia()..failBeforeStream = true;
      await _mountCatalog(tester, media);
      final s = tester.element(find.byType(SourceVideoAction)).l10n;
      await tester.tap(find.text(s.videoServers));
      await tester.pumpAndSettle();
      await _openManualServers(tester, episode: 'First');
      await tester.tap(find.text('Studio'));
      await tester.pumpAndSettle();
      expect(find.text(s.videoBusy), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      media.failBeforeStream = false;
      await tester.tap(find.text('Other'));
      await tester.pumpAndSettle();
      expect(find.text('Other HD'), findsOneWidget);
      expect(media.requestedServers, ['b']);
      expect(media.attempts, isEmpty);
    },
  );

  testWidgets(
    'expired resolution retries its own server before a catalog refresh',
    (tester) async {
      final media = _RecoveryMedia();
      await _mountCatalog(tester, media);
      final s = tester.element(find.byType(SourceVideoAction)).l10n;
      Future<void> tap(String title) async {
        await tester.ensureVisible(find.text(title));
        await tester.tap(find.text(title));
        await tester.pumpAndSettle();
      }

      await tap(s.videoServers);
      await _openManualServers(tester, episode: 'First');
      await tap('Other');
      await tap('Studio');
      await tap('Studio HD');
      expect(media.attempts, ['Studio HD']);
      expect(find.text(s.videoExpired), findsOneWidget);
      expect(find.text('Other HD'), findsOneWidget);
      expect(media.requestedServers, ['b', 'a']);
      media.catalogExpired = true;
      await tap(s.videoReload);
      expect(media.catalogs, 1);
      expect(media.requestedServers, ['b', 'a', 'a']);
      expect(find.text('Other HD'), findsOneWidget);
      expect(media.attempts, ['Studio HD']);
      await tap(s.videoLoadEpisodes);
      expect(media.catalogs, 2);
      await _openManualServers(tester, episode: 'First');
      expect(find.text('Studio'), findsOneWidget);
      expect(find.text('Other'), findsOneWidget);
      expect(media.requestedServers, ['b', 'a', 'a']);
      expect(media.attempts, ['Studio HD']);
    },
  );

  testWidgets('a late page cannot undo a switch to a different provider', (
    tester,
  ) async {
    final gate = Completer<void>();
    final media = _RecoveryMedia()..latePage = gate;
    await _mountCatalog(tester, media);
    final s = tester.element(find.byType(SourceVideoAction)).l10n;
    await tester.tap(find.text(s.videoServers));
    await tester.pumpAndSettle();
    await _openManualServers(tester, episode: 'First');
    await tester.tap(find.text('Studio'));
    await tester.pump();
    await tester.pump();
    expect(find.text('Studio HD'), findsOneWidget);
    await tester.tap(find.text('Other'));
    await tester.pumpAndSettle();
    expect(find.text('Other HD'), findsOneWidget);
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('Late'), findsNothing);
    expect(find.text('Studio HD'), findsOneWidget);
    expect(find.text('Other HD'), findsOneWidget);
    expect(media.requestedServers, ['a', 'b']);
    expect(media.attempts, isEmpty);
  });

  testWidgets(
    'the player offers another server or a fresh episode list only on a tap',
    (tester) async {
      final lifecycle = tester.binding.handleAppLifecycleStateChanged;
      lifecycle(AppLifecycleState.resumed);
      addTearDown(() => lifecycle(AppLifecycleState.resumed));
      await tester.binding.setSurfaceSize(const Size(320, 720));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      var loads = 0, switches = 0, refreshes = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                child: Text(context.l10n.videoServers),
                onPressed: () => Navigator.of(context).push<void>(
                  MaterialPageRoute(
                    builder: (_) => Scaffold(
                      body: PlayerServerPicker(
                        selectedId: 'hd',
                        backup: false,
                        serverHost: 'resolver.example.test',
                        onSwitch: () => switches++,
                        onRefreshEpisodes: () => refreshes++,
                        load: (_) async* {
                          loads++;
                          throw const PlaybackFailure(
                            PlaybackIssue.expired,
                            'private',
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final s = tester.element(find.byType(TextButton)).l10n;
      Future<void> tap(String title) async {
        await tester.tap(find.text(title));
        await tester.pumpAndSettle();
      }

      await tap(s.videoServers);
      expect(find.text(s.videoExpired), findsOneWidget);
      expect(find.textContaining('private'), findsNothing);
      expect((loads, switches, refreshes), (1, 0, 0));
      final stale = tester
          .widget<TextButton>(
            find.widgetWithText(TextButton, s.videoLoadEpisodes),
          )
          .onPressed!;
      await tap(s.playerSwitch);
      expect((loads, switches, refreshes), (1, 1, 0));
      stale();
      await tester.pumpAndSettle();
      expect(refreshes, 0);
      await tap(s.videoServers);
      final interrupted = tester
          .widget<TextButton>(
            find.widgetWithText(TextButton, s.videoLoadEpisodes),
          )
          .onPressed!;
      lifecycle(AppLifecycleState.inactive);
      lifecycle(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      interrupted();
      await tester.pumpAndSettle();
      expect(refreshes, 0);
      await tester.tap(find.byTooltip(s.close));
      await tester.pumpAndSettle();
      await tap(s.videoServers);
      await tap(s.videoLoadEpisodes);
      expect((loads, switches, refreshes), (3, 1, 1));
    },
  );

  testWidgets('selecting a server and playing a result are separate taps', (
    tester,
  ) async {
    final media = _CatalogMedia();
    await _mountCatalog(tester, media);
    final s = tester.element(find.byType(SourceVideoAction)).l10n;
    expect(media.catalogs, 0);
    await tester.tap(find.text(s.videoServers));
    await tester.pumpAndSettle();
    expect(media.catalogs, 1);
    expect(media.settingsReads, 0);
    expect(media.lookups, 0);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text(s.videoLoadEpisodes), findsNothing);
    await _openManualServers(tester, episode: 'First');
    expect(find.text('resolver.example.test'), findsOneWidget);
    expect(find.textContaining('Studio'), findsOneWidget);
    await tester.tap(find.text('Studio'));
    await tester.pumpAndSettle();
    expect(media.lookups, 1);
    expect(media.attempts, isEmpty);
    expect(find.text('stream.example.test'), findsOneWidget);
    expect(find.text('Other'), findsOneWidget);
    await tester.tap(find.text('SD'));
    await tester.pumpAndSettle();
    expect(media.attempts, ['SD']);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('Studio'), findsOneWidget);
    expect(find.text('Other'), findsOneWidget);
  });

  testWidgets('manual server plans keep host denials without a second prompt', (
    tester,
  ) async {
    final media = _CatalogMedia()
      ..lookupFailure = const PlaybackFailure(PlaybackIssue.permission, null);
    await _mountCatalog(tester, media);
    final s = tester.element(find.byType(SourceVideoAction)).l10n;
    await tester.tap(find.text(s.videoServers));
    await tester.pumpAndSettle();
    await _openManualServers(tester, episode: 'First');
    for (final (row, provider, origins) in [
      ('Studio', 'another.provider', ['https://resolver.example.test']),
      ('Studio', media.source.id, ['https://resolver.example.test.other.test']),
      (
        'Studio',
        media.source.id,
        ['https://resolver.example.test', 'https://extra.example.test'],
      ),
      ('Other', media.source.id, ['https://resolver.example.test']),
    ]) {
      media.lookupSource = provider;
      media.lookupOrigins = origins;
      await tester.ensureVisible(find.text(row));
      await tester.pumpAndSettle();
      await tester.tap(find.text(row));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text(s.videoPermission), findsWidgets);
      expect(find.text('SD'), findsNothing);
    }
    expect(media.requestedServers, ['one-a', 'one-a', 'one-a', 'one-b']);
    expect(media.attempts, isEmpty);
  });

  testWidgets('no manual lookup accepts a non-public or ambiguous origin', (
    tester,
  ) async {
    final media = _CatalogMedia();
    await _mountCatalog(tester, media);
    final s = tester.element(find.byType(SourceVideoAction)).l10n;
    await tester.tap(find.text(s.videoServers));
    await tester.pumpAndSettle();
    await _openManualServers(tester, episode: 'First');
    for (final origin in [
      'http://resolver.example.test',
      'https://127.0.0.1',
      'https://user@resolver.example.test',
      'https://resolver.example.test/path',
      'https://resolver.example.test?name=value',
    ]) {
      media.lookupOrigins = [origin];
      await tester.tap(find.text('Studio'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
    }
    expect(media.requestedServers, isEmpty);
    expect(media.attempts, isEmpty);
  });

  testWidgets('retry targets the failed server and keeps the other choices', (
    tester,
  ) async {
    final media = _CatalogMedia()..failLookup = true;
    await _mountCatalog(tester, media);
    final s = tester.element(find.byType(SourceVideoAction)).l10n;
    await tester.tap(find.text(s.videoServers));
    await tester.pumpAndSettle();
    await _openManualServers(tester, episode: 'First');
    await tester.tap(find.text('Studio'));
    await tester.pumpAndSettle();
    expect(find.text(s.videoBusy), findsOneWidget);
    expect(find.text('Other'), findsOneWidget);
    expect(media.lookups, 1);
    media.failLookup = false;
    await tester.tap(find.text(s.retry));
    await tester.pumpAndSettle();
    expect(media.catalogs, 1);
    expect(media.lookups, 2);
    expect(find.text('SD'), findsOneWidget);
    expect(find.text('Other'), findsOneWidget);
    expect(media.attempts, isEmpty);
  });

  testWidgets('a missing server route does not declare a title removed', (
    tester,
  ) async {
    final media = _CatalogMedia()
      ..lookupFailure = const PlaybackFailure(
        PlaybackIssue.unavailable,
        null,
        sourceIssue: SourceIssue.removed,
      );
    await _mountCatalog(tester, media);
    final s = tester.element(find.byType(SourceVideoAction)).l10n;
    await tester.tap(find.text(s.videoServers));
    await tester.pumpAndSettle();
    await _openManualServers(tester, episode: 'First');
    await tester.tap(find.text('Studio'));
    await tester.pumpAndSettle();
    expect(find.text(s.sourceRemoved), findsNothing);
    expect(find.text(s.sourceContentUnavailable), findsOneWidget);
    expect(find.text('Other'), findsOneWidget);
    expect(media.lookups, 1);
    expect(media.attempts, isEmpty);
  });

  testWidgets('lookup reasons and retries stay with the selected server', (
    tester,
  ) async {
    final media = _CatalogMedia()..emptyLookup = true;
    await _mountCatalog(tester, media);
    final s = tester.element(find.byType(SourceVideoAction)).l10n;
    Future<void> tap(String label) async {
      final target = find.text(label);
      await tester.ensureVisible(target);
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    // The second episode already has no choices. It must not supply the
    // empty-state message for the selected episode.
    Finder first(String label) => find.descendant(
      of: find.byKey(const ValueKey('one')),
      matching: find.text(label),
    );

    await tap(s.videoServers);
    await _openManualServers(tester, episode: 'First');
    await tap('Studio');
    expect(first(s.videoNoStream), findsOneWidget);
    expect(first(s.retry), findsOneWidget);
    final staleRetry = tester
        .widget<TextButton>(find.widgetWithText(TextButton, s.retry))
        .onPressed!;
    media.emptyLookup = false;
    const privateCause = 'https://debug.example.test/never-show';
    for (final (reason, label) in <(SourceIssue?, String)>[
      (SourceIssue.network, s.downloadNetwork),
      (SourceIssue.timeout, s.sourceTimeout),
      (SourceIssue.contentUnavailable, s.sourceContentUnavailable),
      (null, s.videoUnavailable),
      (SourceIssue.invalidResponse, s.sourceInvalidResponse),
    ]) {
      media.lookupFailure = PlaybackFailure(
        PlaybackIssue.unavailable,
        privateCause,
        sourceIssue: reason,
      );
      await tap(s.retry);
      expect(first(label), findsOneWidget);
      expect(first(s.videoNoStream), findsNothing);
      expect(first('Other'), findsOneWidget);
      expect(find.text(s.videoPartial), findsNothing);
      expect(find.textContaining('debug.example.test'), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
    }
    expect(find.text(s.retry), findsNothing);
    staleRetry();
    await tester.pumpAndSettle();
    expect(media.requestedServers, List.filled(6, 'one-a'));
    expect(media.catalogs, 1);
    expect(media.attempts, isEmpty);
    expect(first(s.sourceInvalidResponse), findsOneWidget);
  });

  testWidgets('a catalog outside the installation grant stays blocked', (
    tester,
  ) async {
    final media = _CatalogMedia()
      ..catalogOrigins = ['https://unreviewed.example.test'];
    await _mountCatalog(tester, media);
    final s = tester.element(find.byType(SourceVideoAction)).l10n;
    await tester.tap(find.text(s.videoServers));
    await tester.pumpAndSettle();
    expect(media.catalogs, 0);
    await tester.tap(find.text(s.videoLoadEpisodes));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text(s.sourcePermissionDenied), findsOneWidget);
    expect(media.catalogs, 0);
    expect(media.lookups, 0);
  });

  testWidgets('interruption and re-enabling cannot revive an old server tap', (
    tester,
  ) async {
    final media = _CatalogMedia();
    final registry = await _mountCatalog(tester, media);
    final s = tester.element(find.byType(SourceVideoAction)).l10n;
    await tester.tap(find.text(s.videoServers));
    await tester.pumpAndSettle();
    await _openManualServers(tester, episode: 'First');
    for (final disable in [false, true]) {
      final gate = media.waitForLookup = Completer<void>();
      await tester.tap(find.text('Studio'));
      await tester.pump();
      if (disable) {
        await registry.enable(media.source.id, false);
        await registry.enable(media.source.id, true);
      } else {
        final lifecycle = tester.binding.handleAppLifecycleStateChanged;
        lifecycle(AppLifecycleState.inactive);
        lifecycle(AppLifecycleState.resumed);
      }
      gate.complete();
      await tester.pumpAndSettle();
      expect(media.lookups, 0);
      expect(find.text('SD'), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
    }
    expect(media.catalogs, 1);
    expect(media.attempts, isEmpty);
    expect(find.text('Studio'), findsNothing);
  });

  testWidgets(
    'expired choices can be resolved again without replaying or losing other tracks',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.binding.setSurfaceSize(const Size(320, 760));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      // The browser test binding has no flutter/assets handler. The native
      // run below checks these exact controls against the bundled catalog.
      const spanish = {
        'video.watch': 'Ver vídeo',
        'video.servers': 'Opciones de reproducción',
        'video.expired':
            'Esta selección ha caducado. Actualiza la lista y vuelve a elegir.',
        'video.partial':
            'Algunas opciones de reproducción no están disponibles.',
        'video.permission':
            'La fuente ya no tiene permiso para reproducir este vídeo.',
        'refresh': 'Actualizar',
        'retry': 'Reintentar',
        'play': 'Reproducir',
      };
      if (kIsWeb) {
        final previous = AppStrings.testCatalogLoader;
        addTearDown(() => AppStrings.testCatalogLoader = previous);
        AppStrings.testCatalogLoader = (key) async {
          expect(key, 'assets/l10n/es.json');
          return jsonEncode(spanish);
        };
      }
      final media = _Media();
      await tester.pumpWidget(
        DownloadScope(
          downloads: _Downloads(SourceRegistry(media)),
          child: MaterialApp(
            locale: const Locale('es'),
            localizationsDelegates: AppStrings.delegates,
            supportedLocales: AppStrings.supportedLocales,
            home: Scaffold(
              body: SourceVideoAction.forSource(
                match: (
                  source: media.source,
                  book: (
                    title: 'Film',
                    author: '',
                    url: media.source.base.resolve('/film'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final s = tester.element(find.byType(SourceVideoAction)).l10n;
      expect(s.locale.languageCode, 'es');
      expect({
        'video.servers': s.videoServers,
        'video.watch': s.videoWatch,
        'video.expired': s.videoExpired,
        'video.partial': s.videoPartial,
        'video.permission': s.videoPermission,
        'refresh': s.refresh,
        'retry': s.retry,
        'play': s.play,
      }, spanish);
      Future<void> tap(String label) async {
        final target = find.text(label);
        await tester.ensureVisible(target);
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await tap(s.videoServers);
      expect(find.text(s.videoServers), findsOneWidget);
      expect(find.text(s.videoQuality), findsNothing);
      await _openManualServers(tester);
      await tap('Studio');
      await tap('HD 1');
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text(s.videoExpired), findsOneWidget);
      expect(find.text('HD 1'), findsNothing);
      expect(find.text('SD'), findsOneWidget);
      expect(find.byTooltip(s.refresh), findsNothing);
      expect(find.text(s.retry), findsOneWidget);
      await tap(s.retry);
      expect(find.byTooltip(s.refresh), findsOneWidget);
      expect(media.lookups, 1);
      expect(media.attempts, ['HD 1']);
      Focus.of(tester.element(find.text('Studio'))).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('HD 2'), findsOneWidget);
      expect(find.text('SD'), findsOneWidget);
      expect(media.lookups, 2);
      await tap('HD 2');
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text(s.videoPermission), findsOneWidget);
      expect(find.text(s.videoPartial), findsNothing);
      expect(media.attempts, ['HD 1', 'HD 2']);
      expect(find.byType(VideoPlayerPage), findsNothing);
    },
  );

  testWidgets('a guide boundary while hidden refreshes only on return', (
    tester,
  ) async {
    final lifecycle = tester.binding.handleAppLifecycleStateChanged;
    lifecycle(AppLifecycleState.resumed);
    addTearDown(() => lifecycle(AppLifecycleState.resumed));
    final media = _Guide();
    await tester.pumpWidget(
      DownloadScope(
        downloads: _Downloads(SourceRegistry(media)),
        child: MaterialApp(
          home: Scaffold(
            body: SourceVideoAction.forSource(
              match: (
                source: media.source,
                book: (
                  title: 'Schedule',
                  author: '',
                  url: media.source.base.resolve('/guide'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final s = tester.element(find.byType(SourceVideoAction)).l10n;
    await tester.tap(find.text(s.videoGuide));
    await tester.pumpAndSettle();
    expect(find.textContaining(s.videoUpcoming), findsOneWidget);
    lifecycle(AppLifecycleState.inactive);
    lifecycle(AppLifecycleState.hidden);
    await tester.pump(const Duration(minutes: 2));
    expect(media.reads, 1);
    lifecycle(AppLifecycleState.inactive);
    lifecycle(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(media.reads, 2);
    expect(find.textContaining(s.videoLive), findsOneWidget);
    expect(media.lookups, 0);
    expect(media.attempts, isEmpty);
  });

  testWidgets('an explicit empty retry clears partial choices in the player', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    var attempts = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PlayerServerPicker(
            selectedId: null,
            backup: false,
            load: (_) async* {
              if (++attempts == 1) {
                yield [_option('sd', 'SD')];
                throw const PlaybackFailure(PlaybackIssue.busy, null);
              }
              yield const <PlaybackEdition>[];
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final s = tester.element(find.byType(PlayerServerPicker)).l10n;
    expect(find.text('SD'), findsOneWidget);
    await tester.tap(find.byTooltip(s.retry));
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(find.text(s.videoNoStream), findsOneWidget);
    expect(find.text('SD'), findsNothing);
  });

  testWidgets('a later lookup error keeps usable tracks until access is lost', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    var attempts = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PlayerServerPicker(
            backup: false,
            selectedId: null,
            serverHost: 'resolver.example.test',
            load: (_) async* {
              if (++attempts == 1) {
                yield [_option('sd', 'SD')];
                throw const PlaybackFailure(
                  PlaybackIssue.unavailable,
                  'private resolver failure',
                  sourceIssue: SourceIssue.timeout,
                );
              }
              throw const PlaybackFailure(
                PlaybackIssue.permission,
                'private permission failure',
                sourceIssue: SourceIssue.permissionDenied,
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final s = tester.element(find.byType(PlayerServerPicker)).l10n;
    expect(find.text('SD'), findsOneWidget);
    expect(find.text(s.sourceTimeout), findsOneWidget);
    expect(find.text(s.videoPartial), findsNothing);
    expect(find.textContaining('private'), findsNothing);
    await tester.tap(find.byTooltip(s.retry));
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(find.text(s.sourcePermissionDenied), findsOneWidget);
    expect(find.text('SD'), findsNothing);
    expect(find.byTooltip(s.retry), findsNothing);
    expect(find.textContaining('private'), findsNothing);
  });

  testWidgets(
    'a busy server keeps track choices until an explicit retry loses permission',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final playing = _option('hd', 'HD');
      var attempts = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PlayerServerPicker(
              backup: false,
              selectedId: playing.id,
              playing: playing,
              load: (_) async* {
                if (++attempts == 1) {
                  yield [playing, _option('sd', 'SD')];
                  throw const PlaybackFailure(PlaybackIssue.busy, null);
                }
                throw const PlaybackFailure(PlaybackIssue.permission, null);
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final s = tester.element(find.byType(PlayerServerPicker)).l10n;
      expect(find.text(s.videoBusy), findsOneWidget);
      ListTile tile(String label) =>
          tester.widget<ListTile>(find.widgetWithText(ListTile, label));
      expect(tile('HD').selected, isTrue);
      expect(tile('HD').enabled, isFalse);
      expect(tile('SD').enabled, isTrue);
      expect(attempts, 1);
      await tester.tap(find.byTooltip(s.retry));
      await tester.pumpAndSettle();
      expect(attempts, 2);
      expect(find.text(s.videoPermission), findsOneWidget);
      expect(find.byType(PlayerEditionPicker), findsNothing);
      expect(find.byTooltip(s.retry), findsNothing);
      expect(find.byTooltip(s.close), findsOneWidget);
    },
  );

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
    'decoder reads can time out or detach before the native send returns',
    (tester) async {
      final controls = VideoControls();
      addTearDown(controls.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: VideoSurface(
            address: null,
            controls: controls,
            onItem: () {},
            onSeek: (_) {},
            onFailedStream: () => fail('Unexpected stream failure'),
            onUnavailable: () {},
          ),
        ),
      );
      final decoder = tester.widget<PlatformVideoSurface>(
        find.byType(PlatformVideoSurface),
      );
      final send = Completer<void>();
      final requests = <int>[];
      decoder.onReady((raw) async {
        final message = jsonDecode(raw) as Map<String, dynamic>;
        if (message['action'] != 'embedded') return;
        final value = message['value'] as Map<String, dynamic>;
        requests.add(value['id'] as int);
        await send.future;
      });

      List<String>? names;
      unawaited(controls.trackNames().then<void>((value) => names = value));
      await tester.pump(const Duration(seconds: 1));
      expect(names, isEmpty);

      final latest = controls.playbackWindow();
      decoder.onText('${requests.first}:[90,100]');
      decoder.onText('${requests.first}:end');
      decoder.onText('${requests.last}:[40,100]');
      decoder.onText('${requests.last}:end');
      expect(await latest, (positionMs: 40, durationMs: 100));

      // Filtering a broken slot would move English onto decoder slot zero.
      final invalidNames = controls.trackNames();
      decoder.onText('${requests.last}:[null,"English"]');
      decoder.onText('${requests.last}:end');
      expect(await invalidNames, isEmpty);

      List<String>? cues;
      unawaited(controls.embedded(0).then<void>((value) => cues = value));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(cues, isEmpty);
      send.completeError(StateError('late transport error'));
      await tester.pump();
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

    await tap(s.videoAutoCaptions);
    await tap(s.languageName('es'));
    expect(reading.captionLanguage, 'es');
    expect(
      captions.preferredTrack(tester.element(find.byType(SubtitlePanel)), [
        'en',
        'es-MX',
      ]),
      1,
    );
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
    expect(reopened.captionLanguage, 'es');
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
    final slots = <int>[];
    final player = decoder();
    player.onReady((raw) async {
      await send(raw);
      final message = jsonDecode(raw) as Map<String, dynamic>;
      if (message['action'] != 'embedded') return;
      final value = message['value'] as Map<String, dynamic>;
      final slot = value['slot'] as int;
      slots.add(slot);
      if (slot == -3) player.onText('${value['id']}:["en","es-MX"]');
      player.onText('${value['id']}:end');
    });
    player.onItem();
    await tester.pump();
    expect(styles, [chosen]);
    expect(slots, [-3, 1]);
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

  testWidgets(
    'captions clear the floating deck through rotation and fullscreen',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 660);
      tester.view.padding = const FakeViewPadding(bottom: 20);
      addTearDown(tester.view.reset);
      final controls = VideoControls();
      addTearDown(controls.dispose);
      final insets = <double>[];
      final surface = VideoSurface(
        address: 'http://127.0.0.1:1234/${'a' * 64}',
        flutterUi: true,
        controls: controls,
        onItem: () {},
        onSeek: (_) {},
        onFailedStream: () {},
        onUnavailable: () {},
      );
      Widget player(bool theater) => MaterialApp(
        localizationsDelegates: AppStrings.delegates,
        supportedLocales: AppStrings.supportedLocales,
        home: Scaffold(
          body: MxVideoPlayerShell(
            controls: controls,
            title: 'Episode',
            hasCaptions: true,
            theater: theater,
            onSubtitles: () {},
            onToggleTheater: () {},
            surface: surface,
          ),
        ),
      );
      await tester.pumpWidget(player(false));
      final decoder = tester.widget<PlatformVideoSurface>(
        find.byType(PlatformVideoSurface),
      );
      decoder.onReady((raw) async {
        final message = jsonDecode(raw) as Map<String, dynamic>;
        if (message['action'] == 'captionInset') {
          insets.add((message['value'] as num).toDouble());
        }
      });
      decoder.onText(
        'hud:${jsonEncode({
          'p': 65000,
          'd': 300000,
          'pl': true,
          'hm': true,
          'sr': true,
          'qs': [
            ['0', '360p'],
            ['1', '480p'],
          ],
          'cq': '1',
          'as': [
            ['0', 'English'],
            ['1', 'Español'],
          ],
          'ca': '0',
        })}',
      );
      await tester.pump();
      final s = tester.element(find.byType(MxVideoPlayerShell)).l10n;
      final portrait = insets.last;
      expect(portrait, greaterThan(0));
      expect(find.byTooltip(s.videoAudioTrack).hitTestable(), findsOneWidget);
      expect(find.text('480p').hitTestable(), findsOneWidget);
      expect(
        660 * (1 - portrait),
        lessThan(tester.getTopLeft(find.text('01:05')).dy),
      );
      tester.view.physicalSize = const Size(660, 320);
      await tester.pumpWidget(player(true));
      expect(insets.last, greaterThan(portrait));
      expect(
        320 * (1 - insets.last),
        lessThan(tester.getTopLeft(find.text('01:05')).dy),
      );
      expect(find.byTooltip(s.videoAudioTrack).hitTestable(), findsOneWidget);
      expect(find.text('480p').hitTestable(), findsOneWidget);
      expect(find.byTooltip(s.pause).hitTestable(), findsOneWidget);
      expect(
        tester.widget<PlatformVideoSurface>(find.byType(PlatformVideoSurface)),
        same(decoder),
      );
      await tester.pump(const Duration(seconds: 4));
      await tester.pump(const Duration(milliseconds: 300));
      expect(insets.last, 0);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'MX Player native Flutter UI renders overlay, lock, aspect-fit, speed sheet, gestures, and RTL cleanly',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      tester.view.physicalSize = const Size(360, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final controls = VideoControls();
      addTearDown(controls.dispose);
      final commands = <Map<String, dynamic>>[];

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('ar'),
          supportedLocales: AppStrings.supportedLocales,
          localizationsDelegates: AppStrings.delegates,
          home: Scaffold(
            backgroundColor: Colors.black,
            body: MxVideoPlayerShell(
              controls: controls,
              title: 'Episode 1',
              subtitle: '1080p · HLS',
              hasCaptions: true,
              hasOptions: true,
              onBack: () {},
              onSubtitles: () {},
              onOptions: () {},
              onToggleTheater: () {},
              surface: VideoSurface(
                address: 'http://127.0.0.1:1234/${'a' * 64}',
                flutterUi: true,
                passThroughPointers: true,
                controls: controls,
                onItem: () {},
                onSeek: (_) {},
                onFailedStream: () {},
                onUnavailable: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final surface = tester.widget<PlatformVideoSurface>(
        find.byType(PlatformVideoSurface),
      );
      surface.onReady((raw) async {
        commands.add(jsonDecode(raw) as Map<String, dynamic>);
      });
      surface.onText(
        'hud:${jsonEncode({
          'p': 65000,
          'd': 300000,
          'b': 150000,
          'pl': true,
          'bf': false,
          'en': false,
          'lk': true,
          'lv': false,
          'v': 80,
          'm': false,
          'r': 1.0,
          'sr': true,
          'q': '1080p',
          'qs': [
            ['', 'Auto'],
            ['0', '1080p'],
          ],
          'cq': '',
          'as': [
            ['0', 'Japanese'],
            ['1', 'English'],
          ],
          'ca': '0',
          'sk': 'intro',
          'ske': 90000,
          'er': false,
          'lf': 0,
          'li': 0,
          'ln': '',
          'hm': true,
        })}',
      );
      await tester.pump();

      final s = tester.element(find.byType(MxVideoPlayerShell)).l10n;
      expect(find.byType(MxVideoPlayerShell), findsOneWidget);
      expect(find.text('01:05'), findsOneWidget);
      expect(find.text('05:00'), findsOneWidget);
      expect(find.text('1.0×'), findsOneWidget);
      expect(find.text(s.listeningSkipIntro), findsOneWidget);

      // Center play/pause button sends toggle command.
      await tester.tap(find.byTooltip(s.pause));
      await tester.pump();
      expect(commands.any((c) => c['action'] == 'toggle'), isTrue);

      // Buffering HUD renders circular loading indicator.
      surface.onText(
        'hud:${jsonEncode({
          'p': 65000,
          'd': 300000,
          'b': 65000,
          'pl': false,
          'bf': true,
          'en': false,
          'lk': true,
          'lv': false,
          'v': 80,
          'm': false,
          'r': 1.0,
          'sr': true,
          'q': '1080p',
          'qs': [
            ['', 'Auto'],
            ['0', '1080p'],
          ],
          'cq': '',
          'as': [
            ['0', 'Japanese'],
            ['1', 'English'],
          ],
          'ca': '0',
          'sk': 'intro',
          'ske': 90000,
          'er': false,
          'lf': 0,
          'li': 0,
          'ln': '',
          'hm': true,
        })}',
      );
      await tester.pump();
      expect(
        find.descendant(
          of: find.byTooltip(s.play),
          matching: find.byType(CircularProgressIndicator),
        ),
        findsOneWidget,
      );

      // Restore playing non-buffering HUD.
      surface.onText(
        'hud:${jsonEncode({
          'p': 65000,
          'd': 300000,
          'b': 150000,
          'pl': true,
          'bf': false,
          'en': false,
          'lk': true,
          'lv': false,
          'v': 80,
          'm': false,
          'r': 1.0,
          'sr': true,
          'q': '1080p',
          'qs': [
            ['', 'Auto'],
            ['0', '1080p'],
          ],
          'cq': '',
          'as': [
            ['0', 'Japanese'],
            ['1', 'English'],
          ],
          'ca': '0',
          'sk': 'intro',
          'ske': 90000,
          'er': false,
          'lf': 0,
          'li': 0,
          'ln': '',
          'hm': true,
        })}',
      );
      await tester.pump();

      // Cycle MX aspect fit.
      await tester.tap(find.byTooltip(s.readingFlowFitPage));
      await tester.pump();
      expect(
        commands.any((c) => c['action'] == 'setFit' && c['value'] == 'cover'),
        isTrue,
      );

      // Open Flutter speed sheet and pick 1.5x.
      await tester.tap(find.text('1.0×'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.text('1.5×'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(
        commands.any((c) => c['action'] == 'setSpeed' && c['value'] == 1.5),
        isTrue,
      );

      // Tap skip intro floating pill.
      await tester.tap(find.text(s.listeningSkipIntro));
      await tester.pump();
      expect(
        commands.any((c) => c['action'] == 'seek' && c['value'] == 90000),
        isTrue,
      );

      // Vertical drag on right half adjusts volume.
      await tester.dragFrom(const Offset(300, 320), const Offset(0, -120));
      await tester.pump();
      expect(commands.any((c) => c['action'] == 'setVolume'), isTrue);

      // Lock and unlock screen controls.
      await tester.tap(find.byTooltip(s.chapterFilterLocked));
      await tester.pump();
      expect(find.text(s.unlockApp), findsOneWidget);
      await tester.tap(find.text(s.unlockApp));
      // Let the volume drag's double-tap tracker close its minimum interval.
      await tester.pump(kDoubleTapMinTime);

      // Confirm flutterUi HTML document hides HTML controls cleanly.
      final html = playerDocument(
        tester.element(find.byType(MxVideoPlayerShell)),
        'http://127.0.0.1:1234/${'a' * 64}',
        flutterUi: true,
      );
      expect(html, contains('class="flutter-ui"'));
      expect(html, contains('emitHud'));
      expect(html, contains("err.name === 'NotAllowedError'"));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'wide video player opens the docked subtitle side panel without a semantics assertion',
    (tester) async {
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      final messenger = tester.binding.defaultBinaryMessenger;
      final path = Completer<String?>();
      messenger.setMockMethodCallHandler(channel, (_) => path.future);
      addTearDown(() {
        if (!path.isCompleted) path.complete(null);
        messenger.setMockMethodCallHandler(channel, null);
      });
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final semantics = tester.ensureSemantics();
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      try {
        final edition = _option('sd', '480p', host: 'archive.org');
        await tester.pumpWidget(
          MaterialApp(
            home: VideoPlayerPage.source(
              title: 'Dune',
              edition: edition,
              editions: [edition],
              lease: PlaybackLease('synthetic-lease', () async {}),
              switchEdition: null,
              previewEdition: null,
            ),
          ),
        );

        final surface = tester.widget<PlatformVideoSurface>(
          find.byType(PlatformVideoSurface),
        );
        surface.onReady((_) async {});
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        final s = tester.element(find.byType(VideoPlayerPage)).l10n;
        await tester.tap(find.byTooltip(s.videoCaptions));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(tester.takeException(), isNull);
        expect(find.byType(SubtitlePanel), findsOneWidget);
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'local video player preserves its surface across picker-to-playback and opens captions',
    (tester) async {
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      final messenger = tester.binding.defaultBinaryMessenger;
      final path = Completer<String?>();
      messenger.setMockMethodCallHandler(channel, (_) => path.future);
      addTearDown(() {
        if (!path.isCompleted) path.complete(null);
        messenger.setMockMethodCallHandler(channel, null);
      });
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final semantics = tester.ensureSemantics();
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      try {
        final commands = <Map<String, dynamic>>[];
        await tester.pumpWidget(
          const MaterialApp(home: VideoPlayerPage.local()),
        );

        final surface = tester.widget<PlatformVideoSurface>(
          find.byType(PlatformVideoSurface),
        );
        surface.onReady((raw) async {
          commands.add(jsonDecode(raw) as Map<String, dynamic>);
        });
        surface.onItem();
        surface.onText(
          'hud:${jsonEncode({'p': 10000, 'd': 120000, 'b': 60000, 'pl': true, 'bf': false, 'en': false, 'lk': true, 'lv': false, 'v': 100, 'm': false, 'r': 1.0, 'sr': true, 'q': '480p', 'qs': const <Object>[], 'cq': '', 'as': const <Object>[], 'ca': '', 'sk': '', 'ske': 0, 'er': false, 'lf': 1, 'li': 0, 'ln': 'Dune.mp4', 'hm': true})}',
        );
        await tester.pump();

        final s = tester.element(find.byType(VideoPlayerPage)).l10n;
        await tester.tap(find.byTooltip(s.playerMute));
        await tester.pump();
        expect(
          commands.any((c) => c['action'] == 'setMuted' && c['value'] == true),
          isTrue,
        );

        await tester.tap(find.byTooltip(s.videoCaptions));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(tester.takeException(), isNull);
        expect(find.byType(SubtitlePanel), findsOneWidget);
      } finally {
        semantics.dispose();
      }
    },
  );
}
