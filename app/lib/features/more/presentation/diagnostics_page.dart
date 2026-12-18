import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../downloads/domain/linked_library.dart';
import '../../downloads/download_services.dart';
import '../../library/domain/library.dart';
import '../../security/security_controller.dart';
import '../../sources/source_services.dart';
import '../../storage/storage_scope.dart';

typedef _DiagnosticsSnapshot = ({
  String runtime,
  int books,
  int linkedBooks,
  int chapters,
  int downloadedChapters,
  int unreadChapters,
  int categories,
  int enabledSources,
  int totalSources,
  int queuedDownloads,
  String appLock,
  String adultLock,
  String backupDestination,
});

/// Read-only application health and support diagnostics screen.
/// Never includes credentials, tokens, or private paths in the exported summary.
class DiagnosticsPage extends StatefulWidget {
  const DiagnosticsPage({super.key, required this.library});

  final LibraryRepository library;

  @override
  State<DiagnosticsPage> createState() => _DiagnosticsPageState();
}

class _DiagnosticsPageState extends State<DiagnosticsPage> {
  Future<_DiagnosticsSnapshot>? _loading;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _loading ??= _collect();
  }

  Future<_DiagnosticsSnapshot> _collect() async {
    final downloads = context
        .getInheritedWidgetOfExactType<DownloadScope>()
        ?.downloads;
    final security = SecurityScope.maybeOf(context);
    final storage = StorageScope.of(context);

    final books = await widget.library.books();
    final categories = await widget.library.collections();
    final linkedCount = widget.library is LinkedLibrary
        ? (await (widget.library as LinkedLibrary).linkedIds()).length
        : 0;

    var totalChapters = 0;
    var downloadedChapters = 0;
    var unreadChapters = 0;
    for (final book in books) {
      totalChapters += book.count;
      downloadedChapters += book.downloaded ?? 0;
      unreadChapters +=
          book.unread ?? (book.finished ? 0 : book.count - book.chapter);
    }

    final sources = sourceRegistry.entries;
    final enabledSources = sources.where((entry) => entry.enabled).length;
    final queuedDownloads = downloads?.queue.jobs.length ?? 0;

    final runtime = kIsWeb
        ? 'Web (nextreader-server)'
        : switch (defaultTargetPlatform) {
            TargetPlatform.android => 'Android',
            TargetPlatform.windows => 'Windows',
            TargetPlatform.linux => 'Linux',
            TargetPlatform.macOS => 'macOS',
            TargetPlatform.iOS => 'iOS',
            TargetPlatform.fuchsia => 'Fuchsia',
          };

    final appLock = security == null || !security.ready
        ? 'Unavailable'
        : security.profile.protected
        ? 'Enabled (${security.profile.credential?.kind.name ?? 'active'})'
        : 'Off';
    final adultLock = security == null || !security.ready
        ? 'Unavailable'
        : security.profile.adultLock
        ? 'Enabled'
        : 'Off';
    final backupDestination = storage?.label ?? 'App storage';

    return (
      runtime: runtime,
      books: books.length,
      linkedBooks: linkedCount,
      chapters: totalChapters,
      downloadedChapters: downloadedChapters,
      unreadChapters: unreadChapters,
      categories: categories.length,
      enabledSources: enabledSources,
      totalSources: sources.length,
      queuedDownloads: queuedDownloads,
      appLock: appLock,
      adultLock: adultLock,
      backupDestination: backupDestination,
    );
  }

  void _refresh() {
    setState(() {
      _loading = _collect();
    });
  }

  String _formatReport(_DiagnosticsSnapshot data) => [
    'NextReader Diagnostics',
    'Runtime: ${data.runtime}',
    'Books: ${data.books} (${data.linkedBooks} linked, ${data.books - data.linkedBooks} local)',
    'Chapters: ${data.chapters} (${data.downloadedChapters} offline, ${data.unreadChapters} unread)',
    'Categories: ${data.categories}',
    'WASM Sources: ${data.enabledSources} enabled / ${data.totalSources} installed',
    'Download Queue: ${data.queuedDownloads} queued',
    'App Lock: ${data.appLock}',
    'Adult Content Lock: ${data.adultLock}',
    'Backup Destination: ${data.backupDestination}',
  ].join('\n');

  Future<void> _copy(_DiagnosticsSnapshot data) async {
    await Clipboard.setData(ClipboardData(text: _formatReport(data)));
    if (mounted) notify(context, 'Diagnostic report copied');
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Diagnostics'),
      actions: [
        IconButton(
          tooltip: 'Refresh diagnostics',
          onPressed: _refresh,
          icon: const Icon(Icons.refresh_rounded),
        ),
      ],
    ),
    body: FutureBuilder<_DiagnosticsSnapshot>(
      future: _loading,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return EmptyPanel(
            title: 'Diagnostics unavailable',
            message: 'Could not read current library and runtime metrics.',
            action: TextButton(onPressed: _refresh, child: const Text('Retry')),
          );
        }
        final data = snapshot.data;
        if (data == null) {
          return const Center(child: CircularProgressIndicator());
        }
        return Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(
                Space.lg,
                Space.sm,
                Space.lg,
                Space.xl,
              ),
              children: [
                const SectionHeader('Runtime'),
                SettingsGroup(
                  children: [
                    ListTile(
                      leading: const Icon(Icons.memory_rounded),
                      title: const Text('Platform'),
                      subtitle: Text(data.runtime),
                    ),
                    ListTile(
                      leading: const Icon(Icons.folder_outlined),
                      title: const Text('Backup destination'),
                      subtitle: Text(data.backupDestination),
                    ),
                  ],
                ),
                const SizedBox(height: Space.lg),
                const SectionHeader('Library health'),
                SettingsGroup(
                  children: [
                    ListTile(
                      leading: const Icon(Icons.auto_stories_outlined),
                      title: const Text('Books'),
                      subtitle: Text(
                        '${data.books} total · ${data.linkedBooks} linked · ${data.books - data.linkedBooks} local',
                      ),
                    ),
                    ListTile(
                      leading: const Icon(Icons.menu_book_outlined),
                      title: const Text('Chapters'),
                      subtitle: Text(
                        '${data.chapters} total · ${data.downloadedChapters} offline · ${data.unreadChapters} unread',
                      ),
                    ),
                    ListTile(
                      leading: const Icon(Icons.category_outlined),
                      title: const Text('Categories'),
                      subtitle: Text('${data.categories}'),
                    ),
                  ],
                ),
                const SizedBox(height: Space.lg),
                const SectionHeader('Sources and privacy'),
                SettingsGroup(
                  children: [
                    ListTile(
                      leading: const Icon(Icons.extension_outlined),
                      title: const Text('External WASM sources'),
                      subtitle: Text(
                        '${data.enabledSources} enabled · ${data.totalSources} installed',
                      ),
                    ),
                    ListTile(
                      leading: const Icon(Icons.download_outlined),
                      title: const Text('Download queue'),
                      subtitle: Text('${data.queuedDownloads} queued'),
                    ),
                    ListTile(
                      leading: const Icon(Icons.lock_outline_rounded),
                      title: const Text('App lock'),
                      subtitle: Text(
                        '${data.appLock} · Adult lock: ${data.adultLock}',
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: Space.lg),
                FilledButton.tonalIcon(
                  onPressed: () => _copy(data),
                  icon: const Icon(Icons.copy_rounded),
                  label: const Text('Copy diagnostic report'),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}
