import 'package:flutter/foundation.dart';

import '../../bridge/engine.dart' show useTestStores;
import 'data/audio_studio_store.dart';
import 'data/listening_store.dart';
import 'data/server_synthesis.dart';
import 'data/speech_backend.dart';
import 'data/speech_keys.dart';
import 'domain/audio_studio.dart';
import 'domain/listening_preferences.dart';
import 'domain/narration_sequence.dart';
import 'domain/playback.dart';
import 'domain/server_session.dart';
import 'domain/speech.dart';
import 'domain/speech_server.dart';
import 'domain/voices.dart';

export 'data/server_synthesis.dart' show findSpokenText;

export 'domain/audio_studio.dart';

bool get speechSupported =>
    kIsWeb ||
    defaultTargetPlatform == TargetPlatform.android ||
    defaultTargetPlatform == TargetPlatform.iOS ||
    defaultTargetPlatform == TargetPlatform.windows;

bool get speechServersSupported => speechSupported;

@visibleForTesting
AudioStudioStore? testAudioStudioStore;
@visibleForTesting
SpeechProbe Function()? testSpeechProbe;

final speechServers = ServerSession(ServerSynthesis());
final _profiles = EngineAudioStudioStore();
AudioStudioStore get audioStudioStore =>
    useTestStores && testAudioStudioStore != null
    ? testAudioStudioStore!
    : _profiles;

SpeechProbe createSpeechProbe() => useTestStores && testSpeechProbe != null
    ? testSpeechProbe!()
    : ServerSynthesis();
SpeechCache createSpeechCache() => ServerSynthesis();
SpeechDiscovery createSpeechDiscovery() => ServerSynthesis();
SpeechKeys get speechKeys => deviceSpeechKeys;
final SpeechBackend _device = createSpeechBackend(
  speechServers,
  mergeLimit: (remote) {
    final prefs = listeningPreferences.value;
    return remote ? prefs.remoteMerge : prefs.nativeMerge;
  },
);
final SpeechRepository speechRepository = _device;
VoiceRepository? get voiceRepository => speechSupported ? _device : null;
final speechSequence = NarrationSequence(
  speechRepository,
  transitions: _device.feed.transitions,
);

Stream<SpeechState> get passiveSpeech => _device.feed.passive;

final listeningPreferences = ListeningPreferences(LocalListeningStore());
