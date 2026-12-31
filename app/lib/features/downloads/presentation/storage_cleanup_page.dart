import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart';
import '../../../design/controls.dart';
import '../../../design/motion.dart';
import '../../../design/navigation.dart';
import '../../../design/reader_tabs.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart';
import '../../library/presentation/book_cover.dart';
import '../../library/presentation/default_category.dart';
import '../../library/presentation/epub_transfer_sheet.dart';
import '../../security/security_controller.dart';
import '../../sources/domain/wasm_backend.dart';
import '../../sources/presentation/advanced_network_page.dart';
import '../../storage/domain/destination.dart';
import '../domain/downloads.dart';
import '../domain/source_library.dart';
import '../domain/storage_cleanup.dart';
import '../download_services.dart';
import 'download_delay.dart';

part 'library_clear.dart';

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

enum _ResetTarget { reader, themes, library }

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
  late final StorageMaintenance? _maintenanceStore = maintenanceFor(
    _service.library,
  );
  ({ReadingPreferences owner, String bundle})? _removedThemes;
  final _items = <StorageItem>[];
  StoragePage? _page;
  _CleanupStep? _step;
  bool _loading = false;
  bool _failed = false;
  int _tab = 0;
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

  Future<void> _clean({
    int? bookId,
    required bool onlyReadChapters,
    StorageMaintenance? allDownloads,
  }) async {
    if (_locked) return;
    final route = ModalRoute.of(context);
    setState(() => _step = _CleanupStep.previewing);
    try {
      final preview = await _previewCleanup(
        bookId: bookId,
        onlyReadChapters: onlyReadChapters,
        allDownloads: allDownloads,
      );
      // Back starts a transition before Flutter disposes this page.
      if (preview == null || !mounted || route?.isCurrent != true) return;
      final strings = context.l10n;
      if (preview.bookId != bookId ||
          preview.onlyReadChapters != onlyReadChapters ||
          preview.chapters < 0) {
        throw const DownloadException(DownloadIssue.stale);
      }
      if (preview.chapters == 0) {
        notify(
          context,
          allDownloads == null
              ? strings.storageHubChanged
              : strings.maintenanceNoDownloads,
        );
        await _scan();
        return;
      }
      if (preview.previewId.isEmpty ||
          preview.books < 1 ||
          preview.books > preview.chapters ||
          (bookId != null &&
              (preview.books != 1 ||
                  (preview.bookTitle ?? '').trim().isEmpty))) {
        throw const DownloadException(DownloadIssue.stale);
      }
      setState(() => _step = _CleanupStep.confirming);
      final title = switch ((bookId, onlyReadChapters)) {
        (null, false) => strings.maintenanceClearDownloads,
        (null, true) => strings.storageHubCleanTitle,
        (_, true) => strings.storageHubReadTitle,
        (_, false) => strings.storageHubRemoveTitle(preview.bookTitle!),
      };
      final accepted = await confirmReaderAction(
        context,
        title,
        allDownloads != null
            ? strings.maintenanceClearDownloadsDetail(
                preview.chapters,
                preview.books,
              )
            : [
                if (bookId != null && onlyReadChapters)
                  strings.bookFlowLibraryBook(bookId, preview.bookTitle!),
                strings.storageHubCleanDetail(preview.chapters, preview.books),
                strings.bookFlowCleanupWarning,
              ].join('\n\n'),
        action: onlyReadChapters
            ? strings.storageHubCleanRead(preview.chapters)
            : strings.storageHubRemoveAll(preview.chapters),
      );
      if (!accepted || !mounted || route?.isCurrent != true) return;
      setState(() => _step = _CleanupStep.applying);
      final removed =
          await (allDownloads?.clearAllDownloads(preview.previewId) ??
              _storage.storageCleanup(preview));
      if (!mounted || route?.isActive != true) return;
      notify(
        context,
        removed == preview.chapters
            ? context.l10n.storageHubRemoved(removed)
            : context.l10n.bookFlowCleanupUnknown,
      );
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
        _ =>
          _step == _CleanupStep.applying
              ? strings.bookFlowCleanupUnknown
              : strings.storageHubFailed,
      });
      await _scan();
    } finally {
      if (mounted) setState(() => _step = null);
    }
  }

  // Retry only the read-only preview. Never replay a removal after losing
  // its response: the original transaction may already have committed.
  Future<StoragePreview?> _previewCleanup({
    required int? bookId,
    required bool onlyReadChapters,
    required StorageMaintenance? allDownloads,
  }) async {
    final route = ModalRoute.of(context);
    while (mounted && route?.isCurrent == true) {
      try {
        return await (allDownloads?.allDownloadsPreview() ??
            _storage.storagePreview(
              bookId: bookId,
              onlyReadChapters: onlyReadChapters,
            ));
      } catch (error) {
        if (!mounted || route?.isCurrent != true) return null;
        final issue = error is DownloadException ? error.issue : null;
        if (issue != null &&
            issue != DownloadIssue.busy &&
            issue != DownloadIssue.storage) {
          rethrow;
        }
        final strings = context.l10n;
        setState(() => _step = _CleanupStep.confirming);
        final retry = await confirmReaderAction(
          context,
          strings.storageHubScanFailed,
          issue == DownloadIssue.busy
              ? strings.downloadBusy
              : strings.storageHubScanHint,
          action: strings.retry,
        );
        if (!mounted || !retry || route?.isCurrent != true) return null;
        setState(() => _step = _CleanupStep.previewing);
      }
    }
    return null;
  }

  Future<void> _coverCache(StorageMaintenance store) async {
    if (_locked) return;
    final route = ModalRoute.of(context);
    setState(() => _step = _CleanupStep.previewing);
    try {
      final bytes = await store.coverCacheSize(clear: false);
      if (!mounted || route?.isCurrent != true) return;
      final s = context.l10n;
      if (bytes == 0) {
        notify(context, s.maintenanceNoCovers);
        return;
      }
      setState(() => _step = _CleanupStep.confirming);
      final accepted = await confirmReaderAction(
        context,
        s.maintenanceCovers,
        s.maintenanceCoverSize((bytes / 1024).ceil()),
        action: s.storageHubClean,
      );
      if (!accepted || !mounted || route?.isCurrent != true) return;
      setState(() => _step = _CleanupStep.applying);
      await store.coverCacheSize(clear: true);
      if (mounted) notify(context, context.l10n.maintenanceCoversDone);
    } catch (_) {
      if (mounted) notify(context, context.l10n.maintenanceCoversFailed);
    } finally {
      if (mounted) setState(() => _step = null);
    }
  }

  Future<void> _reindex(StorageMaintenance store, bool categories) async {
    if (_locked) return;
    final route = ModalRoute.of(context);
    final s = context.l10n;
    final accepted = await confirmReaderAction(
      context,
      categories ? s.maintenanceCategories : s.maintenanceChapters,
      s.maintenanceRebuildDetail,
      action: s.maintenanceRebuild,
    );
    if (!accepted || !mounted || route?.isCurrent != true || _locked) return;
    setState(() => _step = _CleanupStep.applying);
    try {
      await store.reindex(categories: categories, approved: accepted);
      if (mounted) notify(context, context.l10n.maintenanceRebuilt);
    } catch (_) {
      if (mounted) notify(context, context.l10n.maintenanceIndexFailed);
    } finally {
      if (mounted) setState(() => _step = null);
    }
  }

  Future<void> _import(StorageMaintenance store, String extension) async {
    if (_locked) return;
    setState(() => _step = _CleanupStep.applying);
    try {
      final book = await store.importBook(extension: extension);
      if (!mounted || book == null) return;
      await askBookCategory(context, book);
      if (!mounted) return;
      notify(context, context.l10n.appHomeImported(book.title, book.count));
      await _scan();
    } catch (error) {
      if (mounted) notify(context, importFailureMessage(context.l10n, error));
    } finally {
      if (mounted) setState(() => _step = null);
    }
  }

  Future<void> _clearImageCache() async {
    if (_locked) return;
    final cache = PaintingBinding.instance.imageCache;
    final s = context.l10n;
    final approved = await confirmReaderAction(
      context,
      s.storageHubClearImageCache,
      s.storageHubImageCacheDetail(
        cache.currentSize,
        (cache.currentSizeBytes / 1024).round(),
      ),
      action: s.storageHubClean,
    );
    if (!approved ||
        !mounted ||
        _locked ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    cache.clear();
    cache.clearLiveImages();
    if (!mounted) return;
    setState(() {});
    notify(context, context.l10n.storageHubImageCacheCleared);
  }

  Future<void> _clearBooks(LibraryClearStore store) async {
    if (_locked) return;
    final owner = SecurityScope.maybeOf(context);
    final settings = ReadingScope.maybeOf(context);
    final route = ModalRoute.of(context);
    final invalidate = DownloadScope.libraryClearedOf(context);
    final s = context.l10n;
    if (owner == null ||
        settings == null ||
        owner.sealed ||
        owner.session.adultLocked ||
        settings.incognito) {
      notify(context, s.libraryClearPrivate);
      return;
    }
    if (route == null || !route.isCurrent) return;
    bool revoked = false;
    bool finalReview = false;
    ModalRoute<dynamic>? dialog;
    void revoke() {
      revoked = true;
      final current = dialog;
      if (current != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (current.isActive) current.navigator?.removeRoute(current);
        });
      }
    }

    void watch() {
      if (owner.sealed || owner.session.adultLocked || settings.incognito) {
        revoke();
      }
    }

    bool active() =>
        mounted &&
        !revoked &&
        route.isCurrent &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
        identical(owner, SecurityScope.maybeOf(context)) &&
        identical(settings, ReadingScope.maybeOf(context)) &&
        identical(store, _maintenanceStore) &&
        !owner.sealed &&
        !owner.session.adultLocked &&
        !settings.incognito;
    if (!active()) return;
    // Platform file pickers can briefly suspend the host. A privacy change
    // at any point, or leaving the final review, invalidates the approval.
    final lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        if ((dialog != null || finalReview) &&
            state == AppLifecycleState.detached) {
          revoke();
        }
      },
    );
    owner.addListener(watch);
    settings.addListener(watch);
    setState(() => _step = _CleanupStep.confirming);
    try {
      final start = await confirmReaderAction(
        context,
        s.libraryClearTitle,
        s.libraryClearExport,
        action: s.libraryClearSave,
        onRoute: (route) => dialog = route,
      );
      dialog = null;
      if (!mounted || !start || !active()) return;
      setState(() => _step = _CleanupStep.previewing);
      final result = await store.clearAfterBackup(
        active: active,
        selectBackup: () async {
          if (!mounted || !active()) return false;
          final select = await confirmReaderAction(
            context,
            s.libraryClearChoose,
            kIsWeb ? s.libraryClearWeb : s.libraryClearPick,
            action: s.libraryClearChoose,
            onRoute: (route) => dialog = route,
          );
          dialog = null;
          return select && active();
        },
        approve: (counts) async {
          if (!mounted || !active()) return false;
          finalReview = true;
          setState(() => _step = _CleanupStep.confirming);
          final accepted = await _confirmLibraryClear(
            context,
            counts,
            (route) => dialog = route,
          );
          dialog = null;
          if (!mounted || !accepted || !active()) return false;
          setState(() => _step = _CleanupStep.applying);
          return true;
        },
      );
      if (result == null) return;
      if (result.books > 0) invalidate?.call();
      if (!mounted) return;
      if (!active()) {
        // Never redisplay the old rows after an unlock or a late completion.
        setState(() {
          _items.clear();
          _page = null;
          _failed = true;
        });
        return;
      }
      notify(
        context,
        result.books == 0 ? s.shelfEmpty : s.libraryClearDone(result.books),
      );
      await _scan();
    } catch (error) {
      if (_step == _CleanupStep.applying &&
          error is LibraryClearFailure &&
          error.issue == LibraryClearIssue.storage) {
        // An interrupted response may follow a committed transaction.
        // Invalidate cached rows without sending another clear request.
        invalidate?.call();
        if (mounted) {
          setState(() {
            _items.clear();
            _page = null;
            _failed = true;
          });
        }
      }
      if (!mounted || !active()) return;
      final message = switch (error) {
        BackupWriteUnconfirmed() => s.backupWriteUnconfirmed,
        BackupScheduleUnconfirmed() => s.cloudScheduleError,
        LibraryClearFailure(:final issue) => switch (issue) {
          LibraryClearIssue.changed => s.libraryClearChanged,
          LibraryClearIssue.backup => s.libraryClearMismatch,
          LibraryClearIssue.busy => s.libraryClearBusy,
          LibraryClearIssue.protected => s.libraryClearBlocked,
          LibraryClearIssue.limit => s.libraryClearLimit,
          LibraryClearIssue.storage => s.libraryClearFailed,
        },
        _ => s.backupSaveFailed,
      };
      if (error is LibraryClearFailure &&
          error.issue == LibraryClearIssue.protected) {
        await showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(s.libraryClearTitle),
            scrollable: true,
            content: Text(message),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(s.done),
              ),
            ],
          ),
        );
      } else {
        notify(context, message);
      }
      if (mounted && active() && _step == _CleanupStep.applying) {
        await _scan();
      }
    } finally {
      lifecycle.dispose();
      owner.removeListener(watch);
      settings.removeListener(watch);
      if (mounted) setState(() => _step = null);
    }
  }

  Future<void> _resetCategories(CategoryResetStore store) async {
    if (_locked) return;
    final route = ModalRoute.of(context);
    setState(() => _step = _CleanupStep.previewing);
    try {
      final review = await store.reviewCategories();
      if (!mounted || route?.isCurrent != true) return;
      final strings = context.l10n;
      if (review.categories == 0 && !review.hasDefault) {
        notify(context, strings.filingEmpty);
        return;
      }
      final title = review.undo ? strings.filingUndo : strings.filingReset;
      final detail = review.undo
          ? strings.filingUndoDetail
          : strings.filingResetDetail;
      setState(() => _step = _CleanupStep.confirming);
      final accepted = await confirmReaderAction(
        context,
        title,
        detail(
          review.categories.toString(),
          review.assignments.toString(),
          review.rules.toString(),
        ),
        action: title,
      );
      if (!accepted || !mounted || route?.isCurrent != true) return;
      setState(() => _step = _CleanupStep.applying);
      await store.applyCategories(review);
      if (mounted && route?.isActive == true) {
        final s = context.l10n;
        notify(context, review.undo ? s.filingRestored : s.filingResetDone);
      }
    } catch (error) {
      if (!mounted || route?.isActive != true) return;
      final s = context.l10n;
      notify(context, switch (error) {
        DownloadException(issue: DownloadIssue.stale) => s.filingConflict,
        DownloadException(issue: DownloadIssue.limit) => s.storageHubLimit,
        DownloadException(issue: DownloadIssue.busy) => s.downloadBusy,
        _ => s.storageHubFailed,
      });
    } finally {
      if (mounted) setState(() => _step = null);
    }
  }

  Future<void> _resetDisplay(
    ReadingPreferences settings,
    _ResetTarget target,
  ) async {
    if (_locked) return;
    final owner = SecurityScope.maybeOf(context);
    final session = owner?.coverSession;
    final route = ModalRoute.of(context);
    bool active() =>
        mounted &&
        route?.isCurrent == true &&
        identical(ReadingScope.maybeOf(context), settings) &&
        identical(SecurityScope.maybeOf(context), owner) &&
        owner?.sealed != true &&
        owner?.coverSession == session;
    if (!active()) return;

    final strings = context.l10n;
    final (title, detail) = switch (target) {
      _ResetTarget.reader => (
        strings.storageHubResetReaderTitle,
        strings.storageHubResetReaderDetail,
      ),
      _ResetTarget.themes => (
        strings.storageHubResetThemesTitle,
        [
          strings.storageHubResetThemesDetail,
          strings.maintenanceUndoHint,
        ].join('\n\n'),
      ),
      _ResetTarget.library => (
        strings.storageHubResetLibraryTitle,
        strings.storageHubResetLibraryDetail,
      ),
    };
    var changed = false;
    void invalidate() => changed = true;
    setState(() => _step = _CleanupStep.confirming);
    try {
      settings.addListener(invalidate);
      final bool accepted;
      try {
        accepted = await confirmReaderAction(
          context,
          title,
          detail,
          action: strings.reset,
        );
      } finally {
        settings.removeListener(invalidate);
      }
      if (!accepted || !mounted || !active()) return;
      if (changed) {
        notify(context, context.l10n.storageHubChanged);
        return;
      }
      setState(() => _step = _CleanupStep.applying);
      switch (target) {
        case _ResetTarget.reader:
          await settings.resetReaderDefaults();
        case _ResetTarget.library:
          await settings.resetLibraryDisplayDefaults();
        case _ResetTarget.themes:
          final bundle = settings.exportAllThemesJson();
          await settings.clearSavedThemes();
          if (mounted && identical(ReadingScope.maybeOf(context), settings)) {
            _removedThemes = (owner: settings, bundle: bundle);
          }
      }
      if (!mounted || !active()) return;
      final current = context.l10n;
      notify(context, switch (target) {
        _ResetTarget.reader => current.storageHubReaderResetDone,
        _ResetTarget.themes => current.storageHubResetThemesDone,
        _ResetTarget.library => current.storageHubResetLibraryDone,
      });
    } catch (_) {
      if (mounted && active()) notify(context, context.l10n.readerOptionFailed);
    } finally {
      if (mounted) setState(() => _step = null);
    }
  }

  Future<void> _undoThemes(ReadingPreferences settings) async {
    final removed = _removedThemes;
    final owner = SecurityScope.maybeOf(context);
    final session = owner?.coverSession;
    if (_locked ||
        removed == null ||
        !identical(removed.owner, settings) ||
        settings.savedThemes.isNotEmpty ||
        owner?.sealed == true) {
      return;
    }
    bool active() =>
        mounted &&
        ModalRoute.isCurrentOf(context) == true &&
        identical(ReadingScope.maybeOf(context), settings) &&
        identical(SecurityScope.maybeOf(context), owner) &&
        owner?.sealed != true &&
        owner?.coverSession == session;
    if (!active()) return;
    setState(() => _step = _CleanupStep.applying);
    try {
      final restored = await settings.importThemeJson(removed.bundle);
      if (!mounted) return;
      if (restored && _removedThemes == removed) _removedThemes = null;
      if (!active()) return;
      notify(
        context,
        restored
            ? context.l10n.maintenanceUndoDone
            : context.l10n.readerOptionFailed,
      );
    } catch (_) {
      if (mounted && active()) notify(context, context.l10n.readerOptionFailed);
    } finally {
      if (mounted) setState(() => _step = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final Object network = _service.registry.repository;
    final backend = network is SourceSessionControls ? network : null;
    final pacing = _service.queue.pacing;
    final storageBody = SafeArea(
      top: backend == null,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: _body(strings, hasNetworkTab: backend != null),
        ),
      ),
    );
    return Scaffold(
      appBar: AppBar(
        title: Text(strings.appHomeStorage),
        actions: [
          if (_tab == 0 || backend == null)
            IconButton(
              tooltip: strings.storageHubRescan,
              icon: const Icon(Icons.refresh_rounded),
              onPressed: _locked ? null : () => _scan(),
            ),
        ],
        bottom: backend == null
            ? null
            : PreferredSize(
                preferredSize: const Size.fromHeight(Space.target),
                child: DefaultTabController(
                  length: 2,
                  initialIndex: _tab,
                  child: ReaderTabs(
                    fill: true,
                    tabs: [
                      Tab(text: strings.appHomeStorage),
                      Tab(text: strings.networkAdvanced),
                    ],
                    onTap: (index) => setState(() => _tab = index),
                  ),
                ),
              ),
      ),
      body: backend == null
          ? storageBody
          : IndexedStack(
              index: _tab,
              children: [
                TickerMode(enabled: _tab == 0, child: storageBody),
                TickerMode(
                  enabled: _tab == 1,
                  child: AdvancedNetworkPage(
                    registry: _service.registry,
                    backend: backend,
                    embedded: true,
                    extra: pacing == null
                        ? null
                        : ActionTile(
                            icon: Icons.timer_outlined,
                            title: strings.tuningDownloadDelay,
                            subtitle: strings.tuningDownloadHint,
                            onTap: _locked
                                ? null
                                : () => showDownloadDelay(context, pacing),
                          ),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _body(AppStrings strings, {required bool hasNetworkTab}) {
    final page = _page;
    if (page == null) {
      if (!_failed) return const Center(child: LoadingSpinner());
      return EmptyPanel(
        title: strings.storageHubScanFailed,
        message: strings.storageHubScanHint,
        action: Wrap(
          alignment: WrapAlignment.center,
          spacing: Space.sm,
          children: [
            FilledButton(onPressed: () => _scan(), child: Text(strings.retry)),
            if (widget.onDiagnostics != null)
              OutlinedButton(
                onPressed: widget.onDiagnostics,
                child: Text(strings.diagnosticsTitle),
              ),
          ],
        ),
      );
    }
    final next = page.nextCursor;
    final settings = ReadingScope.maybeOf(context);
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      itemCount: 1 + _items.length + (next == null ? 0 : 1),
      itemBuilder: (_, index) {
        if (index == 0) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_locked && _step != _CleanupStep.confirming)
                const LoadingBar(),
              _summary(strings, page),
              _maintenance(strings, settings, hasNetworkTab: hasNetworkTab),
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
        if (_loading) return const Center(child: LoadingSpinner());
        return Column(
          children: [
            if (_failed)
              Semantics(
                liveRegion: true,
                child: Text(strings.storageHubScanHint),
              ),
            TextButton(
              onPressed: _locked ? null : () => _scan(next),
              child: Text(_failed ? strings.retry : strings.nextPage),
            ),
          ],
        );
      },
    );
  }

  Widget _maintenance(
    AppStrings strings,
    ReadingPreferences? settings, {
    required bool hasNetworkTab,
  }) {
    final cache = PaintingBinding.instance.imageCache;
    final kb = (cache.currentSizeBytes / 1024).round();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: Space.lg),
        SectionHeader(strings.maintenanceCaches),
        SettingsGroup(
          children: [
            ActionTile(
              icon: Icons.photo_library_outlined,
              title: strings.storageHubClearImageCache,
              showChevron: false,
              subtitle: strings.storageHubImageCacheDetail(
                cache.currentSize,
                kb,
              ),
              onTap: _locked ? null : _clearImageCache,
            ),
            if (_maintenanceStore case final store?)
              ActionTile(
                icon: Icons.collections_outlined,
                title: strings.maintenanceCovers,
                showChevron: false,
                subtitle: strings.maintenanceCoverHint,
                onTap: _locked ? null : () => _coverCache(store),
              ),
          ],
        ),
        if (_maintenanceStore case final store?) ...[
          SectionHeader(strings.maintenanceImports),
          SettingsGroup(
            children: [
              ActionTile(
                icon: Icons.menu_book_outlined,
                title: strings.maintenanceEpub,
                showChevron: false,
                onTap: _locked ? null : () => _import(store, 'epub'),
              ),
              ActionTile(
                icon: Icons.collections_bookmark_outlined,
                title: strings.appHomeComicImport,
                showChevron: false,
                subtitle: strings.appHomeComicHint,
                onTap: _locked ? null : () => _import(store, 'cbz'),
              ),
              ActionTile(
                icon: Icons.picture_as_pdf_outlined,
                title: strings.maintenancePdf,
                showChevron: false,
                subtitle: strings.maintenancePdfHint,
                onTap: _locked ? null : () => _import(store, 'pdf'),
              ),
            ],
          ),
        ],
        if (_maintenanceStore != null || widget.onDiagnostics != null) ...[
          SectionHeader(strings.storageHubMaintenance),
          SettingsGroup(
            children: [
              if (widget.onDiagnostics != null)
                ActionTile(
                  icon: Icons.health_and_safety_outlined,
                  title: strings.diagnosticsTitle,
                  subtitle: strings.storageHubDiagnosticsHint,
                  onTap: _locked ? null : widget.onDiagnostics,
                ),
              if (_maintenanceStore case final store?) ...[
                ActionTile(
                  icon: Icons.storage_rounded,
                  title: strings.maintenanceChapters,
                  showChevron: false,
                  subtitle: strings.maintenanceChapterHint,
                  onTap: _locked ? null : () => _reindex(store, false),
                ),
                ActionTile(
                  icon: Icons.category_outlined,
                  title: strings.maintenanceCategories,
                  showChevron: false,
                  subtitle: strings.maintenanceCategoryHint,
                  onTap: _locked ? null : () => _reindex(store, true),
                ),
              ],
            ],
          ),
        ],
        if (!hasNetworkTab && _service.queue.pacing != null) ...[
          SectionHeader(strings.maintenanceNetwork),
          SettingsGroup(
            children: [
              if (_service.queue.pacing case final pacing?)
                ActionTile(
                  icon: Icons.timer_outlined,
                  title: strings.tuningDownloadDelay,
                  subtitle: strings.tuningDownloadHint,
                  onTap: _locked
                      ? null
                      : () => showDownloadDelay(context, pacing),
                ),
            ],
          ),
        ],
        if (settings != null)
          _DangerZone(
            actions: [
              if (_maintenanceStore case final LibraryClearStore store)
                ActionTile(
                  icon: Icons.delete_forever_outlined,
                  title: strings.libraryClearTitle,
                  showChevron: false,
                  subtitle: strings.libraryClearHint,
                  onTap: _locked || _page?.books == 0
                      ? null
                      : () => _clearBooks(store),
                ),
              if (_maintenanceStore case final store?)
                ActionTile(
                  icon: Icons.delete_sweep_outlined,
                  title: strings.maintenanceClearDownloads,
                  showChevron: false,
                  subtitle: strings.maintenanceClearDownloadsHint,
                  onTap: _locked
                      ? null
                      : () => _clean(
                          onlyReadChapters: false,
                          allDownloads: store,
                        ),
                ),
              if (_maintenanceStore case final CategoryResetStore store)
                ActionTile(
                  icon: Icons.category_outlined,
                  title: strings.filingReset,
                  showChevron: false,
                  subtitle: strings.filingResetHint,
                  onTap: _locked ? null : () => _resetCategories(store),
                ),
              ActionTile(
                icon: Icons.restart_alt_rounded,
                title: strings.storageHubResetReader,
                showChevron: false,
                subtitle: strings.storageHubResetReaderHint,
                onTap: _locked
                    ? null
                    : () => _resetDisplay(settings, _ResetTarget.reader),
              ),
              if (settings.savedThemes.isNotEmpty)
                ActionTile(
                  icon: Icons.palette_outlined,
                  title: strings.storageHubResetThemes,
                  showChevron: false,
                  subtitle: strings.storageHubResetThemesHint,
                  onTap: _locked
                      ? null
                      : () => _resetDisplay(settings, _ResetTarget.themes),
                ),
              if (settings.savedThemes.isEmpty &&
                  identical(_removedThemes?.owner, settings))
                ActionTile(
                  icon: Icons.undo_rounded,
                  title: strings.maintenanceUndoThemes,
                  showChevron: false,
                  subtitle: strings.maintenanceUndoHint,
                  onTap: _locked ? null : () => _undoThemes(settings),
                ),
              ActionTile(
                icon: Icons.view_quilt_outlined,
                title: strings.storageHubResetLibrary,
                showChevron: false,
                subtitle: strings.storageHubResetLibraryHint,
                onTap: _locked
                    ? null
                    : () => _resetDisplay(settings, _ResetTarget.library),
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
      margin: EdgeInsets.zero,
      color: colors.surfaceContainerLow,
      elevation: 0,
      shape: const RoundedRectangleBorder(borderRadius: Space.card),
      child: Padding(
        padding: const EdgeInsets.all(Space.lg),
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
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                row.linked
                    ? strings.storageHubOnlineRow(row.offline, row.book.count)
                    : strings.storageHubLocalRow(row.offline, row.book.count),
              ),
              if (row.linked && row.offline > 0)
                Text(
                  row.removable == 0
                      ? strings.maintenanceNoDownloads
                      : strings.bookFlowCleanupCounts(
                          row.removable,
                          row.readRemovable,
                        ),
                  style: Theme.of(context).textTheme.labelMedium,
                ),
            ],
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
