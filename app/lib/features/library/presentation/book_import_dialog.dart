import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/motion.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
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
}) async {
  final saved = <int, Book>{};
  Future<void>? work;
  var closed = false;
  final chosenId = await showDialog<int>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _ImportDialog(
      selection: selection,
      allowOpen: onOpen != null,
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
  final chosen = saved[chosenId];
  if (chosen != null && onOpen != null && context.mounted && current() &&
      ModalRoute.isCurrentOf(context) != false) {
    onOpen(chosen);
  }
  return saved.values.toList(growable: false);
}

enum _ImportPhase { running, pausing, paused, stopping, done }

typedef _Result = ({
  int index,
  String? name,
  Book? book,
  BookImportIssue? issue,
  bool duplicate,
});

class _ImportDialog extends StatefulWidget {
  const _ImportDialog({
    required this.selection,
    required this.allowOpen,
    required this.current,
    required this.onImported,
    required this.onRun,
  });

  final PickedBooks selection;
  final bool allowOpen;
  final bool Function() current;
  final ValueChanged<Book> onImported;
  final ValueChanged<Future<void>> onRun;

  @override
  State<_ImportDialog> createState() => _ImportDialogState();
}

class _ImportDialogState extends State<_ImportDialog> with WidgetsBindingObserver {
  final _failed = <_Result>[];
  final _saved = <_Result>[];
  final _skipped = <({int index, String? name})>[];
  final _omit = <int>{};
  final _bookIds = <int>{};
  // Positions measure progress. Picker indices identify one-shot documents.
  late final _order = List<int>.generate(widget.selection.count, (i) => i);
  int? _priority;
  _ImportPhase _phase = _ImportPhase.running;
  int _next = 0;
  bool _working = false;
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
    _foreground = binding.lifecycleState == null ||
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
    if (!widget.current()) _stop();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _launch() {
    if (_working || !_active) return;
    _working = true;
    widget.onRun(_run());
  }

  void _stop() {
    if (!mounted || !_active || _stopping) return;
    setState(() => _phase = _ImportPhase.stopping);
    _launch();
  }

  void _resume() {
    if (!_paused || !_interactive || _working || _omit.length == _order.length - _next) return;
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
        if (!current() || !remaining.contains(index) || _omit.contains(index)) return;
        setState(() => _priority = index);
      },
    );
  }

  static final _unsafeName = RegExp(r'[/\\:\x00-\x1f\x7f-\x9f\u2028-\u202e\u2066-\u2069]');

  String? _name(int index) {
    try {
      final name = widget.selection.displayName(index)?.trim();
      if (name == null || name.isEmpty || _unsafeName.hasMatch(name)) return null;
      return name;
    } catch (_) {
      return null;
    }
  }

  Future<void> _run() async {
    final selection = widget.selection;
    final onImported = widget.onImported;
    while (_next < selection.count && _current && !_stopping) {
      if (_phase == _ImportPhase.pausing || !_interactive) {
        _working = false;
        setState(() => _phase = _ImportPhase.paused);
        return;
      }
      final index = _order[_next];
      final name = _name(index);
      if (_omit.remove(index)) {
        _skipped.add((index: index, name: name));
        setState(() => _next++);
        continue;
      }
      Book? book;
      BookImportIssue? issue;
      try {
        book = await selection.importAt(index, () => _current);
        if (book == null) {
          _skipped.add((index: index, name: name));
          _next++;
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
        name: book == null || duplicate ? name : null,
        book: book,
        issue: issue,
        duplicate: duplicate,
      );
      setState(() => (book == null ? _failed : _saved).add(result));
      // Let the progress, Stop and Back controls run between short imports.
      if (_phase == _ImportPhase.running && _foreground && _next < selection.count) {
        await WidgetsBinding.instance.endOfFrame;
      }
    }
    if (_current) {
      for (final index in _order.skip(_next)) {
        _skipped.add((index: index, name: _name(index)));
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
      if (mounted) setState(() => _phase = _ImportPhase.done);
    }
  }

  void _finish([int? id]) {
    if (!mounted || _closing || _active || _route?.isCurrent != true) return;
    if (id != null && (!_interactive || !widget.allowOpen || !_bookIds.contains(id))) {
      return;
    }
    _closing = true;
    Navigator.pop<int>(context, id);
  }

  Widget _row(BuildContext context, int index) {
    final s = context.l10n;
    if (index >= _failed.length + _saved.length) {
      final skipped = _skipped[index - _failed.length - _saved.length];
      return ListTile(
        leading: const Icon(Icons.skip_next_rounded),
        title: Text(
          skipped.name ?? s.appHomeImportFile(s.formatNumber(skipped.index + 1)),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: Text(s.bookFlowImportSkipped),
      );
    }
    final result = index < _failed.length
        ? _failed[index]
        : _saved[index - _failed.length];
    final book = result.book;
    final failed = book == null;
    final canOpen = widget.allowOpen && !_active && book != null &&
        result.issue == null && book.id > 0 && book.id <= 0xffffffff;
    final name = result.name;
    final file = name == null || name.isEmpty
        ? s.appHomeImportFile(s.formatNumber(result.index + 1))
        : name;
    return ListTile(
      leading: Icon(
        failed
            ? Icons.error_outline_rounded
            : result.duplicate
            ? Icons.file_copy_outlined
            : Icons.check_circle_outline_rounded,
        color: failed ? Theme.of(context).colorScheme.error : null,
      ),
      title: Text(
        book == null || result.duplicate ? file : book.title,
        maxLines: failed ? null : 2,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        result.duplicate
            ? [s.inLibrary, book!.title].join('\n')
            : book != null
            ? s.appHomeChapters(book.count)
            : result.issue != null
            ? importIssueMessage(s, result.issue!)
            : s.appHomeImportFailedFile,
      ),
      trailing: canOpen
          ? IconButton(
              tooltip: s.bookOpen,
              icon: const Icon(Icons.menu_book_outlined),
              onPressed: () => _finish(book.id),
            )
          : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final total = widget.selection.count;
    final completed = _saved.length + _failed.length;
    final skipped = _skipped.length;
    final remaining = total - _next;
    final included = remaining - _omit.length;
    final running = _active && !_paused;
    final stopped = !_active && remaining > 0;
    final duplicates = _saved.length - _bookIds.length;
    final visible = _interactive;
    final canPause = visible && _phase == _ImportPhase.running && remaining > 1;
    final pausing = _phase == _ImportPhase.pausing;
    return PopScope<int>(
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
                      ? _active ? s.appHomeImportBooks : s.appHomeImportStopped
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
                  itemCount: 1 + (running ? 0 : completed + skipped),
                  itemBuilder: (context, index) {
                    if (index > 0) {
                      if (!_interactive) return const SizedBox.shrink();
                      return _row(context, index - 1);
                    }
                    return Padding(
                      padding: const EdgeInsets.all(Space.lg),
                      child: Semantics(
                        liveRegion: true,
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
                              Text(
                                s.appHomeImportSummary(
                                  s.formatNumber(_bookIds.length),
                                  s.formatNumber(_failed.length),
                                  s.formatNumber(skipped),
                                ),
                              ),
                              if (duplicates > 0)
                                ListTile(
                                  contentPadding: EdgeInsets.zero,
                                  leading: const Icon(Icons.file_copy_outlined),
                                  title: Text(s.chapterFilterDuplicates),
                                  trailing: Text(s.formatNumber(duplicates)),
                                ),
                              if (_failed.isNotEmpty || skipped > 0) ...[
                                const SizedBox(height: Space.sm),
                                Text(s.bookFlowImportRetryHint),
                              ],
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
                    if (!_active)
                      FilledButton(
                        onPressed: _finish,
                        child: Text(s.close),
                      )
                    else if (_paused && visible) ...[
                      TextButton(
                        onPressed: () {
                          if (_paused && _interactive) _stop();
                        },
                        child: Text(s.bookFlowImportFinish),
                      ),
                      FilledButton(
                        onPressed: included > 0 ? _resume : null,
                        child: Text(remaining > 1 ? s.bookFlowResumeImports(included) : s.resume),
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
                            if (_interactive && _phase == _ImportPhase.running) {
                              setState(() => _phase = _ImportPhase.pausing);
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
