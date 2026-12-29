import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/chapter_body.dart';
import 'package:omnira/features/library/domain/library.dart';
import 'package:omnira/features/sources/domain/source.dart'
    show SourceFailure, SourceIssue;
import 'package:omnira/features/speech/data/listening_store.dart';
import 'package:omnira/features/speech/domain/listening_book.dart';
import 'package:omnira/features/speech/domain/narration_sequence.dart';
import 'package:omnira/features/speech/domain/change_narration_text.dart';
import 'package:omnira/features/speech/domain/listening_preferences.dart';
import 'package:omnira/features/speech/domain/speech.dart';
import 'package:omnira/features/speech/presentation/playback_bar.dart';
import 'package:omnira/features/speech/presentation/speech_sheet.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'playback_test.dart' show TestSpeech;
import 'sheet_test.dart' show expandedTransport;

void main() {
  const first = (title: 'First', text: 'Morning\n\n  Noon 😊\nNight');
  const book = Book(id: 4, title: 'Spring', author: '', count: 4);
  late List<int> loads;
  late List<int> registered;
  ListeningBook makeBook({String? translation, bool original = false}) =>
      ListeningBook(
        book: book,
        index: 1,
        chapters: [
          for (final name in ['Winter', 'First', 'Unavailable', 'Summer'])
            (
              title: name,
              available: name != 'Unavailable',
              bookmarked: false,
              wasRead: false,
              addedAt: 0,
              uploadedAtMs: null,
            ),
        ],
        original: first,
        displayed: (title: first.title, text: translation ?? first.text),
        translated: translation,
        showOriginal: original,
        read: (index) async {
          loads.add(index);
          return (title: index == 0 ? 'Winter' : 'Summer', text: 'Day');
        },
        prepare: (text) async => text.toUpperCase(),
        register: (narration, index) => registered.add(index),
      );
  setUp(() {
    loads = [];
    registered = [];
  });

  test('book loads only requested local chapters with one pass of replacement and precise statistics', () async {
    final source = makeBook();
    expect(source.opened.text, first.text);
    expect(registered, [1]);
    expect(source.available(-1), isTrue);
    expect(source.available(-2), isFalse);
    expect(await source.load(1), isNull);
    expect(await source.load(-2), isNull);
    expect(await source.load(3), isNull);
    expect(loads, isEmpty);
    expect((await source.load(2))?.text, 'DAY');
    expect(loads, [3]);
    expect(registered, [1, 3]);
    expect((await makeBook(original: true).load(2))?.text, 'Day');
    final translated = makeBook(translation: 'Bonjour');
    expect(translated.opened.text, 'Bonjour');
    expect(await translated.load(-1), isNull);
    expect(loads, [3, 3]);
  });

  test(
    'choosing a translation stays local and never queues untranslated prose',
    () async {
      final source = makeBook(translation: 'Bonjour');
      final prepared = await source.edition(0, useTranslation: false);
      expect(prepared.narration.text, first.text.toUpperCase());
      expect(source.isTranslated, isTrue);
      source.activate(prepared);
      expect(source.available(-1), isTrue);
      expect((await source.load(0))?.text, first.text.toUpperCase());
      final next = await source.edition(
        -1,
        useTranslation: true,
        translation: 'Salut',
      );
      expect(source.isTranslated, isFalse);
      source.activate(next);
      expect(source.isTranslated, isTrue);
      expect(source.available(-1), isTrue);
      expect(source.available(0), isFalse);
      expect(await source.load(0), isNull);
      expect((await source.load(-1))?.text, 'Salut');
      expect(source.translationAt(0), isNull);
      expect(source.translationAt(-1), 'Salut');
    },
  );

  test(
    'a stopped or superseded chapter never accepts delayed translated text',
    () async {
      final source = makeBook();
      final native = StreamController<SpeechState>.broadcast(sync: true);
      final speech = TestSpeech(stream: native.stream)..acceptSwitch = false;
      final sequence = NarrationSequence(speech);
      final before = source.opened;
      final now = SpeechState(
        chapterId: before.id,
        phase: SpeechPhase.speaking,
      );
      final change = ChangeNarrationText(source, sequence);
      Future<Narration?> translate(bool Function() active) => change(
        offset: 0,
        before: before,
        playback: now,
        active: active,
        automatic: true,
        translated: true,
        added: 'Bonjour',
      );
      var onScreen = true;
      final delayed = translate(() => onScreen);
      onScreen = false;
      expect(await delayed, isNull);
      expect(speech.switches, isEmpty);
      expect(await translate(() => true), isNull);
      expect(source.isTranslated, isFalse);
      expect(source.translationAt(0), isNull);
      speech.acceptSwitch = true;
      final accepted = await translate(() => true);
      expect(accepted?.text, 'Bonjour');
      expect(source.isTranslated, isTrue);
      expect(speech.queued, isEmpty);
      expect(speech.starts, 0);
      expect(sequence.automatic, isFalse);
      await sequence.disable();
      await native.close();
    },
  );

  testWidgets(
    'tap selects a paragraph silently, Play starts there, paused seeks preserve the session',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final source = makeBook();
      final events = StreamController<SpeechState>.broadcast(sync: true);
      addTearDown(events.close);
      final repository = TestSpeech(stream: events.stream);
      await tester.pumpWidget(
        MaterialApp(
          home: SpeechSheet(
            chapter: source.opened,
            repository: repository,
            book: source,
            settings: ReadingPreferences(null),
            loadNextChapter: source.load,
            chapterAvailable: source.available,
          ),
        ),
      );
      events.add(const SpeechState());
      await tester.pumpAndSettle();
      expect(loads, isEmpty);
      expect(find.byType(ChapterBody), findsOneWidget);
      final body = tester.widget<ChapterBody>(find.byType(ChapterBody));
      body.onTapOffset!(first.text.indexOf('😊'));
      await tester.pumpAndSettle();
      expect(repository.starts, 0);
      await tester.tap(expandedTransport('Play'));
      await tester.pumpAndSettle();
      expect(repository.lastOffset, first.text.indexOf('Noon'));
      events.add(
        SpeechState(
          chapterId: source.opened.id,
          phase: SpeechPhase.paused,
          offset: first.text.indexOf('Noon'),
        ),
      );
      await tester.pumpAndSettle();
      final paused = tester.widget<ChapterBody>(find.byType(ChapterBody));
      expect(paused.focus?.start, first.text.indexOf('Noon'));
      paused.onTapOffset!(first.text.indexOf('Night') + 1);
      await tester.pumpAndSettle();
      expect(repository.seeks, [
        (source.opened.id, first.text.indexOf('Night')),
      ]);
      expect(repository.starts, 1);
      expect(repository.actions, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'closing a drawer keeps speech active, Back pauses once and supports a narrow screen',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      tester.view.physicalSize = const Size(320, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final preferences = ListeningPreferences(LocalListeningStore());
      await preferences.load();
      final source = makeBook();
      final speech = TestSpeech(
        stream: Stream.value(
          SpeechState(chapterId: source.opened.id, phase: SpeechPhase.speaking),
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          builder: (context, child) => Directionality(
            textDirection: TextDirection.rtl,
            child: MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(1.8)),
              child: child!,
            ),
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.push<void>(
                  context,
                  MaterialPageRoute(
                    builder: (_) => SpeechSheet(
                      chapter: source.opened,
                      repository: speech,
                      preferences: preferences,
                      book: source,
                      settings: ReadingPreferences(null),
                      loadNextChapter: source.load,
                      chapterAvailable: source.available,
                    ),
                  ),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      final labels = tester.element(find.byType(SpeechSheet)).l10n;
      for (final label in [
        labels.readerOptionValue(labels.previousChapter, 'Winter'),
        'Previous paragraph',
        'Pause',
        'Next paragraph',
        labels.readerOptionValue(
          labels.nextChapter,
          labels.listeningUnavailableChapter('Unavailable'),
        ),
        'TTS Settings',
      ]) {
        final size = tester.getSize(find.byTooltip(label));
        expect(size.width, greaterThanOrEqualTo(48), reason: label);
        expect(size.height, greaterThanOrEqualTo(48), reason: label);
      }
      await tester.tap(find.byTooltip('TTS Settings'));
      await tester.pumpAndSettle();
      expect(find.text('TTS Settings'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(speech.actions, isEmpty);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(speech.actions, [SpeechAction.pause]);
      expect(find.text('Open'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'playing a translated version is a private guarded switch that keeps pause',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final source = makeBook(translation: 'Bonjour');
      final native = StreamController<SpeechState>.broadcast(sync: true);
      addTearDown(native.close);
      final speech = TestSpeech(stream: native.stream);
      SharedPreferences.setMockInitialValues({'readTranslatedAloud.v1': true});
      final store = await SharedPreferences.getInstance();
      final settings = ReadingPreferences(store);
      addTearDown(settings.dispose);
      expect(settings.readTranslatedAloud, isTrue);
      final prefs = ListeningPreferences(LocalListeningStore());
      await prefs.load();
      await tester.pumpWidget(
        MaterialApp(
          home: SpeechSheet(
            chapter: source.opened,
            book: source,
            settings: settings,
            repository: speech,
            preferences: prefs,
            loadNextChapter: source.load,
            chapterAvailable: source.available,
          ),
        ),
      );
      native.add(
        SpeechState(chapterId: source.opened.id, phase: SpeechPhase.paused),
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip('Translate Chapter'), findsOneWidget);
      final labels = tester.element(find.byType(SpeechSheet)).l10n;
      expect(find.text(labels.chapterRatio(1, 1)), findsOneWidget);
      await tester.tap(find.byTooltip('TTS Settings'));
      await tester.pumpAndSettle();
      final choose = find.text('Read Translated Text');
      await tester.ensureVisible(choose);
      await tester.pumpAndSettle();
      await tester.tap(choose);
      await tester.pumpAndSettle();
      final replacement = speech.switches.single;
      expect(replacement.$1, source.opened.id);
      expect(replacement.$2.text, first.text.toUpperCase());
      expect(ReadingPreferences(store).readTranslatedAloud, isFalse);
      native.add(
        SpeechState(chapterId: replacement.$2.id, phase: SpeechPhase.paused),
      );
      await tester.pumpAndSettle();
      expect(speech.actions, isEmpty);
      final appearance = find.text(labels.colorTheme);
      await tester.ensureVisible(appearance);
      await tester.pumpAndSettle();
      await tester.tap(appearance);
      await tester.pumpAndSettle();
      final colors = find.text(labels.useCustomColors);
      await tester.ensureVisible(colors);
      await tester.pumpAndSettle();
      await tester.tap(colors);
      await tester.pumpAndSettle();
      expect(prefs.value.style.custom, isTrue);
      expect(settings.readerOptions.paper, isNull);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text(labels.chapterRatio(1, 3)), findsOneWidget);
      expect(expandedTransport(labels.resume), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'immersive player returns to controls on tap and chapter drawer skips unavailable rows',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      SharedPreferences.setMockInitialValues({});
      final prefs = ListeningPreferences(LocalListeningStore());
      await prefs.load();
      await prefs.update(immersive: true);
      final source = makeBook();
      final speech = TestSpeech(stream: Stream.value(const SpeechState()));
      await tester.pumpWidget(
        MaterialApp(
          home: SpeechSheet(
            chapter: source.opened,
            book: source,
            settings: ReadingPreferences(null),
            repository: speech,
            preferences: prefs,
            loadNextChapter: source.load,
            chapterAvailable: source.available,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip('Play'), findsNothing);
      expect(find.byType(PlaybackBar), findsNothing);
      await tester.tapAt(tester.getCenter(find.byType(Scaffold)));
      await tester.pumpAndSettle();
      expect(expandedTransport('Play'), findsOneWidget);
      await tester.tap(find.byTooltip('Content'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Reverse Chapter Order'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Jump to current chapter'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Summer'));
      await tester.pumpAndSettle();
      expect(loads, [3]);
      expect(speech.starts, 0);
      expect(tester.widget<ChapterBody>(find.byType(ChapterBody)).text, 'DAY');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'chapter drawer fetches and opens uncached linked chapters and retries transient failures',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      SharedPreferences.setMockInitialValues({});
      final prefs = ListeningPreferences(LocalListeningStore());
      await prefs.load();
      const linked = Book(
        id: 7,
        title: 'Online Novel',
        author: '',
        count: 3,
        sourceId: 'org.omnira.demo',
      );
      final fetched = <int>[];
      var failOnce = true;
      final texts = <int, Chapter>{
        0: (title: 'Cached One', text: 'Local opening'),
      };
      final source = ListeningBook(
        book: linked,
        index: 0,
        chapters: const [
          (
            title: 'Cached One',
            available: true,
            bookmarked: false,
            wasRead: false,
            addedAt: 0,
            uploadedAtMs: null,
          ),
          (
            title: 'Remote Two',
            available: false,
            bookmarked: false,
            wasRead: false,
            addedAt: 0,
            uploadedAtMs: null,
          ),
          (
            title: 'Remote Three',
            available: false,
            bookmarked: false,
            wasRead: false,
            addedAt: 0,
            uploadedAtMs: null,
          ),
        ],
        original: texts[0]!,
        displayed: texts[0]!,
        translated: null,
        showOriginal: true,
        read: (index) async {
          loads.add(index);
          return texts[index]!;
        },
        prepare: (text) async => text,
        register: (narration, index) => registered.add(index),
        fetchChapter:
            (
              index,
              expected, {
              required active,
              required whilePresented,
            }) async {
              fetched.add(index);
              if (failOnce) {
                failOnce = false;
                throw const SourceFailure(SourceIssue.network);
              }
              texts[index] = (
                title: expected.title,
                text: 'Downloaded body for ${expected.title}',
              );
              return (
                title: expected.title,
                available: true,
                bookmarked: expected.bookmarked,
                wasRead: expected.wasRead,
                addedAt: expected.addedAt,
                uploadedAtMs: expected.uploadedAtMs,
              );
            },
      );
      // Automatic playback stays strictly local while drawer selection allows online chapters.
      expect(source.available(1), isFalse);
      expect(source.canSelect(1), isTrue);

      final speech = TestSpeech(stream: Stream.value(const SpeechState()));
      await tester.pumpWidget(
        MaterialApp(
          home: SpeechSheet(
            chapter: source.opened,
            book: source,
            settings: ReadingPreferences(null),
            repository: speech,
            preferences: prefs,
            loadNextChapter: source.load,
            chapterAvailable: source.available,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Content'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remote Two'));
      await tester.pumpAndSettle();

      // First attempt fails with a retryable network error.
      expect(fetched, [1]);
      final labels = tester.element(find.byType(SpeechSheet)).l10n;
      expect(find.text(labels.downloadNetwork), findsOneWidget);
      expect(find.text(labels.retry), findsOneWidget);

      await tester.tap(find.text(labels.retry));
      await tester.pumpAndSettle();

      expect(fetched, [1, 1]);
      expect(loads, [1]);
      expect(source.available(1), isTrue);
      expect(
        tester.widget<ChapterBody>(find.byType(ChapterBody)).text,
        'Downloaded body for Remote Two',
      );
      expect(tester.takeException(), isNull);
    },
  );
}
