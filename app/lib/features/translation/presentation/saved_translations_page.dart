import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../domain/saved_translation.dart';
import '../domain/translation_queue.dart';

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
        notify(context, 'Removed saved translation');
        _reload();
      }
    } catch (_) {
      if (mounted) notify(context, 'Could not remove saved translation.');
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Saved translations'),
      actions: [
        IconButton(
          tooltip: 'Refresh',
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
                const SliverToBoxAdapter(
                  child: SectionHeader('Saved chapters'),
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
    return SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(
          child: Row(
            children: [
              const Expanded(child: SectionHeader('Background queue')),
              TextButton(
                onPressed: widget.queue.paused
                    ? widget.queue.resume
                    : widget.queue.pause,
                child: Text(widget.queue.paused ? 'Resume' : 'Pause'),
              ),
              if (tasks.any((task) => !task.isActive))
                TextButton(
                  onPressed: widget.queue.clearFinished,
                  child: const Text('Clear'),
                ),
            ],
          ),
        ),
        _groupedRows(tasks.length, (i) => _taskTile(tasks[i])),
        const SliverToBoxAdapter(child: SizedBox(height: Space.section)),
      ],
    );
  }

  Widget _savedSection(AsyncSnapshot<List<SavedTranslationSummary>> snapshot) {
    if (snapshot.hasError) {
      return SliverToBoxAdapter(
        child: EmptyPanel(
          title: 'Could not load saved translations',
          message: 'Check your storage connection and retry.',
          action: TextButton(onPressed: _reload, child: const Text('Retry')),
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
      return const SliverToBoxAdapter(
        child: SettingsGroup(
          children: [
            ListTile(
              leading: Icon(Icons.translate_rounded),
              title: Text('No saved translations'),
              subtitle: Text(
                'Translated chapters are saved automatically so you do not have to translate them twice.',
              ),
            ),
          ],
        ),
      );
    }
    return _groupedRows(items.length, (index) {
      final item = items[index];
      return ListTile(
        leading: const Icon(Icons.translate_rounded),
        title: Text(
          item.title.isEmpty ? 'Chapter ${item.chapterIndex + 1}' : item.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: Text(
          '${item.sourceLang} → ${item.targetLang} · ${item.charCount} chars',
        ),
        trailing: IconButton(
          tooltip: 'Delete saved translation',
          icon: const Icon(Icons.delete_outline_rounded),
          onPressed: () => _delete(item),
        ),
      );
    });
  }

  /// Match SettingsGroup while keeping off-screen rows unmounted.
  Widget _groupedRows(int count, Widget Function(int) row) =>
      SliverList.builder(
        itemCount: count,
        itemBuilder: (context, i) => Material(
          color: Theme.of(context).colorScheme.surfaceContainerLow,
          borderRadius: BorderRadius.vertical(
            top: i == 0 ? Space.card.topLeft : Radius.zero,
            bottom: i == count - 1 ? Space.card.bottomLeft : Radius.zero,
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              if (i > 0)
                const Divider(height: 1, indent: 56, endIndent: Space.lg),
              row(i),
            ],
          ),
        ),
      );

  Widget _taskTile(TranslationTask task) {
    final subtitle = switch (task.status) {
      TranslationTaskStatus.queued => widget.queue.paused ? 'Paused' : 'Queued',
      TranslationTaskStatus.running =>
        task.total == 0
            ? 'Preparing…'
            : 'Translating ${task.done}/${task.total}…',
      TranslationTaskStatus.completed => 'Saved',
      TranslationTaskStatus.failed => 'Failed (${task.issue?.name ?? 'error'})',
      TranslationTaskStatus.cancelled => 'Cancelled',
    };
    return ListTile(
      leading: Icon(switch (task.status) {
        TranslationTaskStatus.completed => Icons.check_circle_outline_rounded,
        TranslationTaskStatus.failed => Icons.error_outline_rounded,
        TranslationTaskStatus.cancelled => Icons.cancel_outlined,
        _ => Icons.schedule_rounded,
      }),
      title: Text(
        task.title.isEmpty ? 'Chapter ${task.chapterIndex + 1}' : task.title,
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
              tooltip: 'Cancel',
              icon: const Icon(Icons.close_rounded),
              onPressed: () => widget.queue.cancel(task.id),
            )
          : task.status == TranslationTaskStatus.failed ||
                task.status == TranslationTaskStatus.cancelled
          ? IconButton(
              tooltip: 'Retry',
              icon: const Icon(Icons.refresh_rounded),
              onPressed: () => widget.queue.retry(task.id),
            )
          : null,
    );
  }
}
