import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../domain/saved_translation.dart';
import '../domain/translation_queue.dart';
import 'translation_messages.dart';

/// Displays active/queued background translation jobs and saved chapter
/// translations with pause/resume/cancel/retry and delete controls.
class SavedTranslationsPage extends StatefulWidget {
  const SavedTranslationsPage({
    super.key,
    required this.savedRepository,
    required this.queue,
    this.bookId,
  });

  final SavedTranslationRepository savedRepository;
  final TranslationQueue queue;
  final int? bookId;

  @override
  State<SavedTranslationsPage> createState() => _SavedTranslationsPageState();
}

class _SavedTranslationsPageState extends State<SavedTranslationsPage> {
  late Future<List<SavedTranslationSummary>> _saved = _load();
  late StreamSubscription<int> _saves;

  @override
  void initState() {
    super.initState();
    _watchSaves();
  }

  @override
  void didUpdateWidget(SavedTranslationsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.queue != widget.queue) {
      unawaited(_saves.cancel());
      _watchSaves();
    }
    if (oldWidget.savedRepository != widget.savedRepository ||
        oldWidget.bookId != widget.bookId) {
      _saved = _load();
    }
  }

  void _watchSaves() {
    _saves = widget.queue.savedBooks.listen((id) {
      if (widget.bookId == null || widget.bookId == id) _reload();
    });
  }

  @override
  void dispose() {
    unawaited(_saves.cancel());
    super.dispose();
  }

  Future<List<SavedTranslationSummary>> _load() =>
      widget.savedRepository.list(bookId: widget.bookId);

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
          onPressed: _reload,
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
                StreamBuilder<void>(
                  stream: widget.queue.changes,
                  builder: (context, _) => _queueSection(),
                ),
                SliverToBoxAdapter(
                  child: SectionHeader(context.l10n.savedTranslationChapters),
                ),
                FutureBuilder<List<SavedTranslationSummary>>(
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
    final tasks = widget.queue.tasks
        .where((t) => widget.bookId == null || t.bookId == widget.bookId)
        .toList();
    if (tasks.isEmpty) return const SliverToBoxAdapter();
    final strings = context.l10n;
    final title = SectionHeader(strings.savedTranslationQueue);
    final actions = [
      TextButton(
        onPressed: widget.queue.paused
            ? widget.queue.resume
            : widget.queue.pause,
        child: Text(widget.queue.paused ? strings.resume : strings.pause),
      ),
      if (tasks.any((task) => !task.isActive))
        TextButton(
          onPressed: widget.queue.clearFinished,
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

  Widget _savedSection(AsyncSnapshot<List<SavedTranslationSummary>> snapshot) {
    if (snapshot.hasError) {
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
        widget.queue.paused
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
            ? strings.savedTranslationChapter(task.chapterIndex + 1)
            : task.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(subtitle),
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
              onPressed: () => widget.queue.cancel(task.id),
            )
          : task.status == TranslationTaskStatus.failed ||
                task.status == TranslationTaskStatus.cancelled
          ? IconButton(
              tooltip: context.l10n.retry,
              icon: const Icon(Icons.refresh_rounded),
              onPressed: () => widget.queue.retry(task.id),
            )
          : null,
    );
  }
}
