import 'package:flutter/services.dart' show TextRange;

import '../domain/speech.dart';
import '../domain/passage.dart';
import '../domain/listening_preferences.dart';
import '../speech_services.dart';

Stream<TextRange?> spokenParagraphs(Narration chapter) => paragraphHighlights(
  chapter,
  passiveSpeech,
  preferences: listeningPreferences,
);

/// Offsets refer to UTF-16 in the exact displayed text (including replacements).
Stream<TextRange?> paragraphHighlights(
  Narration chapter,
  Stream<SpeechState> events, {
  ListeningPreferences? preferences,
}) {
  final id = chapter.id;
  final passages = SpeechPassages(chapter.text);
  final updates = Stream<SpeechState>.multi((sink) {
    SpeechState? latest;
    final playback = events.listen(
      (state) {
        latest = state;
        sink.add(state);
      },
      onDone: sink.close,
      onError: sink.addError,
    );
    final changes = preferences?.changes.listen((_) {
      if (latest case final state?) sink.add(state);
    });
    sink.onCancel = () async {
      await changes?.cancel();
      await playback.cancel();
    };
  });
  return updates.map<TextRange?>((state) {
    if (preferences?.value.highlight == false ||
        state.chapterId != id ||
        (state.phase != SpeechPhase.speaking &&
            state.phase != SpeechPhase.paused)) {
      return null;
    }
    final offset =
        state.offset ?? (state.progress * chapter.text.length).round();
    final range = passages.highlightAt(
      offset,
      state.mergedEnd,
      sentence: preferences?.value.sentences == true,
    );
    return range == null ? null : TextRange(start: range.start, end: range.end);
  }).distinct();
}
