import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/speech/data/listening_store.dart';
import 'package:nextreader/features/speech/domain/listening_book.dart';
import 'package:nextreader/features/speech/domain/listening_preferences.dart';
import 'package:nextreader/features/speech/domain/speech.dart';
import 'package:nextreader/features/speech/presentation/speech_sheet.dart';
import 'package:nextreader/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'playback_test.dart' show TestSpeech;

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

  testWidgets(
    'tap selects a paragraph silently, Play starts there, paused seeks preserve the session',
    (tester) async {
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
      await tester.tap(find.byTooltip('Play'));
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
      for (final label in [
        'Previous chapter',
        'Previous paragraph',
        'Pause',
        'Next paragraph',
        'Next chapter',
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
}
