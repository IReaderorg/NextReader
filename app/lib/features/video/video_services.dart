import 'data/engine_media_downloads.dart';
import 'data/engine_playback_history.dart';
import 'domain/playback_history.dart';
import 'domain/offline_media.dart';
import 'data/engine_subtitles.dart';
import 'data/online_subtitles.dart';
import 'data/skip_markers_service.dart';
import 'data/video_destination_stub.dart'
    if (dart.library.io) 'data/video_destination_native.dart';
import 'data/video_quality_store.dart';
import 'domain/subtitles.dart';
import 'domain/video_destination.dart';

export 'data/online_subtitles.dart' show OnlineSubtitleHit;
export 'data/skip_markers_service.dart'
    show mergePlaybackMarkers, parseAniSkipMarkers;

const SubtitleReader subtitleReader = EngineSubtitles();
final MediaDownloads mediaDownloads = EngineMediaDownloads();
final PlaybackHistory videoHistory = EnginePlaybackHistory();
final VideoDestinationClient? videoDestinations = createVideoDestinations();
const VideoQualityStore videoQualityStore = VideoQualityStore();
const OnlineSubtitleClient onlineSubtitles = OnlineSubtitleClient();
const SkipMarkersService skipMarkers = SkipMarkersService();
