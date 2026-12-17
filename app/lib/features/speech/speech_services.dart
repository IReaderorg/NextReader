import 'package:flutter/foundation.dart';

import 'data/android_speech.dart';
import 'domain/playback.dart';

bool get speechSupported =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

SpeechRepository createSpeechRepository() => AndroidSpeech();
