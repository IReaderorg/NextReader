import 'dart:async';

import 'package:flutter/foundation.dart' show mapEquals;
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
import 'video_redirect.dart';
import 'video_timeline.dart' show playbackTime;

part 'offline_caption_review.dart';
part 'offline_shelf_filters.dart';

enum _MediaFilter { all, video, audio, unfinished }

enum _MediaAction { play, pause, resume, subtitle, remove }

String? videoEpisodeNumber(AppStrings s, int? season, int? episode) =>
    switch ((season, episode)) {
      (final int season, final int episode) => s.videoSeasonEpisode(
        s.formatNumber(season),
        s.formatNumber(episode),
      ),
      (final int season, null) => s.videoSeason(s.formatNumber(season)),
      (null, final int episode) => s.videoEpisode(s.formatNumber(episode)),
      _ => null,
    };

/// Browsing the saved library never opens the provider. Only a selected
/// edition with a live, reviewed lease can start or resume a transfer.
class OfflineMediaPage extends StatefulWidget {
  const OfflineMediaPage({
    super.key,
    this.open,
    this.openWithPicker,
    this.current,
    this.reviewRedirect,
    this.sourceCurrent,
    this.title,
    this.episode,
    this.host,
    this.subtitleDownloads = const {},
    this.hasTimeline = false,
    this.embedded = false,
  }) : assert((open == null) != (openWithPicker == null));

  final PlaybackLease? current;
  final ReviewVideoRedirect? reviewRedirect;
  final bool Function()? sourceCurrent;
  final String? title, host;
  final OfflineEpisode? episode;
  final Map<int, String> subtitleDownloads;
  final bool hasTimeline;
  final bool embedded;
  final Future<void> Function(MediaFile, PlaybackLease)? open;
  final Future<bool> Function(
    MediaFile,
    PlaybackLease,
    bool canChoose,
    bool Function() current,
  )?
  openWithPicker;

  @override
  State<OfflineMediaPage> createState() => _OfflineMediaPageState();
}

class _OfflineMediaPageState extends State<OfflineMediaPage>
    with WidgetsBindingObserver {
  Timer? _timer;
  ModalRoute<dynamic>? _review;
  int? _captionFlow;
  bool _legacyCaptions = false;
  final _search = TextEditingController();
  final _scroll = ScrollController(keepScrollOffset: false);
  String _query = '';
  List<String> _terms = const [];
  _MediaFilter _filter = _MediaFilter.all;
  final _narrow = <_ShelfField, Object>{};
  Map<_ShelfField, List<Object>> _options = const {};
  List<int>? _matchesAt;
  Locale? _matchLocale;
  bool _continueOnly = false;
  final _continueAt = <String, int>{};
  double? _shelfOffset, _pendingOffset;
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
  final _transfers = <int, ValueNotifier<MediaFile>>{};
  Map<String, OfflineEdition> _details = const {};
  MediaFile? _matching;
  bool _saveFailed = false;
  String? _failedCaption;
  MediaFile? _previous;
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
    if (!active && _captionFlow != null) {
      _captionFlow = null;
      _dismissReview();
    }
    _visibilityChanged();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final security = SecurityScope.maybeOf(context);
    final disabled =
        security?.sealed == true ||
        ReadingScope.maybeOf(context)?.incognito != false;
    final visible = ModalRoute.isCurrentOf(context) != false;
    final changed = _onStage != visible;
    _onStage = visible;
    if (_blocked != disabled ||
        !identical(security, _security) ||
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
        widget.host != oldWidget.host ||
        widget.title != oldWidget.title) {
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
    _narrow.clear();
    _options = const {};
    _matchesAt = null;
    _continueOnly = false;
    _continueAt.clear();
    _shelfOffset = _pendingOffset = null;
    _positions.clear();
    _clearTransfers();
    _items = null;
    _details = const {};
    _matching = null;
    _saveFailed = false;
    _failedCaption = null;
    _previous = null;
    _working = _listing = false;
    _issue = null;
    _captionFlow = null;
    _legacyCaptions = false;
    _dismissReview();
    if (_visible) unawaited(_refresh());
  }

  void _dismissReview([ModalRoute<dynamic>? stale]) {
    final review = stale ?? _review;
    if (identical(_review, review)) _review = null;
    if (review != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (review.isActive) review.navigator?.removeRoute(review);
      });
    }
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
    _captionFlow = null;
    _dismissReview();
    _timer?.cancel();
    _clearTransfers();
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  bool get _visible => mounted && !_blocked && _foreground && _onStage;

  bool _active(int revision) =>
      mounted &&
      !_blocked &&
      _revision == revision &&
      _session == _security?.coverSession &&
      _security?.sealed != true;

  bool _current(int revision) =>
      _active(revision) &&
      _foreground &&
      ModalRoute.isCurrentOf(context) != false;

  Future<MediaLibrary> _library({required bool includePositions}) async {
    final downloads = mediaDownloads;
    if (downloads is EpisodeDownloads) {
      return downloads.library(includePositions: includePositions);
    }
    return (
      files: await downloads.list(includePositions: includePositions),
      details: const <String, OfflineEdition>{},
    );
  }

  void _clearTransfers() {
    for (final transfer in _transfers.values) {
      transfer.dispose();
    }
    _transfers.clear();
  }

  void _invalidateRows() {
    _matchesAt = null;
    _clearTransfers();
    final items = _items ?? const <MediaFile>[];
    // Transfer ticks omit history. Use the reviewed shelf snapshot, keyed
    // by exact file ID so different editions of one episode stay separate.
    _continueAt.clear();
    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      if (item.state == FileState.downloading) {
        _transfers[i] = ValueNotifier(item);
      }
      final at = _positions[item.id];
      if (item.state == FileState.ready &&
          item.issue == null &&
          item.id.isNotEmpty &&
          at != null &&
          at.resume > 0 &&
          at.resume < at.duration) {
        _continueAt[item.id] ??= i;
      }
    }
    if (_continueAt.isEmpty) _continueOnly = false;
    _options = _shelfOptions(items, _details);
  }

  void _restoreOffset() {
    final offset = _pendingOffset;
    if (offset == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !_visible ||
          !_scroll.hasClients ||
          _pendingOffset != offset) {
        return;
      }
      _pendingOffset = null;
      final position = _scroll.position;
      if (!position.isScrollingNotifier.value) {
        _scroll.jumpTo(
          offset
              .clamp(position.minScrollExtent, position.maxScrollExtent)
              .toDouble(),
        );
      }
    });
  }

  Future<void> _refresh({bool tick = false}) async {
    if (_listing || !_visible || _working) return;
    _timer?.cancel();
    final revision = _revision;
    _listing = true;
    try {
      final current = _previous == null ? widget.current : null;
      final includePositions = !tick && _security?.sealed == false;
      final library = await _library(includePositions: includePositions);
      final rows = _previous == null
          ? library.files
          : [
              for (final item in library.files)
                if (item.state == FileState.ready && item.id != _previous!.id)
                  item,
            ];
      if (!_active(revision) || !_visible) return;
      var id = current == null ? null : _matching?.id;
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
      final matched = id == null
          ? null
          : rows.where((row) => row.id == id).firstOrNull;
      // History belongs to the local list. The matching operation returns
      // only an edition identity and never overrides a saved position.
      final ready = {
        for (final row in rows)
          if (row.state == FileState.ready) row.id,
      };
      final completed = tick && ready.any((id) => !_positions.containsKey(id));
      if (includePositions) {
        _positions.clear();
        for (final row in rows) {
          if (row.state == FileState.ready) {
            _positions[row.id] = (
              resume: row.resumeMs,
              duration: row.durationMs,
            );
          }
        }
      } else {
        _positions.removeWhere((key, _) => !ready.contains(key));
      }
      // Pin the reviewed edition. A stalled transfer need not rebuild the
      // search bar and visible cards each second.
      final next = matched == null
          ? rows
          : [
              matched,
              for (final row in rows)
                if (row.id != matched.id) row,
            ];
      if (!tick ||
          _matching?.id != matched?.id ||
          _issue != issue ||
          !mapEquals(library.details, _details) ||
          !_sameShelfRows(_items, next)) {
        setState(() {
          _items = List.of(next, growable: false);
          _details = library.details;
          _matching = matched;
          _issue = issue;
          _invalidateRows();
        });
        _restoreOffset();
      } else {
        // Keep the reviewed ready rows, including positions omitted on ticks.
        // The indices are stable even when search hides a running transfer.
        _transfers.forEach((index, transfer) {
          final row = next[index];
          if (row.received == transfer.value.received) return;
          _items![index] = row;
          if (_matching?.id == row.id) _matching = row;
          transfer.value = row;
        });
      }
      if (completed && _security?.sealed == false) {
        _timer = Timer(Duration.zero, _refresh);
      } else {
        _pollTransfers();
      }
    } catch (error) {
      if (_active(revision) && _visible) {
        setState(
          () => _issue = error is OfflineMediaError
              ? error.issue
              : FileIssue.storage,
        );
      }
    } finally {
      if (_active(revision)) _listing = false;
    }
  }

  void _pollTransfers() {
    if (_items?.any((row) => row.state == FileState.downloading) == true) {
      _timer?.cancel();
      _timer = Timer(const Duration(seconds: 1), () => _refresh(tick: true));
    }
  }

  Future<void> _act(
    Future<void> Function(int) action, {
    bool refresh = true,
  }) async {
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
      if (mounted && _current(revision)) {
        final issue = error is OfflineMediaError
            ? error.issue
            : FileIssue.storage;
        notify(context, _error(context.l10n, issue));
      }
    } finally {
      if (_active(revision)) {
        _review = null;
        _captionFlow = null;
        setState(() => _working = false);
        if (refresh) unawaited(_refresh());
      }
    }
  }

  bool get _eligible =>
      _previous == null &&
      widget.current?.closing == false &&
      widget.sourceCurrent?.call() != false &&
      widget.host?.trim().isNotEmpty == true &&
      widget.title?.trim().isNotEmpty == true &&
      _issue == null &&
      _items != null;

  bool _selected(MediaFile item) => _eligible && item.id == _matching?.id;

  bool _canRetry(MediaFile item) => switch (item.issue) {
    FileIssue.changed || FileIssue.unsupported || FileIssue.permission => false,
    _ => true,
  };

  bool _resumable(MediaFile file, {bool redirected = false}) =>
      _selected(file) &&
      (_canRetry(file) ||
          redirected &&
              file == _matching &&
              file.issue == FileIssue.permission) &&
      (file.state == FileState.paused || file.state == FileState.failed);

  bool _captionEligible(MediaFile item) =>
      _selected(item) &&
      (item.state == FileState.downloading || item.state == FileState.ready) &&
      widget.subtitleDownloads.isNotEmpty;

  bool _hasSavedTracks(MediaFile item) =>
      item.subtitle != null &&
      !_legacyCaptions &&
      mediaDownloads is CaptionDownloads;

  bool _captionAction(MediaFile item) =>
      _hasSavedTracks(item) || _captionEligible(item);

  bool get _canReview =>
      _eligible &&
      widget.reviewRedirect != null &&
      (_saveFailed ||
          _failedCaption != null && _failedCaption == _matching?.id ||
          _mayRedirect(_matching?.issue) &&
              (_matching?.state == FileState.failed ||
                  _matching?.state == FileState.paused));

  Future<void> _reviewRedirect() => _act((revision) async {
    final review = widget.reviewRedirect;
    final file = _matching;
    final lease = widget.current;
    bool current() =>
        _current(revision) &&
        _canReview &&
        identical(lease, widget.current) &&
        file == _matching;
    if (review == null || !current()) return;
    final approved = await review(context, current);
    if (!mounted || !approved || !current()) return;
    // Retry the same operation through its original confirmation. A redirect
    // never authorizes saving a file or replacing a subtitle by itself.
    if (file != null && file.id == _failedCaption && _captionEligible(file)) {
      _captionFlow = revision;
      await _reviewSubtitle(file, revision);
    } else if (file == null || _resumable(file, redirected: true)) {
      await _confirmSave(revision, file, redirected: true);
    } else {
      notify(context, context.l10n.videoRedirectRetry);
    }
  });

  Future<void> _save([MediaFile? resume]) =>
      _act((revision) => _confirmSave(revision, resume));

  Future<void> _confirmSave(
    int revision,
    MediaFile? resume, {
    bool redirected = false,
  }) async {
    final lease = widget.current;
    final title = widget.title;
    final episode = widget.episode;
    final host = widget.host;
    final timeline = widget.hasTimeline;
    if (!_eligible ||
        lease == null ||
        title == null ||
        host == null ||
        (resume == null
            ? _matching != null
            : !_resumable(resume, redirected: redirected))) {
      return;
    }
    bool unchanged() =>
        _current(revision) &&
        widget.sourceCurrent?.call() != false &&
        identical(widget.current, lease) &&
        !lease.closing &&
        widget.host == host &&
        widget.title == title &&
        widget.episode == episode &&
        widget.hasTimeline == timeline &&
        _matching?.id == resume?.id;
    if (!unchanged()) return;
    _saveFailed = false;
    final downloads = mediaDownloads;
    // Resuming must retain the original edition and file identity.
    try {
      if (resume == null &&
          episode != null &&
          episode.workTitle.trim().isNotEmpty &&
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
    } on OfflineMediaError catch (error) {
      if (unchanged()) _saveFailed = _mayRedirect(error.issue);
      rethrow;
    }
  }

  bool _mayRedirect(FileIssue? issue) =>
      issue == FileIssue.permission ||
      issue == FileIssue.network ||
      issue == FileIssue.unavailable;

  Future<void> _saveSubtitle(MediaFile item) => _act((revision) async {
    if (!_captionAction(item)) return;
    _captionFlow = revision;
    try {
      await _reviewSubtitle(item, revision);
    } on OfflineMediaError catch (error) {
      if (!mounted || _captionFlow != revision || !_current(revision)) return;
      final s = context.l10n;
      notify(context, switch (error.issue) {
        FileIssue.changed => s.offlineTrackChanged,
        FileIssue.unsupported => s.offlineCaptionFailed,
        _ => _error(s, error.issue),
      });
    }
  });

  Future<void> _reviewSubtitle(MediaFile item, int revision) async {
    final lease = widget.current;
    final host = widget.host;
    final options = Map<int, String>.of(widget.subtitleDownloads);
    final downloads = mediaDownloads;
    final tracks = !_legacyCaptions && downloads is CaptionDownloads
        ? downloads
        : null;
    bool local() =>
        _captionFlow == revision &&
        _current(revision) &&
        _items?.contains(item) == true;
    bool provider() =>
        lease != null &&
        !lease.closing &&
        identical(widget.current, lease) &&
        host != null &&
        widget.host == host &&
        _captionEligible(item) &&
        mapEquals(options, widget.subtitleDownloads);
    void observe(ModalRoute<dynamic> route) {
      if (_captionFlow == revision && _active(revision) && _foreground) {
        _review = route;
      } else {
        _dismissReview(route);
      }
    }

    // Only the selected file is inspected. A local review needs no remote
    // ticket and remains usable if the provider is unavailable.
    final saved = await tracks?.captionList(item.id);
    if (!mounted || !local()) return;
    if (tracks != null && saved == null) _legacyCaptions = true;
    int? replace;
    if (saved != null && tracks != null) {
      final languages = saved.languages;
      if (saved.revision.isEmpty ||
          languages.length > _maxSavedTracks ||
          languages.firstOrNull != item.subtitle) {
        notify(context, context.l10n.offlineTrackChanged);
        return;
      }
      if (languages.isNotEmpty) {
        final choice = await _reviewSavedTracks(
          context,
          media: _identity(context.l10n, item),
          languages: languages,
          canSave: provider(),
          onRoute: observe,
        );
        if (choice == null || !mounted || !local()) return;
        replace = choice.index;
        if (choice.remove && replace != null) {
          final s = context.l10n;
          final label = _trackLabel(s, replace, languages[replace]);
          final approved = await confirmReaderAction(
            context,
            s.offlineTrackRemove,
            s.offlineTrackRemoveConsent(label, _identity(s, item)),
            action: s.remove,
            onRoute: observe,
          );
          if (!approved || !local()) return;
          await tracks.removeCaption(
            id: item.id,
            index: replace,
            revision: saved.revision,
            approved: local,
          );
          if (mounted && local()) {
            notify(context, context.l10n.offlineTrackRemoved(label));
          }
          return;
        }
      }
    }
    if (!mounted || !local()) return;
    if (lease == null || host == null || !provider()) {
      notify(
        context,
        _legacyCaptions
            ? context.l10n.offlineTrackLegacy
            : context.l10n.offlineTrackChanged,
      );
      return;
    }
    final previous = saved == null
        ? item.subtitle
        : replace == null
        ? null
        : _trackLabel(context.l10n, replace, saved.languages[replace]);
    final selection = options.length == 1
        ? options.entries.single
        : await _chooseProviderTrack(
            context,
            options: options.entries.toList(growable: false),
            replacing: previous != null,
            onRoute: observe,
          );
    if (selection == null || !mounted || !local()) return;
    bool unchanged() => local() && provider();
    if (!unchanged()) {
      notify(context, context.l10n.offlineTrackChanged);
      return;
    }
    _failedCaption = null;
    try {
      final int slot;
      if (saved != null && tracks != null) {
        slot = replace ?? saved.languages.length;
        final updated = await tracks.saveCaption(
          current: lease,
          id: item.id,
          index: selection.key,
          language: selection.value,
          revision: saved.revision,
          replace: replace,
          approved: unchanged,
        );
        if (slot >= updated.languages.length ||
            updated.languages[slot] != selection.value) {
          if (mounted && unchanged()) {
            notify(context, context.l10n.offlineTrackChanged);
          }
          return;
        }
      } else {
        slot = 0;
        final file = await downloads.saveSubtitle(
          current: lease,
          id: item.id,
          index: selection.key,
          language: selection.value,
          approved: unchanged,
        );
        if (file.subtitle != selection.value) return;
      }
      if (mounted && unchanged()) {
        final strings = context.l10n;
        notify(
          context,
          strings.offlineCaptionSaved(
            _trackLabel(strings, slot, selection.value),
          ),
        );
      }
    } on OfflineMediaError catch (error) {
      if (unchanged() && _mayRedirect(error.issue)) _failedCaption = item.id;
      if (error.issue != FileIssue.network &&
          error.issue != FileIssue.storage &&
          error.issue != FileIssue.unavailable) {
        rethrow;
      }
      if (mounted && unchanged()) {
        notify(context, context.l10n.offlineCaptionFailed);
      }
    }
  }

  Future<void> _clearPositions() => _act((revision) async {
    final s = context.l10n;
    final approved = await confirmReaderAction(
      context,
      s.videoHistoryClear,
      s.videoHistoryExplain,
      action: s.remove,
      onRoute: (route) => _review = route,
    );
    if (!approved || !_current(revision)) return;
    try {
      await videoHistory.clear(approved: () => _current(revision));
      if (_active(revision)) {
        _positions.clear();
        _invalidateRows();
      }
      if (mounted && _current(revision)) notify(context, s.videoHistoryCleared);
    } on PlaybackFailure {
      if (mounted && _current(revision)) notify(context, s.videoHistoryIssue);
    }
  });

  void _picker(MediaFile? previous) {
    final offset =
        _pendingOffset ?? (_scroll.hasClients ? _scroll.offset : 0.0);
    if (_previous == null) _shelfOffset = offset;
    _pendingOffset = previous == null ? _shelfOffset ?? offset : offset;
    if (previous == null) _shelfOffset = null;
    setState(() {
      _previous = previous;
      _clearTransfers();
      _items = null;
      _continueAt.clear();
      _matchesAt = null;
      _matching = null;
      _issue = null;
    });
  }

  void _closePicker() {
    _revision++;
    _listing = _working = false;
    _picker(null);
    unawaited(_refresh());
  }

  Future<void> _play(MediaFile item) => _act((revision) async {
    if (item.state != FileState.ready || _items?.contains(item) != true) return;
    final previous = _previous;
    var files = _items!;
    if (previous != null) {
      // Re-read the local row after review. Optional edition fields are
      // display clues only. Never substitute a similar title or episode.
      final library = await _library(includePositions: false);
      if (!mounted || !_current(revision)) return;
      files = library.files;
      final file = files.where((row) => row.id == item.id).firstOrNull;
      if (file == null ||
          file.id == previous.id ||
          file.state != FileState.ready ||
          file.title != item.title ||
          file.quality != item.quality ||
          file.format != item.format ||
          file.audioOnly != item.audioOnly ||
          file.received != item.received ||
          file.subtitle != item.subtitle ||
          file.hasTimeline != item.hasTimeline ||
          file.issue != item.issue ||
          library.details[item.id] != _details[item.id]) {
        notify(context, context.l10n.videoOfflineChanged);
        return;
      }
    }
    final canChoose = files.any(
      (row) => row.id != item.id && row.state == FileState.ready,
    );
    final lease = await mediaDownloads.play(item.id);
    var choose = false;
    try {
      if (!_current(revision) || lease.closing) return;
      final open = widget.openWithPicker;
      if (open != null) {
        choose = await open(item, lease, canChoose, () => _current(revision));
      } else {
        await widget.open!(item, lease);
      }
    } finally {
      await lease.close();
    }
    if (_current(revision) && (choose || previous != null)) {
      _picker(choose ? item : null);
    }
  });

  Future<void> _remove(MediaFile item) => _act((revision) async {
    final s = context.l10n;
    final approved = await confirmReaderAction(
      context,
      s.remove,
      s.videoOfflineRemove(_identity(s, item)),
      action: s.remove,
      onRoute: (route) => _review = route,
    );
    if (!approved || !_current(revision)) return;
    await mediaDownloads.remove(item.id);
    if (_active(revision)) {
      _positions.remove(item.id);
      if (_details.containsKey(item.id)) {
        _details = Map.of(_details)..remove(item.id);
      }
      _items = _items
          ?.where((row) => row.id != item.id)
          .toList(growable: false);
      _invalidateRows();
      if (_matching?.id == item.id) _matching = null;
      if (_items?.isEmpty == true) {
        _search.clear();
        _query = '';
        _terms = const [];
        _searching = false;
        _filter = _MediaFilter.all;
        _narrow.clear();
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
      if (resolution != null &&
          !quality.toLowerCase().contains('${resolution}p'))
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
    FileIssue.duplicateCaption => s.offlineTrackDuplicate,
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
    FileState.failed ||
    FileState.paused => _resumable(item) ? _MediaAction.resume : null,
  };

  Future<void> _perform(MediaFile item, _MediaAction action) =>
      switch (action) {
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

  (IconData, String) _control(
    AppStrings s,
    MediaFile item,
    _MediaAction action,
  ) => switch (action) {
    _MediaAction.play => (Icons.play_arrow_rounded, _playLabel(s, item)),
    _MediaAction.pause => (Icons.pause_rounded, s.pause),
    _MediaAction.resume =>
      item.state == FileState.failed
          ? (Icons.refresh_rounded, s.retry)
          : (Icons.download_rounded, s.resume),
    _MediaAction.subtitle => (
      Icons.subtitles_outlined,
      _hasSavedTracks(item)
          ? s.offlineTrackManage
          : item.subtitle == null
          ? s.offlineCaptionDownload
          : s.offlineCaptionReplace,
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
      return item.state == FileState.downloading
          ? const LoadingBar()
          : const SizedBox.shrink();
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
    final unfinished =
        item.state == FileState.paused || item.state == FileState.failed;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_selected(item))
          Text(
            s.offlineCurrentSelection,
            style: Theme.of(context).textTheme.labelLarge
                ?.copyWith(color: Theme.of(context).colorScheme.primary),
          ),
        if (episode != null) MetadataLabel(episode, maxLines: details ? 6 : 2),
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
          MetadataLabel(
            [
              type,
              ...parts,
              if (item.format.isNotEmpty) item.format,
            ].join(' · '),
            maxLines: 2,
          ),
        Text(
          [
            _status(s, item),
            if (!ready && item.total > 0)
              s.readerProgressPercent(
                (item.received * 100 ~/ item.total).clamp(0, 100),
              ),
            if (ready && (position?.duration ?? 0) > 0)
              playbackTime(s, position!.duration),
          ].join(' · '),
        ),
        if (details) Text(_size(s, item)),
        if (ready && (position?.resume ?? 0) > 0) Text(_playLabel(s, item)),
        if (item.hasTimeline) Text(s.offlineCaptionTimeline),
        if (item.subtitle case final language?)
          Text(s.videoSubtitleList(language)),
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
                      if (_previous == null && _captionAction(item))
                        _MediaAction.subtitle,
                      if (_previous == null) _MediaAction.remove,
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

  Widget _shelfRow(MediaFile item, int index) {
    final transfer = _transfers[index];
    if (transfer == null) return _item(item);
    return ValueListenableBuilder<MediaFile>(
      valueListenable: transfer,
      builder: (_, current, _) => _item(current, transfer: transfer),
    );
  }

  Widget _item(MediaFile item, {ValueNotifier<MediaFile>? transfer}) {
    // A tap can arrive after the poll but before the next frame.
    void run(void Function(MediaFile) action) {
      if (transfer != null && !_transfers.containsValue(transfer)) return;
      final current = transfer?.value ?? item;
      if (_items?.contains(current) == true) action(current);
    }

    final s = context.l10n;
    if (_previous != null) {
      return ListTile(
        key: ValueKey(item.id),
        contentPadding: EdgeInsets.zero,
        title: Text(item.title),
        subtitle: _metadata(s, item),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: _working ? null : () => _inspect(item),
      );
    }
    final primary = _primary(item);
    final button = primary == null ? null : _control(s, item, primary);
    final caption = _captionAction(item)
        ? _control(s, item, _MediaAction.subtitle)
        : null;
    return Card.filled(
      key: ValueKey(item.id),
      margin: const EdgeInsets.only(bottom: Space.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListTile(
            contentPadding: const EdgeInsetsDirectional.fromSTEB(
              Space.md,
              Space.sm,
              Space.xs,
              Space.sm,
            ),
            leading: button == null || primary == null
                ? Icon(
                    item.audioOnly
                        ? Icons.headphones_rounded
                        : Icons.movie_outlined,
                  )
                : IconButton.filledTonal(
                    tooltip: button.$2,
                    icon: Icon(button.$1),
                    onPressed: _working
                        ? null
                        : () => run((row) => _perform(row, primary)),
                  ),
            title: MetadataLabel(item.title, maxLines: 3),
            subtitle: _metadata(s, item),
            onTap: _working
                ? null
                : item.state == FileState.ready
                ? () => _play(item)
                : () => run(_inspect),
            trailing: IconButton(
              tooltip: s.moreOptions,
              icon: const Icon(Icons.more_vert),
              onPressed: _working ? null : () => run(_inspect),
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
                  onPressed: _working ? null : () => run(_saveSubtitle),
                ),
              ),
            ),
        ],
      ),
    );
  }

  void _filterBy(
    _MediaFilter filter,
    String query, {
    bool changed = false,
    bool? continueOnly,
  }) {
    final text = query.trim().toLowerCase();
    final continuing =
        filter != _MediaFilter.unfinished &&
        (continueOnly ?? _continueOnly) &&
        _continueAt.isNotEmpty;
    if (!changed &&
        _filter == filter &&
        _query == text &&
        _continueOnly == continuing) {
      return;
    }
    _matchesAt = null;
    _shelfOffset = _pendingOffset = null;
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() {
      _query = text;
      _terms = text.isEmpty ? const [] : text.split(RegExp(r'\s+'));
      _filter = filter;
      _continueOnly = continuing;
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
      _MediaFilter.unfinished => item.state != FileState.ready,
    };
    if (!included) return false;
    final edition = _details[item.id];
    for (final entry in _narrow.entries) {
      if (entry.key.value(edition) != entry.value) return false;
    }
    if (_terms.isEmpty) return true;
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

  void _setField(_ShelfField field, Object? value) {
    if (value == null) {
      _narrow.remove(field);
    } else {
      _narrow[field] = value;
    }
    _filterBy(_filter, _query, changed: true);
  }

  Future<void> _pickField(_ShelfField field) async {
    final options = _options[field];
    if (options == null) {
      _setField(field, null);
      return;
    }
    final interrupted = _listing;
    int? issued;
    await _act((revision) async {
      issued = revision;
      final choice = await sheet<int>(
        context,
        _ShelfFieldPicker(field, options, _narrow[field], (route) {
          if (route == null || !route.isCurrent) return;
          if (_working && _active(revision)) {
            _review = route;
          } else {
            _dismissReview(route);
          }
        }),
      );
      if (choice == null ||
          !_current(revision) ||
          !identical(options, _options[field]) ||
          choice < -1 ||
          choice >= options.length) {
        return;
      }
      _setField(field, choice == -1 ? null : options[choice]);
    }, refresh: interrupted);
    if (!interrupted && issued == _revision && _current(_revision)) {
      _pollTransfers();
    }
  }

  Widget _fieldChip(AppStrings s, _ShelfField field) {
    final value = _narrow[field];
    final name = field.label(s);
    final label = value == null
        ? name
        : field == _ShelfField.season
        ? field.display(s, value)
        : s.readerOptionValue(name, field.display(s, value));
    return InputChip(
      label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
      tooltip: label,
      selected: value != null,
      onPressed: _working ? null : () => _pickField(field),
      onDeleted: value == null || _working
          ? null
          : () => _setField(field, null),
      deleteButtonTooltipMessage: s.clear,
    );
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
            trailing:
                issue == FileIssue.expired && widget.current?.closing == true
                ? null
                : TextButton(
                    onPressed: _working ? null : _refresh,
                    child: Text(s.retry),
                  ),
          ),
        if (_canReview)
          TextButton.icon(
            icon: const Icon(Icons.open_in_new_rounded),
            label: Text(s.videoRedirectReview),
            onPressed: _working ? null : _reviewRedirect,
          ),
        if (_previous case final previous?) ...[
          Text(
            s.listeningLastPlayed,
            style: Theme.of(context).textTheme.labelLarge,
          ),
          MetadataLabel(_identity(s, previous), maxLines: 5),
          if (rows?.isEmpty == true && _issue == null)
            EmptyPanel(
              title: s.listeningChooseSaved,
              message: s.listeningNoOtherSaved,
              icon: Icons.video_library_outlined,
              action: TextButton(onPressed: _closePicker, child: Text(s.back)),
            ),
          const SizedBox(height: Space.md),
        ] else if (_eligible && _matching == null) ...[
          MetadataLabel(
            widget.title!,
            maxLines: 3,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          if (_episodeContext(s, widget.title!, widget.episode)
              case final info?)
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
        if ((rows?.length ?? 0) > 1 ||
            _filter != _MediaFilter.all ||
            _continueOnly ||
            _narrow.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: Space.md),
            child: Wrap(
              spacing: Space.sm,
              runSpacing: Space.xs,
              children: [
                for (final option in _MediaFilter.values)
                  if (_previous == null || option != _MediaFilter.unfinished)
                    ChoiceChip(
                      key: ValueKey(option),
                      label: Text(switch (option) {
                        _MediaFilter.all => s.all,
                        _MediaFilter.video => s.offlineMediaVideo,
                        _MediaFilter.audio => s.offlineMediaAudio,
                        _MediaFilter.unfinished => s.offlineMediaUnfinished,
                      }),
                      selected:
                          _filter == option &&
                          (option != _MediaFilter.all || !_continueOnly),
                      onSelected: (_) => _filterBy(
                        option,
                        _query,
                        continueOnly: option == _MediaFilter.all ? false : null,
                      ),
                    ),
                if (_continueAt.isNotEmpty)
                  FilterChip(
                    label: Text(s.continueAction),
                    selected: _continueOnly,
                    onSelected: (selected) => _filterBy(
                      _filter == _MediaFilter.unfinished
                          ? _MediaFilter.all
                          : _filter,
                      _query,
                      continueOnly: selected,
                    ),
                  ),
                for (final field in _ShelfField.values)
                  if (_options.containsKey(field) || _narrow.containsKey(field))
                    _fieldChip(s, field),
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
                _narrow.clear();
                _filterBy(
                  _MediaFilter.all,
                  '',
                  changed: true,
                  continueOnly: false,
                );
              },
              child: Text(
                _narrow.isEmpty && _filter == _MediaFilter.all && !_continueOnly
                    ? s.clearSearch
                    : s.clearFilters,
              ),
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
    if (_matchLocale != s.locale) {
      _matchLocale = s.locale;
      _matchesAt = null;
    }
    final rows = _matchesAt ??= [
      if (items != null)
        for (var i = 0; i < items.length; i++)
          if ((!_continueOnly || _continueAt[items[i].id] == i) &&
              _matches(s, items[i]))
            i,
    ];
    return PopScope<void>(
      canPop: !_searching && _previous == null,
      onPopInvokedWithResult: (popped, _) {
        if (popped) return;
        if (_previous != null) {
          _closePicker();
        } else if (_searching) {
          _closeSearch();
        }
      },
      child: Scaffold(
        body: SafeArea(
          top: !widget.embedded,
          child: Column(
            children: [
              if (!widget.embedded || _searching || _previous != null)
                HomeToolbar(
                  _previous == null ? s.videoOffline : s.listeningChooseSaved,
                  leading: !widget.embedded && Navigator.canPop(context)
                      ? const BackButton()
                      : null,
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
                    if (!_blocked &&
                        _previous == null &&
                        widget.current == null)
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
                )
              else if (!_blocked)
                Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 720),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(
                        Space.lg,
                        Space.xs,
                        Space.sm,
                        0,
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          if (items?.isNotEmpty == true)
                            IconButton(
                              tooltip: s.offlineMediaSearch,
                              onPressed: () =>
                                  setState(() => _searching = true),
                              icon: const Icon(Icons.search_rounded),
                            ),
                          if (widget.current == null)
                            IconButton(
                              tooltip: s.videoHistoryClear,
                              icon: const Icon(Icons.manage_history_rounded),
                              onPressed: _working ? null : _clearPositions,
                            ),
                          IconButton(
                            tooltip: s.refresh,
                            onPressed: _working ? null : _refresh,
                            icon: const Icon(Icons.refresh_rounded),
                          ),
                        ],
                      ),
                    ),
                  ),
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
                              keyboardDismissBehavior:
                                  ScrollViewKeyboardDismissBehavior.onDrag,
                              padding: const EdgeInsets.all(Space.lg),
                              itemCount: 1 + rows.length,
                              itemBuilder: (_, index) {
                                if (index == 0) {
                                  return _header(s, items, rows.isEmpty);
                                }
                                final slot = rows[index - 1];
                                return _shelfRow(items![slot], slot);
                              },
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
