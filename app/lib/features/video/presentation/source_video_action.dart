import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/chapter_list.dart';
import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../downloads/domain/linked_library.dart';
import '../../downloads/download_services.dart';
import '../../security/security_controller.dart';
import '../../sources/domain/registry.dart';
import '../../sources/domain/source.dart';
import '../../sources/domain/source_video.dart';
import '../../sources/domain/extractor_auto_sync.dart' show ExtractorAutoSync;
import '../../sources/domain/use_cases.dart';
import '../../sources/presentation/source_recovery.dart';
import '../domain/video_quality_profile.dart';
import '../video_services.dart' show videoQualityStore;
import 'subtitle_controls.dart' show sourceCaptionLabels;
import 'video_player_options.dart'
    show VideoLookupIssue, playbackIssueLabel, canBackUp, videoBackupLimit;
import 'video_player_page.dart';

/// Both entry points resolve the current installation, never a stored URL
/// supplied by a book or a backup. Legacy sources have no playback action.
class SourceVideoAction extends StatefulWidget {
  const SourceVideoAction({
    super.key,
    required LinkedBookReference this._link,
    required BuildContext this._bookContext,
    this.bookId,
  }) : _match = null,
       _inline = false,
       historyEpisode = null;

  const SourceVideoAction.inline({
    super.key,
    required LinkedBookReference this._link,
    required int this.bookId,
  }) : _bookContext = null,
       _match = null,
       _inline = true,
       historyEpisode = null;

  const SourceVideoAction.forSource({
    super.key,
    required BookMatch this._match,
    this._inline = false,
    this.historyEpisode,
  }) : _link = null,
       bookId = null,
       _bookContext = null;

  final bool _inline;
  final LinkedBookReference? _link;
  final BookMatch? _match;
  final BuildContext? _bookContext;
  final int? bookId;
  final Future<int?> Function(List<String> keys)? historyEpisode;

  String get _id => _link?.sourceId ?? _match!.source.id;
  RemoteBook get _book => _link?.book ?? _match!.book;

  @override
  State<SourceVideoAction> createState() => _SourceVideoActionState();
}

typedef _Privacy = ({
  SecurityController? security,
  int? session,
  bool? incognito,
});

typedef _Selection = ({
  SourceRegistry registry,
  InstalledSource installation,
  Source source,
  VideoSource backend,
  RemoteBook book,
  List<PlaybackEpisode> episodes,
  PlaybackCatalogReview? review,
  int? historyIndex,
});

// Only position the approved picker. No choice, server or playback is selected.
Future<int?> _historyIndex(
  List<PlaybackEpisode> rows,
  Future<int?> Function(List<String>)? lookup,
) async {
  if (lookup == null ||
      rows.length < 2 ||
      rows.any((row) => row.broadcast != null)) {
    return null;
  }
  try {
    final index = await lookup([for (final row in rows) row.key]);
    return index != null && index >= 0 && index < rows.length ? index : null;
  } catch (_) {
    // A moved or removed visit cannot redirect the user to another episode.
    return null;
  }
}

typedef _ServerFailure = ({
  PlaybackEdition server,
  // A different extractor or extra host requires an individual review.
  VideoLookupIssue? issue,
  InstalledSource? sessionOwner,
  bool reload,
});

Future<PlaybackCatalog> _catalog(
  VideoSource backend,
  Source source,
  Uri book,
) async {
  final Object provider = backend;
  if (provider is! PlaybackCatalogSource) {
    return (episodes: await backend.videos(source, book), review: null);
  }
  final result = await provider.videoCatalog(source, book);
  final review = result.review;
  if (review == null) return result;
  if (result.episodes.isNotEmpty ||
      review.token.isEmpty ||
      review.sourceId.isEmpty ||
      review.origins.isEmpty) {
    throw const SourceFailure(SourceIssue.invalidResponse);
  }
  return (
    episodes: const <PlaybackEpisode>[],
    review: (
      token: review.token,
      sourceId: review.sourceId,
      origins: List<String>.unmodifiable(review.origins),
      audioOnly: review.audioOnly,
    ),
  );
}

bool _publicOrigin(String origin) {
  try {
    return sourceUrl(origin).origin == origin;
  } on FormatException {
    return false;
  }
}

bool _grantedCatalog(Source source, PlaybackCatalogReview review) =>
    review.sourceId == source.id &&
    review.origins.isNotEmpty &&
    listEquals(review.origins, source.effectiveOrigins) &&
    review.origins.every(_publicOrigin);

bool _audioOnly(List<PlaybackEpisode> episodes) =>
    episodes.isNotEmpty &&
    episodes.every(
      (row) =>
          row.choices.isNotEmpty && row.choices.every((item) => item.audioOnly),
    );

class _SourceVideoActionState extends State<SourceVideoAction> {
  late Future<_Selection?> _selection;
  StreamSubscription<void>? _changes;
  SourceRegistry? _registry;
  bool _opening = false;
  _Privacy? _openedFrom;

  @override
  void initState() {
    super.initState();
    _subscribe();
  }

  @override
  void didUpdateWidget(SourceVideoAction oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget._inline != oldWidget._inline ||
        widget._id != oldWidget._id ||
        widget._book != oldWidget._book ||
        widget.bookId != oldWidget.bookId ||
        widget._bookContext != oldWidget._bookContext ||
        widget._link?.revision != oldWidget._link?.revision ||
        widget._match?.source != oldWidget._match?.source) {
      _subscribe();
    }
  }

  void _subscribe() {
    _openedFrom = null;
    _changes?.cancel();
    final owner = widget._bookContext ?? context;
    final registry = _registry = owner.mounted
        ? owner
              .getInheritedWidgetOfExactType<DownloadScope>()
              ?.downloads
              .registry
        : null;
    _selection = _load(registry);
    _changes = registry?.changes.listen((_) {
      if (!mounted || !identical(registry, _registry)) return;
      setState(() {
        _openedFrom = null;
        _selection = _load(registry);
      });
    });
  }

  Future<_Selection?> _load(SourceRegistry? registry) async {
    final Object? backend = registry?.repository;
    if (registry == null || backend is! VideoSource) return null;
    final id = widget._id;
    final book = widget._book;
    final expected = widget._match?.source;
    final link = widget._inline ? widget._link : null;
    final bookId = widget.bookId;
    await registry.load();
    if (!mounted) return null;
    final entry = registry.find(id);
    if (entry == null ||
        !entry.enabled ||
        entry.source.adult ||
        !entry.source.mayHavePlayback ||
        entry.source.sha256.isEmpty ||
        (expected != null && !identical(expected, entry.source)) ||
        !entry.source.sameOrigin(book.url)) {
      return null;
    }
    // Embedded local choices do not go through the menu's open callback.
    // Validate the saved mapping before exposing any of its playback actions.
    if (link != null) {
      final downloads = context
          .getInheritedWidgetOfExactType<DownloadScope>()
          ?.downloads;
      if (downloads == null || !identical(downloads.registry, registry)) {
        return null;
      }
      final mapping = await downloads.library.linkedCatalog(id, book.url);
      if (!mounted ||
          !identical(registry.find(id), entry) ||
          mapping == null ||
          mapping.revision != link.revision ||
          mapping.book.id != bookId) {
        return null;
      }
    }
    final catalog = await _catalog(backend, entry.source, book.url);
    final index = !mounted || widget.historyEpisode == null
        ? null
        : await _historyIndex(catalog.episodes, widget.historyEpisode);
    if (!mounted ||
        (catalog.episodes.isEmpty && catalog.review == null) ||
        !identical(registry.find(id), entry)) {
      return null;
    }
    return (
      registry: registry,
      installation: entry,
      source: entry.source,
      backend: backend,
      book: book,
      episodes: catalog.episodes,
      review: catalog.review,
      historyIndex: index,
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
      if (snapshot.connectionState != ConnectionState.done ||
          SecurityScope.maybeOf(context)?.sealed == true) {
        return const SizedBox.shrink();
      }
      final s = context.l10n;
      if (snapshot.error case final error?) {
        final issue = switch (error) {
          PlaybackFailure(sourceIssue: final reason?) => reason,
          PlaybackFailure(issue: PlaybackIssue.expired) => SourceIssue.expired,
          PlaybackFailure(issue: PlaybackIssue.permission) =>
            SourceIssue.permissionDenied,
          PlaybackFailure(issue: PlaybackIssue.busy) => SourceIssue.busy,
          PlaybackFailure(issue: PlaybackIssue.unsupported) =>
            SourceIssue.unsupportedFormat,
          _ => SourceFailure.reason(error),
        };
        if (issue == SourceIssue.cancelled ||
            issue == SourceIssue.unsupportedFormat) {
          return const SizedBox.shrink();
        }
        return SourceRecovery(
          name: s.videoServers,
          issue: issue,
          source: widget._match?.source ?? _registry?.find(widget._id)?.source,
          registry: _registry,
          retry: () => setState(_subscribe),
        );
      }
      final selection = snapshot.data;
      if (selection == null) return const SizedBox.shrink();
      if (widget._inline && (selection.review == null || _openedFrom != null)) {
        return _VideoChoices(
          selection,
          key: ObjectKey(_selection),
          inline: true,
          openedFrom: _openedFrom,
          historyEpisode: widget.historyEpisode,
        );
      }
      final audio =
          selection.review?.audioOnly ?? _audioOnly(selection.episodes);
      final label = selection.episodes.any((item) => item.broadcast != null)
          ? s.videoGuide
          : audio
          ? s.bookListen
          : selection.review != null ||
                selection.episodes.length == 1 &&
                    selection.episodes.single.choices.any(
                      (item) => item.deferred,
                    )
          ? s.videoServers
          : selection.episodes.length == 1
          ? s.videoWatch
          : s.videoEpisodes;
      Future<void> open() async {
        final owner = widget._bookContext ?? context;
        final historyEpisode = widget.historyEpisode;
        if (_opening ||
            !owner.mounted ||
            WidgetsBinding.instance.lifecycleState !=
                AppLifecycleState.resumed) {
          return;
        }
        final request = _selection;
        final security = SecurityScope.maybeOf(context);
        final session = security?.coverSession;
        final private = ReadingScope.maybeOf(owner)?.incognito;
        final downloads = owner
            .getInheritedWidgetOfExactType<DownloadScope>()
            ?.downloads;
        if (downloads == null ||
            !identical(downloads.registry, selection.registry)) {
          return;
        }
        final entry = selection.registry.find(selection.source.id);
        if (entry == null ||
            !entry.enabled ||
            !identical(entry, selection.installation) ||
            !identical(entry.source, selection.source)) {
          return;
        }
        var interactive = true;
        bool current() =>
            mounted &&
            context.mounted &&
            owner.mounted &&
            interactive &&
            identical(request, _selection) &&
            ModalRoute.isCurrentOf(context) != false &&
            identical(security, SecurityScope.maybeOf(context)) &&
            security?.sealed != true &&
            security?.coverSession == session &&
            ReadingScope.maybeOf(owner)?.incognito == private &&
            identical(
              downloads,
              owner.getInheritedWidgetOfExactType<DownloadScope>()?.downloads,
            ) &&
            identical(selection.registry.find(selection.source.id), entry);
        if (!current()) return;
        _opening = true;
        final lifecycle = selection.review == null
            ? null
            : AppLifecycleListener(onStateChange: (_) => interactive = false);
        try {
          if (widget._link case final link?) {
            final CatalogLink? mapping;
            try {
              mapping = await downloads.library.linkedCatalog(
                selection.source.id,
                selection.book.url,
              );
            } catch (_) {
              if (context.mounted && current()) {
                notify(context, context.l10n.shelfLoadFailed);
              }
              return;
            }
            if (!context.mounted || !current()) return;
            if (mapping == null ||
                mapping.revision != link.revision ||
                widget.bookId != null && mapping.book.id != widget.bookId) {
              notify(context, context.l10n.downloadChanged);
              return;
            }
            if (!widget._inline) Navigator.pop(context);
          }
          if (!owner.mounted) return;
          if (widget._inline) {
            setState(() {
              _openedFrom = (
                security: security,
                session: session,
                incognito: private,
              );
            });
            return;
          }
          await Navigator.of(owner).push<void>(
            MaterialPageRoute(
              builder: (_) => _VideoChoices(
                selection,
                historyEpisode: historyEpisode,
                openedFrom: interactive
                    ? (security: security, session: session, incognito: private)
                    : null,
              ),
            ),
          );
        } finally {
          lifecycle?.dispose();
          _opening = false;
        }
      }

      if (widget._bookContext != null) {
        return ActionTile(
          icon: audio
              ? Icons.headphones_rounded
              : Icons.play_circle_outline_rounded,
          title: label,
          onTap: open,
        );
      }
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: Space.sm),
        child: SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            icon: Icon(
              audio ? Icons.headphones_rounded : Icons.play_arrow_rounded,
            ),
            onPressed: open,
            label: Text(widget._inline && !audio ? s.videoLoadEpisodes : label),
          ),
        ),
      );
    },
  );
}

class _VideoChoices extends StatefulWidget {
  const _VideoChoices(
    this.selection, {
    super.key,
    required this.openedFrom,
    this.inline = false,
    this.historyEpisode,
  });
  final _Selection selection;
  final _Privacy? openedFrom;
  final bool inline;
  final Future<int?> Function(List<String>)? historyEpisode;

  @override
  State<_VideoChoices> createState() => _VideoChoicesState();
}

class _VideoChoicesState extends State<_VideoChoices>
    with WidgetsBindingObserver {
  final _episodeScroll = ScrollController(keepScrollOffset: false);
  final _episodeFocus = FocusNode();
  final _headerKey = GlobalKey();
  int _revealId = 0;
  int? _anchor;
  String? _revealedKey;

  void _revealEpisode(int original) {
    if (!_canOpen ||
        !_authorized ||
        original < 0 ||
        original >= _episodes.length) {
      return;
    }
    final row = _episodes[original];
    if (_guide || row.broadcast != null || row.choices.isEmpty) return;
    final request = ++_revealId;
    FocusScope.of(context).unfocus();
    setState(() {
      if (_season != null && _season != row.season) {
        _season = null;
        _filter();
      }
      if (_matches != null && !_matches!.contains(original)) {
        _search.clear();
        _filter();
      }
      // Row zero is the picker header. The two slivers can lay out the
      // requested episode first without measuring any preceding editions.
      _anchor = (_matches?.indexOf(original) ?? original) + 1;
      _revealedKey = row.key;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          request != _revealId ||
          !_canOpen ||
          !_authorized ||
          _busy ||
          _episodeFocus.context == null ||
          !_episodeFocus.canRequestFocus) {
        return;
      }
      _episodeFocus.requestFocus();
    });
  }

  void _refilterPicker() {
    if (_serverProgress != null) _cancelResolution();
    _anchor = null;
    _filter();
  }

  late List<PlaybackEpisode> _episodes = widget.selection.episodes;
  final _search = TextEditingController();
  // Server IDs are scoped to the selected episode, including interrupted lookups.
  final _resolved = <(String, String), List<PlaybackEdition>>{};
  // Multi-episode rows whose manual Servers drawer has been expanded inline.
  final _expandedServerEpisodes = <String>{};
  // Short-TTL session cache of auto-resolved streams per episode so reopening
  // an episode starts playback almost instantaneously.
  static const _streamCacheTtl = Duration(minutes: 10);
  final _autoStreamCache =
      <String, ({DateTime at, List<PlaybackEdition> streams})>{};
  ({String episode, PlaybackEdition edition, int track})? _captionChoice;
  // Only a page position survives switching episodes. Each tap still owns
  // its own exact selection, and a new catalog has no previous positions.
  static const _lookupGroupLimit = 5;
  // Stream discovery: concurrent lookups, extractor menus followed below a
  // server, and the child lookups one discovery may start in total.
  static const _discoveryWorkers = 4;
  static const _nestedDepth = 3;
  static const _nestedLimit = 48;
  final _groupPages = <(String, bool), int>{};
  late List<int> _seasons;
  late bool _guide;
  int? _season;
  List<int>? _matches;
  bool get _searchable => _episodes.length >= 6;
  bool _busy = false;
  PlaybackIssue? _issue;
  SourceIssue? _catalogAccess;
  final _failedLookups = <(String, String), _ServerFailure>{};
  late PlaybackCatalogReview? _initialReview = widget.selection.review;
  late bool _online = widget.selection.review != null;
  late bool _needsLookup = widget.selection.review != null;
  bool _loadingCatalog = false;
  bool _needsPlaybackSetup = false;
  StreamIterator<List<PlaybackEpisode>>? _catalogRows;
  StreamSubscription<void>? _changes;
  _Privacy? _privacy;
  final _pending = <(String, String), StreamIterator<List<PlaybackEdition>>>{};
  (String, String)? _resolving;
  ({int current, int total})? _serverProgress;
  int _revision = 0;
  int _launchSession = 0;
  Timer? _schedule;
  bool _scheduleChanged = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _changes = widget.selection.registry.changes.listen((_) {
      if (mounted && !_authorized) setState(_invalidate);
    });
    _updatePicker();
    _showHistoryEpisode(widget.selection.historyIndex);
    _scheduleBoundary();
    // Only this explicit navigation carries a catalog decision. A passive
    // detail probe, a settings return or a later resume cannot start it.
    final review = _initialReview;
    if (review != null &&
        widget.openedFrom != null &&
        _grantedCatalog(widget.selection.source, review)) {
      final request = _revision;
      _loadingCatalog = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || request != _revision || !_loadingCatalog) return;
        if (!_authorized || !_canOpen || _privacy != widget.openedFrom) {
          setState(_cancelResolution);
          return;
        }
        unawaited(_refresh(initialLoad: true, fromTap: true));
      });
    }
  }

  void _showHistoryEpisode(int? index) {
    if (index == null) return;
    _revealedKey = _episodes[index].key;
    _anchor = index + 1;
  }

  void _updatePicker() {
    _captionChoice = null;
    _groupPages.clear();
    _guide = _episodes.any((item) => item.broadcast != null);
    _seasons = {for (final item in _episodes) ?item.season}
        .toList(growable: false);
    if (_seasons.length < 2 || !_seasons.contains(_season)) _season = null;
    if (!_searchable) _search.clear();
    _pruneResolutions();
  }

  // A denied or replaced parent may reappear with the same child IDs.
  // Drop unreachable descendants so reopening still requires a fresh lookup.
  void _pruneResolutions([String? episode]) {
    if (_resolved.isEmpty && _failedLookups.isEmpty) return;
    final active = {
      for (final row in _episodes)
        if (episode == null || row.key == episode)
          for (final choice in _branches(row)) (row.key, choice.id),
    };
    bool removed((String, String) key) =>
        (episode == null || key.$1 == episode) && !active.contains(key);
    _resolved.removeWhere((key, _) => removed(key));
    _failedLookups.removeWhere((key, _) => removed(key));
  }

  void _discardServer((String, String) key) {
    if (_resolved.remove(key) != null) _pruneResolutions(key.$1);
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
              (query == number.toString() ||
                  query == s.formatNumber(number)))) {
        matches.add(index);
      }
    }
    // Keep source indices, never snapshots of the progressively loaded choices.
    _matches = matches;
  }

  // Include expanded parents for refresh and expiry recovery. The same
  // display label can appear on several independently approved servers.
  Iterable<PlaybackEdition> _branches(PlaybackEpisode row) sync* {
    final pending = [...row.choices];
    final visited = <String>{};
    while (pending.isNotEmpty) {
      final item = pending.removeLast();
      if (!item.deferred || !visited.add(item.id)) continue;
      yield item;
      final children = _resolved[(row.key, item.id)];
      if (children != null) pending.addAll(children);
    }
  }

  PlaybackEpisode _episodeAt(int index) {
    final row = _episodes[index];
    if (_resolved.isEmpty ||
        !row.choices.any(
          (choice) =>
              choice.deferred && _resolved.containsKey((row.key, choice.id)),
        )) {
      return row;
    }
    // Keep usable qualities above unresolved servers and their recovery
    // actions, retaining source order within each set.
    final available = <PlaybackEdition>[];
    final pending = <PlaybackEdition>[];
    final seen = <(String, String, bool)>{};
    void add(PlaybackEdition option) {
      if (!seen.add((option.id, option.host, option.deferred))) return;
      (option.deferred ? pending : available).add(option);
    }

    // A selected provider can yield both playable media and a menu of
    // extractors. Expanding one child must not replace another child's rows.
    final expanded = <String>{};
    final remaining = row.choices.reversed.toList();
    while (remaining.isNotEmpty) {
      final item = remaining.removeLast();
      final options = item.deferred ? _resolved[(row.key, item.id)] : null;
      if (options == null || !expanded.add(item.id)) {
        // A partial stream retains its own server as a retry action.
        add(item);
      } else {
        remaining.addAll(options.reversed);
      }
    }
    return (
      key: row.key,
      title: row.title,
      season: row.season,
      episode: row.episode,
      broadcast: row.broadcast,
      choices: available..addAll(pending),
    );
  }

  /// Guide data is an offline projection. Wake once at the next programme
  /// boundary and avoid disturbing a picker, a running lease or a locked app.
  void _scheduleBoundary() {
    _schedule?.cancel();
    _scheduleChanged = false;
    if (_online) return;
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
    for (final stream in _pending.values.toList(growable: false)) {
      unawaited(stream.cancel().catchError((Object _) {}));
    }
    _pending.clear();
    _resolving = null;
    _serverProgress = null;
    if (_loadingCatalog) _loadingCatalog = _busy = false;
    _cancelCatalog();
  }

  void _cancelCatalog() {
    final rows = _catalogRows;
    _catalogRows = null;
    if (rows != null) unawaited(rows.cancel().catchError((Object _) {}));
  }

  void _invalidate() {
    _captionChoice = null;
    _cancelResolution();
    _groupPages.clear();
    _initialReview = null;
    _catalogAccess = null;
    _failedLookups.clear();
    _needsPlaybackSetup = false;
    _resolved.clear();
    if (!_online && _authorized) return;
    _schedule?.cancel();
    _scheduleChanged = false;
    _needsLookup = _online;
    _issue = _authorized ? null : PlaybackIssue.permission;
    _episodes = const [];
    _search.clear();
    _matches = null;
    _anchor = null;
    _revealedKey = null;
    _updatePicker();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted) return;
    if (state == AppLifecycleState.resumed) {
      _refreshIfDue();
      return;
    }
    ++_launchSession;
    if (_loadingCatalog || _resolving != null) {
      setState(_cancelResolution);
    } else {
      _cancelCatalog();
    }
  }

  _Privacy _scope() {
    final security = SecurityScope.maybeOf(context);
    return (
      security: security,
      session: security?.coverSession,
      incognito: ReadingScope.maybeOf(context)?.incognito,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final privacy = _scope();
    final route = ModalRoute.of(context);
    if ((_privacy != null && privacy != _privacy) ||
        privacy.security?.sealed == true) {
      _invalidate();
    } else if ((_loadingCatalog || _resolving != null) &&
        route?.isCurrent != true) {
      _cancelResolution();
    }
    _privacy = privacy;
    if (_matches != null) _filter();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _changes?.cancel();
    _episodeScroll.dispose();
    _episodeFocus.dispose();
    _search.dispose();
    _schedule?.cancel();
    _cancelResolution();
    super.dispose();
  }

  void _lookupFailed(
    PlaybackEpisode episode,
    PlaybackEdition server,
    VideoLookupIssue? issue, {
    InstalledSource? sessionOwner,
    bool reload = false,
  }) {
    if (issue?.playback == PlaybackIssue.expired && !reload) {
      final parent = _expireOption(episode, server);
      if (parent != null) {
        server = parent;
        reload = true;
      }
    }
    final key = (episode.key, server.id);
    if (issue?.denied == true) _discardServer(key);
    _issue = null;
    _failedLookups[key] = (
      server: server,
      issue: issue,
      sessionOwner: sessionOwner,
      reload: reload,
    );
  }

  // The picker and its player share one episode projection. A partial retry
  // may add usable rows. Only a completed response replaces this server's set.
  Stream<List<PlaybackEdition>> _options(
    BuildContext owner,
    VideoOptionSource backend,
    PlaybackEpisode episode,
    PlaybackEdition server,
    bool Function() current, {
    VoidCallback? onDeclined,
    ValueChanged<InstalledSource?>? reviewedSession,
  }) {
    final target = widget.selection;
    final key = (episode.key, server.id);
    final previous = _resolved[key] ?? const <PlaybackEdition>[];
    final received = <String, PlaybackEdition>{};
    var declined = false;
    var returnedPage = false;
    Stream<List<PlaybackEdition>> options;
    try {
      options = backend.videoOptions(
        target.source,
        target.book.url,
        server,
        approve: (source, origins) async {
          final allowed =
              !declined &&
              await _approveLookup(owner, source, origins, current);
          if (!allowed) {
            declined = true;
            onDeclined?.call();
          }
          if (!allowed || !current()) return false;
          // An extractor can have different grants from its parent source.
          // Only the last reviewed installation can own an account prompt.
          if (reviewedSession != null) {
            final installed = target.registry.find(source);
            final site = installed?.source.website;
            reviewedSession(
              installed != null &&
                      installed.enabled &&
                      site != null &&
                      origins.length == 1 &&
                      origins.single == site.origin
                  ? installed
                  : null,
            );
          }
          return true;
        },
      );
    } catch (error, stack) {
      options = Stream.error(error, stack);
    }
    return options.transform(
      StreamTransformer<
        List<PlaybackEdition>,
        List<PlaybackEdition>
      >.fromHandlers(
        handleData: (batch, sink) {
          if (declined || !current()) {
            sink.close();
            return;
          }
          returnedPage = true;
          if (batch.isNotEmpty) {
            for (final item in batch) {
              received[item.id] = item;
            }
            setState(() {
              _resolved[key] = [
                ...received.values,
                for (final item in previous)
                  if ((!item.deferred || item.id != server.id) &&
                      !received.containsKey(item.id))
                    item,
                server,
              ];
            });
          }
          sink.add(batch);
        },
        handleError: (Object error, StackTrace stack, sink) {
          if (current() && VideoLookupIssue.from(error).denied) {
            setState(() => _discardServer(key));
          }
          sink.addError(error, stack);
        },
        handleDone: (sink) {
          if (!declined && returnedPage && current()) {
            setState(() {
              // An explicit empty result supersedes the partial page. Keep
              // its parent available for a fresh, user-initiated lookup.
              if (received.isEmpty) {
                _discardServer(key);
                return;
              }
              _resolved[key] = received.values.toList(growable: false);
              if (previous.any(
                (item) => item.deferred && item.id != server.id,
              )) {
                _pruneResolutions(episode.key);
              }
            });
          }
          sink.close();
        },
      ),
    );
  }

  // Root servers for a grouped search. Extractor hand-offs they reach are
  // followed under the same trusted lookup.
  List<PlaybackEdition> _servers(PlaybackEpisode episode) {
    if (episode.broadcast != null || episode.choices.length < 2) {
      return const [];
    }
    final denied = {
      for (final entry in _failedLookups.entries)
        if (entry.key.$1 == episode.key && entry.value.issue?.denied == true)
          entry.value.server.host,
    };
    final now = DateTime.now();
    // An extractor learned from a lookup has an independent permission
    // review. A catalog group approval covers only the listed root servers.
    final index = _episodeIndex(_episodes, episode);
    if (index < 0) return const [];
    final catalog = _episodes[index].choices.toSet();
    final ids = <String>{};
    final servers = <PlaybackEdition>[];
    for (final server in episode.choices) {
      if (!server.deferred ||
          !catalog.contains(server) ||
          server.live ||
          server.replay ||
          server.lookup != null ||
          server.id.isEmpty ||
          denied.contains(server.host) ||
          server.expiresAt?.isAfter(now) == false) {
        continue;
      }
      final key = (episode.key, server.id);
      if (_failedLookups.containsKey(key) || _resolved.containsKey(key)) {
        continue;
      }
      // Different provider handles can have identical display names, hosts
      // and quality labels. Only their selection IDs establish duplicates.
      if (EditionInfo.tappedHost(server) == null || !ids.add(server.id)) {
        continue;
      }
      servers.add(server);
    }
    return servers;
  }

  Future<void> _expand(
    VideoOptionSource backend,
    PlaybackEpisode episode,
    List<PlaybackEdition> servers, {
    bool group = false,
  }) async {
    if (servers.isEmpty || _busy || !_authorized || !_canOpen) return;
    if (servers.length > (group ? _lookupGroupLimit : 1)) return;
    final index = _episodeIndex(_episodes, episode);
    if (index < 0) return;
    _cancelResolution();
    final rev = _revision;
    bool current() => mounted && rev == _revision && _authorized && _canOpen;
    try {
      if (group) {
        _resolving = (episode.key, servers.first.id);
      }
      // Look up several destinations at a time. The Rust host still
      // validates and budgets each lookup. Keep mirrors of one origin
      // serial so a denial stops the rest of that site.
      final waiting = servers.toList();
      final active = <String>{};
      final denied = <String>{};
      var finished = 0;

      Future<void> lookup(PlaybackEdition choice) async {
        final key = (episode.key, choice.id);
        if (group && choice.expiresAt?.isAfter(DateTime.now()) == false) {
          _lookupFailed(
            episode,
            choice,
            const VideoLookupIssue(PlaybackIssue.expired),
          );
          finished++;
          return;
        }
        var received = false;
        var declined = false;
        InstalledSource? sessionOwner;
        final options = StreamIterator(
          _options(
            context,
            backend,
            episode,
            choice,
            current,
            onDeclined: () => declined = true,
            reviewedSession: (owner) => sessionOwner = owner,
          ),
        );
        setState(() {
          _pending[key] = options;
          _resolving = key;
          if (group) {
            _serverProgress = (current: finished + 1, total: servers.length);
          }
          _failedLookups.remove(key);
          _issue = null;
        });
        try {
          while (await options.moveNext()) {
            if (!current()) return;
            received |= options.current.isNotEmpty;
          }
          if (!current()) return;
          if (declined && group) {
            _lookupFailed(episode, choice, null);
          } else if (!received && !declined) {
            _lookupFailed(episode, choice, const VideoLookupIssue.empty());
          }
        } catch (error) {
          if (!current()) return;
          final issue = VideoLookupIssue.from(error);
          if (issue.source == SourceIssue.cancelled ||
              SourceFailure.reason(error) == SourceIssue.cancelled) {
            setState(_cancelResolution);
            return;
          }
          if (issue.denied ||
              issue.source == SourceIssue.authentication ||
              issue.source == SourceIssue.verificationRequired) {
            denied.add(choice.host);
          }
          _lookupFailed(episode, choice, issue, sessionOwner: sessionOwner);
        } finally {
          if (mounted &&
              rev == _revision &&
              identical(_pending[key], options)) {
            setState(() {
              _pending.remove(key);
              finished++;
              if (group && finished < servers.length) {
                _serverProgress = (
                  current: finished + 1,
                  total: servers.length,
                );
              }
            });
          }
        }
      }

      Future<void> subscribe() async {
        while (current()) {
          final next = waiting.indexWhere((s) => !active.contains(s.host));
          if (next < 0) return;
          final choice = waiting.removeAt(next);
          if (denied.contains(choice.host) ||
              !_episodeAt(index).choices.contains(choice)) {
            finished++;
            continue;
          }
          active.add(choice.host);
          try {
            await lookup(choice);
          } finally {
            active.remove(choice.host);
          }
        }
      }

      await Future.wait<void>([
        for (var i = 0; i < (group ? _discoveryWorkers : 1); i++) subscribe(),
      ]);
    } finally {
      if (mounted && rev == _revision) {
        setState(_cancelResolution);
        _refreshIfDue();
      }
    }
  }

  // Installed sources and extractors are trusted. Every lookup, including a
  // grouped search and an extractor hand-off it reaches, uses the host's
  // grant-bound plan. Only non-public or malformed destinations are refused.
  Future<bool> _approveLookup(
    BuildContext owner,
    String source,
    List<String> origins,
    bool Function() current,
  ) async =>
      mounted &&
      owner.mounted &&
      current() &&
      _authorized &&
      source.isNotEmpty &&
      source.trim() == source &&
      origins.isNotEmpty &&
      origins.every(_publicOrigin);

  bool get _authorized {
    if (!mounted) return false;
    final source = widget.selection.source;
    final entry = widget.selection.registry.find(source.id);
    final scope = context.getInheritedWidgetOfExactType<DownloadScope>();
    return (scope == null ||
            identical(scope.downloads.registry, widget.selection.registry)) &&
        entry != null &&
        entry.enabled &&
        identical(entry, widget.selection.installation) &&
        identical(entry.source, source);
  }

  bool get _canOpen =>
      mounted &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
      _privacy == _scope() &&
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
    if (!_online &&
        _scheduleChanged &&
        !_busy &&
        _resolving == null &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
        _canOpen &&
        _authorized) {
      unawaited(_refresh(automatic: true));
    }
  }

  Future<List<PlaybackEpisode>?> _readCatalog(
    BuildContext owner,
    PlaybackCatalogReview review,
    bool Function() current, {
    required bool fromTap,
  }) async {
    if (!owner.mounted || !current() || _catalogRows != null) return null;
    final selection = widget.selection;
    if (!_grantedCatalog(selection.source, review)) {
      throw const PlaybackFailure(PlaybackIssue.permission, null);
    }
    var approved = false;
    final provider = selection.backend as PlaybackCatalogSource;
    final rows = _catalogRows = StreamIterator(
      provider.resolveVideoCatalog(
        selection.source,
        selection.book.url,
        review,
        approve: (source, origins) async {
          if (approved ||
              !current() ||
              source != selection.source.id ||
              source != review.sourceId ||
              !origins.every(_publicOrigin) ||
              !listEquals(origins, review.origins)) {
            return false;
          }
          approved = true;
          return true;
        },
      ),
    );
    try {
      if (!await rows.moveNext() || !current() || !approved) return null;
      return rows.current;
    } finally {
      if (identical(_catalogRows, rows)) _cancelCatalog();
    }
  }

  Future<void> _refresh({
    bool automatic = false,
    bool initialLoad = false,
    bool fromTap = false,
  }) async {
    if (_busy || !_canOpen || (automatic && _online)) return;
    _cancelResolution();
    if (!_authorized) {
      setState(() => _issue = PlaybackIssue.permission);
      return;
    }
    final request = _revision;
    bool current() =>
        mounted &&
        request == _revision &&
        _authorized &&
        _canOpen &&
        _privacy == _scope() &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    setState(() {
      _busy = _loadingCatalog = true;
      _catalogAccess = null;
      _issue = null;
    });
    var approved = false;
    try {
      final selection = widget.selection;
      final initial = initialLoad ? _initialReview : null;
      _initialReview = null;
      final catalog = initial == null
          ? await _catalog(
              selection.backend,
              selection.source,
              selection.book.url,
            )
          : (episodes: const <PlaybackEpisode>[], review: initial);
      if (!mounted || !current()) return;
      var episodes = catalog.episodes;
      final review = catalog.review;
      if (review != null) {
        _online = true;
        if (automatic) {
          setState(_invalidate);
          return;
        }
        final rows = await _readCatalog(
          context,
          review,
          current,
          fromTap: fromTap,
        );
        if (rows == null || !current()) return;
        episodes = rows;
        approved = true;
      }
      final historyIndex = _episodes.isEmpty && widget.historyEpisode != null
          ? await _historyIndex(episodes, widget.historyEpisode)
          : null;
      if (!current()) return;
      final setup =
          approved &&
          episodes.isNotEmpty &&
          episodes.every(
            (row) => row.broadcast == null && row.choices.isEmpty,
          ) &&
          await SourceRecovery.needsPlaybackSetup(
            selection.registry,
            selection.source,
          );
      if (!current()) return;
      setState(() {
        _online = review != null;
        _needsLookup = false;
        _needsPlaybackSetup = setup;
        if (_online) _resolved.clear();
        _failedLookups.clear();
        _issue = null;
        _episodes = episodes;
        _revealedKey = null;
        _updatePicker();
        _refilterPicker();
        _showHistoryEpisode(historyIndex);
      });
      _scheduleBoundary();
    } catch (error) {
      if (current()) {
        final reason = error is PlaybackFailure
            ? error.sourceIssue
            : SourceFailure.reason(error);
        if (reason == SourceIssue.authentication ||
            reason == SourceIssue.verificationRequired) {
          setState(() => _catalogAccess = reason);
        } else {
          _failed(error);
        }
      }
    } finally {
      if (mounted && request == _revision) setState(_cancelResolution);
    }
  }

  // Refresh only on the player's explicit episode-list action. The host
  // binds server IDs to the catalog revision, so offer the new choices
  // without carrying an old approval or matching by title or list index.
  Future<bool> _refreshEpisode(
    BuildContext owner,
    PlaybackEpisode episode,
    bool Function() current,
  ) async {
    final selection = widget.selection;
    if (!_online || !current()) return false;
    final plan = await _catalog(
      selection.backend,
      selection.source,
      selection.book.url,
    );
    if (!owner.mounted || !current()) return false;
    final review = plan.review;
    if (review == null) {
      throw const PlaybackFailure(PlaybackIssue.permission, null);
    }
    final rows = await _readCatalog(owner, review, current, fromTap: true);
    if (rows == null || !current()) return false;
    final replacement = _episodeIndex(rows, episode);
    if (replacement < 0 || rows[replacement].choices.isEmpty) {
      throw const PlaybackFailure(PlaybackIssue.unavailable, null);
    }
    setState(() {
      _resolved.clear();
      _failedLookups.clear();
      _issue = null;
      _episodes = rows;
      _updatePicker();
      _refilterPicker();
    });
    return true;
  }

  int _episodeIndex(List<PlaybackEpisode> rows, PlaybackEpisode target) {
    final index = rows.indexWhere((row) => row.key == target.key);
    if (index < 0 ||
        target.key.isEmpty ||
        rows[index].season != target.season ||
        rows[index].episode != target.episode ||
        rows.lastIndexWhere((row) => row.key == target.key) != index) {
      return -1;
    }
    return index;
  }

  Future<void> _afterPlaybackSettings() async {
    if (!_canOpen || !_authorized || _busy) return;
    final request = _revision;
    final selection = widget.selection;
    final stillEmpty = await SourceRecovery.needsPlaybackSetup(
      selection.registry,
      selection.source,
    );
    if (stillEmpty || !_canOpen || !_authorized || request != _revision) return;
    // Keep the catalog and its filters. Discard old selections and ask for
    // fresh approval before loading any streams with the new service.
    setState(() {
      _needsPlaybackSetup = false;
      _resolved.clear();
    });
    await _refresh();
  }

  // Only link consecutive numbers from the same unambiguous season. The
  // source list may be filtered, reverse ordered, or missing episodes.
  VideoEpisodeLinks? _episodeLinks(
    PlaybackEpisode current,
    PlaybackEdition edition,
  ) {
    if (_guide ||
        edition.live ||
        edition.replay ||
        _episodes.length < 2 ||
        current.key.isEmpty) {
      return null;
    }
    final number = current.episode;
    final keys = <String>{};
    final now = DateTime.now();
    var listed = false, another = false, ambiguous = false;
    var previousCount = 0, nextCount = 0;
    PlaybackEpisode? previous, next;
    for (final row in _episodes) {
      if (row.key.isEmpty || !keys.add(row.key)) return null;
      if (row.key == current.key) {
        listed = true;
        continue;
      }
      final available = row.choices.any(
        (item) =>
            !item.live &&
            !item.replay &&
            (item.expiresAt?.isAfter(now) ?? true),
      );
      another |= available;
      if (number == null || row.season != current.season) continue;
      if (row.episode == number) ambiguous = true;
      if (row.episode == number - 1) {
        previousCount++;
        if (available) previous = row;
      }
      if (row.episode == number + 1) {
        nextCount++;
        if (available) next = row;
      }
    }
    if (!listed || !another) return null;
    final numbered = !ambiguous && (current.season != null || _seasons.isEmpty);
    return (
      current: current,
      previous: numbered && previousCount == 1 ? previous : null,
      next: numbered && nextCount == 1 ? next : null,
    );
  }

  /// Looks up every server in parallel and follows the extractor menus they
  /// return, up to [_nestedDepth] levels and [_nestedLimit] child lookups,
  /// so a stream behind a link page or a file host is still found. One
  /// failing provider never stops its siblings. [found] receives each
  /// playable rendition; [serverDone] fires once per root server.
  Future<void> _discoverStreams(
    VideoOptionSource backend,
    PlaybackEpisode episode,
    List<PlaybackEdition> servers, {
    required bool Function() active,
    required void Function(PlaybackEdition stream) found,
    VoidCallback? serverDone,
    bool Function()? enough,
  }) async {
    final queue = [for (final server in servers) (server, 0)];
    final visited = {for (final server in servers) server.id};
    var running = 0;
    var nested = 0;
    Completer<void>? wake;
    void signal() {
      final waiting = wake;
      wake = null;
      waiting?.complete();
    }

    bool stopped() => !active() || (enough?.call() ?? false);

    Future<void> lookup(PlaybackEdition server, int depth) async {
      try {
        await for (final batch in _options(
          context,
          backend,
          episode,
          server,
          active,
        )) {
          if (!active()) return;
          for (final item in batch) {
            if (!item.deferred) {
              if (item.expiresAt?.isAfter(DateTime.now()) != false) {
                found(item);
              }
            } else if (depth < _nestedDepth &&
                nested < _nestedLimit &&
                visited.add(item.id)) {
              nested++;
              queue.add((item, depth + 1));
              signal();
            }
          }
        }
      } catch (_) {
        // A provider failure is recorded by its own row, never by siblings.
      }
    }

    Future<void> worker() async {
      while (!stopped()) {
        if (queue.isEmpty) {
          if (running == 0) return;
          await (wake ??= Completer<void>()).future;
          continue;
        }
        final (server, depth) = queue.removeAt(0);
        running++;
        try {
          await lookup(server, depth);
        } finally {
          running--;
          if (depth == 0) serverDone?.call();
          signal();
        }
      }
      signal();
    }

    await Future.wait([for (var i = 0; i < _discoveryWorkers; i++) worker()]);
  }

  Future<void> _preloadEpisode(PlaybackEpisode next) async {
    if (!mounted || !_authorized) return;
    final cached = _autoStreamCache[next.key];
    if (cached != null &&
        DateTime.now().difference(cached.at) < _streamCacheTtl) {
      return;
    }
    final Object backend = widget.selection.backend;
    if (backend is! VideoOptionSource) return;
    final index = _episodeIndex(_episodes, next);
    if (index < 0) return;
    final activeEpisode = _episodeAt(index);
    final found = <PlaybackEdition>[];
    final seen = <(String, String)>{};
    for (final item in activeEpisode.choices) {
      if (!item.deferred &&
          item.host.isNotEmpty &&
          seen.add((item.id, item.host))) {
        found.add(item);
      }
    }
    final servers = [
      for (final item in activeEpisode.choices)
        if (item.deferred) item,
    ];
    final request = _revision;
    bool valid() => mounted && request == _revision && _authorized;
    // A background preload stops once it has a few streams to start with.
    await _discoverStreams(
      backend,
      activeEpisode,
      servers,
      active: valid,
      enough: () => found.length >= 6,
      found: (item) {
        if (item.host.isNotEmpty && seen.add((item.id, item.host))) {
          found.add(item);
        }
      },
    );
    if (found.isNotEmpty && valid()) {
      final cap = await videoQualityStore.load();
      _autoStreamCache[next.key] = (
        at: DateTime.now(),
        streams: rankVideoStreams(found, cap: cap),
      );
    }
  }

  Future<void> _autoPlay(PlaybackEpisode episode) async {
    if (_busy || !_canOpen) return;
    if (!_authorized) {
      setState(() => _issue = PlaybackIssue.permission);
      return;
    }
    final index = _episodeIndex(_episodes, episode);
    if (index < 0) return;
    episode = _episodeAt(index);
    final selection = widget.selection;
    final Object backend = selection.backend;
    if (backend is! VideoOptionSource) {
      final first = episode.choices.firstOrNull;
      if (first != null) await _play(episode, first);
      return;
    }
    if (_resolving != null) setState(_cancelResolution);
    final session = _scope();
    final installation = selection.registry.find(selection.source.id);
    final request = _revision;
    bool sameSession() =>
        mounted && request == _revision && session == _scope();

    Stream<VideoAutoResolveSnapshot> resolveStream() {
      late final StreamController<VideoAutoResolveSnapshot> controller;
      var cancelled = false;
      final found = <PlaybackEdition>[];
      final seen = <(String, String)>{};
      var resolvedProviders = 0;
      var qualityCap = VideoQualityCap.auto;

      List<PlaybackEdition> sortedStreams() =>
          rankVideoStreams(found, cap: qualityCap);

      void addPlayable(PlaybackEdition item) {
        if (item.deferred || item.host.isEmpty) return;
        if (item.expiresAt?.isAfter(DateTime.now()) == false) return;
        if (seen.add((item.id, item.host))) {
          found.add(item);
        }
      }

      void emit({required int total, bool done = false, Object? error}) {
        if (cancelled || controller.isClosed) return;
        controller.add((
          streams: sortedStreams(),
          resolvedProviders: resolvedProviders,
          totalProviders: total,
          done: done,
          error: error,
        ));
      }

      Future<void> run() async {
        qualityCap = await videoQualityStore.load();
        final now = DateTime.now();
        final cached = _autoStreamCache[episode.key];
        if (cached != null && now.difference(cached.at) < _streamCacheTtl) {
          for (final item in cached.streams) {
            addPlayable(item);
          }
          if (found.isNotEmpty) {
            emit(total: found.length, done: true);
            await controller.close();
            return;
          }
        }
        final currentIndex = _episodeIndex(_episodes, episode);
        final activeEpisode = currentIndex >= 0
            ? _episodeAt(currentIndex)
            : episode;
        for (final item in activeEpisode.choices) {
          if (!item.deferred) addPlayable(item);
        }
        final servers = [
          for (final item in activeEpisode.choices)
            if (item.deferred) item,
        ];
        final total = servers.length;
        emit(total: total, done: servers.isEmpty);
        if (servers.isEmpty) {
          await controller.close();
          return;
        }
        Future<void> resolvePass() async {
          resolvedProviders = 0;
          await _discoverStreams(
            backend,
            activeEpisode,
            servers,
            active: () => !cancelled && sameSession() && _authorized,
            found: (item) {
              final before = found.length;
              addPlayable(item);
              if (found.length > before) emit(total: total);
            },
            serverDone: () {
              resolvedProviders++;
              emit(total: total);
            },
          );
        }

        await resolvePass();
        // Self-healing: if every provider returned 0 playable streams, check
        // the source's repository for newly updated extractors and retry once!
        if (found.isEmpty && !cancelled && sameSession() && _authorized) {
          final updated = await ExtractorAutoSync.healSource(
            selection.source.id,
            active: () => !cancelled && sameSession() && _authorized,
          );
          if (updated > 0 && !cancelled && sameSession() && _authorized) {
            await resolvePass();
          }
        }
        if (found.isNotEmpty) {
          _autoStreamCache[episode.key] = (
            at: DateTime.now(),
            streams: sortedStreams(),
          );
        }
        emit(total: total, done: true);
        if (!controller.isClosed) await controller.close();
      }

      controller = StreamController<VideoAutoResolveSnapshot>(
        onListen: () => unawaited(run()),
        onCancel: () => cancelled = true,
      );
      return controller.stream;
    }

    final links = episode.choices.isEmpty
        ? null
        : _episodeLinks(episode, episode.choices.first);
    final player = MaterialPageRoute<String>(
      builder: (_) => VideoPlayerPage.autoResolve(
        title: episode.title.isEmpty ? selection.book.title : episode.title,
        episodeLinks: links,
        episode: selection.book.title.trim().isEmpty
            ? null
            : (
                workTitle: selection.book.title,
                season: episode.season,
                episode: episode.episode,
              ),
        editions: episode.choices,
        autoResolve: resolveStream,
        onPreloadNextEpisode: _preloadEpisode,
        episodeOptions: (
          choices: () {
            if (!sameSession() || !_authorized) {
              return const <PlaybackEdition>[];
            }
            final currentIndex = _episodeIndex(_episodes, episode);
            return currentIndex < 0
                ? const <PlaybackEdition>[]
                : _episodeAt(currentIndex).choices;
          },
          refresh: !_online
              ? null
              : (owner, active) => _refreshEpisode(
                  owner,
                  episode,
                  () =>
                      sameSession() && _authorized && owner.mounted && active(),
                ),
        ),
        redirectAccess: (
          current: () =>
              sameSession() &&
              _authorized &&
              identical(
                installation,
                selection.registry.find(selection.source.id),
              ),
          changes: selection.registry.changes,
        ),
        previewEdition: (edition, {bool refresh = false}) {
          if (!sameSession() || !_authorized) {
            throw const PlaybackFailure(PlaybackIssue.permission, null);
          }
          return selection.backend.previewVideo(
            selection.source,
            selection.book.url,
            edition,
            refresh: refresh,
          );
        },
        expandServer: (owner, server) {
          final turn = _launchSession;
          bool current() =>
              sameSession() &&
              _authorized &&
              turn == _launchSession &&
              owner.mounted &&
              WidgetsBinding.instance.lifecycleState ==
                  AppLifecycleState.resumed &&
              ModalRoute.of(owner)?.isCurrent == true &&
              SecurityScope.maybeOf(owner)?.sealed != true;
          final currentIndex = _episodeIndex(_episodes, episode);
          if (!current() ||
              currentIndex < 0 ||
              !_episodeAt(currentIndex).choices.contains(server)) {
            return Stream.error(
              const PlaybackFailure(PlaybackIssue.permission, null),
            );
          }
          return _options(owner, backend, episode, server, current);
        },
        switchEdition: (edition) {
          if (!sameSession() || !_authorized) {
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
    );
    final key = await Navigator.of(context).push<String>(player);
    _cancelCatalog();
    if (key != null &&
        links != null &&
        (key == links.current.key ||
            key == links.previous?.key ||
            key == links.next?.key)) {
      await player.completed;
      if (mounted && sameSession() && _authorized) {
        final original = _episodes.indexWhere((row) => row.key == key);
        if (original >= 0) {
          if (key == links.next?.key || key == links.previous?.key) {
            // Seamlessly auto-play Next / Previous episode without stopping!
            unawaited(_autoPlay(_episodes[original]));
            return;
          }
          _revealEpisode(original);
        }
      }
    }
    if (mounted) _refreshIfDue();
  }

  Future<void> _play(
    PlaybackEpisode episode,
    PlaybackEdition choice, {
    List<PlaybackEdition> order = const [],
  }) async {
    if (_busy || !_canOpen) return;
    if (!_authorized) {
      setState(() => _issue = PlaybackIssue.permission);
      return;
    }
    // A later batch can replace a host before the old tile paints again.
    final index = _episodeIndex(_episodes, episode);
    if (index < 0) return;
    episode = _episodeAt(index);
    if (!episode.choices.contains(choice)) return;
    final selection = widget.selection;
    final Object backend = selection.backend;
    if (choice.deferred && backend is VideoOptionSource) {
      await _expand(backend, episode, [choice]);
      return;
    }
    if (_resolving != null) setState(_cancelResolution);
    final session = _scope();
    final installation = selection.registry.find(selection.source.id);
    final request = _revision;
    final launch = _launchSession;
    var opened = false;
    bool sameSession() =>
        mounted && request == _revision && session == _scope();
    bool currentSession() =>
        sameSession() &&
        (opened || launch == _launchSession) &&
        _canOpen &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    if (choice.deferred) {
      setState(() => _busy = true);
      try {
        choice = await selection.backend.previewVideo(
          selection.source,
          selection.book.url,
          choice,
        );
      } catch (error) {
        if (currentSession() && _authorized) {
          setState(() {
            _lookupFailed(episode, choice, VideoLookupIssue.from(error));
          });
        }
        return;
      } finally {
        if (mounted) setState(() => _busy = false);
      }
    }
    if (!mounted || !currentSession() || !_authorized) return;
    if (choice.deferred || choice.host.isEmpty) {
      _failed(const PlaybackFailure(PlaybackIssue.unavailable, null));
      return;
    }
    if (choice.expiresAt?.isAfter(DateTime.now()) == false) {
      _expired(episode, choice);
      return;
    }
    const approved = true;
    if (!currentSession() || _busy) {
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
    String? reveal;
    try {
      final candidates = order.isEmpty ? [choice] : order;
      var attempted = 0;
      late final PlaybackLease current;
      while (true) {
        if (!currentSession() || !_authorized) return;
        choice = candidates[attempted++];
        if (order.isNotEmpty &&
            (index >= _episodes.length ||
                _episodes[index].key != episode.key ||
                !_episodeAt(index).choices.contains(choice))) {
          return;
        }
        try {
          if (choice.expiresAt?.isAfter(DateTime.now()) == false) {
            throw const PlaybackFailure(PlaybackIssue.expired, null);
          }
          current = await selection.backend.playVideo(
            selection.source,
            selection.book.url,
            choice,
            consent: approved,
          );
          break;
        } on PlaybackFailure catch (error) {
          if (attempted == candidates.length ||
              !VideoLookupIssue.from(error).canTryBackup) {
            rethrow;
          }
        }
      }
      final backups = candidates.skip(attempted).toList(growable: false);
      lease = current;
      if (!mounted || !currentSession()) return;
      if (!_authorized) {
        setState(() => _issue = PlaybackIssue.permission);
        return;
      }
      final links = _episodeLinks(episode, choice);
      final selected = _captionChoice;
      final caption =
          selected != null &&
              selected.episode == episode.key &&
              candidates.contains(selected.edition)
          ? selected
          : null;
      final player = MaterialPageRoute<String>(
        builder: (_) => VideoPlayerPage.source(
          initialTrack: caption?.track,
          initialTrackLabels: caption?.edition == choice
              ? null
              : caption?.edition.subtitles,
          title: episode.title.isEmpty ? selection.book.title : episode.title,
          episodeLinks: links,
          episode: selection.book.title.trim().isEmpty
              ? null
              : (
                  workTitle: selection.book.title,
                  season: episode.season,
                  episode: episode.episode,
                ),
          edition: choice,
          editions: episode.choices,
          approvedBackups: backups,
          episodeOptions: (
            choices: () {
              if (!sameSession() || !_authorized) {
                return const <PlaybackEdition>[];
              }
              final currentIndex = _episodeIndex(_episodes, episode);
              return currentIndex < 0
                  ? const <PlaybackEdition>[]
                  : _episodeAt(currentIndex).choices;
            },
            refresh: !_online || choice.live || choice.replay
                ? null
                : (owner, active) => _refreshEpisode(
                    owner,
                    episode,
                    () =>
                        sameSession() &&
                        _authorized &&
                        owner.mounted &&
                        active(),
                  ),
          ),
          lease: current,
          redirectAccess: (
            current: () =>
                sameSession() &&
                _authorized &&
                identical(
                  installation,
                  selection.registry.find(selection.source.id),
                ),
            changes: selection.registry.changes,
          ),
          previewEdition: (edition, {bool refresh = false}) {
            if (!sameSession() || !_authorized) {
              throw const PlaybackFailure(PlaybackIssue.permission, null);
            }
            return selection.backend.previewVideo(
              selection.source,
              selection.book.url,
              edition,
              refresh: refresh,
            );
          },
          expandServer: backend is VideoOptionSource
              ? (owner, server) {
                  final turn = _launchSession;
                  bool current() =>
                      sameSession() &&
                      _authorized &&
                      turn == _launchSession &&
                      owner.mounted &&
                      WidgetsBinding.instance.lifecycleState ==
                          AppLifecycleState.resumed &&
                      ModalRoute.of(owner)?.isCurrent == true &&
                      SecurityScope.maybeOf(owner)?.sealed != true;
                  final currentIndex = _episodeIndex(_episodes, episode);
                  if (!current() ||
                      currentIndex < 0 ||
                      !_episodeAt(currentIndex).choices.contains(server)) {
                    return Stream.error(
                      const PlaybackFailure(PlaybackIssue.permission, null),
                    );
                  }
                  return _options(owner, backend, episode, server, current);
                }
              : null,
          switchEdition: (edition) {
            if (!sameSession() || !_authorized) {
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
      );
      // A background interruption invalidates only an unfinished launch.
      // An already opened player keeps its own lease and resume policy.
      opened = true;
      final key = await Navigator.of(context).push<String>(player);
      _cancelCatalog();
      if (key != null &&
          links != null &&
          (key == links.current.key ||
              key == links.previous?.key ||
              key == links.next?.key)) {
        await player.completed;
        reveal = key;
      }
    } catch (error) {
      if (currentSession()) {
        if (error is PlaybackFailure && error.issue == PlaybackIssue.expired) {
          _expired(episode, choice);
        } else {
          _failed(error);
        }
      }
    } finally {
      try {
        await lease?.close();
      } catch (error) {
        reveal = null;
        if (currentSession()) _failed(error);
      }
      if (mounted) {
        setState(() => _busy = false);
        if (reveal != null && currentSession() && _authorized) {
          final original = _episodes.indexWhere((row) => row.key == reveal);
          if (original >= 0) _revealEpisode(original);
        }
        _refreshIfDue();
      }
    }
  }

  // A local catalog refresh can return the same deferred server ID. Restore
  // its lookup instead of showing the expired option again on every retry.
  void _expired(PlaybackEpisode episode, PlaybackEdition choice) {
    final server = _expireOption(episode, choice);
    if (server != null && choice.lookup != null) {
      setState(
        () => _lookupFailed(
          episode,
          server,
          const VideoLookupIssue(PlaybackIssue.expired),
          reload: true,
        ),
      );
      return;
    }
    _failed(const PlaybackFailure(PlaybackIssue.expired, null));
  }

  PlaybackEdition? _expireOption(
    PlaybackEpisode episode,
    PlaybackEdition choice,
  ) {
    if (_resolved.isEmpty) return null;
    for (final row in _episodes) {
      if (row.key != episode.key) continue;
      for (final server in _branches(row)) {
        final options = _resolved[(row.key, server.id)];
        if (server == choice || options == null || !options.contains(choice)) {
          continue;
        }
        _resolved.remove((row.key, choice.id));
        _failedLookups.remove((row.key, choice.id));
        _resolved[(row.key, server.id)] = [
          for (final other in options)
            if (other != server && other != choice) other,
          server,
        ];
        return server;
      }
      break;
    }
    return null;
  }

  Widget _refreshButton(AppStrings s) => IconButton(
    tooltip: s.refresh,
    onPressed: _busy || !_authorized ? null : () => _refresh(fromTap: true),
    icon: const Icon(Icons.refresh_rounded),
  );

  Widget _pickerHeader(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final single = _episodes.length == 1 ? _episodeAt(0) : null;
    return Padding(
      key: _headerKey,
      padding: const EdgeInsets.only(bottom: Space.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_needsPlaybackSetup && _authorized && !_busy)
            SourceRecovery(
              issue: SourceIssue.contentUnavailable,
              source: widget.selection.source,
              registry: widget.selection.registry,
              onPlaybackSettingsClosed: _afterPlaybackSettings,
            ),
          Row(
            children: [
              Expanded(
                child: _guide || single == null || single.choices.isNotEmpty
                    ? Text(
                        _guide
                            ? s.videoGuide
                            : single == null
                            ? s.videoEpisodes
                            : _audioOnly(_episodes) ||
                                  single.choices.any((item) => item.deferred)
                            ? s.videoServers
                            : s.videoQuality,
                        style: theme.textTheme.titleLarge,
                      )
                    : const SizedBox.shrink(),
              ),
              if (widget.inline && _issue == null) _refreshButton(s),
            ],
          ),
          if (_searchable) ...[
            const SizedBox(height: Space.sm),
            TextField(
              controller: _search,
              maxLength: 100,
              textInputAction: TextInputAction.search,
              onChanged: (_) => setState(_refilterPicker),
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
                          setState(_refilterPicker);
                        },
                      ),
              ),
            ),
          ],
          if (_seasons.length > 1)
            SizedBox(
              height:
                  kMinInteractiveDimension +
                  MediaQuery.textScalerOf(context).scale(14),
              child: ListView.builder(
                scrollDirection: Axis.horizontal,
                itemCount: _seasons.length + 1,
                itemBuilder: (context, index) {
                  final number = index == 0 ? null : _seasons[index - 1];
                  return Padding(
                    padding: const EdgeInsetsDirectional.only(end: Space.sm),
                    child: ChoiceChip(
                      label: Text(
                        number == null
                            ? s.videoAllSeasons
                            : s.videoSeason(s.formatNumber(number)),
                      ),
                      selected: _season == number,
                      onSelected: (selected) => setState(() {
                        _season = selected ? number : null;
                        _refilterPicker();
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
                  _refilterPicker();
                }),
                child: Text(s.clearFilters),
              ),
            ),
          ],
        ],
      ),
    );
  }

  // A review covers only the concrete rows displayed for this one episode.
  // Try each server before other qualities on the same server. Deferred
  // lookups and redirects never inherit an approval from this list.
  Widget? _playAction(PlaybackEpisode episode) {
    if (episode.broadcast != null || episode.choices.length < 2) return null;
    final now = DateTime.now();
    final seen = <String>{};
    final hosts = <(String, String?)>{};
    final first = <PlaybackEdition>[];
    final more = <PlaybackEdition>[];
    for (final row in episode.choices) {
      if (row.deferred ||
          row.live ||
          row.replay ||
          row.audioOnly ||
          row.id.isEmpty ||
          row.expiresAt?.isAfter(now) == false ||
          EditionInfo.tappedHost(row) == null ||
          first.isNotEmpty &&
              (!canBackUp(row, first.first) ||
                  row.language != first.first.language) ||
          !seen.add(row.id)) {
        continue;
      }
      if (hosts.add((row.host, row.server))) {
        first.add(row);
      } else {
        more.add(row);
      }
    }
    return _groupAction(
      episode,
      first..addAll(more),
      playback: true,
      select: (order) => _play(episode, order.first, order: order),
    );
  }

  Widget? _serverAction(PlaybackEpisode row) {
    final Object backend = widget.selection.backend;
    if (backend is! VideoOptionSource ||
        row.key.isEmpty ||
        (_serverProgress != null && _resolving?.$1 == row.key)) {
      return null;
    }
    return _groupAction(
      row,
      _servers(row),
      playback: false,
      select: (servers) => _expand(backend, row, servers, group: true),
    );
  }

  Widget? _groupAction(
    PlaybackEpisode row,
    List<PlaybackEdition> eligible, {
    required bool playback,
    required Future<void> Function(List<PlaybackEdition>) select,
  }) {
    final key = (row.key, playback);
    final selectedPage = _groupPages[key];
    final count = eligible.length;
    // A lone manual server needs no duplicate button. Keep the last member
    // of a longer lookup list reachable through the same grouped workflow.
    if (count == 0 || (count == 1 && (playback || selectedPage == null))) {
      return null;
    }
    final limit = playback ? videoBackupLimit : _lookupGroupLimit;
    final lastPage = (count - 1) ~/ limit;
    final page = (selectedPage ?? 0).clamp(0, lastPage);
    var start = page * limit;
    var end = (start + limit).clamp(0, count);
    // A playback group must have a primary and a backup. Split six as
    // four plus two so neither page silently repeats an earlier mirror.
    if (playback) {
      if (count - start == 1) start--;
      if (count - end == 1) end--;
    }
    final s = context.l10n;
    final request = _revision;
    final enabled = !_busy && _resolving == null && _authorized;
    return Builder(
      builder: (owner) {
        bool current() =>
            owner.mounted &&
            mounted &&
            request == _revision &&
            _groupPages[key] == selectedPage &&
            _resolving == null &&
            !_busy &&
            _authorized &&
            _canOpen;
        void move(int next) {
          if (current()) setState(() => _groupPages[key] = next);
        }

        final action = ListTile(
          leading: Icon(
            playback
                ? Icons.playlist_play_rounded
                : Icons.manage_search_rounded,
          ),
          title: Text(playback ? s.videoPlayWithBackups : s.videoTryServers),
          enabled: enabled,
          onTap: !enabled
              ? null
              : () {
                  if (!current()) return;
                  final index = _episodeIndex(_episodes, row);
                  if (index < 0) return;
                  final group = eligible.sublist(start, end);
                  final offered = _episodeAt(index).choices;
                  if (!group.every(offered.contains)) return;
                  if (lastPage > 0) _groupPages[key] = page;
                  unawaited(select(group));
                },
        );
        if (lastPage == 0) return action;
        final range = start + 1 == end
            ? s.libraryCareReviewPosition(
                s.formatNumber(end),
                s.formatNumber(count),
              )
            : s.libraryCareReviewRange(
                s.formatNumber(start + 1),
                s.formatNumber(end),
                s.formatNumber(count),
              );
        return Column(
          children: [
            action,
            Row(
              children: [
                IconButton(
                  tooltip: s.listeningPreviousGroup,
                  icon: const Icon(Icons.chevron_left_rounded),
                  onPressed: enabled && page > 0 ? () => move(page - 1) : null,
                ),
                Expanded(
                  child: Semantics(
                    liveRegion: true,
                    child: Text(range, textAlign: TextAlign.center),
                  ),
                ),
                IconButton(
                  tooltip: s.listeningNextGroup,
                  icon: const Icon(Icons.chevron_right_rounded),
                  onPressed: enabled && page < lastPage
                      ? () => move(page + 1)
                      : null,
                ),
              ],
            ),
          ],
        );
      },
    );
  }

  List<Widget> _episodeRows(PlaybackEpisode row) {
    final s = context.l10n;
    final seen = <(String, String, bool)>{};
    final labels = <(String, String)>{};
    final duplicates = <(String, String)>{};
    final entries = <(int, PlaybackEdition)>[];
    var failed = false, playable = false;
    for (final (i, item) in row.choices.indexed) {
      if (!seen.add((item.id, item.host, item.deferred))) continue;
      final label = (item.host, EditionInfo.choiceTitle(s, item));
      if (!labels.add(label)) duplicates.add(label);
      entries.add((i, item));
      playable |= !item.deferred;
      failed |= _failedLookups[(row.key, item.id)]?.server == item;
    }
    return [
      if (failed && playable)
        ListTile(
          leading: const Icon(Icons.info_outline_rounded),
          title: Semantics(liveRegion: true, child: Text(s.videoPartial)),
        ),
      ?_playAction(row),
      ?_serverAction(row),
      for (final (index, item) in entries)
        _edition(
          row,
          item,
          position:
              duplicates.contains((item.host, EditionInfo.choiceTitle(s, item)))
              ? index + 1
              : null,
        ),
    ];
  }

  int? _captionFor(PlaybackEpisode episode, PlaybackEdition edition) {
    final selection = _captionChoice;
    return selection != null &&
            selection.episode == episode.key &&
            selection.edition == edition
        ? selection.track
        : null;
  }

  Widget _captionPicker(PlaybackEpisode episode, PlaybackEdition edition) {
    final s = context.l10n;
    final request = _revision;
    final tracks = sourceCaptionLabels(s, edition.subtitles);
    final selected = _captionFor(episode, edition);
    final name = switch (selected) {
      null => s.videoAutomatic,
      -1 => s.off,
      _ => tracks[selected],
    };
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: PopupMenuButton<int>(
        tooltip: s.videoCaptions,
        enabled: !_busy && _authorized,
        initialValue: selected ?? -2,
        onSelected: (index) {
          if (!mounted ||
              request != _revision ||
              _busy ||
              !_authorized ||
              !_canOpen) {
            return;
          }
          final row = _episodeIndex(_episodes, episode);
          if (row < 0 || !_episodeAt(row).choices.contains(edition)) {
            return;
          }
          setState(() {
            _captionChoice = index == -2
                ? null
                : (episode: episode.key, edition: edition, track: index);
          });
        },
        itemBuilder: (_) => [
          PopupMenuItem(value: -2, child: Text(s.videoAutomatic)),
          PopupMenuItem(value: -1, child: Text(s.off)),
          for (final (index, track) in tracks.indexed)
            PopupMenuItem(value: index, child: Text(track)),
        ],
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.closed_caption_outlined, size: 20),
              const SizedBox(width: Space.sm),
              Flexible(child: Text(s.videoSubtitleList(name))),
              const Icon(Icons.arrow_drop_down),
            ],
          ),
        ),
      ),
    );
  }

  Widget _edition(PlaybackEpisode row, PlaybackEdition item, {int? position}) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final title = EditionInfo.choiceTitle(s, item);
    final label = position == null
        ? title
        : s.readerOptionValue(s.formatNumber(position), title);
    final request = _revision;
    final key = (row.key, item.id);
    final resolving = item.deferred && _pending.containsKey(key);
    final saved = _failedLookups[key];
    final failed = saved?.server == item ? saved : null;
    final issue = failed?.issue;
    final sessionOwner = failed?.sessionOwner;
    final canSignIn =
        sessionOwner != null &&
        identical(
          widget.selection.registry.find(sessionOwner.source.id),
          sessionOwner,
        ) &&
        (issue?.source == SourceIssue.authentication ||
            issue?.source == SourceIssue.verificationRequired);
    final reloadCatalog =
        _online &&
        failed?.reload == false &&
        issue?.playback == PlaybackIssue.expired;
    final retry =
        _authorized &&
        (issue?.canRetry == true || failed?.reload == true || reloadCatalog);
    final enabled = !_busy && !resolving;
    void activate() {
      if (!mounted || request != _revision || saved != _failedLookups[key]) {
        return;
      }
      if (reloadCatalog) {
        unawaited(_refresh(fromTap: true));
      } else {
        unawaited(_play(row, item));
      }
    }

    // The failure and its only retry control stay with the matching server
    // even after another server adds qualities at the top of this episode.
    return ListTile(
      focusNode: row.key == _revealedKey && row.choices.first == item
          ? _episodeFocus
          : null,
      leading: Icon(
        item.audioOnly
            ? Icons.headphones_rounded
            : Icons.play_circle_filled_rounded,
        color: _busy ? theme.disabledColor : theme.colorScheme.primary,
        size: 32,
      ),
      title: Text(label),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          EditionInfo(item, title: title),
          if (widget.inline &&
              !item.deferred &&
              item.subtitles.isNotEmpty &&
              ReadingScope.maybeOf(context)?.incognito != true)
            _captionPicker(row, item)
          else if (item.subtitles.isNotEmpty)
            Text(s.videoSubtitleList(item.subtitles.join(', '))),
          if (canSignIn && enabled && _authorized)
            SourceRecovery(
              key: ValueKey(key),
              source: sessionOwner.source,
              registry: widget.selection.registry,
              issue: issue!.source!,
              retry: activate,
            )
          else if (failed != null)
            Semantics(
              liveRegion: true,
              child: Text(issue?.label(s) ?? s.videoReviewServer),
            ),
          if (retry && !canSignIn)
            Semantics(
              label: s.readerOptionSemantics(label, item.host),
              child: TextButton(
                onPressed: enabled ? activate : null,
                child: Text(
                  reloadCatalog
                      ? s.videoLoadEpisodes
                      : failed?.reload == true
                      ? s.videoReload
                      : s.retry,
                ),
              ),
            ),
        ],
      ),
      trailing: resolving
          ? const SizedBox.square(
              dimension: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : item.deferred && !retry && !canSignIn
          ? const Icon(Icons.expand_more_rounded)
          : null,
      enabled: enabled,
      onTap: enabled && !retry && !canSignIn ? activate : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final issue = _issue;
    final request = _revision;
    final review = _needsLookup && issue == null && _catalogAccess == null;
    Widget slot(Widget child, {FlexFit fit = FlexFit.loose}) =>
        widget.inline ? child : Flexible(fit: fit, child: child);
    final panel = Column(
      mainAxisSize: widget.inline ? MainAxisSize.min : MainAxisSize.max,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_busy || _resolving != null) const LinearProgressIndicator(),
        if (_serverProgress case final progress?)
          ListTile(
            title: Semantics(
              liveRegion: true,
              child: Text(
                s.videoServerProgress(progress.current, progress.total),
              ),
            ),
            trailing: IconButton(
              tooltip: s.cancel,
              icon: const Icon(Icons.close_rounded),
              onPressed: () {
                if (!mounted || request != _revision) return;
                setState(_cancelResolution);
                _refreshIfDue();
              },
            ),
          ),
        if (_catalogAccess case final access? when _authorized && !_busy)
          slot(
            SingleChildScrollView(
              physics: widget.inline
                  ? const NeverScrollableScrollPhysics()
                  : null,
              child: SourceRecovery(
                issue: access,
                registry: widget.selection.registry,
                source: widget.selection.source,
                retry: () {
                  if (mounted &&
                      _authorized &&
                      _revision == request &&
                      _catalogAccess == access &&
                      _canOpen) {
                    unawaited(_refresh(fromTap: true));
                  }
                },
              ),
            ),
          )
        else if (issue != null && _episodes.isNotEmpty)
          ListTile(
            leading: const Icon(Icons.info_outline_rounded),
            title: Text(playbackIssueLabel(s, issue, partial: true)),
            trailing: _authorized
                ? TextButton(
                    onPressed: _busy ? null : () => _refresh(fromTap: true),
                    child: Text(s.retry),
                  )
                : null,
          ),
        if (_episodes.isEmpty && _loadingCatalog)
          slot(
            Center(
              heightFactor: widget.inline ? 2 : null,
              child: Text(s.loading),
            ),
            fit: FlexFit.tight,
          )
        else if (_episodes.isEmpty && _catalogAccess != null && _authorized)
          const SizedBox.shrink()
        else if (_episodes.isEmpty)
          slot(
            Center(
              heightFactor: widget.inline ? 1 : null,
              child: SingleChildScrollView(
                physics: widget.inline
                    ? const NeverScrollableScrollPhysics()
                    : null,
                padding: const EdgeInsets.all(Space.xl),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      widget.selection.review?.audioOnly == true
                          ? Icons.headphones_rounded
                          : Icons.video_file_outlined,
                      color: theme.colorScheme.onSurfaceVariant,
                      size: 44,
                    ),
                    const SizedBox(height: Space.lg),
                    Text(switch (issue) {
                      PlaybackIssue.expired => s.videoExpired,
                      PlaybackIssue.permission =>
                        _online ? s.sourcePermissionDenied : s.videoPermission,
                      PlaybackIssue.unsupported =>
                        _online
                            ? s.sourceUnsupportedFormat
                            : s.videoUnsupported,
                      PlaybackIssue.busy =>
                        _online ? s.safeSourceBusy : s.videoBusy,
                      PlaybackIssue.unavailable =>
                        _online ? s.safeSourceFailed : s.videoUnavailable,
                      null =>
                        review
                            ? s.videoEpisodeLookup
                            : _online
                            ? s.videoEpisodeEmpty
                            : s.videoNoEpisodes,
                    }, textAlign: TextAlign.center),
                    const SizedBox(height: Space.lg),
                    if (_authorized)
                      FilledButton.tonal(
                        onPressed: _busy
                            ? null
                            : () =>
                                  _refresh(initialLoad: review, fromTap: true),
                        child: Text(review ? s.videoLoadEpisodes : s.retry),
                      ),
                  ],
                ),
              ),
            ),
            fit: FlexFit.tight,
          )
        else
          slot(
            NotificationListener<ScrollStartNotification>(
              onNotification: (event) {
                if (event.depth == 0 && event.dragDetails != null) {
                  FocusScope.of(context).unfocus();
                }
                return false;
              },
              child: ChapterList(
                key: ValueKey(_revealId),
                controller: _episodeScroll,
                // Inline episode/provider lists participate directly in the
                // parent DetailsPage scroll view so the top book header never
                // feels frozen while scrolling.
                shrinkWrap: widget.inline,
                physics: widget.inline
                    ? const NeverScrollableScrollPhysics()
                    : null,
                anchor: widget.inline ? null : _anchor,
                anchorPosition: 0,
                padding: widget.inline
                    ? EdgeInsets.zero
                    : const EdgeInsets.all(Space.lg),
                count: (_matches?.length ?? _episodes.length) + 1,
                row: (context, index) {
                  if (index == 0) return _pickerHeader(context);
                  final original = _matches?[index - 1] ?? index - 1;
                  final row = _episodeAt(original);
                  final number = videoEpisodeNumber(s, row.season, row.episode);
                  final title = row.title.isNotEmpty
                      ? row.title
                      : number ??
                            (_episodes.length == 1
                                ? widget.selection.book.title
                                : s.videoEpisode(s.formatNumber(original + 1)));
                  final subtitle = number != null && number != title
                      ? Text(number)
                      : null;
                  final hasDeferred =
                      widget.selection.backend is VideoOptionSource &&
                      row.choices.any((item) => item.deferred);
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
                        else if (row.choices.isEmpty)
                          ListTile(
                            title: Text(title),
                            subtitle: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [?subtitle, Text(s.videoNoStream)],
                            ),
                          )
                        else if (hasDeferred && _episodes.length > 1) ...[
                          ListTile(
                            focusNode: row.key == _revealedKey
                                ? _episodeFocus
                                : null,
                            leading: Icon(
                              Icons.play_circle_filled_rounded,
                              color: _busy
                                  ? theme.disabledColor
                                  : theme.colorScheme.primary,
                              size: 32,
                            ),
                            title: Text(title),
                            subtitle: subtitle,
                            trailing: IconButton(
                              tooltip: s.videoServers,
                              icon: Icon(
                                _expandedServerEpisodes.contains(row.key)
                                    ? Icons.expand_less_rounded
                                    : Icons.dns_outlined,
                                size: 20,
                              ),
                              onPressed: _busy
                                  ? null
                                  : () => setState(() {
                                      if (!_expandedServerEpisodes.remove(
                                        row.key,
                                      )) {
                                        _expandedServerEpisodes.add(row.key);
                                      } else if (_serverProgress != null &&
                                          _resolving?.$1 == row.key) {
                                        _cancelResolution();
                                      }
                                    }),
                            ),
                            onTap: _busy ? null : () => _autoPlay(row),
                          ),
                          if (_expandedServerEpisodes.contains(row.key))
                            ..._episodeRows(row),
                        ] else if (hasDeferred && _episodes.length == 1) ...[
                          Padding(
                            padding: const EdgeInsets.all(Space.md),
                            child: SizedBox(
                              width: double.infinity,
                              child: FilledButton.icon(
                                style: FilledButton.styleFrom(
                                  minimumSize: const Size(0, Space.target),
                                ),
                                icon: const Icon(Icons.play_arrow_rounded),
                                label: Text(s.videoWatch),
                                onPressed: _busy ? null : () => _autoPlay(row),
                              ),
                            ),
                          ),
                          ExpansionTile(
                            key: PageStorageKey(('servers', row.key)),
                            initiallyExpanded: false,
                            shape: const Border(),
                            title: Text(s.sources),
                            subtitle: Text(s.formatNumber(row.choices.length)),
                            children: [
                              Builder(
                                builder: (_) =>
                                    Column(children: _episodeRows(row)),
                              ),
                            ],
                          ),
                        ] else if (_episodes.length > 1)
                          ExpansionTile(
                            key: row.key == _revealedKey
                                ? PageStorageKey((row.key, _revealId))
                                : PageStorageKey(row.key),
                            initiallyExpanded: _revealedKey == null
                                ? index == 1
                                : row.key == _revealedKey,
                            shape: const Border(),
                            title: Text(title),
                            subtitle: subtitle,
                            onExpansionChanged: (open) {
                              if (!open &&
                                  _serverProgress != null &&
                                  _resolving?.$1 == row.key) {
                                setState(_cancelResolution);
                              }
                            },
                            children: [
                              // Collapsed episodes can each contain
                              // many providers. Build on expansion.
                              Builder(
                                builder: (_) =>
                                    Column(children: _episodeRows(row)),
                              ),
                            ],
                          )
                        else
                          ..._episodeRows(row),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
      ],
    );
    if (widget.inline) {
      return panel;
    }
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.selection.book.title),
        actions: [if (issue == null && _episodes.isNotEmpty) _refreshButton(s)],
      ),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: panel,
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
      [
        if (radio) s.videoRadio else s.videoTelevision,
        programme.channel,
        state,
      ].where((text) => text.isNotEmpty).join(' · '),
      if (from != null)
        [
          date(from),
          if (until != null)
            date(
              until,
              timeOnly: DateUtils.isSameDay(from.toLocal(), until.toLocal()),
            ),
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
