import 'package:flutter/foundation.dart';

import 'data/platform_speech.dart';
import 'data/server_synthesis.dart';
import 'domain/server_session.dart';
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

final speechServers = ServerSession(ServerSynthesis());
final _device = PlatformSpeech(servers: speechServers);
final SpeechRepository speechRepository = _device;
VoiceRepository? get voiceRepository => speechSupported ? _device : null;
final speechSequence = NarrationSequence(
  speechRepository,
  transitions: _device.feed.transitions,
);

Stream<SpeechState> get passiveSpeech => _device.feed.passive;

final listeningPreferences = ListeningPreferences(LocalListeningStore());
