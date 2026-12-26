import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/controls.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../security/security_controller.dart';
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
  final _search = TextEditingController();
  String _query = '';
  bool _collapsed = false;
  bool _deleting = false;
  int _scope = 0;

  @override
  void initState() {
    super.initState();
    _saved = _load();
    unawaited(_syncQueue());
  }

  @override
  void didUpdateWidget(SavedTranslationsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.service != widget.service ||
        oldWidget.bookId != widget.bookId ||
        oldWidget.savedRepository != widget.savedRepository) {
      _scope++;
      _deleting = false;
      _issue = null;
      _editing = false;
      _queue = null;
      _saved = _load();
      unawaited(_syncQueue());
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _search.dispose();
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
          visible.any(
            (task) => task.saved && previous?.contains(task.id) != true,
          );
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
    if (mounted && receipt != null) {
      _reload();
      await _syncQueue();
    }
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

  String _title(SavedTranslationSummary item) => item.title.isEmpty
      ? context.l10n.savedTranslationChapter(item.chapterIndex + 1)
      : item.title;

  Future<void> _delete(SavedTranslationSummary item) async {
    if (_deleting) return;
    final scope = _scope;
    final s = context.l10n;
    setState(() => _deleting = true);
    try {
      if (!await confirmReaderAction(
            context,
            s.savedTranslationDelete,
            _title(item),
            action: s.delete,
          ) ||
          !mounted ||
          scope != _scope) {
        return;
      }
      // The queue may have replaced this chapter while the dialog was open.
      final current = await widget.savedRepository.load(
        item.bookId,
        item.chapterIndex,
        matching: false,
      );
      if (!mounted || scope != _scope) return;
      if (current == null || current.updatedAtMs != item.updatedAtMs) {
        notify(context, context.l10n.savedTranslationRemoveFailed);
        _reload();
        return;
      }
      await widget.savedRepository.delete(
        item.bookId,
        chapterIndex: item.chapterIndex,
      );
      if (mounted && scope == _scope) {
        notify(context, context.l10n.savedTranslationRemoved);
        _reload();
      }
    } catch (_) {
      if (mounted && scope == _scope) {
        notify(context, context.l10n.savedTranslationRemoveFailed);
      }
    } finally {
      if (mounted && scope == _scope) setState(() => _deleting = false);
    }
  }

  Future<void> _open(SavedTranslationSummary item) async {
    final scope = _scope;
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    bool available() =>
        mounted &&
        scope == _scope &&
        security?.sealed != true &&
        security?.session.adultLocked != true &&
        security?.coverSession == session;
    if (!available()) return;
    final repository = widget.savedRepository;
    final title = _title(item);
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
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
            item: item,
            title: title,
          );
        },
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
                  key: ValueKey(_scope),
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
      if (tasks.isNotEmpty)
        IconButton(
          tooltip: strings.savedTranslationQueue,
          isSelected: !_collapsed,
          onPressed: () => setState(() => _collapsed = !_collapsed),
          icon: const Icon(Icons.expand_more_rounded),
          selectedIcon: const Icon(Icons.expand_less_rounded),
        ),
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
        if (!_collapsed)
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
    final s = context.l10n;
    final matches = _query.isEmpty
        ? items
        : items.where((item) {
            final number = item.chapterIndex + 1;
            return item.title.toLowerCase().contains(_query) ||
                number.toString() == _query ||
                s.savedTranslationChapter(number).toLowerCase() == _query ||
                s.formatNumber(number) == _query ||
                item.sourceLang.toLowerCase() == _query ||
                item.targetLang.toLowerCase() == _query;
          }).toList();
    return SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(
          child: TextField(
            controller: _search,
            autocorrect: false,
            enableIMEPersonalizedLearning: false,
            textInputAction: TextInputAction.search,
            onChanged: (value) =>
                setState(() => _query = value.trim().toLowerCase()),
            decoration: InputDecoration(
              labelText: s.searchChapters,
              prefixIcon: const Icon(Icons.search_rounded),
              suffixIcon: _search.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: s.clearSearch,
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () => setState(() {
                        _search.clear();
                        _query = '';
                      }),
                    ),
            ),
          ),
        ),
        const SliverToBoxAdapter(child: SizedBox(height: Space.lg)),
        if (matches.isEmpty && items.isNotEmpty)
          SliverToBoxAdapter(
            child: Semantics(liveRegion: true, child: Text(s.noResultsFound)),
          )
        else
          _savedRows(matches),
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
    final canShare = shared != null &&
        !locked &&
        ReadingScope.maybeOf(context)?.incognito != true;
    return SliverSettingsGroup(
      itemCount: items.length,
      itemBuilder: (context, index) {
        final item = items[index];
        return ListTile(
          key: ValueKey((item.bookId, item.chapterIndex)),
          leading: const Icon(Icons.translate_rounded),
          title: Text(
            _title(item),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Text(
            context.l10n.savedTranslationSummary(
              item.sourceLang,
              item.targetLang,
              item.charCount,
            ),
          ),
          onTap: locked ? null : () => _open(item),
          trailing: PopupMenuButton<_SavedAction>(
            tooltip: context.l10n.moreOptions,
            onSelected: (action) async {
              if (!mounted || !context.mounted || scope != _scope) return;
              if (action == _SavedAction.delete) {
                await _delete(item);
              } else if (shared != null) {
                await openSharedChapter(
                  context,
                  repository: shared,
                  bookId: item.bookId,
                  chapterIndex: item.chapterIndex,
                  language: item.targetLang,
                );
                if (mounted) _reload();
              }
            },
            itemBuilder: (context) => [
              if (canShare)
                PopupMenuItem(
                  value: _SavedAction.community,
                  child: Text(context.l10n.sharingTitle),
                ),
              PopupMenuItem(
                enabled: !_deleting,
                value: _SavedAction.delete,
                child: Text(context.l10n.savedTranslationDelete),
              ),
            ],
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

enum _SavedAction { community, delete }

class _SavedChapterView extends StatefulWidget {
  const _SavedChapterView({
    required this.repository,
    required this.item,
    required this.title,
  });

  final SavedTranslationRepository repository;
  final SavedTranslationSummary item;
  final String title;

  @override
  State<_SavedChapterView> createState() => _SavedChapterViewState();
}

class _SavedChapterViewState extends State<_SavedChapterView> {
  late Future<SavedTranslation?> _chapter = _load();

  Future<SavedTranslation?> _load() async =>
      widget.repository.load(widget.item.bookId, widget.item.chapterIndex);

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(widget.title)),
    body: SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: FutureBuilder<SavedTranslation?>(
            future: _chapter,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const LinearProgressIndicator();
              }
              final saved = snapshot.data;
              if (saved == null) {
                return SingleChildScrollView(
                  child: EmptyPanel(
                    title: context.l10n.savedTranslationLoadFailed,
                    message: context.l10n.savedTranslationStorageHint,
                    action: TextButton(
                      onPressed: () => setState(() => _chapter = _load()),
                      child: Text(context.l10n.retry),
                    ),
                  ),
                );
              }
              return SingleChildScrollView(
                padding: Space.gutter,
                child: SelectableText(
                  saved.text,
                  style: Theme.of(context).textTheme.bodyLarge,
                ),
              );
            },
          ),
        ),
      ),
    ),
  );
}
