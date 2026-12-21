import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/speech/domain/listening_book.dart';
import 'package:nextreader/features/speech/domain/narration_sequence.dart';
import 'package:nextreader/features/speech/domain/playback_controls.dart';
import 'package:nextreader/features/speech/domain/speech.dart';
import 'package:nextreader/features/speech/domain/speech_server.dart';

import 'playback_test.dart' show TestSpeech;

/// Two available local chapters with identical title and text. The third is
/// missing and must never be fetched by a speech transition.
ListeningBook repeatedBook({
  int bookId = 12,
  int index = 0,
  bool remember = true,
  List<int>? reads,
  void Function(Narration, int)? register,
}) {
  const part = (title: 'Repeat', text: 'First.\n\nLast.');
  return ListeningBook(
    book: Book(id: bookId, title: 'Waves', author: 'Ada', count: 3),
    index: index,
    chapters: [
      for (var position = 0; position < 3; position++)
        (
          title: part.title,
          available: position != 2,
          bookmarked: false,
          wasRead: false,
          addedAt: 0,
          uploadedAtMs: null,
        ),
    ],
    original: part,
    displayed: part,
    translated: null,
    showOriginal: false,
    read: (position) async {
      reads?.add(position);
      return part;
    },
    prepare: (text) async => text,
    register: register ?? (_, _) {},
    remember: remember,
  );
}

void main() {
  test(
    'automatic and manual playback both reach identical local chapters',
    () async {
      final reads = <int>[];
      final places = <String, int>{};
      final source = repeatedBook(
        reads: reads,
        register: (chapter, index) => places[chapter.id] = index,
      );
      final events = StreamController<SpeechState>.broadcast(sync: true);
      final speech = TestSpeech(stream: events.stream);
      final sequence = NarrationSequence(speech);
      addTearDown(() async {
        await sequence.disable();
        await events.close();
      });
      final first = source.opened;
      await sequence.enable(first.id, source.load, selected: first);
      expect(sequence.loadFailed, isFalse);
      final next = speech.queued.single.$2!;
      expect((next.title, next.text), (first.title, first.text));
      expect(next.id, isNot(first.id));
      expect(next.id, repeatedBook(index: 1).opened.id);
      expect(places, {first.id: 0, next.id: 1});
      expect(sequence.offsetFor(first.id, first.id), 0);
      expect(sequence.playing(first.id), same(first));

      events.add(SpeechState(chapterId: next.id, phase: SpeechPhase.speaking));
      await pumpEventQueue();
      expect(sequence.offsetFor(first.id, next.id), 1);
      expect(sequence.playing(next.id), same(next));
      expect(sequence.lastChapter, isTrue);
      expect(reads, [1]);
      final switched = await sequence.jump(
        origin: first.id,
        after: next.id,
        direction: -1,
        load: source.load,
        available: source.available,
        automatic: false,
        active: () => true,
      );
      expect(switched, isTrue);
      expect(speech.switches.single, (next.id, first));
      expect(sequence.playing(first.id), same(first));
      expect(reads, [1]);
    },
  );

  test(
    'a late duplicate prefetch cannot attach to another active book',
    () async {
      final first = repeatedBook().opened;
      final next = repeatedBook(index: 1).opened;
      final other = repeatedBook(bookId: 13).opened;
      final delayed = Completer<Narration?>();
      final events = StreamController<SpeechState>.broadcast(sync: true);
      final speech = TestSpeech(stream: events.stream);
      final sequence = NarrationSequence(speech);
      addTearDown(() async {
        await sequence.disable();
        await events.close();
      });
      final pending = sequence.enable(
        first.id,
        (_) => delayed.future,
        selected: first,
      );
      expect(sequence.owns(first.id, first.id), isTrue);
      events.add(SpeechState(chapterId: other.id, phase: SpeechPhase.speaking));
      delayed.complete(next);
      await pending;
      expect(sequence.owns(first.id, other.id), isFalse);
      expect(sequence.automatic, isFalse);
      expect(sequence.loadFailed, isFalse);
      expect(speech.queued, isEmpty);
    },
  );

  test(
    'a private queue remains unregistered after leaving incognito mode',
    () async {
      final places = <int>[];
      var statisticsEnabled = false;
      final source = repeatedBook(
        remember: false,
        register: (_, index) {
          if (statisticsEnabled) places.add(index);
        },
      );
      statisticsEnabled = true;
      expect((await source.load(1))?.remember, isFalse);
      expect((await source.load(0))?.remember, isFalse);
      final edition = await source.edition(
        0,
        useTranslation: true,
        translation: 'Otro.',
      );
      expect(edition.narration.remember, isFalse);
      expect(places, isEmpty);
    },
  );

  test(
    'a different book or private session cannot resume identical playback',
    () async {
      final first = repeatedBook().opened;
      final other = repeatedBook(bookId: 13).opened;
      final private = repeatedBook(remember: false).opened;
      final state = SpeechState(
        chapterId: first.id,
        phase: SpeechPhase.paused,
        offset: 8,
      );
      expect(state.actionFor(repeatedBook().opened), SpeechAction.resume);
      for (final chapter in [other, private]) {
        final speech = TestSpeech();
        final controls = PlaybackControls(opened: chapter, repository: speech);
        controls.update(state);
        expect(controls.action, SpeechAction.start);
        expect(controls.cursor, 0);
        await controls.toggle();
        expect(speech.actions, isEmpty);
        expect(speech.starts, 1);
        controls.detach();
      }
    },
  );

  test('a renderer preserves identity and a text edit changes it', () async {
    final source = repeatedBook(index: 1);
    final first = source.opened;
    const provider = SpeechServer(
      kind: ServerKind.coqui,
      address: 'https://speech.example.org/api/tts',
    );
    expect(first.using(provider).id, first.id);
    expect(first.using(provider).id, isNot(repeatedBook().opened.id));
    final translated = await source.edition(
      0,
      useTranslation: true,
      translation: 'Other.\n\nLast.',
    );
    expect(translated.narration.text.length, first.text.length);
    expect(translated.narration.id, isNot(first.id));
    expect((await source.load(0))?.id, first.id);
  });
}
