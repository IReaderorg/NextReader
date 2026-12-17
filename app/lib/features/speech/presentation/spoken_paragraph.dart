import 'package:flutter/services.dart' show TextRange;

import '../domain/speech.dart';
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
  final text = chapter.text;
  TextRange? previous;
  final newline = RegExp(r'[\r\n\u2028\u2029]');
  final terminal = RegExp(r'''[.!?؟。！？]+[’”»"')\]]*(?=\s|$)|[。！？]''');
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
      previous = null;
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
    final offset = state.offset ?? (state.progress * text.length).round();
    if (offset < 0 || offset >= text.length) return null;
    final old = previous;
    if (old != null && old.start <= offset && offset < old.end) return old;
    var start = text.lastIndexOf(newline, offset) + 1;
    final end = text.indexOf(newline, start);
    var limit = end < 0 ? text.length : end;
    if (preferences?.value.sentences == true) {
      final origin = start;
      for (final match in terminal.allMatches(text.substring(origin, limit))) {
        final boundary = match.end + origin;
        if (boundary > offset) {
          limit = boundary;
          break;
        }
        start = boundary;
      }
    }
    final raw = text.substring(start, limit);
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final first = start + raw.indexOf(trimmed);
    return previous = TextRange(start: first, end: first + trimmed.length);
  }).distinct();
}
