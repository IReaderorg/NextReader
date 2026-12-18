import '../domain/server_session.dart';
import 'platform_speech.dart';
import 'speech_backend_interface.dart';

SpeechBackend createSpeechBackend(ServerSession servers) =>
    PlatformSpeech(servers: servers);
