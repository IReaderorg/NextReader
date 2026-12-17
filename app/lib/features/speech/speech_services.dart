import 'package:flutter/foundation.dart';

import 'data/platform_speech.dart';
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
VoiceRepository? get voiceRepository =>
    speechSupported && defaultTargetPlatform == TargetPlatform.android
    ? _device
    : null;
final speechSequence = NarrationSequence(speechRepository);

Stream<SpeechState> get passiveSpeech => _device.feed.passive;
