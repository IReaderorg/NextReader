import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/speech/domain/narration_sequence.dart';
import 'package:nextreader/features/speech/domain/speech.dart';

import 'playback_test.dart' show TestSpeech;

void main() {
  const first = Narration(title: 'Chapter 1', text: 'One');
  const second = Narration(title: 'Chapter 2', text: 'Two');
  const third = Narration(title: 'Chapter 3', text: 'Three');

  late StreamController<SpeechState> events;
  late TestSpeech repository;
  late NarrationSequence queue;
  setUp(() {
    events = StreamController.broadcast(sync: true);
    repository = TestSpeech(stream: events.stream);
    queue = NarrationSequence(repository);
  });
  tearDown(() async {
    await queue.disable();
    await events.close();
  });

  test(
    'queues only the next item, then advances on a matching native event',
    () async {
      final offsets = <int>[];
      await queue.enable(first.id, (offset) async {
        offsets.add(offset);
        return switch (offset) {
          1 => second,
          2 => third,
          _ => null,
        };
      });
      expect(repository.queued, [(first.id, second)]);
      events.add(SpeechState(chapterId: first.id, phase: SpeechPhase.speaking));
      expect(offsets, [1]);
      events.add(
        SpeechState(chapterId: second.id, phase: SpeechPhase.preparing),
      );
      events.add(
        SpeechState(chapterId: second.id, phase: SpeechPhase.speaking),
      );
      await pumpEventQueue();
      expect(offsets, [1, 2]);
      expect(repository.queued, [(first.id, second), (second.id, third)]);
      expect(queue.owns(first.id, second.id), isTrue);
      expect(queue.latest?.chapterId, second.id);
      events.add(SpeechState(chapterId: third.id, phase: SpeechPhase.speaking));
      await pumpEventQueue();
      expect(offsets, [1, 2, 3]);
      expect(repository.queued.length, 2);
      events.add(const SpeechState());
      expect(events.hasListener, isFalse);
    },
  );

  test(
    'late chapter loads cannot revive stopped or replaced playback',
    () async {
      final pending = Completer<Narration?>();
      final loading = queue.enable(first.id, (_) => pending.future);
      await pumpEventQueue();
      events.add(const SpeechState());
      pending.complete(second);
      await loading;
      expect(repository.queued, isEmpty);
      await queue.enable(first.id, (_) async => second);
      await queue.disable();
      expect(repository.queued.last, (first.id, null));
      expect(events.hasListener, isFalse);
    },
  );

  test(
    'a missing or unreadable next chapter leaves the active chapter playing',
    () async {
      await queue.enable(
        first.id,
        (_) async => throw StateError('No connection'),
      );
      expect(repository.queued, isEmpty);
      expect(repository.actions, isEmpty);
      expect(queue.loadFailed, isTrue);
      await queue.disable();
      await queue.enable(
        first.id,
        (_) async => const Narration(title: 'Empty', text: ' '),
      );
      expect(repository.queued, isEmpty);
      expect(queue.loadFailed, isTrue);
    },
  );
}
