import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter/services.dart' show TextRange;

import '../domain/speech.dart';
import '../domain/passage.dart';
import '../domain/listening_preferences.dart';
import '../speech_services.dart';

// Only the covered reader's passive highlights are suspended. Keep no
// chapter text, routes or playback handles in this shared visibility signal.
final _covered = ValueNotifier<List<(int, int, bool)>>(const []);

Future<T> withReaderHighlightsHidden<T>(
  int bookId,
  int index,
  bool remember,
  Future<T> Function() open,
) async {
  final key = (bookId, index, remember);
  _covered.value = [..._covered.value, key];
  try {
    return await open();
  } finally {
    _covered.value = List.of(_covered.value)..remove(key);
  }
}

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
  return Stream<TextRange?>.multi((sink) {
    SpeechState? latest;
    final key = (chapter.bookId, chapter.chapterIndex, chapter.remember);
    var hidden = _covered.value.contains(key);
    SpokenRange? shown;
    var published = false;
    void refresh() {
      final state = latest;
      if (hidden || state == null || sink.isClosed) return;
      SpokenRange? range;
      if (preferences?.value.highlight != false &&
          state.chapterId == id &&
          (state.phase == SpeechPhase.speaking ||
              state.phase == SpeechPhase.paused)) {
        final offset =
            state.offset ?? (state.progress * chapter.text.length).round();
        range = passages.highlightAt(
          offset,
          state.mergedEnd,
          sentence: preferences?.value.sentences == true,
        );
      }
      // Filter before enqueuing. Native word callbacks within one spoken
      // passage need neither another stream event nor another TextRange.
      if (published && shown == range) return;
      published = true;
      shown = range;
      sink.add(
        range == null ? null : TextRange(start: range.start, end: range.end),
      );
    }

    void visibilityChanged() {
      final next = _covered.value.contains(key);
      if (next == hidden) return;
      hidden = next;
      refresh();
    }

    _covered.addListener(visibilityChanged);
    final playback = events.listen(
      (state) {
        // Pausing a subscription would buffer every word while the player
        // is on top. Reconcile only the last position or stop on return.
        latest = state;
        refresh();
      },
      onDone: sink.close,
      onError: sink.addError,
    );
    final changes = preferences?.changes.listen((_) => refresh());
    sink.onCancel = () async {
      _covered.removeListener(visibilityChanged);
      await Future.wait<void>([
        playback.cancel(),
        if (changes != null) changes.cancel(),
      ]);
    };
  });
}
