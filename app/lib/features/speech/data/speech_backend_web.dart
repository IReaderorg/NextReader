import '../domain/server_session.dart';
import 'server_synthesis.dart';
import 'speech_backend_interface.dart';
import 'web_audio_output_web.dart';
import 'web_server_playback.dart';
import 'web_speech_controller.dart';
import 'web_speech_driver_web.dart';

SpeechBackend createSpeechBackend(
  ServerSession servers, {
  int Function(bool remote)? mergeLimit,
}) => WebSpeechController(
  BrowserSpeechDriver(),
  mergeLimit: mergeLimit,
  server: WebServerPlayback(servers, BrowserAudioOutput(), speechPassageEnds),
);
