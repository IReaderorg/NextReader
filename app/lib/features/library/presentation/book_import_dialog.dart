import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/motion.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../platform/platform_services.dart';
import '../../security/security_controller.dart';
import '../domain/library.dart';
import 'epub_transfer_sheet.dart';

part 'book_import_pending.dart';

/// The picker grants access to the selected documents, not a folder.
/// Process them one at a time and retain only summaries and typed failures.
/// [onOpen] records the user's choice for the caller to open after filing.
Future<List<Book>> importPickedBooks(
  BuildContext context,
  PickedBooks selection, {
  required bool Function() current,
  ValueChanged<Book>? onOpen,
  VoidCallback? onPickAgain,
}) async {
  final saved = <int, Book>{};
  Future<void>? work;
  var closed = false;
  final choice = await showDialog<_ImportChoice>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _ImportDialog(
      selection: selection,
      allowOpen: onOpen != null,
      allowPickAgain: onPickAgain != null,
      current: () => !closed && current(),
      onImported: (book) => saved.putIfAbsent(book.id, () => book),
      onRun: (run) => work = run,
    ),
  );
  // Forced route removal can bypass Back. Wait for staging to settle before
  // the caller releases the picker and files the completed books.
  closed = true;
  await work;
  // Duplicate rows refer to the same book that will be filed by the caller.
  if (choice != null &&
      context.mounted &&
      current() &&
      ModalRoute.isCurrentOf(context) != false) {
    if (choice.pickAgain) {
      onPickAgain?.call();
    } else if (saved[choice.id] case final chosen?) {
      onOpen?.call(chosen);
    }
  }
  return saved.values.toList(growable: false);
}

typedef _ImportChoice = ({int? id, bool pickAgain});

enum _ImportPhase { running, pausing, paused, stopping, done }

enum _Outcome { failed, saved, duplicate, skipped }

typedef _Result = ({
  int index,
  String? name,
  Book? book,
  BookImportIssue? issue,
  _Outcome outcome,
});

class _ImportDialog extends StatefulWidget {
  const _ImportDialog({
    required this.selection,
    required this.allowOpen,
    required this.allowPickAgain,
    required this.current,
    required this.onImported,
    required this.onRun,
  });

  final PickedBooks selection;
  final bool allowOpen;
  final bool allowPickAgain;
  final bool Function() current;
  final ValueChanged<Book> onImported;
  final ValueChanged<Future<void>> onRun;

  @override
  State<_ImportDialog> createState() => _ImportDialogState();
}

class _ImportDialogState extends State<_ImportDialog>
    with WidgetsBindingObserver {
  final _failed = <_Result>[];
  final _saved = <_Result>[];
  final _skipped = <_Result>[];
  final _search = TextEditingController();
  _Outcome? _filter;
  final _omit = <int>{};
  final _bookIds = <int>{};
  // Positions measure progress. Picker indices identify one-shot documents.
  late final _order = List<int>.generate(widget.selection.count, (i) => i);
  int? _priority;
  _ImportPhase _phase = _ImportPhase.running;
  int _next = 0;
  bool _working = false;
  bool _resumeRequested = false;
  bool _closing = false;
  bool _foreground = true;
  ModalRoute<dynamic>? _route;

  bool get _active => _phase != _ImportPhase.done;
  bool get _paused => _phase == _ImportPhase.paused;
  bool get _stopping => _phase == _ImportPhase.stopping;
  bool get _current => mounted && _route?.isActive == true && widget.current();
  bool get _interactive => _foreground && _current && _route?.isCurrent == true;

  @override
  void initState() {
    super.initState();
    final binding = WidgetsBinding.instance;
    binding.addObserver(this);
    _foreground =
        binding.lifecycleState == null ||
        binding.lifecycleState == AppLifecycleState.resumed;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_paused) _launch();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
    SecurityScope.maybeOf(context);
    if (!widget.current()) scheduleMicrotask(_stop);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    setState(() {
      _foreground = state == AppLifecycleState.resumed;
      if (!_foreground && _phase == _ImportPhase.running) {
        _phase = _ImportPhase.pausing;
      }
    });
    if (!widget.current()) {
      _stop();
    } else if (_resumeRequested && _interactive) {
      _resumeRequested = false;
      _resume();
    }
  }

  @override
  void dispose() {
    if (_active) unawaited(operationNotifications.clear('import'));
    WidgetsBinding.instance.removeObserver(this);
    _search.dispose();
    super.dispose();
  }

  void _launch() {
    if (_working || !_active) return;
    _working = true;
    widget.onRun(_run());
  }

  void _stop() {
    if (!mounted || !_active || _stopping) return;
    _resumeRequested = false;
    setState(() => _phase = _ImportPhase.stopping);
    unawaited(operationNotifications.clear('import'));
    _launch();
  }

  void _pause() {
    if (_phase != _ImportPhase.running || !_current) return;
    setState(() => _phase = _ImportPhase.pausing);
  }

  void _resume() {
    if (!_paused ||
        !_interactive ||
        _working ||
        _omit.length == _order.length - _next) {
      return;
    }
    final priority = _priority;
    if (priority != null) {
      final position = _order.indexOf(priority, _next);
      if (position > _next && !_omit.contains(priority)) {
        _order.insert(_next, _order.removeAt(position));
      }
      _priority = null;
    }
    setState(() => _phase = _ImportPhase.running);
    _launch();
  }

  Widget _pending() {
    final start = _next;
    final priority = _priority;
    final remaining = [
      ?priority,
      for (final index in _order.skip(start))
        if (index != priority) index,
    ];
    bool current() => _paused && !_working && _interactive && start == _next;
    return _PendingReview(
      progress: start == 0 ? null : _summary(context.l10n),
      remaining: remaining,
      omitted: _omit,
      name: _name,
      onInclude: (indices, include) {
        if (!current()) return;
        setState(() {
          if (include) {
            _omit.removeAll(indices);
          } else {
            _omit.addAll(indices);
            if (_omit.contains(_priority)) _priority = null;
          }
        });
      },
      onNext: (index) {
        if (!current() || !remaining.contains(index) || _omit.contains(index)) {
          return;
        }
        setState(() => _priority = index);
      },
    );
  }

  static final _unsafeName = RegExp(
    r'[/\\:\x00-\x1f\x7f-\x9f\u2028-\u202e\u2066-\u2069]',
  );

  String? _name(int index) {
    try {
      final name = widget.selection.displayName(index)?.trim();
      if (name == null || name.isEmpty || _unsafeName.hasMatch(name)) {
        return null;
      }
      return name;
    } catch (_) {
      return null;
    }
  }

  void _skip(int index, String? name) {
    _skipped.add((
      index: index,
      name: name,
      book: null,
      issue: null,
      outcome: _Outcome.skipped,
    ));
  }

  Future<void> _run() async {
    final selection = widget.selection;
    final onImported = widget.onImported;
    final labels = mounted ? context.l10n : null;
    OperationControls? buttons({required bool paused}) {
      if (labels == null || _stopping || !_current) return null;
      return OperationControls(
        pause: paused || selection.count - _next <= 1
            ? null
            : (
                label: labels.bookFlowImportPauseAfter,
                run: () async {
                  if (!_current ||
                      _phase != _ImportPhase.running ||
                      selection.count - _next <= 1) {
                    return false;
                  }
                  _pause();
                  return true;
                },
              ),
        resume: !paused
            ? null
            : (
                label: labels.resume,
                run: () async {
                  if (!_current ||
                      !_paused ||
                      _working ||
                      _route?.isCurrent != true ||
                      _omit.length == _order.length - _next) {
                    return false;
                  }
                  // The document provider stays foreground-only. A notification
                  // shade can temporarily make the activity inactive.
                  if (_interactive) {
                    _resume();
                  } else {
                    _resumeRequested = true;
                  }
                  return true;
                },
              ),
        cancel: (
          label: labels.cancel,
          run: () async {
            if (!_current || !_active || _stopping) return false;
            _stop();
            return true;
          },
        ),
      );
    }

    final running = buttons(paused: false);
    if (labels != null && selection.count > 0 && !_stopping && _current) {
      unawaited(
        operationNotifications.report(
          OperationNotice(
            id: 'import',
            kind: OperationKind.bookImport,
            status: OperationStatus.running,
            controls: running,
            channel: labels.appHomeImportBooks,
            title: labels.appHomeImportBooks,
            completed: _next,
            total: selection.count,
          ),
        ),
      );
    }
    while (_next < selection.count && _current && !_stopping) {
      if (_phase == _ImportPhase.pausing || !_interactive) {
        _working = false;
        if (labels != null) {
          unawaited(
            operationNotifications.report(
              OperationNotice(
                id: 'import',
                kind: OperationKind.bookImport,
                status: OperationStatus.paused,
                controls: buttons(paused: true),
                channel: labels.appHomeImportBooks,
                title: labels.appHomeImportBooks,
                completed: _next,
                total: selection.count,
              ),
            ),
          );
        }
        setState(() => _phase = _ImportPhase.paused);
        return;
      }
      final index = _order[_next];
      final name = _name(index);
      if (_omit.remove(index)) {
        _skip(index, name);
        setState(() => _next++);
        continue;
      }
      Book? book;
      BookImportIssue? issue;
      try {
        book = await selection.importAt(index, () => _current);
        if (book == null) {
          if (!_current) break;
          _skip(index, name ?? _name(index));
          _next++;
          // A cancelled read consumes this index. Let the user decide what
          // to do with the other grants without automatically staging one.
          if (!_stopping && _next < selection.count) {
            _phase = _ImportPhase.pausing;
            continue;
          }
          break;
        }
        onImported(book);
      } on BookImportFailure catch (failure) {
        issue = failure.issue;
      } catch (_) {
        // Paths, provider errors and private document content stay out of UI.
      }
      if (!_current) break;
      _next++;
      final duplicate = book != null && !_bookIds.add(book.id);
      final result = (
        index: index,
        // Some providers only supply a safe display name after staging.
        name: name ?? _name(index),
        book: book,
        issue: issue,
        outcome: book == null
            ? _Outcome.failed
            : duplicate
            ? _Outcome.duplicate
            : _Outcome.saved,
      );
      setState(() => (book == null ? _failed : _saved).add(result));
      if (labels != null && !_stopping && _next < selection.count) {
        unawaited(
          operationNotifications.report(
            OperationNotice(
              id: 'import',
              kind: OperationKind.bookImport,
              status: OperationStatus.running,
              controls: selection.count - _next == 1
                  ? buttons(paused: false)
                  : running,
              channel: labels.appHomeImportBooks,
              title: labels.appHomeImportBooks,
              detail:
                  '${labels.formatNumber(_next)}/${labels.formatNumber(selection.count)}',
              completed: _next,
              total: selection.count,
            ),
          ),
        );
      }
      // Let the progress, Stop and Back controls run between short imports.
      if (_phase == _ImportPhase.running &&
          _foreground &&
          _next < selection.count) {
        await WidgetsBinding.instance.endOfFrame;
      }
    }
    if (_current) {
      for (final index in _order.skip(_next)) {
        _skip(index, _name(index));
      }
    }
    // Drop provider and Blob handles before leaving the summary open.
    // The host also calls this idempotent cleanup if the route is removed.
    try {
      await selection.release();
    } catch (_) {
      // The owner also releases the selection in finally. A provider cleanup
      // error must not discard books that were already committed.
    } finally {
      _working = false;
      if (labels != null) {
        if (_stopping || !_current) {
          unawaited(operationNotifications.clear('import'));
        } else if (_saved.isEmpty && _failed.isNotEmpty) {
          unawaited(
            operationNotifications.report(
              OperationNotice(
                id: 'import',
                kind: OperationKind.bookImport,
                status: OperationStatus.failed,
                channel: labels.appHomeImportBooks,
                title: labels.appHomeImportFailed,
              ),
            ),
          );
        } else {
          unawaited(
            operationNotifications.report(
              OperationNotice(
                id: 'import',
                kind: OperationKind.bookImport,
                status: OperationStatus.completed,
                channel: labels.appHomeImportBooks,
                title: labels.appHomeImportDone,
                detail: labels.appHomeImportSummary(
                  labels.formatNumber(_bookIds.length),
                  labels.formatNumber(_failed.length),
                  labels.formatNumber(_skipped.length),
                ),
              ),
            ),
          );
        }
      }
      if (mounted) setState(() => _phase = _ImportPhase.done);
    }
  }

  void _finish({int? id, bool pickAgain = false}) {
    if (!mounted || _closing || _active || _route?.isCurrent != true) return;
    if (id != null &&
        (!_interactive || !widget.allowOpen || !_bookIds.contains(id))) {
      return;
    }
    if (pickAgain &&
        (!_interactive ||
            !widget.allowPickAgain ||
            id != null ||
            _failed.isEmpty && _skipped.isEmpty)) {
      return;
    }
    _closing = true;
    Navigator.pop<_ImportChoice>(context, (id: id, pickAgain: pickAgain));
  }

  Widget _summary(AppStrings s) {
    final duplicates = _saved.length - _bookIds.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          s.appHomeImportSummary(
            s.formatNumber(_bookIds.length),
            s.formatNumber(_failed.length),
            s.formatNumber(_skipped.length),
          ),
        ),
        if (duplicates > 0)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.file_copy_outlined),
            title: Text(s.chapterFilterDuplicates),
            trailing: Text(s.formatNumber(duplicates)),
          ),
      ],
    );
  }

  bool _matches(_Result result, AppStrings s, String query) {
    if (_filter != null && result.outcome != _filter) return false;
    return query.isEmpty ||
        result.name?.toLowerCase().contains(query) == true ||
        result.book?.title.toLowerCase().contains(query) == true ||
        s
            .appHomeImportFile(s.formatNumber(result.index + 1))
            .toLowerCase()
            .contains(query);
  }

  Widget _row(BuildContext context, _Result result) {
    final s = context.l10n;
    final book = result.book;
    final failed = result.outcome == _Outcome.failed;
    final duplicate = result.outcome == _Outcome.duplicate;
    final canOpen =
        widget.allowOpen &&
        !_active &&
        book != null &&
        result.issue == null &&
        book.id > 0 &&
        book.id <= 0xffffffff;
    final ordinal = s.appHomeImportFile(s.formatNumber(result.index + 1));
    final file = result.name ?? ordinal;
    return ListTile(
      key: ValueKey(result.index),
      leading: Icon(switch (result.outcome) {
        _Outcome.failed => Icons.error_outline_rounded,
        _Outcome.saved => Icons.check_circle_outline_rounded,
        _Outcome.duplicate => Icons.file_copy_outlined,
        _Outcome.skipped => Icons.skip_next_rounded,
      }, color: failed ? Theme.of(context).colorScheme.error : null),
      title: Text(
        book == null || duplicate ? file : book.title,
        maxLines: failed ? null : 2,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        [
          if (result.name != null || book != null && !duplicate) ordinal,
          if (result.outcome == _Outcome.saved && result.name != null) file,
          switch (result.outcome) {
            _Outcome.skipped => s.bookFlowImportSkipped,
            _Outcome.duplicate => [s.inLibrary, book!.title].join('\n'),
            _Outcome.saved => s.appHomeChapters(book!.count),
            _Outcome.failed =>
              result.issue == null
                  ? s.appHomeImportFailedFile
                  : importIssueMessage(s, result.issue!),
          },
        ].join('\n'),
      ),
      trailing: canOpen
          ? IconButton(
              tooltip: s.bookOpen,
              icon: const Icon(Icons.menu_book_outlined),
              onPressed: () {
                if (_interactive &&
                    _matches(result, s, _search.text.trim().toLowerCase())) {
                  _finish(id: book.id);
                }
              },
            )
          : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final total = widget.selection.count;
    final remaining = total - _next;
    final included = remaining - _omit.length;
    final running = _active && !_paused;
    final stopped = !_active && remaining > 0;
    final visible = _interactive;
    final query = _search.text.trim().toLowerCase();
    final results = visible && !_active
        ? [..._failed, ..._saved, ..._skipped]
        : const <_Result>[];
    final outcomes = {for (final row in results) row.outcome};
    final shown = [
      for (final row in results)
        if (_matches(row, s, query)) row,
    ];
    final canPause = visible && _phase == _ImportPhase.running && remaining > 1;
    final pausing = _phase == _ImportPhase.pausing;
    return PopScope<_ImportChoice>(
      canPop: !_active,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _stop();
      },
      child: Dialog(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480, maxHeight: 560),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.all(Space.lg),
                child: Text(
                  !visible
                      ? _active
                            ? s.appHomeImportBooks
                            : s.appHomeImportStopped
                      : _paused
                      ? s.bookFlowImportPaused
                      : running
                      ? s.appHomeImportBooks
                      : stopped
                      ? s.appHomeImportStopped
                      : s.appHomeImportDone,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              if (running && visible) LoadingBar(value: _next / total),
              if (visible && _paused)
                Flexible(child: _pending())
              else if (visible)
                Flexible(
                  child: ListView.builder(
                    key: ValueKey(running ? 'running' : 'summary'),
                    shrinkWrap: running,
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    itemCount: 1 + shown.length,
                    itemBuilder: (context, index) {
                      if (index > 0) {
                        if (!_interactive) return const SizedBox.shrink();
                        return _row(context, shown[index - 1]);
                      }
                      return Padding(
                        padding: const EdgeInsets.all(Space.lg),
                        child: Semantics(
                          liveRegion: running,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (running)
                                Text(
                                  _stopping || remaining == 0
                                      ? s.appHomeImportStopping
                                      : pausing
                                      ? s.bookFlowImportPausing
                                      : s.appHomeImportProgress(
                                          s.formatNumber(_next + 1),
                                          s.formatNumber(total),
                                        ),
                                )
                              else ...[
                                _summary(s),
                                if (_failed.isNotEmpty ||
                                    _skipped.isNotEmpty) ...[
                                  const SizedBox(height: Space.sm),
                                  Text(s.bookFlowImportRetryHint),
                                ],
                                if (results.length > 3) ...[
                                  const SizedBox(height: Space.md),
                                  _ImportSearch(
                                    controller: _search,
                                    label: s.search,
                                    onChanged: () => setState(() {}),
                                  ),
                                ],
                                if (outcomes.length > 1) ...[
                                  const SizedBox(height: Space.sm),
                                  Wrap(
                                    spacing: Space.sm,
                                    children: [
                                      for (final option in <_Outcome?>[
                                        null,
                                        ...outcomes,
                                      ])
                                        ChoiceChip(
                                          label: Text(switch (option) {
                                            null => s.all,
                                            _Outcome.failed =>
                                              s.downloadFilterFailed,
                                            _Outcome.saved => s.inLibrary,
                                            _Outcome.duplicate =>
                                              s.chapterFilterDuplicates,
                                            _Outcome.skipped =>
                                              s.bookFlowImportSkipped,
                                          }),
                                          selected: _filter == option,
                                          onSelected: (_) =>
                                              setState(() => _filter = option),
                                        ),
                                    ],
                                  ),
                                ],
                                if (_filter != null || query.isNotEmpty)
                                  Semantics(
                                    liveRegion: true,
                                    child: Text(
                                      shown.isEmpty
                                          ? s.noMatchesFound
                                          : s.libraryCareReviewCount(
                                              s.formatNumber(shown.length),
                                              s.formatNumber(results.length),
                                            ),
                                    ),
                                  ),
                              ],
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
              Padding(
                padding: const EdgeInsets.all(Space.sm),
                child: OverflowBar(
                  alignment: MainAxisAlignment.end,
                  overflowAlignment: OverflowBarAlignment.end,
                  spacing: Space.sm,
                  children: [
                    if (!_active &&
                        visible &&
                        widget.allowPickAgain &&
                        (_failed.isNotEmpty || _skipped.isNotEmpty))
                      TextButton.icon(
                        onPressed: () => _finish(pickAgain: true),
                        icon: const Icon(Icons.folder_open_outlined),
                        label: Text(s.appHomeImportBooks),
                      ),
                    if (!_active)
                      FilledButton(onPressed: _finish, child: Text(s.close))
                    else if (_paused && visible) ...[
                      TextButton(
                        onPressed: () {
                          if (_paused && _interactive) _stop();
                        },
                        child: Text(s.bookFlowImportFinish),
                      ),
                      FilledButton(
                        onPressed: included > 0 ? _resume : null,
                        child: Text(
                          remaining > 1
                              ? s.bookFlowResumeImports(included)
                              : s.resume,
                        ),
                      ),
                    ] else if (visible && !_stopping && remaining > 1) ...[
                      TextButton(
                        onPressed: () {
                          if (!_paused && _interactive) _stop();
                        },
                        child: Text(s.appHomeImportStop),
                      ),
                      if (canPause)
                        FilledButton.tonal(
                          onPressed: () {
                            if (_interactive &&
                                _phase == _ImportPhase.running) {
                              _pause();
                            }
                          },
                          child: Text(s.bookFlowImportPauseAfter),
                        ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
