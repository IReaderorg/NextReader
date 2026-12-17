import 'package:flutter/foundation.dart';

import 'data/platform_speech.dart';
import 'data/listening_store.dart';
import 'domain/listening_preferences.dart';
import 'domain/playback.dart';
import 'domain/voices.dart';
import 'domain/speech.dart';
import 'domain/narration_sequence.dart';

bool get speechSupported =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.windows);

final _device = PlatformSpeech();
final SpeechRepository speechRepository = _device;
VoiceRepository? get voiceRepository => speechSupported ? _device : null;
final speechSequence = NarrationSequence(
  speechRepository,
  transitions: _device.feed.transitions,
);

Stream<SpeechState> get passiveSpeech => _device.feed.passive;

final listeningPreferences = ListeningPreferences(LocalListeningStore());

Future<void> leavingSpeechReader(Narration chapter) async {
  final active = _device.feed.latest;
  if (active == null) return;
  final id = chapter.id;
  await listeningPreferences.leave(
    speechRepository,
    active,
    matches:
        active.chapterId == id || speechSequence.owns(id, active.chapterId),
  );
}
