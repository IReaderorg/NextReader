import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../domain/saved_translation.dart';
import '../domain/shared_translation.dart';
import 'shared_chapter.dart';
import '../domain/translation_service.dart';
import '../domain/translation_settings.dart';
import 'translation_messages.dart';
import 'translation_sheet.dart';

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

class _SavedTranslationsPageState extends State<SavedTranslationsPage> {
  Future<List<SavedTranslationSummary>?>? _saved;
  Timer? _timer;
  TranslationSnapshot? _queue;
  TranslationIssue? _issue;
  int _revision = 0;
  bool _editing = false;

  @override
  void initState() {
    super.initState();
    unawaited(_syncQueue());
  }

  @override
  void didUpdateWidget(SavedTranslationsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.service != widget.service ||
        oldWidget.bookId != widget.bookId) {
      _editing = false;
      _queue = null;
      _saved = null;
      unawaited(_syncQueue());
    } else if (oldWidget.savedRepository != widget.savedRepository) {
      _saved = _load();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _syncQueue([TranslationAction? action, String? id]) async {
    if (_editing) return;
    _timer?.cancel();
    final request = ++_revision;
    if (action != null) setState(() => _editing = true);
    try {
      final state = action == null
          ? await widget.service.state()
          : await widget.service.control(action, id: id);
      if (!mounted || request != _revision) return;
      final visible = state.background(bookId: widget.bookId);
      final previous = _queue
          ?.background(bookId: widget.bookId)
          .where((task) => task.saved)
          .map((task) => task.id)
          .toSet();
      final changed =
          previous != null &&
          visible.any((task) => task.saved && !previous.contains(task.id));
      setState(() {
        _issue = null;
        _editing = false;
        _queue = state;
        if (changed || _saved == null) _saved = _load();
      });
      if (!state.paused && visible.any((task) => task.isActive)) {
        _timer = Timer(const Duration(milliseconds: 600), _syncQueue);
      }
    } on TranslationFailure catch (failure) {
      if (!mounted || request != _revision) return;
      setState(() {
        _editing = false;
        _issue = failure.issue;
        _saved ??= _load();
      });
    }
  }

  Future<void> _retry(TranslationTask task) async {
    final chapter = task.chapterIndex;
    if (chapter == null || _editing) return;
    final receipt = await sheet<TranslationReceipt>(
      context,
      TranslationSheet(
        service: widget.service,
        repository: widget.repository,
        bookId: task.bookId,
        chapterIndices: [chapter],
        title: task.title.isEmpty
            ? context.l10n.savedTranslationChapter(chapter + 1)
            : task.title,
        retry: task,
      ),
    );
    if (mounted && receipt != null) await _syncQueue();
  }

  Future<void> _dismiss(TranslationTask task) async {
    final s = context.l10n;
    if (await confirmReaderAction(
          context,
          s.translationRemoveTask,
          s.translationRemoveTaskHint,
        ) &&
        mounted) {
      await _syncQueue(TranslationAction.dismiss, task.id);
    }
  }

  bool _canClear(TranslationTask task) =>
      !task.isActive && task.issue != TranslationIssue.interrupted;

  Future<void> _clear() async {
    final s = context.l10n;
    final affectsOthers = _queue!
        .background()
        .where(_canClear)
        .any(
          (task) =>
              widget.bookId != null && widget.bookId != task.bookId ||
              task.done > 0 && !task.saved,
        );
    if (affectsOthers &&
        !await confirmReaderAction(
          context,
          s.translationClearTasks,
          s.translationClearTasksHint,
          action: s.clear,
        )) {
      return;
    }
    if (mounted) await _syncQueue(TranslationAction.clear);
  }

  Future<List<SavedTranslationSummary>?> _load() async {
    try {
      return await widget.savedRepository.list(bookId: widget.bookId);
    } catch (_) {
      // The repository can fail before the next frame attaches FutureBuilder.
      // Keep that outcome distinct from a successfully loaded empty library.
      return null;
    }
  }

  void _reload() {
    if (!mounted) return;
    setState(() {
      _saved = _load();
    });
  }

  Future<void> _delete(SavedTranslationSummary item) async {
    try {
      await widget.savedRepository.delete(
        item.bookId,
        chapterIndex: item.chapterIndex,
      );
      if (mounted) {
        notify(context, context.l10n.savedTranslationRemoved);
        _reload();
      }
    } catch (_) {
      if (mounted) notify(context, context.l10n.savedTranslationRemoveFailed);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(context.l10n.savedTranslationTitle),
      actions: [
        IconButton(
          tooltip: context.l10n.refresh,
          onPressed: _editing
              ? null
              : () {
                  _reload();
                  unawaited(_syncQueue());
                },
          icon: const Icon(Icons.refresh_rounded),
        ),
      ],
    ),
    body: SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: Padding(
            padding: Space.gutter,
            child: CustomScrollView(
              slivers: [
                const SliverToBoxAdapter(child: SizedBox(height: Space.page)),
                if (_issue case final issue?)
                  SliverToBoxAdapter(
                    child: Semantics(
                      liveRegion: true,
                      child: ListTile(
                        title: Text(context.l10n.translationQueueUnavailable),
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
                _queueSection(),
                SliverToBoxAdapter(
                  child: SectionHeader(context.l10n.savedTranslationChapters),
                ),
                FutureBuilder<List<SavedTranslationSummary>?>(
                  future: _saved,
                  builder: (context, snapshot) => _savedSection(snapshot),
                ),
                const SliverToBoxAdapter(child: SizedBox(height: Space.page)),
              ],
            ),
          ),
        ),
      ),
    ),
  );

  Widget _queueSection() {
    final queue = _queue;
    if (queue == null) return const SliverToBoxAdapter();
    final tasks = queue.background(bookId: widget.bookId).toList();
    if (tasks.isEmpty && !queue.paused) return const SliverToBoxAdapter();
    final strings = context.l10n;
    final title = SectionHeader(strings.savedTranslationQueue);
    final actions = [
      TextButton(
        onPressed: _editing
            ? null
            : () => _syncQueue(
                queue.paused
                    ? TranslationAction.resume
                    : TranslationAction.pause,
              ),
        child: Text(queue.paused ? strings.resume : strings.pause),
      ),
      if (tasks.any(_canClear))
        TextButton(
          onPressed: _editing ? null : _clear,
          child: Text(strings.clear),
        ),
    ];
    return SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(
          child: LayoutBuilder(
            builder: (context, constraints) {
              if (constraints.maxWidth <
                  MediaQuery.textScalerOf(context).scale(360)) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    title,
                    Wrap(alignment: WrapAlignment.end, children: actions),
                  ],
                );
              }
              return Row(
                children: [
                  Expanded(child: title),
                  ...actions,
                ],
              );
            },
          ),
        ),
        SliverSettingsGroup(
          itemCount: tasks.length,
          itemBuilder: (_, i) => _taskTile(tasks[i]),
        ),
        const SliverToBoxAdapter(child: SizedBox(height: Space.section)),
      ],
    );
  }

  Widget _savedSection(AsyncSnapshot<List<SavedTranslationSummary>?> snapshot) {
    if (snapshot.connectionState == ConnectionState.done && !snapshot.hasData) {
      return SliverToBoxAdapter(
        child: EmptyPanel(
          title: context.l10n.savedTranslationListFailed,
          message: context.l10n.savedTranslationStorageHint,
          action: TextButton(
            onPressed: _reload,
            child: Text(context.l10n.retry),
          ),
        ),
      );
    }
    final items = snapshot.data;
    if (items == null) {
      return const SliverToBoxAdapter(
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: Space.lg),
          child: LinearProgressIndicator(),
        ),
      );
    }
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
    return SliverSettingsGroup(
      itemCount: items.length,
      itemBuilder: (context, index) {
        final item = items[index];
        return ListTile(
          leading: const Icon(Icons.translate_rounded),
          title: Text(
            item.title.isEmpty
                ? context.l10n.savedTranslationChapter(item.chapterIndex + 1)
                : item.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Text(
            context.l10n.savedTranslationSummary(
              item.sourceLang,
              item.targetLang,
              item.charCount,
            ),
          ),
          onTap: widget.shared == null || _editing
              ? null
              : () => openSharedChapter(
                  context,
                  repository: widget.shared!,
                  bookId: item.bookId,
                  chapterIndex: item.chapterIndex,
                  language: item.targetLang,
                ),
          trailing: IconButton(
            tooltip: context.l10n.savedTranslationDelete,
            icon: const Icon(Icons.delete_outline_rounded),
            onPressed: () => _delete(item),
          ),
        );
      },
    );
  }

  Widget _taskTile(TranslationTask task) {
    final strings = context.l10n;
    final subtitle = switch (task.status) {
      TranslationTaskStatus.queued =>
        _queue!.paused
            ? strings.savedTranslationPaused
            : strings.savedTranslationQueued,
      TranslationTaskStatus.running =>
        task.total == 0
            ? strings.savedTranslationPreparing
            : strings.savedTranslationProgress(task.done, task.total),
      TranslationTaskStatus.completed => strings.savedTranslationSaved,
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
        task.title.isEmpty
            ? strings.savedTranslationChapter(task.chapterIndex! + 1)
            : task.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(subtitle),
          if (task.issue == TranslationIssue.interrupted)
            TextButton(
              onPressed: _editing ? null : () => _dismiss(task),
              child: Text(strings.remove),
            ),
          if (task.status == TranslationTaskStatus.running)
            Padding(
              padding: const EdgeInsets.only(top: Space.xs),
              child: LinearProgressIndicator(
                value: task.total == 0 ? null : task.done / task.total,
              ),
            ),
        ],
      ),
      trailing: task.isActive
          ? IconButton(
              tooltip: context.l10n.cancel,
              icon: const Icon(Icons.close_rounded),
              onPressed: _editing
                  ? null
                  : () => _syncQueue(TranslationAction.cancel, task.id),
            )
          : task.status == TranslationTaskStatus.failed ||
                task.status == TranslationTaskStatus.cancelled
          ? IconButton(
              tooltip: context.l10n.retry,
              icon: const Icon(Icons.refresh_rounded),
              onPressed: _editing ? null : () => _retry(task),
            )
          : null,
    );
  }
}
