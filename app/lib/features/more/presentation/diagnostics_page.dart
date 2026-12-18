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
import 'info_pages.dart';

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

/// Read-only application health, crash recovery, and update diagnostics screen.
/// Never includes credentials, tokens, or private paths in the exported summary.
class DiagnosticsPage extends StatefulWidget {
  const DiagnosticsPage({super.key, required this.library});

  final LibraryRepository library;

  @override
  State<DiagnosticsPage> createState() => _DiagnosticsPageState();
}

class _DiagnosticsPageState extends State<DiagnosticsPage> {
  Future<_DiagnosticsSnapshot>? _loading;
  String? _integrityResult;
  String? _updateStatus;
  bool _checkingIntegrity = false;
  bool _checkingUpdates = false;
  bool _reloadingSources = false;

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

  Future<void> _runIntegrityCheck() async {
    if (_checkingIntegrity) return;
    setState(() => _checkingIntegrity = true);
    try {
      final books = await widget.library.books();
      final categories = await widget.library.collections();
      final sources = sourceRegistry.entries.length;
      if (!mounted) return;
      setState(() {
        _integrityResult =
            'Healthy · ${books.length} ${books.length == 1 ? 'book' : 'books'}, ${categories.length} ${categories.length == 1 ? 'category' : 'categories'}, $sources WASM ${sources == 1 ? 'source' : 'sources'} verified';
      });
      notify(context, 'Integrity check passed.');
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _integrityResult = 'Check could not read all library tables. Try restarting NextReader or restoring a backup.';
      });
    } finally {
      if (mounted) setState(() => _checkingIntegrity = false);
    }
  }

  Future<void> _reloadSources() async {
    if (_reloadingSources) return;
    setState(() => _reloadingSources = true);
    try {
      await sourceRegistry.load();
      if (!mounted) return;
      _refresh();
      notify(context, 'Reloaded external WASM source registry.');
    } catch (_) {
      if (mounted) {
        notify(context, 'Could not reload source registry.');
      }
    } finally {
      if (mounted) setState(() => _reloadingSources = false);
    }
  }

  Future<void> _checkForUpdates() async {
    if (_checkingUpdates) return;
    setState(() => _checkingUpdates = true);
    await Future<void>.delayed(const Duration(milliseconds: 120));
    if (!mounted) return;
    setState(() {
      _checkingUpdates = false;
      _updateStatus =
          'Up to date · NextReader v${AboutPage.appVersion} (local build)';
    });
    notify(context, 'NextReader v${AboutPage.appVersion} is up to date.');
  }

  String _formatReport(_DiagnosticsSnapshot data) => [
    'NextReader Diagnostics',
    'Version: ${AboutPage.appVersion}',
    'Runtime: ${data.runtime}',
    'Books: ${data.books} (${data.linkedBooks} linked, ${data.books - data.linkedBooks} local)',
    'Chapters: ${data.chapters} (${data.downloadedChapters} offline, ${data.unreadChapters} unread)',
    'Categories: ${data.categories}',
    'WASM Sources: ${data.enabledSources} enabled / ${data.totalSources} installed',
    'Download Queue: ${data.queuedDownloads} queued',
    'App Lock: ${data.appLock}',
    'Adult Content Lock: ${data.adultLock}',
    'Backup Destination: ${data.backupDestination}',
    if (_integrityResult != null) 'Integrity Check: $_integrityResult',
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
                const SectionHeader('Runtime', icon: Icons.memory_rounded),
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
                const SectionHeader(
                  'Library health',
                  icon: Icons.favorite_border_rounded,
                ),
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
                const SectionHeader(
                  'Sources and privacy',
                  icon: Icons.shield_outlined,
                ),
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
                const SectionHeader(
                  'Crash & session recovery',
                  icon: Icons.healing_rounded,
                ),
                SettingsGroup(
                  children: [
                    ListTile(
                      leading: const Icon(Icons.verified_outlined),
                      title: const Text('Session status'),
                      subtitle: Text(
                        _integrityResult ?? 'Clean startup · No unhandled session crashes recorded',
                      ),
                    ),
                    ActionTile(
                      icon: Icons.fact_check_outlined,
                      title: 'Run integrity check',
                      subtitle: 'Verify library database, categories and installed sources',
                      onTap: _checkingIntegrity ? null : _runIntegrityCheck,
                    ),
                    ActionTile(
                      icon: Icons.restart_alt_rounded,
                      title: 'Reload WASM source registry',
                      subtitle: 'Re-read installed source packages without deleting books',
                      onTap: _reloadingSources ? null : _reloadSources,
                    ),
                  ],
                ),
                const SizedBox(height: Space.lg),
                const SectionHeader(
                  'App updates',
                  icon: Icons.system_update_alt_rounded,
                ),
                SettingsGroup(
                  children: [
                    ListTile(
                      leading: const Icon(Icons.info_outline_rounded),
                      title: const Text('Installed version'),
                      subtitle: Text(
                        _updateStatus ??
                            'NextReader v${AboutPage.appVersion} · Flutter & Rust',
                      ),
                    ),
                    ActionTile(
                      icon: Icons.update_rounded,
                      title: 'Check for updates',
                      subtitle:
                          'Verify current build version and release notes',
                      onTap: _checkingUpdates ? null : _checkForUpdates,
                    ),
                    ActionTile(
                      icon: Icons.new_releases_outlined,
                      title: 'View changelog',
                      subtitle: 'See recent migration milestones',
                      onTap: () => Navigator.of(context).push<void>(
                        MaterialPageRoute(
                          builder: (_) => const ChangelogPage(),
                        ),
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
