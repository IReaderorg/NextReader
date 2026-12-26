import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../downloads/domain/linked_library.dart';
import '../../downloads/download_services.dart';
import '../../security/security_controller.dart';
import '../../sources/domain/registry.dart';
import '../../sources/domain/source.dart';
import '../../sources/domain/source_video.dart';
import '../../sources/domain/use_cases.dart';
import 'video_player_page.dart';

/// Both entry points resolve the current installation, never a stored URL
/// supplied by a book or a backup. Legacy sources have no playback action.
class SourceVideoAction extends StatefulWidget {
  const SourceVideoAction({
    super.key,
    required LinkedBook link,
    required BuildContext bookContext,
  }) : _link = link,
       _bookContext = bookContext,
       _match = null;

  const SourceVideoAction.forSource({super.key, required BookMatch match})
    : _match = match,
      _link = null,
      _bookContext = null;

  final LinkedBook? _link;
  final BookMatch? _match;
  final BuildContext? _bookContext;

  String get _id => _link?.sourceId ?? _match!.source.id;
  RemoteBook get _book => _link?.details.book ?? _match!.book;

  @override
  State<SourceVideoAction> createState() => _SourceVideoActionState();
}

typedef _Selection = ({
  SourceRegistry registry,
  Source source,
  VideoSource backend,
  RemoteBook book,
  List<PlaybackEpisode> episodes,
});

class _SourceVideoActionState extends State<SourceVideoAction> {
  late Future<_Selection?> _selection;
  StreamSubscription<void>? _changes;

  @override
  void initState() {
    super.initState();
    _subscribe();
  }

  @override
  void didUpdateWidget(SourceVideoAction oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget._id != oldWidget._id ||
        widget._book != oldWidget._book ||
        widget._match?.source != oldWidget._match?.source) {
      _subscribe();
    }
  }

  void _subscribe() {
    _changes?.cancel();
    final owner = widget._bookContext ?? context;
    final registry = owner.mounted
        ? owner.getInheritedWidgetOfExactType<DownloadScope>()?.downloads.registry
        : null;
    _selection = _load(registry);
    _changes = registry?.changes.listen((_) {
      if (mounted) setState(() => _selection = _load(registry));
    });
  }

  Future<_Selection?> _load(SourceRegistry? registry) async {
    final Object? backend = registry?.repository;
    if (registry == null || backend is! VideoSource) return null;
    final id = widget._id;
    final book = widget._book;
    final expected = widget._match?.source;
    await registry.load();
    if (!mounted) return null;
    final entry = registry.find(id);
    if (entry == null ||
        !entry.enabled ||
        entry.source.adult ||
        entry.source.sha256.isEmpty ||
        (expected != null && !identical(expected, entry.source)) ||
        book.url.origin != entry.source.base.origin) {
      return null;
    }
    final episodes = await backend.videos(entry.source, book.url);
    if (episodes.isEmpty || !identical(registry.find(id), entry)) return null;
    return (
      registry: registry,
      source: entry.source,
      backend: backend,
      book: book,
      episodes: episodes,
    );
  }

  @override
  void dispose() {
    _changes?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<_Selection?>(
    future: _selection,
    builder: (context, snapshot) {
      final selection = snapshot.data;
      if (snapshot.connectionState != ConnectionState.done ||
          selection == null ||
          SecurityScope.maybeOf(context)?.sealed == true) {
        return const SizedBox.shrink();
      }
      final s = context.l10n;
      final label = selection.episodes.any((item) => item.broadcast != null)
          ? s.videoGuide
          : selection.episodes.length == 1
          ? s.videoWatch
          : s.videoEpisodes;
      void open() {
        final owner = widget._bookContext ?? context;
        if (!owner.mounted) return;
        if (widget._bookContext != null) Navigator.pop(context);
        if (!owner.mounted) return;
        Navigator.of(owner).push<void>(
          MaterialPageRoute(builder: (_) => _VideoChoices(selection)),
        );
      }

      if (widget._bookContext != null) {
        return ActionTile(
          icon: Icons.play_circle_outline_rounded,
          title: label,
          onTap: open,
        );
      }
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: Space.sm),
        child: SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            icon: const Icon(Icons.play_arrow_rounded),
            onPressed: open,
            label: Text(label),
          ),
        ),
      );
    },
  );
}

class _VideoChoices extends StatefulWidget {
  const _VideoChoices(this.selection);
  final _Selection selection;

  @override
  State<_VideoChoices> createState() => _VideoChoicesState();
}

class _VideoChoicesState extends State<_VideoChoices> {
  late List<PlaybackEpisode> _episodes = widget.selection.episodes;
  final _search = TextEditingController();
  final _resolved = <String, List<PlaybackEdition>>{};
  late List<int> _seasons;
  late bool _guide;
  int? _season;
  List<int>? _matches;
  bool get _searchable => _episodes.length >= 6;
  bool _busy = false;
  PlaybackIssue? _issue;
  StreamSubscription<List<PlaybackEdition>>? _pending;
  String? _resolving;
  int _revision = 0;
  Timer? _schedule;
  bool _scheduleChanged = false;

  @override
  void initState() {
    super.initState();
    _updatePicker();
    _scheduleBoundary();
  }

  void _updatePicker() {
    _guide = _episodes.any((item) => item.broadcast != null);
    _seasons = {
      for (final item in _episodes)
        if (item.season case final season?) season,
    }.toList(growable: false);
    if (_seasons.length < 2 || !_seasons.contains(_season)) _season = null;
    if (!_searchable) _search.clear();
    if (_resolved.isNotEmpty) {
      // The host changes the selection ID when the programme phase or
      // descriptor changes. Only keep options for still-offered servers.
      final active = {
        for (final row in _episodes)
          for (final choice in row.choices)
            if (choice.deferred) choice.id,
      };
      _resolved.removeWhere((id, _) => !active.contains(id));
    }
  }

  void _filter() {
    final query = _search.text.trim().toLowerCase();
    if (_season == null && query.isEmpty) {
      _matches = null;
      return;
    }
    final s = context.l10n;
    final matches = <int>[];
    for (var index = 0; index < _episodes.length; index++) {
      final row = _episodes[index];
      if (_season != null && row.season != _season) continue;
      final number = row.episode ?? (row.broadcast == null ? index + 1 : null);
      if (query.isEmpty ||
          row.title.toLowerCase().contains(query) ||
          (row.broadcast?.channel.toLowerCase().contains(query) ?? false) ||
          (number != null &&
              (query == number.toString() || query == s.formatNumber(number)))) {
        matches.add(index);
      }
    }
    // Keep source indices, never snapshots of the progressively loaded choices.
    _matches = matches;
  }

  PlaybackEpisode _episodeAt(int index) {
    final row = _episodes[index];
    if (_resolved.isEmpty ||
        !row.choices.any((choice) => _resolved.containsKey(choice.id))) {
      return row;
    }
    return (
      key: row.key,
      title: row.title,
      season: row.season,
      episode: row.episode,
      broadcast: row.broadcast,
      choices: [
        for (final item in row.choices)
          if (_resolved[item.id] case final options?) ...options else item,
      ],
    );
  }

  /// Guide data is an offline projection. Wake once at the next programme
  /// boundary and avoid disturbing a picker, a running lease or a locked app.
  void _scheduleBoundary() {
    _schedule?.cancel();
    _scheduleChanged = false;
    DateTime? next;
    final now = DateTime.now();
    for (final item in _episodes) {
      final guide = item.broadcast;
      if (guide == null) continue;
      for (final at in [guide.startsAt, guide.endsAt, guide.replayUntil]) {
        if (at == null || !at.isAfter(now)) continue;
        if (next == null || at.isBefore(next)) next = at;
      }
    }
    if (next == null) return;
    final delay = next.difference(now) + const Duration(seconds: 1);
    _schedule = Timer(
      delay > const Duration(days: 1) ? const Duration(days: 1) : delay,
      () {
        if (!mounted) return;
        _scheduleChanged = true;
        _refreshIfDue();
      },
    );
  }

  void _cancelResolution() {
    _revision++;
    unawaited(_pending?.cancel());
    _pending = null;
    _resolving = null;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_matches != null) _filter();
    if (SecurityScope.maybeOf(context)?.sealed == true) {
      _cancelResolution();
    }
  }

  @override
  void dispose() {
    _search.dispose();
    _schedule?.cancel();
    _cancelResolution();
    super.dispose();
  }

  void _expand(
    VideoOptionSource backend,
    PlaybackEdition choice,
  ) {
    _cancelResolution();
    final rev = _revision;
    final target = widget.selection;
    bool current() => mounted && rev == _revision && _authorized && _canOpen;
    setState(() {
      _resolving = choice.id;
      _issue = null;
    });
    final results = <String, PlaybackEdition>{
      for (final item in _resolved[choice.id] ?? const <PlaybackEdition>[])
        if (!item.deferred) item.id: item,
    };
    var received = false;
    _pending = backend.videoOptions(
      target.source, target.book.url, choice,
      approve: (source, origins) => _approveLookup(context, source, origins, current),
    ).listen(
      (batch) {
        if (!current()) {
          if (mounted && rev == _revision) setState(_cancelResolution);
          return;
        }
        if (batch.isEmpty) return;
        received = true;
        for (final option in batch) {
          results[option.id] = option;
        }
        setState(() {
          _resolved[choice.id] = [
            ...results.values,
            // A failed or interrupted later batch can be retried in place.
            if (!results.containsKey(choice.id)) choice,
          ];
        });
      },
      onError: (Object error, StackTrace _) {
        if (mounted && rev == _revision) {
          _failed(error);
          setState(_cancelResolution);
          _refreshIfDue();
        }
      },
      onDone: () {
        if (mounted && rev == _revision) {
          setState(() {
            if (received) {
              _resolved[choice.id] = results.values.toList(growable: false);
            }
            _resolving = null;
            _pending = null;
          });
          _refreshIfDue();
        }
      },
      cancelOnError: true,
    );
  }


  Future<bool> _approveLookup(
    BuildContext owner, String source, List<String> origins, bool Function() current,
  ) async {
    if (!mounted || !owner.mounted || !current() || !_authorized || origins.isEmpty) return false;
    final s = owner.l10n;
    final result = await confirmReaderAction(
      owner, s.videoResolve, s.videoResolveSites(source, origins.join('\n')),
      action: s.videoResolve,
    );
    return result && mounted && owner.mounted && current() && _authorized;
  }

  bool get _authorized {
    final source = widget.selection.source;
    final entry = widget.selection.registry.find(source.id);
    return entry != null && entry.enabled && identical(entry.source, source);
  }

  bool get _canOpen =>
      mounted &&
      ModalRoute.of(context)?.isCurrent == true &&
      SecurityScope.maybeOf(context)?.sealed != true;

  void _failed(Object error) {
    if (!mounted) return;
    setState(() {
      _issue = error is PlaybackFailure
          ? error.issue
          : PlaybackIssue.unavailable;
    });
  }

  void _refreshIfDue() {
    if (_scheduleChanged && !_busy && _resolving == null && _canOpen && _authorized) {
      unawaited(_refresh());
    }
  }

  Future<void> _refresh() async {
    if (_busy) return;
    _cancelResolution();
    if (!_authorized) {
      setState(() => _issue = PlaybackIssue.permission);
      return;
    }
    setState(() => _busy = true);
    try {
      final selection = widget.selection;
      final episodes = await selection.backend.videos(
        selection.source,
        selection.book.url,
      );
      if (!mounted) return;
      if (!_authorized) {
        setState(() => _issue = PlaybackIssue.permission);
        return;
      }
      setState(() {
        _issue = null;
        _episodes = episodes;
        _updatePicker();
        _filter();
      });
      _scheduleBoundary();
    } catch (error) {
      _failed(error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _play(PlaybackEpisode episode, PlaybackEdition choice) async {
    if (_busy || !_canOpen) return;
    if (!_authorized) {
      setState(() => _issue = PlaybackIssue.permission);
      return;
    }
    final selection = widget.selection;
    final backend = selection.backend;
    if (choice.deferred && backend is VideoOptionSource) {
      _expand(backend, choice);
      return;
    }
    if (_resolving != null) setState(_cancelResolution);
    if (choice.deferred) {
      setState(() => _busy = true);
      try {
        choice = await selection.backend.previewVideo(
          selection.source,
          selection.book.url,
          choice,
        );
      } catch (error) {
        _failed(error);
        return;
      } finally {
        if (mounted) setState(() => _busy = false);
      }
    }
    if (!_canOpen || !_authorized) return;
    final s = context.l10n;
    final approved = await confirmReaderAction(
      context,
      s.videoWatch,
      s.videoConsent(choice.host),
      action: s.play,
    );
    if (!approved || !_canOpen || _busy) {
      if (mounted) _refreshIfDue();
      return;
    }
    if (!_authorized) {
      setState(() => _issue = PlaybackIssue.permission);
      return;
    }
    setState(() {
      _issue = null;
      _busy = true;
    });
    PlaybackLease? lease;
    try {
      final current = await selection.backend.playVideo(
        selection.source,
        selection.book.url,
        choice,
        consent: approved,
      );
      lease = current;
      if (!_canOpen) return;
      if (!_authorized) {
        setState(() => _issue = PlaybackIssue.permission);
        return;
      }
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => VideoPlayerPage.source(
            title: episode.title.isEmpty ? selection.book.title : episode.title,
            edition: choice,
            editions: episode.choices,
            lease: current,
            previewEdition: (edition, {bool refresh = false}) {
              if (!mounted || !_authorized) {
                throw const PlaybackFailure(PlaybackIssue.permission, null);
              }
              return selection.backend.previewVideo(
                selection.source, selection.book.url, edition, refresh: refresh,
              );
            },
            expandServer: backend is VideoOptionSource
                ? (owner, server) => backend.videoOptions(
                    selection.source, selection.book.url, server,
                    approve: (source, origins) => _approveLookup(
                      owner, source, origins, () => owner.mounted &&
                          ModalRoute.of(owner)?.isCurrent == true &&
                          SecurityScope.maybeOf(owner)?.sealed != true,
                    ),
                  )
                : null,
            switchEdition: (edition) {
              if (!mounted || !_authorized) {
                throw const PlaybackFailure(PlaybackIssue.permission, null);
              }
              return selection.backend.playVideo(
                selection.source,
                selection.book.url,
                edition,
                consent: true,
              );
            },
          ),
        ),
      );
    } catch (error) {
      _failed(error);
    } finally {
      try {
        await lease?.close();
      } catch (error) {
        _failed(error);
      }
      if (mounted) {
        setState(() => _busy = false);
        _refreshIfDue();
      }
    }
  }

  String? _number(AppStrings s, PlaybackEpisode row) =>
      switch ((row.season, row.episode)) {
        (final int season, final int episode) =>
          s.videoSeasonEpisode(s.formatNumber(season), s.formatNumber(episode)),
        (final int season, null) => s.videoSeason(s.formatNumber(season)),
        (null, final int episode) => s.videoEpisode(s.formatNumber(episode)),
        _ => null,
      };

  Widget _pickerHeader(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: Space.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            _guide
                ? s.videoGuide
                : _episodes.length == 1
                ? s.videoQuality
                : s.videoEpisodes,
            style: theme.textTheme.titleLarge,
          ),
          if (_searchable) ...[
            const SizedBox(height: Space.sm),
            TextField(
              controller: _search,
              maxLength: 100,
              textInputAction: TextInputAction.search,
              onChanged: (_) => setState(_filter),
              onTapOutside: (_) => FocusScope.of(context).unfocus(),
              decoration: InputDecoration(
                isDense: true,
                counterText: '',
                hintText: _guide ? s.videoFindProgramme : s.videoFindEpisode,
                prefixIcon: const Icon(Icons.search_rounded),
                suffixIcon: _search.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: s.clearSearch,
                        icon: const Icon(Icons.close_rounded),
                        onPressed: () {
                          _search.clear();
                          setState(_filter);
                        },
                      ),
              ),
            ),
          ],
          if (_seasons.length > 1)
            SizedBox(
              height: kMinInteractiveDimension +
                  MediaQuery.textScalerOf(context).scale(14),
              child: ListView.builder(
                scrollDirection: Axis.horizontal,
                itemCount: _seasons.length + 1,
                itemBuilder: (context, index) {
                  final number = index == 0 ? null : _seasons[index - 1];
                  return Padding(
                    padding: const EdgeInsetsDirectional.only(end: Space.sm),
                    child: ChoiceChip(
                      label: Text(number == null
                          ? s.videoAllSeasons
                          : s.videoSeason(s.formatNumber(number))),
                      selected: _season == number,
                      onSelected: (selected) => setState(() {
                        _season = selected ? number : null;
                        _filter();
                      }),
                    ),
                  );
                },
              ),
            ),
          if (_matches?.isEmpty == true) ...[
            const SizedBox(height: Space.xl),
            Text(s.noMatchesFound, textAlign: TextAlign.center),
            Center(
              child: TextButton(
                onPressed: () => setState(() {
                  _search.clear();
                  _season = null;
                  _filter();
                }),
                child: Text(s.clearFilters),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _edition(PlaybackEpisode row, PlaybackEdition item) {
    final s = context.l10n;
    final theme = Theme.of(context);
    return ListTile(
      leading: Icon(
        item.audioOnly ? Icons.headphones_rounded : Icons.play_circle_filled_rounded,
        color: _busy ? theme.disabledColor : theme.colorScheme.primary,
        size: 32,
      ),
      title: Text(item.label.isEmpty ? s.videoWatch : item.label),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          EditionInfo(item),
          if (item.subtitles.isNotEmpty)
            Text(s.videoSubtitleList(item.subtitles.join(', '))),
        ],
      ),
      trailing: _resolving == item.id
          ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
          : item.deferred
          ? const Icon(Icons.expand_more_rounded)
          : null,
      enabled: !_busy && _resolving != item.id,
      onTap: _busy || _resolving == item.id ? null : () => _play(row, item),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final issue = _issue;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.selection.book.title),
        actions: [
          IconButton(
            tooltip: s.refresh,
            onPressed: _busy ? null : _refresh,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_busy || _resolving != null) const LinearProgressIndicator(),
                if (issue != null && _episodes.isNotEmpty)
                  ListTile(
                    leading: const Icon(Icons.info_outline_rounded),
                    title: Text(s.videoPartial),
                    trailing: TextButton(
                      onPressed: _busy ? null : _refresh,
                      child: Text(s.retry),
                    ),
                  ),
                if (_episodes.isEmpty)
                  Expanded(
                    child: Center(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.all(Space.xl),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.video_file_outlined,
                              color: theme.colorScheme.onSurfaceVariant,
                              size: 44,
                            ),
                            const SizedBox(height: Space.lg),
                            Text(
                              switch (issue) {
                                PlaybackIssue.expired => s.videoExpired,
                                PlaybackIssue.permission => s.videoPermission,
                                PlaybackIssue.unsupported => s.videoUnsupported,
                                PlaybackIssue.busy => s.videoBusy,
                                PlaybackIssue.unavailable => s.videoUnavailable,
                                null => s.videoNoEpisodes,
                              },
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: Space.lg),
                            FilledButton.tonal(
                              onPressed: _busy ? null : _refresh,
                              child: Text(s.retry),
                            ),
                          ],
                        ),
                      ),
                    ),
                  )
                else
                  Expanded(
                    child: ListView.builder(
                      padding: const EdgeInsets.all(Space.lg),
                      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                      itemCount: (_matches?.length ?? _episodes.length) + 1,
                      itemBuilder: (context, index) {
                        if (index == 0) return _pickerHeader(context);
                        final original = _matches?[index - 1] ?? index - 1;
                        final row = _episodeAt(original);
                        final number = _number(s, row);
                        return Padding(
                          key: ValueKey(row.key),
                          padding: const EdgeInsets.only(bottom: Space.sm),
                          child: SettingsGroup(
                            children: [
                              if (row.broadcast case final guide?)
                                _ProgrammeTile(
                                  key: PageStorageKey((row.key, guide.state)),
                                  title: row.title,
                                  programme: guide,
                                  children: [
                                    for (final item in row.choices)
                                      _edition(row, item),
                                  ],
                                )
                              else if (_episodes.length > 1)
                                ExpansionTile(
                                  key: PageStorageKey(row.key),
                                  initiallyExpanded: index == 1,
                                  shape: const Border(),
                                  title: Text(
                                    row.title.isEmpty
                                        ? number ?? s.videoEpisode(s.formatNumber(original + 1))
                                        : row.title,
                                  ),
                                  subtitle: number != null && row.title.isNotEmpty
                                      ? Text(number)
                                      : null,
                                  children: [
                                    for (final item in row.choices)
                                      _edition(row, item),
                                  ],
                                )
                              else
                                for (final item in row.choices)
                                  _edition(row, item),
                            ],
                          ),
                        );
                      },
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

class _ProgrammeTile extends StatelessWidget {
  const _ProgrammeTile({
    super.key,
    required this.title,
    required this.programme,
    required this.children,
  });

  final String title;
  final BroadcastProgramme programme;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final labels = MaterialLocalizations.of(context);
    final use24h = MediaQuery.alwaysUse24HourFormatOf(context);
    String date(DateTime instant, {bool timeOnly = false}) {
      final time = instant.toLocal();
      final clock = labels.formatTimeOfDay(
        TimeOfDay.fromDateTime(time),
        alwaysUse24HourFormat: use24h,
      );
      return timeOnly ? clock : '${labels.formatMediumDate(time)} · $clock';
    }

    final from = programme.startsAt;
    final until = programme.endsAt;
    final radio = programme.kind == 'radio';
    final state = switch (programme.state) {
      'upcoming' => s.videoUpcoming,
      'live' => s.videoLive,
      'replay' => s.videoReplay,
      'ended' => s.videoEnded,
      _ => s.videoUnavailable,
    };
    final details = [
      [if (radio) s.videoRadio else s.videoTelevision, programme.channel, state]
          .where((text) => text.isNotEmpty).join(' · '),
      if (from != null)
        [
          date(from),
          if (until != null)
            date(until, timeOnly: DateUtils.isSameDay(from.toLocal(), until.toLocal())),
        ].join(' – '),
      if (programme.state == 'replay' && programme.replayUntil != null)
        s.videoReplayUntil(date(programme.replayUntil!)),
      if (!programme.seekAllowed && children.isNotEmpty) s.videoNoSeek,
    ];
    final leading = Icon(
      radio ? Icons.radio_rounded : Icons.live_tv_rounded,
      color: programme.state == 'live' && programme.liveAllowed
          ? Theme.of(context).colorScheme.primary
          : null,
    );
    final heading = Text(title.isEmpty ? programme.channel : title);
    final caption = Text(details.join('\n'));
    if (children.isEmpty) {
      return ListTile(leading: leading, title: heading, subtitle: caption);
    }
    return ExpansionTile(
      leading: leading,
      title: heading,
      subtitle: caption,
      shape: const Border(),
      initiallyExpanded: programme.state == 'live',
      children: children,
    );
  }
}
