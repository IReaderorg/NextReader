import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../library/domain/library.dart';
import '../../library/domain/shelf/shelf_queries.dart';
import '../../library/presentation/book_cover.dart';
import '../../security/security_controller.dart';
import '../../video/presentation/video_player_page.dart' show showOfflineMedia;
import '../domain/downloads.dart';
import '../domain/source_library.dart';
import '../download_services.dart';
import 'download_messages.dart';
import 'storage_cleanup_page.dart';

part 'download_queue_window.dart';

enum _QueueAction { retry, clear, storage }

Future<void> showDownloads(BuildContext context) => Navigator.push<void>(
  context,
  MaterialPageRoute(builder: (_) => const DownloadsPage()),
);

class DownloadsPage extends StatefulWidget {
  const DownloadsPage({super.key});

  @override
  State<DownloadsPage> createState() => _DownloadsPageState();
}

class _DownloadsPageState extends State<DownloadsPage> with WidgetsBindingObserver {
  _QueueWindow? _window;
  bool _foreground = true;
  bool _visible = false;
  bool _sealed = false;
  bool _leaving = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final service = context.dependOnInheritedWidgetOfExactType<DownloadScope>()!.downloads;
    final security = SecurityScope.maybeOf(context);
    final artwork = security?.hideArtwork != true;
    if (_window?.service != service || _window?.artwork != artwork) {
      _window?.dispose();
      _window = _QueueWindow(service, artwork: artwork);
    }
    _sealed = security?.sealed == true;
    _visible = !_leaving && !_sealed && (ModalRoute.isCurrentOf(context) ?? true);
    _window!.watch(_visible && _foreground);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _window?.watch(_visible && _foreground);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _window?.dispose();
    super.dispose();
  }

  bool _current(_QueueWindow owner) =>
      mounted && !_leaving && _foreground && !_sealed && _window == owner &&
      ModalRoute.isCurrentOf(context) != false;

  Future<void> _batch(
    _QueueWindow owner,
    Future<void> Function() action,
    String Function(AppStrings) message,
  ) async {
    if (!_current(owner)) return;
    try {
      await action();
      if (_current(owner)) notify(context, message(context.l10n));
    } catch (error) {
      if (_current(owner)) notify(context, context.l10n.problem(error));
    }
  }

  Future<void> _clearAll(_QueueWindow owner) async {
    if (!_current(owner)) return;
    final strings = context.l10n;
    final ok = await confirmReaderAction(
      context,
      strings.downloadClearTitle,
      strings.downloadClearHint,
      action: strings.downloadClearAll,
    );
    if (ok) await _batch(owner, owner.service.queue.clearAll, (s) => s.downloadCleared);
  }

  Widget _actions(_QueueWindow owner) {
    final queue = owner.service.queue;
    return ValueListenableBuilder<_QueueActions>(
      valueListenable: owner.actions,
      builder: (context, actions, _) {
        final s = context.l10n;
        final localMedia = ReadingScope.maybeOf(context)?.incognito == false;
        final compact = localMedia && actions.any &&
            (MediaQuery.sizeOf(context).width < 460 ||
                MediaQuery.textScalerOf(context).scale(12) > 18);
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (actions.any)
              IconButton(
                tooltip: actions.pause ? s.downloadPauseAll : s.downloadResumeAll,
                icon: Icon(actions.pause ? Icons.pause_rounded : Icons.play_arrow_rounded),
                onPressed: actions.pause
                    ? () => _batch(owner, queue.pauseAll, (s) => s.downloadPausedAll)
                    : actions.resume
                    ? () => _batch(owner, queue.resumeAll, (s) => s.downloadResumedAll)
                    : null,
              ),
            if (localMedia)
              IconButton(
                tooltip: s.videoOffline,
                icon: const Icon(Icons.video_library_outlined),
                onPressed: () => showOfflineMedia(context),
              ),
            if (!compact)
              IconButton(
                tooltip: s.downloadStorageCleanup,
                icon: const Icon(Icons.cleaning_services_outlined),
                onPressed: () => showStorageCleanup(context),
              ),
            if (actions.any)
              PopupMenuButton<_QueueAction>(
                tooltip: s.downloadActions,
                onSelected: (value) {
                  if (value == _QueueAction.storage) {
                    showStorageCleanup(context);
                  } else if (value == _QueueAction.retry) {
                    unawaited(_batch(owner, queue.retryFailed, (s) => s.downloadRetrying));
                  } else {
                    unawaited(_clearAll(owner));
                  }
                },
                itemBuilder: (_) => [
                  if (compact)
                    PopupMenuItem(
                      value: _QueueAction.storage,
                      child: Text(s.downloadStorageCleanup),
                    ),
                  if (actions.retry)
                    PopupMenuItem(
                      value: _QueueAction.retry,
                      child: Text(s.downloadRetryFailed),
                    ),
                  PopupMenuItem(
                    value: _QueueAction.clear,
                    child: Text(s.downloadClearQueue),
                  ),
                ],
              ),
          ],
        );
      },
    );
  }

  Widget _body(_QueueWindow owner, _QueueBody body) {
    final s = context.l10n;
    final issue = body.problem == null ? null : s.problem(body.problem);
    if (body.count == 0) {
      if (issue != null) {
        return EmptyPanel(
          title: s.downloadLoadFailed,
          message: issue,
          action: FilledButton(onPressed: owner.retry, child: Text(s.retry)),
        );
      }
      if (body.loading) return const Center(child: CircularProgressIndicator());
      return EmptyPanel(
        title: s.downloadEmpty,
        message: s.downloadEmptyHint,
        icon: Icons.download_outlined,
        action: OutlinedButton.icon(
          onPressed: () => showStorageCleanup(context),
          icon: const Icon(Icons.cleaning_services_outlined),
          label: Text(s.downloadStorageCleanup),
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, box) {
        final large = MediaQuery.textScalerOf(context).scale(14) > 20;
        // A pinned player should never crowd the queue out of a short window.
        final pin = body.count > 1 && !large && box.maxHeight >= 320;
        return Column(
          children: [
            if (issue != null)
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: box.maxHeight * .35),
                child: SingleChildScrollView(
                  primary: false,
                  child: Semantics(
                    liveRegion: true,
                    child: ListTile(
                      title: Text(issue),
                      trailing: IconButton(
                        tooltip: s.retry,
                        onPressed: owner.retry,
                        icon: const Icon(Icons.refresh_rounded),
                      ),
                    ),
                  ),
                ),
              ),
            Expanded(
              child: NotificationListener<ScrollNotification>(
                onNotification: owner.scrolled,
                child: ListView.builder(
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 24),
                  itemCount: body.count,
                  addAutomaticKeepAlives: false,
                  itemBuilder: (context, i) => Padding(
                    padding: const EdgeInsets.only(bottom: Space.sm),
                    child: _QueueSlot(owner, i),
                  ),
                ),
              ),
            ),
            if (pin)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: Space.md, vertical: Space.sm),
                child: _QueueSlot(owner, null),
              ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_sealed) return const Scaffold();
    final owner = _window!;
    final settings = ReadingScope.maybeOf(context);
    final body = ValueListenableBuilder<_QueueBody>(
      key: ObjectKey(owner),
      valueListenable: owner.body,
      builder: (_, state, _) => _body(owner, state),
    );
    return PopScope(
      onPopInvokedWithResult: (popped, _) {
        if (!popped) return;
        _leaving = true;
        _visible = false;
        owner.watch(false);
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(context.l10n.downloads, overflow: TextOverflow.ellipsis),
          actions: [_actions(owner)],
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: settings == null || !owner.artwork
                  ? body
                  : BookCoverWindow(revision: owner, settings: settings, child: body),
            ),
          ),
        ),
      ),
    );
  }
}

class _DownloadRow extends StatelessWidget {
  const _DownloadRow({
    super.key,
    required this.service,
    required this.job,
    required this.book,
    required this.artwork,
    required this.active,
    required this.player,
  });
  final SourceLibrary service;
  final DownloadJob job;
  final Book? book;
  final bool artwork;
  final bool active;
  final bool player;

  Future<void> _change(
    BuildContext context,
    Future<void> Function(int) update,
  ) async {
    try {
      await update(job.bookId);
    } catch (error) {
      if (context.mounted && ModalRoute.isCurrentOf(context) != false &&
          DownloadScope.of(context) == service && SecurityScope.maybeOf(context)?.sealed != true) {
        notify(context, context.l10n.problem(error));
      }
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
    final compact = !player && (MediaQuery.sizeOf(context).width < 380 ||
        MediaQuery.textScalerOf(context).scale(14) > 20);
    final foreground = player ? colors.onPrimaryContainer : colors.onSurface;
    final width = player ? 32.0 : 44.0;
    final progress = ExcludeSemantics(
      // The adjacent localized status already exposes the exact count.
      child: LinearProgressIndicator(
        value: job.total > 0 ? (job.completed / job.total).clamp(0.0, 1.0) : 0.0,
        minHeight: 4,
      ),
    );
    final toggle = IconButton.filledTonal(
      tooltip: retry ? strings.retry : paused ? strings.resume : strings.pause,
      icon: Icon(
        retry ? Icons.refresh_rounded : paused ? Icons.play_arrow_rounded : Icons.pause_rounded,
      ),
      onPressed: () => _change(context, retry || paused ? queue.resume : queue.pause),
    );
    final cancel = IconButton(
      tooltip: strings.cancelDownload,
      icon: const Icon(Icons.close_rounded),
      onPressed: () => _change(context, queue.cancel),
    );
    return Semantics(
      container: true,
      child: Material(
        color: player
            ? colors.primaryContainer
            : active
            ? colors.surfaceContainerHigh
            : colors.surfaceContainerLow,
        borderRadius: Space.control,
        clipBehavior: Clip.antiAlias,
        elevation: player ? 2 : 0,
        child: Padding(
          padding: const EdgeInsets.all(Space.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  if (artwork) ...[
                    ExcludeSemantics(
                      child: book == null
                          ? SizedBox(
                              width: width,
                              height: width * Space.coverRatio,
                              child: ClipRRect(
                                borderRadius: Space.book,
                                child: MissingBookCover(seed: job.bookId),
                              ),
                            )
                          : BookCover(book: book!, library: service.library, width: width),
                    ),
                    const SizedBox(width: Space.md),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          job.title,
                          maxLines: player ? 1 : 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall?.copyWith(color: foreground),
                        ),
                        const SizedBox(height: Space.xs),
                        Text(
                          status,
                          maxLines: player ? 2 : null,
                          overflow: player ? TextOverflow.ellipsis : null,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: player ? foreground : colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (!compact) toggle,
                  if (!player && !compact) cancel,
                ],
              ),
              if (compact)
                Row(
                  children: [
                    Expanded(child: progress),
                    const SizedBox(width: Space.sm),
                    toggle,
                    cancel,
                  ],
                )
              else ...[
                const SizedBox(height: Space.sm),
                progress,
              ],
              if (!player && job.failure != null) ...[
                const SizedBox(height: Space.sm),
                Text(
                  strings.failure(job.failure!),
                  style: theme.textTheme.bodySmall?.copyWith(color: colors.error),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
