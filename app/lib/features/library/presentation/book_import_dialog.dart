import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/motion.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../domain/library.dart';
import 'epub_transfer_sheet.dart';

/// The picker grants access to the selected documents, not a folder.
/// Process them one at a time and retain only summaries and typed failures.
Future<List<Book>> importPickedBooks(
  BuildContext context,
  PickedBooks selection, {
  required bool Function() current,
}) async {
  final saved = <Book>[];
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _ImportDialog(
      selection: selection,
      current: current,
      onImported: saved.add,
    ),
  );
  return saved;
}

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
    required this.current,
    required this.onImported,
  });

  final PickedBooks selection;
  final bool Function() current;
  final ValueChanged<Book> onImported;

  @override
  State<_ImportDialog> createState() => _ImportDialogState();
}

class _ImportDialogState extends State<_ImportDialog> {
  final _failed = <_Result>[];
  final _saved = <_Result>[];
  final _bookIds = <int>{};
  bool _active = true;
  bool _stopping = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_run());
    });
  }

  void _stop() {
    if (_active && !_stopping) setState(() => _stopping = true);
  }

  Future<void> _run() async {
    final selection = widget.selection;
    bool current() => mounted && widget.current();
    for (var index = 0; index < selection.count; index++) {
      if (_stopping || !current()) break;
      Book? book;
      BookImportIssue? issue;
      try {
        book = await selection.importAt(index, current);
        if (book == null) break;
        if (!mounted) return;
        widget.onImported(book);
      } on BookImportFailure catch (failure) {
        issue = failure.issue;
      } catch (_) {
        // Paths, provider errors and private document content stay out of UI.
      }
      if (!mounted) return;
      if (!current()) break;
      final duplicate = book != null && !_bookIds.add(book.id);
      final name = book == null || duplicate ? selection.displayName(index) : null;
      final result = (
        index: index,
        name: name,
        book: book,
        issue: issue,
        duplicate: duplicate,
      );
      setState(() => (book == null ? _failed : _saved).add(result));
      // Let the progress, Stop and Back controls run between short imports.
      if (!_stopping && index + 1 < selection.count) {
        await WidgetsBinding.instance.endOfFrame;
      }
    }
    // Drop provider and Blob handles before leaving the summary open.
    // The host also calls this idempotent cleanup if the route is removed.
    try {
      await selection.release();
    } finally {
      if (mounted) setState(() => _active = false);
    }
  }

  Widget _row(BuildContext context, int index) {
    final s = context.l10n;
    final result = index < _failed.length
        ? _failed[index]
        : _saved[index - _failed.length];
    final book = result.book;
    final failed = book == null;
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
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final total = widget.selection.count;
    final completed = _saved.length + _failed.length;
    final skipped = total - completed;
    final running = _active && skipped > 0;
    final stopped = !_active && skipped > 0;
    final duplicates = _saved.length - _bookIds.length;
    return PopScope<void>(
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
                  running
                      ? s.appHomeImportBooks
                      : stopped
                      ? s.appHomeImportStopped
                      : s.appHomeImportDone,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              if (running) LoadingBar(value: completed / total),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: running || completed == 0,
                  itemCount: running ? 1 : completed + 1,
                  itemBuilder: (context, index) {
                    if (index > 0) {
                      if (!widget.current()) return const SizedBox.shrink();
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
                                _stopping
                                    ? s.appHomeImportStopping
                                    : s.appHomeImportProgress(
                                        s.formatNumber(completed + 1),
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
                child: Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: _active
                      ? TextButton(
                          onPressed: _stopping || skipped <= 1 ? null : _stop,
                          child: Text(s.appHomeImportStop),
                        )
                      : FilledButton(
                          onPressed: () => Navigator.pop(context),
                          child: Text(s.close),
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
