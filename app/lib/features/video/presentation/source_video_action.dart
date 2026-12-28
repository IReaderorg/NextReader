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
import '../../sources/domain/use_cases.dart';
import '../../sources/presentation/source_recovery.dart';
import 'video_player_options.dart' show VideoLookupIssue, playbackIssueLabel;
import 'video_player_page.dart';

/// Both entry points resolve the current installation, never a stored URL
/// supplied by a book or a backup. Legacy sources have no playback action.
class SourceVideoAction extends StatefulWidget {
  const SourceVideoAction({
    super.key,
    required LinkedBookReference this._link,
    required BuildContext this._bookContext,
    this.bookId,
  }) : _match = null;

  const SourceVideoAction.forSource({super.key, required BookMatch this._match})
    : _link = null,
      bookId = null,
      _bookContext = null;

  final LinkedBookReference? _link;
  final BookMatch? _match;
  final BuildContext? _bookContext;
  final int? bookId;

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
        widget.bookId != oldWidget.bookId ||
        widget._bookContext != oldWidget._bookContext ||
        widget._link?.revision != oldWidget._link?.revision ||
        widget._match?.source != oldWidget._match?.source) {
      _subscribe();
    }
  }

  void _subscribe() {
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
    await registry.load();
    if (!mounted) return null;
    final entry = registry.find(id);
    if (entry == null ||
        !entry.enabled ||
        entry.source.adult ||
        !entry.source.mayHavePlayback ||
        entry.source.sha256.isEmpty ||
        (expected != null && !identical(expected, entry.source)) ||
        book.url.origin != entry.source.base.origin) {
      return null;
    }
    final catalog = await _catalog(backend, entry.source, book.url);
    if ((catalog.episodes.isEmpty && catalog.review == null) ||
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
            Navigator.pop(context);
          }
          if (!owner.mounted) return;
          await Navigator.of(owner).push<void>(
            MaterialPageRoute(
              builder: (_) => _VideoChoices(
                selection,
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
            label: Text(label),
          ),
        ),
      );
    },
  );
}

class _VideoChoices extends StatefulWidget {
  const _VideoChoices(this.selection, {required this.openedFrom});
  final _Selection selection;
  final _Privacy? openedFrom;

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
    _anchor = null;
    _filter();
  }

  late List<PlaybackEpisode> _episodes = widget.selection.episodes;
  final _search = TextEditingController();
  // Server IDs are scoped to the selected episode, including interrupted lookups.
  final _resolved = <(String, String), List<PlaybackEdition>>{};
  late List<int> _seasons;
  late bool _guide;
  int? _season;
  List<int>? _matches;
  bool get _searchable => _episodes.length >= 6;
  bool _busy = false;
  PlaybackIssue? _issue;
  ({
    String episodeKey,
    PlaybackEdition server,
    VideoLookupIssue issue,
    bool reload,
  })?
  _failedLookup;
  late PlaybackCatalogReview? _initialReview = widget.selection.review;
  late bool _online = widget.selection.review != null;
  late bool _needsLookup = widget.selection.review != null;
  bool _loadingCatalog = false;
  bool _needsPlaybackSetup = false;
  bool _asking = false;
  ModalRoute<dynamic>? _approval;
  StreamIterator<List<PlaybackEpisode>>? _catalogRows;
  StreamSubscription<void>? _changes;
  _Privacy? _privacy;
  StreamSubscription<List<PlaybackEdition>>? _pending;
  (String, String)? _resolving;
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

  void _updatePicker() {
    _guide = _episodes.any((item) => item.broadcast != null);
    _seasons = {for (final item in _episodes) ?item.season}
        .toList(growable: false);
    if (_seasons.length < 2 || !_seasons.contains(_season)) _season = null;
    if (!_searchable) _search.clear();
    if (_resolved.isNotEmpty) {
      // The host changes the selection ID when the programme phase or
      // descriptor changes. Only keep options for still-offered servers.
      final active = {
        for (final row in _episodes)
          for (final choice in row.choices)
            if (choice.deferred) (row.key, choice.id),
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
              (query == number.toString() ||
                  query == s.formatNumber(number)))) {
        matches.add(index);
      }
    }
    // Keep source indices, never snapshots of the progressively loaded choices.
    _matches = matches;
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
    return (
      key: row.key,
      title: row.title,
      season: row.season,
      episode: row.episode,
      broadcast: row.broadcast,
      choices: [
        for (final item in row.choices)
          if (_resolved[(row.key, item.id)] case final options?
              when item.deferred)
            ...options
          else
            item,
      ],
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
    unawaited(_pending?.cancel().catchError((Object _) {}));
    _pending = null;
    _resolving = null;
    final prompt = _approval;
    _approval = null;
    _asking = false;
    if (prompt != null) _dismiss(prompt);
    if (_loadingCatalog) _loadingCatalog = _busy = false;
    _cancelCatalog();
  }

  void _cancelCatalog() {
    final rows = _catalogRows;
    _catalogRows = null;
    if (rows != null) unawaited(rows.cancel().catchError((Object _) {}));
  }

  void _dismiss(ModalRoute<dynamic> prompt) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (prompt.isActive) prompt.navigator?.removeRoute(prompt);
    });
  }

  void _invalidate() {
    _cancelResolution();
    _initialReview = null;
    _failedLookup = null;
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
      if (_approval case final prompt?) _dismiss(prompt);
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
        !_asking &&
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
    VideoLookupIssue issue, {
    bool reload = false,
  }) {
    if (issue.denied) _resolved.remove((episode.key, server.id));
    _issue = null;
    _failedLookup = (
      episodeKey: episode.key,
      server: server,
      issue: issue,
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
  }) {
    final target = widget.selection;
    final key = (episode.key, server.id);
    final previous = _resolved[key] ?? const <PlaybackEdition>[];
    final received = <String, PlaybackEdition>{};
    Stream<List<PlaybackEdition>> options;
    try {
      options = backend.videoOptions(
        target.source,
        target.book.url,
        server,
        approve: (source, origins) async {
          final allowed = await _approveLookup(
            owner,
            server,
            source,
            origins,
            current,
          );
          if (!allowed) onDeclined?.call();
          return allowed && current();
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
          if (!current()) {
            sink.close();
            return;
          }
          if (batch.isNotEmpty) {
            for (final item in batch) {
              received[item.id] = item;
            }
            setState(() {
              _resolved[key] = [
                ...received.values,
                for (final item in previous)
                  if (!item.deferred && !received.containsKey(item.id)) item,
                server,
              ];
            });
          }
          sink.add(batch);
        },
        handleError: (Object error, StackTrace stack, sink) {
          if (current() && VideoLookupIssue.from(error).denied) {
            setState(() => _resolved.remove(key));
          }
          sink.addError(error, stack);
        },
        handleDone: (sink) {
          if (current() && received.isNotEmpty) {
            setState(
              () => _resolved[key] = received.values.toList(growable: false),
            );
          }
          sink.close();
        },
      ),
    );
  }

  void _expand(
    VideoOptionSource backend,
    PlaybackEpisode episode,
    PlaybackEdition choice,
  ) {
    _cancelResolution();
    final rev = _revision;
    bool current() => mounted && rev == _revision && _authorized && _canOpen;
    setState(() {
      _resolving = (episode.key, choice.id);
      _failedLookup = null;
      _issue = null;
    });
    var received = false;
    var declined = false;
    void failed(Object error, StackTrace _) {
      if (!mounted || rev != _revision) return;
      setState(() {
        if (current()) {
          _lookupFailed(episode, choice, VideoLookupIssue.from(error));
        }
        _cancelResolution();
      });
      _refreshIfDue();
    }

    try {
      _pending =
          _options(
            context,
            backend,
            episode,
            choice,
            current,
            onDeclined: () => declined = true,
          ).listen(
            (batch) => received |= batch.isNotEmpty,
            onError: failed,
            onDone: () {
              if (!mounted || rev != _revision) return;
              setState(() {
                if (!received && !declined && current()) {
                  _lookupFailed(
                    episode,
                    choice,
                    const VideoLookupIssue.empty(),
                  );
                }
                _resolving = null;
                _pending = null;
              });
              _refreshIfDue();
            },
            cancelOnError: true,
          );
    } catch (error, stack) {
      failed(error, stack);
    }
  }

  Future<bool> _review(
    BuildContext owner,
    String title,
    String detail,
    String action,
    bool Function() current,
  ) async {
    if (_asking || !owner.mounted || !current() || !_authorized) return false;
    final request = _revision;
    final launch = _launchSession;
    setState(() => _asking = true);
    try {
      final accepted = await confirmReaderAction(
        owner,
        title,
        detail,
        action: action,
        onRoute: (route) {
          if (mounted &&
              owner.mounted &&
              request == _revision &&
              launch == _launchSession &&
              _authorized) {
            _approval = route;
          } else {
            _dismiss(route);
          }
        },
      );
      return accepted &&
          mounted &&
          owner.mounted &&
          request == _revision &&
          launch == _launchSession &&
          current() &&
          _authorized;
    } finally {
      if (mounted && request == _revision) {
        setState(() {
          _approval = null;
          _asking = false;
        });
      }
    }
  }

  Future<bool> _approveLookup(
    BuildContext owner,
    PlaybackEdition server,
    String source,
    List<String> origins,
    bool Function() current,
  ) async {
    if (!mounted ||
        !owner.mounted ||
        !current() ||
        !_authorized ||
        source.isEmpty ||
        origins.isEmpty ||
        !origins.every(_publicOrigin)) {
      return false;
    }
    // Rust supplies the built-in resolver's scoped public host. An extractor
    // with its own identity, extra origins or no displayed host needs review.
    final host = EditionInfo.tappedHost(server);
    if (server.deferred &&
        source == widget.selection.source.id &&
        host != null &&
        origins.length == 1 &&
        origins.single == 'https://$host') {
      return true;
    }
    final s = owner.l10n;
    return _review(
      owner,
      s.videoResolve,
      s.videoResolveSites(source, origins.join('\n')),
      s.videoResolve,
      current,
    );
  }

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
      _failedLookup = null;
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
          if (fromTap && _grantedCatalog(selection.source, review)) {
            approved = true;
            return true;
          }
          if (!owner.mounted) return false;
          final s = owner.l10n;
          approved = await _review(
            owner,
            s.videoLoadEpisodes,
            s.videoEpisodeSites(source, review.origins),
            s.videoLoadEpisodes,
            current,
          );
          return approved && current();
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
      _failedLookup = null;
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
        _issue = null;
        _episodes = episodes;
        _revealedKey = null;
        _updatePicker();
        _refilterPicker();
      });
      _scheduleBoundary();
    } catch (error) {
      if (current()) _failed(error);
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
      _failedLookup = null;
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

  Future<void> _play(PlaybackEpisode episode, PlaybackEdition choice) async {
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
    final tappedHost = choice.deferred ? null : EditionInfo.tappedHost(choice);
    final selection = widget.selection;
    final Object backend = selection.backend;
    if (choice.deferred && backend is VideoOptionSource) {
      _expand(backend, episode, choice);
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
    final s = context.l10n;
    // A preview returned in response to a deferred row was never displayed.
    // Even if it happens to use the resolver host it needs its own decision.
    final approved =
        tappedHost == choice.host ||
        await _review(
          context,
          choice.audioOnly ? s.bookListen : s.videoWatch,
          s.videoConsent(choice.host),
          s.play,
          currentSession,
        );
    if (!approved || !currentSession() || _busy) {
      if (mounted) _refreshIfDue();
      return;
    }
    if (!_authorized) {
      setState(() => _issue = PlaybackIssue.permission);
      return;
    }
    setState(() {
      _issue = null;
      _failedLookup = null;
      _busy = true;
    });
    PlaybackLease? lease;
    String? reveal;
    try {
      final current = await selection.backend.playVideo(
        selection.source,
        selection.book.url,
        choice,
        consent: approved,
      );
      lease = current;
      if (!mounted || !currentSession()) return;
      if (!_authorized) {
        setState(() => _issue = PlaybackIssue.permission);
        return;
      }
      final links = _episodeLinks(episode, choice);
      final player = MaterialPageRoute<String>(
        builder: (_) => VideoPlayerPage.source(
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
      for (final server in row.choices) {
        final options = _resolved[(row.key, server.id)];
        if (!server.deferred || options == null || !options.contains(choice)) {
          continue;
        }
        _resolved[(row.key, server.id)] = [
          for (final other in options)
            if (!other.deferred && other != choice) other,
          server,
        ];
        return server;
      }
      break;
    }
    return null;
  }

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
          if (_guide || single == null || single.choices.isNotEmpty)
            Text(
              _guide
                  ? s.videoGuide
                  : single == null
                  ? s.videoEpisodes
                  : _audioOnly(_episodes) ||
                        single.choices.any((item) => item.deferred)
                  ? s.videoServers
                  : s.videoQuality,
              style: theme.textTheme.titleLarge,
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

  Widget _edition(PlaybackEpisode row, PlaybackEdition item) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final title = EditionInfo.choiceTitle(s, item);
    final resolving = item.deferred && _resolving == (row.key, item.id);
    final request = _revision;
    final tile = ListTile(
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
      title: Text(title),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          EditionInfo(item, title: title),
          if (item.subtitles.isNotEmpty)
            Text(s.videoSubtitleList(item.subtitles.join(', '))),
        ],
      ),
      trailing: resolving && !_asking
          ? const SizedBox.square(
              dimension: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : item.deferred
          ? const Icon(Icons.expand_more_rounded)
          : null,
      enabled: !_busy && !resolving,
      onTap: _busy || resolving
          ? null
          : () {
              if (mounted && request == _revision) {
                unawaited(_play(row, item));
              }
            },
    );
    // Keep a resolver failure with its exact episode and server. Reuse the
    // displayed provider and host above, without echoing any error details.
    final failed = _failedLookup;
    if (failed == null ||
        failed.episodeKey != row.key ||
        failed.server != item) {
      return tile;
    }
    final reloadCatalog =
        _online &&
        !failed.reload &&
        failed.issue.playback == PlaybackIssue.expired;
    final recovery =
        _authorized && (failed.issue.canRetry || failed.reload || reloadCatalog)
        ? TextButton(
            onPressed: _busy
                ? null
                : () {
                    if (!mounted ||
                        request != _revision ||
                        failed != _failedLookup) {
                      return;
                    }
                    if (reloadCatalog) {
                      unawaited(_refresh(fromTap: true));
                    } else {
                      unawaited(_play(row, item));
                    }
                  },
            child: Text(
              reloadCatalog
                  ? s.videoLoadEpisodes
                  : failed.reload
                  ? s.videoReload
                  : s.retry,
            ),
          )
        : null;
    final wideAction = reloadCatalog || failed.reload;
    return Column(
      children: [
        tile,
        ListTile(
          leading: const Icon(Icons.info_outline_rounded),
          title: Semantics(
            liveRegion: true,
            child: Text(
              failed.issue.label(
                s,
                partial: _resolved.containsKey((row.key, item.id)),
              ),
            ),
          ),
          subtitle: wideAction && recovery != null
              ? Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: recovery,
                )
              : null,
          trailing: wideAction ? null : recovery,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final issue = _issue;
    final review = _needsLookup && issue == null;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.selection.book.title),
        actions: [
          if (issue == null && _episodes.isNotEmpty)
            IconButton(
              tooltip: s.refresh,
              onPressed: _busy || !_authorized
                  ? null
                  : () => _refresh(fromTap: true),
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
                if (!_asking && (_busy || _resolving != null))
                  const LinearProgressIndicator(),
                if (issue != null && _episodes.isNotEmpty)
                  ListTile(
                    leading: const Icon(Icons.info_outline_rounded),
                    title: Text(playbackIssueLabel(s, issue, partial: true)),
                    trailing: _authorized
                        ? TextButton(
                            onPressed: _busy
                                ? null
                                : () => _refresh(fromTap: true),
                            child: Text(s.retry),
                          )
                        : null,
                  ),
                if (_episodes.isEmpty && _loadingCatalog)
                  Expanded(child: Center(child: Text(s.loading)))
                else if (_episodes.isEmpty)
                  Expanded(
                    child: Center(
                      child: SingleChildScrollView(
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
                                _online
                                    ? s.sourcePermissionDenied
                                    : s.videoPermission,
                              PlaybackIssue.unsupported =>
                                _online
                                    ? s.sourceUnsupportedFormat
                                    : s.videoUnsupported,
                              PlaybackIssue.busy =>
                                _online ? s.safeSourceBusy : s.videoBusy,
                              PlaybackIssue.unavailable =>
                                _online
                                    ? s.safeSourceFailed
                                    : s.videoUnavailable,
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
                                    : () => _refresh(
                                        initialLoad: review,
                                        fromTap: true,
                                      ),
                                child: Text(
                                  review ? s.videoLoadEpisodes : s.retry,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  )
                else
                  Expanded(
                    child: NotificationListener<ScrollStartNotification>(
                      onNotification: (event) {
                        if (event.depth == 0 && event.dragDetails != null) {
                          FocusScope.of(context).unfocus();
                        }
                        return false;
                      },
                      child: ChapterList(
                        key: ValueKey(_revealId),
                        controller: _episodeScroll,
                        anchor: _anchor,
                        anchorPosition: 0,
                        padding: const EdgeInsets.all(Space.lg),
                        count: (_matches?.length ?? _episodes.length) + 1,
                        row: (context, index) {
                          if (index == 0) return _pickerHeader(context);
                          final original = _matches?[index - 1] ?? index - 1;
                          final row = _episodeAt(original);
                          final number = videoEpisodeNumber(
                            s,
                            row.season,
                            row.episode,
                          );
                          final title = row.title.isNotEmpty
                              ? row.title
                              : number ??
                                    (_episodes.length == 1
                                        ? widget.selection.book.title
                                        : s.videoEpisode(
                                            s.formatNumber(original + 1),
                                          ));
                          final subtitle = number != null && number != title
                              ? Text(number)
                              : null;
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
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        ?subtitle,
                                        Text(s.videoNoStream),
                                      ],
                                    ),
                                  )
                                else if (_episodes.length > 1)
                                  ExpansionTile(
                                    key: row.key == _revealedKey
                                        ? PageStorageKey((row.key, _revealId))
                                        : PageStorageKey(row.key),
                                    initiallyExpanded:
                                        row.key == _revealedKey || index == 1,
                                    shape: const Border(),
                                    title: Text(title),
                                    subtitle: subtitle,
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
