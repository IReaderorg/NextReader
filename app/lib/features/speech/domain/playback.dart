import 'speech.dart';

abstract interface class SpeechRepository {
  Stream<SpeechState> get changes;
  Future<void> play(Narration chapter, {int? offset});
  Future<bool> seekTo(String id, int offset);
  Future<void> enqueue(String afterId, Narration? chapter);
  Future<bool> switchChapter(String afterId, Narration chapter);
  Future<void> command(SpeechAction action);
  Future<void> configure({
    double? rate,
    double? pitch,
    String? voice,
    int? minutes,
  });
}

/// Optional hint telling the native speech service whether a live player
/// screen is currently visible so background word-offset IPC can be throttled.
abstract interface class SpeechUiLifecycle implements SpeechRepository {
  void setUiActive(bool active);
}

/// Only native playback that can reject a stale chapter and any remote
/// renderer or network voice at the point of enqueue implements this port.
abstract interface class LocalSpeechQueue implements SpeechRepository {
  SpeechState? get latestSpeech;
  Future<bool> enqueueLocal(String afterId, Narration? chapter);
}

/// A device can answer this without loading or sending a chapter. Unavailable
/// state and unscoped legacy positions must not authorize automatic playback.
abstract interface class BookListeningPositions {
  Future<bool> hasBookPosition(Narration chapter);
}

typedef OlderListeningPosition = ({int offset, bool ambiguous});

/// Device-local, read-only recovery. Browsers have no native listening store.
abstract interface class OlderListeningPositions implements SpeechRepository {
  Future<bool> hasPreviousPosition(Narration chapter);
  Future<OlderListeningPosition?> previousPosition(Narration chapter);
}

class ToggleNarration {
  const ToggleNarration(this.repository);
  final SpeechRepository repository;

  Future<void> call(
    Narration chapter,
    SpeechState state, {
    bool continued = false,
    int? offset,
  }) async {
    final action = state.actionFor(chapter, continued: continued);
    if (action == SpeechAction.start) {
      if (chapter.text.trim().isEmpty) throw ArgumentError('Empty chapter');
      return repository.play(chapter, offset: offset);
    }
    return repository.command(action);
  }
}
