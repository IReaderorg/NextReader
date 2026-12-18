import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../library/domain/library.dart';
import '../../library/presentation/book_cover.dart';
import '../domain/source_library.dart';
import '../download_services.dart';

Future<void> showStorageCleanup(BuildContext context) => Navigator.push<void>(
  context,
  MaterialPageRoute(builder: (_) => const StorageCleanupPage()),
);

final class BookStorageSummary {
  const BookStorageSummary({
    required this.book,
    required this.linked,
    required this.totalChapters,
    required this.downloadedIndices,
    required this.readDownloadedIndices,
  });

  final Book book;
  final bool linked;
  final int totalChapters;
  final Set<int> downloadedIndices;
  final Set<int> readDownloadedIndices;

  int get downloadedCount => downloadedIndices.length;
  int get readDownloadedCount => readDownloadedIndices.length;
}

class StorageCleanupPage extends StatefulWidget {
  const StorageCleanupPage({super.key, this.service});
  final SourceLibrary? service;

  @override
  State<StorageCleanupPage> createState() => _StorageCleanupPageState();
}

class _StorageCleanupPageState extends State<StorageCleanupPage> {
  late final SourceLibrary _service =
      widget.service ?? DownloadScope.of(context);
  late Future<List<BookStorageSummary>> _report = _scan();
  bool _busy = false;

  Future<List<BookStorageSummary>> _scan() async {
    final books = await _service.library.books();
    final linkedIds = (await _service.library.linkedIds()).toSet();
    final rows = <BookStorageSummary>[];
    for (final book in books) {
      final chapters = await _service.library.contents(book.id);
      final downloaded = <int>{};
      final readDownloaded = <int>{};
      for (var i = 0; i < chapters.length; i++) {
        final c = chapters[i];
        if (c.available) {
          downloaded.add(i);
          if (c.wasRead) readDownloaded.add(i);
        }
      }
      rows.add(
        BookStorageSummary(
          book: book,
          linked: linkedIds.contains(book.id),
          totalChapters: chapters.length,
          downloadedIndices: downloaded,
          readDownloadedIndices: readDownloaded,
        ),
      );
    }
    rows.sort((a, b) => b.downloadedCount.compareTo(a.downloadedCount));
    return rows;
  }

  Future<void> _cleanReadAcrossLibrary(List<BookStorageSummary> rows) async {
    final targets = [
      for (final row in rows)
        if (row.linked && row.readDownloadedCount > 0) row,
    ];
    if (targets.isEmpty) return;
    final total = targets.fold<int>(0, (sum, r) => sum + r.readDownloadedCount);
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Clean read downloads?'),
        content: Text(
          'Remove offline copies of $total read chapters across ${targets.length} online-linked book(s)? Your books, bookmarks, and reading progress stay in your library.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('Clean'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    var cleaned = 0;
    try {
      for (final row in targets) {
        await _service.evictMany(row.book.id, row.readDownloadedIndices);
        cleaned += row.readDownloadedCount;
      }
      if (mounted) {
        notify(context, 'Removed $cleaned read offline chapters.');
        setState(() => _report = _scan());
      }
    } catch (_) {
      if (mounted) {
        notify(context, 'Some downloaded chapters could not be removed.');
        setState(() => _report = _scan());
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _evictBook(
    BookStorageSummary row, {
    required bool readOnly,
  }) async {
    final indices = readOnly
        ? row.readDownloadedIndices
        : row.downloadedIndices;
    if (indices.isEmpty) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(
          readOnly
              ? 'Clean read chapters?'
              : 'Remove downloads for ${row.book.title}?',
        ),
        content: Text(
          'Remove ${indices.length} offline chapter(s)? You can re-download them anytime from the source.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await _service.evictMany(row.book.id, indices);
      if (mounted) {
        notify(context, 'Removed ${indices.length} downloaded chapter(s).');
        setState(() => _report = _scan());
      }
    } catch (_) {
      if (mounted) notify(context, 'Could not remove downloaded chapters.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Storage & cleanup'),
        actions: [
          IconButton(
            tooltip: 'Rescan library',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _busy ? null : () => setState(() => _report = _scan()),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: FutureBuilder<List<BookStorageSummary>>(
              future: _report,
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return EmptyPanel(
                    title: 'Storage scan unavailable',
                    message: 'Could not inspect offline chapters right now.',
                    action: FilledButton(
                      onPressed: () => setState(() => _report = _scan()),
                      child: const Text('Retry'),
                    ),
                  );
                }
                final rows = snapshot.data;
                if (rows == null) {
                  return const Center(child: CircularProgressIndicator());
                }
                final totalOffline = rows.fold<int>(
                  0,
                  (sum, r) => sum + r.downloadedCount,
                );
                final reclaimable = rows.fold<int>(
                  0,
                  (sum, r) => sum + (r.linked ? r.readDownloadedCount : 0),
                );
                final linkedCount = rows.where((r) => r.linked).length;

                return ListView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                  children: [
                    if (_busy) const LinearProgressIndicator(),
                    Card(
                      color: colors.surfaceContainerLow,
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(18),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              'Offline library summary',
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: Space.md),
                            Wrap(
                              spacing: Space.lg,
                              runSpacing: Space.sm,
                              children: [
                                _Metric('Books', '${rows.length}'),
                                _Metric('Offline chapters', '$totalOffline'),
                                _Metric('Online-linked', '$linkedCount'),
                                _Metric('Read & cleanable', '$reclaimable'),
                              ],
                            ),
                            const SizedBox(height: Space.md),
                            FilledButton.tonalIcon(
                              onPressed: _busy || reclaimable == 0
                                  ? null
                                  : () => _cleanReadAcrossLibrary(rows),
                              icon: const Icon(Icons.cleaning_services_rounded),
                              label: Text(
                                reclaimable == 0
                                    ? 'No read downloads to clean'
                                    : 'Clean $reclaimable read download(s)',
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: Space.lg),
                    const SectionHeader('Books on device'),
                    if (rows.isEmpty)
                      const Padding(
                        padding: EdgeInsets.all(24),
                        child: Center(child: Text('Your library is empty.')),
                      )
                    else
                      for (final row in rows)
                        Padding(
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
                                '${row.downloadedCount}/${row.totalChapters} offline · ${row.linked ? 'Online source' : 'Local file'}',
                              ),
                              trailing: !row.linked || row.downloadedCount == 0
                                  ? null
                                  : PopupMenuButton<String>(
                                      tooltip: 'Book cleanup actions',
                                      enabled: !_busy,
                                      onSelected: (value) => _evictBook(
                                        row,
                                        readOnly: value == 'read',
                                      ),
                                      itemBuilder: (_) => [
                                        if (row.readDownloadedCount > 0)
                                          PopupMenuItem(
                                            value: 'read',
                                            child: Text(
                                              'Clean ${row.readDownloadedCount} read',
                                            ),
                                          ),
                                        PopupMenuItem(
                                          value: 'all',
                                          child: Text(
                                            'Remove all ${row.downloadedCount} downloads',
                                          ),
                                        ),
                                      ],
                                    ),
                            ),
                          ),
                        ),
                  ],
                );
              },
            ),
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
