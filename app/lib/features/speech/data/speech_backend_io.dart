import '../domain/server_session.dart';
import 'platform_speech.dart';
import 'speech_backend_interface.dart';

SpeechBackend createSpeechBackend(
  ServerSession servers, {
  int Function(bool remote)? mergeLimit,
}) =>
    PlatformSpeech(servers: servers, mergeLimit: mergeLimit);
