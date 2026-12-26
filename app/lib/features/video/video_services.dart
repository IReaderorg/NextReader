import 'data/engine_media_downloads.dart';
import 'data/engine_playback_history.dart';
import 'domain/playback_history.dart';
import 'domain/offline_media.dart';
import 'data/engine_subtitles.dart';
import 'data/video_destination_stub.dart'
    if (dart.library.io) 'data/video_destination_native.dart';
import 'domain/subtitles.dart';
import 'domain/video_destination.dart';

const SubtitleReader subtitleReader = EngineSubtitles();
final MediaDownloads mediaDownloads = EngineMediaDownloads();
final PlaybackHistory videoHistory = EnginePlaybackHistory();
final VideoDestinationClient? videoDestinations = createVideoDestinations();
