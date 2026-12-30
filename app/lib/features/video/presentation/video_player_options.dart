import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../security/security_controller.dart';
import '../../sources/domain/source.dart' show SourceIssue, sourceUrl;
import '../../sources/domain/source_video.dart';
import '../../sources/source_labels.dart' show SourceIssueLabel;

String playbackIssueLabel(
  AppStrings s,
  PlaybackIssue issue, {
  bool partial = false,
}) => switch (issue) {
  PlaybackIssue.expired => s.videoExpired,
  PlaybackIssue.permission => s.videoPermission,
  PlaybackIssue.busy => s.videoBusy,
  _ => partial ? s.videoPartial : s.videoUnavailable,
};

/// Keep only the safe codes, never the resolver exception or its request.
final class VideoLookupIssue {
  const VideoLookupIssue(PlaybackIssue this.playback, [this.source]);
  const VideoLookupIssue.empty() : playback = null, source = null;

  factory VideoLookupIssue.from(Object error) => error is PlaybackFailure
      ? VideoLookupIssue(error.issue, error.sourceIssue)
      : const VideoLookupIssue(PlaybackIssue.unavailable);

  final PlaybackIssue? playback;
  final SourceIssue? source;

  bool get denied =>
      playback == PlaybackIssue.permission ||
      source == SourceIssue.permissionDenied;

  // A site challenge, account failure or rate limit needs its own decision.
  // The manual retry policy also includes those, so it cannot drive a queue.
  bool get canTryBackup =>
      (playback == PlaybackIssue.unavailable ||
          playback == PlaybackIssue.unsupported ||
          playback == PlaybackIssue.expired) &&
      switch (source) {
        null ||
        SourceIssue.network ||
        SourceIssue.timeout ||
        SourceIssue.unavailable ||
        SourceIssue.contentUnavailable ||
        SourceIssue.removed => true,
        _ => false,
      };

  bool get canRetry => switch (playback) {
    null => true,
    PlaybackIssue.busy || PlaybackIssue.unavailable => source?.canRetry ?? true,
    _ => false,
  };

  String label(AppStrings s, {bool partial = false}) {
    // A resolver's missing route says nothing about the catalog entry or
    // the other servers for this episode. Preserve the code for recovery.
    if (source == SourceIssue.removed) return s.sourceContentUnavailable;
    if (source case final reason?) return reason.label(s);
    if (playback case final issue?) {
      return playbackIssueLabel(s, issue, partial: partial);
    }
    return s.videoNoStream;
  }
}

const videoBackupLimit = 5;

bool canBackUp(PlaybackEdition choice, PlaybackEdition playing) =>
    !choice.deferred &&
    !choice.live &&
    !playing.live &&
    choice.id != playing.id &&
    choice.audioOnly == playing.audioOnly &&
    choice.replay == playing.replay &&
    (!playing.seekable || choice.seekable) &&
    choice.expiresAt?.isAfter(DateTime.now()) != false &&
    EditionInfo.tappedHost(choice) != null;

enum PlayerAction {
  previousEpisode,
  episodes,
  nextEpisode,
  chooseSaved,
  quality,
  goToTime,
  timeline,
  storyboard,
  share,
  reload,
  autoRefresh,
  backup,
  save,
}

class PlayerActions extends StatelessWidget {
  const PlayerActions({
    super.key,
    required this.edition,
    required this.backups,
    required this.multiple,
    required this.renew,
    required this.share,
    required this.hasChapters,
    required this.hasPreview,
    required this.hasTranscript,
    this.sleepTimer,
    this.episodes,
    this.canChooseSaved = false,
  });

  final PlaybackEdition? edition;
  final List<PlaybackEdition> backups;
  final bool multiple;
  final bool renew;
  final bool share;
  final bool hasChapters;
  final bool hasPreview;
  final bool hasTranscript;
  final Widget? sleepTimer;
  final bool canChooseSaved;
  final ({String? previous, String current, String? next})? episodes;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final edition = this.edition;
    Widget tile(
      PlayerAction action,
      IconData icon,
      String label, {
      Widget? subtitle,
    }) => ListTile(
      leading: Icon(icon),
      title: Text(label),
      subtitle: subtitle,
      onTap: () => Navigator.pop(context, action),
    );
    return ListView(
      padding: Space.sheet,
      shrinkWrap: true,
      children: [
        Text(
          s.videoRemoteControls,
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: Space.lg),
        if (episodes case final series?) ...[
          SettingsGroup(
            children: [
              tile(
                PlayerAction.episodes,
                Icons.format_list_numbered_rounded,
                s.videoEpisodes,
                subtitle: Text(series.current),
              ),
              if (series.previous case final previous?)
                tile(
                  PlayerAction.previousEpisode,
                  Icons.skip_previous_rounded,
                  s.listeningPreviousEpisode,
                  subtitle: Text(previous),
                ),
              if (series.next case final next?)
                tile(
                  PlayerAction.nextEpisode,
                  Icons.skip_next_rounded,
                  s.listeningNextEpisode,
                  subtitle: Text(next),
                ),
            ],
          ),
          const SizedBox(height: Space.md),
        ],
        SettingsGroup(
          children: [
            if (edition?.live != true && edition?.seekable != false)
              tile(
                PlayerAction.goToTime,
                Icons.access_time_rounded,
                s.listeningGoToTime,
              ),
            ?sleepTimer,
            if (canChooseSaved)
              tile(
                PlayerAction.chooseSaved,
                Icons.video_library_outlined,
                s.listeningChooseSaved,
              ),
            if (edition != null && multiple)
              tile(
                PlayerAction.quality,
                Icons.high_quality_outlined,
                s.playerSwitch,
                subtitle: EditionInfo(edition),
              ),
            if (hasPreview)
              tile(
                PlayerAction.storyboard,
                Icons.movie_filter_outlined,
                s.videoStoryboard,
              ),
            if (hasChapters || hasTranscript)
              tile(
                PlayerAction.timeline,
                Icons.list_alt_rounded,
                hasTranscript ? s.videoTranscript : s.videoChapters,
              ),
            if (edition != null) ...[
              if (edition.lookup != null)
                tile(
                  PlayerAction.reload,
                  Icons.refresh_rounded,
                  s.videoReload,
                  subtitle: multiple ? null : EditionInfo(edition),
                )
              else if (!multiple)
                ListTile(
                  leading: const Icon(Icons.play_circle_outline),
                  title: Text(s.videoNowPlaying),
                  subtitle: EditionInfo(edition),
                ),
              if (edition.lookup != null &&
                  edition.expiresAt != null &&
                  !edition.live &&
                  !edition.replay)
                SwitchListTile(
                  title: Text(s.videoAutoRefresh),
                  subtitle: Text(s.videoAutoRefreshHint),
                  value: renew,
                  onChanged: (_) =>
                      Navigator.pop(context, PlayerAction.autoRefresh),
                ),
              if ((multiple || backups.isNotEmpty) && !edition.live)
                tile(
                  PlayerAction.backup,
                  Icons.alt_route_rounded,
                  s.videoFallback,
                  subtitle: backups.isEmpty
                      ? Text(s.videoFallbackQueueHint(videoBackupLimit))
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            for (final (index, row) in backups.indexed)
                              Text(
                                s.readerOptionValue(
                                  s.videoFallbackOrder(index + 1),
                                  EditionInfo.choiceTitle(s, row),
                                ),
                              ),
                          ],
                        ),
                ),
              if (edition.downloadAllowed &&
                  !edition.adaptive &&
                  !edition.live &&
                  !edition.replay)
                tile(
                  PlayerAction.save,
                  Icons.download_outlined,
                  s.videoSaveOffline,
                ),
              if (share)
                tile(
                  PlayerAction.share,
                  Icons.cast_rounded,
                  s.videoDestinations,
                ),
            ],
          ],
        ),
      ],
    );
  }
}

class PlayerEditionPicker extends StatefulWidget {
  const PlayerEditionPicker({
    super.key,
    required this.candidates,
    required this.backup,
    required this.selectedId,
    this.backups = const [],
    this.playing,
    this.isPlaying,
    this.onPicked,
  });

  final List<PlaybackEdition> candidates;
  final bool backup;
  final String? selectedId;
  final List<PlaybackEdition> backups;
  final PlaybackEdition? playing;
  final bool Function(PlaybackEdition)? isPlaying;
  final ValueChanged<PlaybackEdition>? onPicked;

  @override
  State<PlayerEditionPicker> createState() => _PlayerEditionPickerState();
}

class _PlayerEditionPickerState extends State<PlayerEditionPicker> {
  final _search = TextEditingController();
  String? _language;
  int? _quality;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _clear() => setState(() {
    _search.clear();
    _language = null;
    _quality = null;
  });

  Widget _filter<T extends Object>(
    AppStrings s,
    String title,
    Set<T> choices,
    T? selected,
    String Function(T) label,
    ValueChanged<T?> choose,
  ) => MenuAnchor(
    menuChildren: [
      for (final value in <T?>[null, ...choices])
        MenuItemButton(
          leadingIcon: Icon(
            value == selected
                ? Icons.radio_button_checked
                : Icons.radio_button_unchecked,
          ),
          onPressed: () => setState(() => choose(value)),
          child: Semantics(
            selected: value == selected,
            child: Text(value == null ? s.all : label(value)),
          ),
        ),
    ],
    builder: (context, menu, _) => InputChip(
      selected: selected != null,
      label: Text(
        selected == null ? title : s.readerOptionValue(title, label(selected)),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      onPressed: () => menu.isOpen ? menu.close() : menu.open(),
      onDeleted: selected == null ? null : () => setState(() => choose(null)),
      deleteButtonTooltipMessage: s.clearFilters,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final candidates = widget.candidates;
    final backup = widget.backup;
    final backups = widget.backups;
    bool isPlaying(PlaybackEdition item) =>
        !item.deferred &&
        (widget.isPlaying?.call(item) ?? item.id == widget.selectedId);
    final onPicked = widget.onPicked;
    final full = backups.length >= videoBackupLimit;
    final filtered =
        _search.text.isNotEmpty || _language != null || _quality != null;
    final crowded = candidates.length >= 6 || filtered;
    final languages = <String>{};
    final qualities = <int>{};
    final slots = <int>[];
    // A refreshed list can omit the active stream or reuse its ID with
    // different metadata. Only the player knows which rendition committed.
    PlaybackEdition? playing = widget.playing;
    PlaybackEdition displayed(PlaybackEdition item) {
      if (isPlaying(item)) return widget.playing ?? item;
      return item;
    }

    if (crowded) {
      final query = _search.text.trim().toLowerCase();
      final terms = query.isEmpty
          ? const <String>[]
          : query.split(RegExp(r'\s+'));
      for (final (slot, candidate) in candidates.indexed) {
        final item = displayed(candidate);
        if (isPlaying(candidate)) playing ??= item;
        final language = item.language?.trim();
        if (language != null && language.isNotEmpty) languages.add(language);
        if (item.resolution case final pixels? when pixels > 0) {
          qualities.add(pixels);
        }
        if (_language != null && language != _language ||
            _quality != null && item.resolution != _quality) {
          continue;
        }
        if (terms.isNotEmpty) {
          final text = [
            item.label,
            item.host,
            item.codec,
            item.format,
            ...EditionInfo._selection(item),
          ].whereType<String>().join(' ').toLowerCase();
          if (!terms.every(text.contains)) continue;
        }
        // The parent owns this order, including disabled and deferred rows.
        slots.add(slot);
      }
    }
    final first = 1 + (backup && onPicked == null ? backups.length : 0);
    final activeEdition = playing;
    return ListView.builder(
      padding: Space.sheet,
      shrinkWrap: true,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      itemCount: first + (crowded ? slots.length : candidates.length),
      itemBuilder: (context, index) {
        if (index == 0) {
          return Padding(
            padding: const EdgeInsets.only(bottom: Space.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  backup
                      ? s.videoFallback
                      : candidates.any((item) => item.deferred)
                      ? s.videoServers
                      : s.playerSwitch,
                  style: theme.textTheme.titleLarge,
                ),
                if (backup)
                  Text(
                    full
                        ? s.videoFallbackLimit(videoBackupLimit)
                        : s.videoFallbackQueueHint(videoBackupLimit),
                    style: theme.textTheme.bodyMedium,
                  ),
                if (crowded) ...[
                  if (playing case final active?)
                    Text(
                      s.readerOptionValue(
                        s.videoNowPlaying,
                        EditionInfo.summary(active),
                      ),
                      style: theme.textTheme.bodyMedium,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  const SizedBox(height: Space.sm),
                  TextField(
                    controller: _search,
                    maxLength: 100,
                    textInputAction: TextInputAction.search,
                    onChanged: (_) => setState(() {}),
                    onTapOutside: (_) => FocusScope.of(context).unfocus(),
                    decoration: InputDecoration(
                      isDense: true,
                      counterText: '',
                      hintText: s.listeningFindEdition,
                      prefixIcon: const Icon(Icons.search_rounded),
                      suffixIcon: _search.text.isEmpty
                          ? null
                          : IconButton(
                              tooltip: s.clearSearch,
                              icon: const Icon(Icons.close_rounded),
                              onPressed: () => setState(_search.clear),
                            ),
                    ),
                  ),
                  Wrap(
                    spacing: Space.sm,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (languages.length > 1 || _language != null)
                        _filter(
                          s,
                          s.language,
                          languages,
                          _language,
                          (value) => value,
                          (value) => _language = value,
                        ),
                      if (qualities.length > 1 || _quality != null)
                        _filter(
                          s,
                          s.videoQuality,
                          qualities,
                          _quality,
                          (value) => '${value}p',
                          (value) => _quality = value,
                        ),
                      if (filtered)
                        TextButton(
                          onPressed: _clear,
                          child: Text(s.clearFilters),
                        ),
                    ],
                  ),
                  if (filtered)
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        slots.isEmpty
                            ? s.noMatchesFound
                            : s.listeningEditionCount(
                                slots.length,
                                candidates.length,
                              ),
                      ),
                    ),
                ],
              ],
            ),
          );
        }
        if (index < first) {
          final approved = backups[index - 1];
          final label = EditionInfo.choiceTitle(s, approved);
          return ListTile(
            key: ValueKey(approved.id),
            leading: const Icon(Icons.alt_route_rounded),
            title: Text(
              s.readerOptionValue(s.videoFallbackOrder(index), label),
            ),
            subtitle: EditionInfo(approved, title: label),
            trailing: IconButton(
              tooltip: s.videoStopFallback,
              icon: const Icon(Icons.link_off_rounded),
              onPressed: () {
                if (ModalRoute.isCurrentOf(context) == true) {
                  Navigator.pop(context, -index);
                }
              },
            ),
          );
        }
        final slot = crowded ? slots[index - first] : index - first;
        final item = displayed(candidates[slot]);
        // A server is a group of choices. It may have the active stream's
        // ID and still contain other qualities and languages.
        final current = isPlaying(candidates[slot]);
        final active = backup
            ? !item.deferred && backups.any((row) => row.id == item.id)
            : current;
        final enabled =
            !current &&
            (!backup ||
                !full &&
                    !active &&
                    (item.deferred ||
                        activeEdition != null &&
                            canBackUp(item, activeEdition)));
        final title = EditionInfo.choiceTitle(s, item);
        return ListTile(
          key: ValueKey((slot, item)),
          selected: active,
          enabled: enabled,
          leading: Icon(
            item.deferred
                ? Icons.dns_outlined
                : item.audioOnly
                ? Icons.headphones_rounded
                : Icons.high_quality_outlined,
          ),
          title: Text(title),
          subtitle: EditionInfo(item, title: title),
          trailing: current && backup
              ? Icon(
                  Icons.play_circle_outline,
                  semanticLabel: s.videoNowPlaying,
                )
              : active
              ? Icon(
                  Icons.check_rounded,
                  semanticLabel: backup ? s.videoFallback : s.videoNowPlaying,
                )
              : item.deferred
              ? const Icon(Icons.chevron_right_rounded)
              : null,
          onTap: !enabled
              ? null
              : () {
                  if (ModalRoute.isCurrentOf(context) == false ||
                      WidgetsBinding.instance.lifecycleState !=
                          AppLifecycleState.resumed ||
                      SecurityScope.maybeOf(context)?.sealed == true ||
                      slot >= widget.candidates.length ||
                      widget.candidates[slot] != item) {
                    return;
                  }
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
  const EditionInfo(this.item, {super.key, this.title});
  final PlaybackEdition item;
  final String? title;

  static String choiceTitle(AppStrings s, PlaybackEdition item) {
    if (item.label.isNotEmpty && item.label != item.host) return item.label;
    if (item.deferred) return s.videoResolve;
    return item.audioOnly ? s.bookListen : s.videoWatch;
  }

  // Only the host field rendered on a selectable row can carry a tap.
  // Labels, server names and URLs supplied as display text never qualify.
  static String? tappedHost(PlaybackEdition item) {
    final host = item.host;
    if (host.isEmpty) return null;
    try {
      return sourceUrl('https://$host').host == host ? host : null;
    } on FormatException {
      return null;
    }
  }

  // Never truncate a destination or mix its direction with guest text.
  static Widget hostLine(String host) => Text(
    host,
    textDirection: TextDirection.ltr,
    softWrap: true,
    overflow: TextOverflow.visible,
  );

  static Iterable<String?> _selection(PlaybackEdition item) => [
    // The decoder owns the current adaptive quality. The catalog height
    // is only the rendition ceiling and can outlive a quality switch.
    if (item.adaptive)
      item.format?.toUpperCase()
    else if (item.resolution case final pixels?)
      '${pixels}p',
    item.language,
    item.server,
    item.edition,
  ];

  static String summary(PlaybackEdition item) {
    final parts = _selection(item)
        .whereType<String>()
        .where((entry) => entry.isNotEmpty)
        .toSet();
    return parts.isEmpty
        ? (item.label.isEmpty ? item.host : item.label)
        : parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final showHost = title != null && item.host.isNotEmpty;
    final metadata =
        [
              ..._selection(item),
              item.codec,
              if (!item.adaptive) item.format?.toUpperCase(),
              if (!item.deferred && item.live) context.l10n.videoLive,
              if (!item.deferred && item.replay) context.l10n.videoReplay,
              if (!item.deferred && !item.seekable) context.l10n.videoNoSeek,
              if (!showHost && !item.deferred) item.host,
            ]
            .whereType<String>()
            .where(
              (entry) =>
                  entry.isNotEmpty &&
                  entry != title &&
                  (!showHost || entry != item.host),
            )
            .toSet();
    final details = metadata.join(' · ');
    final caption = details.isEmpty
        ? const SizedBox.shrink()
        : Tooltip(
            message: details,
            excludeFromSemantics: true,
            child: Text(details, overflow: TextOverflow.ellipsis, maxLines: 4),
          );
    if (!showHost) return caption;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [hostLine(item.host), if (details.isNotEmpty) caption],
    );
  }
}

/// A server can yield multiple independent editions. Display rows as they
/// arrive, and keep the usable ones if a later page fails.
class PlayerServerPicker extends StatefulWidget {
  const PlayerServerPicker({
    super.key,
    required this.load,
    this.isPlaying,
    required this.selectedId,
    required this.backup,
    this.serverHost,
    this.onSwitch,
    this.onRefreshEpisodes,
    this.backups = const [],
    this.playing,
  });

  final Stream<List<PlaybackEdition>> Function(BuildContext) load;
  final bool Function(PlaybackEdition)? isPlaying;
  final String? serverHost;
  final VoidCallback? onSwitch, onRefreshEpisodes;
  final String? selectedId;
  final bool backup;
  final List<PlaybackEdition> backups;
  final PlaybackEdition? playing;

  @override
  State<PlayerServerPicker> createState() => _PlayerServerPickerState();
}

class _PlayerServerPickerState extends State<PlayerServerPicker>
    with WidgetsBindingObserver {
  final _items = <String, PlaybackEdition>{};
  StreamSubscription<List<PlaybackEdition>>? _stream;
  int _request = 0;
  bool _done = false;
  VideoLookupIssue? _issue;
  bool _sealed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  void _load() {
    if (!mounted ||
        _sealed ||
        ModalRoute.isCurrentOf(context) == false ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    if (_done ? _issue?.canRetry != true : _stream != null) return;
    if (_done) {
      setState(() {
        _done = false;
        _issue = null;
      });
    }
    // Keep earlier rows usable during a retry. Only a complete response
    // supersedes choices that were missing from a partial response.
    final request = ++_request;
    bool current() =>
        mounted &&
        !_sealed &&
        !_done &&
        request == _request &&
        ModalRoute.isCurrentOf(context) != false &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    final received = <String, PlaybackEdition>{};
    var returnedPage = false;
    try {
      _stream = widget
          .load(context)
          .listen(
            (batch) {
              if (!current()) return;
              returnedPage = true;
              if (batch.isEmpty) return;
              setState(() {
                for (final item in batch) {
                  received[item.id] = item;
                  _items[item.id] = item;
                }
              });
            },
            onError: (Object error) {
              if (current()) _failed(error);
            },
            onDone: () {
              if (!current()) return;
              setState(() {
                if (received.isEmpty) {
                  // Declining the review closes the stream without a page.
                  if (returnedPage) _items.clear();
                  _issue = returnedPage
                      ? const VideoLookupIssue.empty()
                      : const VideoLookupIssue(PlaybackIssue.unavailable);
                } else {
                  _items
                    ..clear()
                    ..addAll(received);
                }
                _done = true;
              });
            },
            cancelOnError: true,
          );
    } catch (error) {
      if (current()) _failed(error);
    }
  }

  void _failed(Object error) {
    if (!mounted || _sealed) return;
    setState(() {
      final issue = VideoLookupIssue.from(error);
      _issue = issue;
      if (issue.denied) _items.clear();
      _done = true;
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted || _sealed || state == AppLifecycleState.resumed) return;
    // The owner's edition session also expires on interruption. Do not let
    // this sheet fetch another page or offer its retired selections.
    _request++;
    unawaited(_stream?.cancel());
    _stream = null;
    setState(() {
      _done = true;
      _items.clear();
      _issue = const VideoLookupIssue(PlaybackIssue.permission);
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
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_stream?.cancel());
    super.dispose();
  }

  void _returnToPlayer(int request, VoidCallback action) {
    if (!mounted ||
        _sealed ||
        request != _request ||
        !_done ||
        ModalRoute.isCurrentOf(context) != true ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed ||
        SecurityScope.maybeOf(context)?.sealed == true) {
      return;
    }
    ++_request;
    action();
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final request = _request;
    final s = context.l10n;
    final expired = _issue?.playback == PlaybackIssue.expired;
    final refresh = expired ? widget.onRefreshEpisodes : null;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!_done && !_sealed) const LinearProgressIndicator(),
        if (_issue != null || _sealed)
          ListTile(
            title: Text(
              _sealed
                  ? context.l10n.videoLocked
                  : _issue!.label(context.l10n, partial: _items.isNotEmpty),
            ),
            subtitle: _sealed
                ? null
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (widget.serverHost case final host?)
                        EditionInfo.hostLine(host),
                      if (refresh != null)
                        TextButton.icon(
                          onPressed: () => _returnToPlayer(request, refresh),
                          icon: const Icon(Icons.refresh_rounded),
                          label: Text(s.videoLoadEpisodes),
                        ),
                      if (widget.onSwitch case final change?)
                        TextButton.icon(
                          onPressed: () => _returnToPlayer(request, change),
                          icon: const Icon(Icons.swap_horiz_rounded),
                          label: Text(s.playerSwitch),
                        ),
                    ],
                  ),
            leading: !_sealed && _issue?.canRetry == true
                ? IconButton(
                    tooltip: context.l10n.retry,
                    icon: const Icon(Icons.refresh_rounded),
                    onPressed: () {
                      if (request == _request) _load();
                    },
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
              isPlaying: widget.isPlaying,
              backups: widget.backups,
              playing: widget.playing,
              onPicked: (item) {
                // A newer batch may have replaced this row before the next
                // frame. Never silently accept a changed host or restriction.
                final latest = _items[item.id];
                if (_sealed ||
                    request != _request ||
                    latest == null ||
                    latest != item) {
                  return;
                }
                Navigator.pop(context, latest);
              },
            ),
          )
        else if (!_done && !_sealed)
          Padding(padding: Space.sheet, child: Text(context.l10n.videoResolve)),
      ],
    );
  }
}
