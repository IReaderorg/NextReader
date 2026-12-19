import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../library/domain/library.dart';
import '../../library/domain/shelf/shelf_queries.dart';
import '../../library/presentation/book_cover.dart';
import '../domain/downloads.dart';
import '../domain/source_library.dart';
import '../download_services.dart';
import 'storage_cleanup_page.dart';

extension _DownloadMessages on AppStrings {
  String problem(Object? error) => switch (error) {
    DownloadException(:final issue) => queueIssue(issue),
    _ => downloadStorageIssue,
  };

  String queueIssue(DownloadIssue issue) => switch (issue) {
    DownloadIssue.storage => downloadStorageIssue,
    DownloadIssue.invalid => downloadInvalid,
    DownloadIssue.limit => downloadLimit,
    DownloadIssue.unavailable => downloadUnavailable,
    DownloadIssue.busy => downloadBusy,
    DownloadIssue.verification => downloadVerificationFailed,
    DownloadIssue.stale => downloadChanged,
  };

  String failure(DownloadFailure reason) => switch (reason) {
    DownloadFailure.unavailable => downloadUnavailable,
    DownloadFailure.changed => downloadChanged,
    DownloadFailure.network => downloadNetwork,
    DownloadFailure.content => downloadContent,
    DownloadFailure.verification => downloadVerification,
    DownloadFailure.storage => downloadStorageIssue,
  };
}

enum _QueueAction { retry, clear }

Future<void> showDownloads(BuildContext context) => Navigator.push<void>(
  context,
  MaterialPageRoute(builder: (_) => const DownloadsPage()),
);

class DownloadsPage extends StatefulWidget {
  const DownloadsPage({super.key});

  @override
  State<DownloadsPage> createState() => _DownloadsPageState();
}

class _DownloadsPageState extends State<DownloadsPage> {
  late final service = DownloadScope.of(context);
  late Future<Map<int, Book>> books = _load();
  late final AppLifecycleListener _lifecycle;
  bool _visible = false;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _refresh);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final visible = ModalRoute.isCurrentOf(context) ?? true;
    if (visible && !_visible) books = _load();
    _visible = visible;
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  void _refresh({bool restart = false}) {
    if (!mounted || !_visible) return;
    setState(() {
      books = _load(restart: restart);
    });
  }

  Future<Map<int, Book>> _load({
    bool retry = true,
    bool restart = false,
  }) async {
    if (restart) {
      await service.queue.retry();
    } else {
      await service.queue.load();
    }
    final ids = service.queue.jobs.map((job) => job.bookId).toList();
    final result = <int, Book>{};
    try {
      for (var start = 0; start < ids.length; start += 128) {
        final page = await service.library.shelfPage(
          ids.skip(start).take(128).toList(),
        );
        for (final book in page) {
          result[book.id] = book;
        }
      }
      return result;
    } on StaleShelf {
      if (retry && mounted) return _load(retry: false);
      rethrow;
    }
  }

  Future<void> _batch(
    Future<void> Function() action,
    String Function(AppStrings) message,
  ) async {
    try {
      await action();
      if (mounted) notify(context, message(context.l10n));
    } catch (error) {
      if (mounted) notify(context, context.l10n.problem(error));
    }
  }

  Future<void> _clearAll() async {
    final strings = context.l10n;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(strings.downloadClearTitle),
        content: Text(strings.downloadClearHint),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(strings.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(strings.downloadClearAll),
          ),
        ],
      ),
    );
    if (ok == true && mounted) {
      await _batch(service.queue.clearAll, (s) => s.downloadCleared);
    }
  }

  @override
  Widget build(BuildContext context) {
    final queue = service.queue;
    final strings = context.l10n;
    return StreamBuilder<void>(
      stream: _visible ? queue.changes : null,
      builder: (context, _) {
        final jobs = queue.jobs;
        final hasQueued = jobs.any((e) => e.state == DownloadState.queued);
        final hasPaused = jobs.any((e) => e.state == DownloadState.paused);
        final hasFailed = jobs.any((e) => e.state == DownloadState.failed);
        return Scaffold(
          appBar: AppBar(
            title: Text(strings.downloads),
            actions: [
              if (jobs.isNotEmpty)
                IconButton(
                  tooltip: hasQueued
                      ? strings.downloadPauseAll
                      : strings.downloadResumeAll,
                  icon: Icon(
                    hasQueued ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  ),
                  onPressed: hasQueued
                      ? () => _batch(queue.pauseAll, (s) => s.downloadPausedAll)
                      : hasPaused || hasFailed
                      ? () =>
                            _batch(queue.resumeAll, (s) => s.downloadResumedAll)
                      : null,
                ),
              IconButton(
                tooltip: strings.downloadStorageCleanup,
                icon: const Icon(Icons.cleaning_services_outlined),
                onPressed: () => showStorageCleanup(context),
              ),
              if (jobs.isNotEmpty)
                PopupMenuButton<_QueueAction>(
                  tooltip: strings.downloadActions,
                  onSelected: (value) {
                    if (value == _QueueAction.retry) {
                      _batch(queue.retryFailed, (s) => s.downloadRetrying);
                    }
                    if (value == _QueueAction.clear) _clearAll();
                  },
                  itemBuilder: (_) => [
                    if (hasFailed)
                      PopupMenuItem(
                        value: _QueueAction.retry,
                        child: Text(strings.downloadRetryFailed),
                      ),
                    PopupMenuItem(
                      value: _QueueAction.clear,
                      child: Text(strings.downloadClearQueue),
                    ),
                  ],
                ),
            ],
          ),
          body: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: FutureBuilder<Map<int, Book>>(
                  future: books,
                  builder: (context, snapshot) {
                    if (snapshot.hasError) {
                      return EmptyPanel(
                        title: strings.downloadLoadFailed,
                        message: strings.problem(snapshot.error),
                        action: FilledButton(
                          onPressed: () =>
                              _refresh(restart: queue.issue != null),
                          child: Text(strings.retry),
                        ),
                      );
                    }
                    if (!snapshot.hasData) {
                      return const CircularProgressIndicator();
                    }
                    if (jobs.isEmpty) {
                      return EmptyPanel(
                        title: strings.downloadEmpty,
                        message: strings.downloadEmptyHint,
                        icon: Icons.download_outlined,
                        action: OutlinedButton.icon(
                          onPressed: () => showStorageCleanup(context),
                          icon: const Icon(Icons.cleaning_services_outlined),
                          label: Text(strings.downloadStorageCleanup),
                        ),
                      );
                    }
                    final active = jobs
                        .where((e) => e.state == DownloadState.queued)
                        .firstOrNull;
                    final current = active ?? jobs.first;
                    Widget row(DownloadJob job, {bool player = false}) =>
                        _DownloadRow(
                          service: service,
                          job: job,
                          book: snapshot.requireData[job.bookId],
                          active: identical(job, active),
                          player: player,
                        );
                    return Column(
                      children: [
                        if (queue.issue case final issue?)
                          Padding(
                            padding: Space.sheet,
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(strings.queueIssue(issue)),
                                ),
                                TextButton(
                                  onPressed: () => _refresh(restart: true),
                                  child: Text(strings.retry),
                                ),
                              ],
                            ),
                          ),
                        Expanded(
                          child: ListView.separated(
                            padding: const EdgeInsets.fromLTRB(14, 10, 14, 24),
                            itemCount: jobs.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(height: Space.sm),
                            itemBuilder: (_, i) => row(jobs[i]),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: Space.md,
                            vertical: Space.sm,
                          ),
                          child: row(current, player: true),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _DownloadRow extends StatelessWidget {
  const _DownloadRow({
    required this.service,
    required this.job,
    required this.book,
    required this.active,
    required this.player,
  });
  final SourceLibrary service;
  final DownloadJob job;
  final Book? book;
  final bool active;
  final bool player;

  Future<void> _change(
    BuildContext context,
    Future<void> Function(int) update,
  ) async {
    try {
      await update(job.bookId);
    } catch (error) {
      if (context.mounted) notify(context, context.l10n.problem(error));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final queue = service.queue;
    final strings = context.l10n;
    final verify = job.failure == DownloadFailure.verification;
    final paused = job.state == DownloadState.paused || verify;
    final retry = !verify && job.state == DownloadState.failed;
    final status = switch (job.state) {
      DownloadState.failed => strings.downloadFailedProgress(
        job.completed,
        job.total,
      ),
      DownloadState.paused => strings.downloadPausedProgress(
        job.completed,
        job.total,
      ),
      DownloadState.queued when active => strings.downloadActiveProgress(
        job.completed,
        job.total,
      ),
      DownloadState.queued => strings.downloadQueuedProgress(
        job.completed,
        job.total,
      ),
    };
    final progress = LinearProgressIndicator(
      value: job.completed / job.total,
      minHeight: player ? 3 : 4,
    );
    final toggle = IconButton(
      tooltip: retry
          ? strings.retry
          : paused
          ? strings.resume
          : strings.pause,
      icon: Icon(
        retry
            ? Icons.refresh_rounded
            : paused
            ? Icons.play_arrow_rounded
            : Icons.pause_rounded,
      ),
      onPressed: () =>
          _change(context, retry || paused ? queue.resume : queue.pause),
    );
    return Material(
      color: player
          ? colors.primaryContainer
          : active
          ? colors.surfaceContainerHigh
          : colors.surfaceContainerLow,
      borderRadius: player ? BorderRadius.circular(16) : Space.control,
      clipBehavior: Clip.antiAlias,
      elevation: player ? 6 : 0,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (player) progress,
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
            child: Row(
              children: [
                if (book != null) ...[
                  BookCover(
                    book: book!,
                    library: service.library,
                    width: player ? 32 : 44,
                  ),
                  const SizedBox(width: 10),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        job.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall,
                      ),
                      const SizedBox(height: 2),
                      Text(status, style: theme.textTheme.bodySmall),
                      if (!player) ...[
                        const SizedBox(height: Space.sm),
                        progress,
                        if (job.failure case final reason?)
                          Text(
                            strings.failure(reason),
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colors.error,
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
                toggle,
                if (!player)
                  IconButton(
                    tooltip: strings.cancelDownload,
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => _change(context, queue.cancel),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
