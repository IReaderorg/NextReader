import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/speech/domain/listening_book.dart';
import 'package:nextreader/features/speech/domain/playback.dart';
import 'package:nextreader/features/speech/domain/playback_controls.dart';
import 'package:nextreader/features/speech/domain/speech.dart';
import 'package:nextreader/features/translation/data/saved_translations_store.dart';
import 'package:nextreader/features/translation/domain/saved_translation.dart';

import 'playback_test.dart' show TestSpeech;

class _DeviceQueue extends TestSpeech implements LocalSpeechQueue {
  _DeviceQueue(Stream<SpeechState> events) : super(stream: events);
  final local = <(String, Narration?)>[];
  @override
  SpeechState? latestSpeech;

  @override
  Future<bool> enqueueLocal(String afterId, Narration? chapter) async {
    local.add((afterId, chapter));
    return true;
  }
}

class _Saved extends MemorySavedTranslationRepository {
  final reads = <int>[];

  @override
  Future<SavedTranslation?> load(
    int bookId,
    int chapterIndex, {
    bool matching = true,
  }) {
    expect(matching, isTrue);
    reads.add(chapterIndex);
    return super.load(bookId, chapterIndex, matching: matching);
  }

  Future<void> put(
    int chapter,
    String text, {
    String language = 'fr',
    String hash = 'bound',
  }) => save(
    SavedTranslation(
      bookId: 7,
      chapterIndex: chapter,
      title: 'Chapter $chapter',
      sourceLang: 'en',
      targetLang: language,
      text: text,
      sourceHash: hash,
      updatedAtMs: 1,
    ),
    original: 'Original',
  );
}

ListeningBook _book(
  _Saved saved, {
  bool translated = true,
  bool plain = false,
}) => ListeningBook(
  book: const Book(id: 7, title: 'Summer', author: '', count: 3),
  index: 1,
  chapters: [
    for (var index = 0; index < 3; index++)
      (
        title: 'Chapter $index',
        available: true,
        bookmarked: false,
        wasRead: false,
        addedAt: 0,
        uploadedAtMs: null,
      ),
  ],
  original: (title: 'Chapter 1', text: 'Original'),
  displayed: (title: 'Chapter 1', text: 'Prepared\n\nBonjour'),
  prepared: (title: 'Chapter 1', text: 'Prepared'),
  translated: 'Bonjour',
  showOriginal: plain,
  readTranslatedAloud: translated,
  saved: saved,
  read: (_) async => fail('Translated navigation requested the original'),
  prepare: (_) async => fail('Repeated preparation'),
  register: (_, _) {},
);

PlaybackControls _controls(
  ListeningBook source,
  TestSpeech speech, {
  bool Function()? allowLocal,
}) => PlaybackControls(
  opened: source.opened,
  repository: speech,
  book: source,
  load: source.load,
  available: source.available,
  allowLocal: allowLocal,
);

void main() {
  test(
    'translated auto-next waits for local speech and keeps one successor',
    () async {
      final saved = _Saved();
      await saved.put(1, 'Bonjour');
      await saved.put(2, 'Bonsoir');
      final source = _book(saved);
      final events = StreamController<SpeechState>.broadcast(sync: true);
      addTearDown(events.close);
      final device = _DeviceQueue(events.stream);
      final player = _controls(source, device, allowLocal: () => true);
      addTearDown(player.detach);
      void announce(String id, SpeechPhase phase) {
        final state = SpeechState(chapterId: id, phase: phase);
        device.latestSpeech = state;
        events.add(state);
        player.update(state);
      }

      expect(player.automatic, isFalse);
      await player.setContinuous(true);
      await player.toggle();
      announce(source.opened.id, SpeechPhase.paused);
      await pumpEventQueue();
      expect(saved.reads, isEmpty);
      announce(source.opened.id, SpeechPhase.speaking);
      announce(source.opened.id, SpeechPhase.speaking);
      await pumpEventQueue();
      expect(saved.reads, [1, 2]);
      expect(device.local.single.$1, source.opened.id);
      final next = device.local.single.$2!;
      expect(next.translated, isTrue);
      expect(next.text, 'Bonsoir');
      expect(player.selected.text, 'Bonjour');
      announce(next.id, SpeechPhase.speaking);
      await pumpEventQueue();
      expect(player.offset, 1);
      expect(source.translationAt(1), 'Bonsoir');
      expect(player.sequence.lastChapter, isTrue);
      expect(device.queued, isEmpty);
      expect(device.starts, 1);
      expect(device.actions, isEmpty);
    },
  );

  test(
    'closing the player withdraws a local translation without stopping audio',
    () async {
      final saved = _Saved();
      await saved.put(1, 'Bonjour');
      await saved.put(2, 'Bonsoir');
      final source = _book(saved);
      final events = StreamController<SpeechState>.broadcast(sync: true);
      addTearDown(events.close);
      final device = _DeviceQueue(events.stream);
      final player = _controls(source, device, allowLocal: () => true);
      expect(
        _controls(source, TestSpeech(), allowLocal: () => true).canContinue,
        isFalse,
      );
      expect(
        _controls(source, device, allowLocal: () => false).canContinue,
        isFalse,
      );
      final playing = SpeechState(
        chapterId: source.opened.id,
        phase: SpeechPhase.speaking,
      );
      player.update(playing);
      await player.setContinuous(true);
      await pumpEventQueue();
      expect(device.local.single.$2?.text, 'Bonsoir');
      player.detach();
      await pumpEventQueue();
      expect(device.local.last, (source.opened.id, null));
      expect(device.actions, isEmpty);
      expect(device.starts, 0);
      expect(device.queued, isEmpty);
    },
  );

  test(
    'revocation or stopping while reading a successor never stages it',
    () async {
      for (final stop in [false, true]) {
        final saved = _Saved();
        await saved.put(1, 'Bonjour');
        await saved.put(2, 'Bonsoir');
        final source = _book(saved);
        final events = StreamController<SpeechState>.broadcast(sync: true);
        final device = _DeviceQueue(events.stream);
        final player = _controls(source, device, allowLocal: () => true);
        await player.setContinuous(true);
        await player.toggle();
        events.add(
          SpeechState(chapterId: source.opened.id, phase: SpeechPhase.speaking),
        );
        if (stop) {
          events.add(const SpeechState());
        } else {
          player.revokeLocal();
        }
        await pumpEventQueue();
        expect(saved.reads, [1]);
        expect(device.local, isEmpty);
        expect(device.queued, isEmpty);
        expect(device.starts, 1);
        player.detach();
        await events.close();
      }
    },
  );

  test(
    'speech uses one edition even on a bilingual or original page',
    () async {
      final saved = _Saved();
      expect(_book(saved, translated: false).opened.text, 'Prepared');
      expect(
        _book(saved, translated: false, plain: true).opened.text,
        'Original',
      );
      expect(_book(saved, plain: true).opened.text, 'Bonjour');
      final source = _book(saved);
      expect(source.opened.text, 'Bonjour');
      final original = await source.edition(0, useTranslation: false);
      expect(original.narration.text, 'Prepared');
      expect(original.narration.translated, isFalse);
      expect(await source.load(1), isNull);
      expect(saved.reads, isEmpty);
    },
  );

  test('a manual jump keeps the current language and paused session', () async {
    final saved = _Saved();
    await saved.put(1, 'Bonjour');
    await saved.put(2, 'Bonsoir');
    final source = _book(saved);
    final speech = TestSpeech();
    final player = _controls(source, speech);
    addTearDown(player.sequence.disable);
    player.update(
      SpeechState(chapterId: source.opened.id, phase: SpeechPhase.paused),
    );
    await player.jump(1);
    expect(saved.reads, [1, 2]);
    expect(player.selected.text, 'Bonsoir');
    expect(source.translationAt(1), 'Bonsoir');
    expect(player.translated, isTrue);
    expect(speech.switches.single.$1, source.opened.id);
    expect(speech.switches.single.$2.chapterIndex, 2);
    expect(speech.queued, isEmpty);
    expect(speech.starts, 0);
    expect(speech.actions, isEmpty);
    final reopened = _book(saved);
    expect(reopened.follow(player.selected, 1), isTrue);
    expect(reopened.translationAt(1), 'Bonsoir');
    expect(_book(saved, translated: false).follow(player.selected, 1), isFalse);
  });

  test(
    'missing, replaced, unbound and different-language editions stay put',
    () async {
      final saved = _Saved();
      final speech = TestSpeech();
      final player = _controls(_book(saved), speech);
      Future<void> refused() => expectLater(
        player.jump(-1),
        throwsA(isA<MissingListeningTranslation>()),
      );
      await refused();
      await saved.put(1, 'Bonjour');
      await saved.put(0, 'Hello', language: 'en');
      await refused();
      await saved.put(0, 'Salut', hash: '');
      await refused();
      await saved.put(0, 'Salut');
      await saved.put(1, 'Changed');
      await refused();
      expect(player.offset, 0);
      expect(player.selected.text, 'Bonjour');
      await saved.put(1, 'Bonjour');
      await player.jump(-1);
      expect(player.selected.text, 'Salut');
      expect(speech.switches, isEmpty);
      expect(speech.starts, 0);
    },
  );

  test('revocation while reading a local edition blocks the switch', () async {
    final saved = _Saved();
    await saved.put(1, 'Bonjour');
    await saved.put(2, 'Bonsoir');
    final source = _book(saved);
    final speech = TestSpeech();
    final player = _controls(source, speech);
    player.update(
      SpeechState(chapterId: source.opened.id, phase: SpeechPhase.speaking),
    );
    var allowed = true;
    final jump = player.jump(1, permitted: () => allowed);
    allowed = false;
    await expectLater(jump, throwsA(PlaybackFailure.stale));
    expect(saved.reads, [1]);
    expect(speech.switches, isEmpty);
    expect(player.selected, same(source.opened));
  });
}
