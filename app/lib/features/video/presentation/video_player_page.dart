import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../security/security_controller.dart';
import '../../sources/domain/source_video.dart';
import '../domain/subtitles.dart';
import '../video_services.dart';
import 'offline_media_page.dart';
import 'subtitle_controls.dart';
import 'video_timeline.dart';
import 'video_storyboard.dart';
import 'video_surface.dart';
import 'video_player_options.dart';
import 'video_destinations.dart';

export 'video_player_options.dart' show EditionInfo;

class VideoPlayerPage extends StatefulWidget {
  const VideoPlayerPage.local({super.key})
    : title = null,
      edition = null,
      editions = const [],
      switchEdition = null,
      previewEdition = null,
      expandServer = null,
      lease = null;

  const VideoPlayerPage.offline({
    super.key,
    required String title,
    required PlaybackLease lease,
  }) : title = title,
       edition = null,
       editions = const [],
       switchEdition = null,
       previewEdition = null,
       expandServer = null,
       lease = lease;

  const VideoPlayerPage.source({
    super.key,
    required String title,
    required PlaybackEdition edition,
    required this.editions,
    required this.switchEdition,
    required this.previewEdition,
    this.expandServer,
    required PlaybackLease lease,
  }) : title = title,
       edition = edition,
       lease = lease;

  final String? title;
  final PlaybackEdition? edition;
  final List<PlaybackEdition> editions;
  final Future<PlaybackLease> Function(PlaybackEdition)? switchEdition;
  final Future<PlaybackEdition> Function(PlaybackEdition, {bool refresh})? previewEdition;
  final Stream<List<PlaybackEdition>> Function(BuildContext, PlaybackEdition)? expandServer;
  final PlaybackLease? lease;

  @override
  State<VideoPlayerPage> createState() => _VideoPlayerPageState();
}

class _VideoPlayerPageState extends State<VideoPlayerPage> with WidgetsBindingObserver {
  final _controls = VideoControls();
  late final _captions = SubtitleControls(_controls);
  late PlaybackLease? _lease = widget.lease;
  late PlaybackEdition? _edition = widget.edition;
  PlaybackTimeline _timeline = const (markers: [], transcript: [], previewIntervalMs: null);
  bool _selected = false;
  bool _switching = false;
  bool _sealed = false;
  bool _retired = false;
  bool _unavailable = false;
  bool _theater = false;
  bool _sharing = false;
  bool _renew = false;
  bool _renewPending = false;
  Timer? _renewal;
  PlaybackEdition? _backup;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sealed = SecurityScope.maybeOf(context)?.sealed == true;
    if (_sealed && !_retired) {
      _renewal?.cancel();
      _backup = null;
      _captions.reset(clear: false);
      _selected = false;
      if (_lease != null) {
        _retired = true;
        unawaited(_release());
      }
    }
  }

  Future<void> _release() async {
    try {
      await _lease?.close();
    } on PlaybackFailure {
      // The launching page also awaits this same close and reports failure.
    }
  }

  void _item() {
    if (!mounted || _sealed || _retired) return;
    _captions.reset(clear: false);
    setState(() => _selected = true);
    unawaited(_loadTimeline());
  }

  Future<void> _loadTimeline() async {
    final lease = _lease;
    if (lease == null) return;
    try {
      final result = await subtitleReader.timeline(lease.address);
      if (mounted && !_sealed && identical(lease, _lease)) {
        setState(() => _timeline = result);
      }
    } catch (_) {
      // Chapter markers are optional. Playback and picked tracks remain available.
    }
  }

  Future<void> _showTimeline() async {
    final position = await sheet<int>(
      context,
      VideoTimelineSheet(
        captions: _captions,
        timeline: _timeline,
        seekable: _edition?.seekable ?? true,
      ),
    );
    if (mounted && !_sealed && position != null) {
      await _controls.seekTo(position);
    }
  }

  Future<void> _subtitles() async {
    final embedded = await _controls.trackNames();
    if (!mounted || _sealed || _retired || _switching) return;
    await sheet<void>(
      context,
      SubtitlePanel(
        controls: _captions,
        lease: _lease,
        languages: _edition?.subtitles ?? const [],
        embedded: embedded,
        transcript: _timeline.transcript,
      ),
    );
    if (mounted && _renewPending) _resumeRenewal();
  }

  Future<void> _downloads({bool save = false}) async {
    if (_sealed || _retired || _switching) return;
    if (save && (_lease == null || _edition?.downloadAllowed != true ||
        _edition?.adaptive == true)) return;
    await _controls.pause();
    if (!mounted || _sealed || _retired) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (context) => OfflineMediaPage(
          current: save ? _lease : null,
          title: widget.title,
          host: save ? _edition?.host : null,
          open: (item, lease) async {
            if (!context.mounted || _sealed) return;
            await Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (_) => VideoPlayerPage.offline(
                  title: item.title,
                  lease: lease,
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  bool get _active =>
      mounted && !_sealed && !_retired && !_unavailable && _controls.ready;
  bool get _foreground =>
      _active && !_switching && !_sharing &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
      ModalRoute.of(context)?.isCurrent == true;

  Future<void> _actions() async {
    if (!_active || _switching) return;
    final edition = _edition;
    final option = await sheet<PlayerAction>(
      context,
      PlayerActions(
        edition: edition,
        backup: _backup,
        multiple: widget.editions.length > 1,
        renew: _renew,
        share: _lease != null && canShareVideo(context, edition),
        hasChapters: _timeline.markers.isNotEmpty,
        hasPreview: _lease != null && (_timeline.previewIntervalMs ?? 0) > 0,
        hasTranscript: _timeline.transcript.isNotEmpty || _captions.cues.isNotEmpty,
      ),
    );
    if (!_active || _switching || option == null) return;
    switch (option) {
      case PlayerAction.quality:
        await _quality();
      case PlayerAction.timeline:
        await _showTimeline();
      case PlayerAction.storyboard:
        final lease = _lease;
        final interval = _timeline.previewIntervalMs;
        if (lease != null && interval != null && interval > 0) {
          bool active() => _active && !_switching && identical(lease, _lease);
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
          if (position != null && active() && _edition?.seekable == true) {
            await _controls.seekTo(position);
          }
        }
      case PlayerAction.share:
        await _destination();
      case PlayerAction.reload:
        if (edition != null) await _switch(edition, reload: true);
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
    if (!_active || _sharing || edition == null || lease == null ||
        !canShareVideo(context, edition)) return;
    setState(() => _sharing = true);
    try {
      await _controls.pause();
      final at = edition.seekable ? await _controls.positionMs() : 0;
      if (!_active || !identical(lease, _lease)) return;
      final resume = await showVideoDestinations(
        context, lease: lease, edition: edition, positionMs: at,
      );
      if (lease.closing && _active) {
        await _controls.pause();
        return;
      }
      if (resume && _active && identical(lease, _lease)) await _controls.play();
    } catch (_) {
      if (_active) notify(context, context.l10n.videoUnavailable);
    } finally {
      if (mounted) setState(() => _sharing = false);
    }
  }

  Future<void> _quality({bool backup = false}) async {
    if (!_active || _switching || widget.switchEdition == null) return;
    final s = context.l10n;
    final candidates = widget.editions;
    final selected = await sheet<int>(
      context,
      PlayerEditionPicker(
        candidates: candidates, backup: backup,
        selectedId: _edition?.id, backupId: _backup?.id,
      ),
    );
    if (!_active || selected == null) return;
    if (selected < 0) {
      setState(() => _backup = null);
      return;
    }
    var choice = candidates[selected];
    final expand = widget.expandServer;
    if (choice.deferred && expand != null) {
      final server = choice;
      final resolved = await sheet<PlaybackEdition>(
        context,
        PlayerServerPicker(
          load: (owner) => expand(owner, server),
          selectedId: _edition?.id,
          backup: backup,
        ),
      );
      if (!_active || resolved == null) return;
      choice = resolved;
    }
    if (!backup) {
      await _switch(choice);
      return;
    }
    setState(() => _switching = true);
    try {
      final resolved = await widget.previewEdition!(choice);
      if (!_active || resolved.live || resolved.host.isEmpty) return;
      final allowed = await confirmReaderAction(
        context, s.videoFallback, s.videoFallbackConsent(resolved.host),
        action: s.videoFallback,
      );
      if (_active && allowed) setState(() => _backup = resolved);
    } catch (_) {
      if (_active) notify(context, s.videoUnavailable);
    } finally {
      if (mounted) setState(() => _switching = false);
    }
  }

  void _scheduleRenewal() {
    _renewal?.cancel();
    _renewPending = false;
    final expiry = _edition?.expiresAt;
    if (!_renew || expiry == null || _edition?.live == true || _edition?.replay == true) return;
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
    if (state == AppLifecycleState.resumed && mounted) _resumeRenewal();
  }

  void _failedStream() {
    if (!_foreground) return;
    final backup = _backup;
    if (backup == null) return;
    // One explicit approval permits exactly one handoff to that host.
    _backup = null;
    unawaited(_switch(backup, fallback: true));
  }

  Future<void> _switch(
    PlaybackEdition choice, {
    bool reload = false,
    bool renewal = false,
    bool fallback = false,
  }) async {
    if (!_active || _switching || _sharing || widget.switchEdition == null) return;
    final s = context.l10n;
    setState(() => _switching = true);
    PlaybackLease? pending;
    final old = _edition;
    try {
      final selected = await widget.previewEdition!(
        choice, refresh: reload || renewal || (fallback && choice.lookup != null),
      );
      if (!_active) return;
      if (renewal || fallback) {
        if (ModalRoute.of(context)?.isCurrent != true ||
            WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return;
        if (selected.host != choice.host || selected.id != choice.id ||
            selected.live || selected.replay != choice.replay) {
          throw const PlaybackFailure(PlaybackIssue.permission, null);
        }
        if (renewal) {
          final deadline = selected.expiresAt;
          if (deadline != null && (!deadline.isAfter(choice.expiresAt!) ||
              deadline.difference(DateTime.now()) <= const Duration(seconds: 30))) {
            // A fixed descriptor cannot be extended. Never enter a refresh loop.
            _renew = false;
            notify(context, s.videoExpiresSoon);
            return;
          }
        }
      } else if (selected.host != old?.host) {
        final allowed = await confirmReaderAction(
          context, s.videoChangeQuality, s.videoConsent(selected.host), action: s.play,
        );
        if (!_active || !allowed) return;
      }
      final next = await widget.switchEdition!(selected);
      pending = next;
      if (!_active) return;
      final ready = await _controls.changeQuality(
        next.address, selected.format, selected.seekable,
      );
      if (!ready) throw const PlaybackFailure(PlaybackIssue.unsupported, null);
      if (!_active) return;
      final previous = _lease;
      _lease = next;
      _edition = selected;
      pending = null;
      if (selected.id != old?.id) {
        _renew = false;
        if (selected.id == _backup?.id) _backup = null;
      }
      _scheduleRenewal();
      _captions.qualityChanged();
      _timeline = const (markers: [], transcript: [], previewIntervalMs: null);
      unawaited(_loadTimeline());
      if (fallback) notify(context, s.videoFallbackStarted);
      await previous?.close();
    } catch (error) {
      if (renewal) _renew = false;
      if (mounted && !_sealed) {
        notify(context, switch (error) {
          PlaybackFailure(issue: PlaybackIssue.expired) => s.videoExpired,
          PlaybackFailure(issue: PlaybackIssue.permission) => s.videoPermission,
          _ => s.videoUnavailable,
        });
      }
    } finally {
      if (mounted) setState(() => _switching = false);
      await pending?.close().catchError((Object _) {});
    }
  }

  @override
  void dispose() {
    _renewal?.cancel();
    WidgetsBinding.instance.removeObserver(this);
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
    return PopScope(
      canPop: !wide,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && wide && mounted) setState(() => _theater = false);
      },
      child: Scaffold(
        appBar: wide
            ? null
            : AppBar(
                title: Text(
                  widget.title ?? s.videoPlayer,
                  overflow: TextOverflow.ellipsis,
                ),
                actions: [
                  if (widget.lease == null)
                    IconButton(
                      tooltip: s.videoOffline,
                      icon: const Icon(Icons.video_library_outlined),
                      onPressed: _downloads,
                    ),
                  if (_selected && !unavailable) ...[
                    ListenableBuilder(
                      listenable: _captions,
                      builder: (context, _) => IconButton(
                        tooltip: s.videoCaptions,
                        isSelected: _captions.visible,
                        onPressed: _switching ? null : _subtitles,
                        icon: const Icon(Icons.closed_caption_outlined),
                        selectedIcon: const Icon(Icons.closed_caption_rounded),
                      ),
                    ),
                    ListenableBuilder(
                      listenable: _captions,
                      builder: (context, _) {
                        if (_edition == null && _timeline.markers.isEmpty &&
                            _timeline.transcript.isEmpty && _captions.cues.isEmpty) {
                          return const SizedBox.shrink();
                        }
                        return IconButton(
                          tooltip: s.videoRemoteControls,
                          onPressed: _switching || _sharing ? null : _actions,
                          icon: const Icon(Icons.tune_rounded),
                        );
                      },
                    ),
                  ],
                  if (!unavailable)
                    IconButton(
                      tooltip: s.videoExpand,
                      onPressed: () => setState(() => _theater = true),
                      icon: const Icon(Icons.fullscreen_rounded),
                    ),
                ],
              ),
        body: SafeArea(
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (unavailable)
                Center(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(Space.xl),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.videocam_off_outlined, size: 44),
                        const SizedBox(height: Space.lg),
                        Text(
                          _retired ? s.videoLocked : s.videoUnsupported,
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: Space.lg),
                        FilledButton.tonal(
                          onPressed: () => Navigator.of(context).pop(),
                          child: Text(s.back),
                        ),
                      ],
                    ),
                  ),
                )
              else
                VideoSurface(
                  address: _lease?.address,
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
              if (_switching)
                const Align(
                  alignment: Alignment.topCenter,
                  child: LinearProgressIndicator(),
                ),
              if (wide)
                PositionedDirectional(
                  top: Space.sm,
                  end: Space.sm,
                  child: IconButton.filledTonal(
                    tooltip: s.videoCollapse,
                    onPressed: () => setState(() => _theater = false),
                    icon: const Icon(Icons.fullscreen_exit_rounded),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
