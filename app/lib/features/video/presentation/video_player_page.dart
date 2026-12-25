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
import 'video_surface.dart';

class EditionInfo extends StatelessWidget {
  const EditionInfo(this.item, {super.key});
  final PlaybackEdition item;

  @override
  Widget build(BuildContext context) {
    final metadata = [
      item.server,
      item.language,
      item.edition,
      item.codec,
      if (item.format case final format?) format.toUpperCase(),
      if (item.resolution case final pixels?) '${pixels}p',
      if (!item.deferred) item.host,
    ].whereType<String>().where((entry) => entry.isNotEmpty).toSet();
    if (metadata.isEmpty) return const SizedBox.shrink();
    return Text(metadata.join(' · '), overflow: TextOverflow.ellipsis, maxLines: 3);
  }
}

class VideoPlayerPage extends StatefulWidget {
  const VideoPlayerPage.local({super.key})
    : title = null,
      edition = null,
      editions = const [],
      switchEdition = null,
      previewEdition = null,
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
       lease = lease;

  const VideoPlayerPage.source({
    super.key,
    required String title,
    required PlaybackEdition edition,
    required this.editions,
    required this.switchEdition,
    required this.previewEdition,
    required PlaybackLease lease,
  }) : title = title,
       edition = edition,
       lease = lease;

  final String? title;
  final PlaybackEdition? edition;
  final List<PlaybackEdition> editions;
  final Future<PlaybackLease> Function(PlaybackEdition)? switchEdition;
  final Future<PlaybackEdition> Function(PlaybackEdition)? previewEdition;
  final PlaybackLease? lease;

  @override
  State<VideoPlayerPage> createState() => _VideoPlayerPageState();
}

class _VideoPlayerPageState extends State<VideoPlayerPage> {
  final _controls = VideoControls();
  late final _captions = SubtitleControls(_controls);
  late PlaybackLease? _lease = widget.lease;
  late PlaybackEdition? _edition = widget.edition;
  PlaybackTimeline _timeline = const (markers: [], transcript: []);
  bool _selected = false;
  bool _switching = false;
  bool _sealed = false;
  bool _retired = false;
  bool _unavailable = false;
  bool _theater = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sealed = SecurityScope.maybeOf(context)?.sealed == true;
    if (_sealed && !_retired) {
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

  Future<void> _quality() async {
    if (_switching || widget.switchEdition == null) return;
    var selected = await sheet<PlaybackEdition>(
      context,
      Builder(
        builder: (context) => ListView(
          padding: Space.sheet,
          shrinkWrap: true,
          children: [
            Text(
              context.l10n.videoQuality,
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: Space.lg),
            SettingsGroup(
              children: [
                if (_edition?.downloadAllowed == true && _edition?.adaptive != true)
                  ListTile(
                    leading: const Icon(Icons.download_outlined),
                    title: Text(context.l10n.videoSaveOffline),
                    onTap: () {
                      Navigator.pop(context);
                      unawaited(_downloads(save: true));
                    },
                  ),
                if (_edition case final current?)
                  ListTile(
                    leading: const Icon(Icons.refresh_rounded),
                    title: Text(context.l10n.videoReload),
                    subtitle: EditionInfo(current),
                    onTap: () => Navigator.pop(context, current),
                  ),
                for (final item in widget.editions)
                  ListTile(
                    selected: item.id == _edition?.id,
                    leading: const Icon(Icons.high_quality_outlined),
                    title: Text(item.label.isEmpty ? item.host : item.label),
                    subtitle: EditionInfo(item),
                    trailing: item.id == _edition?.id
                        ? const Icon(Icons.check_rounded)
                        : null,
                    onTap: item.id == _edition?.id
                        ? null
                        : () => Navigator.pop(context, item),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
    if (!mounted || selected == null ||
        _sealed || _retired || !_controls.ready) return;
    if (selected.deferred) {
      setState(() => _switching = true);
      try {
        selected = await widget.previewEdition!(selected);
      } catch (_) {
        if (mounted) notify(context, context.l10n.videoUnavailable);
        return;
      } finally {
        if (mounted) setState(() => _switching = false);
      }
      if (!mounted || _sealed || _retired) return;
    }
    if (selected.host != _edition?.host) {
      final s = context.l10n;
      final allowed = await confirmReaderAction(
        context,
        s.videoChangeQuality,
        s.videoConsent(selected.host),
        action: s.play,
      );
      if (!mounted || !allowed || _sealed || _retired) return;
    }
    setState(() => _switching = true);
    PlaybackLease? pending;
    try {
      final next = await widget.switchEdition!(selected);
      pending = next;
      if (!mounted || _sealed || _retired || !_controls.ready) return;
      final ready = await _controls.changeQuality(
        next.address, selected.format, selected.seekable,
      );
      if (!ready) {
        throw const PlaybackFailure(PlaybackIssue.unsupported, null);
      }
      if (!mounted || _sealed || _retired) return;
      final previous = _lease;
      _lease = next;
      _edition = selected;
      _captions.qualityChanged();
      _timeline = const (markers: [], transcript: []);
      unawaited(_loadTimeline());
      pending = null;
      await previous?.close();
    } catch (error) {
      if (mounted && !_sealed) {
        final s = context.l10n;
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
                      builder: (context, _) {
                        if (_timeline.markers.isEmpty &&
                            _timeline.transcript.isEmpty &&
                            _captions.cues.isEmpty) return const SizedBox.shrink();
                        return IconButton(
                          tooltip: _timeline.transcript.isNotEmpty || _captions.cues.isNotEmpty
                              ? s.videoTranscript
                              : s.videoChapters,
                          onPressed: _switching ? null : _showTimeline,
                          icon: const Icon(Icons.list_alt_rounded),
                        );
                      },
                    ),
                    if (widget.editions.isNotEmpty)
                      IconButton(
                        tooltip: s.videoQuality,
                        onPressed: _switching ? null : _quality,
                        icon: const Icon(Icons.high_quality_outlined),
                      ),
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
