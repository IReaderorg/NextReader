import 'dart:io' show Platform;

import '../domain/server_session.dart';
import 'ios_speech.dart';
import 'platform_speech.dart';
import 'speech_backend_interface.dart';

SpeechBackend createSpeechBackend(
  ServerSession servers, {
  int Function(bool remote)? mergeLimit,
}) => Platform.isIOS
    ? iosSpeech(servers, mergeLimit: mergeLimit)
    : PlatformSpeech(servers: servers, mergeLimit: mergeLimit);
