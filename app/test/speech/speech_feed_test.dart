import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/speech/domain/speech.dart';
import 'package:nextreader/features/speech/domain/speech_feed.dart';
import 'package:nextreader/features/speech/presentation/spoken_paragraph.dart';

void main() {
  test(
    'passive readers never attach a platform plugin before narration',
    () async {
      expect(
        await spokenParagraphs(const Narration(title: 'T', text: 'Hello'))
            .first,
        isNull,
      );
    },
  );

  test('only matching chapters follow speech, skip duplicate ranges and replay after reopening', () async {
    const chapter = Narration(title: 'T', text: '🪶 left\r\n  right  \nlast');
    const other = Narration(title: 'T', text: 'Other');
    final native = StreamController<SpeechState>.broadcast(sync: true);
    final feed = SpeechFeed(native.stream);
    final events = <TextRange?>[];
    final watching = paragraphHighlights(
      chapter,
      feed.passive,
    ).listen(events.add);
    expect(native.hasListener, isFalse);
    final active = feed.changes.listen((_) {});
    expect(native.hasListener, isTrue);
    SpeechState update(int at) => SpeechState(
      chapterId: chapter.id,
      phase: SpeechPhase.speaking,
      offset: at,
    );
    native.add(update(3));
    native.add(update(4));
    native.add(update(13));
    await Future<void>.delayed(Duration.zero);
    expect(events, [
      null,
      const TextRange(start: 0, end: 7),
      const TextRange(start: 11, end: 16),
    ]);
    expect(await paragraphHighlights(other, feed.passive).first, isNull);
    expect(await paragraphHighlights(chapter, feed.passive).first, events.last);
    await active.cancel();
    native.add(update(19));
    native.add(const SpeechState());
    await Future<void>.delayed(Duration.zero);
    expect(events.last, isNull);
    expect(events[events.length - 2], const TextRange(start: 19, end: 23));
    await watching.cancel();
    await native.close();
  });
}
