import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../library/domain/library.dart';
import '../../library/presentation/book_cover.dart';
import '../domain/downloads.dart';
import '../domain/source_library.dart';
import '../download_services.dart';
import 'storage_cleanup_page.dart';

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

  Future<Map<int, Book>> _load() async {
    await service.queue.load();
    return {for (final book in await service.library.books()) book.id: book};
  }

  Future<void> _batch(Future<void> Function() action, String ok) async {
    try {
      await action();
      if (mounted) notify(context, ok);
    } catch (_) {
      if (mounted) notify(context, 'Could not update the download queue.');
    }
  }

  Future<void> _clearAll() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Clear download queue?'),
        content: const Text(
          'Cancel all queued, paused, and failed chapter downloads? Already downloaded chapters stay offline.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('Clear all'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await _batch(service.queue.clearAll, 'Download queue cleared.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final queue = service.queue;
    return StreamBuilder<void>(
      stream: queue.changes,
      builder: (context, _) {
        final jobs = queue.jobs;
        final hasQueued = jobs.any((e) => e.state == DownloadState.queued);
        final hasPaused = jobs.any((e) => e.state == DownloadState.paused);
        final hasFailed = jobs.any((e) => e.state == DownloadState.failed);
        return Scaffold(
          appBar: AppBar(
            title: const Text('Downloads'),
            actions: [
              if (jobs.isNotEmpty)
                IconButton(
                  tooltip: hasQueued ? 'Pause all' : 'Resume all',
                  icon: Icon(
                    hasQueued ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  ),
                  onPressed: hasQueued
                      ? () => _batch(queue.pauseAll, 'All downloads paused.')
                      : hasPaused || hasFailed
                      ? () => _batch(queue.resumeAll, 'Resumed all downloads.')
                      : null,
                ),
              IconButton(
                tooltip: 'Storage & cleanup',
                icon: const Icon(Icons.cleaning_services_outlined),
                onPressed: () => showStorageCleanup(context),
              ),
              if (jobs.isNotEmpty)
                PopupMenuButton<String>(
                  tooltip: 'Queue actions',
                  onSelected: (value) {
                    if (value == 'retry') {
                      _batch(queue.retryFailed, 'Retrying failed downloads.');
                    }
                    if (value == 'clear') _clearAll();
                  },
                  itemBuilder: (_) => [
                    if (hasFailed)
                      const PopupMenuItem(
                        value: 'retry',
                        child: Text('Retry failed'),
                      ),
                    const PopupMenuItem(
                      value: 'clear',
                      child: Text('Clear queue'),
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
                        title: 'Downloads unavailable',
                        message: 'Could not read your download queue.',
                        action: FilledButton(
                          onPressed: () => setState(() {
                            books = _load();
                          }),
                          child: const Text('Retry'),
                        ),
                      );
                    }
                    if (!snapshot.hasData) {
                      return const CircularProgressIndicator();
                    }
                    if (jobs.isEmpty) {
                      return EmptyPanel(
                        title: 'No downloads',
                        message:
                            'Select chapters in a book to read them offline.',
                        icon: Icons.download_outlined,
                        action: OutlinedButton.icon(
                          onPressed: () => showStorageCleanup(context),
                          icon: const Icon(Icons.cleaning_services_outlined),
                          label: const Text('Storage & cleanup'),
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
                        if (queue.storageFailed)
                          const Padding(
                            padding: Space.sheet,
                            child: Text(
                              'Could not save progress. Free space and retry.',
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
    } catch (_) {
      if (context.mounted) notify(context, 'Could not save this change.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final queue = service.queue;
    final paused = job.state == DownloadState.paused;
    final retry = job.state == DownloadState.failed || queue.storageFailed;
    final status = retry
        ? 'Failed'
        : paused
        ? 'Paused'
        : active
        ? 'Downloading'
        : 'Queued';
    final progress = LinearProgressIndicator(
      value: job.completed / job.chapters.length,
      minHeight: player ? 3 : 4,
    );
    final toggle = IconButton(
      tooltip: retry
          ? 'Retry'
          : paused
          ? 'Resume'
          : 'Pause',
      icon: Icon(
        retry
            ? Icons.refresh_rounded
            : paused
            ? Icons.play_arrow_rounded
            : Icons.pause_rounded,
      ),
      onPressed: book == null
          ? null
          : () =>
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
                      Text(
                        book == null
                            ? 'Book removed'
                            : '$status · ${job.completed}/${job.chapters.length}',
                        style: theme.textTheme.bodySmall,
                      ),
                      if (!player) ...[
                        const SizedBox(height: Space.sm),
                        progress,
                        if (job.failure != null)
                          Text(
                            job.failure!,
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
                    tooltip: 'Cancel download',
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
