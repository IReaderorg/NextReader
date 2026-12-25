import 'listening_book.dart';
import 'narration_sequence.dart';
import 'speech.dart';

/// Prepare a replacement off the playback path. A slow translation or settings
/// edit must never restart a stopped player or replace a different chapter.
class ChangeNarrationText {
  const ChangeNarrationText(this.source, this.sequence);
  final ListeningBook source;
  final NarrationSequence sequence;

  Future<Narration?> call({
    required int offset,
    required Narration before,
    required SpeechState playback,
    required bool Function() active,
    required bool automatic,
    required bool translated,
    String? added,
    bool rulesChanged = false,
  }) async {
    if (!active()) return null;
    final replacement = await source.edition(
      offset,
      useTranslation: translated,
      translation: added,
      clearTranslation: rulesChanged,
    );
    if (!active()) return null;
    final chapter = replacement.narration;
    final playing = playback.actionFor(before) != SpeechAction.start;
    final queue = automatic && !translated;
    void accept() => source.activate(replacement, rulesChanged: rulesChanged);
    if (playing && before.id != chapter.id) {
      final switched = await sequence.replace(
        origin: source.opened.id,
        after: before.id,
        target: chapter,
        offset: offset,
        active: active,
        load: source.load,
        automatic: queue,
        onAccepted: accept,
      );
      if (!switched) return null;
    } else {
      accept();
      if (playing) {
        await sequence.enable(
          chapter.id,
          source.load,
          current: playback,
          origin: source.opened.id,
          offset: offset,
          automatic: queue,
          selected: chapter,
        );
      }
    }
    return chapter;
  }
}
