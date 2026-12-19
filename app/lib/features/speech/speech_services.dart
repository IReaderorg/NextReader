import 'package:flutter/foundation.dart';

import 'data/audio_studio_store.dart';
import 'data/listening_store.dart';
import 'data/server_synthesis.dart';
import 'data/speech_backend.dart';
import 'data/waveform.dart' show validateWave;
import 'domain/audio_studio.dart';
import 'domain/listening_preferences.dart';
import 'domain/narration_sequence.dart';
import 'domain/playback.dart';
import 'domain/server_session.dart';
import 'domain/speech.dart';
import 'domain/voices.dart';

export 'domain/audio_studio.dart';

bool get speechSupported =>
    kIsWeb ||
    defaultTargetPlatform == TargetPlatform.android ||
    defaultTargetPlatform == TargetPlatform.windows;

bool get speechServersSupported => !kIsWeb && speechSupported;

final speechSynthesis = ServerSynthesis(validate: validateWave);
final speechServers = ServerSession(speechSynthesis);
final AudioStudioStore audioStudioStore = SharedPreferencesAudioStudioStore();
final SpeechBackend _device = createSpeechBackend(speechServers);
final SpeechRepository speechRepository = _device;
VoiceRepository? get voiceRepository => speechSupported ? _device : null;
final speechSequence = NarrationSequence(
  speechRepository,
  transitions: _device.feed.transitions,
);

Stream<SpeechState> get passiveSpeech => _device.feed.passive;

final listeningPreferences = ListeningPreferences(LocalListeningStore());
