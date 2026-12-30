import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/features/sources/domain/source_attachments.dart';
import 'package:omnira/features/sources/domain/source_video.dart';
import 'package:omnira/features/video/domain/subtitles.dart';
import 'package:omnira/features/video/presentation/subtitle_controls.dart';
import 'package:omnira/features/video/presentation/video_redirect.dart';
import 'package:omnira/features/video/presentation/video_surface.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _mirror = 'https://captions.example.test';
const _track = 'English (CC)';
const _local = [(startMs: 0, endMs: 1000, text: 'Local line')];
const _remote = [(startMs: 0, endMs: 1000, text: 'Source line')];

class _Decoder extends VideoControls {
  @override
  bool get ready => true;
  final installed = <List<SubtitleCue>>[];
  List<String> languages = const [];
  final slots = <int>[];
  Completer<List<String>>? pendingSlot;
  @override
  final ValueNotifier<int> trackChanges = ValueNotifier<int>(0);

  @override
  void dispose() {
    trackChanges.dispose();
    super.dispose();
  }

  @override
  Future<List<String>> trackNames({bool preferLanguage = false}) async =>
      preferLanguage ? languages : const [];

  @override
  Future<List<String>> embedded(int slot) async {
    slots.add(slot);
    if (pendingSlot case final pending?) return pending.future;
    return ['text'];
  }

  @override
  Future<void> append(
    List<SubtitleCue> cues, {
    bool first = true,
    bool last = true,
  }) async {
    if (last) installed.add(cues);
  }
}

class _Reader implements SubtitleReader {
  final attempts = <int>[];
  List<SubtitleCue>? result;
  int picks = 0;
  Completer<List<SubtitleCue>>? pending;
  bool providers = false;
  SubtitleOptions? refreshed;
  Completer<SubtitleOptions>? searching;
  int searches = 0;
  int cancelled = 0;
  final loaded = <String>[];
  static const _provider = (
    provider: true,
    id: 'service',
    title: 'subs.example.test',
    language: null,
    extractor: null,
    origins: ['https://subs.example.test'],
  );
  final _matches = <SubtitleOption>[
    for (final tag in ['es', 'en'])
      (
        provider: false,
        id: 'track-$tag',
        title: tag,
        language: tag,
        extractor: null,
        origins: _provider.origins,
      ),
  ];

  @override
  Future<List<SubtitleCue>> source(String ticket, int index) async {
    attempts.add(index);
    if (pending case final request?) return request.future;
    final rows = result;
    if (rows == null) throw StateError('private failure');
    return rows;
  }

  @override
  Future<List<SubtitleCue>> pick() async {
    picks++;
    return _local;
  }

  @override
  AttachmentRequest<SubtitleOptions> alternatives(String ticket) {
    if (!providers) fail('Unexpected provider search');
    final update = refreshed;
    if (searches > 0 && update != null) {
      return (result: Future.value(update), cancel: () async {});
    }
    return (
      result: Future.value((
        tracks: <SubtitleOption>[_provider, if (searches > 0) ..._matches],
        truncated: false,
      )),
      cancel: () async {},
    );
  }

  @override
  AttachmentRequest<SubtitleOptions> discover(
    String ticket,
    SubtitleOption provider, {
    required bool Function() approved,
  }) {
    expect(approved(), isTrue);
    expect(provider, _provider);
    searches++;
    return (
      result:
          searching?.future ??
          Future.value((tracks: _matches, truncated: false)),
      cancel: () async {
        cancelled++;
      },
    );
  }

  @override
  AttachmentRequest<List<SubtitleCue>> loadAlternative(
    String ticket,
    SubtitleOption choice, {
    required bool Function() approved,
  }) {
    expect(approved(), isTrue);
    expect(searches, 1);
    loaded.add(choice.id);
    return (result: Future.value(_remote), cancel: () async {});
  }

  @override
  Future<List<SubtitleCue>> embedded(List<String> chunks) async => _local;
  @override
  Future<Uint8List> storyboardFrame(String ticket, int positionMs) =>
      fail('Unexpected storyboard');
  @override
  Future<PlaybackTimeline> timeline(String ticket) =>
      fail('Unexpected timeline');
}

class _Session {
  final view = _Decoder();
  final reader = _Reader();
  final redirects = VideoRedirectReview();
  late final controls = SubtitleControls(view, reader);
  final decisions = <(String, bool)>[];
  String? pending;
  int lookups = 0;
  Completer<String?>? waiting;
  late final lease = PlaybackLease(
    'private-ticket',
    () async {},
    redirectOrigin: () async {
      lookups++;
      final response = waiting;
      return response == null ? pending : await response.future;
    },
    redirectDecision: (origin, {required approved}) async {
      expect(origin, pending);
      decisions.add((origin, approved));
      pending = null;
    },
  );

  Future<AppStrings> show(
    WidgetTester tester, {
    DateTime? expiry,
    List<String> languages = const ['French', _track],
    List<String> embedded = const [],
  }) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.binding.setSurfaceSize(const Size(320, 1100));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() {
      redirects.cancel();
      controls.dispose();
      view.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('es'),
        supportedLocales: AppStrings.supportedLocales,
        localizationsDelegates: AppStrings.delegates,
        home: Scaffold(
          body: SubtitlePanel(
            controls: controls,
            lease: lease,
            showAlternatives: reader.providers,
            languages: languages,
            embedded: embedded,
            transcript: const [],
            sourceExpiresAt: expiry,
            reviewRedirect: (owner, current) async =>
                await redirects.review(
                  owner,
                  lease,
                  current: current,
                  expiresAt: controls.reviewDeadline(expiry),
                ) ==
                true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return tester.element(find.byType(SubtitlePanel)).l10n;
  }
}

Future<void> _tap(WidgetTester tester, String label) async {
  final target = find.text(label);
  if (target.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      target,
      230,
      scrollable: find
          .descendant(
            of: find.byType(SubtitlePanel),
            matching: find.byType(Scrollable),
          )
          .first,
    );
  }
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('Details selects the exact track only on its own rendition', (
    tester,
  ) async {
    final session = _Session();
    final s = await session.show(tester);
    session.reader.result = _remote;
    Future<void> choose(int index) => session.controls.autoSelect(
      preferred: '',
      initialTrack: index,
      strings: s,
      lease: session.lease,
      languages: const ['en', 'en'],
      current: () => true,
    );
    await choose(-1);
    await choose(2);
    expect(session.reader.attempts, isEmpty);
    await choose(1);
    await tester.pumpAndSettle();
    expect(session.reader.attempts, [1]);
    expect(session.controls.visible, isTrue);
    expect(session.reader.searches, 0);
  });

  testWidgets('the numbered slot from Details stays selectable in the player', (
    tester,
  ) async {
    final session = _Session();
    session.reader.result = _remote;
    final s = await session.show(tester, languages: const ['es', '', 'es']);
    final third = s.offlineTrackLabel(s.formatNumber(3), 'es');
    await _tap(tester, third);
    expect(session.reader.attempts, [2]);
    expect(find.text(s.videoSubtitleList(third)), findsOneWidget);
    expect(session.controls.cues, _remote);
  });

  testWidgets('duplicate embedded labels retain the exact decoder slot', (
    tester,
  ) async {
    final session = _Session();
    final s = await session.show(
      tester,
      languages: const [],
      embedded: const ['es', ' ', 'es'],
    );
    final third = s.offlineTrackLabel(s.formatNumber(3), 'es');
    await _tap(tester, third);
    expect(session.view.slots, [2]);
    expect(session.reader.attempts, isEmpty);
    expect(find.text(s.videoSubtitleList(third)), findsOneWidget);
    expect(session.controls.cues, _local);
  });

  testWidgets('automatic captions wait for one unambiguous language', (
    tester,
  ) async {
    final session = _Session();
    final s = await session.show(tester);
    session.reader.result = _remote;
    for (final labels in const [
      ['en', 'en'],
      ['en-US', 'en-GB'],
      ['eng', 'en (commentary)'],
    ]) {
      await session.controls.autoSelect(
        preferred: 'en',
        strings: s,
        lease: session.lease,
        languages: labels,
        current: () => true,
      );
      expect(session.reader.attempts, isEmpty, reason: labels.join(', '));
    }
    expect(session.reader.searches, 0);
  });

  testWidgets('media language codes and regional variants match the picker', (
    tester,
  ) async {
    final session = _Session();
    final s = await session.show(tester);
    session.reader.result = _remote;
    for (final (tag, label) in [
      ('es', 'spa'),
      ('fa', 'per'),
      ('fa', 'fas'),
      ('ar', 'ara'),
      ('pt', 'por'),
      ('pt', 'pt-BR'),
      ('pt-BR', 'pt'),
      ('en', 'eng'),
      ('zh-TW', 'zho-Hant'),
    ]) {
      session.controls.reset(clear: false);
      await session.controls.autoSelect(
        preferred: tag,
        strings: s,
        lease: session.lease,
        languages: ['zh-CN', label],
        current: () => true,
      );
      expect(session.controls.visible, isTrue, reason: tag);
    }
    expect(session.reader.attempts, everyElement(1));
    await tester.pumpAndSettle();
  });

  testWidgets(
    'provider search requires consent and loads the preferred result',
    (tester) async {
      final session = _Session();
      session.reader.providers = true;
      final s = await session.show(tester);
      Future<void> choose() async {
        await _tap(tester, s.videoOtherCaptions);
        await _tap(tester, s.videoSearchProvider('subs.example.test'));
        expect(
          find.text(s.videoSearchConsent('https://subs.example.test')),
          findsOneWidget,
        );
      }

      await choose();
      await _tap(tester, s.cancel);
      expect(session.reader.searches, 0);
      expect(session.reader.loaded, isEmpty);
      await choose();
      await _tap(tester, s.search);
      expect(session.reader.searches, 1);
      expect(session.reader.loaded, ['track-en']);
      expect(session.controls.visible, isTrue);
      expect(session.view.installed, [_remote]);
    },
  );

  testWidgets('the selected service stays usable when its results overflow', (
    tester,
  ) async {
    final session = _Session();
    session.reader
      ..providers = true
      ..refreshed = (
        tracks: <SubtitleOption>[
          _Reader._provider,
          for (var i = 1; i < 128; i++)
            (
              provider: false,
              id: 'old-$i',
              title: 'Earlier result $i',
              language: 'es',
              extractor: null,
              origins: _Reader._provider.origins,
            ),
        ],
        truncated: true,
      );
    final s = await session.show(tester);
    await _tap(tester, s.videoCaptionFile);
    await _tap(tester, s.videoOtherCaptions);
    await _tap(tester, s.videoSearchProvider('subs.example.test'));
    await _tap(tester, s.search);
    expect(session.reader.loaded, isEmpty);
    expect(session.controls.cues, _local);
    expect(find.text('Earlier result 1'), findsNothing);
    await tester.tap(find.text('es').first);
    await tester.pumpAndSettle();
    expect(session.reader.loaded, ['track-es']);
    expect(session.controls.cues, _remote);
    await _tap(tester, s.videoOtherCaptions);
    expect(find.text(s.attachmentTruncated), findsOneWidget);
    expect(find.text('Earlier result 1'), findsOneWidget);
    expect(
      find.text(s.videoSearchProvider('subs.example.test')),
      findsOneWidget,
    );
    expect(session.reader.searches, 1);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  });

  testWidgets('Off supersedes a pending preferred language search', (
    tester,
  ) async {
    final session = _Session();
    final search = Completer<SubtitleOptions>();
    session.reader
      ..providers = true
      ..searching = search;
    final s = await session.show(tester);
    await _tap(tester, s.videoOtherCaptions);
    await _tap(tester, s.videoSearchProvider('subs.example.test'));
    await tester.tap(find.widgetWithText(FilledButton, s.search));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(session.reader.searches, 1);
    await tester.tap(find.text(s.off));
    await tester.pump();
    search.complete((tracks: session.reader._matches, truncated: false));
    await tester.pumpAndSettle();
    expect(session.reader.loaded, isEmpty);
    expect(session.view.installed, isEmpty);
    expect(session.controls.visible, isFalse);
    expect(find.text(s.videoOtherCaptions), findsOneWidget);
  });

  testWidgets('disposing the picker cancels a pending service search', (
    tester,
  ) async {
    final session = _Session();
    final search = Completer<SubtitleOptions>();
    session.reader
      ..providers = true
      ..searching = search;
    final s = await session.show(tester);
    await _tap(tester, s.videoOtherCaptions);
    await _tap(tester, s.videoSearchProvider('subs.example.test'));
    await tester.tap(find.widgetWithText(FilledButton, s.search));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(session.reader.searches, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(session.reader.cancelled, 1);
    search.complete((tracks: session.reader._matches, truncated: false));
    await tester.pumpAndSettle();
    expect(session.reader.loaded, isEmpty);
    expect(session.view.installed, isEmpty);
  });

  testWidgets('an approved server change keeps independent cues and timing', (
    tester,
  ) async {
    final session = _Session();
    session.reader.providers = true;
    final s = await session.show(tester);
    await _tap(tester, s.videoOtherCaptions);
    await _tap(tester, s.videoSearchProvider('subs.example.test'));
    await _tap(tester, s.search);
    expect(session.reader.loaded, ['track-en']);
    expect(await session.controls.applyDelay(275), isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    final backup = PlaybackLease('synthetic-backup', () async {});
    session.controls.qualityChanged();
    await session.controls.autoSelect(
      preferred: 'en',
      strings: s,
      lease: backup,
      languages: const ['en'],
      current: () => !backup.closing,
    );
    await session.lease.close();
    expect(session.reader.attempts, isEmpty);
    expect(session.reader.searches, 1);
    expect(session.view.installed, [_remote]);
    expect(session.controls.visible, isTrue);
    expect(session.controls.delay, 275);
    await backup.close();
  });

  testWidgets('empty results explain the outcome and leave the file selected', (
    tester,
  ) async {
    final session = _Session();
    session.reader.providers = true;
    session.reader._matches.clear();
    final s = await session.show(tester);
    await _tap(tester, s.videoCaptionFile);
    await _tap(tester, s.videoOtherCaptions);
    await _tap(tester, s.videoSearchProvider('subs.example.test'));
    await _tap(tester, s.search);
    expect(find.text(s.noResultsFound), findsOneWidget);
    expect(find.byType(BottomSheet), findsNothing);
    expect(session.reader.loaded, isEmpty);
    expect(session.controls.cues, _local);
    expect(session.controls.visible, isTrue);
  });

  testWidgets('a new destination needs a visible manual choice', (
    tester,
  ) async {
    final session = _Session();
    session.reader.providers = true;
    session.reader._matches[1] = const (
      provider: false,
      id: 'hosted-en',
      title: 'English SDH',
      language: 'en',
      extractor: null,
      origins: [_mirror],
    );
    session.reader._matches.add(const (
      provider: false,
      id: 'hosted-uk',
      title: 'English SDH',
      language: 'en-GB',
      extractor: null,
      origins: [_mirror],
    ));
    final s = await session.show(tester);
    await _tap(tester, s.videoOtherCaptions);
    await _tap(tester, s.videoSearchProvider('subs.example.test'));
    expect(find.textContaining(_mirror), findsNothing);
    await _tap(tester, s.search);
    expect(session.reader.loaded, isEmpty);
    final label = s.offlineTrackLabel(s.formatNumber(2), 'English SDH');
    final result = find.widgetWithText(ListTile, label);
    expect(
      find.text(s.offlineTrackLabel(s.formatNumber(3), 'English SDH')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: result, matching: find.textContaining(_mirror)),
      findsOneWidget,
    );
    await tester.tap(result);
    await tester.pumpAndSettle();
    expect(session.reader.loaded, ['hosted-en']);
    expect(session.controls.cues, _remote);
    expect(find.text(s.videoSubtitleList(label)), findsOneWidget);
  });

  testWidgets('backgrounding retires the old service picker, not the track', (
    tester,
  ) async {
    final session = _Session();
    session.reader.providers = true;
    final s = await session.show(tester);
    await _tap(tester, s.videoCaptionFile);
    await _tap(tester, s.videoOtherCaptions);
    await _tap(tester, s.videoSearchProvider('subs.example.test'));
    await _tap(tester, s.search);
    expect(find.text('es'), findsWidgets);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    expect(session.reader.searches, 1);
    expect(session.reader.loaded, isEmpty);
    expect(session.controls.cues, _local);
    await _tap(tester, s.videoOtherCaptions);
    await tester.tap(find.widgetWithText(ListTile, 'es'));
    await tester.pumpAndSettle();
    expect(session.reader.loaded, ['track-es']);
    expect(session.controls.cues, _remote);
  });

  testWidgets('a refreshed service cannot inherit the previous approval', (
    tester,
  ) async {
    final session = _Session();
    session.reader
      ..providers = true
      ..refreshed = const (
        tracks: <SubtitleOption>[
          (
            provider: true,
            id: 'service',
            title: 'changed.example.test',
            language: null,
            extractor: null,
            origins: ['https://changed.example.test'],
          ),
        ],
        truncated: false,
      );
    final s = await session.show(tester);
    await _tap(tester, s.videoOtherCaptions);
    await _tap(tester, s.videoSearchProvider('subs.example.test'));
    await _tap(tester, s.search);
    expect(session.reader.searches, 1);
    expect(session.reader.loaded, isEmpty);
    expect(session.view.installed, isEmpty);
    expect(find.text(s.videoLoadTrackFailure), findsOneWidget);
  });

  testWidgets('expired source captions leave local selection available', (
    tester,
  ) async {
    final session = _Session();
    session.reader.providers = true;
    final s = await session.show(
      tester,
      expiry: DateTime.fromMillisecondsSinceEpoch(0),
    );
    expect(find.text(s.videoOtherCaptions), findsNothing);
    expect(find.text(s.videoExpired), findsOneWidget);
    await _tap(tester, s.videoCaptionFile);
    expect(session.controls.cues, _local);
    expect(session.reader.loaded, isEmpty);
    expect(session.reader.searches, 0);
  });

  test('caption preference defaults to English, remembers Off and protects private mode', () async {
    SharedPreferences.setMockInitialValues({});
    final store = await SharedPreferences.getInstance();
    final reading = ReadingPreferences(store, restoreFont: false);
    expect(reading.captionLanguage, 'en');
    await reading.saveCaptionLanguage('es');
    expect(ReadingPreferences(store, restoreFont: false).captionLanguage, 'es');
    await reading.saveCaptionLanguage('');
    reading.incognito = true;
    await expectLater(reading.saveCaptionLanguage('en'), throwsStateError);
    expect(ReadingPreferences(store, restoreFont: false).captionLanguage, '');
  });

  testWidgets(
    'auto selection prefers the exact language and respects manual Off',
    (tester) async {
      final session = _Session();
      final s = await session.show(tester);
      session.reader.result = _remote;
      Future<void> select() => session.controls.autoSelect(
        preferred: 'en',
        strings: s,
        lease: session.lease,
        languages: const ['en-US', 'en'],
        current: () => true,
      );
      await select();
      await tester.pumpAndSettle();
      expect(session.reader.attempts, [1]);
      expect(session.controls.visible, isTrue);
      await _tap(tester, s.off);
      await select();
      expect(session.controls.visible, isFalse);
      expect(session.reader.attempts, [1]);
    },
  );

  testWidgets(
    'late embedded tracks match language, never an unrelated or disabled track',
    (tester) async {
      final session = _Session();
      final s = await session.show(tester);
      Future<void> select(String preferred) => session.controls.autoSelect(
        preferred: preferred,
        strings: s,
        lease: session.lease,
        languages: const ['en', 'de'],
        current: () => true,
      );
      await select('es');
      session.view.languages = ['pt', 'es-MX'];
      await select('');
      expect(session.view.slots, isEmpty);
      await select('es');
      expect(session.view.slots, [1]);
      expect(session.reader.attempts, isEmpty);
      expect(session.controls.cues, _local);
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'embedded track bursts resolve the latest slot after a slow read',
    (tester) async {
      final session = _Session();
      final s = await session.show(tester);
      final delayed = Completer<List<String>>();
      session.view.pendingSlot = delayed;
      session.view.languages = ['en', 'es'];
      Future<void> select() => session.controls.autoSelect(
        preferred: 'es',
        strings: s,
        lease: session.lease,
        languages: const ['de'],
        current: () => true,
      );
      final first = select();
      await tester.pump();
      expect(session.view.slots, [1]);
      for (final tracks in [
        ['fr', 'en', 'es'],
        ['es', 'en'],
      ]) {
        session.view.languages = tracks;
        session.view.trackChanges.value++;
        await select();
      }
      session.view.pendingSlot = null;
      delayed.complete(['obsolete']);
      await first;
      await tester.pumpAndSettle();
      expect(session.view.slots, [1, 0]);
      expect(session.view.installed, [_local]);
      expect(session.reader.attempts, isEmpty);
    },
  );

  testWidgets('manual choice supersedes an automatic read in flight', (
    tester,
  ) async {
    final session = _Session();
    final s = await session.show(tester);
    session.reader.pending = Completer<List<SubtitleCue>>();
    final read = session.controls.autoSelect(
      preferred: 'en',
      strings: s,
      lease: session.lease,
      languages: const ['French', _track],
      current: () => true,
    );
    expect(session.reader.attempts, [1]);
    session.controls.manualSelection();
    await tester.pumpAndSettle();
    await _tap(tester, s.videoCaptionFile);
    session.reader.pending!.complete(_remote);
    await read;
    expect(session.view.installed, [_local]);
  });

  testWidgets(
    'approved redirect followed by a caption failure offers only same-track retry',
    (tester) async {
      final session = _Session()..pending = _mirror;
      final s = await session.show(tester);
      await _tap(tester, s.videoCaptionFile);
      expect(session.controls.cues, _local);
      expect(session.lookups, 0);
      await _tap(tester, _track);
      expect(session.reader.attempts, [1]);
      expect(session.lookups, 1);
      expect(session.decisions, isEmpty);
      expect(find.text(s.videoRedirectReview), findsOneWidget);
      expect(find.text(s.retry), findsNothing);
      await _tap(tester, s.videoRedirectReview);
      expect(find.text(s.videoRedirectConsent(_mirror)), findsOneWidget);
      await _tap(tester, s.videoRedirectAllow);
      expect(session.decisions, [(_mirror, true)]);
      expect(session.reader.attempts, [1, 1]);
      expect(session.controls.cues, _local);
      expect(session.controls.visible, isTrue);
      expect(session.view.installed, [_local]);
      expect(find.text(s.videoLoadTrackFailure), findsOneWidget);
      expect(find.text(s.videoRedirectReview), findsNothing);
      expect(find.text(s.videoRedirectNone), findsNothing);
      expect(find.textContaining('private'), findsNothing);
      session.reader.result = _remote;
      await _tap(tester, s.retry);
      expect(session.reader.attempts, [1, 1, 1]);
      expect(session.reader.picks, 1);
      expect(session.view.installed, [_local, _remote]);
      expect(find.text(s.videoLoadTrackFailure), findsNothing);
      expect(find.text(s.retry), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'withdrawn redirect is rechecked without a phantom dialog or an automatic retry',
    (tester) async {
      final session = _Session()..pending = _mirror;
      final s = await session.show(tester);
      await _tap(tester, _track);
      session.pending = null;
      await _tap(tester, s.videoRedirectReview);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text(s.videoRedirectNone), findsNothing);
      expect(find.text(s.videoRedirectReview), findsNothing);
      expect(find.text(s.retry), findsOneWidget);
      expect(session.reader.attempts, [1]);
      expect(session.decisions, isEmpty);
      session.pending = _mirror;
      await _tap(tester, s.retry);
      expect(session.reader.attempts, [1, 1]);
      await _tap(tester, s.videoRedirectReview);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(session.decisions, [(_mirror, false)]);
      expect(session.reader.attempts, [1, 1]);
      expect(find.text(s.videoRedirectReview), findsNothing);
      expect(find.text(s.retry), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('an empty track retries without reviewing an unrelated offer', (
    tester,
  ) async {
    final session = _Session()..pending = _mirror;
    session.reader.result = const [];
    final s = await session.show(tester);
    await _tap(tester, _track);
    expect(session.lookups, 0);
    expect(find.text(s.videoRedirectReview), findsNothing);
    session.reader.result = _remote;
    await _tap(tester, s.retry);
    expect(session.reader.attempts, [1, 1]);
    expect(session.controls.cues, _remote);
    expect(session.decisions, isEmpty);
    expect(find.text(s.retry), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'a pending status for a replaced track or closed sheet cannot return',
    (tester) async {
      for (final close in [false, true]) {
        final session = _Session()..waiting = Completer<String?>();
        final s = await session.show(tester);
        await _tap(tester, _track);
        expect(session.lookups, 1);
        if (close) {
          await tester.pumpWidget(const SizedBox.shrink());
        } else {
          await _tap(tester, s.videoCaptionFile);
          expect(session.controls.cues, _local);
        }
        session.waiting!.complete(_mirror);
        await tester.pumpAndSettle();
        expect(session.decisions, isEmpty);
        expect(session.reader.attempts, [1]);
        expect(find.text(s.videoRedirectReview), findsNothing);
        expect(find.text(s.retry), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      }
    },
  );

  testWidgets(
    'an invalid status cannot expose a path or retry a different quality',
    (tester) async {
      final session = _Session()..pending = '$_mirror/private/path';
      final s = await session.show(tester);
      await _tap(tester, _track);
      expect(find.textContaining('private'), findsNothing);
      expect(find.text(s.videoRedirectReview), findsNothing);
      final button = tester.widget<TextButton>(
        find.ancestor(
          of: find.text(s.retry),
          matching: find.byWidgetPredicate((widget) => widget is TextButton),
        ),
      );
      final oldRetry = button.onPressed!;
      session.controls.qualityChanged();
      await tester.pumpAndSettle();
      oldRetry();
      await tester.pumpAndSettle();
      expect(session.reader.attempts, [1]);
      expect(session.decisions, isEmpty);
      expect(find.text(s.videoLoadTrackFailure), findsNothing);
      expect(find.text(s.retry), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('expiry removes the offer without affecting a local pick', (
    tester,
  ) async {
    final session = _Session()..pending = _mirror;
    final s = await session.show(
      tester,
      expiry: DateTime.now().add(const Duration(seconds: 10)),
    );
    await _tap(tester, _track);
    expect(find.text(s.videoRedirectReview), findsOneWidget);
    await tester.pump(const Duration(seconds: 11));
    await tester.pumpAndSettle();
    expect(find.text(s.videoExpired), findsOneWidget);
    expect(find.text(s.videoRedirectReview), findsNothing);
    expect(find.text(s.retry), findsNothing);
    await _tap(tester, s.videoCaptionFile);
    expect(session.controls.cues, _local);
    expect(session.reader.attempts, [1]);
    expect(session.decisions, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'an offer expiring during confirmation closes it and allows retry',
    (tester) async {
      final session = _Session()..pending = _mirror;
      final s = await session.show(tester);
      await _tap(tester, _track);
      expect(find.text(s.videoRedirectReview), findsOneWidget);
      await _tap(tester, s.videoRedirectReview);
      expect(find.text(s.videoRedirectConsent(_mirror)), findsOneWidget);
      await tester.pump(
        VideoRedirectReview.offerLifetime + const Duration(seconds: 1),
      );
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text(s.videoRedirectReview), findsNothing);
      expect(find.text(s.retry), findsOneWidget);
      expect(session.lookups, 2);
      expect(session.reader.attempts, [1]);
      expect(session.decisions, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
