import '../domain/playback.dart';
import '../domain/speech_feed.dart';
import '../domain/voices.dart';

abstract interface class SpeechBackend
    implements SpeechRepository, VoiceRepository {
  SpeechFeed get feed;
}
