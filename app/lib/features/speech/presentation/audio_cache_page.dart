import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart' show ReadingPreferences;
import '../../platform/platform_services.dart';
import '../../security/security_controller.dart';
import '../../translation/translation.dart' show readingRulesChanged;
import '../domain/listening_book.dart';
import '../domain/speech.dart';
import '../domain/speech_server.dart';
import '../speech_services.dart';
import 'speech_messages.dart';

Future<SpeechServer?> showAudioCache(
  BuildContext context, {
  Narration? chapter,
  SpeechServer? server,
  ListeningBook? book,
  bool Function()? current,
  Listenable? invalidated,
  bool readOnly = false,
}) => Navigator.of(context).push<SpeechServer>(
  MaterialPageRoute(
    builder: (_) =>
        _CachePage(chapter, server, book, current, invalidated, readOnly),
  ),
);

class _CachePage extends StatefulWidget {
  const _CachePage(
    this.chapter,
    this.server,
    this.book,
    this.current,
    this.invalidated,
    this.readOnly,
  );
  final Narration? chapter;
  final SpeechServer? server;
  final ListeningBook? book;
  final bool Function()? current;
  final Listenable? invalidated;
  final bool readOnly;

  @override
  State<_CachePage> createState() => _CachePageState();
}

enum _CacheAction { refresh, filter, download, upcoming, remove, clear }

typedef _Preview = ({
  String title,
  bool available,
  ChapterAudioCoverage? coverage,
  SpeechIssue? issue,
});

class _CachePageState extends State<_CachePage> with WidgetsBindingObserver {
  final _cache = createSpeechCache();
  final _progress = ValueNotifier<(int, int)>((0, 0));
  ChapterAudioCoverage? _coverage;
  // Only an unfiltered review may have a legacy size-only result.
  int? _bytes;
  AudioInventory? _inventory;
  int? _minimumDays;
  bool _ageUnsupported = false, _filtering = false;
  bool _inventorySupported = false;
  bool _busy = false, _downloading = false, _revoked = false;
  bool _cancelling = false, _retryDownload = false;
  SpeechDownloadControl? _transferControl;
  bool Function(bool)? _setPaused;
  SpeechIssue? _issue;
  SecurityController? _security;
  ReadingPreferences? _settings;
  ModalRoute<dynamic>? _route;
  DialogRoute<bool>? _review;
  int? _session;
  int _generation = 0;
  bool _foreground = true, _visible = false, _private = false;
  bool _expanded = false, _retryUpcoming = false;
  int _page = 0;
  bool _paging = false;
  bool _inspected = false, _transferFinished = false;
  final _selected = <int>{};
  Map<int, _Preview> _upcoming = {};
  int? _activeChapter;

  String? get _origin {
    final uri = Uri.tryParse(widget.server?.address ?? '');
    if (uri == null ||
        !{'https', 'http'}.contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      return null;
    }
    return uri.origin;
  }

  bool get _editable =>
      !widget.readOnly && !_revoked && widget.current?.call() != false;

  bool get _eligible =>
      !_revoked &&
      !_private &&
      widget.book?.remember != false &&
      widget.chapter?.remember == true &&
      widget.chapter!.text.isNotEmpty &&
      widget.server != null &&
      speechServersSupported;

  ChapterSpeechCache? get _chapterCache => switch (_cache) {
    final ChapterSpeechCache cache when _eligible => cache,
    _ => null,
  };

  AgedAudioInventory? get _aged => switch (_cache) {
    final AgedAudioInventory owner => owner,
    _ => null,
  };

  bool get _canClear {
    if (!_editable || _busy || _review != null) return false;
    if (_minimumDays != null &&
        (_private || _aged == null || _ageUnsupported)) {
      return false;
    }
    if (_inventory case final current?) {
      return current.clips > 0 &&
          current.bytes >= 0 &&
          current.revision.isNotEmpty;
    }
    return _minimumDays == null && !_inventorySupported && (_bytes ?? 0) > 0;
  }

  bool get _canDownload =>
      _eligible && _editable && (_cache is! ReviewedSpeechCache || _inspected);

  ({int start, int end})? _range(int page) {
    final anchor = widget.chapter;
    return anchor == null ? null : widget.book?.cacheRange(anchor, page);
  }

  bool get _canBrowse =>
      _editable &&
      _chapterCache != null &&
      _range(_page) != null &&
      _origin != null &&
      widget.current?.call() == true;

  void _resetGroup() {
    _page = 0;
    _expanded = _retryUpcoming = false;
    _selected.clear();
    _upcoming = {};
  }

  bool _current(int generation) =>
      mounted &&
      !_revoked &&
      _generation == generation &&
      _visible &&
      _route?.isCurrent == true &&
      _security?.sealed != true &&
      _security?.coverSession == _session &&
      (_settings?.incognito == true) == _private;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.invalidated?.addListener(_revoke);
    readingRulesChanged.addListener(_revoke);
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
  }

  void _revoke() {
    if (!mounted || _revoked || widget.chapter == null) return;
    // A rules change can invalidate the prepared text without changing the
    // player's chapter ID. Only the player can supply a fresh narration.
    _revoked = true;
    _sync(reset: true);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final security = SecurityScope.maybeOf(context);
    final settings = ReadingScope.maybeOf(context);
    final route = ModalRoute.of(context);
    final changed =
        !identical(security, _security) ||
        !identical(settings, _settings) ||
        !identical(route, _route);
    if (changed) {
      _security?.removeListener(_sync);
      _settings?.removeListener(_sync);
      _security = security;
      _settings = settings;
      _route = route;
      _security?.addListener(_sync);
      _settings?.addListener(_sync);
    }
    _sync(reset: changed);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _sync();
  }

  void _sync({bool reset = false}) {
    final session = _security?.coverSession;
    final incognito = _settings?.incognito == true;
    final allowed = _foreground && _security?.sealed != true;
    // Pushing our own consent dialog covers this route without changing
    // the reviewed selection. A privacy transition always revokes it.
    final visible = allowed && (_route?.isCurrent == true || _review != null);
    if (!reset &&
        _visible == visible &&
        incognito == _private &&
        session == _session) {
      return;
    }
    _invalidate();
    setState(() {
      _visible = allowed && _route?.isCurrent == true;
      _session = session;
      _private = incognito;
      _bytes = null;
      _inventory = null;
      _ageUnsupported = false;
      _filtering = false;
      _coverage = null;
      _inspected = false;
      _transferFinished = false;
      _resetGroup();
      _paging = false;
      _activeChapter = null;
      _busy = _downloading = _retryDownload = false;
      _issue = null;
    });
    if (_visible) unawaited(_run());
  }

  void _invalidate() {
    _generation++;
    if (_downloading) unawaited(operationNotifications.clear('audio_cache'));
    _transferControl?.cancel();
    _transferControl = null;
    _setPaused = null;
    _cache.cancel();
    final review = _review;
    _review = null;
    if (review != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (review.isActive) review.navigator?.removeRoute(review);
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.invalidated?.removeListener(_revoke);
    readingRulesChanged.removeListener(_revoke);
    _security?.removeListener(_sync);
    _settings?.removeListener(_sync);
    _invalidate();
    _progress.dispose();
    super.dispose();
  }

  String _status(AppStrings s, ChapterAudioCoverage coverage) =>
      s.listeningChapterCoverage(
        coverage.available,
        coverage.clips,
        (coverage.bytes / 1024).ceil(),
      );

  List<Widget> _voice(AppStrings s, SpeechServer server) => [
    Text(widget.chapter!.translated ? s.speechTranslated : s.speechOriginal),
    Text(server.kind.label(s)),
    SelectableText(
      _origin ?? s.speechEndpoint,
      textDirection: TextDirection.ltr,
    ),
    if (server.kind == ServerKind.gradio)
      Text(s.readerOptionValue(s.apiName, server.apiName))
    else ...[
      Text(
        s.readerOptionValue(
          s.voice,
          server.speaker.isEmpty ? s.systemDefault : server.speaker,
        ),
      ),
      if (server.kind == ServerKind.openai) ...[
        if (server.model.isNotEmpty) Text(server.model),
        Text(s.readerOptionValue(s.speechSpeedLabel, server.speed.toString())),
      ],
      if (server.language.isNotEmpty)
        Text(s.readerOptionValue(s.language, server.language)),
    ],
  ];

  Future<bool> _confirm(
    _CacheAction action,
    ChapterAudioCoverage? reviewed,
    List<int> selection,
  ) async {
    final s = context.l10n;
    final server = widget.server;
    final clear = action == _CacheAction.clear;
    final batch = action == _CacheAction.upcoming;
    final download = action == _CacheAction.download || batch;
    final rows = _upcoming;
    final range = batch ? _range(_page) : null;
    final totalBytes = _bytes;
    final snapshot = _inventory;
    final days = _minimumDays;
    final dialog = DialogRoute<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(
          clear
              ? (days == null ? s.listeningClear : s.speechAgeRemove(days))
              : batch
              ? s.listeningUpcoming
              : download
              ? s.listeningDownload
              : s.listeningRemoveChapter,
        ),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (clear) ...[
              Text(
                s.listeningCacheScope,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              if (days != null) Text(s.speechAgeBasis),
              Text(_scopeSize(s, days, snapshot, totalBytes)),
              const SizedBox(height: Space.sm),
              Text(days == null ? s.listeningClearHint : s.speechAgeKeep),
            ] else if (server != null) ...[
              if (batch) ...[
                Text(
                  widget.book!.book.title,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                if (range != null)
                  Text(s.listeningUpcomingRange(range.start + 1, range.end)),
                Text(s.listeningCacheSelected(selection.length)),
                for (final index in selection) ...[
                  const SizedBox(height: Space.sm),
                  Text(_chapterLabel(s, index, rows[index]!.title)),
                  Text(_status(s, rows[index]!.coverage!)),
                ],
              ] else ...[
                Text(widget.chapter!.title),
                if (reviewed != null) Text(_status(s, reviewed)),
              ],
              const SizedBox(height: Space.md),
              Text(
                batch
                    ? s.listeningUpcomingConsent
                    : download
                    ? s.listeningConsent
                    : s.listeningRemoveChapterHint,
              ),
              if (download &&
                  server.kind == ServerKind.openai &&
                  server.address.startsWith('https://'))
                Text(s.listeningKeyUse),
              const SizedBox(height: Space.md),
              ..._voice(s, server),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(s.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(download ? s.download : s.remove),
          ),
        ],
      ),
    );
    _review = dialog;
    try {
      return await Navigator.of(context, rootNavigator: true).push(dialog) ??
          false;
    } finally {
      if (identical(_review, dialog)) _review = null;
    }
  }

  // Keep only local coverage, approval and labels between preview and consent.
  Future<Narration?> _candidate(
    int page,
    int index,
    bool Function() current,
  ) async {
    final anchor = widget.chapter!;
    final book = widget.book!;
    if (!current() || index < 0 || index >= book.chapterCount) return null;
    final candidate = await book.cacheCandidate(
      anchor,
      index,
      page: page,
      current: current,
    );
    if (!current() ||
        candidate == null ||
        !candidate.remember ||
        candidate.bookId != anchor.bookId ||
        candidate.chapterIndex != index ||
        candidate.translated != anchor.translated ||
        candidate.text.isEmpty) {
      return null;
    }
    return candidate;
  }

  Future<ChapterAudioCoverage?> _inspect(
    Narration candidate,
    bool Function() current,
  ) async {
    if (!current()) return null;
    final coverage = await _chapterCache!.chapter(
      widget.server!,
      candidate.text,
    );
    if (!current()) return null;
    if (coverage == null || coverage.clips == 0 || coverage.revision.isEmpty) {
      throw const SynthesisFailure('chapterAudio');
    }
    return coverage;
  }

  Future<Map<int, _Preview>> _preview(
    int generation,
    int page, {
    bool selectedOnly = false,
  }) async {
    final range = _range(page);
    bool current() =>
        _current(generation) &&
        _expanded &&
        page == _page &&
        _canBrowse &&
        range == _range(page);
    if (range == null || !current()) return {};
    final book = widget.book!;
    final rows = <int, _Preview>{};
    for (var i = range.start; i < range.end; i++) {
      if (!current()) return {};
      // Only selected chapters enter consent. Keep the other display rows
      // until the post-transfer refresh, which accounts for shared clips.
      if (selectedOnly && !_selected.contains(i)) {
        final previous = _upcoming[i];
        if (previous != null) rows[i] = previous;
        continue;
      }
      var title = _upcoming[i]?.title ?? '';
      var available = false;
      ChapterAudioCoverage? coverage;
      SpeechIssue? issue;
      try {
        final heading = await book.headingAt(i, current: current);
        if (!current()) return {};
        if (heading == null) {
          issue = SpeechIssue.unavailable;
        } else {
          title = heading.title;
          available = heading.available;
          // Keep gaps visible without requesting their chapter text.
          if (available) {
            final candidate = await _candidate(page, i, current);
            if (candidate != null) {
              coverage = await _inspect(candidate, current);
            }
          }
        }
      } on SynthesisFailure catch (failure) {
        issue = failure.issue;
      } catch (_) {
        issue = SpeechIssue.unavailable;
      }
      if (!current()) return {};
      rows[i] = (
        title: title,
        available: available,
        coverage: coverage,
        issue: issue,
      );
    }
    return rows;
  }

  // Browsing reads only the requested group. Reopen its local coverage
  // before consent so the dialog and dispatch share the same approvals.
  Future<bool> _loadGroup(
    int generation,
    int page, {
    bool review = false,
  }) async {
    if (!_current(generation) ||
        _busy ||
        _review != null ||
        !_canBrowse ||
        _range(page) == null ||
        review && (!_expanded || page != _page)) {
      return false;
    }
    final request = review ? generation : ++_generation;
    setState(() {
      if (!review) {
        _resetGroup();
        _page = page;
        _expanded = true;
      }
      _busy = _paging = true;
      _issue = null;
    });
    final rows = await _preview(request, page, selectedOnly: review);
    if (!_current(request)) return false;
    final valid = _expanded && page == _page && _canBrowse && rows.isNotEmpty;
    final changed =
        review &&
        _selected.any(
          (i) =>
              !_selectable(i, rows[i]) ||
              rows[i]?.title != _upcoming[i]?.title ||
              rows[i]?.coverage?.revision != _upcoming[i]?.coverage?.revision,
        );
    setState(() {
      _busy = _paging = false;
      if (!valid) {
        _resetGroup();
        return;
      }
      _upcoming = rows;
      if (changed) {
        _selected.clear();
        _retryUpcoming = false;
        _issue = SpeechIssue.stale;
      }
    });
    return valid && !changed;
  }

  bool _cancelDownload(int generation) {
    if (!_current(generation) || !_downloading || _cancelling) return false;
    setState(() => _cancelling = true);
    _transferControl?.cancel();
    _cache.cancel();
    unawaited(operationNotifications.clear('audio_cache'));
    return true;
  }

  Future<void> _download(
    int generation,
    Narration chapter,
    ChapterAudioCoverage? reviewed,
    bool Function() current,
  ) async {
    if (!_current(generation) || !current()) {
      throw const SynthesisFailure('download', null, SpeechIssue.cancelled);
    }
    final labels = context.l10n;
    final control = SpeechDownloadControl();
    late OperationControls controls;
    bool active() =>
        identical(_transferControl, control) &&
        _current(generation) &&
        current() &&
        !_cancelling;

    void report() {
      final (done, total) = _progress.value;
      unawaited(
        operationNotifications.report(
          OperationNotice(
            id: 'audio_cache',
            kind: OperationKind.audioCache,
            status: control.paused
                ? OperationStatus.paused
                : OperationStatus.running,
            controls: controls,
            channel: labels.downloads,
            title: labels.listeningDownload,
            detail: control.paused
                ? labels.downloadFilterPaused
                : total > 0
                ? '${labels.formatNumber(done)}/${labels.formatNumber(total)}'
                : null,
            completed: done,
            total: total,
          ),
        ),
      );
    }

    OperationControls buttons() => OperationControls(
      pause: (
        label: labels.pause,
        run: () async => active() && _setPaused!(true),
      ),
      resume: (
        label: labels.resume,
        run: () async => active() && _setPaused!(false),
      ),
      cancel: (
        label: labels.cancel,
        run: () async => active() && _cancelDownload(generation),
      ),
    );

    bool toggle(bool pause) {
      if (!active() || !(pause ? control.pause() : control.resume())) {
        return false;
      }
      setState(() => controls = buttons());
      report();
      return true;
    }

    setState(() {
      _transferControl = control;
      _setPaused = toggle;
      controls = buttons();
    });
    report();
    void progress(int done, int total) {
      if (!_current(generation) || !identical(control, _transferControl)) {
        return;
      }
      if (!active()) {
        _cache.cancel();
        return;
      }
      _progress.value = (done, total);
      report();
    }

    final cache = _cache;
    final approval = reviewed?.downloadApproval;
    try {
      if (approval != null) {
        if (cache is! ReviewedSpeechCache) {
          throw const SynthesisFailure('cachePlan', null, SpeechIssue.stale);
        }
        await cache.download(
          widget.server!,
          chapter.text,
          progress,
          approval: approval,
          control: control,
        );
      } else {
        await cache.download(
          widget.server!,
          chapter.text,
          progress,
          control: control,
        );
      }
      // In a reviewed batch the next chapter must not begin if the pause
      // arrived while this chapter's final clip was in flight.
      await control.checkpoint();
      if (_current(generation)) {
        if (current()) {
          unawaited(
            operationNotifications.report(
              OperationNotice(
                id: 'audio_cache',
                kind: OperationKind.audioCache,
                status: OperationStatus.completed,
                channel: labels.downloads,
                title: labels.optionsDownloadDone,
              ),
            ),
          );
        } else {
          unawaited(operationNotifications.clear('audio_cache'));
        }
      }
    } catch (_) {
      if (_current(generation) && _cancelling) {
        unawaited(operationNotifications.clear('audio_cache'));
      } else if (_current(generation)) {
        unawaited(
          operationNotifications.report(
            OperationNotice(
              id: 'audio_cache',
              kind: OperationKind.audioCache,
              status: OperationStatus.failed,
              channel: labels.downloads,
              title: labels.listeningDownload,
            ),
          ),
        );
      }
      rethrow;
    } finally {
      if (identical(_transferControl, control)) {
        _transferControl = null;
        _setPaused = null;
      }
    }
  }

  Future<SpeechIssue?> _downloadUpcoming(
    int generation,
    int page,
    List<int> selection,
  ) async {
    bool current() =>
        _current(generation) &&
        !_cancelling &&
        _expanded &&
        page == _page &&
        _canBrowse;
    for (final index in selection) {
      if (!current()) return SpeechIssue.cancelled;
      final approved = _upcoming[index]!;
      _progress.value = (0, 0);
      setState(() => _activeChapter = index);
      try {
        final candidate = await _candidate(page, index, current);
        if (!current()) return SpeechIssue.cancelled;
        if (candidate == null) return SpeechIssue.stale;
        final heading = await widget.book!.headingAt(index, current: current);
        if (!current()) return SpeechIssue.cancelled;
        if (heading == null ||
            !heading.available ||
            heading.title != approved.title) {
          return SpeechIssue.stale;
        }
        final reviewed = approved.coverage;
        if (reviewed == null) return SpeechIssue.stale;
        if (reviewed.complete) continue;
        if (reviewed.downloadApproval == null) {
          // Legacy hosts can only compare exact coverage. Reviewed hosts
          // validate and skip newly filled clips in the dispatch call itself.
          final coverage = await _inspect(candidate, current);
          if (!current()) return SpeechIssue.cancelled;
          if (coverage == null) return SpeechIssue.stale;
          if (coverage.complete) continue;
          if (coverage.revision != reviewed.revision) return SpeechIssue.stale;
        }
        await _download(generation, candidate, reviewed, current);
      } on SynthesisFailure catch (failure) {
        return failure.issue;
      } catch (_) {
        return SpeechIssue.unavailable;
      }
    }
    return current() ? null : SpeechIssue.cancelled;
  }

  Future<void> _run([
    _CacheAction action = _CacheAction.refresh,
    int? filterDays,
  ]) async {
    if (_busy || _review != null || !_current(_generation)) return;
    if (action != _CacheAction.refresh && !_editable) return;
    final filtering = action == _CacheAction.filter;
    final aged = _aged;
    final days = filtering ? filterDays : _minimumDays;
    if (filtering &&
        (days == _minimumDays ||
            (days != null && (_private || aged == null)))) {
      return;
    }
    final chapterCache = _chapterCache;
    final reviewed = _coverage;
    final reviewedBytes = _bytes;
    final reviewedClips = _inventory;
    final inventoryOwner = switch (_cache) {
      final ReviewedAudioInventory owner => owner,
      _ => null,
    };
    final download = action == _CacheAction.download;
    final batch = action == _CacheAction.upcoming;
    final page = _page;
    final selection = batch ? _selectedUpcoming.toList() : const <int>[];
    if (batch && (!_canBrowse || selection.isEmpty)) return;
    final remove = action == _CacheAction.remove;
    final clear = action == _CacheAction.clear;
    if (download && (!_canDownload || reviewed?.complete == true)) return;
    if (remove &&
        (chapterCache == null || reviewed == null || reviewed.available == 0)) {
      return;
    }
    if (clear && !_canClear) return;
    final generation = ++_generation;
    if (batch &&
        (!await _loadGroup(generation, page, review: true) ||
            !_current(generation) ||
            !_canBrowse ||
            !_expanded ||
            page != _page)) {
      return;
    }
    final needsApproval = !filtering && action != _CacheAction.refresh;
    if (needsApproval &&
        (!await _confirm(action, reviewed, selection) ||
            !_current(generation) ||
            !_editable ||
            (batch &&
                (!_canBrowse ||
                    !_expanded ||
                    page != _page ||
                    selection.any((i) => !_selectable(i, _upcoming[i])))) ||
            (download && !_canDownload))) {
      // The review advanced the generation. Rebind the existing choices
      // after Cancel even if the dialog used a different navigator.
      if (_current(generation) && _expanded) setState(() {});
      return;
    }
    if (clear &&
        (!_canClear ||
            days != _minimumDays ||
            reviewedClips != _inventory ||
            reviewedBytes != _bytes)) {
      return;
    }
    _progress.value = (0, 0);
    setState(() {
      _busy = true;
      _downloading = download || batch;
      _cancelling = false;
      _issue = null;
      if (filtering) {
        _filtering = true;
        _minimumDays = days;
        _inventory = null;
        _bytes = null;
        _ageUnsupported = false;
      }
      if (!batch && needsApproval) {
        _retryDownload = false;
        _coverage = null;
      }
    });

    SpeechIssue? issue;
    ChapterAudioCoverage? coverage;
    int? bytes;
    var finished = false;
    var retry = _retryDownload;
    if (batch) {
      issue = await _downloadUpcoming(generation, page, selection);
      if (!_current(generation)) return;
      setState(() {
        _downloading = false;
        _activeChapter = null;
      });
    } else if (download) {
      try {
        await _download(
          generation,
          widget.chapter!,
          reviewed,
          () => _downloading && !_cancelling && _canDownload,
        );
        if (_cancelling) {
          issue = SpeechIssue.cancelled;
        } else {
          finished = true;
        }
      } on SynthesisFailure catch (failure) {
        issue = failure.issue;
      } catch (_) {
        issue = SpeechIssue.unavailable;
      }
      if (!_current(generation)) return;
      retry = issue != null;
      setState(() => _downloading = false);
    } else if (remove) {
      try {
        coverage = await chapterCache!.chapter(
          widget.server!,
          widget.chapter!.text,
          review: reviewed!.revision,
        );
      } on SynthesisFailure catch (failure) {
        issue = failure.issue;
      }
      if (!_current(generation)) return;
    }

    AudioInventory? inventory;
    var ageUnsupported = false;
    if (clear) {
      try {
        if (days != null) {
          if (aged == null || reviewedClips == null || !_editable || _private) {
            issue = SpeechIssue.stale;
          } else {
            await aged.clearOlderClips(days, reviewedClips.revision);
          }
        } else if (reviewedClips != null) {
          if (inventoryOwner == null || !_editable) {
            issue = SpeechIssue.stale;
          } else {
            await inventoryOwner.clearClips(reviewedClips.revision);
          }
        } else {
          // A legacy host has no revision API. Keep its explicit size
          // recheck, and never reach this branch from a reviewed removal.
          final latest = await _cache.size();
          if (!_current(generation)) return;
          if (!_editable || latest != reviewedBytes || _inventorySupported) {
            issue = SpeechIssue.stale;
          } else {
            await _cache.size(clear: true);
          }
        }
      } on SynthesisFailure catch (failure) {
        issue = failure.issue;
      } catch (_) {
        issue = SpeechIssue.storage;
      }
      if (!_current(generation)) return;
    }
    if (!widget.readOnly) {
      try {
        if (days != null) {
          // An unsupported age filter stays selected with no removal action.
          // Only an explicit switch back to all clips can inspect that scope.
          if (!_private && _editable) {
            inventory = await aged?.inspectOlderClips(days);
            ageUnsupported = inventory == null;
            if (inventory != null &&
                (inventory.revision.isEmpty ||
                    inventory.bytes < 0 ||
                    inventory.clips < 0)) {
              inventory = null;
              issue ??= SpeechIssue.stale;
            }
          }
        } else {
          inventory = await inventoryOwner?.inspectClips();
          if (!_current(generation)) return;
          if (inventory != null) {
            _inventorySupported = true;
            bytes = inventory.bytes;
          } else if (_inventorySupported) {
            issue ??= SpeechIssue.stale;
          } else {
            bytes = await _cache.size();
          }
        }
      } on SynthesisFailure catch (failure) {
        issue ??= failure.issue;
      } catch (_) {
        issue ??= SpeechIssue.storage;
      }
      if (!_current(generation)) return;
    }
    void updateInventory() {
      _bytes = bytes;
      _inventory = inventory;
      _ageUnsupported = ageUnsupported;
      _filtering = false;
      _busy = false;
      _issue = issue;
    }

    // A scope change only reads the local inventory. Keep playback, chapter
    // coverage and any upcoming selections as they were.
    if (filtering) {
      setState(updateInventory);
      return;
    }

    // Inspect even after cancellation, partial failure or a stale removal.
    // The total size cannot tell us whether this voice can replay the chapter.
    // A successful removal returns an exact removal revision only. Get a
    // fresh download approval before offering another transfer on this host.
    if (remove && reviewed?.downloadApproval != null) coverage = null;
    var inspected = coverage != null;
    if (chapterCache != null && coverage == null) {
      try {
        coverage = await chapterCache.chapter(
          widget.server!,
          widget.chapter!.text,
        );
        inspected = true;
      } on SynthesisFailure catch (failure) {
        issue ??= failure.issue;
      }
      if (!_current(generation)) return;
    }
    final rows = _expanded && _canBrowse
        ? await _preview(generation, page)
        : null;
    if (!_current(generation)) return;
    setState(() {
      if (rows != null) {
        _selected.removeWhere(
          (i) =>
              !_selectable(i, rows[i]) ||
              rows[i]?.title != _upcoming[i]?.title ||
              issue == SpeechIssue.stale,
        );
        _upcoming = rows;
      }
      updateInventory();
      _coverage = coverage;
      _inspected = inspected;
      _transferFinished = finished && coverage == null;
      _retryDownload = retry && coverage?.complete != true;
      _retryUpcoming =
          _selected.isNotEmpty && (batch ? issue != null : _retryUpcoming);
    });
  }

  void _selectPlayback(bool offline) {
    if (!_eligible ||
        !_editable ||
        !_current(_generation) ||
        _busy ||
        _review != null) {
      return;
    }
    Navigator.pop(context, widget.server!.withOffline(offline));
  }

  String _chapterLabel(AppStrings s, int index, String title) => title.isEmpty
      ? s.formatNumber(index + 1)
      : s.readerOptionValue(s.formatNumber(index + 1), title);

  bool _available(int index, _Preview row) {
    final range = _range(_page);
    if (!row.available ||
        range == null ||
        index < range.start ||
        index >= range.end) {
      return false;
    }
    // A group can straddle two heading pages. Its reviewed rows remain
    // usable for selection, but review and dispatch both reopen the heading.
    final heading = widget.book!.heading(index);
    return heading == null || heading.available && heading.title == row.title;
  }

  bool _selectable(int index, _Preview? row) =>
      row != null &&
      row.issue == null &&
      row.coverage?.complete == false &&
      _available(index, row);

  bool _canSelect(int generation) =>
      _current(generation) &&
      _expanded &&
      !_busy &&
      _review == null &&
      _canBrowse;

  Iterable<int> get _selectedUpcoming => _upcoming.keys.where(
    (i) => _selected.contains(i) && _selectable(i, _upcoming[i]),
  );

  void _select(int generation, Set<int> indices) {
    if (!_canSelect(generation) ||
        indices.any((i) => !_selectable(i, _upcoming[i]))) {
      return;
    }
    setState(() {
      _retryUpcoming = false;
      _selected
        ..clear()
        ..addAll(indices);
    });
  }

  List<Widget> _selectionActions(AppStrings s, int generation) {
    final all = {
      for (final entry in _upcoming.entries)
        if (_selectable(entry.key, entry.value)) entry.key,
    };
    if (all.length < 2) return const [];
    final partial = {
      for (final i in all)
        if (_upcoming[i]!.coverage!.available > 0) i,
    };
    Widget action(String label, Set<int> indices) {
      final same =
          indices.length == _selected.length && _selected.containsAll(indices);
      return TextButton(
        onPressed: _busy || same ? null : () => _select(generation, indices),
        child: Text(label),
      );
    }

    return [
      Wrap(
        spacing: Space.xs,
        children: [
          action(s.listeningSelectIncompleteAudio, all),
          if (partial.isNotEmpty && partial.length < all.length) ...[
            action(s.listeningSelectMissingAudio, all.difference(partial)),
            action(s.listeningSelectPartialAudio, partial),
          ],
          action(s.deselectAll, const <int>{}),
        ],
      ),
    ];
  }

  Widget _choice(AppStrings s, int generation, int index, _Preview row) {
    final coverage = row.coverage;
    final label = _chapterLabel(s, index, row.title);
    final available = _available(index, row);
    final status =
        row.issue?.message(s) ??
        (!available
            ? s.speechMissingChapter
            : coverage != null
            ? _status(s, coverage)
            : widget.chapter!.translated
            ? s.speechTranslationUnavailable
            : s.speechMissingChapter);
    if (!_selectable(index, row)) {
      final ready = available && coverage?.complete == true;
      return ListTile(
        contentPadding: EdgeInsets.zero,
        leading: Icon(
          ready ? Icons.offline_pin_outlined : Icons.block,
          semanticLabel: ready ? s.listeningCacheReady : null,
        ),
        title: Text(label),
        subtitle: Text(
          available && coverage != null && !ready
              ? s.listeningChapterChanged
              : status,
        ),
      );
    }
    return CheckboxListTile.adaptive(
      contentPadding: EdgeInsets.zero,
      controlAffinity: ListTileControlAffinity.leading,
      title: Text(label),
      subtitle: Text(status),
      value: _selected.contains(index),
      onChanged: _busy
          ? null
          : (checked) => _select(
              generation,
              checked == true
                  ? {..._selected, index}
                  : _selected.difference({index}),
            ),
    );
  }

  Iterable<ChapterAudioCoverage> get _checked => _upcoming.entries
      .where((entry) => _available(entry.key, entry.value))
      .map((entry) => entry.value.coverage)
      .whereType<ChapterAudioCoverage>();

  bool get _resumeSelected =>
      _retryUpcoming ||
      _selectedUpcoming.any(
        (index) => (_upcoming[index]?.coverage?.available ?? 0) > 0,
      );

  Widget _groupHeader(AppStrings s, int generation) {
    final page = _page;
    final range = _range(page)!;
    final previous = _range(page - 1) != null;
    final next = _range(page + 1) != null;
    final enabled = _canSelect(generation);
    final label = Semantics(
      header: true,
      liveRegion: true,
      child: Text(
        s.listeningUpcomingRange(range.start + 1, range.end),
        style: Theme.of(context).textTheme.titleSmall,
        textAlign: TextAlign.center,
      ),
    );
    if (!previous && !next) return label;
    return Row(
      children: [
        IconButton(
          tooltip: s.listeningPreviousGroup,
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: enabled && previous
              ? () => _loadGroup(generation, page - 1)
              : null,
        ),
        Expanded(child: label),
        IconButton(
          tooltip: s.listeningNextGroup,
          icon: const Icon(Icons.arrow_forward_rounded),
          onPressed: enabled && next
              ? () => _loadGroup(generation, page + 1)
              : null,
        ),
      ],
    );
  }

  List<Widget> _choices(AppStrings s, int generation) => [
    const Divider(height: Space.xl),
    if (!_expanded)
      OutlinedButton.icon(
        icon: const Icon(Icons.playlist_add),
        label: Text(s.listeningUpcoming),
        onPressed: _busy || _review != null
            ? null
            : () => _loadGroup(generation, 0),
      )
    else ...[
      Text(s.listeningUpcoming, style: Theme.of(context).textTheme.titleMedium),
      Text(
        s.listeningUpcomingScope,
        style: Theme.of(context).textTheme.bodySmall,
      ),
      _groupHeader(s, generation),
      if ((!_busy || _filtering) && _checked.isNotEmpty)
        Semantics(
          liveRegion: true,
          child: Text(
            s.listeningCacheReadyCount(
              _checked.where((coverage) => coverage.complete).length,
              _checked.length,
            ),
          ),
        ),
      if ((!_busy || _filtering) && _upcoming.isEmpty) Text(s.noChapters),
      if (!_downloading) ..._selectionActions(s, generation),
      for (final entry in _upcoming.entries)
        _choice(s, generation, entry.key, entry.value),
      if (_activeChapter case final index?) ...[
        Semantics(
          liveRegion: true,
          child: Text(_chapterLabel(s, index, _upcoming[index]!.title)),
        ),
        _transfer(s),
      ] else if (_upcoming.entries.any((e) => _selectable(e.key, e.value))) ...[
        Semantics(
          liveRegion: true,
          child: Text(s.listeningCacheSelected(_selectedUpcoming.length)),
        ),
        FilledButton.icon(
          icon: const Icon(Icons.download_rounded),
          label: Text(
            _resumeSelected
                ? s.listeningReviewRetry
                : s.listeningReviewUpcoming,
          ),
          onPressed: _busy || _selectedUpcoming.isEmpty
              ? null
              : () {
                  if (_canSelect(generation)) {
                    unawaited(_run(_CacheAction.upcoming));
                  }
                },
        ),
      ],
    ],
  ];

  Widget _transfer(AppStrings s) => ValueListenableBuilder<(int, int)>(
    valueListenable: _progress,
    builder: (context, progress, _) {
      final (done, total) = progress;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (total > 0) Text(s.listeningCacheTransfer(done, total)),
          LinearProgressIndicator(
            value: total == 0 ? null : done / total,
            semanticsLabel: s.listeningDownload,
          ),
          Wrap(
            alignment: WrapAlignment.center,
            children: [
              if (_transferControl case final control?)
                TextButton(
                  onPressed: _cancelling
                      ? null
                      : () => _setPaused?.call(!control.paused),
                  child: Text(control.paused ? s.resume : s.pause),
                ),
              TextButton(
                onPressed: _cancelling
                    ? null
                    : () => _cancelDownload(_generation),
                child: Text(s.cancel),
              ),
            ],
          ),
        ],
      );
    },
  );

  String _scopeSize(
    AppStrings s,
    int? days,
    AudioInventory? inventory,
    int? bytes,
  ) {
    if (inventory != null) {
      return days == null
          ? s.diagnosticsCacheSizes(
              inventory.clips,
              inventory.bytes,
              partial: false,
            )
          : s.speechAgeMatches(inventory.clips, inventory.bytes);
    }
    if (days == null && bytes != null) {
      return s.listeningTotalCache((bytes / 1024).ceil());
    }
    return s.listeningCacheUnknown;
  }

  List<Widget> _cleanup(AppStrings s, ThemeData theme) {
    final days = _minimumDays;
    final inventory = _inventory;
    final bytes = _bytes;
    return [
      const Divider(height: Space.xl),
      Text(s.listeningCacheScope, style: theme.textTheme.titleMedium),
      if (_aged != null && (!_private || days != null)) ...[
        Text(s.speechAgeFilter, style: theme.textTheme.bodyMedium),
        Wrap(
          spacing: Space.sm,
          runSpacing: Space.xs,
          children: [
            for (final choice in const <int?>[null, 7, 30, 90])
              ChoiceChip(
                label: Text(
                  choice == null ? s.speechAgeAll : s.insightDays(choice),
                ),
                selected: days == choice,
                onSelected: _busy || (_private && choice != null)
                    ? null
                    : (selected) {
                        if (selected) {
                          unawaited(_run(_CacheAction.filter, choice));
                        }
                      },
              ),
          ],
        ),
        if (days != null)
          Text(s.speechAgeBasis, style: theme.textTheme.bodySmall),
        const SizedBox(height: Space.sm),
      ],
      if (_filtering)
        LinearProgressIndicator(semanticsLabel: s.loading)
      else if (!_busy)
        Semantics(
          liveRegion: true,
          child: Text(
            days != null && _private
                ? s.speechAgePrivate
                : days != null && _ageUnsupported
                ? s.speechAgeUpgrade
                : _scopeSize(s, days, inventory, bytes),
          ),
        ),
      ActionTile(
        icon: Icons.delete_outline,
        title: days == null ? s.listeningClear : s.speechAgeRemove(days),
        subtitle: days == null ? s.listeningClearHint : s.speechAgeKeep,
        onTap: !_canClear
            ? null
            : () {
                if (days == _minimumDays &&
                    inventory == _inventory &&
                    bytes == _bytes) {
                  unawaited(_run(_CacheAction.clear));
                }
              },
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final chapter = widget.chapter;
    final server = widget.server;
    final issue = _issue;
    final coverage = _coverage;
    final complete = coverage?.complete == true;
    final hasClips = (coverage?.available ?? 0) > 0;
    final missingInventory = _minimumDays == null
        ? _bytes == null
        : !_private && !_ageUnsupported && _inventory == null;
    final canRefresh =
        !_busy &&
        (!widget.readOnly && missingInventory ||
            (_chapterCache != null && coverage == null));
    final theme = Theme.of(context);
    return PopScope<SpeechServer>(
      onPopInvokedWithResult: (popped, _) {
        if (popped) _invalidate();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(s.listeningCache),
          actions: [
            IconButton(
              tooltip: s.refresh,
              onPressed: _busy || !_visible || _revoked ? null : () => _run(),
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        body: !_visible
            ? null
            : SafeArea(
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 720),
                    child: ListView(
                      padding: Space.sheet,
                      children: [
                        if (_revoked)
                          Text(s.listeningCacheSelectionChanged)
                        else if (chapter == null)
                          Text(s.listeningFromPlayer)
                        else if (!_eligible || server == null)
                          Text(s.listeningUnsupported)
                        else ...[
                          Text(
                            chapter.title,
                            style: theme.textTheme.titleLarge,
                          ),
                          ..._voice(s, server),
                          const SizedBox(height: Space.md),
                          if (!_busy || _filtering || _paging)
                            Semantics(
                              liveRegion: true,
                              child: ListTile(
                                contentPadding: EdgeInsets.zero,
                                leading: Icon(
                                  complete
                                      ? Icons.offline_pin_outlined
                                      : Icons.info_outline,
                                ),
                                title: Text(
                                  coverage == null
                                      ? s.listeningCacheUnknown
                                      : complete
                                      ? s.listeningCacheReady
                                      : s.listeningCacheIncomplete,
                                ),
                                subtitle: coverage != null
                                    ? Text(_status(s, coverage))
                                    : _transferFinished
                                    ? Text(s.listeningCacheTransferFinished)
                                    : null,
                              ),
                            ),
                          if (widget.readOnly)
                            Text(s.listeningCacheReadOnly)
                          else
                            SwitchListTile.adaptive(
                              contentPadding: EdgeInsets.zero,
                              title: Text(s.listeningOffline),
                              subtitle: Text(s.listeningOfflineHint),
                              value: server.offline,
                              onChanged: _busy || !_editable
                                  ? null
                                  : _selectPlayback,
                            ),
                          if (_editable && complete)
                            FilledButton.tonalIcon(
                              icon: const Icon(Icons.offline_pin_outlined),
                              onPressed: _busy
                                  ? null
                                  : () => _selectPlayback(true),
                              label: Text(s.listeningUseOffline),
                            )
                          else if (_editable &&
                              (!_busy || _filtering || _paging))
                            FilledButton.icon(
                              onPressed: !_busy && _canDownload
                                  ? () => _run(_CacheAction.download)
                                  : null,
                              icon: Icon(
                                hasClips || _retryDownload
                                    ? Icons.refresh
                                    : Icons.download_rounded,
                              ),
                              label: Text(
                                hasClips
                                    ? s.listeningResumeDownload
                                    : _retryDownload
                                    ? s.retry
                                    : s.listeningDownload,
                              ),
                            ),
                          if (_editable && hasClips)
                            TextButton.icon(
                              icon: const Icon(Icons.delete_outline),
                              onPressed: _busy
                                  ? null
                                  : () => _run(_CacheAction.remove),
                              label: Text(s.listeningRemoveChapter),
                            ),
                        ],
                        if (_busy && _downloading && _activeChapter == null)
                          _transfer(s),
                        if (_canBrowse &&
                            (coverage != null ||
                                _expanded ||
                                issue == SpeechIssue.tooLarge))
                          ..._choices(s, _generation),
                        if (_busy && !_downloading && !_filtering) ...[
                          const SizedBox(height: Space.md),
                          LinearProgressIndicator(semanticsLabel: s.loading),
                        ],
                        if (issue != null)
                          Semantics(
                            liveRegion: true,
                            child: Text(
                              switch (issue) {
                                SpeechIssue.tooLarge => s.listeningLimit,
                                SpeechIssue.stale => s.listeningChapterChanged,
                                _ => issue.message(s),
                              },
                              style: TextStyle(color: theme.colorScheme.error),
                            ),
                          ),
                        if (canRefresh && !_revoked)
                          TextButton.icon(
                            onPressed: () => _run(),
                            icon: const Icon(Icons.refresh),
                            label: Text(s.refresh),
                          ),
                        if (_editable) ..._cleanup(s, theme),
                      ],
                    ),
                  ),
                ),
              ),
      ),
    );
  }
}
