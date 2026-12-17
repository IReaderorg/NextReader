import 'package:flutter/services.dart';

import '../domain/playback.dart';
import '../domain/speech.dart';

final class PlatformSpeech implements SpeechRepository {
  static const _channel = MethodChannel('dev.nextreader.app/speech');
  static const _events = EventChannel('dev.nextreader.app/speech/state');
  static final _changes = _events.receiveBroadcastStream().map(decode);

  @override
  Stream<SpeechState> get changes => _changes;

  Map<String, String> _chapter(Narration chapter) => {
    'id': chapter.id,
    'title': chapter.title,
    'text': chapter.text,
  };

  @override
  Future<void> play(Narration chapter) =>
      _channel.invokeMethod<void>('start', _chapter(chapter));

  @override
  Future<void> enqueue(String afterId, Narration? chapter) =>
      _channel.invokeMethod<void>('enqueue', {
        'afterId': afterId,
        if (chapter != null) ..._chapter(chapter),
      });

  @override
  Future<void> command(SpeechAction action) =>
      _channel.invokeMethod<void>(action.name);

  @override
  Future<void> configure({
    double? rate,
    double? pitch,
    String? voice,
    int? minutes,
  }) => _channel.invokeMethod<void>('configure', {
    'rate': ?rate,
    'pitch': ?pitch,
    'voice': ?voice,
    'minutes': ?minutes,
  });

  static SpeechState decode(Object? event) {
    if (event is! Map<Object?, Object?>) {
      return const SpeechState(phase: SpeechPhase.failed);
    }
    final values = event['voices'];
    final voices = <String, String>{};
    if (values is Map<Object?, Object?>) {
      for (final entry in values.entries) {
        final key = entry.key;
        final value = entry.value;
        if (key is String && value is String) voices[key] = value;
      }
    }
    return SpeechState(
      phase: SpeechPhase.values.firstWhere(
        (it) => it.name == event['phase'],
        orElse: () => SpeechPhase.failed,
      ),
      chapterId: event['id'] as String?,
      title: event['title'] as String? ?? '',
      progress: ((event['progress'] as num?) ?? 0).clamp(0, 1).toDouble(),
      pitch: ((event['pitch'] as num?) ?? 1).clamp(.5, 2).toDouble(),
      canPrevious: event['canPrevious'] == true,
      canNext: event['canNext'] == true,
      hasPosition: event['hasPosition'] == true,
      rate: ((event['rate'] as num?) ?? 1).clamp(.5, 2).toDouble(),
      voice: event['voice'] as String? ?? '',
      voices: voices,
      minutes: (event['minutes'] as int?) ?? 0,
      error: event['error'] as String?,
    );
  }
}
