import 'package:flutter/foundation.dart';

import 'data/platform_speech.dart';
import 'domain/playback.dart';

bool get speechSupported =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.windows);

SpeechRepository createSpeechRepository() => PlatformSpeech();
