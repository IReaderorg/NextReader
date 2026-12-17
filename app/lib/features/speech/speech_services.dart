import 'package:flutter/foundation.dart';

import 'data/platform_speech.dart';
import 'domain/playback.dart';
import 'domain/narration_sequence.dart';

bool get speechSupported =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.windows);

final SpeechRepository speechRepository = PlatformSpeech();
final speechSequence = NarrationSequence(speechRepository);
