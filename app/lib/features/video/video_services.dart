import 'data/engine_media_downloads.dart';
import 'domain/offline_media.dart';
import 'data/engine_subtitles.dart';
import 'data/video_destination_stub.dart'
    if (dart.library.io) 'data/video_destination_native.dart';
import 'domain/subtitles.dart';
import 'domain/video_destination.dart';

const SubtitleReader subtitleReader = EngineSubtitles();
final MediaDownloads mediaDownloads = EngineMediaDownloads();
final VideoDestinationClient? videoDestinations = createVideoDestinations();
