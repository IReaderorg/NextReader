import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb, listEquals, mapEquals;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/controls.dart';
import '../../../design/motion.dart';
import '../../../design/reading_bottom_bar.dart'
    show ReadingControlTray, readingOverlayBorderColor;
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../platform/video_pip.dart';
import '../../../shared/domain/numbers.dart' show positiveInteger;
import '../../security/security_controller.dart';
import '../../sources/domain/source_video.dart';
import '../../speech/presentation/sleep_timer.dart' show SleepTimerTile;
import '../domain/offline_media.dart'
    show CaptionDownloads, OfflineEpisode, OfflineMediaError;
import '../domain/playback_history.dart';
import '../domain/subtitles.dart';
import '../domain/video_quality_profile.dart';
import '../video_services.dart';
import 'mx_player_overlay.dart';
import 'offline_media_page.dart';
import 'subtitle_controls.dart';
import 'video_redirect.dart';
import 'video_timeline.dart';
import 'video_storyboard.dart';
import 'video_surface.dart';
import 'video_player_options.dart';
import 'video_destinations.dart';

export 'offline_media_page.dart' show videoEpisodeNumber;
export 'video_player_options.dart' show EditionInfo;

part 'video_time_entry.dart';

/// Builds the local offline media shelf wired to the offline player route.
/// Used both standalone (from the player) and embedded inside DownloadsPage.
Widget buildOfflineMediaView({
  PlaybackLease? current,
  ReviewVideoRedirect? reviewRedirect,
  bool Function()? sourceCurrent,
  String? title,
  OfflineEpisode? episode,
  String? host,
  Map<int, String> subtitleDownloads = const {},
  bool hasTimeline = false,
  bool Function()? active,
  bool embedded = false,
}) => Builder(
  builder: (shelf) {
    bool allowed(BuildContext owner) =>
        owner.mounted &&
        SecurityScope.maybeOf(owner)?.sealed != true &&
        ReadingScope.maybeOf(owner)?.incognito == false &&
        active?.call() != false &&
        ModalRoute.isCurrentOf(owner) != false;
    return OfflineMediaPage(
      current: current,
      reviewRedirect: reviewRedirect,
      sourceCurrent: sourceCurrent,
      title: title,
      episode: episode,
      host: host,
      hasTimeline: hasTimeline,
      subtitleDownloads: subtitleDownloads,
      embedded: embedded,
      openWithPicker: (item, lease, canChoose, valid) async {
        if (!valid() || !allowed(shelf) || lease.closing) return false;
        final security = SecurityScope.maybeOf(shelf);
        final session = security?.coverSession;
        bool current() =>
            valid() &&
            allowed(shelf) &&
            identical(security, SecurityScope.maybeOf(shelf)) &&
            security?.coverSession == session &&
            WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
        List<String>? tracks;
        final downloads = mediaDownloads;
        if (downloads is CaptionDownloads) {
          try {
            tracks = (await downloads.captionList(
              item.id,
              ticket: lease,
            ))?.languages;
          } on OfflineMediaError {
            // A missing catalog must not stop a playable local file. Avoid
            // guessing the language from a potentially older shelf row.
            if (!shelf.mounted || !current() || lease.closing) return false;
            tracks = const [];
            notify(shelf, shelf.l10n.videoCaptionError);
          }
        }
        if (!shelf.mounted || !current() || lease.closing) return false;
        final route = MaterialPageRoute<bool>(
          builder: (_) => VideoPlayerPage.offline(
            title: item.title,
            offlineAudioOnly: item.audioOnly,
            offlineSubtitle: item.subtitle,
            offlineTracks: tracks,
            canChooseSaved: canChoose,
            lease: lease,
          ),
        );
        final choose = await Navigator.of(shelf).push(route);
        await route.completed;
        return choose == true && canChoose && current();
      },
    );
  },
);

/// Downloads and the player use the same local-only route. Browsing the
/// collection does not require opening a decoder or contacting a provider.
Future<void> showOfflineMedia(
  BuildContext context, {
  PlaybackLease? current,
  ReviewVideoRedirect? reviewRedirect,
  bool Function()? sourceCurrent,
  String? title,
  OfflineEpisode? episode,
  String? host,
  Map<int, String> subtitleDownloads = const {},
  bool hasTimeline = false,
  bool Function()? active,
}) async {
  bool allowed(BuildContext owner) =>
      owner.mounted &&
      SecurityScope.maybeOf(owner)?.sealed != true &&
      ReadingScope.maybeOf(owner)?.incognito == false &&
      active?.call() != false &&
      ModalRoute.isCurrentOf(owner) != false;
  if (!allowed(context)) return;
  await Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => buildOfflineMediaView(
        current: current,
        reviewRedirect: reviewRedirect,
        sourceCurrent: sourceCurrent,
        title: title,
        episode: episode,
        host: host,
        hasTimeline: hasTimeline,
        subtitleDownloads: subtitleDownloads,
        active: active,
      ),
    ),
  );
}

typedef VideoEpisodeLinks = ({
  PlaybackEpisode current,
  PlaybackEpisode? previous,
  PlaybackEpisode? next,
});

/// The episode picker owns the live set of approved and deferred choices.
/// No resolver address or approval token is persisted by the player.
typedef VideoEpisodeOptions = ({
  List<PlaybackEdition> Function() choices,
  Future<bool> Function(BuildContext owner, bool Function() active)? refresh,
});

/// Progressive snapshot of playable streams discovered across providers while
/// the video player is open.
typedef VideoAutoResolveSnapshot = ({
  List<PlaybackEdition> streams,
  int resolvedProviders,
  int totalProviders,
  bool done,
  Object? error,
});

/// Background stream resolver owned by the episode launcher so playback starts
/// on the first working stream while all other providers keep populating the
/// in-player Sources picker.
typedef VideoAutoResolver = Stream<VideoAutoResolveSnapshot> Function();

class VideoPlayerPage extends StatefulWidget {
  const VideoPlayerPage.local({super.key})
    : title = null,
      _requestedTrack = null,
      _requestedLabels = null,
      redirectAccess = null,
      episode = null,
      episodeLinks = null,
      episodeOptions = null,
      autoResolve = null,
      onPreloadNextEpisode = null,
      offlineAudioOnly = false,
      offlineSubtitle = null,
      offlineTracks = null,
      canChooseSaved = false,
      edition = null,
      editions = const [],
      approvedBackups = const [],
      switchEdition = null,
      previewEdition = null,
      expandServer = null,
      lease = null;

  const VideoPlayerPage.offline({
    super.key,
    this.offlineAudioOnly = false,
    this.offlineSubtitle,
    this.offlineTracks,
    this.canChooseSaved = false,
    required String this.title,
    required PlaybackLease this.lease,
  }) : episode = null,
       _requestedTrack = null,
       _requestedLabels = null,
       redirectAccess = null,
       episodeLinks = null,
       episodeOptions = null,
       autoResolve = null,
       onPreloadNextEpisode = null,
       edition = null,
       editions = const [],
       approvedBackups = const [],
       switchEdition = null,
       previewEdition = null,
       expandServer = null;

  const VideoPlayerPage.source({
    super.key,
    int? initialTrack,
    List<String>? initialTrackLabels,
    required String this.title,
    this.episode,
    this.episodeLinks,
    this.episodeOptions,
    required PlaybackEdition this.edition,
    required this.editions,
    this.approvedBackups = const [],
    required this.switchEdition,
    required this.previewEdition,
    this.expandServer,
    this.redirectAccess,
    required PlaybackLease this.lease,
  }) : _requestedTrack = initialTrack,
       _requestedLabels = initialTrackLabels,
       autoResolve = null,
       onPreloadNextEpisode = null,
       offlineAudioOnly = false,
       offlineSubtitle = null,
       offlineTracks = null,
       canChooseSaved = false;

  const VideoPlayerPage.autoResolve({
    super.key,
    required String this.title,
    this.episode,
    this.episodeLinks,
    this.episodeOptions,
    this.editions = const [],
    required VideoAutoResolver this.autoResolve,
    this.onPreloadNextEpisode,
    required this.switchEdition,
    required this.previewEdition,
    this.expandServer,
    this.redirectAccess,
  }) : _requestedTrack = null,
       _requestedLabels = null,
       edition = null,
       approvedBackups = const [],
       lease = null,
       offlineAudioOnly = false,
       offlineSubtitle = null,
       offlineTracks = null,
       canChooseSaved = false;

  final String? title;
  final int? _requestedTrack;
  final List<String>? _requestedLabels;

  /// A backup may have won before the player opened. Keep the original
  /// selection through further switches even if that backup lacks the track.
  int? get initialTrack =>
      _requestedLabels == null ? _requestedTrack : _trackFor(edition);

  int? _trackFor(PlaybackEdition? target) {
    final index = _requestedTrack;
    if (index == null || index < 0) return index;
    final original = _requestedLabels ?? edition?.subtitles;
    if (original == null || index >= original.length || target == null) {
      return -1;
    }
    String normalize(String label) =>
        label.trim().toLowerCase().replaceAll('_', '-');
    final label = normalize(original[index]);
    bool matches(String other) => normalize(other) == label;
    if (label.isEmpty || original.where(matches).length != 1) return -1;
    final tracks = target.subtitles;
    final slot = tracks.indexWhere(matches);
    return slot >= 0 && tracks.lastIndexWhere(matches) == slot ? slot : -1;
  }

  final OfflineEpisode? episode;
  final VideoEpisodeLinks? episodeLinks;
  final VideoEpisodeOptions? episodeOptions;
  final VideoAutoResolver? autoResolve;
  final Future<void> Function(PlaybackEpisode)? onPreloadNextEpisode;
  final bool offlineAudioOnly;
  final String? offlineSubtitle;
  final List<String>? offlineTracks;
  final bool canChooseSaved;
  final PlaybackEdition? edition;
  final List<PlaybackEdition> editions;

  /// Remaining one-use choices from the review for this specific episode.
  final List<PlaybackEdition> approvedBackups;
  final Future<PlaybackLease> Function(PlaybackEdition)? switchEdition;
  final Future<PlaybackEdition> Function(PlaybackEdition, {bool refresh})?
  previewEdition;
  final Stream<List<PlaybackEdition>> Function(BuildContext, PlaybackEdition)?
  expandServer;
  final PlaybackLease? lease;
  final ({bool Function() current, Stream<void> changes})? redirectAccess;

  @override
  State<VideoPlayerPage> createState() => _VideoPlayerPageState();
}

class _VideoPlayerPageState extends State<VideoPlayerPage>
    with WidgetsBindingObserver {
  final _controls = VideoControls();
  final _redirect = VideoRedirectReview();
  StreamSubscription<void>? _redirectChanges;
  late final _captions = SubtitleControls(_controls);
  late PlaybackLease? _lease = widget.lease;
  late PlaybackEdition? _edition = widget.edition;
  // The decoder can outlive the index. Retain the original menu offer
  // separately from any renewed ticket or resolved host.
  late PlaybackEdition? _playingOffer = widget.edition;
  final _timelineState = ValueNotifier<PlaybackTimeline>(const (
    markers: [],
    transcript: [],
    previewIntervalMs: null,
  ));
  PlaybackTimeline get _timeline => _timelineState.value;
  int _timelineRequest = 0;
  bool _timelineKnown = false;
  bool _selected = false;
  bool _switching = false;
  Object? _changingEdition;
  PlaybackLease? _pendingLease;
  bool _sealed = false;
  bool _retired = false;
  bool _unavailable = false;
  bool _theater = false;
  bool _sharing = false;
  bool _renew = false;
  bool _renewPending = false;
  Timer? _renewal;
  // In-memory, one-use approvals in the order the viewer chose them.
  final _backups = <PlaybackEdition>[];
  PlaybackProgress? _progress;
  Future<void>? _switchHistory;
  bool _incognito = true;
  bool _opening = false;
  bool _historyUnavailable = false;
  bool _started = false;
  bool _leaving = false;
  int _resumeMs = 0;
  int _historySession = 0;
  bool _showingCaptions = false;
  bool _adjustingCaptions = false;
  int _timeSession = 0;
  ModalRoute<dynamic>? _playerPrompt;
  ModalRoute<dynamic>? _captionRoute;
  VoidCallback? _dismissRecovery;

  // In-player CloudStream-style background provider resolver state.
  StreamSubscription<VideoAutoResolveSnapshot>? _autoSub;
  List<PlaybackEdition> _autoStreams = const [];
  int _autoResolvedProviders = 0;
  int _autoTotalProviders = 0;
  bool _autoResolving = false;
  bool _autoStarting = false;
  bool _preloadedNext = false;
  int _autoGeneration = 0;
  int? _preferredSubtitleTrack;
  String? _preferredSubtitleLang;
  bool _hardwareDecoding = true;
  VideoPlayerBackend _playerBackend = VideoPlayerBackend.native;
  int _audioBoost = 100;
  bool _autoSkipIntro = false;
  bool _autoFallbackActive = false;
  int _autoSubtitleRequest = 0;
  bool _pipSupported = false;
  bool _inPipMode = VideoPip.active.value;
  bool? _lastPipPlaying;
  bool? _lastPipAutoEnter;
  int _lastPipWidth = 16;
  int _lastPipHeight = 9;
  bool _hasAudioFocus = false;
  bool _pausedByAudioFocus = false;
  StreamSubscription<String>? _pipActionsSub;
  StreamSubscription<String>? _audioFocusSub;
  final Set<String> _autoSkippedMarkers = <String>{};
  VideoQualityCap _qualityCap = VideoQualityCap.auto;
  final Set<String> _autoTriedIds = <String>{};
  final ValueNotifier<int> _autoUpdates = ValueNotifier<int>(0);

  bool get _offline =>
      widget.autoResolve == null &&
      widget.lease != null &&
      widget.edition == null;
  bool get _privacyBlocked => _sealed || _offline && _incognito;

  List<PlaybackEdition> get _editions {
    if (_autoStreams.isNotEmpty) return _autoStreams;
    return widget.episodeOptions?.choices() ?? widget.editions;
  }

  bool get _hasAlternatives =>
      widget.switchEdition != null &&
      widget.previewEdition != null &&
      (_autoResolving ||
          _editions.any(
            (item) => item.deferred
                ? widget.expandServer != null
                : !_isPlayingOffer(item),
          ));

  bool get _canShowSources =>
      widget.switchEdition != null &&
      widget.previewEdition != null &&
      (widget.autoResolve != null || _hasAlternatives);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (_edition case final initial?) {
      for (final backup in widget.approvedBackups) {
        if (_backups.length == videoBackupLimit) break;
        if (canBackUp(backup, initial) &&
            _stillOffered(backup) &&
            !_backups.any((row) => row.id == backup.id)) {
          _backups.add(backup);
        }
      }
    }
    _captions.addListener(_captionState);
    _controls.trackChanges.addListener(_autoCaptions);
    if (widget.lease == null &&
        widget.autoResolve == null &&
        supportsFloatingVideoOverlay) {
      _controls.hudState.addListener(_localMediaChanged);
    }
    _controls.sleep.addListener(_sleepChanged);
    _redirectChanges = widget.redirectAccess?.changes.listen((_) {
      if (!mounted || _leaving || _retired || _authorized) return;
      _retireActions();
      _forgetSession();
      setState(() {
        _retired = true;
        _renewPending = _renew = false;
      });
      unawaited(_release());
    });
    unawaited(_loadPlayerPreferences());
    VideoPip.active.addListener(_pipChanged);
    _pipActionsSub = VideoPip.actions.listen(_onPipAction);
    _audioFocusSub = VideoPip.audioFocus.listen(_onAudioFocus);
    unawaited(_checkPipSupport());
    if (widget.autoResolve != null) {
      _startAutoResolve();
    }
    _controls.hudState.addListener(_onHudChanged);
  }

  void _onHudChanged() {
    if (!mounted) return;
    _checkPreloadNext();
    _syncPipState();
    _syncAudioFocus();
    _checkAutoSkipIntro();
  }

  void _checkPreloadNext() {
    if (_preloadedNext || _leaving || _retired) return;
    final next = _episodeLinks?.next;
    final preload = widget.onPreloadNextEpisode;
    if (next == null || preload == null) return;
    final hud = _controls.hudState.value;
    if (hud.durationMs > 60000 && hud.positionMs >= hud.durationMs * 0.85) {
      _preloadedNext = true;
      unawaited(preload(next));
    }
  }

  void _syncPipState({bool forceOff = false}) {
    if (!_pipSupported) return;
    final hud = _controls.hudState.value;
    final audioOnly = _edition?.audioOnly ?? widget.offlineAudioOnly;
    final allow = !forceOff && !_leaving && !_retired && !_sealed && !audioOnly;
    final playing = allow && hud.playing;
    final autoEnter = playing && _selected;
    final w = hud.videoWidth > 0 && hud.videoHeight > 0 ? hud.videoWidth : 16;
    final h = hud.videoWidth > 0 && hud.videoHeight > 0 ? hud.videoHeight : 9;
    if (playing == _lastPipPlaying &&
        autoEnter == _lastPipAutoEnter &&
        w == _lastPipWidth &&
        h == _lastPipHeight) {
      return;
    }
    _lastPipPlaying = playing;
    _lastPipAutoEnter = autoEnter;
    _lastPipWidth = w;
    _lastPipHeight = h;
    unawaited(
      VideoPip.updateState(
        playing: playing,
        autoEnter: autoEnter,
        width: w,
        height: h,
      ),
    );
  }

  void _syncAudioFocus({bool forceAbandon = false}) {
    final playing =
        !forceAbandon &&
        !_leaving &&
        !_retired &&
        !_sealed &&
        _controls.hudState.value.playing;
    if (playing) {
      _pausedByAudioFocus = false;
      if (!_hasAudioFocus) {
        _hasAudioFocus = true;
        unawaited(VideoPip.setAudioFocus(true));
      }
    } else if (_hasAudioFocus && (forceAbandon || !_pausedByAudioFocus)) {
      _hasAudioFocus = false;
      _pausedByAudioFocus = false;
      unawaited(VideoPip.setAudioFocus(false));
    }
  }

  void _onAudioFocus(String event) {
    if (!mounted || _leaving || _retired || _sealed || !_controls.ready) return;
    switch (event) {
      case 'transient':
        if (_controls.hudState.value.playing) {
          _pausedByAudioFocus = true;
          unawaited(_controls.pause().catchError((Object _) {}));
        }
      case 'loss':
        _pausedByAudioFocus = false;
        _hasAudioFocus = false;
        if (_controls.hudState.value.playing) {
          unawaited(_controls.pause().catchError((Object _) {}));
        }
      case 'gain':
        if (_pausedByAudioFocus) {
          _pausedByAudioFocus = false;
          unawaited(_controls.play().catchError((Object _) {}));
        }
    }
  }

  void _onPipAction(String action) {
    if (!mounted || _leaving || _retired || _sealed || !_controls.ready) return;
    switch (action) {
      case 'toggle':
        unawaited(_controls.togglePlayback().catchError((Object _) {}));
      case 'rewind':
        unawaited(_controls.seekBy(-10000).catchError((Object _) {}));
      case 'forward':
        unawaited(_controls.seekBy(10000).catchError((Object _) {}));
    }
  }

  void _checkAutoSkipIntro() {
    if (!_autoSkipIntro ||
        _leaving ||
        _retired ||
        _sealed ||
        !_controls.ready) {
      return;
    }
    final hud = _controls.hudState.value;
    if (!hud.playing || !hud.seekable || hud.live) return;
    if (hud.skipKind != 'intro' && hud.skipKind != 'recap') return;
    if (hud.skipEndMs <= hud.positionMs + 1500) return;
    final key = '${hud.skipKind}:${hud.skipEndMs}';
    if (!_autoSkippedMarkers.add(key)) return;
    final fromMs = hud.positionMs;
    unawaited(_controls.seekTo(hud.skipEndMs).catchError((Object _) {}));
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    final s = context.l10n;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 4),
          content: Text(
            hud.skipKind == 'recap'
                ? s.listeningSkipRecap
                : s.listeningSkipIntro,
          ),
          action: SnackBarAction(
            label: s.undo,
            onPressed: () {
              if (mounted && _controls.ready) {
                unawaited(_controls.seekTo(fromMs).catchError((Object _) {}));
              }
            },
          ),
        ),
      );
  }

  void _pipChanged() {
    final active = VideoPip.active.value;
    if (mounted && active != _inPipMode) {
      setState(() => _inPipMode = active);
    }
  }

  Future<void> _checkPipSupport() async {
    final supported = await VideoPip.isSupported();
    if (mounted && supported != _pipSupported) {
      setState(() => _pipSupported = supported);
      _syncPipState();
    }
  }

  void _enterPip() {
    _syncPipState();
    unawaited(VideoPip.enter(width: _lastPipWidth, height: _lastPipHeight));
  }

  Future<void> _rememberIntroAtCurrentPosition() async {
    final workTitle = widget.episode?.workTitle.trim() ?? '';
    if (workTitle.isEmpty || _incognito) return;
    final posMs = _controls.hudState.value.positionMs;
    if (posMs < 15000 || posMs > 600000) return;
    final startMs = posMs > 95000 ? posMs - 85000 : 0;
    await skipMarkers.saveSeriesIntro(
      workTitle,
      startMs: startMs,
      endMs: posMs,
    );
    if (!mounted) return;
    final current = _timelineState.value;
    final updated = mergePlaybackMarkers(current.markers, [
      (startMs: startMs, endMs: posMs, kind: 'intro'),
    ]);
    _timelineState.value = (
      markers: updated,
      transcript: current.transcript,
      previewIntervalMs: current.previewIntervalMs,
    );
    setState(() {});
  }

  Future<void> _loadPlayerPreferences() async {
    final results = await Future.wait<Object?>([
      videoQualityStore.load(),
      videoQualityStore.loadPreferredSubtitleLanguage(),
      videoQualityStore.loadHardwareDecoding(),
      videoQualityStore.loadAudioBoost(),
      videoQualityStore.loadAutoSkipIntro(),
      videoQualityStore.loadPlayerBackend(),
    ]);
    if (!mounted) return;
    final cap = results[0] as VideoQualityCap;
    final subLang = results[1] as String?;
    final hwDec = results[2] as bool;
    final boost = results[3] as int;
    final autoSkip = results[4] as bool;
    final backend = results[5] as VideoPlayerBackend;
    final changed =
        cap != _qualityCap ||
        subLang != _preferredSubtitleLang ||
        hwDec != _hardwareDecoding ||
        boost != _audioBoost ||
        autoSkip != _autoSkipIntro ||
        backend != _playerBackend;
    if (!changed) return;
    setState(() {
      _qualityCap = cap;
      _preferredSubtitleLang = subLang;
      _hardwareDecoding = hwDec;
      _audioBoost = boost;
      _autoSkipIntro = autoSkip;
      _playerBackend = backend;
      if (_autoStreams.isNotEmpty) {
        _autoStreams = rankVideoStreams(_autoStreams, cap: _qualityCap);
      }
    });
    if (_controls.ready) {
      unawaited(_controls.setHardwareDecoding(hwDec).catchError((Object _) {}));
      unawaited(_controls.setAudioBoost(boost).catchError((Object _) {}));
    }
    _autoUpdates.value++;
    if (subLang != null && _selected) _autoCaptions();
  }

  void _setAutoSkipIntro(bool enabled) {
    if (_autoSkipIntro == enabled) return;
    setState(() => _autoSkipIntro = enabled);
    unawaited(videoQualityStore.saveAutoSkipIntro(enabled));
    if (enabled) _checkAutoSkipIntro();
  }

  Future<void> _setQualityCap(VideoQualityCap cap) async {
    if (_qualityCap == cap) return;
    setState(() {
      _qualityCap = cap;
      if (_autoStreams.isNotEmpty) {
        _autoStreams = rankVideoStreams(_autoStreams, cap: _qualityCap);
      }
    });
    _autoUpdates.value++;
    await videoQualityStore.save(cap);
  }

  Future<void> _setPreferredSubtitleLang(String? code) async {
    final clean = code?.trim().toLowerCase();
    final normalized = (clean == null || clean.isEmpty) ? null : clean;
    if (_preferredSubtitleLang == normalized) return;
    setState(() => _preferredSubtitleLang = normalized);
    _autoUpdates.value++;
    await videoQualityStore.savePreferredSubtitleLanguage(normalized);
    if (mounted && _selected) _autoCaptions();
  }

  void _setHardwareDecoding(bool enabled) {
    if (_hardwareDecoding == enabled) return;
    setState(() => _hardwareDecoding = enabled);
    unawaited(_controls.setHardwareDecoding(enabled).catchError((Object _) {}));
    unawaited(videoQualityStore.saveHardwareDecoding(enabled));
  }

  void _setPlayerBackend(VideoPlayerBackend next) {
    if (_playerBackend == next) return;
    final pos = _controls.hudState.value.positionMs;
    setState(() {
      if (pos > 0) _resumeMs = pos;
      _playerBackend = next;
    });
    unawaited(videoQualityStore.savePlayerBackend(next));
  }

  void _setAudioBoost(int percent) {
    final clamped = percent.clamp(100, 200);
    if (_audioBoost == clamped) return;
    setState(() => _audioBoost = clamped);
    unawaited(_controls.setAudioBoost(clamped).catchError((Object _) {}));
    unawaited(videoQualityStore.saveAudioBoost(clamped));
  }

  void _startAutoResolve() {
    final resolver = widget.autoResolve;
    if (resolver == null) return;
    unawaited(_autoSub?.cancel());
    final gen = ++_autoGeneration;
    _autoTriedIds.clear();
    _autoStreams = const [];
    _autoResolvedProviders = 0;
    _autoTotalProviders = 0;
    _autoResolving = true;
    _autoStarting = false;
    if (_lease == null) _opening = true;
    _autoUpdates.value++;
    _autoSub = resolver().listen(
      (snapshot) {
        if (!mounted || gen != _autoGeneration || _leaving || _retired) return;
        setState(() {
          _autoStreams = rankVideoStreams(snapshot.streams, cap: _qualityCap);
          _autoResolvedProviders = snapshot.resolvedProviders;
          _autoTotalProviders = snapshot.totalProviders;
          _autoResolving = !snapshot.done;
          if (snapshot.done && _lease == null && !_autoStarting) {
            _opening = false;
          }
        });
        _autoUpdates.value++;
        if (_lease == null && !_autoStarting && _autoStreams.isNotEmpty) {
          unawaited(_tryNextAutoStream(gen));
        } else if (_lease != null &&
            !_autoFallbackActive &&
            !_switching &&
            _controls.hudState.value.hasError &&
            _nextUntestedAutoStream() != null) {
          unawaited(_autoAdvanceAfterFailure());
        }
      },
      onError: (Object _) {
        if (!mounted || gen != _autoGeneration) return;
        setState(() {
          _autoResolving = false;
          if (_lease == null && !_autoStarting) _opening = false;
        });
        _autoUpdates.value++;
      },
      onDone: () {
        if (!mounted || gen != _autoGeneration) return;
        setState(() {
          _autoResolving = false;
          if (_lease == null && !_autoStarting) _opening = false;
        });
        _autoUpdates.value++;
      },
    );
  }

  PlaybackEdition? _nextUntestedAutoStream() {
    for (final item in _autoStreams) {
      if (item.deferred || _autoTriedIds.contains(item.id)) continue;
      if (item.expiresAt?.isAfter(DateTime.now()) == false) continue;
      return item;
    }
    return null;
  }

  Future<void> _tryNextAutoStream(int gen) async {
    if (_autoStarting || _leaving || _retired || widget.switchEdition == null) {
      return;
    }
    _autoStarting = true;
    try {
      while (mounted && gen == _autoGeneration && !_leaving && !_retired) {
        final candidate = _nextUntestedAutoStream();
        if (candidate == null) break;
        _autoTriedIds.add(candidate.id);
        try {
          final lease = await widget.switchEdition!(candidate);
          if (!mounted ||
              gen != _autoGeneration ||
              _leaving ||
              _retired ||
              lease.closing) {
            unawaited(lease.close().catchError((Object _) {}));
            return;
          }
          VideoHostHealth.recordSuccess(candidate.host);
          final previous = _lease;
          setState(() {
            _lease = lease;
            _edition = candidate;
            _playingOffer = candidate;
            _selected = true;
            _opening = _canRemember;
          });
          if (previous != null && !identical(previous, lease)) {
            unawaited(previous.close().catchError((Object _) {}));
          }
          if (_canRemember) {
            unawaited(_openProgress(lease, initial: true));
          }
          _autoUpdates.value++;
          return;
        } catch (_) {
          // Dead or incompatible stream: penalize host & advance to next.
          VideoHostHealth.recordFailure(candidate.host);
        }
      }
    } finally {
      _autoStarting = false;
      if (mounted &&
          gen == _autoGeneration &&
          _lease == null &&
          !_autoResolving) {
        setState(() => _opening = false);
      }
    }
  }

  Future<void> _activateAutoStream(PlaybackEdition choice) async {
    if (!mounted || _leaving || _retired || widget.switchEdition == null)
      return;
    if (_lease != null) {
      await _switch(
        choice,
        tappedHost: choice.deferred ? null : EditionInfo.tappedHost(choice),
      );
      return;
    }
    final gen = _autoGeneration;
    _autoTriedIds.add(choice.id);
    setState(() => _opening = true);
    try {
      final lease = await widget.switchEdition!(choice);
      if (!mounted || gen != _autoGeneration || _leaving || _retired) {
        unawaited(lease.close().catchError((Object _) {}));
        return;
      }
      setState(() {
        _lease = lease;
        _edition = choice;
        _playingOffer = choice;
        _selected = true;
        _opening = _canRemember;
      });
      if (_canRemember) unawaited(_openProgress(lease, initial: true));
      _autoUpdates.value++;
    } catch (error) {
      if (mounted) {
        setState(() => _opening = false);
        notify(context, _failureLabel(context.l10n, error));
      }
    }
  }

  Future<void> _showSourcesSheet() async {
    if (!mounted || _leaving || _retired || !_authorized) return;
    final currentEdition = _edition;
    final tracks = sourceCaptionLabels(
      context.l10n,
      currentEdition?.subtitles ?? const <String>[],
    );
    final result =
        await showModalBottomSheet<
          ({
            PlaybackEdition? edition,
            int? subtitleTrack,
            OnlineSubtitleHit? onlineSubtitle,
            bool openFullSubtitles,
            bool saveOffline,
          })
        >(
          context: context,
          isScrollControlled: true,
          backgroundColor: const Color(0xFF0E1015),
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
          ),
          builder: (sheetCtx) => _CloudStreamSourcesSheet(
            updates: _autoUpdates,
            sources: () => _editions.where((e) => !e.deferred).toList(),
            resolving: () => _autoResolving,
            resolvedCount: () => _autoResolvedProviders,
            totalCount: () => _autoTotalProviders,
            activeEdition: () => _edition,
            subtitleTracks: tracks,
            initialSubtitleTrack: _preferredSubtitleTrack,
            qualityCap: () => _qualityCap,
            onQualityCapChanged: _setQualityCap,
            preferredSubtitleLang: () => _preferredSubtitleLang,
            onPreferredSubtitleLangChanged: _setPreferredSubtitleLang,
            searchQuery: widget.episode?.workTitle ?? widget.title ?? '',
            season: widget.episode?.season,
            episodeNumber: widget.episode?.episode,
            canSaveOffline:
                _lease != null &&
                currentEdition != null &&
                !currentEdition.live &&
                !currentEdition.adaptive &&
                currentEdition.downloadAllowed,
          ),
        );
    if (!mounted || result == null || _leaving || _retired) return;
    if (result.saveOffline) {
      unawaited(_downloads(save: true));
      return;
    }
    if (result.openFullSubtitles) {
      if (_selected) unawaited(_subtitles());
      return;
    }
    if (result.edition != null && result.edition != _edition) {
      await _activateAutoStream(result.edition!);
    }
    if (!mounted || _leaving || _retired) return;
    if (result.onlineSubtitle case final hit?) {
      try {
        final cues = await onlineSubtitles.download(hit);
        if (!mounted || _leaving || _retired) return;
        if (cues.isEmpty) {
          notify(context, context.l10n.videoCaptionError);
        } else {
          await _controls.append(cues, first: true, last: true);
          if (mounted) setState(() => _showingCaptions = true);
        }
      } catch (_) {
        if (mounted) notify(context, context.l10n.videoCaptionError);
      }
      return;
    }
    if (result.subtitleTrack != _preferredSubtitleTrack) {
      _preferredSubtitleTrack = result.subtitleTrack;
      final lease = _lease;
      final edition = _edition;
      if (lease != null && edition != null) {
        if (result.subtitleTrack == -1) {
          _captions.reset();
        } else {
          final reading = ReadingScope.maybeOf(context);
          unawaited(
            _captions.autoSelect(
              preferred: reading?.captionLanguage ?? '',
              initialTrack: result.subtitleTrack,
              strings: context.l10n,
              lease: lease,
              languages: edition.subtitles,
              current: () => mounted && !_leaving && identical(lease, _lease),
            ),
          );
        }
      }
    }
  }

  // Only the transition between the local picker and its video changes
  // pointer ownership. Keep decoder layout out of routine progress updates.
  bool _hasLocalMedia = false;

  void _localMediaChanged() {
    final hasMedia = _controls.hudState.value.hasMedia;
    if (_hasLocalMedia != hasMedia) setState(() => _hasLocalMedia = hasMedia);
  }

  void _sleepChanged() {
    final timer = _controls.sleep.value;
    if (!timer.failed || !_foreground) return;
    final s = context.l10n;
    notify(
      context,
      timer.unconfirmed
          ? s.listeningPlayerPauseUnconfirmed
          : s.listeningPlayerTimerFailed,
    );
  }

  void _captionState() {
    if (!mounted || _privacyBlocked || _showingCaptions == _captions.visible) {
      return;
    }
    setState(() => _showingCaptions = _captions.visible);
  }

  void _playerAction(String action) {
    if (!mounted ||
        _leaving ||
        _retired ||
        _sealed ||
        _unavailable ||
        ModalRoute.isCurrentOf(context) == false) {
      return;
    }
    switch (action) {
      case 'back':
        if (_theater) {
          setState(() => _theater = false);
        } else {
          unawaited(Navigator.of(context).maybePop());
        }
      case 'captions' when _theater && _selected && _foreground:
        unawaited(_subtitles());
      case 'options' when _theater && _selected && _foreground:
        unawaited(_actions());
      case 'nextEpisode' when _selected && _foreground:
        if (_offline && widget.canChooseSaved) {
          unawaited(_leavePlayer(choose: true));
        } else {
          unawaited(_returnToEpisode(_episodeLinks?.next));
        }
      case 'trackFailed' when _foreground:
        notify(context, context.l10n.videoUnavailable);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sealed = SecurityScope.maybeOf(context)?.sealed == true;
    final reading = ReadingScope.maybeOf(context);
    if (_sealed || _started && _incognito != (reading?.incognito ?? true)) {
      _retireActions();
    }
    if (_started && _incognito != (reading?.incognito ?? true)) {
      _captions.privacyChanged();
    }
    _incognito = reading?.incognito ?? true;
    if (_incognito || _sealed) _forgetSession();
    if (!_started) {
      _started = true;
      if (!_sealed && reading != null) {
        _controls.initialCaptionStyle(
          reading.captionSize,
          reading.captionContrast,
        );
      }
      final lease = _lease;
      if (lease != null && _canRemember) {
        _opening = true;
        unawaited(_openProgress(lease, initial: true));
      }
    }
    if (_privacyBlocked && !_retired) {
      _renewal?.cancel();
      _captions.reset(clear: false);
      _selected = false;
      if (_lease != null) {
        _retired = true;
        unawaited(_release());
      }
    }
  }

  bool get _canRemember =>
      mounted &&
      !_sealed &&
      !_retired &&
      !_incognito &&
      !_unavailable &&
      _edition?.live != true &&
      _edition?.seekable != false;

  void _forgetSession() {
    ++_historySession;
    _progress?.cancel();
    _progress = null;
    _switchHistory = null;
    _resumeMs = 0;
    _opening = false;
    _historyUnavailable = false;
  }

  Future<void> _openProgress(
    PlaybackLease lease, {
    bool initial = false,
  }) async {
    final session = ++_historySession;
    bool active() =>
        _canRemember && session == _historySession && identical(lease, _lease);
    PlaybackProgress? progress;
    try {
      progress = await videoHistory
          .open(
            lease,
            allowed: active,
            onSaveFailure: () {
              if (mounted && active()) {
                notify(context, context.l10n.videoHistoryIssue);
              }
            },
          )
          .timeout(const Duration(milliseconds: 1500));
    } catch (_) {
      // A late position must not seek over the user's choice or turn the
      // beginning of a saved file into a fresh checkpoint.
      if (_offline && initial && active() && !lease.closing) {
        setState(() {
          _forgetSession();
          _historyUnavailable = true;
        });
        return;
      }
      if (mounted && !_leaving && active() && !lease.closing) {
        notify(context, context.l10n.videoHistoryIssue);
      }
    }
    if (!active() || lease.closing) {
      progress?.cancel();
      if (mounted && session == _historySession && _opening) {
        setState(() => _opening = false);
      }
      return;
    }
    final sessionProgress = progress;
    if (sessionProgress != null) {
      lease.beforeClose = () async {
        // A chooser or pending lookup still has the old decoder. The
        // surface itself rejects samples during an actual decoder swap.
        try {
          if (active() && _controls.ready) {
            await _controls.flushProgress();
          }
          await sessionProgress.drain();
        } finally {
          sessionProgress.cancel();
        }
      };
    }
    setState(() {
      _opening = false;
      _progress = sessionProgress;
      if (initial) _resumeMs = sessionProgress?.resumeMs ?? 0;
    });
  }

  // A quality switch leaves the decoder mounted while the new checkpoint
  // opens. A second switch or a user exit can arrive before its first frame
  // with onProgress attached. Share that one bounded open and frame.
  Future<void> _attachHistory(PlaybackLease lease) async {
    await _openProgress(lease);
    if (!mounted || !identical(lease, _lease) || lease.closing) return;
    if (_progress != null) {
      await WidgetsBinding.instance.endOfFrame.timeout(
        const Duration(milliseconds: 350),
        onTimeout: () {},
      );
    }
    if (identical(lease, _lease)) _switchHistory = null;
  }

  void _remember(int positionMs, int durationMs, bool ended) {
    if (_canRemember) _progress?.sample(positionMs, durationMs, ended);
  }

  VideoEpisodeLinks? get _episodeLinks =>
      _edition?.live == false &&
          _edition?.replay == false &&
          !_leaving &&
          !_retired &&
          !_sealed &&
          !_unavailable
      ? widget.episodeLinks
      : null;

  String _episodeLabel(AppStrings labels, PlaybackEpisode episode) {
    final number = videoEpisodeNumber(labels, episode.season, episode.episode);
    final title = episode.title.trim();
    if (title.isEmpty) return number ?? widget.title ?? labels.videoEpisodes;
    return number == null || title == number
        ? title
        : labels.readerOptionValue(number, title);
  }

  Future<void> _returnToEpisode(PlaybackEpisode? target) async {
    final lease = _lease;
    if (target == null ||
        lease == null ||
        _episodeLinks == null ||
        !_foreground) {
      return;
    }
    _captions.pauseTranslation();
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final private = _incognito;
    final generation = _timeSession;
    _renewal?.cancel();
    setState(() => _leaving = true);
    // Keep the active decoder mounted through the final checkpoint. This
    // lease can differ from the original one after a quality change.
    unawaited(_controls.pause().catchError((Object _) {}));
    try {
      if (_switchHistory != null) await _switchHistory;
      await lease.close();
    } catch (_) {
      if (!mounted) return;
      if (ModalRoute.isCurrentOf(context) == true) {
        if (!_sealed && !identical(lease, widget.lease)) {
          notify(context, context.l10n.videoUnavailable);
        }
        Navigator.of(context).pop();
      } else {
        setState(() => _retired = true);
      }
      return;
    }
    if (!mounted) return;
    if (ModalRoute.isCurrentOf(context) != true) {
      setState(() => _retired = true);
      return;
    }
    final valid =
        !_sealed &&
        !_retired &&
        !_unavailable &&
        generation == _timeSession &&
        _authorized &&
        private == _incognito &&
        identical(security, SecurityScope.maybeOf(context)) &&
        session == security?.coverSession &&
        security?.sealed != true &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    Navigator.of(context).pop<String>(valid ? target.key : null);
  }

  void _retryPosition() {
    final lease = _lease;
    if (!_historyUnavailable ||
        !_canRemember ||
        lease == null ||
        lease.closing) {
      return;
    }
    setState(() {
      _historyUnavailable = false;
      _opening = true;
    });
    unawaited(_openProgress(lease, initial: true));
  }

  Future<void> _leavePlayer({bool choose = false}) async {
    if (_leaving ||
        choose &&
            (!widget.canChooseSaved ||
                !_offline ||
                !_foreground ||
                _privacyBlocked ||
                !_selected)) {
      return;
    }
    _captions.pauseTranslation();
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    setState(() => _leaving = true);
    // Keep the decoder mounted through the bounded final checkpoint, even
    // on routes without a transition animation.
    try {
      await _release(userExit: true);
    } finally {
      if (mounted && ModalRoute.isCurrentOf(context) == true) {
        if (choose &&
            !_privacyBlocked &&
            !_retired &&
            !_unavailable &&
            identical(security, SecurityScope.maybeOf(context)) &&
            session == security?.coverSession &&
            security?.sealed != true &&
            WidgetsBinding.instance.lifecycleState ==
                AppLifecycleState.resumed) {
          Navigator.pop(context, true);
        } else {
          Navigator.pop(context);
        }
      } else if (mounted) {
        setState(() => _retired = true);
      }
    }
  }

  Future<void> _release({bool userExit = false}) async {
    _syncPipState(forceOff: true);
    _syncAudioFocus(forceAbandon: true);
    // An open sheet lives above the player route. Retire it with the lease,
    // not on every interruption (a file picker can background the app).
    final panel = _captionRoute;
    _captionRoute = null;
    if (panel != null) _dismissPrompt(panel);
    _redirect.cancel();
    _renewal?.cancel();
    // Pause before a cancelled decoder swap can restore its play intent.
    // Lock and decoder failure can retire a ticket without a route pop.
    if (_lease?.closing != true && _controls.ready) {
      unawaited(_controls.pause().catchError((Object _) {}));
    }
    _discardEdition();
    _captions.pauseTranslation();
    try {
      // Revocation, lock and disposal must never wait for a history lookup.
      if (userExit && _switchHistory != null) await _switchHistory;
      await _lease?.close();
    } catch (_) {
      // The launching page also awaits this same close and reports failure.
    }
  }

  void _item() {
    if (!mounted ||
        _sealed ||
        _retired ||
        _leaving ||
        _unavailable ||
        _lease?.closing == true) {
      return;
    }
    // The first decoder handshake selects the item that was just reviewed.
    // A subsequent item or document replacement invalidates its approvals.
    if (_selected) _retireActions();
    _autoSkippedMarkers.clear();
    _captions.reset(clear: false);
    if (!_selected) setState(() => _selected = true);
    _syncPipState();
    _autoCaptions();
    unawaited(_loadTimeline());
  }

  void _autoCaptions() {
    final lease = _lease;
    final edition = _edition;
    final explicitTrack =
        identical(lease, widget.lease) && edition == widget.edition
        ? widget.initialTrack
        : widget._trackFor(edition);
    bool current() =>
        _foreground &&
        _selected &&
        !_incognito &&
        !_adjustingCaptions &&
        _authorized &&
        identical(lease, _lease) &&
        identical(edition, _edition) &&
        edition?.expiresAt?.isAfter(DateTime.now()) != false;
    if (!current()) return;
    final reading = ReadingScope.maybeOf(context);
    final languages =
        edition?.subtitles ?? widget.offlineTracks ?? [?widget.offlineSubtitle];
    final prefLang = _preferredSubtitleLang;
    final matchedPref = explicitTrack == null
        ? matchPreferredSubtitleTrack(languages, prefLang)
        : null;
    final effectiveInitial = explicitTrack ?? matchedPref;
    if (reading != null || effectiveInitial != null) {
      unawaited(
        _captions.autoSelect(
          preferred: (prefLang != null && prefLang != 'off')
              ? prefLang
              : (reading?.captionLanguage ?? ''),
          initialTrack: effectiveInitial,
          strings: context.l10n,
          lease: lease,
          languages: languages,
          current: current,
        ),
      );
    }
    if (effectiveInitial == null &&
        prefLang != null &&
        prefLang != 'off' &&
        lease != null &&
        !_offline) {
      unawaited(_autoFetchOnlineSubtitle(lease, edition, prefLang, current));
    }
  }

  Future<void> _autoFetchOnlineSubtitle(
    PlaybackLease lease,
    PlaybackEdition? edition,
    String langCode,
    bool Function() current,
  ) async {
    final query = (widget.episode?.workTitle ?? widget.title ?? '').trim();
    if (query.isEmpty) return;
    final req = ++_autoSubtitleRequest;
    try {
      final hits = await onlineSubtitles.search(
        query: query,
        season: widget.episode?.season,
        episode: widget.episode?.episode,
      );
      if (!mounted || req != _autoSubtitleRequest || !current()) return;
      final hit = hits
          .where(
            (h) =>
                matchesOnlineSubtitleLanguage(h.language, h.display, langCode),
          )
          .firstOrNull;
      if (hit == null) return;
      final cues = await onlineSubtitles.download(hit);
      if (!mounted ||
          req != _autoSubtitleRequest ||
          !current() ||
          cues.isEmpty ||
          !_controls.ready) {
        return;
      }
      await _controls.append(cues, first: true, last: true);
      if (mounted && req == _autoSubtitleRequest && current()) {
        setState(() => _showingCaptions = true);
      }
    } catch (_) {
      // Best-effort online subtitle fallback never interrupts playback.
    }
  }

  Future<void> _loadTimeline() async {
    final lease = _lease;
    if (lease == null) return;
    final request = ++_timelineRequest;
    try {
      final result = await subtitleReader.timeline(lease.address);
      if (mounted &&
          request == _timelineRequest &&
          !_unavailable &&
          !_leaving &&
          !_privacyBlocked &&
          !_retired &&
          !lease.closing &&
          identical(lease, _lease)) {
        // The caption sheet listens directly for a late transcript. Only
        // changed marker spans need to update the player's inline controls.
        final before = _timeline.markers;
        _timelineKnown = true;
        _timelineState.value = result;
        if (!identical(before, result.markers) &&
            (before.isNotEmpty || result.markers.isNotEmpty)) {
          setState(() {});
        }
      }
    } catch (_) {
      // Chapter markers are optional. Playback and picked tracks remain available.
    }
    final workTitle = widget.episode?.workTitle.trim() ?? '';
    if (workTitle.isNotEmpty && !_incognito) {
      try {
        final extra = await skipMarkers.lookupMarkers(
          workTitle: workTitle,
          episode: widget.episode?.episode,
          allowNetwork: !_offline,
        );
        if (mounted &&
            extra.isNotEmpty &&
            request == _timelineRequest &&
            !_unavailable &&
            !_leaving &&
            !_privacyBlocked &&
            !_retired &&
            !lease.closing &&
            identical(lease, _lease)) {
          final current = _timelineState.value;
          final merged = mergePlaybackMarkers(current.markers, extra);
          if (merged.length != current.markers.length) {
            _timelineState.value = (
              markers: merged,
              transcript: current.transcript,
              previewIntervalMs: current.previewIntervalMs,
            );
            setState(() {});
          }
        }
      } catch (_) {}
    }
  }

  // Sheets live on their own route and can outlast the player's contents
  // during a privacy change. Never leave a saved transcript behind.
  Future<T?> _panel<T>(Widget child) => sheet<T>(context, _panelContent(child));

  Widget _panelContent(Widget child) => !_offline
      ? child
      : Builder(
          builder: (context) {
            final private = ReadingScope.maybeOf(context)?.incognito != false;
            final locked = SecurityScope.maybeOf(context)?.sealed == true;
            if (private || locked || _retired || _lease?.closing != false) {
              return ListTile(
                title: Text(context.l10n.videoOfflineBlocked),
                trailing: const CloseButton(),
              );
            }
            return child;
          },
        );

  Future<void> _showTimeline() async {
    final lease = _lease;
    final timeline = _timeline;
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final private = _incognito;
    // The sheet covers the player route while its decoder remains on stage.
    bool current() =>
        _active &&
        !_switching &&
        !_sharing &&
        !_privacyBlocked &&
        private == _incognito &&
        identical(lease, _lease) &&
        lease?.closing != true &&
        identical(timeline.transcript, _timeline.transcript) &&
        security?.sealed != true &&
        security?.coverSession == session &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    Future<int> readPosition() async {
      if (!current()) throw StateError('Inactive timeline');
      final sample = await _controls.playbackWindow();
      if (!current() ||
          sample.durationMs == 0 && sample.positionMs == 0 ||
          sample.durationMs > 0 && sample.positionMs > sample.durationMs) {
        throw StateError('Unavailable playback position');
      }
      return sample.positionMs;
    }

    int? initial;
    if (_captions.cues.isEmpty && timeline.transcript.isNotEmpty) {
      try {
        initial = await readPosition();
      } catch (_) {
        // A missing decoder sample still leaves the transcript readable.
      }
    }
    if (!mounted || !_foreground || !current()) return;
    final position = await _panel<int>(
      VideoTimelineSheet(
        captions: _captions,
        timeline: timeline,
        initialPositionMs: initial,
        readPosition: readPosition,
        allowTranscriptFollow: lease != null && _edition?.live != true,
        seekable: _edition?.seekable ?? true,
      ),
    );
    if (_foreground &&
        current() &&
        _edition?.seekable != false &&
        position != null) {
      await _controls.seekTo(position);
    }
    if (mounted && _renewPending) _resumeRenewal();
  }

  // The decoder lays out native cues and the seek controls in its own
  // viewport. Keep that whole viewport clear while adjusting a track.
  Size _captionSpace(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final padding = MediaQuery.viewPaddingOf(context);
    final width = size.width - padding.horizontal;
    final height = size.height - padding.vertical;
    if (width >= 720 && height >= 240 && width >= height) {
      return Size((width * .4).clamp(320.0, 420.0).toDouble(), 0);
    }
    if (height >= Space.tablet) {
      return Size(0, (height * .44).clamp(260.0, 460.0).toDouble());
    }
    return Size.zero;
  }

  Future<void> _captionPanel(Widget panel) async {
    if (_captionSpace(context) == Size.zero) {
      await _panel<void>(panel);
      return;
    }
    final content = _panelContent(panel);
    final route = DialogRoute<void>(
      context: context,
      useSafeArea: false,
      barrierColor: Colors.transparent,
      builder: (context) {
        final space = _captionSpace(context);
        final beside = space.width > 0;
        return SafeArea(
          maintainBottomViewPadding: true,
          child: Align(
            alignment: beside
                ? AlignmentDirectional.centerEnd
                : Alignment.bottomCenter,
            child: SizedBox(
              width: beside ? space.width : double.infinity,
              height: space.height > 0 ? space.height : double.infinity,
              child: Material(
                color: Theme.of(context).colorScheme.surfaceContainerLow,
                child: Semantics(
                  scopesRoute: true,
                  explicitChildNodes: true,
                  namesRoute: true,
                  label: context.l10n.videoCaptions,
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 620),
                      child: content,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
    setState(() => _adjustingCaptions = true);
    try {
      await Navigator.of(context).push(route);
      await route.completed;
    } finally {
      if (mounted) setState(() => _adjustingCaptions = false);
    }
  }

  Future<void> _subtitles() async {
    if (!_foreground || _adjustingCaptions) return;
    _captions.manualSelection();
    final reading = ReadingScope.maybeOf(context);
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final private = _incognito;
    final lease = _lease;
    final embeddedNames = _controls.trackNames();
    final edition = _edition;
    await _captionPanel(
      ValueListenableBuilder<PlaybackTimeline>(
        valueListenable: _timelineState,
        builder: (context, timeline, _) {
          final route = ModalRoute.of(context)!;
          if (!mounted ||
              _retired ||
              _leaving ||
              _unavailable ||
              !_authorized ||
              !identical(lease, _lease)) {
            _dismissPrompt(route);
            return const SizedBox.shrink();
          }
          _captionRoute = route;
          return SubtitlePanel(
            controls: _captions,
            lease: lease,
            sourceExpiresAt: edition?.expiresAt,
            reviewRedirect: lease?.canReviewRedirect == true && edition != null
                ? (owner, current) async {
                    if (!mounted ||
                        !identical(lease, _lease) ||
                        edition != _edition ||
                        !_authorized ||
                        !current()) {
                      return false;
                    }
                    // Bind to the explicit tap, including a new attempt after
                    // the system file picker returned to the same open sheet.
                    final until = _captions.reviewDeadline(edition.expiresAt);
                    if (until == null) return false;
                    final review = _reviewAction(offerUntil: until);
                    return review != null && await review(owner, current);
                  }
                : null,
            seekable: _edition?.seekable,
            canSelect: () =>
                mounted &&
                !_leaving &&
                !_retired &&
                !_unavailable &&
                !_sealed &&
                !_switching &&
                _authorized &&
                identical(lease, _lease) &&
                private == _incognito &&
                security?.coverSession == session &&
                security?.sealed != true,
            canSaveAppearance: _incognito || security == null || reading == null
                ? null
                : (sheet) =>
                      _active &&
                      !_incognito &&
                      !_switching &&
                      identical(lease, _lease) &&
                      lease?.closing != true &&
                      !security.sealed &&
                      security.coverSession == session &&
                      identical(security, SecurityScope.maybeOf(sheet)) &&
                      !reading.incognito &&
                      identical(reading, ReadingScope.maybeOf(sheet)),
            offline: _offline,
            languages:
                _edition?.subtitles ??
                widget.offlineTracks ??
                [?widget.offlineSubtitle],
            embeddedNames: embeddedNames,
            showAlternatives:
                _edition != null && !_edition!.live && !_edition!.replay,
            transcript: timeline.transcript,
          );
        },
      ),
    );
    _captionRoute = null;
    if (mounted && _renewPending) _resumeRenewal();
  }

  Future<void> _downloads({bool save = false}) async {
    if (_sealed || _retired || _switching || _offline) return;
    final generation = _timeSession;
    final lease = _lease;
    final edition = _edition;
    if (save &&
        (lease?.closing != false ||
            edition?.downloadAllowed != true ||
            edition?.adaptive == true ||
            edition?.live == true ||
            edition?.replay == true)) {
      return;
    }
    try {
      await _controls.pause();
      if (_progress != null) {
        // The saved edition may share this episode's checkpoint.
        await _controls.flushProgress();
        await _progress?.drain().timeout(const Duration(milliseconds: 1500));
      }
    } catch (_) {
      if (mounted && !_sealed) notify(context, context.l10n.videoHistoryIssue);
      return;
    }
    if (!mounted ||
        _leaving ||
        _sealed ||
        _retired ||
        _switching ||
        generation != _timeSession ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed ||
        (save &&
            (!identical(lease, _lease) ||
                lease?.closing != false ||
                edition != _edition)) ||
        ModalRoute.isCurrentOf(context) == false) {
      return;
    }
    final sameEdition = _editionSession();
    await showOfflineMedia(
      context,
      current: save ? lease : null,
      reviewRedirect: save ? _reviewAction() : null,
      sourceCurrent: !save
          ? null
          : () =>
                sameEdition() &&
                _authorized &&
                edition?.expiresAt?.isAfter(DateTime.now()) != false,
      title: widget.title,
      episode: save ? widget.episode : null,
      host: save ? edition?.host : null,
      hasTimeline:
          save &&
          (!_timelineKnown ||
              _timeline.transcript.isNotEmpty ||
              _timeline.markers.isNotEmpty),
      subtitleDownloads: save
          ? edition?.subtitleDownloads ?? const {}
          : const {},
      active: () =>
          mounted && !_sealed && !_incognito && !_retired && !_leaving,
    );
    if (mounted && _renewPending) _resumeRenewal();
  }

  bool get _active =>
      mounted &&
      !_leaving &&
      !_sealed &&
      !_retired &&
      !_unavailable &&
      _controls.ready;
  bool get _onScreen =>
      _active &&
      _lease?.closing != true &&
      videoPageFocused &&
      ModalRoute.of(context)?.isCurrent == true;
  bool get _foreground =>
      _onScreen && !_switching && !_sharing && !_redirect.busy;

  bool get _authorized => widget.redirectAccess?.current() != false;

  ReviewVideoRedirect? _reviewAction({DateTime? offerUntil}) {
    final lease = _lease;
    final edition = _edition;
    if (lease == null || !lease.canReviewRedirect || edition == null) {
      return null;
    }
    final valid = _editionSession();
    return (owner, current) async {
      bool active() => valid() && !_switching && _authorized && current();
      final approved = await _redirect.review(
        owner,
        lease,
        expiresAt: offerUntil ?? edition.expiresAt,
        current: active,
        explicit: offerUntil == null,
      );
      return approved == true && active();
    };
  }

  void _retireActions() {
    ++_timeSession;
    _backups.clear();
    _clearRecovery();
    _redirect.cancel();
    final dialog = _playerPrompt;
    _playerPrompt = null;
    if (dialog != null) _dismissPrompt(dialog);
  }

  void _dismissPrompt(ModalRoute<dynamic> dialog) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (dialog.isActive) dialog.navigator?.removeRoute(dialog);
    });
  }

  // A dialog is its own route. Retire the exact review on background, lock
  // or lease loss even when the player is covered by that route.
  bool _trackPrompt(ModalRoute<dynamic> route, bool Function() valid) {
    if (!mounted || !_authorized || !valid()) {
      _dismissPrompt(route);
      return false;
    }
    if (route.isCurrent && !identical(route, _playerPrompt)) {
      _playerPrompt = route;
      unawaited(
        route.popped.then<void>((_) {
          if (identical(route, _playerPrompt)) _playerPrompt = null;
        }),
      );
    }
    return true;
  }

  Future<T?> _editionSheet<T>(bool Function() valid, Widget child) {
    if (widget.edition == null) return _panel<T>(child);
    return sheet<T>(
      context,
      Builder(
        builder: (owner) {
          return _trackPrompt(ModalRoute.of(owner)!, valid)
              ? child
              : const SizedBox.shrink();
        },
      ),
    );
  }

  Future<void> _goToTime(bool Function() current) async {
    if (!current() || _playerPrompt != null) return;
    bool expired() => _edition?.expiresAt?.isAfter(DateTime.now()) == false;
    if (expired()) {
      notify(context, context.l10n.videoExpired);
      return;
    }
    // Keep the surface covered while reading the decoder, including when a
    // local queue has multiple files with identical names or durations.
    final sample = _controls.playbackWindow().catchError(
      (Object _) => (positionMs: 0, durationMs: 0),
    );
    final dialog = DialogRoute<int>(
      context: context,
      builder: (_) => _VideoTimeEntry(sample),
    );
    _playerPrompt = dialog;
    try {
      final target = await Navigator.of(context).push(dialog);
      if (!mounted ||
          target == null ||
          !identical(dialog, _playerPrompt) ||
          !current()) {
        return;
      }
      if (expired()) {
        notify(context, context.l10n.videoExpired);
        return;
      }
      await _controls.seekTo(target);
    } catch (_) {
      if (mounted && identical(dialog, _playerPrompt) && current()) {
        notify(context, context.l10n.videoUnavailable);
      }
    } finally {
      if (identical(dialog, _playerPrompt)) _playerPrompt = null;
    }
  }

  Future<void> _actions() async {
    if (!_foreground) return;
    final edition = _edition;
    final currentEdition = _editionSession();
    final timeSession = _timeSession;
    final track = _captions.timingTrack;
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final lease = _lease;
    final links = _episodeLinks;
    final labels = context.l10n;
    String? label(PlaybackEpisode? item) =>
        item == null ? null : _episodeLabel(labels, item);
    final option = await _editionSheet<PlayerAction>(
      currentEdition,
      PlayerActions(
        sleepTimer: ValueListenableBuilder<PlayerSleep>(
          valueListenable: _controls.sleep,
          builder: (sheet, timer, _) {
            final s = sheet.l10n;
            bool current() =>
                _active &&
                !_sharing &&
                !_switching &&
                identical(lease, _lease) &&
                lease?.closing != true &&
                identical(security, SecurityScope.maybeOf(sheet)) &&
                security?.coverSession == session &&
                security?.sealed != true;
            final problem = timer.unconfirmed || timer.failed;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SleepTimerTile(
                  minutes: timer.minutes,
                  deadline: timer.deadline,
                  onChanged: !current()
                      ? null
                      : (minutes) {
                          if (sheet.mounted &&
                              current() &&
                              ModalRoute.of(sheet)?.isCurrent == true &&
                              WidgetsBinding.instance.lifecycleState ==
                                  AppLifecycleState.resumed) {
                            _controls.setSleep(minutes);
                          }
                        },
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: Space.md,
                    vertical: Space.sm,
                  ),
                  child: Semantics(
                    liveRegion: problem,
                    child: Text(
                      timer.unconfirmed
                          ? s.listeningPlayerPauseUnconfirmed
                          : timer.failed
                          ? s.listeningPlayerTimerFailed
                          : s.listeningPlayerTimerScope,
                      style: Theme.of(sheet).textTheme.bodySmall?.copyWith(
                        color: problem
                            ? Theme.of(sheet).colorScheme.error
                            : null,
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
        canChooseSaved: widget.canChooseSaved,
        episodes: links == null
            ? null
            : (
                previous: label(links.previous),
                current: _episodeLabel(labels, links.current),
                next: label(links.next),
              ),
        edition: edition,
        backups: List.unmodifiable(_backups),
        multiple: _hasAlternatives,
        renew: _renew,
        share: _lease != null && canShareVideo(context, edition),
        hasChapters: _timeline.markers.isNotEmpty,
        hasPreview: _lease != null && (_timeline.previewIntervalMs ?? 0) > 0,
        hasTranscript:
            _timeline.transcript.isNotEmpty || _captions.cues.isNotEmpty,
      ),
    );
    if (!mounted) return;
    if (!_foreground ||
        option == null ||
        timeSession != _timeSession ||
        edition != null && !currentEdition()) {
      if (_renewPending) _resumeRenewal();
      return;
    }
    switch (option) {
      case PlayerAction.chooseSaved:
        return _leavePlayer(choose: true);
      case PlayerAction.episodes:
        return _returnToEpisode(links?.current);
      case PlayerAction.previousEpisode:
        return _returnToEpisode(links?.previous);
      case PlayerAction.nextEpisode:
        return _returnToEpisode(links?.next);
      case PlayerAction.quality:
        await _quality();
      case PlayerAction.goToTime:
        await _goToTime(
          () =>
              _foreground &&
              _selected &&
              !_privacyBlocked &&
              timeSession == _timeSession &&
              track == _captions.timingTrack &&
              identical(lease, _lease) &&
              edition == _edition &&
              edition?.live != true &&
              edition?.seekable != false &&
              identical(security, SecurityScope.maybeOf(context)) &&
              security?.coverSession == session &&
              security?.sealed != true,
        );
      case PlayerAction.timeline:
        await _showTimeline();
      case PlayerAction.storyboard:
        final lease = _lease;
        final interval = _timeline.previewIntervalMs;
        if (lease != null && interval != null && interval > 0) {
          bool active() => !_switching && currentEdition();
          final position = await sheet<int>(
            context,
            VideoStoryboardSheet(
              lease: lease,
              controls: _controls,
              intervalMs: interval,
              seekable: _edition?.seekable == true,
              active: active,
            ),
          );
          if (position != null &&
              active() &&
              _foreground &&
              _edition?.seekable == true) {
            await _controls.seekTo(position);
          }
        }
      case PlayerAction.share:
        await _destination();
      case PlayerAction.reload:
        if (edition != null && edition.lookup != null) {
          await _switch(edition, reload: true);
        }
      case PlayerAction.autoRefresh:
        setState(() => _renew = !_renew);
        _scheduleRenewal();
      case PlayerAction.backup:
        await _quality(backup: true);
      case PlayerAction.save:
        await _downloads(save: true);
    }
    if (mounted && _renewPending) _resumeRenewal();
  }

  Future<void> _destination() async {
    final edition = _edition;
    final lease = _lease;
    if (!_foreground ||
        edition == null ||
        lease == null ||
        !canShareVideo(context, edition)) {
      return;
    }
    final current = _editionSession();
    setState(() => _sharing = true);
    try {
      await _controls.pause();
      if (!current() || !_onScreen) return;
      final at = edition.seekable ? await _controls.positionMs() : 0;
      if (!mounted ||
          !current() ||
          !_onScreen ||
          !canShareVideo(context, edition)) {
        return;
      }
      final resume = await showVideoDestinations(
        context,
        lease: lease,
        edition: edition,
        positionMs: at,
      );
      if (lease.closing && _active) {
        await _controls.pause();
        return;
      }
      if (!mounted) return;
      _controls.checkSleep();
      if (resume &&
          _onScreen &&
          current() &&
          _controls.sleep.value.deadline?.isAfter(DateTime.now()) != false) {
        await _controls.play();
      }
    } catch (_) {
      if (mounted && _onScreen && current()) {
        notify(context, context.l10n.videoUnavailable);
      }
    } finally {
      if (mounted) setState(() => _sharing = false);
    }
  }

  // The chooser covers the player, so check the owning lease and session
  // independently of route visibility. An interruption invalidates the
  // choice even if the same player is back in front when a dialog closes.
  bool Function() _editionSession({bool decoderFocus = false}) {
    final lease = _lease;
    final edition = _edition;
    final generation = _timeSession;
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    return () =>
        _active &&
        generation == _timeSession &&
        lease?.closing == false &&
        identical(lease, _lease) &&
        edition == _edition &&
        (decoderFocus
            ? videoPageFocused
            : WidgetsBinding.instance.lifecycleState ==
                  AppLifecycleState.resumed) &&
        identical(security, SecurityScope.maybeOf(context)) &&
        security?.coverSession == session &&
        security?.sealed != true;
  }

  // An expiring lookup can issue a new ticket, but it must still describe
  // the rendition the user selected. Never substitute a different dub.
  bool _matchesChoice(PlaybackEdition choice, PlaybackEdition resolved) =>
      !resolved.deferred &&
      resolved.host.isNotEmpty &&
      resolved.id == choice.id &&
      resolved.live == choice.live &&
      resolved.replay == choice.replay &&
      resolved.audioOnly == choice.audioOnly &&
      (choice.language == null || choice.language == resolved.language) &&
      (choice.resolution == null || choice.resolution == resolved.resolution) &&
      (choice.edition == null || choice.edition == resolved.edition);

  // A replacement can reuse an ID. A backup must keep the reviewed host,
  // resolver ticket, rendition and permissions, including subtitle rights.
  bool _sameOffer(PlaybackEdition approved, PlaybackEdition row) =>
      _matchesChoice(approved, row) &&
      row.host == approved.host &&
      row.lookup == approved.lookup &&
      row.language == approved.language &&
      row.resolution == approved.resolution &&
      row.edition == approved.edition &&
      row.server == approved.server &&
      row.codec == approved.codec &&
      row.format == approved.format &&
      row.adaptive == approved.adaptive &&
      row.seekable == approved.seekable &&
      row.castAllowed == approved.castAllowed &&
      row.downloadAllowed == approved.downloadAllowed &&
      row.expiresAt == approved.expiresAt &&
      listEquals(row.subtitles, approved.subtitles) &&
      mapEquals(row.subtitleDownloads, approved.subtitleDownloads);

  bool _isPlayingOffer(PlaybackEdition row) {
    final playing = _playingOffer;
    return playing != null && _sameOffer(playing, row);
  }

  bool _stillOffered(PlaybackEdition approved) =>
      _editions.any((row) => _sameOffer(approved, row));

  Future<bool> _refreshEpisode(bool Function() current) async {
    final refresh = widget.episodeOptions?.refresh;
    if (refresh == null || !_foreground || !_authorized || !current()) {
      return false;
    }
    final request = Object();
    bool active() =>
        identical(_changingEdition, request) &&
        current() &&
        _authorized &&
        _onScreen;
    setState(() {
      _changingEdition = request;
      _switching = true;
    });
    try {
      if (!await refresh(context, active) || !active()) return false;
      // Old choices and renewal approvals belonged to the previous index.
      // Leave the current decoder running until an explicit switch commits.
      _renewal?.cancel();
      _renewPending = _renew = false;
      _backups.clear();
      _playingOffer = null;
      _clearRecovery();
      return true;
    } catch (error) {
      if (mounted && active()) {
        notify(context, _failureLabel(context.l10n, error));
      }
      return false;
    } finally {
      if (mounted && identical(_changingEdition, request)) {
        setState(() {
          _changingEdition = null;
          _switching = false;
        });
      }
    }
  }

  Future<PlaybackEdition?> _pickEdition(
    bool Function() current, {
    required bool backup,
    required bool refreshEpisode,
  }) async {
    bool valid() => _foreground && _authorized && current();
    while (mounted && valid()) {
      if (refreshEpisode) {
        if (!await _refreshEpisode(current) || !mounted || !valid()) {
          return null;
        }
        refreshEpisode = false;
      }
      final expand = widget.expandServer;
      final approvals = List<PlaybackEdition>.unmodifiable(_backups);
      final candidates = _editions
          .where(
            (item) => item.deferred
                ? expand != null
                : !backup || !approvals.any((row) => row.id == item.id),
          )
          .toList(growable: false);
      if (candidates.isEmpty && (!backup || approvals.isEmpty)) return null;
      final selectedId = _playingOffer?.id;
      // Even one deferred server must expose its host before the lookup.
      final selected = await _editionSheet<int>(
        current,
        PlayerEditionPicker(
          candidates: candidates,
          backup: backup,
          selectedId: selectedId,
          isPlaying: _isPlayingOffer,
          backups: approvals,
          playing: _edition,
        ),
      );
      if (!mounted || !valid() || selected == null) return null;
      if (selected < 0) {
        final index = -selected - 1;
        if (backup && index < approvals.length) {
          setState(() => _backups.remove(approvals[index]));
        }
        return null;
      }
      if (selected >= candidates.length) return null;
      final choice = candidates[selected];
      if (!_editions.contains(choice)) return null;
      if (!choice.deferred || expand == null) return choice;

      var server = choice;
      final visited = <String>{};
      while (true) {
        if (!visited.add(server.id) || visited.length > 4) return null;
        final tapped = server;
        var chooseAnother = false;
        final alternatives = _editions.any(
          (item) => item != tapped && !_isPlayingOffer(item),
        );
        final resolved = await _editionSheet<PlaybackEdition>(
          current,
          PlayerServerPicker(
            serverHost: EditionInfo.tappedHost(tapped),
            load: (owner) => current() && _authorized
                ? expand(owner, tapped)
                : Stream.error(
                    const PlaybackFailure(PlaybackIssue.permission, null),
                  ),
            selectedId: selectedId,
            isPlaying: _isPlayingOffer,
            backups: approvals,
            playing: _edition,
            backup: backup,
            onSwitch: alternatives ? () => chooseAnother = true : null,
            onRefreshEpisodes: widget.episodeOptions?.refresh == null
                ? null
                : () => refreshEpisode = true,
          ),
        );
        if (!mounted || !valid()) return null;
        if (refreshEpisode || chooseAnother) break;
        if (resolved == null ||
            widget.episodeOptions != null && !_editions.contains(resolved)) {
          return null;
        }
        if (!resolved.deferred) return resolved;
        // The user tapped this specific child in the preceding sheet.
        // Keep the active decoder running until a rendition is selected.
        server = resolved;
      }
    }
    return null;
  }

  Future<void> _quality({
    bool backup = false,
    bool refreshEpisode = false,
  }) async {
    if (!_foreground ||
        !_authorized ||
        widget.switchEdition == null ||
        widget.previewEdition == null) {
      return;
    }
    final current = _editionSession();
    final s = context.l10n;
    final choice = await _pickEdition(
      current,
      backup: backup,
      refreshEpisode: refreshEpisode,
    );
    if (!mounted ||
        !current() ||
        !_foreground ||
        !_authorized ||
        choice == null) {
      return;
    }
    if (!backup) {
      await _switch(
        choice,
        tappedHost: choice.deferred ? null : EditionInfo.tappedHost(choice),
      );
      return;
    }
    final playing = _edition;
    if (playing == null ||
        _backups.length >= videoBackupLimit ||
        _backups.any((row) => row.id == choice.id) ||
        !canBackUp(choice, playing) ||
        !_stillOffered(choice)) {
      notify(context, s.videoUnavailable);
      return;
    }
    final request = Object();
    bool reviewing() =>
        identical(_changingEdition, request) &&
        current() &&
        _authorized &&
        _onScreen;
    setState(() {
      _changingEdition = request;
      _switching = true;
    });
    try {
      final resolved = await widget.previewEdition!(choice);
      if (!mounted || !reviewing()) return;
      if (!_sameOffer(choice, resolved) || !_stillOffered(resolved)) {
        notify(context, s.videoUnavailable);
        return;
      }
      bool expired() => resolved.expiresAt?.isAfter(DateTime.now()) == false;
      if (expired()) {
        notify(context, s.videoExpired);
        return;
      }
      if (!mounted || !reviewing()) return;
      if (expired() || !_stillOffered(resolved)) {
        notify(context, s.videoExpired);
        return;
      }
      setState(() => _backups.add(resolved));
    } catch (error) {
      if (mounted && reviewing()) notify(context, _failureLabel(s, error));
    } finally {
      if (mounted && identical(_changingEdition, request)) {
        setState(() {
          _changingEdition = null;
          _switching = false;
        });
      }
    }
  }

  void _scheduleRenewal() {
    _renewal?.cancel();
    _renewPending = false;
    final expiry = _edition?.expiresAt;
    if (!_renew ||
        expiry == null ||
        _edition?.lookup == null ||
        _edition?.live == true ||
        _edition?.replay == true) {
      return;
    }
    final remaining = expiry.difference(DateTime.now());
    final delay = remaining - const Duration(seconds: 30);
    _renewal = Timer(delay.isNegative ? Duration.zero : delay, () {
      _renewPending = true;
      _resumeRenewal();
    });
  }

  void _resumeRenewal() {
    if (!_renew || !_renewPending || !_foreground) return;
    final edition = _edition;
    if (edition == null) return;
    _renewPending = false;
    unawaited(_switch(edition, renewal: true));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && mounted) {
      _retireActions();
      _captions.pauseTranslation();
      _cancelEdition();
    }
    if (state == AppLifecycleState.resumed && mounted) {
      _controls.checkSleep();
      _resumeRenewal();
    }
  }

  void _cancelEdition() {
    if (_changingEdition == null) return;
    setState(_discardEdition);
  }

  void _discardEdition() {
    if (_changingEdition == null) return;
    _redirect.cancel();
    _changingEdition = null;
    _switching = false;
    _controls.cancelQuality();
    // The old progress drain may still be awaiting disk. Revoke the
    // replacement immediately without touching the playing lease.
    final pending = _pendingLease;
    _pendingLease = null;
    unawaited(pending?.close().catchError((Object _) {}));
  }

  String _failureLabel(AppStrings s, Object error) =>
      VideoLookupIssue.from(error).label(s);

  Future<void> _failedStream() async {
    if (!_foreground || !_authorized) return;
    final lease = _lease;
    final edition = _edition;
    if (lease == null || edition == null) return;
    bool expired() => edition.expiresAt?.isAfter(DateTime.now()) == false;
    if (expired() && edition.lookup != null) {
      _recovery(edition, context.l10n.videoExpired, expired: true);
      return;
    }
    if (lease.canReviewRedirect && !expired()) {
      final valid = _editionSession(decoderFocus: true);
      bool current() =>
          valid() && _authorized && _onScreen && !_sharing && !_switching;
      if (!current()) return;
      final approved = await _redirect.review(
        context,
        lease,
        expiresAt: edition.expiresAt,
        current: current,
      );
      if (!mounted || !current()) return;
      if (approved == false) {
        _renewal?.cancel();
        _renewPending = _renew = false;
        _backups.clear();
        return;
      }
      if (approved == true) {
        try {
          await _controls.retryRedirect();
        } catch (_) {
          if (mounted && current()) {
            _recovery(edition, context.l10n.videoUnavailable);
          }
        }
        return;
      }
    }
    if (_backups.isEmpty || expired() && edition.lookup != null) {
      VideoHostHealth.recordFailure(edition.host);
      if (widget.autoResolve != null && !expired()) {
        final recovered = await _autoAdvanceAfterFailure();
        if (!mounted || recovered) return;
      }
      final s = context.l10n;
      final stale = expired();
      _recovery(
        edition,
        stale ? s.videoExpired : s.videoUnavailable,
        expired: stale,
      );
      return;
    }
    // Consume before awaiting. A missing or expired row must never trigger
    // a lookup, and an interruption ends the whole automatic attempt.
    final current = _editionSession(decoderFocus: true);
    bool active() => current() && _foreground && _authorized;
    var message = context.l10n.videoExpired;
    while (active() && _backups.isNotEmpty) {
      final backup = _backups.removeAt(0);
      if (!canBackUp(backup, edition) || !_stillOffered(backup)) continue;
      try {
        await _switch(backup, fallback: true);
        return;
      } on PlaybackFailure catch (error) {
        if (!mounted || !active()) return;
        message = _failureLabel(context.l10n, error);
      }
    }
    if (mounted && active()) _recovery(edition, message, preferSwitch: true);
  }

  Future<bool> _autoAdvanceAfterFailure() async {
    if (_autoFallbackActive ||
        widget.autoResolve == null ||
        widget.switchEdition == null) {
      return false;
    }
    _autoFallbackActive = true;
    final gen = _autoGeneration;
    try {
      while (mounted &&
          gen == _autoGeneration &&
          !_leaving &&
          !_retired &&
          _foreground &&
          _authorized) {
        final next = _nextUntestedAutoStream();
        if (next == null) return false;
        _autoTriedIds.add(next.id);
        if (widget.previewEdition != null) {
          try {
            await _switch(next, fallback: true);
            if (mounted && _edition?.id == next.id) {
              VideoHostHealth.recordSuccess(next.host);
              return true;
            }
          } catch (_) {}
          VideoHostHealth.recordFailure(next.host);
          continue;
        }
        PlaybackLease? pending;
        try {
          final lease = await widget.switchEdition!(next);
          pending = lease;
          if (!mounted ||
              gen != _autoGeneration ||
              _leaving ||
              _retired ||
              lease.closing) {
            unawaited(lease.close().catchError((Object _) {}));
            return false;
          }
          final changed = await _controls.changeQuality(
            lease.address,
            next.format,
            next.seekable,
            live: next.live,
            fallback: true,
            current: () =>
                mounted &&
                gen == _autoGeneration &&
                !_leaving &&
                !_retired &&
                !lease.closing,
          );
          if (!changed || !mounted || gen != _autoGeneration) {
            unawaited(lease.close().catchError((Object _) {}));
            VideoHostHealth.recordFailure(next.host);
            continue;
          }
          final previous = _lease;
          pending = null;
          VideoHostHealth.recordSuccess(next.host);
          _clearRecovery();
          setState(() {
            _lease = lease;
            _edition = next;
            _playingOffer = next;
            _selected = true;
          });
          notify(context, context.l10n.videoFallbackStarted);
          if (previous != null && !identical(previous, lease)) {
            unawaited(previous.close().catchError((Object _) {}));
          }
          return true;
        } catch (_) {
          unawaited(pending?.close().catchError((Object _) {}));
          VideoHostHealth.recordFailure(next.host);
        }
      }
      return false;
    } finally {
      _autoFallbackActive = false;
    }
  }

  void _clearRecovery() {
    _dismissRecovery?.call();
    _dismissRecovery = null;
  }

  void _recovery(
    PlaybackEdition choice,
    String message, {
    bool expired = false,
    bool attemptedRefresh = false,
    bool preferSwitch = false,
  }) {
    if (!_authorized) return;
    _dismissRecovery = null;
    final current = _editionSession();
    final refresh = choice.lookup != null && !attemptedRefresh && !preferSwitch;
    final catalog =
        expired &&
        !refresh &&
        !preferSwitch &&
        widget.episodeOptions?.refresh != null;
    final choose = !refresh && !catalog && _hasAlternatives;
    if (widget.switchEdition == null ||
        widget.previewEdition == null ||
        (!refresh && !catalog && !choose && (expired || preferSwitch))) {
      notify(context, message);
      return;
    }
    final labels = context.l10n;
    // The messenger can outlive this route. Close only our current notice,
    // including one that was still queued when the session was retired.
    final messenger = ScaffoldMessenger.of(context)..hideCurrentSnackBar();
    late final ScaffoldFeatureController<SnackBar, SnackBarClosedReason> notice;
    var visible = false;
    void dismiss() {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (visible && messenger.mounted) notice.close();
      });
    }

    _dismissRecovery = dismiss;
    notice = messenger.showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        onVisible: () {
          visible = true;
          if (_dismissRecovery != dismiss) dismiss();
        },
        content: Text(message),
        action: SnackBarAction(
          label: catalog
              ? labels.videoLoadEpisodes
              : choose
              ? labels.playerSwitch
              : choice.lookup != null
              ? labels.videoReload
              : labels.retry,
          onPressed: () {
            if (_dismissRecovery != dismiss ||
                !_foreground ||
                !_authorized ||
                !current()) {
              return;
            }
            _dismissRecovery = null;
            if (choose || catalog) {
              unawaited(
                _quality(refreshEpisode: catalog).whenComplete(() {
                  if (mounted && _renewPending) _resumeRenewal();
                }),
              );
            } else if (choice == _edition || _editions.contains(choice)) {
              unawaited(_switch(choice, reload: true));
            }
          },
        ),
      ),
    );
    unawaited(
      notice.closed.then((_) {
        visible = false;
        if (_dismissRecovery == dismiss) _dismissRecovery = null;
      }),
    );
  }

  Future<void> _switch(
    PlaybackEdition choice, {
    String? tappedHost,
    bool reload = false,
    bool renewal = false,
    bool fallback = false,
  }) async {
    if (!_foreground ||
        !_authorized ||
        widget.switchEdition == null ||
        widget.previewEdition == null) {
      return;
    }
    final s = context.l10n;
    final request = Object();
    final previous = _lease;
    final old = _edition;
    final refreshingCurrent = renewal || reload && choice == old;
    // Refreshing the running ticket can outlive its menu entry. A new
    // selection must still belong to the reviewed episode after each await.
    final checkOffer =
        fallback || !refreshingCurrent && widget.episodeOptions != null;
    final valid = _editionSession();
    bool current() =>
        identical(_changingEdition, request) &&
        _onScreen &&
        valid() &&
        _authorized &&
        (!checkOffer || _stillOffered(choice));
    if (!valid() || checkOffer && !_stillOffered(choice)) return;
    setState(() {
      _changingEdition = request;
      _switching = true;
    });
    PlaybackLease? pending;
    try {
      final selected = await widget.previewEdition!(
        choice,
        refresh: reload || renewal,
      );
      if (!mounted || !current()) return;
      if (!_matchesChoice(choice, selected) ||
          fallback && !_sameOffer(choice, selected)) {
        throw const PlaybackFailure(PlaybackIssue.permission, null);
      }
      bool expired() => selected.expiresAt?.isAfter(DateTime.now()) == false;
      if (renewal || fallback) {
        if (selected.host != choice.host ||
            selected.live ||
            selected.replay != old?.replay ||
            (old?.seekable == true && !selected.seekable)) {
          throw const PlaybackFailure(PlaybackIssue.permission, null);
        }
        if (renewal) {
          final deadline = selected.expiresAt;
          if (deadline != null &&
              (!deadline.isAfter(choice.expiresAt!) ||
                  deadline.difference(DateTime.now()) <=
                      const Duration(seconds: 30))) {
            // A fixed descriptor cannot be extended. Never enter a refresh loop.
            _renew = false;
            notify(context, s.videoExpiresSoon);
            return;
          }
        }
      }
      if (!mounted || !current()) return;
      if (old?.seekable == true &&
          old?.live != true &&
          !selected.seekable &&
          !selected.live) {
        final restart = await confirmReaderAction(
          context,
          s.playerSwitch,
          s.playerRestartWarning,
          action: s.play,
          onRoute: (route) => _trackPrompt(route, valid),
        );
        if (!current() || !restart) return;
      }
      if (_switchHistory != null) {
        await _switchHistory;
        if (!current()) return;
      }
      if (expired()) throw const PlaybackFailure(PlaybackIssue.expired, null);
      final next = await widget.switchEdition!(selected);
      pending = next;
      if (!current() || next.closing) return;
      _pendingLease = next;
      if (_progress != null) {
        await _controls.flushProgress();
        if (!current() || next.closing) return;
        await _progress?.drain().timeout(const Duration(milliseconds: 1500));
        if (!current() || next.closing) return;
      }
      if (expired()) throw const PlaybackFailure(PlaybackIssue.expired, null);
      Future<bool> change() => _controls.changeQuality(
        next.address,
        selected.format,
        selected.seekable,
        live: selected.live,
        fallback: fallback,
        keepTrack:
            (refreshingCurrent || _isPlayingOffer(choice)) &&
            old?.id == selected.id &&
            old?.host == selected.host,
        current: () => current() && _authorized && !next.closing && !expired(),
      );
      while (!await change()) {
        if (!mounted || !current() || !_authorized || next.closing) return;
        if (!expired() && next.canReviewRedirect) {
          bool active() =>
              current() && _authorized && identical(next, _pendingLease);
          final approved = await _redirect.review(
            context,
            next,
            expiresAt: selected.expiresAt,
            current: active,
          );
          if (!active()) return;
          if (approved == false) {
            if (renewal) _renew = false;
            if (fallback) _backups.clear();
            _renewPending = false;
            return;
          }
          if (approved == true) continue;
        }
        throw PlaybackFailure(
          expired() ? PlaybackIssue.expired : PlaybackIssue.unavailable,
          null,
        );
      }
      if (!mounted ||
          !_active ||
          !_authorized ||
          next.closing ||
          !identical(_changingEdition, request)) {
        return;
      }
      _clearRecovery();
      _forgetSession();
      _lease = next;
      if (!refreshingCurrent) _playingOffer = choice;
      _edition = selected;
      _pendingLease = null;
      pending = null;
      setState(() {
        _changingEdition = null;
        _switching = false;
        _opening = _canRemember;
      });
      if (_opening) _switchHistory = _attachHistory(next);
      if (selected.id != old?.id || selected.host != old?.host) {
        _renew = false;
      }
      _backups.removeWhere((row) => !canBackUp(row, selected));
      _scheduleRenewal();
      _captions.qualityChanged();
      _autoCaptions();
      _timelineState.value = const (
        markers: [],
        transcript: [],
        previewIntervalMs: null,
      );
      _timelineKnown = false;
      unawaited(_loadTimeline());
      if (fallback) notify(context, s.videoFallbackStarted);
      // Teardown failure must not present a retry for an already active stream.
      try {
        await previous?.close();
      } catch (_) {
        if (mounted && _onScreen && identical(next, _lease)) {
          notify(context, s.videoPartial);
        }
      }
    } catch (error) {
      if (!identical(_changingEdition, request) || !valid()) return;
      if (renewal) _renew = false;
      if (mounted && !_sealed && !_leaving && !_retired) {
        final message = _failureLabel(s, error);
        final problem = VideoLookupIssue.from(error);
        if (fallback && error is PlaybackFailure && problem.canTryBackup) {
          // Only the failure handler owns advancing the approved queue.
          // Release this ticket before starting another decoder handoff.
          rethrow;
        }
        if (fallback) _backups.clear();
        if (_onScreen && fallback && old != null && _hasAlternatives) {
          _recovery(old, message, preferSwitch: true);
        } else if (_onScreen &&
            !fallback &&
            error is PlaybackFailure &&
            !problem.denied &&
            (problem.canRetry || error.issue == PlaybackIssue.expired)) {
          _recovery(
            choice,
            message,
            expired: error.issue == PlaybackIssue.expired,
            attemptedRefresh: reload || renewal,
          );
        } else {
          notify(context, message);
        }
      }
    } finally {
      // Stay busy while a failed replacement closes. A second failure event
      // from the original decoder cannot consume the following approval.
      if (identical(_pendingLease, pending)) _pendingLease = null;
      await pending?.close().catchError((Object _) {});
      if (mounted && identical(_changingEdition, request)) {
        setState(() {
          _changingEdition = null;
          _switching = false;
        });
      }
      if (mounted && _renewPending && !_switching) _resumeRenewal();
    }
  }

  KeyEventResult _transportKey(FocusNode node, KeyEvent event) {
    final keyboard = HardwareKeyboard.instance;
    if (event is KeyUpEvent ||
        !_selected ||
        !_foreground ||
        keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed ||
        keyboard.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    // Leave activation and focus traversal to focused buttons and menus.
    final primary = node.hasPrimaryFocus;
    if (key == LogicalKeyboardKey.keyK ||
        key == LogicalKeyboardKey.mediaPlayPause ||
        (primary && key == LogicalKeyboardKey.space)) {
      if (event is KeyDownEvent) unawaited(_transport());
      return KeyEventResult.handled;
    }
    if (_edition?.seekable == false || _edition?.live == true) {
      return KeyEventResult.ignored;
    }
    final back =
        key == LogicalKeyboardKey.keyJ ||
        (primary && key == LogicalKeyboardKey.arrowLeft);
    final forward =
        key == LogicalKeyboardKey.keyL ||
        (primary && key == LogicalKeyboardKey.arrowRight);
    if (!back && !forward) return KeyEventResult.ignored;
    unawaited(_transport(offsetMs: back ? -10000 : 10000));
    return KeyEventResult.handled;
  }

  Future<void> _transport({int? offsetMs}) async {
    try {
      if (offsetMs == null) {
        await _controls.togglePlayback();
      } else {
        await _controls.seekBy(offsetMs);
      }
    } catch (_) {
      if (mounted && _foreground) {
        notify(context, context.l10n.videoUnavailable);
      }
    }
  }

  List<Widget> _toolbar(
    BuildContext context,
    bool ready, {
    bool cinema = false,
  }) {
    final s = context.l10n;
    final compact = ready && MediaQuery.sizeOf(context).width < 420;
    final busy = _switching || _sharing;
    final primary = Theme.of(context).colorScheme.primary;
    Widget action(
      String label,
      IconData icon,
      VoidCallback? onPressed, {
      bool? selected,
    }) => compact
        ? MenuItemButton(
            leadingIcon: Icon(icon),
            onPressed: onPressed,
            child: Semantics(selected: selected, child: Text(label)),
          )
        : IconButton(
            tooltip: label,
            icon: Icon(icon),
            isSelected: selected,
            style: cinema
                ? IconButton.styleFrom(
                    foregroundColor: selected == true ? primary : Colors.white,
                    backgroundColor: selected == true
                        ? primary.withValues(alpha: .2)
                        : Colors.white.withValues(alpha: .08),
                    disabledForegroundColor: Colors.white38,
                  )
                : null,
            onPressed: onPressed,
          );

    final library = widget.lease == null
        ? action(s.videoOffline, Icons.video_library_outlined, _downloads)
        : null;
    final tools = <Widget>[
      if (!compact && library != null) library,
      if (ready) ...[
        action(
          s.videoCaptions,
          _showingCaptions
              ? Icons.closed_caption_rounded
              : Icons.closed_caption_outlined,
          busy ? null : _subtitles,
          selected: _showingCaptions,
        ),
        action(
          s.videoRemoteControls,
          Icons.tune_rounded,
          busy ? null : _actions,
        ),
      ],
      if (compact && library != null) library,
    ];
    return [
      if (compact)
        MenuAnchor(
          menuChildren: tools,
          builder: (context, controller, _) => IconButton(
            tooltip: s.more,
            icon: const Icon(Icons.more_vert),
            style: cinema
                ? IconButton.styleFrom(
                    foregroundColor: Colors.white,
                    backgroundColor: Colors.white.withValues(alpha: .08),
                  )
                : null,
            onPressed: () =>
                controller.isOpen ? controller.close() : controller.open(),
          ),
        )
      else
        for (final item in tools)
          Padding(
            padding: const EdgeInsetsDirectional.only(end: 4),
            child: item,
          ),
      if (ready)
        IconButton(
          tooltip: s.videoExpand,
          style: cinema
              ? IconButton.styleFrom(
                  foregroundColor: Colors.white,
                  backgroundColor: Colors.white.withValues(alpha: .08),
                )
              : null,
          onPressed: () => setState(() => _theater = true),
          icon: const Icon(Icons.fullscreen_rounded),
        ),
    ];
  }

  Widget _title(BuildContext context, bool unavailable, {bool cinema = false}) {
    final labels = context.l10n;
    final title = _offline && unavailable
        ? labels.videoOffline
        : widget.title ?? labels.videoPlayer;
    final edition = _edition;
    final details = !unavailable && _selected && edition != null
        ? EditionInfo.summary(edition)
        : '';
    final theme = Theme.of(context).textTheme;
    return Tooltip(
      message: details.isEmpty
          ? title
          : labels.readerOptionValue(title, details),
      excludeFromSemantics: true,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: theme.titleMedium?.copyWith(
              color: cinema ? Colors.white : null,
              fontWeight: FontWeight.w600,
              letterSpacing: -.01,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          if (details.isNotEmpty &&
              MediaQuery.textScalerOf(context).scale(12) <= 15)
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Text(
                details,
                style: theme.labelSmall?.copyWith(
                  color: cinema ? Colors.white70 : null,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    _syncPipState(forceOff: true);
    _syncAudioFocus(forceAbandon: true);
    VideoPip.active.removeListener(_pipChanged);
    unawaited(_pipActionsSub?.cancel());
    unawaited(_audioFocusSub?.cancel());
    _controls.hudState.removeListener(_onHudChanged);
    unawaited(_autoSub?.cancel());
    _autoUpdates.dispose();
    unawaited(_redirectChanges?.cancel());
    _retireActions();
    _renewal?.cancel();
    _controls.trackChanges.removeListener(_autoCaptions);
    _controls.hudState.removeListener(_localMediaChanged);
    _controls.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _captions.removeListener(_captionState);
    _timelineState.dispose();
    _captions.dispose();
    unawaited(_release());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    if (_sealed) return const Scaffold();
    final unavailable = _retired || _unavailable;
    final wide = _theater && !unavailable;
    final captionSpace = _adjustingCaptions
        ? _captionSpace(context)
        : Size.zero;
    // Keep a ticketed decoder attached for its final checkpoint, including
    // source playback after switching away from the launcher's first lease.
    final drain =
        _lease != null &&
        !unavailable &&
        _selected &&
        (_progress != null || _switchHistory != null);
    final nextEpisode = _episodeLinks?.next;
    final showPlayer =
        !unavailable &&
        !(_opening && !_selected) &&
        !(widget.autoResolve != null && _lease == null) &&
        !_historyUnavailable;
    final cinema = !unavailable && !_historyUnavailable;
    final edition = _edition;
    final playerTitle = _offline && unavailable
        ? s.videoOffline
        : widget.title ?? s.videoPlayer;
    final playerSubtitle = !unavailable && _selected && edition != null
        ? EditionInfo.summary(edition)
        : '';
    final markers = _lease?.closing == false && !_privacyBlocked
        ? _timeline.markers
        : const <PlaybackMarker>[];
    final nextEpisodeLabel = widget.canChooseSaved
        ? s.listeningChooseSaved
        : nextEpisode == null
        ? null
        : s.readerOptionValue(
            s.listeningNextEpisode,
            _episodeLabel(s, nextEpisode),
          );
    return PopScope(
      canPop: !wide && !drain,
      onPopInvokedWithResult: (popped, _) {
        if (popped) {
          _leaving = true;
          unawaited(_release());
        } else if (wide && mounted) {
          setState(() => _theater = false);
        } else if (mounted && drain) {
          unawaited(_leavePlayer());
        }
      },
      child: Scaffold(
        backgroundColor: cinema ? Colors.black : null,
        // The exact-delay dialog owns its keyboard. Keep the underlying
        // decoder at a stable size while the keyboard opens and closes.
        resizeToAvoidBottomInset: !_adjustingCaptions,
        appBar: wide || showPlayer
            ? null
            : AppBar(
                backgroundColor: cinema
                    ? const Color(0xFF0A0C10)
                    : Theme.of(context).colorScheme.surfaceContainerLow,
                foregroundColor: cinema ? Colors.white : null,
                iconTheme: cinema
                    ? const IconThemeData(color: Colors.white)
                    : null,
                scrolledUnderElevation: 0,
                surfaceTintColor: Colors.transparent,
                titleSpacing: Space.xs,
                title: _title(context, unavailable, cinema: cinema),
                actions: [
                  ..._toolbar(
                    context,
                    _selected && !unavailable && !_leaving,
                    cinema: cinema,
                  ),
                  const SizedBox(width: Space.xs),
                ],
                bottom: PreferredSize(
                  preferredSize: const Size.fromHeight(1),
                  child: ColoredBox(
                    color: cinema
                        ? Colors.white.withValues(alpha: .08)
                        : readingOverlayBorderColor(context, alpha: .32),
                    child: const SizedBox(height: 1, width: double.infinity),
                  ),
                ),
              ),
        body: Focus(
          autofocus: true,
          onKeyEvent: _transportKey,
          child: SafeArea(
            top: !showPlayer,
            bottom: !showPlayer,
            maintainBottomViewPadding: _adjustingCaptions,
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (unavailable)
                  Center(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(Space.xl),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 400),
                        child: ReadingControlTray(
                          radius: 24,
                          padding: const EdgeInsets.all(Space.xl),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              DecoratedBox(
                                decoration: BoxDecoration(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .secondaryContainer,
                                  shape: BoxShape.circle,
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.all(Space.lg),
                                  child: Icon(
                                    Icons.videocam_off_outlined,
                                    size: 36,
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSecondaryContainer,
                                  ),
                                ),
                              ),
                              const SizedBox(height: Space.lg),
                              Text(
                                _offline && _incognito
                                    ? s.videoOfflineBlocked
                                    : _retired
                                    ? _edition != null && !_authorized
                                          ? s.videoPermission
                                          : s.videoLocked
                                    : s.videoUnsupported,
                                textAlign: TextAlign.center,
                                style: Theme.of(context).textTheme.bodyLarge,
                              ),
                              const SizedBox(height: Space.lg),
                              FilledButton.tonal(
                                onPressed: () => Navigator.of(context).pop(),
                                child: Text(s.back),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  )
                else if (widget.autoResolve != null && _lease == null)
                  Center(
                    child: Padding(
                      padding: const EdgeInsets.all(Space.xl),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_autoResolving || _autoStarting || _opening) ...[
                            const LoadingSpinner(),
                            const SizedBox(height: Space.lg),
                            Text(
                              _autoTotalProviders > 0
                                  ? s.videoServerProgress(
                                      _autoResolvedProviders,
                                      _autoTotalProviders,
                                    )
                                  : s.loading,
                              style: Theme.of(context).textTheme.bodyLarge
                                  ?.copyWith(color: Colors.white),
                              textAlign: TextAlign.center,
                            ),
                            if (_autoStreams.isNotEmpty) ...[
                              const SizedBox(height: Space.md),
                              FilledButton.tonalIcon(
                                onPressed: _showSourcesSheet,
                                icon: const Icon(Icons.layers_rounded),
                                label: Text(
                                  '${s.sources} (${_autoStreams.length})',
                                ),
                              ),
                            ],
                          ] else ...[
                            const Icon(
                              Icons.videocam_off_outlined,
                              size: 40,
                              color: Colors.white70,
                            ),
                            const SizedBox(height: Space.md),
                            Text(
                              s.videoNoStream,
                              style: Theme.of(context).textTheme.bodyLarge
                                  ?.copyWith(color: Colors.white),
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: Space.lg),
                            Wrap(
                              spacing: Space.sm,
                              alignment: WrapAlignment.center,
                              children: [
                                FilledButton.icon(
                                  onPressed: _startAutoResolve,
                                  icon: const Icon(Icons.refresh_rounded),
                                  label: Text(s.retry),
                                ),
                                if (_autoStreams.isNotEmpty)
                                  OutlinedButton.icon(
                                    onPressed: _showSourcesSheet,
                                    icon: const Icon(Icons.layers_rounded),
                                    label: Text(
                                      '${s.sources} (${_autoStreams.length})',
                                    ),
                                  ),
                                OutlinedButton(
                                  onPressed: () => Navigator.of(context).pop(),
                                  child: Text(s.back),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                  )
                else if (_opening && !_selected)
                  const Center(child: LoadingSpinner())
                else if (_historyUnavailable)
                  EmptyPanel(
                    title: s.videoHistoryIssue,
                    message: s.offlineMediaHistoryPrompt,
                    icon: Icons.history_rounded,
                    action: Wrap(
                      alignment: WrapAlignment.center,
                      spacing: Space.sm,
                      children: [
                        TextButton.icon(
                          onPressed: () =>
                              setState(() => _historyUnavailable = false),
                          icon: const Icon(Icons.play_arrow_rounded),
                          label: Text(s.play),
                        ),
                        FilledButton.icon(
                          onPressed: _retryPosition,
                          icon: const Icon(Icons.refresh_rounded),
                          label: Text(s.retry),
                        ),
                      ],
                    ),
                  )
                else
                  PositionedDirectional(
                    start: 0,
                    top: 0,
                    end: captionSpace.width,
                    bottom: captionSpace.height,
                    child: MxVideoPlayerShell(
                      controls: _controls,
                      title: playerTitle,
                      subtitle: playerSubtitle,
                      markers: markers,
                      nextEpisodeLabel: nextEpisodeLabel,
                      hasCaptions: _showingCaptions,
                      hasOptions: _selected && !_leaving,
                      busy: _sharing || _switching || _leaving,
                      theater: wide,
                      local: _lease == null,
                      audioOnly: edition?.audioOnly ?? widget.offlineAudioOnly,
                      onBack: () => Navigator.of(context).maybePop(),
                      onSources: _canShowSources && !_leaving
                          ? _showSourcesSheet
                          : null,
                      sourceCount: _editions.where((e) => !e.deferred).length,
                      sourcesLoading: _autoResolving,
                      onSubtitles: _selected && !_leaving ? _subtitles : null,
                      onOptions: _selected && !_leaving ? _actions : null,
                      onOfflineLibrary: widget.lease == null
                          ? _downloads
                          : null,
                      onToggleTheater: _selected && !_leaving
                          ? () => setState(() => _theater = !_theater)
                          : null,
                      onNextEpisode: nextEpisodeLabel != null
                          ? () => _playerAction('nextEpisode')
                          : null,
                      hardwareDecoding: _hardwareDecoding,
                      onHardwareDecodingChanged: _setHardwareDecoding,
                      playerBackend: _playerBackend,
                      onPlayerBackendChanged: !kIsWeb
                          ? _setPlayerBackend
                          : null,
                      audioBoost: _audioBoost,
                      onAudioBoostChanged: _setAudioBoost,
                      autoSkipIntro: _autoSkipIntro,
                      onAutoSkipIntroChanged: _setAutoSkipIntro,
                      inPipMode: _inPipMode,
                      onEnterPip: _pipSupported && _selected && !_leaving
                          ? _enterPip
                          : null,
                      onRememberIntro:
                          widget.episode?.workTitle.trim().isNotEmpty == true &&
                              !_incognito &&
                              _selected &&
                              !_leaving
                          ? () => unawaited(_rememberIntroAtCurrentPosition())
                          : null,
                      surface: VideoSurface(
                        key: ValueKey<VideoPlayerBackend>(_playerBackend),
                        address: _lease?.address,
                        hardwareDecoding: _hardwareDecoding,
                        preferWebView:
                            _playerBackend == VideoPlayerBackend.webView,
                        markers: markers,
                        nextEpisodeLabel: nextEpisodeLabel,
                        theater: wide,
                        hasOptions: _selected,
                        hasCaptions: _showingCaptions,
                        busy: _sharing || _switching || _leaving,
                        flutterUi: true,
                        passThroughPointers:
                            supportsFloatingVideoOverlay &&
                            (_lease != null || _hasLocalMedia),
                        onAction: _playerAction,
                        resumeMs: _resumeMs,
                        live: _edition?.live ?? false,
                        progressPending: _opening && _canRemember,
                        onProgress: _progress == null ? null : _remember,
                        format: _edition?.format,
                        seekable: _edition?.seekable ?? true,
                        controls: _controls,
                        onItem: _item,
                        onSeek: _captions.seek,
                        onFailedStream: _failedStream,
                        onUnavailable: () {
                          if (!mounted || _unavailable) return;
                          setState(() => _unavailable = true);
                          unawaited(_release());
                        },
                      ),
                    ),
                  ),
                if (_switching || _leaving)
                  const Align(
                    alignment: Alignment.topCenter,
                    child: LoadingBar(),
                  ),
                if (_changingEdition != null && !_leaving && !unavailable)
                  Align(
                    alignment: AlignmentDirectional.topEnd,
                    child: Padding(
                      padding: const EdgeInsets.all(Space.sm),
                      child: FilledButton.tonalIcon(
                        onPressed: _cancelEdition,
                        icon: const Icon(Icons.close_rounded),
                        label: Text(s.cancel),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CloudStreamSourcesSheet extends StatefulWidget {
  const _CloudStreamSourcesSheet({
    required this.updates,
    required this.sources,
    required this.resolving,
    required this.resolvedCount,
    required this.totalCount,
    required this.activeEdition,
    required this.subtitleTracks,
    required this.initialSubtitleTrack,
    required this.qualityCap,
    required this.onQualityCapChanged,
    required this.preferredSubtitleLang,
    required this.onPreferredSubtitleLangChanged,
    required this.searchQuery,
    this.season,
    this.episodeNumber,
    this.canSaveOffline = false,
  });

  final ValueNotifier<int> updates;
  final List<PlaybackEdition> Function() sources;
  final bool Function() resolving;
  final int Function() resolvedCount;
  final int Function() totalCount;
  final PlaybackEdition? Function() activeEdition;
  final List<String> subtitleTracks;
  final int? initialSubtitleTrack;
  final VideoQualityCap Function() qualityCap;
  final Future<void> Function(VideoQualityCap) onQualityCapChanged;
  final String? Function() preferredSubtitleLang;
  final Future<void> Function(String?) onPreferredSubtitleLangChanged;
  final String searchQuery;
  final int? season;
  final int? episodeNumber;
  final bool canSaveOffline;

  @override
  State<_CloudStreamSourcesSheet> createState() =>
      _CloudStreamSourcesSheetState();
}

class _CloudStreamSourcesSheetState extends State<_CloudStreamSourcesSheet> {
  PlaybackEdition? _pickedEdition;
  late int? _pickedSubtitle = widget.initialSubtitleTrack;
  OnlineSubtitleHit? _pickedOnlineSubtitle;
  List<OnlineSubtitleHit>? _onlineHits;
  bool _searchingOnline = false;
  VideoQualityFilter _qualityFilter = VideoQualityFilter.all;
  bool _showSubtitlesTab = false;

  Future<void> _searchOnlineSubtitles() async {
    if (_searchingOnline || widget.searchQuery.trim().isEmpty) return;
    setState(() => _searchingOnline = true);
    try {
      final hits = await onlineSubtitles.search(
        query: widget.searchQuery,
        season: widget.season,
        episode: widget.episodeNumber,
      );
      if (mounted) setState(() => _onlineHits = hits);
    } catch (_) {
      if (mounted) setState(() => _onlineHits = const []);
    } finally {
      if (mounted) setState(() => _searchingOnline = false);
    }
  }

  @override
  void initState() {
    super.initState();
    _pickedEdition = widget.activeEdition();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    return ValueListenableBuilder<int>(
      valueListenable: widget.updates,
      builder: (context, _, _) {
        final allSources = widget.sources();
        final sources = _qualityFilter == VideoQualityFilter.all
            ? allSources
            : allSources
                  .where((item) => matchesQualityFilter(item, _qualityFilter))
                  .toList(growable: false);
        final availableBuckets = <VideoQualityFilter>[
          VideoQualityFilter.all,
          for (final bucket in const [
            VideoQualityFilter.uhd4k,
            VideoQualityFilter.fhd1080,
            VideoQualityFilter.hd720,
            VideoQualityFilter.sd,
          ])
            if (allSources.any((item) => matchesQualityFilter(item, bucket)))
              bucket,
        ];
        final currentCap = widget.qualityCap();
        final resolving = widget.resolving();
        final resolved = widget.resolvedCount();
        final total = widget.totalCount();
        final active = _pickedEdition ?? widget.activeEdition();
        final size = MediaQuery.sizeOf(context);
        final landscape = size.width >= 600;

        String bucketLabel(VideoQualityFilter bucket) => switch (bucket) {
          VideoQualityFilter.all => s.all,
          VideoQualityFilter.uhd4k => '4K',
          VideoQualityFilter.fhd1080 => '1080p',
          VideoQualityFilter.hd720 => '720p',
          VideoQualityFilter.sd => 'SD',
        };

        Widget sourcesPane() => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Text(
                  s.sources,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(width: Space.sm),
                if (resolving)
                  Text(
                    total > 0 ? '$resolved / $total' : '…',
                    style: const TextStyle(color: Colors.white70, fontSize: 13),
                  ),
                const Spacer(),
                PopupMenuButton<VideoQualityCap>(
                  tooltip: currentCap.shortLabel,
                  initialValue: currentCap,
                  onSelected: (cap) =>
                      unawaited(widget.onQualityCapChanged(cap)),
                  itemBuilder: (_) => [
                    for (final cap in VideoQualityCap.values)
                      PopupMenuItem(value: cap, child: Text(cap.shortLabel)),
                  ],
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: Space.xs,
                      vertical: 4,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          currentCap.shortLabel,
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const Icon(
                          Icons.arrow_drop_down_rounded,
                          color: Colors.white70,
                          size: 18,
                        ),
                      ],
                    ),
                  ),
                ),
                if (resolving) ...[
                  const SizedBox(width: Space.xs),
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white70,
                    ),
                  ),
                ],
              ],
            ),
            if (availableBuckets.length > 2) ...[
              const SizedBox(height: Space.xs),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final bucket in availableBuckets)
                      Padding(
                        padding: const EdgeInsetsDirectional.only(
                          end: Space.xs,
                        ),
                        child: ChoiceChip(
                          label: Text(bucketLabel(bucket)),
                          selected: _qualityFilter == bucket,
                          onSelected: (_) =>
                              setState(() => _qualityFilter = bucket),
                          visualDensity: VisualDensity.compact,
                        ),
                      ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: Space.sm),
            Expanded(
              child: sources.isEmpty
                  ? Center(
                      child: Text(
                        resolving ? s.loading : s.videoNoStream,
                        style: const TextStyle(color: Colors.white70),
                      ),
                    )
                  : ListView.builder(
                      itemCount: sources.length,
                      itemBuilder: (context, index) {
                        final item = sources[index];
                        final selected =
                            active != null &&
                            active.id == item.id &&
                            active.host == item.host;
                        final title = EditionInfo.choiceTitle(s, item);
                        final summary = EditionInfo.summary(item);
                        return InkWell(
                          onTap: () => setState(() => _pickedEdition = item),
                          borderRadius: BorderRadius.circular(10),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              vertical: Space.sm,
                              horizontal: Space.xs,
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                SizedBox(
                                  width: 28,
                                  child: selected
                                      ? const Icon(
                                          Icons.check_rounded,
                                          color: Colors.white,
                                          size: 20,
                                        )
                                      : null,
                                ),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        title,
                                        style: TextStyle(
                                          color: selected
                                              ? Colors.white
                                              : Colors.white70,
                                          fontWeight: selected
                                              ? FontWeight.w700
                                              : FontWeight.w600,
                                          fontSize: 15,
                                        ),
                                      ),
                                      if (summary.isNotEmpty)
                                        Padding(
                                          padding: const EdgeInsets.only(
                                            top: 2,
                                          ),
                                          child: Text(
                                            summary,
                                            style: const TextStyle(
                                              color: Colors.white60,
                                              fontSize: 13,
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        );

        Widget subtitlesPane() => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Flexible(
                  flex: 2,
                  child: Text(
                    s.videoCaptions,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: Space.xs),
                Expanded(
                  flex: 2,
                  child: PopupMenuButton<String>(
                    tooltip: s.videoCaptions,
                    onSelected: (code) => unawaited(
                      widget.onPreferredSubtitleLangChanged(
                        code == '_auto' ? null : code,
                      ),
                    ),
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        value: '_auto',
                        child: Text(s.videoAutomatic),
                      ),
                      PopupMenuItem(value: 'off', child: Text(s.off)),
                      for (final preset in preferredSubtitleLanguages)
                        PopupMenuItem(
                          value: preset.code,
                          child: Text(preset.label),
                        ),
                    ],
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              () {
                                final pref = widget.preferredSubtitleLang();
                                if (pref == 'off') return s.off;
                                final prefLabel = subtitleLanguageLabel(pref);
                                if (prefLabel != null) return prefLabel;
                                return _pickedSubtitle == null
                                    ? s.videoAutomatic
                                    : _pickedSubtitle == -1
                                    ? s.off
                                    : _pickedSubtitle! <
                                          widget.subtitleTracks.length
                                    ? widget.subtitleTracks[_pickedSubtitle!]
                                    : s.videoAutomatic;
                              }(),
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 13,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const Icon(
                            Icons.arrow_drop_down_rounded,
                            color: Colors.white70,
                            size: 16,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                if (widget.searchQuery.trim().isNotEmpty)
                  IconButton(
                    tooltip: s.search,
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 32,
                      minHeight: 32,
                    ),
                    icon: _searchingOnline
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white70,
                            ),
                          )
                        : const Icon(
                            Icons.travel_explore_rounded,
                            color: Colors.white70,
                            size: 20,
                          ),
                    onPressed: _searchingOnline ? null : _searchOnlineSubtitles,
                  ),
                IconButton(
                  tooltip: s.settings,
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: 32,
                    minHeight: 32,
                  ),
                  icon: const Icon(
                    Icons.settings_outlined,
                    color: Colors.white70,
                    size: 20,
                  ),
                  onPressed: () => Navigator.of(context).pop((
                    edition: null,
                    subtitleTrack: null,
                    onlineSubtitle: null,
                    openFullSubtitles: true,
                    saveOffline: false,
                  )),
                ),
              ],
            ),
            const SizedBox(height: Space.sm),
            Expanded(
              child: ListView(
                children: [
                  _subtitleRow(s.videoAutomatic, null),
                  _subtitleRow(s.off, -1),
                  for (final (i, label) in widget.subtitleTracks.indexed)
                    _subtitleRow(label, i),
                  if (_onlineHits case final hits?) ...[
                    const Divider(color: Colors.white24),
                    if (hits.isEmpty)
                      Padding(
                        padding: const EdgeInsets.all(Space.sm),
                        child: Text(
                          s.noResultsFound,
                          style: const TextStyle(
                            color: Colors.white54,
                            fontSize: 13,
                          ),
                        ),
                      )
                    else
                      for (final hit in hits)
                        InkWell(
                          onTap: () => setState(() {
                            _pickedOnlineSubtitle = hit;
                            _pickedSubtitle = null;
                          }),
                          borderRadius: BorderRadius.circular(10),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              vertical: Space.sm,
                              horizontal: Space.xs,
                            ),
                            child: Row(
                              children: [
                                SizedBox(
                                  width: 28,
                                  child: _pickedOnlineSubtitle?.id == hit.id
                                      ? const Icon(
                                          Icons.check_rounded,
                                          color: Colors.white,
                                          size: 20,
                                        )
                                      : const Icon(
                                          Icons.public_rounded,
                                          color: Colors.white38,
                                          size: 16,
                                        ),
                                ),
                                Expanded(
                                  child: Text(
                                    '${hit.display} (${hit.format.toUpperCase()})',
                                    style: TextStyle(
                                      color: _pickedOnlineSubtitle?.id == hit.id
                                          ? Colors.white
                                          : Colors.white70,
                                      fontSize: 14,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                  ],
                ],
              ),
            ),
          ],
        );

        return SafeArea(
          child: SizedBox(
            height: size.height * (landscape ? 0.85 : 0.72),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                Space.lg,
                Space.md,
                Space.lg,
                Space.md,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!landscape) ...[
                    Row(
                      children: [
                        ChoiceChip(
                          label: Text('${s.sources} (${sources.length})'),
                          selected: !_showSubtitlesTab,
                          onSelected: (_) =>
                              setState(() => _showSubtitlesTab = false),
                        ),
                        const SizedBox(width: Space.sm),
                        ChoiceChip(
                          label: Text(s.videoCaptions),
                          selected: _showSubtitlesTab,
                          onSelected: (_) =>
                              setState(() => _showSubtitlesTab = true),
                        ),
                      ],
                    ),
                    const SizedBox(height: Space.sm),
                  ],
                  Expanded(
                    child: landscape
                        ? Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Expanded(flex: 3, child: sourcesPane()),
                              const SizedBox(width: Space.lg),
                              Expanded(flex: 2, child: subtitlesPane()),
                            ],
                          )
                        : _showSubtitlesTab
                        ? subtitlesPane()
                        : sourcesPane(),
                  ),
                  const SizedBox(height: Space.sm),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      if (widget.canSaveOffline) ...[
                        TextButton.icon(
                          style: TextButton.styleFrom(
                            foregroundColor: Colors.white70,
                          ),
                          icon: const Icon(Icons.download_outlined, size: 18),
                          label: Text(s.download),
                          onPressed: () => Navigator.of(context).pop((
                            edition: null,
                            subtitleTrack: null,
                            onlineSubtitle: null,
                            openFullSubtitles: false,
                            saveOffline: true,
                          )),
                        ),
                        const Spacer(),
                      ],
                      FilledButton(
                        style: FilledButton.styleFrom(
                          backgroundColor: Colors.white,
                          foregroundColor: Colors.black,
                        ),
                        onPressed: () => Navigator.of(context).pop((
                          edition: _pickedEdition,
                          subtitleTrack: _pickedSubtitle,
                          onlineSubtitle: _pickedOnlineSubtitle,
                          openFullSubtitles: false,
                          saveOffline: false,
                        )),
                        child: Text(s.apply),
                      ),
                      const SizedBox(width: Space.sm),
                      TextButton(
                        style: TextButton.styleFrom(
                          foregroundColor: Colors.white70,
                        ),
                        onPressed: () => Navigator.of(context).pop(),
                        child: Text(s.cancel),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _subtitleRow(String label, int? track) {
    final selected = _pickedOnlineSubtitle == null && _pickedSubtitle == track;
    return InkWell(
      onTap: () => setState(() {
        _pickedOnlineSubtitle = null;
        _pickedSubtitle = track;
      }),
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          vertical: Space.sm,
          horizontal: Space.xs,
        ),
        child: Row(
          children: [
            SizedBox(
              width: 28,
              child: selected
                  ? const Icon(
                      Icons.check_rounded,
                      color: Colors.white,
                      size: 20,
                    )
                  : null,
            ),
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  color: selected ? Colors.white : Colors.white70,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  fontSize: 15,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
