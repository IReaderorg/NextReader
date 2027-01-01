import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/motion.dart';
import '../../../design/navigation.dart';
import '../../../l10n/app_strings.dart';
import '../../downloads/download_services.dart';
import '../../security/security_controller.dart';
import '../domain/registry.dart';
import '../domain/source.dart';
import '../domain/wasm_backend.dart';
import 'shared.dart' show sourceSubtitle;
import 'source_badge.dart';
import 'user_agent_dialog.dart';

class AdvancedNetworkPage extends StatefulWidget {
  const AdvancedNetworkPage({
    super.key,
    required this.registry,
    required this.backend,
    this.embedded = false,
    this.extra,
  });

  final SourceRegistry registry;
  final SourceSessionControls backend;
  final bool embedded;
  final Widget? extra;

  @override
  State<AdvancedNetworkPage> createState() => _AdvancedNetworkPageState();
}

class _AdvancedNetworkPageState extends State<AdvancedNetworkPage> {
  bool _busy = false;
  late Future<void> _loaded = widget.registry.load();
  late Future<String> _agent = widget.backend.hostUserAgent();
  late Future<BookCacheStats>? _bookCache = _readBookCache();
  late Future<CoverCacheStats>? _coverCache = _readCoverCache();
  late Future<UpdateCacheStats>? _updateCache = _readUpdateCache();

  Future<BookCacheStats>? _readBookCache() {
    final Object backend = widget.backend;
    return backend is SourceBookCacheControls ? backend.bookCacheStats() : null;
  }

  Future<CoverCacheStats>? _readCoverCache() {
    final Object backend = widget.backend;
    return backend is SourceCoverCacheControls
        ? backend.coverCacheStats()
        : null;
  }

  Future<UpdateCacheStats>? _readUpdateCache() {
    final Object backend = widget.backend;
    return backend is SourceUpdateCacheControls
        ? backend.updateCacheStats()
        : null;
  }

  Future<void> _clearBookCache() async {
    final Object backend = widget.backend;
    if (_busy || backend is! SourceBookCacheControls) return;
    setState(() => _busy = true);
    try {
      final stats = await backend.bookCacheStats(clear: true);
      if (!mounted) return;
      setState(() => _bookCache = Future.value(stats));
      notify(context, context.l10n.networkBookCacheCleared);
    } catch (_) {
      if (mounted) notify(context, context.l10n.networkFailed);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _clearCoverCache() async {
    final Object backend = widget.backend;
    if (_busy || backend is! SourceCoverCacheControls) return;
    setState(() => _busy = true);
    try {
      final stats = await backend.coverCacheStats(clear: true);
      if (!mounted) return;
      context
          .getInheritedWidgetOfExactType<DownloadScope>()
          ?.downloads
          .covers
          ?.clearCache();
      setState(() => _coverCache = Future.value(stats));
      notify(context, context.l10n.networkCoverCacheCleared);
    } catch (_) {
      if (mounted) notify(context, context.l10n.networkFailed);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _clearUpdateCache() async {
    final Object backend = widget.backend;
    if (_busy || backend is! SourceUpdateCacheControls) return;
    setState(() => _busy = true);
    try {
      final stats = await backend.updateCacheStats(clear: true);
      if (!mounted) return;
      setState(() => _updateCache = Future.value(stats));
      notify(context, context.l10n.networkUpdateCacheCleared);
    } catch (_) {
      if (mounted) notify(context, context.l10n.networkFailed);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _formatBytes(AppStrings s, int bytes) {
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / 1024).ceil()} KB';
  }

  Future<void> _editGlobalAgent() async {
    final Object backend = widget.backend;
    if (_busy || backend is! SourceUserAgentControls) return;
    setState(() => _busy = true);
    try {
      final config = await backend.userAgentConfig();
      if (!mounted) return;
      final edited = await showUserAgentDialog(
        context,
        title: context.l10n.networkAgentGlobal,
        initialValue: config.globalUserAgent ?? '',
        defaultValue: config.defaultUserAgent,
      );
      if (edited == null || !mounted) return;
      final updated = await backend.setUserAgent(
        userAgent: edited.isEmpty ? null : edited,
      );
      if (!mounted) return;
      setState(() => _agent = Future.value(updated.effectiveUserAgent));
      notify(context, context.l10n.networkAgentSaved);
    } catch (_) {
      if (mounted) notify(context, context.l10n.networkFailed);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _clear(InstalledSource entry) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await clearSourceSession(context, widget.registry, widget.backend, entry);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final security = SecurityScope.maybeOf(context);
    if (security?.sealed == true) {
      return widget.embedded ? const SizedBox.shrink() : const Scaffold();
    }
    final content = SafeArea(
      top: !widget.embedded,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: FutureBuilder<void>(
            future: _loaded,
            builder: (context, load) {
              if (load.hasError) {
                return Center(
                  child: TextButton(
                    onPressed: () =>
                        setState(() => _loaded = widget.registry.reload()),
                    child: Text(s.retry),
                  ),
                );
              }
              if (load.connectionState != ConnectionState.done) {
                return const Center(child: LoadingSpinner.page());
              }
              return StreamBuilder<void>(
                stream: widget.registry.changes,
                builder: (context, _) {
                  final sources = security?.session.adultLocked == true
                      ? widget.registry.entries
                            .where((e) => !e.source.adult)
                            .toList()
                      : widget.registry.entries;
                  final hasExtra = widget.extra != null;
                  final hasBookCache = _bookCache != null;
                  final hasCoverCache = _coverCache != null;
                  final hasUpdateCache = _updateCache != null;
                  var nextHeader = 1;
                  final extraIndex = hasExtra ? nextHeader++ : -1;
                  final bookCacheIndex = hasBookCache ? nextHeader++ : -1;
                  final coverCacheIndex = hasCoverCache ? nextHeader++ : -1;
                  final updateCacheIndex = hasUpdateCache ? nextHeader++ : -1;
                  final headerCount = nextHeader + 1;
                  return ListView.builder(
                    itemCount:
                        headerCount + (sources.isEmpty ? 1 : sources.length),
                    itemBuilder: (context, index) {
                      if (index == 0) {
                        return FutureBuilder<String>(
                          future: _agent,
                          builder: (context, result) {
                            final agent = result.data;
                            return ListTile(
                              title: Text(s.networkAgent),
                              subtitle: result.hasError
                                  ? Text(s.networkFailed)
                                  : agent == null
                                  ? null
                                  : Text(
                                      agent,
                                      textDirection: TextDirection.ltr,
                                    ),
                              onTap:
                                  widget.backend is SourceUserAgentControls &&
                                      !_busy
                                  ? _editGlobalAgent
                                  : null,
                              trailing: result.hasError
                                  ? IconButton(
                                      tooltip: s.retry,
                                      onPressed: () => setState(
                                        () => _agent = widget.backend
                                            .hostUserAgent(),
                                      ),
                                      icon: const Icon(Icons.refresh),
                                    )
                                  : agent == null
                                  ? const LoadingSpinner()
                                  : IconButton(
                                      tooltip: s.copy,
                                      onPressed: () => copyText(context, agent),
                                      icon: const Icon(Icons.copy_outlined),
                                    ),
                            );
                          },
                        );
                      }
                      if (index == extraIndex) return widget.extra!;
                      if (index == bookCacheIndex) {
                        return FutureBuilder<BookCacheStats>(
                          future: _bookCache,
                          builder: (context, result) {
                            final stats = result.data;
                            return ListTile(
                              title: Text(s.networkBookCache),
                              subtitle: result.hasError
                                  ? Text(s.networkFailed)
                                  : stats == null
                                  ? null
                                  : Text(
                                      stats.bookCount == 0
                                          ? s.networkBookCacheEmpty
                                          : s.networkBookCacheCount(
                                              s.formatNumber(stats.bookCount),
                                              _formatBytes(s, stats.totalBytes),
                                            ),
                                    ),
                              trailing: result.hasError
                                  ? IconButton(
                                      tooltip: s.retry,
                                      onPressed: () => setState(
                                        () => _bookCache = _readBookCache(),
                                      ),
                                      icon: const Icon(Icons.refresh),
                                    )
                                  : stats == null
                                  ? const LoadingSpinner()
                                  : IconButton(
                                      tooltip: s.clear,
                                      onPressed: _busy || stats.bookCount == 0
                                          ? null
                                          : _clearBookCache,
                                      icon: const Icon(Icons.delete_outline),
                                    ),
                            );
                          },
                        );
                      }
                      if (index == coverCacheIndex) {
                        return FutureBuilder<CoverCacheStats>(
                          future: _coverCache,
                          builder: (context, result) {
                            final stats = result.data;
                            return ListTile(
                              title: Text(s.networkCoverCache),
                              subtitle: result.hasError
                                  ? Text(s.networkFailed)
                                  : stats == null
                                  ? null
                                  : Text(
                                      stats.fileCount == 0
                                          ? s.networkCoverCacheEmpty
                                          : s.networkCoverCacheCount(
                                              s.formatNumber(stats.fileCount),
                                              _formatBytes(s, stats.totalBytes),
                                            ),
                                    ),
                              trailing: result.hasError
                                  ? IconButton(
                                      tooltip: s.retry,
                                      onPressed: () => setState(
                                        () => _coverCache = _readCoverCache(),
                                      ),
                                      icon: const Icon(Icons.refresh),
                                    )
                                  : stats == null
                                  ? const LoadingSpinner()
                                  : IconButton(
                                      tooltip: s.clear,
                                      onPressed: _busy || stats.fileCount == 0
                                          ? null
                                          : _clearCoverCache,
                                      icon: const Icon(Icons.delete_outline),
                                    ),
                            );
                          },
                        );
                      }
                      if (index == updateCacheIndex) {
                        return FutureBuilder<UpdateCacheStats>(
                          future: _updateCache,
                          builder: (context, result) {
                            final stats = result.data;
                            return ListTile(
                              title: Text(s.networkUpdateCache),
                              subtitle: result.hasError
                                  ? Text(s.networkFailed)
                                  : stats == null
                                  ? null
                                  : Text(
                                      stats.fileCount == 0
                                          ? s.networkUpdateCacheEmpty
                                          : s.networkUpdateCacheCount(
                                              s.formatNumber(stats.fileCount),
                                              _formatBytes(s, stats.totalBytes),
                                            ),
                                    ),
                              trailing: result.hasError
                                  ? IconButton(
                                      tooltip: s.retry,
                                      onPressed: () => setState(
                                        () => _updateCache = _readUpdateCache(),
                                      ),
                                      icon: const Icon(Icons.refresh),
                                    )
                                  : stats == null
                                  ? const LoadingSpinner()
                                  : IconButton(
                                      tooltip: s.clear,
                                      onPressed: _busy || stats.fileCount == 0
                                          ? null
                                          : _clearUpdateCache,
                                      icon: const Icon(Icons.delete_outline),
                                    ),
                            );
                          },
                        );
                      }
                      if (index == headerCount - 1) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            SectionHeader(s.networkClear),
                            ListTile(subtitle: Text(s.networkBrowser)),
                            if (_busy) const LoadingBar(),
                          ],
                        );
                      }
                      if (sources.isEmpty) {
                        return ListTile(title: Text(s.noSources));
                      }
                      final entry = sources[index - headerCount];
                      final source = entry.source;
                      final identified = source.sha256.length == 64;
                      return ListTile(
                        leading: SourceBadge(source.name),
                        title: Text(
                          source.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          identified
                              ? sourceSubtitle(source)
                              : s.sourceReportMissing,
                        ),
                        trailing: const Icon(Icons.delete_outline),
                        enabled: identified && !_busy,
                        onTap: () => _clear(entry),
                      );
                    },
                  );
                },
              );
            },
          ),
        ),
      ),
    );
    if (widget.embedded) return content;
    return Scaffold(
      appBar: AppBar(title: Text(s.networkAdvanced)),
      body: content,
    );
  }
}

Future<void> clearSourceSession(
  BuildContext context,
  SourceRegistry registry,
  SourceSessionControls backend,
  InstalledSource entry,
) async {
  final source = entry.source;
  final owner = SecurityScope.maybeOf(context);
  final session = owner?.coverSession;
  final route = ModalRoute.of(context);
  bool visible() =>
      context.mounted &&
      owner?.sealed != true &&
      owner?.coverSession == session &&
      (!source.adult || owner?.session.adultLocked != true) &&
      identical(registry.find(source.id), entry);
  bool approved() =>
      visible() &&
      identical(owner, SecurityScope.maybeOf(context)) &&
      route?.isCurrent == true &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  if (!approved()) return;
  try {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => StreamBuilder<void>(
        stream: registry.changes,
        builder: (_, _) => ListenableBuilder(
          listenable: Listenable.merge([owner]),
          builder: (dialog, _) {
            final s = dialog.l10n;
            final security = SecurityScope.maybeOf(dialog);
            final valid = security?.sealed != true && visible();
            return AlertDialog(
              scrollable: true,
              title: Text(s.networkClear),
              content: !valid
                  ? Text(s.catalogChanged)
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          source.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(
                          s.sourceReportId(source.id),
                          textDirection: TextDirection.ltr,
                        ),
                        Text(s.sourceReportVersion(source.version)),
                        Text(s.sourceReportBase(source.base.origin)),
                        Text(
                          s.sourceReportFingerprint(source.sha256),
                          textDirection: TextDirection.ltr,
                        ),
                        const Divider(),
                        Text(s.networkClearHint),
                        Text(s.networkBrowser),
                      ],
                    ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialog, false),
                  child: Text(s.cancel),
                ),
                if (valid)
                  FilledButton(
                    onPressed: () => Navigator.pop(dialog, true),
                    child: Text(s.networkClear),
                  ),
              ],
            );
          },
        ),
      ),
    );
    if (confirmed != true || !approved()) return;
    await backend.clearSession(source, approved: approved);
    if (context.mounted && approved()) {
      notify(context, context.l10n.networkCleared);
    }
  } catch (error) {
    if (context.mounted && approved()) {
      final s = context.l10n;
      notify(
        context,
        error is SourceFailure && error.issue == SourceIssue.changed
            ? s.catalogChanged
            : s.networkFailed,
      );
    }
  }
}
