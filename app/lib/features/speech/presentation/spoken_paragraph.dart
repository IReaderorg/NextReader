import 'package:flutter/services.dart' show TextRange;

import '../domain/speech.dart';
import '../speech_services.dart';

Stream<TextRange?> spokenParagraphs(Narration chapter) =>
    paragraphHighlights(chapter, passiveSpeech);

/// Offsets refer to UTF-16 in the exact displayed text (including replacements).
Stream<TextRange?> paragraphHighlights(
  Narration chapter,
  Stream<SpeechState> events,
) {
  final id = chapter.id;
  final text = chapter.text;
  TextRange? previous;
  final newline = RegExp(r'[\r\n\u2028\u2029]');
  return events.map<TextRange?>((state) {
    if (state.chapterId != id ||
        (state.phase != SpeechPhase.speaking &&
            state.phase != SpeechPhase.paused)) {
      return null;
    }
    final offset = state.offset ?? (state.progress * text.length).round();
    if (offset < 0 || offset >= text.length) return null;
    final old = previous;
    if (old != null && old.start <= offset && offset < old.end) return old;
    final start = text.lastIndexOf(newline, offset) + 1;
    final end = text.indexOf(newline, start);
    final raw = text.substring(start, end < 0 ? text.length : end);
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final first = start + raw.indexOf(trimmed);
    return previous = TextRange(start: first, end: first + trimmed.length);
  }).distinct();
}
