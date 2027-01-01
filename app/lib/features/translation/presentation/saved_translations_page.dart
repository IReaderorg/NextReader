import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart' show ChapterBody, ReadingScope;
import '../../../design/controls.dart';
import '../../../design/motion.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../shared/domain/numbers.dart';
import '../../reader/presentation/notebook/anchors.dart' show ChapterHighlights;
import '../../reader/presentation/notebook/notebook.dart' show ChapterFind;
import '../../reader/presentation/paged_chapter.dart';
import '../../reader/presentation/reader_navigation.dart' show ChapterFindBar;
import '../../security/security_controller.dart';
import '../domain/saved_translation.dart';
import '../domain/shared_translation.dart';
import 'shared_chapter.dart';
import '../domain/translation_service.dart';
import '../domain/translation_settings.dart';
import 'translation_messages.dart';
import 'translation_notifications.dart';
import 'translation_sheet.dart';

part 'saved_chapter_view.dart';

/// Displays active/queued background translation jobs and saved chapter
/// translations with pause/resume/cancel/retry and delete controls.
class SavedTranslationsPage extends StatefulWidget {
  const SavedTranslationsPage({
    super.key,
    required this.savedRepository,
    required this.service,
    required this.repository,
    this.bookId,
    this.shared,
  });

  final SavedTranslationRepository savedRepository;
  final TranslationService service;
  final TranslationRepository repository;
  final int? bookId;
  final SharedTranslations? shared;

  @override
  State<SavedTranslationsPage> createState() => _SavedTranslationsPageState();
}

// Keep the full query for title and language matching. This optional number
// also recognizes the chapter labels the reader actually displays.
int? _chapterNumber(AppStrings labels, String query) {
  var value = query.trim().toLowerCase();
  if (value.isEmpty || value.length > 64) return null;
  final chapter = labels.chapter.toLowerCase();
  if (chapter.isNotEmpty && value.startsWith(chapter)) {
    value = value.substring(chapter.length).trimLeft();
  } else if (value.startsWith('chapter')) {
    value = value.substring('chapter'.length).trimLeft();
  }
  if (value.startsWith('#')) value = value.substring(1).trimLeft();
  var number = positiveInteger(value);
  if (number == null) {
    // Decimal formatting may use other local digits or group separators.
    var digits = value;
    for (var i = 0; i < 10; i++) {
      digits = digits.replaceAll(labels.formatNumber(i), i.toString());
    }
    number = positiveInteger(digits);
    if (number == null) {
      final grouped = positiveInteger(digits.replaceAll(RegExp(r'[^0-9]'), ''));
      if (grouped != null && labels.formatNumber(grouped) == value) {
        number = grouped;
      }
    }
  }
  return number != null && number <= 0xffffffff ? number : null;
}

enum _JobGroup {
  active,
  failed,
  cancelled,
  completed;

  static _JobGroup of(TranslationTask task) => switch (task.status) {
    TranslationTaskStatus.running || TranslationTaskStatus.queued => active,
    TranslationTaskStatus.failed => failed,
    TranslationTaskStatus.cancelled => cancelled,
    TranslationTaskStatus.completed => completed,
  };

  String label(AppStrings s, bool paused) => switch (this) {
    active => paused ? s.savedTranslationPaused : s.inProgress,
    failed => s.libraryCareFailedJobs,
    cancelled => s.cancelled,
    completed => s.completed,
  };
}

// Polls return fresh task objects. Retain the displayed objects when the
// snapshot is unchanged, including the records outside the current filter.
bool _sameQueue(TranslationSnapshot previous, TranslationSnapshot next) {
  if (identical(previous, next)) return true;
  if (previous.paused != next.paused ||
      previous.tasks.length != next.tasks.length ||
      !listEquals(previous.submitted, next.submitted)) {
    return false;
  }
  for (var i = 0; i < next.tasks.length; i++) {
    final a = previous.tasks[i];
    final b = next.tasks[i];
    if (identical(a, b)) continue;
    if (a.id != b.id ||
        a.status != b.status ||
        a.done != b.done ||
        a.total != b.total ||
        a.saved != b.saved ||
        a.issue != b.issue ||
        a.revision != b.revision ||
        a.bookId != b.bookId ||
        a.chapterIndex != b.chapterIndex ||
        a.foreground != b.foreground ||
        a.useGlossary != b.useGlossary ||
        a.title != b.title) {
      return false;
    }
  }
  return true;
}

class _SavedTranslationsPageState extends State<SavedTranslationsPage>
    with WidgetsBindingObserver {
  static const _limit = 50;
  final _savedStart = GlobalKey();
  List<SavedTranslationSummary>? _saved;
  List<SavedTranslationSummary>? _legacy;
  int _listingRevision = 0;
  int _displayedRevision = -1;
  Timer? _timer, _debounce;
  int _readRevision = 0;
  int _offset = 0, _requested = 0;
  bool _more = false, _loading = false, _reading = false;
  bool _failed = false, _tooLong = false;
  bool _upgrade = false, _showLegacy = false;
  bool _deleteUnsupported = false, _queueChanged = false;
  SecurityController? _security;
  bool _bound = false, _locked = false;
  ModalRoute<dynamic>? _review;
  MaterialPageRoute<void>? _chapterRoute;
  final _queue = ValueNotifier<TranslationSnapshot?>(null);
  List<TranslationTask> _tasks = const [];
  Map<_JobGroup, int> _counts = const {};
  _JobGroup? _group;
  final _jobSearch = TextEditingController();
  Set<String> _savedJobs = const {};
  bool _activeJobs = false, _canClearJobs = false;
  bool _clearUnsupported = false;
  bool _foreground = true, _visible = false;
  int? _polling;
  TranslationIssue? _issue;
  int _revision = 0;
  bool _editing = false;
  final _search = TextEditingController();
  String _query = '';
  bool _collapsed = false;
  bool _deleting = false;
  int _scope = 0;

  bool get _readOnly => _upgrade || _deleteUnsupported;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _visibility();
  }

  void _visibility() {
    final visible = _foreground && ModalRoute.isCurrentOf(context) != false;
    if (visible == _visible) return;
    _visible = visible;
    if (!visible) {
      _timer?.cancel();
      return;
    }
    if (!_owns(_scope)) return;
    if (_loading) scheduleMicrotask(_readSaved);
    if (_queue.value == null || _activeJobs) unawaited(_syncQueue());
  }

  bool _owns(int scope) =>
      mounted &&
      scope == _scope &&
      !_locked &&
      _security?.sealed != true &&
      _security?.session.adultLocked != true;

  bool _current(int scope, int? session) =>
      _owns(scope) &&
      _security?.coverSession == session &&
      identical(
        context.getInheritedWidgetOfExactType<SecurityScope>()?.notifier,
        _security,
      ) &&
      ModalRoute.of(context)?.isCurrent != false;

  void _dismissReview() {
    final dialog = _review;
    _review = null;
    if (dialog == null) return;
    scheduleMicrotask(() {
      if (dialog.isActive) dialog.navigator?.removeRoute(dialog);
    });
  }

  void _bind() {
    _scope++;
    final chapter = _chapterRoute;
    _chapterRoute = null;
    if (chapter != null) {
      scheduleMicrotask(() {
        if (chapter.isActive) chapter.navigator?.removeRoute(chapter);
      });
    }
    _revision++;
    _readRevision++;
    _timer?.cancel();
    _debounce?.cancel();
    _dismissReview();
    _search.clear();
    _jobSearch.clear();
    _collapsed = false;
    _group = null;
    _counts = const {};
    _query = '';
    _deleting = _editing = _loading = _failed = _tooLong = false;
    _upgrade = _showLegacy = _more = false;
    _deleteUnsupported = _queueChanged = false;
    _requested = _offset = 0;
    _issue = null;
    _queue.value = null;
    _tasks = const [];
    _savedJobs = const {};
    _activeJobs = _canClearJobs = false;
    _clearUnsupported = false;
    _polling = null;
    _saved = _legacy = null;
    if (!_locked) {
      _requestSaved();
      unawaited(_syncQueue());
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final security = SecurityScope.maybeOf(context);
    final locked =
        security?.sealed == true || security?.session.adultLocked == true;
    if (_bound && identical(security, _security) && locked == _locked) {
      _visibility();
      return;
    }
    _bound = true;
    _security = security;
    _locked = locked;
    _visible = _foreground && ModalRoute.isCurrentOf(context) != false;
    _bind();
  }

  @override
  void didUpdateWidget(SavedTranslationsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.service, widget.service) ||
        !identical(oldWidget.repository, widget.repository) ||
        oldWidget.bookId != widget.bookId ||
        !identical(oldWidget.savedRepository, widget.savedRepository)) {
      _bind();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _debounce?.cancel();
    _dismissReview();
    _search.dispose();
    _jobSearch.dispose();
    _queue.dispose();
    super.dispose();
  }

  void _resumePolling({bool refresh = false}) {
    if ((_visible || refresh && _foreground) &&
        !_editing &&
        (_activeJobs || refresh)) {
      _timer?.cancel();
      _timer = Timer(const Duration(milliseconds: 600), _syncQueue);
    }
  }

  Future<void> _syncQueue({
    TranslationAction? action,
    String? id,
    List<TranslationTask>? reviewed,
  }) async {
    if (_editing || !_owns(_scope)) return;
    if (action == TranslationAction.clear &&
        reviewed == null &&
        !_legacyClear) {
      return;
    }
    if (action != null &&
        (_issue != null ||
            !_foreground ||
            ModalRoute.of(context)?.isCurrent == false)) {
      return;
    }
    if (action == null && (!_visible || _polling != null)) return;
    _timer?.cancel();
    final request = ++_revision;
    // A control response supersedes any older poll. Its next timer must not
    // wait on the obsolete response, even if the transport is still busy.
    _polling = action == null ? request : null;
    if (action != null) setState(() => _editing = true);
    try {
      final TranslationSnapshot state;
      if (reviewed != null) {
        final Object owner = widget.service;
        if (owner is! ReviewedTranslationQueue) {
          throw const TranslationFailure(TranslationIssue.unavailable);
        }
        state = await owner.clearReviewed(reviewed);
      } else {
        state = action == null
            ? await widget.service.state()
            : await widget.service.control(action, id: id);
      }
      if (action != null) TranslationNotificationMonitor.kick();
      if (!mounted || request != _revision) return;
      final previous = _queue.value;
      if (previous != null && _sameQueue(previous, state)) {
        if (_editing || _issue != null) {
          setState(() {
            _issue = null;
            _editing = false;
          });
        }
        _resumePolling();
        return;
      }
      final tasks = <TranslationTask>[];
      final counts = <_JobGroup, int>{};
      final saved = <String>{};
      var running = false;
      var clearable = false;
      var changed = false;
      for (final task in state.background(bookId: widget.bookId)) {
        tasks.add(task);
        final group = _JobGroup.of(task);
        counts[group] = (counts[group] ?? 0) + 1;
        running = running || task.status == TranslationTaskStatus.running;
        clearable = clearable || _canClear(task);
        if (task.saved) {
          saved.add(task.id);
          if (previous != null && !_savedJobs.contains(task.id)) changed = true;
        }
      }
      _tasks = tasks;
      _savedJobs = saved;
      _counts = counts;
      // A running request can finish a part before it returns to the queue.
      _activeJobs =
          running || !state.paused && counts.containsKey(_JobGroup.active);
      _canClearJobs = clearable;
      if (changed && _deleting) _queueChanged = true;
      final refresh = changed && !_deleting;
      if (_editing || _issue != null || refresh) {
        setState(() {
          _issue = null;
          _editing = false;
          if (refresh) {
            _requestSaved(refresh: true, delay: _debounce?.isActive == true);
          }
        });
      }
      // Publish only after the filters, counts and review guards agree.
      _queue.value = state;
      _resumePolling();
    } catch (failure) {
      if (!mounted || request != _revision) return;
      if (action == TranslationAction.clear) {
        final issue = failure is TranslationFailure
            ? failure.issue
            : TranslationIssue.storage;
        setState(() {
          _editing = false;
          _clearUnsupported =
              reviewed != null && issue == TranslationIssue.unavailable;
        });
        if (!_clearUnsupported &&
            _foreground &&
            ModalRoute.isCurrentOf(context) == true) {
          final s = context.l10n;
          notify(
            context,
            issue == TranslationIssue.stale
                ? s.libraryCareClearJobsStale
                : translationIssueMessage(s, issue),
          );
        }
        // A rejected clear does not invalidate per-job controls. Only read
        // the latest queue, even when the host lacks the reviewed operation.
        _resumePolling(refresh: true);
        return;
      }
      setState(() {
        _editing = false;
        _issue = failure is TranslationFailure
            ? failure.issue
            : TranslationIssue.unavailable;
      });
    } finally {
      if (_polling == request) _polling = null;
    }
  }

  Future<void> _retry(TranslationTask task) async {
    final scope = _scope;
    final session = _security?.coverSession;
    final chapter = task.chapterIndex;
    if (chapter == null ||
        _editing ||
        _issue != null ||
        !_tasks.contains(task) ||
        !_current(scope, session)) {
      return;
    }
    final receipt = await sheet<TranslationReceipt>(
      context,
      TranslationSheet(
        service: widget.service,
        repository: widget.repository,
        bookId: task.bookId,
        chapterIndices: [chapter],
        title: _jobTitle(task),
        retry: task,
      ),
    );
    if (receipt != null && _current(scope, session)) {
      _reload();
      await _syncQueue();
    }
  }

  Future<void> _dismiss(TranslationTask task) async {
    final scope = _scope;
    final session = _security?.coverSession;
    final s = context.l10n;
    if (await confirmReaderAction(
          context,
          s.communityPair(s.translationRemoveTask, _jobTitle(task)),
          s.translationRemoveTaskHint,
        ) &&
        _current(scope, session)) {
      await _syncQueue(action: TranslationAction.dismiss, id: task.id);
    }
  }

  bool _canClear(TranslationTask task) =>
      !task.isActive && task.issue != TranslationIssue.interrupted;

  bool get _legacyClear =>
      widget.service is! ReviewedTranslationQueue &&
      widget.bookId == null &&
      _group == null &&
      _jobSearch.text.trim().isEmpty &&
      !_collapsed;

  Future<void> _clear(
    TranslationSnapshot queue,
    List<TranslationTask> visible,
  ) async {
    final scope = _scope;
    final security = _security;
    final session = security?.coverSession;
    final reading = ReadingScope.maybeOf(context);
    final legacy = _legacyClear;
    if (_editing ||
        _deleting ||
        _issue != null ||
        _collapsed ||
        !_foreground ||
        !_current(scope, session) ||
        !identical(queue, _queue.value) ||
        _clearUnsupported ||
        !legacy && widget.service is! ReviewedTranslationQueue) {
      return;
    }
    if (reading?.incognito == true) {
      notify(context, context.l10n.catalogTextPrivacy);
      return;
    }
    final jobs = List<TranslationTask>.unmodifiable(visible.where(_canClear));
    if (jobs.isEmpty) return;
    final hidden = queue.background().length - visible.length;
    final filters = (_group, _jobSearch.text);
    final service = widget.service;
    final bookId = widget.bookId;
    var revoked = false;
    bool current() =>
        !revoked &&
        _owns(scope) &&
        _foreground &&
        security?.coverSession == session &&
        reading?.incognito != true &&
        identical(ReadingScope.maybeOf(context), reading) &&
        identical(widget.service, service) &&
        identical(_queue.value, queue) &&
        widget.bookId == bookId &&
        !_collapsed &&
        filters == (_group, _jobSearch.text);
    void revoke() {
      revoked = true;
      if (scope == _scope) _dismissReview();
    }

    void watchAccess() {
      if (security?.sealed == true ||
          security?.session.adultLocked == true ||
          security?.coverSession != session ||
          reading?.incognito == true ||
          !_foreground) {
        revoke();
      }
    }

    // Freeze the displayed snapshot and invalidate any older in-flight poll.
    // The reviewed operation checks these same records in the transaction.
    _timer?.cancel();
    _revision++;
    _polling = null;
    setState(() => _editing = true);
    FocusScope.of(context).unfocus();
    final privacy = Listenable.merge([security, reading])
      ..addListener(watchAccess);
    final lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        if (state == AppLifecycleState.detached) revoke();
      },
    );
    final bool? approved;
    try {
      approved = await showDialog<bool>(
        context: context,
        builder: (dialog) {
          final route = ModalRoute.of(dialog)!;
          if (!current() ||
              !identical(SecurityScope.maybeOf(dialog), security)) {
            scheduleMicrotask(() {
              if (route.isActive) route.navigator?.removeRoute(route);
            });
            return const SizedBox.shrink();
          }
          _review = route;
          final s = dialog.l10n;
          final details = [
            if (legacy)
              s.libraryCareLegacyJobScope
            else
              s.libraryCareClearJobScope,
            if (bookId == null)
              s.categoryRuleAllBooks
            else
              s.readingRuleBook(bookId),
            if (filters.$1 case final group?) group.label(s, queue.paused),
            if (filters.$2.trim().isNotEmpty)
              s.communityPair(s.search, filters.$2),
            s.bookFlowSelectionScope(jobs.length, visible.length),
            if (hidden > 0) s.libraryCareHiddenJobs(hidden),
            s.translationClearTasksHint,
          ];
          final title = legacy
              ? s.translationClearTasks
              : s.libraryCareClearJobCount(jobs.length);
          return AlertDialog(
            semanticLabel: title,
            content: SizedBox(
              width: 480,
              height: MediaQuery.sizeOf(dialog).height * .5,
              child: ListView.builder(
                primary: false,
                itemCount: jobs.length + 1,
                itemBuilder: (_, index) {
                  if (index == 0) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Semantics(
                          header: true,
                          child: Text(
                            title,
                            style: Theme.of(dialog).textTheme.titleLarge,
                          ),
                        ),
                        const SizedBox(height: Space.md),
                        Text(details.join('\n\n')),
                      ],
                    );
                  }
                  final task = jobs[index - 1];
                  return ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(_jobTitle(task, s)),
                    subtitle: Text(
                      s.communityPair(
                        s.readingRuleBook(task.bookId),
                        _JobGroup.of(task).label(s, queue.paused),
                      ),
                    ),
                  );
                },
              ),
            ),
            actions: [
              TextButton(
                autofocus: true,
                onPressed: () => Navigator.pop(dialog, false),
                child: Text(s.cancel),
              ),
              FilledButton(
                onPressed: () {
                  if (route.isCurrent &&
                      identical(_review, route) &&
                      current()) {
                    Navigator.pop(dialog, true);
                  }
                },
                child: Text(s.clear),
              ),
            ],
          );
        },
      );
    } finally {
      lifecycle.dispose();
      privacy.removeListener(watchAccess);
      if (mounted && scope == _scope) {
        _review = null;
        setState(() => _editing = false);
        _resumePolling();
      }
    }
    if (approved != true || !current() || !_current(scope, session)) return;
    await _syncQueue(
      action: TranslationAction.clear,
      reviewed: legacy ? null : jobs,
    );
  }

  // Call inside a state change. A native query cannot be stopped mid-read,
  // so let it finish and only start the newest pending request.
  void _requestSaved({bool delay = false, bool refresh = false}) {
    _debounce?.cancel();
    _readRevision++;
    if (refresh) {
      _legacy = null;
      _listingRevision++;
    }
    _failed = false;
    _tooLong =
        widget.savedRepository is SavedTranslationIndex &&
        !_showLegacy &&
        _query.runes.take(257).length > 256;
    _loading = !_locked && !_tooLong && (!_upgrade || _showLegacy);
    if (!_loading) return;
    if (delay) {
      _debounce = Timer(const Duration(milliseconds: 220), () {
        _debounce = null;
        unawaited(_readSaved());
      });
    } else {
      scheduleMicrotask(_readSaved);
    }
  }

  Future<void> _readSaved() async {
    if (_reading ||
        !_visible ||
        !_loading ||
        !_owns(_scope) ||
        _debounce?.isActive == true) {
      return;
    }
    _reading = true;
    final repository = widget.savedRepository;
    final bookId = widget.bookId;
    final scope = _scope;
    final request = _readRevision;
    final query = _query;
    final turning = _saved?.isNotEmpty == true && _requested != _offset;
    final session = _security?.coverSession;
    final labels = context.l10n;
    bool current() => _owns(scope) && request == _readRevision;
    try {
      final number = _chapterNumber(labels, query);
      var start = _requested;
      final List<SavedTranslationSummary> rows;
      final bool more;
      if (repository is SavedTranslationIndex && !_showLegacy) {
        final index = repository as SavedTranslationIndex;
        late List<SavedTranslationSummary> page;
        while (true) {
          page = await index.searchSaved(
            bookId: bookId,
            query: query,
            chapterNumber: number,
            offset: start,
            limit: _limit + 1,
          );
          if (!current() || !_visible) return;
          if (page.isNotEmpty || start == 0) break;
          // An edit can remove the final match. Try the preceding page, then
          // the first if a larger change emptied several pages at once.
          start = start == _requested ? (start - _limit).clamp(0, start) : 0;
        }
        rows = page.take(_limit).toList(growable: false);
        more = page.length > _limit;
      } else {
        // Preview repositories and the explicit read-only legacy view lack
        // server search. Reuse their one listing while the query changes.
        final listing = _listingRevision;
        final all = _legacy ?? await repository.list(bookId: bookId);
        // The listing is query independent. A keystroke during its read can
        // reuse it, but a refresh, deletion or new security scope cannot.
        if (!_owns(scope) || listing != _listingRevision) return;
        _legacy = all;
        if (!current() || !_visible) return;
        final term = query.toLowerCase();
        final matches = term.isEmpty
            ? all
            : all.where(
                (item) =>
                    item.title.toLowerCase().contains(term) ||
                    item.chapterIndex + 1 == number ||
                    item.sourceLang.toLowerCase() == term ||
                    item.targetLang.toLowerCase() == term,
              );
        var page = matches.skip(start).take(_limit + 1).toList();
        if (page.isEmpty && start > 0) {
          start = 0;
          page = matches.take(_limit + 1).toList();
        }
        more = page.length > _limit;
        if (more) page.removeLast();
        rows = page;
      }
      if (!current()) return;
      setState(() {
        _saved = rows;
        _displayedRevision = _listingRevision;
        _offset = _requested = start;
        _more = more;
        _loading = false;
      });
      // Move only after the requested page replaces the old one. A failed
      // page turn should leave the reader at the same chapter in the list.
      if (turning) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!current() || !_visible || !_current(scope, session)) return;
          final heading = _savedStart.currentContext;
          if (heading != null) unawaited(Scrollable.ensureVisible(heading));
        });
      }
    } catch (error) {
      if (!mounted || !current()) return;
      // Never retain an invalidated listing after a save, deletion, queue
      // update or host capability change. Only a page turn can roll back.
      if (turning &&
          _displayedRevision == _listingRevision &&
          error is! SavedTranslationIndexIssue &&
          _visible &&
          _current(scope, session)) {
        final page = _requested ~/ _limit + 1;
        setState(() {
          _loading = false;
          _requested = _offset;
        });
        final s = context.l10n;
        notify(
          context,
          s.communityPair(s.savedMediaPage(page), s.savedTranslationListFailed),
        );
        return;
      }
      setState(() {
        _loading = false;
        _upgrade = _upgrade || error == SavedTranslationIndexIssue.upgrade;
        _failed = !_upgrade || _showLegacy;
      });
    } finally {
      _reading = false;
      if (mounted && request != _readRevision && _loading) {
        unawaited(_readSaved());
      }
    }
  }

  void _reload() {
    if (!_owns(_scope)) return;
    setState(() => _requestSaved(refresh: true));
  }

  void _searchSaved(String value) {
    final query = value.trim();
    if (query == _query || !_owns(_scope)) return;
    setState(() {
      _query = query;
      _requested = 0;
      _saved = null;
      _requestSaved(delay: query.isNotEmpty);
    });
  }

  void _page(bool forward) {
    if (_loading || _deleting || !_owns(_scope)) return;
    if (forward ? !_more : _offset == 0) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _requested = _offset + (forward ? _limit : -_limit);
      _requestSaved();
    });
  }

  Future<void> _delete(SavedTranslationSummary item) async {
    final scope = _scope;
    final owner = widget.savedRepository;
    final security = _security;
    final session = security?.coverSession;
    if (_deleting ||
        _loading ||
        _readOnly ||
        !_current(scope, session) ||
        _saved?.contains(item) != true ||
        widget.bookId != null && widget.bookId != item.bookId) {
      return;
    }
    var revoked = false;
    bool available() =>
        !revoked &&
        _current(scope, session) &&
        identical(widget.savedRepository, owner);
    void watchAccess() {
      if (security?.sealed == true ||
          security?.session.adultLocked == true ||
          security?.coverSession != session) {
        revoked = true;
        if (scope == _scope) _dismissReview();
      }
    }

    var refresh = false;
    setState(() => _deleting = true);
    security?.addListener(watchAccess);
    try {
      final index = owner is SavedTranslationIndex
          ? owner as SavedTranslationIndex
          : null;
      final previewId = await index?.reviewDelete(item);
      if (!mounted || !available()) return;
      final labels = context.l10n;
      final approved = await confirmReaderAction(
        context,
        labels.savedTranslationDelete,
        [
          _savedTitle(labels, item.chapterIndex, item.title),
          _savedSummary(
            labels,
            item.sourceLang,
            item.targetLang,
            item.charCount,
          ),
          ?_savedTime(context, item.updatedAtMs),
        ].join('\n\n'),
        action: labels.delete,
        onRoute: (route) {
          if (scope == _scope && !revoked) {
            _review = route;
          } else {
            scheduleMicrotask(() {
              if (route.isActive) route.navigator?.removeRoute(route);
            });
          }
        },
      );
      if (!approved || !available()) return;
      if (index != null) {
        // The engine compares the exact reviewed version in its transaction.
        // Never retry this write through an older unguarded operation.
        await index.deleteReviewed(item, previewId!);
      } else {
        // Preview-only repositories retain the old in-memory contract.
        final current = await owner.load(
          item.bookId,
          item.chapterIndex,
          matching: false,
        );
        if (!available()) return;
        if (current == null || current.updatedAtMs != item.updatedAtMs) {
          throw SavedTranslationIndexIssue.changed;
        }
        await owner.delete(item.bookId, chapterIndex: item.chapterIndex);
      }
      refresh = true;
      if (mounted && available()) {
        notify(context, context.l10n.savedTranslationRemoved);
      }
    } catch (error) {
      if (!mounted || !available()) return;
      final s = context.l10n;
      if (error == SavedTranslationIndexIssue.upgrade) {
        _deleteUnsupported = true;
      } else if (error == SavedTranslationIndexIssue.changed) {
        refresh = true;
        notify(context, s.savedTranslationChanged);
      } else {
        notify(context, s.savedTranslationRemoveFailed);
      }
    } finally {
      security?.removeListener(watchAccess);
      if (mounted && scope == _scope) {
        _review = null;
        setState(() {
          _deleting = false;
          if (refresh || _queueChanged) _requestSaved(refresh: true);
          _queueChanged = false;
        });
      }
    }
  }

  Future<void> _open(
    int bookId,
    int chapterIndex, {
    SavedTranslationSummary? item,
    TranslationTask? job,
  }) async {
    final scope = _scope;
    if (!_foreground ||
        _deleting ||
        _editing ||
        _chapterRoute != null ||
        widget.bookId != null && widget.bookId != bookId ||
        item != null && (_loading || _saved?.contains(item) != true) ||
        job != null &&
            (!_tasks.contains(job) ||
                !job.saved ||
                job.status != TranslationTaskStatus.completed)) {
      return;
    }
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    bool available() =>
        mounted &&
        scope == _scope &&
        security?.sealed != true &&
        security?.session.adultLocked != true &&
        security?.coverSession == session;
    if (!_current(scope, session) || !available()) return;
    final repository = widget.savedRepository;
    var changed = false;
    final route = MaterialPageRoute<void>(
      builder: (context) {
        final current = SecurityScope.maybeOf(context);
        if (current != security || !available()) {
          return Scaffold(
            appBar: AppBar(),
            body: Center(
              child: Text(
                current?.session.adultLocked == true
                    ? context.l10n.sharingLocked
                    : context.l10n.savedTranslationLoadFailed,
              ),
            ),
          );
        }
        return _SavedChapterView(
          repository: repository,
          bookId: bookId,
          chapterIndex: chapterIndex,
          item: item,
          current: available,
          onChanged: () => changed = true,
        );
      },
    );
    _chapterRoute = route;
    try {
      await Navigator.of(context).push<void>(route);
    } finally {
      if (identical(_chapterRoute, route)) _chapterRoute = null;
      if (changed && available() && _current(scope, session)) _reload();
    }
  }

  Widget? _pager() {
    if (_saved == null ||
        (_upgrade && !_showLegacy) ||
        _failed ||
        _tooLong ||
        (!_more && _offset == 0)) {
      return null;
    }
    final s = context.l10n;
    final busy = _loading || _deleting;
    return SafeArea(
      top: false,
      child: Wrap(
        spacing: Space.md,
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (_offset > 0)
            TextButton(
              onPressed: busy ? null : () => _page(false),
              child: Text(s.optionsPrevious),
            ),
          Semantics(
            liveRegion: true,
            child: Text(s.savedMediaPage(_offset ~/ _limit + 1)),
          ),
          if (_more)
            TextButton(
              onPressed: busy ? null : () => _page(true),
              child: Text(s.next),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(context.l10n.savedTranslationTitle),
      actions: [
        IconButton(
          tooltip: context.l10n.refresh,
          onPressed: _editing || _locked || _deleting || _loading
              ? null
              : () {
                  if (_upgrade) {
                    _upgrade = _showLegacy = false;
                    _saved = null;
                    _requested = 0;
                  }
                  _deleteUnsupported = false;
                  _clearUnsupported = false;
                  _reload();
                  unawaited(_syncQueue());
                },
          icon: const Icon(Icons.refresh_rounded),
        ),
      ],
    ),
    bottomNavigationBar: _locked ? null : _pager(),
    body: SafeArea(
      child: _locked
          ? Center(child: Text(context.l10n.sharingLocked))
          : Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 680),
                child: Padding(
                  padding: Space.gutter,
                  child: CustomScrollView(
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    slivers: [
                      const SliverToBoxAdapter(
                        child: SizedBox(height: Space.page),
                      ),
                      if (_issue case final issue?)
                        SliverToBoxAdapter(
                          child: Semantics(
                            liveRegion: true,
                            child: ListTile(
                              title: Text(
                                context.l10n.translationQueueUnavailable,
                              ),
                              subtitle: Text(
                                translationIssueMessage(context.l10n, issue),
                              ),
                              trailing: IconButton(
                                tooltip: context.l10n.retry,
                                onPressed: _editing ? null : _syncQueue,
                                icon: const Icon(Icons.refresh_rounded),
                              ),
                            ),
                          ),
                        ),
                      ValueListenableBuilder<TranslationSnapshot?>(
                        valueListenable: _queue,
                        builder: (_, queue, _) => _queueSection(queue),
                      ),
                      SliverToBoxAdapter(
                        child: KeyedSubtree(
                          key: _savedStart,
                          child: SectionHeader(
                            context.l10n.savedTranslationChapters,
                          ),
                        ),
                      ),
                      _savedSection(),
                      const SliverToBoxAdapter(
                        child: SizedBox(height: Space.page),
                      ),
                    ],
                  ),
                ),
              ),
            ),
    ),
  );

  Widget _queueFilters(AppStrings s, bool paused) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _jobSearch,
          autocorrect: false,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
          textInputAction: TextInputAction.search,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            labelText: s.libraryCareJobSearch,
            prefixIcon: const Icon(Icons.search_rounded),
            suffixIcon: _jobSearch.text.isEmpty
                ? null
                : IconButton(
                    tooltip: s.clearSearch,
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => setState(_jobSearch.clear),
                  ),
          ),
        ),
        Wrap(
          spacing: Space.sm,
          children: [
            for (final group in _JobGroup.values)
              if (_counts.containsKey(group) || _group == group)
                FilterChip(
                  label: Text(
                    s.communityPair(
                      group.label(s, paused),
                      s.formatNumber(_counts[group] ?? 0),
                    ),
                  ),
                  selected: _group == group,
                  onSelected: (selected) =>
                      setState(() => _group = selected ? group : null),
                ),
          ],
        ),
      ],
    );
  }

  Widget _queueSection(TranslationSnapshot? queue) {
    if (queue == null) return const SliverToBoxAdapter();
    if (_tasks.isEmpty && !queue.paused) return const SliverToBoxAdapter();
    final strings = context.l10n;
    final title = SectionHeader(
      queue.paused
          ? strings.communityPair(
              strings.savedTranslationQueue,
              strings.savedTranslationPaused,
            )
          : strings.savedTranslationQueue,
      count: _tasks.length,
    );
    final disabled = _editing || _issue != null;
    final filters = (_group, _jobSearch.text);
    final query = _jobSearch.text.trim().toLowerCase();
    final filtered = _group != null || query.isNotEmpty;
    final chapter = _chapterNumber(strings, query);
    final tasks = _collapsed || !filtered
        ? _tasks
        : _tasks
              .where((task) {
                if (_group != null && _JobGroup.of(task) != _group) {
                  return false;
                }
                return query.isEmpty ||
                    chapter != null && task.chapterIndex == chapter - 1 ||
                    task.title.toLowerCase().contains(query);
              })
              .toList(growable: false);
    final clearable = !_collapsed && _canClearJobs && tasks.any(_canClear);
    final needsUpgrade =
        _clearUnsupported ||
        widget.service is! ReviewedTranslationQueue && !_legacyClear;
    final actions = [
      if (_tasks.isNotEmpty)
        IconButton(
          tooltip: strings.savedTranslationQueue,
          isSelected: !_collapsed,
          onPressed: () => setState(() => _collapsed = !_collapsed),
          icon: const Icon(Icons.expand_more_rounded),
          selectedIcon: const Icon(Icons.expand_less_rounded),
        ),
      if (queue.paused || _activeJobs)
        TextButton(
          onPressed: disabled
              ? null
              : () => _syncQueue(
                  action: queue.paused
                      ? TranslationAction.resume
                      : TranslationAction.pause,
                ),
          child: Text(
            queue.paused
                ? strings.libraryCareResumeJobs
                : strings.libraryCarePauseJobs,
          ),
        ),
      if (clearable && !needsUpgrade)
        TextButton(
          onPressed: disabled || _deleting
              ? null
              : () {
                  if (filters == (_group, _jobSearch.text)) {
                    _clear(queue, tasks);
                  }
                },
          child: Text(strings.clear),
        ),
    ];
    return SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              title,
              Wrap(alignment: WrapAlignment.end, children: actions),
              if (!_collapsed && (_tasks.length > 3 || filtered))
                _queueFilters(strings, queue.paused),
              if (clearable && needsUpgrade)
                Semantics(
                  liveRegion: true,
                  child: Text(strings.libraryCareClearJobsUpgrade),
                ),
            ],
          ),
        ),
        if (!_collapsed && tasks.isEmpty && filtered)
          SliverToBoxAdapter(
            child: Column(
              children: [
                Semantics(
                  liveRegion: true,
                  child: Text(strings.noResultsFound),
                ),
                TextButton(
                  onPressed: () => setState(() {
                    _group = null;
                    _jobSearch.clear();
                  }),
                  child: Text(strings.clearFilters),
                ),
              ],
            ),
          )
        else if (!_collapsed && tasks.isNotEmpty)
          SliverSettingsGroup(
            itemCount: tasks.length,
            itemBuilder: (_, i) => _taskTile(tasks[i], paused: queue.paused),
          ),
        const SliverToBoxAdapter(child: SizedBox(height: Space.section)),
      ],
    );
  }

  Widget _savedSection() {
    final s = context.l10n;
    final rows = _saved;
    final legacyPrompt = _upgrade && !_showLegacy;
    return SliverMainAxisGroup(
      slivers: [
        if (_readOnly)
          SliverToBoxAdapter(
            child: Semantics(
              liveRegion: true,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(s.savedTranslationUpgrade),
                  if (legacyPrompt)
                    TextButton(
                      onPressed: () => setState(() {
                        _showLegacy = true;
                        _saved = null;
                        _requested = 0;
                        _requestSaved(refresh: true);
                      }),
                      child: Text(s.savedTranslationLegacyList),
                    ),
                ],
              ),
            ),
          ),
        if (!legacyPrompt) ...[
          SliverToBoxAdapter(
            child: TextField(
              controller: _search,
              enabled: !_deleting,
              autocorrect: false,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
              textInputAction: TextInputAction.search,
              onChanged: _searchSaved,
              onSubmitted: (_) {
                if (_debounce?.isActive == true) {
                  setState(() => _requestSaved());
                }
              },
              decoration: InputDecoration(
                labelText: widget.savedRepository is SavedTranslationIndex
                    ? s.savedTranslationSearch
                    : s.searchChapters,
                errorText: _tooLong ? s.savedTranslationQueryLength : null,
                errorMaxLines: 3,
                prefixIcon: const Icon(Icons.search_rounded),
                suffixIcon: ValueListenableBuilder<TextEditingValue>(
                  valueListenable: _search,
                  builder: (context, value, _) => value.text.isEmpty
                      ? const SizedBox.shrink()
                      : IconButton(
                          tooltip: s.clearSearch,
                          icon: const Icon(Icons.close_rounded),
                          onPressed: () {
                            _search.clear();
                            _searchSaved('');
                          },
                        ),
                ),
              ),
            ),
          ),
          const SliverToBoxAdapter(child: SizedBox(height: Space.lg)),
          if (_loading || _deleting)
            const SliverToBoxAdapter(child: LoadingBar()),
          if (_failed)
            SliverToBoxAdapter(
              child: EmptyPanel(
                title: s.savedTranslationListFailed,
                message: s.savedTranslationStorageHint,
                action: TextButton(onPressed: _reload, child: Text(s.retry)),
              ),
            )
          else if (!_tooLong && rows != null)
            if (rows.isEmpty && _query.isNotEmpty)
              SliverToBoxAdapter(
                child: Semantics(
                  liveRegion: true,
                  child: Text(s.noResultsFound),
                ),
              )
            else
              _savedRows(rows),
        ],
      ],
    );
  }

  Widget _savedRows(List<SavedTranslationSummary> items) {
    if (items.isEmpty) {
      return SliverToBoxAdapter(
        child: SettingsGroup(
          children: [
            ListTile(
              leading: const Icon(Icons.translate_rounded),
              title: Text(context.l10n.savedTranslationEmpty),
              subtitle: Text(context.l10n.savedTranslationEmptyHint),
            ),
          ],
        ),
      );
    }
    final security = SecurityScope.maybeOf(context);
    final locked =
        security?.sealed == true || security?.session.adultLocked == true;
    final shared = widget.shared;
    final scope = _scope;
    final session = security?.coverSession;
    final enabled = !locked && !_loading && !_deleting;
    final canShare =
        shared != null &&
        enabled &&
        !_readOnly &&
        ReadingScope.maybeOf(context)?.incognito != true;
    return SliverSettingsGroup(
      itemCount: items.length,
      itemBuilder: (context, index) {
        final item = items[index];
        return ListTile(
          key: ValueKey((item.bookId, item.chapterIndex)),
          leading: const Icon(Icons.translate_rounded),
          title: MetadataLabel(
            _savedTitle(context.l10n, item.chapterIndex, item.title),
            maxLines: 2,
          ),
          subtitle: Text(
            _savedSummary(
              context.l10n,
              item.sourceLang,
              item.targetLang,
              item.charCount,
            ),
          ),
          onTap: enabled
              ? () {
                  if (_current(scope, session)) {
                    unawaited(
                      _open(item.bookId, item.chapterIndex, item: item),
                    );
                  }
                }
              : null,
          trailing: _readOnly
              ? null
              : PopupMenuButton<_SavedAction>(
                  tooltip: context.l10n.moreOptions,
                  enabled: enabled,
                  onSelected: (action) async {
                    if (!context.mounted ||
                        !_current(scope, session) ||
                        _deleting ||
                        _loading ||
                        _readOnly ||
                        _saved?.contains(item) != true) {
                      return;
                    }
                    if (action == _SavedAction.delete) {
                      await _delete(item);
                    } else if (shared != null &&
                        identical(shared, widget.shared) &&
                        ReadingScope.maybeOf(context)?.incognito != true) {
                      final choice = await openSharedChapter(
                        context,
                        repository: shared,
                        bookId: item.bookId,
                        chapterIndex: item.chapterIndex,
                        language: item.targetLang,
                      );
                      if (choice != null &&
                          !choice.provider &&
                          _current(scope, session) &&
                          identical(shared, widget.shared)) {
                        _reload();
                      }
                    }
                  },
                  itemBuilder: (context) => [
                    if (canShare)
                      PopupMenuItem(
                        value: _SavedAction.community,
                        child: Text(context.l10n.sharingTitle),
                      ),
                    PopupMenuItem(
                      value: _SavedAction.delete,
                      child: Text(context.l10n.savedTranslationDelete),
                    ),
                  ],
                ),
        );
      },
    );
  }

  String _jobTitle(TranslationTask task, [AppStrings? labels]) {
    final strings = labels ?? context.l10n;
    final index = task.chapterIndex;
    final title = task.title.trim();
    if (index == null) {
      return title.isEmpty ? strings.savedTranslationQueue : title;
    }
    final chapter = strings.savedTranslationChapter(index + 1);
    return title.isEmpty || title == chapter
        ? chapter
        : strings.communityPair(chapter, title);
  }

  Widget _taskTile(TranslationTask task, {required bool paused}) {
    final strings = context.l10n;
    final disabled = _editing || _issue != null;
    final retryable =
        task.chapterIndex != null &&
        (task.status == TranslationTaskStatus.failed ||
            task.status == TranslationTaskStatus.cancelled);
    final running = task.status == TranslationTaskStatus.running;
    final previous =
        !running &&
        task.status != TranslationTaskStatus.completed &&
        task.total > 0 &&
        task.done > 0;
    final subtitle = switch (task.status) {
      TranslationTaskStatus.queued =>
        paused
            ? strings.savedTranslationPaused
            : strings.savedTranslationQueued,
      TranslationTaskStatus.running =>
        task.total == 0
            ? strings.savedTranslationPreparing
            : strings.savedTranslationProgress(task.done, task.total),
      TranslationTaskStatus.completed =>
        task.saved ? strings.savedTranslationSaved : strings.completed,
      TranslationTaskStatus.failed => translationIssueMessage(
        strings,
        task.issue,
      ),
      TranslationTaskStatus.cancelled => strings.savedTranslationCancelled,
    };
    return ListTile(
      leading: Icon(switch (task.status) {
        TranslationTaskStatus.completed => Icons.check_circle_outline_rounded,
        TranslationTaskStatus.failed => Icons.error_outline_rounded,
        TranslationTaskStatus.cancelled => Icons.cancel_outlined,
        _ => Icons.schedule_rounded,
      }),
      title: Text(
        _jobTitle(task),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(subtitle),
          if (task.status == TranslationTaskStatus.failed)
            if (translationDiagnosticLabel(
                  httpStatus: task.httpStatus,
                  detail: task.detail,
                )
                case final diagnostic?)
              Text(
                diagnostic,
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: Theme.of(context).colorScheme.error),
              ),
          if (task.saved &&
              task.status == TranslationTaskStatus.completed &&
              task.chapterIndex != null)
            TextButton.icon(
              onPressed: _editing || _deleting
                  ? null
                  : () => _open(task.bookId, task.chapterIndex!, job: task),
              icon: const Icon(Icons.menu_book_outlined),
              label: Text(strings.libraryCareOpenSavedCopy),
            ),
          if (previous)
            Text(
              strings.libraryCarePriorProgress(
                strings.formatNumber(task.done),
                strings.formatNumber(task.total),
              ),
            ),
          if (running || previous)
            Padding(
              padding: const EdgeInsets.only(top: Space.xs),
              child: LinearProgressIndicator(
                value: task.total == 0
                    ? null
                    : (task.done / task.total).clamp(0.0, 1.0).toDouble(),
              ),
            ),
          if (retryable || task.issue == TranslationIssue.interrupted)
            Wrap(
              children: [
                if (retryable)
                  TextButton(
                    onPressed: disabled ? null : () => _retry(task),
                    child: Text(
                      task.issue == TranslationIssue.stale
                          ? strings.libraryCareReviewJob
                          : strings.retry,
                    ),
                  ),
                if (task.issue == TranslationIssue.interrupted)
                  TextButton(
                    onPressed: disabled ? null : () => _dismiss(task),
                    child: Text(strings.remove),
                  ),
              ],
            ),
        ],
      ),
      trailing: task.isActive
          ? IconButton(
              tooltip: context.l10n.cancel,
              icon: const Icon(Icons.close_rounded),
              onPressed: disabled
                  ? null
                  : () => _syncQueue(
                      action: TranslationAction.cancel,
                      id: task.id,
                    ),
            )
          : null,
    );
  }
}

enum _SavedAction { community, delete }
