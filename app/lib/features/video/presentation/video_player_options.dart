import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../sources/domain/source_video.dart';
import '../../security/security_controller.dart';

enum PlayerAction {
  previousEpisode, episodes, nextEpisode, chooseSaved,
  quality, timeline, storyboard, share, reload, autoRefresh, backup, save,
}

class PlayerActions extends StatelessWidget {
  const PlayerActions({
    super.key,
    required this.edition,
    required this.backup,
    required this.multiple,
    required this.renew,
    required this.share,
    required this.hasChapters,
    required this.hasPreview,
    required this.hasTranscript,
    this.episodes,
    this.canChooseSaved = false,
  });

  final PlaybackEdition? edition;
  final PlaybackEdition? backup;
  final bool multiple;
  final bool renew;
  final bool share;
  final bool hasChapters;
  final bool hasPreview;
  final bool hasTranscript;
  final bool canChooseSaved;
  final ({String? previous, String current, String? next})? episodes;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final edition = this.edition;
    Widget tile(PlayerAction action, IconData icon, String label, {Widget? subtitle}) =>
        ListTile(
          leading: Icon(icon),
          title: Text(label),
          subtitle: subtitle,
          onTap: () => Navigator.pop(context, action),
        );
    return ListView(
      padding: Space.sheet,
      shrinkWrap: true,
      children: [
        Text(s.videoRemoteControls, style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: Space.lg),
        if (episodes case final series?) ...[
          SettingsGroup(
            children: [
              tile(PlayerAction.episodes, Icons.format_list_numbered_rounded,
                  s.videoEpisodes, subtitle: Text(series.current)),
              if (series.previous case final previous?)
                tile(PlayerAction.previousEpisode, Icons.skip_previous_rounded,
                    s.listeningPreviousEpisode, subtitle: Text(previous)),
              if (series.next case final next?)
                tile(PlayerAction.nextEpisode, Icons.skip_next_rounded,
                    s.listeningNextEpisode, subtitle: Text(next)),
            ],
          ),
          const SizedBox(height: Space.md),
        ],
        SettingsGroup(
          children: [
            if (canChooseSaved)
              tile(PlayerAction.chooseSaved, Icons.video_library_outlined,
                  s.listeningChooseSaved),
            if (edition != null && multiple)
              tile(PlayerAction.quality, Icons.high_quality_outlined, s.playerSwitch,
                  subtitle: EditionInfo(edition)),
            if (hasPreview)
              tile(PlayerAction.storyboard, Icons.movie_filter_outlined, s.videoStoryboard),
            if (hasChapters || hasTranscript)
              tile(
                PlayerAction.timeline, Icons.list_alt_rounded,
                hasTranscript
                    ? s.videoTranscript
                    : s.videoChapters,
              ),
            if (edition != null) ...[
              if (edition.lookup != null)
                tile(PlayerAction.reload, Icons.refresh_rounded, s.videoReload,
                    subtitle: multiple ? null : EditionInfo(edition))
              else if (!multiple)
                ListTile(
                  leading: const Icon(Icons.play_circle_outline),
                  title: Text(s.videoNowPlaying),
                  subtitle: EditionInfo(edition),
                ),
              if (edition.lookup != null && edition.expiresAt != null &&
                  !edition.live && !edition.replay)
                SwitchListTile(
                  title: Text(s.videoAutoRefresh),
                  subtitle: Text(s.videoAutoRefreshHint),
                  value: renew,
                  onChanged: (_) => Navigator.pop(context, PlayerAction.autoRefresh),
                ),
              if (multiple && !edition.live)
                tile(PlayerAction.backup, Icons.alt_route_rounded, s.videoFallback,
                    subtitle: backup == null
                        ? Text(s.videoFallbackHint)
                        : EditionInfo(backup!)),
              if (edition.downloadAllowed && !edition.adaptive && !edition.live && !edition.replay)
                tile(PlayerAction.save, Icons.download_outlined, s.videoSaveOffline),
              if (share)
                tile(PlayerAction.share, Icons.cast_rounded, s.videoDestinations),
            ],
          ],
        ),
      ],
    );
  }
}

class PlayerEditionPicker extends StatelessWidget {
  const PlayerEditionPicker({
    super.key,
    required this.candidates,
    required this.backup,
    required this.selectedId,
    required this.backupId,
    this.onPicked,
  });

  final List<PlaybackEdition> candidates;
  final bool backup;
  final String? selectedId;
  final String? backupId;
  final ValueChanged<PlaybackEdition>? onPicked;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final remove = backup && backupId != null && onPicked == null;
    return ListView.builder(
      padding: Space.sheet,
      shrinkWrap: true,
      itemCount: 1 + (remove ? 1 : 0) + candidates.length,
      itemBuilder: (context, index) {
        if (index == 0) {
          return Padding(
            padding: const EdgeInsets.only(bottom: Space.lg),
            child: Text(
              backup ? s.videoFallback : s.playerSwitch,
              style: Theme.of(context).textTheme.titleLarge,
            ),
          );
        }
        if (remove && index == 1) {
          return ListTile(
            leading: const Icon(Icons.link_off_rounded),
            title: Text(s.videoStopFallback),
            onTap: () => Navigator.pop(context, -1),
          );
        }
        final slot = index - (remove ? 2 : 1);
        final item = candidates[slot];
        // A server is a group of choices. It may have the active stream's
        // ID and still contain other qualities and languages.
        final current = !item.deferred && item.id == selectedId;
        final active = backup ? !item.deferred && item.id == backupId : current;
        final enabled = !current && (!backup || (!item.live && !active));
        return ListTile(
          selected: active,
          enabled: enabled,
          leading: Icon(item.deferred
              ? Icons.dns_outlined
              : item.audioOnly ? Icons.headphones_rounded : Icons.high_quality_outlined),
          title: Text(item.label.isEmpty ? item.host : item.label),
          subtitle: EditionInfo(item),
          trailing: current && backup
              ? Icon(Icons.play_circle_outline, semanticLabel: s.videoNowPlaying)
              : active
              ? const Icon(Icons.check_rounded)
              : item.deferred
              ? const Icon(Icons.chevron_right_rounded)
              : null,
          onTap: !enabled ? null : () {
            if (onPicked case final pick?) {
              pick(item);
            } else {
              Navigator.pop(context, slot);
            }
          },
        );
      },
    );
  }
}

class EditionInfo extends StatelessWidget {
  const EditionInfo(this.item, {super.key});
  final PlaybackEdition item;

  static Iterable<String?> _selection(PlaybackEdition item) => [
      if (item.resolution case final pixels?) '${pixels}p',
      item.language,
      item.server,
      item.edition,
    ];

  static String summary(PlaybackEdition item) {
    final parts = _selection(item).whereType<String>().where((entry) => entry.isNotEmpty).toSet();
    return parts.isEmpty
        ? (item.label.isEmpty ? item.host : item.label)
        : parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final metadata = [
      ..._selection(item),
      item.codec,
      if (item.format case final format?) format.toUpperCase(),
      if (!item.deferred && !item.seekable && !item.live) context.l10n.videoNoSeek,
      if (!item.deferred) item.host,
    ].whereType<String>().where((entry) => entry.isNotEmpty).toSet();
    if (metadata.isEmpty) return const SizedBox.shrink();
    final details = metadata.join(' · ');
    return Tooltip(
      message: details,
      excludeFromSemantics: true,
      child: Text(details, overflow: TextOverflow.ellipsis, maxLines: 4),
    );
  }
}


/// A server can yield multiple independent editions. Display rows as they
/// arrive, and keep the usable ones if a later page fails.
class PlayerServerPicker extends StatefulWidget {
  const PlayerServerPicker({
    super.key,
    required this.load,
    required this.selectedId,
    required this.backup,
    this.backupId,
  });

  final Stream<List<PlaybackEdition>> Function(BuildContext) load;
  final String? selectedId;
  final bool backup;
  final String? backupId;

  @override
  State<PlayerServerPicker> createState() => _PlayerServerPickerState();
}

class _PlayerServerPickerState extends State<PlayerServerPicker> {
  final _items = <String, PlaybackEdition>{};
  StreamSubscription<List<PlaybackEdition>>? _stream;
  bool _done = false;
  PlaybackIssue? _issue;
  bool _sealed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  void _load() {
    if (!mounted || _sealed || ModalRoute.isCurrentOf(context) == false) return;
    if (!_done && _stream != null) return;
    if (_done) {
      setState(() {
        _done = false;
        _issue = null;
      });
    }
    // Keep earlier rows usable during a retry. Only a complete response
    // supersedes choices that were missing from a partial response.
    final received = <String>{};
    try {
      _stream = widget.load(context).listen(
        (batch) {
          if (!mounted || _sealed) return;
          setState(() {
            for (final item in batch) {
              received.add(item.id);
              _items[item.id] = item;
            }
          });
        },
        onError: _failed,
        onDone: () {
          if (!mounted || _sealed) return;
          setState(() {
            if (received.isEmpty) {
              _issue = PlaybackIssue.unavailable;
            } else {
              _items.removeWhere((id, _) => !received.contains(id));
            }
            _done = true;
          });
        },
        cancelOnError: true,
      );
    } catch (error) {
      _failed(error);
    }
  }

  void _failed(Object error) {
    if (!mounted || _sealed) return;
    setState(() {
      _issue = error is PlaybackFailure ? error.issue : PlaybackIssue.unavailable;
      if (_issue == PlaybackIssue.permission) _items.clear();
      _done = true;
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_sealed && SecurityScope.maybeOf(context)?.sealed == true) {
      _sealed = true;
      _items.clear();
      unawaited(_stream?.cancel());
    }
  }

  @override
  void dispose() {
    unawaited(_stream?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (!_done && !_sealed) const LinearProgressIndicator(),
      if (_issue != null || _sealed)
        ListTile(
          title: Text(_sealed
              ? context.l10n.videoLocked
              : switch (_issue) {
                  PlaybackIssue.permission => context.l10n.videoPermission,
                  PlaybackIssue.expired => context.l10n.videoExpired,
                  _ => _items.isEmpty ? context.l10n.videoUnavailable : context.l10n.videoPartial,
                }),
          leading: !_sealed && (_issue == PlaybackIssue.unavailable ||
                  _issue == PlaybackIssue.busy)
              ? IconButton(
                  tooltip: context.l10n.retry,
                  icon: const Icon(Icons.refresh_rounded),
                  onPressed: _load,
                )
              : null,
          trailing: IconButton(
            tooltip: context.l10n.close,
            icon: const Icon(Icons.close_rounded),
            onPressed: () => Navigator.pop(context),
          ),
        ),
      if (!_sealed && _items.isNotEmpty)
        Flexible(
          child: PlayerEditionPicker(
            candidates: _items.values.toList(growable: false),
            backup: widget.backup,
            selectedId: widget.selectedId,
            backupId: widget.backupId,
            onPicked: (item) => Navigator.pop(context, item),
          ),
        )
      else if (!_done && !_sealed)
        Padding(padding: Space.sheet, child: Text(context.l10n.videoResolve)),
    ],
  );
}
