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
      final label = selection.episodes.length == 1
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
  bool _busy = false;
  PlaybackIssue? _issue;
  StreamSubscription<List<PlaybackEdition>>? _pending;
  String? _resolving;
  int _revision = 0;

  void _cancelResolution() {
    _revision++;
    unawaited(_pending?.cancel());
    _pending = null;
    _resolving = null;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (SecurityScope.maybeOf(context)?.sealed == true) {
      _cancelResolution();
    }
  }

  @override
  void dispose() {
    _cancelResolution();
    super.dispose();
  }

  void _expand(
    VideoOptionSource backend,
    PlaybackEpisode episode,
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
    final results = <String, PlaybackEdition>{};
    _pending = backend.videoOptions(target.source, target.book.url, choice).listen(
      (batch) {
        if (!current()) {
          if (mounted && rev == _revision) setState(_cancelResolution);
          return;
        }
        for (final option in batch) {
          results[option.id] = option;
        }
        if (results.isEmpty) return;
        setState(() {
          _episodes = [
            for (final row in _episodes)
              if (row.key != episode.key)
                row
              else
                (
                  key: episode.key,
                  title: episode.title,
                  season: episode.season,
                  episode: episode.episode,
                  choices: [
                    for (final item in episode.choices)
                      if (item.id == choice.id)
                        ...results.values
                      else
                        item,
                  ],
                ),
          ];
        });
      },
      onError: (Object error, StackTrace _) {
        if (mounted && rev == _revision) {
          _failed(error);
          setState(_cancelResolution);
        }
      },
      onDone: () {
        if (mounted && rev == _revision) {
          setState(() {
            _resolving = null;
            _pending = null;
          });
        }
      },
      cancelOnError: true,
    );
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
      setState(() {
        _issue = _authorized ? null : PlaybackIssue.permission;
        _episodes = episodes;
      });
    } catch (error) {
      _failed(error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _play(PlaybackEpisode episode, PlaybackEdition choice) async {
    if (_busy || !_canOpen) return;
    final selection = widget.selection;
    final backend = selection.backend;
    if (choice.deferred && backend is VideoOptionSource && _authorized) {
      _expand(backend, episode, choice);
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
    if (!approved || !_canOpen || _busy) return;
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
            previewEdition: (edition) => selection.backend.previewVideo(
              selection.source,
              selection.book.url,
              edition,
            ),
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
      if (mounted) setState(() => _busy = false);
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
                      itemCount: _episodes.length + 1,
                      itemBuilder: (context, index) {
                        if (index == 0) {
                          return Padding(
                            padding: const EdgeInsets.only(bottom: Space.lg),
                            child: Text(
                              _episodes.length == 1
                                  ? s.videoQuality
                                  : s.videoEpisodes,
                              style: theme.textTheme.titleLarge,
                            ),
                          );
                        }
                        final row = _episodes[index - 1];
                        final number = _number(s, row);
                        return Padding(
                          padding: const EdgeInsets.only(bottom: Space.sm),
                          child: SettingsGroup(
                            children: [
                              if (_episodes.length > 1)
                                ExpansionTile(
                                  key: PageStorageKey(row.key),
                                  initiallyExpanded: index == 1,
                                  shape: const Border(),
                                  title: Text(
                                    row.title.isEmpty
                                        ? number ?? s.videoEpisode(s.formatNumber(index))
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
