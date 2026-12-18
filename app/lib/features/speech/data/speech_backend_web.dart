import '../domain/server_session.dart';
import 'speech_backend_interface.dart';
import 'web_speech_controller.dart';
import 'web_speech_driver_web.dart';

SpeechBackend createSpeechBackend(ServerSession servers) =>
    WebSpeechController(BrowserSpeechDriver());
