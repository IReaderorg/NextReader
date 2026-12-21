import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart';
import '../../../design/controls.dart';
import '../../../design/motion.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart';
import '../../library/presentation/book_cover.dart';
import '../domain/downloads.dart';
import '../domain/source_library.dart';
import '../domain/storage_cleanup.dart';
import '../download_services.dart';

Future<void> showStorageCleanup(
  BuildContext context, {
  VoidCallback? onDiagnostics,
}) => Navigator.push<void>(
  context,
  MaterialPageRoute(
    builder: (_) => StorageCleanupPage(onDiagnostics: onDiagnostics),
  ),
);

enum _Selection { read, all }

enum _CleanupStep { previewing, confirming, applying }

class StorageCleanupPage extends StatefulWidget {
  const StorageCleanupPage({super.key, this.service, this.onDiagnostics});
  final SourceLibrary? service;
  final VoidCallback? onDiagnostics;

  @override
  State<StorageCleanupPage> createState() => _StorageCleanupPageState();
}

class _StorageCleanupPageState extends State<StorageCleanupPage> {
  late final SourceLibrary _service =
      widget.service ?? DownloadScope.of(context);
  late final StorageCleanup _storage = _service.library;
  final _items = <StorageItem>[];
  StoragePage? _page;
  _CleanupStep? _step;
  bool _loading = false;
  bool _failed = false;
  bool get _locked => _step != null || _loading;

  @override
  void initState() {
    super.initState();
    unawaited(_scan());
  }

  Future<void> _scan([String? cursor]) async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _failed = false;
      if (cursor == null) {
        _page = null;
        _items.clear();
      }
    });
    try {
      final result = await _storage.storagePage(cursor: cursor);
      if (!mounted) return;
      setState(() {
        _items.addAll(result.items);
        _page = result;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      final stale =
          error is DownloadException && error.issue == DownloadIssue.stale;
      setState(() {
        _loading = false;
        _failed = true;
        if (stale) {
          _page = null;
          _items.clear();
        }
      });
      if (stale) notify(context, context.l10n.storageHubChanged);
    }
  }

  Future<void> _clean({int? bookId, required bool onlyReadChapters}) async {
    if (_locked) return;
    final route = ModalRoute.of(context);
    setState(() => _step = _CleanupStep.previewing);
    try {
      final preview = await _storage.storagePreview(
        bookId: bookId,
        onlyReadChapters: onlyReadChapters,
      );
      // Back starts a transition before Flutter disposes this page.
      if (!mounted || route?.isCurrent != true) return;
      final strings = context.l10n;
      if (preview.chapters == 0) {
        notify(context, strings.storageHubChanged);
        await _scan();
        return;
      }
      setState(() => _step = _CleanupStep.confirming);
      final accepted = await confirmReaderAction(
        context,
        bookId == null
            ? strings.storageHubCleanTitle
            : onlyReadChapters
            ? strings.storageHubReadTitle
            : strings.storageHubRemoveTitle(preview.bookTitle!),
        bookId == null
            ? strings.storageHubCleanDetail(preview.chapters, preview.books)
            : strings.storageHubRemoveDetail(preview.chapters),
        action: bookId == null ? strings.storageHubClean : null,
      );
      if (!accepted || !mounted || route?.isCurrent != true) return;
      setState(() => _step = _CleanupStep.applying);
      final removed = await _storage.storageCleanup(preview);
      if (!mounted || route?.isActive != true) return;
      notify(context, context.l10n.storageHubRemoved(removed));
      await _scan();
    } catch (error) {
      if (!mounted || route?.isActive != true) return;
      final strings = context.l10n;
      notify(context, switch (error) {
        DownloadException(
          issue: DownloadIssue.stale || DownloadIssue.unavailable,
        ) =>
          strings.storageHubChanged,
        DownloadException(issue: DownloadIssue.limit) =>
          strings.storageHubLimit,
        DownloadException(issue: DownloadIssue.busy) => strings.downloadBusy,
        _ => strings.storageHubFailed,
      });
      await _scan();
    } finally {
      if (mounted) setState(() => _step = null);
    }
  }

  Future<void> _clearImageCache() async {
    final cache = PaintingBinding.instance.imageCache;
    cache.clear();
    cache.clearLiveImages();
    if (!mounted) return;
    setState(() {});
    notify(context, context.l10n.storageHubImageCacheCleared);
  }

  Future<void> _resetReaderDefaults(ReadingPreferences settings) async {
    final strings = context.l10n;
    final confirmed =
        await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(strings.storageHubResetReaderTitle),
            content: Text(strings.storageHubResetReaderDetail),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(strings.cancel),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(strings.reset),
              ),
            ],
          ),
        ) ??
        false;
    if (!confirmed || !mounted) return;
    try {
      await settings.resetReaderDefaults();
      if (mounted) notify(context, context.l10n.storageHubReaderResetDone);
    } catch (_) {
      if (mounted) notify(context, context.l10n.readerOptionFailed);
    }
  }

  Future<void> _resetCustomThemes(ReadingPreferences settings) async {
    final strings = context.l10n;
    final confirmed =
        await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(strings.storageHubResetThemesTitle),
            content: Text(strings.storageHubResetThemesDetail),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(strings.cancel),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(strings.reset),
              ),
            ],
          ),
        ) ??
        false;
    if (!confirmed || !mounted) return;
    try {
      await settings.clearSavedThemes();
      if (mounted) {
        setState(() {});
        notify(context, context.l10n.storageHubResetThemesDone);
      }
    } catch (_) {
      if (mounted) notify(context, context.l10n.readerOptionFailed);
    }
  }

  Future<void> _resetLibraryLayout(ReadingPreferences settings) async {
    final strings = context.l10n;
    final confirmed =
        await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(strings.storageHubResetLibraryTitle),
            content: Text(strings.storageHubResetLibraryDetail),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(strings.cancel),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(strings.reset),
              ),
            ],
          ),
        ) ??
        false;
    if (!confirmed || !mounted) return;
    try {
      await settings.resetLibraryDisplayDefaults();
      if (mounted) notify(context, context.l10n.storageHubResetLibraryDone);
    } catch (_) {
      if (mounted) notify(context, context.l10n.readerOptionFailed);
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    return Scaffold(
      appBar: AppBar(
        title: Text(strings.appHomeStorage),
        actions: [
          IconButton(
            tooltip: strings.storageHubRescan,
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _locked ? null : () => _scan(),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: _body(strings),
          ),
        ),
      ),
    );
  }

  Widget _body(AppStrings strings) {
    final page = _page;
    if (page == null) {
      if (!_failed) return const Center(child: LoadingSpinner());
      return EmptyPanel(
        title: strings.storageHubScanFailed,
        message: strings.storageHubScanHint,
        action: FilledButton(
          onPressed: () => _scan(),
          child: Text(strings.retry),
        ),
      );
    }
    final next = page.nextCursor;
    final settings = ReadingScope.maybeOf(context);
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      itemCount: 1 + _items.length + (next == null ? 0 : 1) + 1,
      itemBuilder: (_, index) {
        if (index == 0) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_locked && _step != _CleanupStep.confirming)
                const LoadingBar(),
              _summary(strings, page),
              const SizedBox(height: Space.lg),
              SectionHeader(strings.storageHubBooksHere),
              if (_items.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(24),
                  child: Center(child: Text(strings.shelfEmpty)),
                ),
            ],
          );
        }
        if (index <= _items.length) return _row(strings, _items[index - 1]);
        if (next != null && index == _items.length + 1) {
          return _loading
              ? const Center(child: LoadingSpinner())
              : TextButton(
                  onPressed: _locked ? null : () => _scan(next),
                  child: Text(_failed ? strings.retry : strings.nextPage),
                );
        }
        return _maintenance(strings, settings);
      },
    );
  }

  Widget _maintenance(AppStrings strings, ReadingPreferences? settings) {
    final cache = PaintingBinding.instance.imageCache;
    final kb = (cache.currentSizeBytes / 1024).round();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: Space.lg),
        SectionHeader(strings.storageHubMaintenance),
        SettingsGroup(
          children: [
            ActionTile(
              icon: Icons.photo_library_outlined,
              title: strings.storageHubClearImageCache,
              subtitle: strings.storageHubImageCacheDetail(
                cache.currentSize,
                kb,
              ),
              onTap: _locked ? null : _clearImageCache,
            ),
            if (settings != null)
              ActionTile(
                icon: Icons.restart_alt_rounded,
                title: strings.storageHubResetReader,
                subtitle: strings.storageHubResetReaderHint,
                onTap: _locked ? null : () => _resetReaderDefaults(settings),
              ),
            if (settings != null && settings.savedThemes.isNotEmpty)
              ActionTile(
                icon: Icons.palette_outlined,
                title: strings.storageHubResetThemes,
                subtitle: strings.storageHubResetThemesHint,
                onTap: _locked ? null : () => _resetCustomThemes(settings),
              ),
            if (settings != null)
              ActionTile(
                icon: Icons.view_quilt_outlined,
                title: strings.storageHubResetLibrary,
                subtitle: strings.storageHubResetLibraryHint,
                onTap: _locked ? null : () => _resetLibraryLayout(settings),
              ),
            if (settings != null && widget.onDiagnostics != null)
              ActionTile(
                icon: Icons.health_and_safety_outlined,
                title: strings.diagnosticsTitle,
                subtitle: strings.storageHubDiagnosticsHint,
                onTap: _locked ? null : widget.onDiagnostics,
              ),
          ],
        ),
      ],
    );
  }

  Widget _summary(AppStrings strings, StoragePage page) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Card(
      color: colors.surfaceContainerLow,
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              strings.storageHubSummary,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: Space.md),
            Wrap(
              spacing: Space.lg,
              runSpacing: Space.sm,
              children: [
                _Metric(strings.books, strings.formatNumber(page.books)),
                _Metric(
                  strings.downloadedChapters,
                  strings.storageHubOfflineRatio(page.offline, page.chapters),
                ),
                _Metric(
                  strings.storageHubLinked,
                  strings.formatNumber(page.linked),
                ),
                _Metric(
                  strings.storageHubReclaimable,
                  strings.formatNumber(page.reclaimable),
                ),
              ],
            ),
            const SizedBox(height: Space.md),
            if (page.protectedChapters > 0) ...[
              Text(
                strings.storageHubProtected(page.protectedChapters),
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: Space.md),
            ],
            FilledButton.tonalIcon(
              onPressed: _locked || page.reclaimable == 0
                  ? null
                  : () => _clean(onlyReadChapters: true),
              icon: const Icon(Icons.cleaning_services_rounded),
              label: Text(
                page.reclaimable == 0
                    ? strings.storageHubNoRead
                    : strings.storageHubCleanRead(page.reclaimable),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _row(AppStrings strings, StorageItem row) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: Space.sm),
      child: Material(
        color: colors.surfaceContainerLow,
        borderRadius: Space.control,
        child: ListTile(
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: 6,
          ),
          leading: BookCover(
            book: row.book,
            library: _service.library,
            width: 40,
          ),
          title: Text(
            row.book.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Text(
            row.linked
                ? strings.storageHubOnlineRow(row.offline, row.book.count)
                : strings.storageHubLocalRow(row.offline, row.book.count),
          ),
          trailing: row.removable == 0
              ? null
              : PopupMenuButton<_Selection>(
                  tooltip: strings.storageHubBookActions,
                  enabled: !_locked,
                  onSelected: (value) => _clean(
                    bookId: row.book.id,
                    onlyReadChapters: value == _Selection.read,
                  ),
                  itemBuilder: (_) => [
                    if (row.readRemovable > 0)
                      PopupMenuItem(
                        value: _Selection.read,
                        child: Text(
                          strings.storageHubCleanRead(row.readRemovable),
                        ),
                      ),
                    PopupMenuItem(
                      value: _Selection.all,
                      child: Text(strings.storageHubRemoveAll(row.removable)),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}

class _Metric extends StatelessWidget {
  const _Metric(this.label, this.value);
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          value,
          style: theme.textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.w700,
            color: theme.colorScheme.primary,
          ),
        ),
        Text(
          label,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}
