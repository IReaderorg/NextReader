import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals, mapEquals;
import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/controls.dart';
import '../../../design/motion.dart';
import '../../../design/navigation.dart' show HomeToolbar;
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../security/security_controller.dart';
import '../../sources/domain/source_video.dart';
import '../domain/offline_media.dart';
import '../video_services.dart';
import 'video_timeline.dart' show playbackTime;

enum _MediaFilter { all, video, audio, resume, unfinished }
enum _MediaAction { play, pause, resume, subtitle, remove }

String? videoEpisodeNumber(AppStrings s, int? season, int? episode) =>
    switch ((season, episode)) {
      (final int season, final int episode) =>
        s.videoSeasonEpisode(s.formatNumber(season), s.formatNumber(episode)),
      (final int season, null) => s.videoSeason(s.formatNumber(season)),
      (null, final int episode) => s.videoEpisode(s.formatNumber(episode)),
      _ => null,
    };

/// Browsing the saved library never opens the provider. Only a selected
/// edition with a live, reviewed lease can start or resume a transfer.
class OfflineMediaPage extends StatefulWidget {
  const OfflineMediaPage({
    super.key,
    required this.open,
    this.current,
    this.title,
    this.episode,
    this.host,
    this.subtitleDownloads = const {},
    this.hasTimeline = false,
  });

  final PlaybackLease? current;
  final String? title, host;
  final OfflineEpisode? episode;
  final Map<int, String> subtitleDownloads;
  final bool hasTimeline;
  final Future<void> Function(MediaFile, PlaybackLease) open;

  @override
  State<OfflineMediaPage> createState() => _OfflineMediaPageState();
}

class _OfflineMediaPageState extends State<OfflineMediaPage> with WidgetsBindingObserver {
  Timer? _timer;
  ModalRoute<dynamic>? _review;
  final _search = TextEditingController();
  final _scroll = ScrollController(keepScrollOffset: false);
  String _query = '';
  List<String> _terms = const [];
  _MediaFilter _filter = _MediaFilter.all;
  bool _searching = false;
  SecurityController? _security;
  int? _session;
  bool _onStage = false;
  bool _foreground = true;
  bool _blocked = true;
  bool _working = false;
  bool _listing = false;
  int _revision = 0;
  List<MediaFile>? _items;
  Map<String, OfflineEdition> _details = const {};
  MediaFile? _matching;
  FileIssue? _issue;
  final _positions = <String, ({int resume, int duration})>{};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final active = state == AppLifecycleState.resumed;
    if (_foreground == active) return;
    _foreground = active;
    _visibilityChanged();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final security = SecurityScope.maybeOf(context);
    final disabled = security?.sealed == true ||
        ReadingScope.maybeOf(context)?.incognito != false;
    final visible = ModalRoute.isCurrentOf(context) != false;
    final changed = _onStage != visible;
    _onStage = visible;
    if (_blocked != disabled || !identical(security, _security) ||
        security?.coverSession != _session) {
      _security = security;
      _session = security?.coverSession;
      _blocked = disabled;
      _reset();
    } else if (changed) {
      _visibilityChanged();
    }
  }

  @override
  void didUpdateWidget(OfflineMediaPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.current, oldWidget.current) ||
        widget.episode != oldWidget.episode ||
        widget.host != oldWidget.host || widget.title != oldWidget.title) {
      _reset();
    }
  }

  void _reset() {
    _revision++;
    _timer?.cancel();
    _search.clear();
    _query = '';
    _terms = const [];
    _searching = false;
    _filter = _MediaFilter.all;
    _positions.clear();
    _items = null;
    _details = const {};
    _matching = null;
    _working = _listing = false;
    _issue = null;
    final review = _review;
    _review = null;
    if (review != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (review.isActive) review.navigator?.removeRoute(review);
      });
    }
    if (_visible) unawaited(_refresh());
  }

  void _visibilityChanged() {
    _timer?.cancel();
    if (_working || _review != null) return;
    _revision++;
    _listing = false;
    if (_visible) unawaited(_refresh());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  bool get _visible => mounted && !_blocked && _foreground && _onStage;

  bool _active(int revision) => mounted && !_blocked && _revision == revision &&
      _session == _security?.coverSession && _security?.sealed != true;

  bool _current(int revision) =>
      _active(revision) && _foreground && ModalRoute.isCurrentOf(context) != false;

  Future<void> _refresh({bool tick = false}) async {
    if (_listing || !_visible || _working) return;
    _timer?.cancel();
    final revision = _revision;
    _listing = true;
    try {
      final current = widget.current;
      final includePositions = !tick && _security?.sealed == false;
      final downloads = mediaDownloads;
      final MediaLibrary library = downloads is EpisodeDownloads
          ? await downloads.library(includePositions: includePositions)
          : (
              files: await downloads.list(includePositions: includePositions),
              details: const <String, OfflineEdition>{},
            );
      final rows = library.files;
      if (!_active(revision) || !_visible) return;
      var id = _matching?.id;
      FileIssue? issue = tick ? _issue : null;
      if (current?.closing == true) {
        id = null;
        issue = FileIssue.expired;
      } else if (current != null && !tick) {
        try {
          id = (await mediaDownloads.matching(current))?.id;
        } on OfflineMediaError catch (error) {
          id = null;
          issue = error.issue;
        }
      }
      if (!_active(revision) || !_visible) return;
      final matched = id == null ? null : rows.where((row) => row.id == id).firstOrNull;
      // History belongs to the local list. The matching operation returns
      // only an edition identity and never overrides a saved position.
      final ready = {for (final row in rows) if (row.state == FileState.ready) row.id};
      final completed = tick && ready.any((id) => !_positions.containsKey(id));
      if (includePositions) {
        _positions.clear();
        for (final row in rows) {
          if (row.state == FileState.ready) {
            _positions[row.id] = (resume: row.resumeMs, duration: row.durationMs);
          }
        }
      } else {
        _positions.removeWhere((key, _) => !ready.contains(key));
      }
      // Pin the reviewed edition. A stalled transfer need not rebuild the
      // search bar and visible cards each second.
      final next = matched == null
          ? rows
          : [matched, for (final row in rows) if (row.id != matched.id) row];
      if (!tick || !listEquals(next, _items) || !mapEquals(library.details, _details) ||
          _matching?.id != id || _issue != issue) {
        setState(() {
          _items = next;
          _details = library.details;
          _matching = matched;
          _issue = issue;
        });
      }
      if (completed && _security?.sealed == false) {
        _timer = Timer(Duration.zero, _refresh);
      } else if (_items!.any((row) => row.state == FileState.downloading)) {
        _timer = Timer(const Duration(seconds: 1), () => _refresh(tick: true));
      }
    } catch (error) {
      if (_active(revision) && _visible) {
        setState(() => _issue =
            error is OfflineMediaError ? error.issue : FileIssue.storage);
      }
    } finally {
      if (_active(revision)) _listing = false;
    }
  }

  Future<void> _act(Future<void> Function(int) action, {bool refresh = true}) async {
    if (_working || !_current(_revision)) return;
    _timer?.cancel();
    final revision = ++_revision;
    setState(() {
      _listing = false;
      _working = true;
    });
    try {
      await action(revision);
    } catch (error) {
      if (_current(revision)) {
        final issue = error is OfflineMediaError ? error.issue : FileIssue.storage;
        notify(context, _error(context.l10n, issue));
      }
    } finally {
      if (_active(revision)) {
        _review = null;
        setState(() => _working = false);
        if (refresh) unawaited(_refresh());
      }
    }
  }

  bool get _eligible => widget.current?.closing == false &&
      widget.host?.trim().isNotEmpty == true &&
      widget.title?.trim().isNotEmpty == true && _issue == null && _items != null;

  bool _selected(MediaFile item) => _eligible && item.id == _matching?.id;

  bool _hasPosition(MediaFile item) => item.state == FileState.ready &&
      (_positions[item.id]?.resume ?? 0) > 0;

  bool _canRetry(MediaFile item) => switch (item.issue) {
    FileIssue.changed || FileIssue.unsupported || FileIssue.permission => false,
    _ => true,
  };

  bool _resumable(MediaFile file) => _selected(file) && _canRetry(file) &&
      (file.state == FileState.paused || file.state == FileState.failed);

  bool _captionEligible(MediaFile item) => _selected(item) &&
      (item.state == FileState.downloading || item.state == FileState.ready) &&
      widget.subtitleDownloads.isNotEmpty;

  Future<void> _save([MediaFile? resume]) => _act((revision) async {
    final s = context.l10n;
    final lease = widget.current;
    final title = widget.title;
    final episode = widget.episode;
    final host = widget.host;
    final timeline = widget.hasTimeline;
    if (!_eligible || lease == null || title == null || host == null ||
        (resume == null ? _matching != null : !_resumable(resume))) return;
    bool unchanged() => _current(revision) && identical(widget.current, lease) &&
        !lease.closing && widget.host == host && widget.title == title &&
        widget.episode == episode &&
        widget.hasTimeline == timeline && _matching?.id == resume?.id;
    final action = resume == null ? s.download
        : resume.state == FileState.failed ? s.retry : s.resume;
    final consent = timeline
        ? s.offlineCaptionTimelineConsent(host)
        : s.videoOfflineConsent(host);
    final selection = resume == null
        ? [title, ?_episodeContext(s, title, episode)].join(' · ')
        : _identity(s, resume);
    final approved = await confirmReaderAction(
      context,
      resume == null ? s.videoSaveOffline : action,
      '$selection\n\n$consent',
      action: action,
      onRoute: (route) => _review = route,
    );
    if (!approved || !unchanged()) return;
    final downloads = mediaDownloads;
    // Resuming must retain the original edition and file identity.
    if (resume == null && episode != null && episode.workTitle.trim().isNotEmpty &&
        downloads is EpisodeDownloads) {
      await downloads.saveEpisode(
        current: lease,
        title: title,
        episode: episode,
        approved: unchanged,
      );
      return;
    }
    await downloads.save(
      current: lease,
      title: title,
      resumeId: resume?.id,
      approved: unchanged,
    );
  });

  Future<void> _saveSubtitle(MediaFile item) => _act((revision) async {
    final lease = widget.current;
    final host = widget.host;
    if (lease == null || host == null || !_captionEligible(item)) {
      return;
    }
    final options = widget.subtitleDownloads.entries.toList(growable: false);
    if (options.isEmpty) return;
    final previous = item.subtitle;
    final selection = options.length == 1
        ? options.single
        : await sheet<MapEntry<int, String>>(
            context,
            Builder(builder: (context) {
              _review = ModalRoute.of(context);
              final s = context.l10n;
              return ListView.builder(
                padding: Space.sheet,
                shrinkWrap: true,
                itemCount: options.length + 1,
                itemBuilder: (context, index) {
                  if (index == 0) {
                    return Padding(
                      padding: const EdgeInsets.only(bottom: Space.md),
                      child: Text(
                        previous == null ? s.offlineCaptionDownload : s.offlineCaptionReplace,
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                    );
                  }
                  final option = options[index - 1];
                  return ListTile(
                    leading: const Icon(Icons.subtitles_outlined),
                    title: MetadataLabel(option.value, maxLines: 2),
                    subtitle: Text(s.offlineCaptionTrack(s.formatNumber(option.key + 1))),
                    onTap: () => Navigator.pop(context, option),
                  );
                },
              );
            }),
          );
    if (selection == null || !mounted || !_active(revision)) return;
    bool unchanged() => _current(revision) && !lease.closing &&
        identical(widget.current, lease) && widget.host == host &&
        _matching?.id == item.id &&
        widget.subtitleDownloads[selection.key] == selection.value;
    if (!unchanged()) return;
    final s = context.l10n;
    final approved = await confirmReaderAction(
      context,
      previous == null ? s.offlineCaptionDownload : s.offlineCaptionReplace,
      previous == null
          ? s.offlineCaptionConsent(selection.value, host, item.title)
          : s.offlineCaptionReplaceConsent(previous, selection.value, host, item.title),
      action: previous == null ? s.download : s.offlineCaptionReplace,
      onRoute: (route) => _review = route,
    );
    if (!approved || !unchanged()) return;
    try {
      final saved = await mediaDownloads.saveSubtitle(
        current: lease,
        id: item.id,
        index: selection.key,
        language: selection.value,
        approved: unchanged,
      );
      if (mounted && unchanged() && saved.subtitle == selection.value) {
        notify(context, context.l10n.offlineCaptionSaved(selection.value));
      }
    } on OfflineMediaError catch (error) {
      if (error.issue == FileIssue.permission || error.issue == FileIssue.expired ||
          error.issue == FileIssue.changed) {
        rethrow;
      }
      if (mounted && unchanged()) notify(context, context.l10n.offlineCaptionFailed);
    }
  });

  Future<void> _clearPositions() => _act((revision) async {
    final s = context.l10n;
    final approved = await confirmReaderAction(
      context, s.videoHistoryClear, s.videoHistoryExplain, action: s.remove,
      onRoute: (route) => _review = route,
    );
    if (!approved || !_current(revision)) return;
    try {
      await videoHistory.clear(approved: () => _current(revision));
      if (_active(revision)) _positions.clear();
      if (_current(revision)) notify(context, s.videoHistoryCleared);
    } on PlaybackFailure {
      if (_current(revision)) notify(context, s.videoHistoryIssue);
    }
  });

  Future<void> _play(MediaFile item) => _act((revision) async {
    if (item.state != FileState.ready) return;
    final lease = await mediaDownloads.play(item.id);
    try {
      if (_current(revision) && !lease.closing) await widget.open(item, lease);
    } finally {
      await lease.close();
    }
  });

  Future<void> _remove(MediaFile item) => _act((revision) async {
    final s = context.l10n;
    final approved = await confirmReaderAction(
      context, s.remove, s.videoOfflineRemove(_identity(s, item)), action: s.remove,
      onRoute: (route) => _review = route,
    );
    if (!approved || !_current(revision)) return;
    await mediaDownloads.remove(item.id);
    if (_active(revision)) {
      _positions.remove(item.id);
      if (_details.containsKey(item.id)) {
        _details = Map.of(_details)..remove(item.id);
      }
      _items = _items?.where((row) => row.id != item.id).toList(growable: false);
      if (_matching?.id == item.id) _matching = null;
      if (_items?.isEmpty == true) {
        _search.clear();
        _query = '';
        _terms = const [];
        _searching = false;
        _filter = _MediaFilter.all;
      }
    }
  });

  String? _episodeContext(AppStrings s, String title, OfflineEpisode? episode) {
    if (episode == null) return null;
    final work = episode.workTitle.trim();
    final number = videoEpisodeNumber(s, episode.season, episode.episode);
    final shown = title.trim().toLowerCase();
    final parts = [
      if (number != null && !shown.contains(number.toLowerCase())) number,
      if (work.isNotEmpty && work.toLowerCase() != shown) work,
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  List<String> _editionParts(MediaFile item) {
    final edition = _details[item.id];
    final quality = item.quality.trim();
    final resolution = edition?.resolution;
    final seen = {'', item.format.trim().toLowerCase()};
    final labels = [
      quality,
      if (resolution != null && !quality.toLowerCase().contains('${resolution}p'))
        '${resolution}p',
      ?edition?.language,
      ?edition?.edition,
      ?edition?.codec,
    ];
    return [
      for (final label in labels)
        if (seen.add(label.trim().toLowerCase())) label,
    ];
  }

  String _identity(AppStrings s, MediaFile item) => [
    item.title,
    ?_episodeContext(s, item.title, _details[item.id]?.episode),
    item.audioOnly ? s.offlineMediaAudio : s.offlineMediaVideo,
    ..._editionParts(item),
    if (item.format.isNotEmpty) item.format,
    _status(s, item),
    _size(s, item),
  ].join(' · ');

  String _error(AppStrings s, FileIssue issue) => switch (issue) {
    FileIssue.expired => s.videoExpired,
    FileIssue.permission => s.videoPermission,
    FileIssue.changed => s.videoOfflineChanged,
    FileIssue.network => s.videoUnavailable,
    FileIssue.unavailable => s.videoNotPlayable,
    FileIssue.unsupported => s.videoOfflineUnsupported,
    FileIssue.limit => s.videoOfflineLimit,
    FileIssue.busy => s.offlineMediaBusy,
    FileIssue.storage => s.videoOfflineFailed,
  };

  _MediaAction? _primary(MediaFile item) => switch (item.state) {
    FileState.ready => _MediaAction.play,
    FileState.downloading => _MediaAction.pause,
    FileState.failed || FileState.paused =>
        _resumable(item) ? _MediaAction.resume : null,
  };

  Future<void> _perform(MediaFile item, _MediaAction action) => switch (action) {
    _MediaAction.play => _play(item),
    _MediaAction.pause => _act((_) => mediaDownloads.pause(item.id)),
    _MediaAction.resume => _save(item),
    _MediaAction.subtitle => _saveSubtitle(item),
    _MediaAction.remove => _remove(item),
  };

  String _status(AppStrings s, MediaFile item) => switch (item.state) {
    FileState.downloading => s.videoOfflineLoading,
    FileState.ready => s.completed,
    FileState.paused => s.videoOfflinePaused,
    FileState.failed => s.offlineMediaFailed,
  };

  String _playLabel(AppStrings s, MediaFile item) {
    final at = _positions[item.id]?.resume ?? 0;
    return at > 0 ? s.offlineMediaResumeAt(playbackTime(s, at)) : s.play;
  }

  (IconData, String) _control(AppStrings s, MediaFile item, _MediaAction action) =>
      switch (action) {
        _MediaAction.play => (Icons.play_arrow_rounded, _playLabel(s, item)),
        _MediaAction.pause => (Icons.pause_rounded, s.pause),
        _MediaAction.resume => item.state == FileState.failed
            ? (Icons.refresh_rounded, s.retry)
            : (Icons.download_rounded, s.resume),
        _MediaAction.subtitle => (
          Icons.subtitles_outlined,
          item.subtitle == null ? s.offlineCaptionDownload : s.offlineCaptionReplace,
        ),
        _MediaAction.remove => (Icons.delete_outline_rounded, s.remove),
      };

  String _size(AppStrings s, MediaFile item) {
    if (item.state == FileState.ready || item.total <= 0) {
      return s.pluginSize(s.formatNumber(item.received));
    }
    return s.pluginSize(s.statsProgress(item.received, item.total));
  }

  Widget _progress(AppStrings s, MediaFile item) {
    final at = _positions[item.id];
    final ready = item.state == FileState.ready;
    final current = ready ? at?.resume ?? 0 : item.received;
    final total = ready ? at?.duration ?? 0 : item.total;
    if (ready && (current <= 0 || total <= 0)) return const SizedBox.shrink();
    if (total <= 0) {
      return item.state == FileState.downloading ? const LoadingBar() : const SizedBox.shrink();
    }
    return LinearProgressIndicator(
      borderRadius: Space.pill,
      value: (current / total).clamp(0, 1).toDouble(),
      semanticsLabel: ready ? s.playerPosition : _status(s, item),
      semanticsValue: ready
          ? playbackTime(s, current)
          : s.readerProgressPercent((current * 100 ~/ total).clamp(0, 100)),
    );
  }

  Widget _metadata(AppStrings s, MediaFile item, {bool details = false}) {
    final ready = item.state == FileState.ready;
    final position = _positions[item.id];
    final type = item.audioOnly ? s.offlineMediaAudio : s.offlineMediaVideo;
    final episode = _episodeContext(s, item.title, _details[item.id]?.episode);
    final parts = _editionParts(item);
    final issue = item.issue;
    final unfinished = item.state == FileState.paused || item.state == FileState.failed;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_selected(item))
          Text(
            s.offlineCurrentSelection,
            style: Theme.of(context).textTheme.labelLarge?.copyWith(
              color: Theme.of(context).colorScheme.primary,
            ),
          ),
        if (episode != null)
          MetadataLabel(episode, maxLines: details ? 6 : 2),
        if (details) ...[
          Text(type),
          if (parts.isNotEmpty) MetadataLabel(parts.join(' · '), maxLines: 5),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.insert_drive_file_outlined),
            title: Text(s.offlineMediaFormat),
            subtitle: MetadataLabel(item.format, maxLines: 2),
          ),
        ] else
          MetadataLabel([
            type, ...parts, if (item.format.isNotEmpty) item.format,
          ].join(' · '), maxLines: 2),
        Text([
          _status(s, item),
          if (!ready && item.total > 0)
            s.readerProgressPercent((item.received * 100 ~/ item.total).clamp(0, 100)),
          if (ready && (position?.duration ?? 0) > 0)
            playbackTime(s, position!.duration),
        ].join(' · ')),
        if (details) Text(_size(s, item)),
        if (ready && (position?.resume ?? 0) > 0) Text(_playLabel(s, item)),
        if (item.hasTimeline) Text(s.offlineCaptionTimeline),
        if (item.subtitle case final language?) Text(s.videoSubtitleList(language)),
        if (issue != null)
          Text(
            _error(s, issue),
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        if (unfinished && !_selected(item) && _canRetry(item))
          Text(s.videoOfflineResume),
        if (details || !ready || (position?.resume ?? 0) > 0) ...[
          const SizedBox(height: Space.sm),
          _progress(s, item),
        ],
      ],
    );
  }

  Future<void> _inspect(MediaFile item) async {
    _MediaAction? selected;
    int? issued;
    await _act((revision) async {
      issued = revision;
      selected = await sheet<_MediaAction>(
        context,
        Builder(
          builder: (context) {
            _review = ModalRoute.of(context);
            final s = context.l10n;
            final primary = _primary(item);
            return ListView(
              padding: Space.sheet,
              shrinkWrap: true,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Semantics(
                        header: true,
                        child: MetadataLabel(
                          item.title,
                          maxLines: 8,
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                      ),
                    ),
                    const CloseButton(),
                  ],
                ),
                const SizedBox(height: Space.md),
                _metadata(s, item, details: true),
                const SizedBox(height: Space.lg),
                SettingsGroup(
                  children: [
                    for (final action in [
                      ?primary,
                      if (_captionEligible(item)) _MediaAction.subtitle,
                      _MediaAction.remove,
                    ])
                      ActionTile(
                        icon: _control(s, item, action).$1,
                        title: _control(s, item, action).$2,
                        onTap: () => Navigator.pop(context, action),
                      ),
                  ],
                ),
              ],
            );
          },
        ),
      );
    }, refresh: false);
    final revision = issued;
    if (revision == null || !_current(revision)) return;
    if (selected case final action?) {
      await _perform(item, action);
    } else {
      await _refresh();
    }
  }

  Widget _item(MediaFile item) {
    final s = context.l10n;
    final primary = _primary(item);
    final button = primary == null ? null : _control(s, item, primary);
    final caption = _captionEligible(item) ? _control(s, item, _MediaAction.subtitle) : null;
    return Card.filled(
      key: ValueKey(item.id),
      margin: const EdgeInsets.only(bottom: Space.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListTile(
            contentPadding: const EdgeInsetsDirectional.fromSTEB(Space.md, Space.sm, Space.xs, Space.sm),
            leading: button == null || primary == null
                ? Icon(item.audioOnly ? Icons.headphones_rounded : Icons.movie_outlined)
                : IconButton.filledTonal(
                    tooltip: button.$2,
                    icon: Icon(button.$1),
                    onPressed: _working ? null : () => _perform(item, primary),
                  ),
            title: MetadataLabel(item.title, maxLines: 3),
            subtitle: _metadata(s, item),
            onTap: _working ? null : item.state == FileState.ready
                ? () => _play(item)
                : () => _inspect(item),
            trailing: IconButton(
              tooltip: s.moreOptions,
              icon: const Icon(Icons.more_vert),
              onPressed: _working ? null : () => _inspect(item),
            ),
          ),
          if (caption != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Space.sm),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  icon: Icon(caption.$1),
                  label: Text(caption.$2),
                  onPressed: _working ? null : () => _saveSubtitle(item),
                ),
              ),
            ),
        ],
      ),
    );
  }

  void _filterBy(_MediaFilter filter, String query) {
    final text = query.trim().toLowerCase();
    if (_filter == filter && _query == text) return;
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() {
      _query = text;
      _terms = text.isEmpty ? const [] : text.split(RegExp(r'\s+'));
      _filter = filter;
    });
  }

  void _clearSearch() {
    _search.clear();
    _filterBy(_filter, '');
  }

  void _closeSearch() {
    _clearSearch();
    setState(() => _searching = false);
  }

  bool _matches(AppStrings s, MediaFile item) {
    final included = switch (_filter) {
      _MediaFilter.all => true,
      _MediaFilter.video => !item.audioOnly,
      _MediaFilter.audio => item.audioOnly,
      _MediaFilter.resume => _hasPosition(item),
      _MediaFilter.unfinished => item.state != FileState.ready,
    };
    if (!included || _terms.isEmpty) return included;
    final edition = _details[item.id];
    final episode = edition?.episode;
    final season = episode?.season;
    final number = episode?.episode;
    final metadata = [
      item.title,
      ..._editionParts(item),
      item.format,
      ?item.subtitle,
      if (episode != null) ...[
        episode.workTitle,
        ?videoEpisodeNumber(s, season, number),
        if (season != null) 's$season',
        if (number != null) 'e$number',
        if (season != null && number != null) ...[
          's${season}e$number',
          's${season.toString().padLeft(2, '0')}e${number.toString().padLeft(2, '0')}',
        ],
      ],
    ].join(' ').toLowerCase();
    return _terms.every(metadata.contains);
  }

  Widget _header(AppStrings s, List<MediaFile>? rows, bool noResults) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_working || rows == null && _issue == null) const LoadingBar(),
        if (_issue case final issue?)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(_error(s, issue)),
            trailing: issue == FileIssue.expired && widget.current?.closing == true
                ? null
                : TextButton(onPressed: _working ? null : _refresh, child: Text(s.retry)),
          ),
        if (_eligible && _matching == null) ...[
          MetadataLabel(widget.title!, maxLines: 3, style: Theme.of(context).textTheme.titleMedium),
          if (_episodeContext(s, widget.title!, widget.episode) case final info?)
            MetadataLabel(info, maxLines: 3),
          const SizedBox(height: Space.sm),
          FilledButton.icon(
            onPressed: _working ? null : _save,
            icon: const Icon(Icons.download_rounded),
            label: Text(s.videoSaveOffline),
          ),
          const SizedBox(height: Space.md),
        ] else if (rows?.isEmpty == true && _issue == null)
          EmptyPanel(
            title: s.videoOffline,
            message: s.videoOfflineEmpty,
            icon: Icons.video_library_outlined,
          ),
        if ((rows?.length ?? 0) > 1 || _filter != _MediaFilter.all)
          Padding(
            padding: const EdgeInsets.only(bottom: Space.md),
            child: Wrap(
              spacing: Space.sm,
              runSpacing: Space.xs,
              children: [
                for (final option in _MediaFilter.values)
                  if (option != _MediaFilter.resume || _filter == option ||
                      rows?.any(_hasPosition) == true)
                    ChoiceChip(
                      label: Text(switch (option) {
                        _MediaFilter.all => s.all,
                        _MediaFilter.video => s.offlineMediaVideo,
                        _MediaFilter.audio => s.offlineMediaAudio,
                        _MediaFilter.resume => s.resume,
                        _MediaFilter.unfinished => s.offlineMediaUnfinished,
                      }),
                      selected: _filter == option,
                      onSelected: (_) => _filterBy(option, _query),
                    ),
              ],
            ),
          ),
        if (rows?.isNotEmpty == true && noResults)
          EmptyPanel(
            title: s.offlineMediaNoMatch,
            message: s.offlineMediaSearch,
            icon: Icons.search_off_rounded,
            action: TextButton(
              onPressed: () {
                _search.clear();
                _filterBy(_MediaFilter.all, '');
              },
              child: Text(s.clearSearch),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final items = _items;
    // The local store caps the shelf at 128 entries. Filtering already
    // displayed metadata must never ask a provider or open a player ticket.
    final rows = items?.where((item) => _matches(s, item)).toList(growable: false) ??
        const <MediaFile>[];
    return PopScope<void>(
      canPop: !_searching,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && _searching) _closeSearch();
      },
      child: Scaffold(
        body: SafeArea(
          child: Column(
            children: [
              HomeToolbar(
                s.videoOffline,
                leading: Navigator.canPop(context) ? const BackButton() : null,
                controller: _search,
                onClose: _searching ? _closeSearch : null,
                onSearch: (text) => _filterBy(_filter, text),
                onClear: _clearSearch,
                hint: s.offlineMediaSearch,
                actions: [
                  if (!_blocked && items?.isNotEmpty == true)
                    IconButton(
                      tooltip: s.offlineMediaSearch,
                      onPressed: () => setState(() => _searching = true),
                      icon: const Icon(Icons.search_rounded),
                    ),
                  if (!_blocked && widget.current == null)
                    IconButton(
                      tooltip: s.videoHistoryClear,
                      icon: const Icon(Icons.manage_history_rounded),
                      onPressed: _working ? null : _clearPositions,
                    ),
                  if (!_blocked)
                    IconButton(
                      tooltip: s.refresh,
                      onPressed: _working ? null : _refresh,
                      icon: const Icon(Icons.refresh_rounded),
                    ),
                ],
              ),
              Expanded(
                child: Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 720),
                    child: _blocked
                        ? EmptyPanel(
                            title: s.videoOffline,
                            message: s.videoOfflineBlocked,
                            icon: Icons.lock_outline,
                          )
                        : RefreshIndicator(
                            onRefresh: _refresh,
                            child: ListView.builder(
                              controller: _scroll,
                              physics: const AlwaysScrollableScrollPhysics(),
                              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                              padding: const EdgeInsets.all(Space.lg),
                              itemCount: 1 + rows.length,
                              itemBuilder: (_, index) => index == 0
                                  ? _header(s, items, rows.isEmpty)
                                  : _item(rows[index - 1]),
                            ),
                          ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
