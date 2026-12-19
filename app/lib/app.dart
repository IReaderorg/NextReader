import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_services.dart';
import 'features/community/presentation/community_hub_page.dart';
import 'features/downloads/domain/linked_library.dart';
import 'features/downloads/domain/source_library.dart';
import 'features/downloads/download_services.dart';
import 'features/downloads/presentation/downloads_page.dart';
import 'features/downloads/presentation/storage_cleanup_page.dart';
import 'features/platform/platform_services.dart';
import 'features/preferences/settings_page.dart';
import 'features/speech/presentation/audio_studio_page.dart';
import 'features/translation/translation.dart';
import 'design/chapter_body.dart';
import 'design/command_palette.dart';
import 'design/controls.dart';
import 'design/theme.dart';
import 'design/navigation.dart';
import 'features/library/presentation/activity_page.dart';
import 'features/reader/presentation/reader_page.dart';
import 'features/more/presentation/more_page.dart';
import 'features/library/domain/library.dart';
import 'features/onboarding/onboarding_screen.dart';
import 'features/storage/domain/destination.dart';
import 'features/storage/storage_scope.dart';
import 'features/library/presentation/book_page.dart';
import 'features/library/presentation/epub_transfer_sheet.dart';
import 'features/library/presentation/shelf.dart';
import 'features/sources/domain/source.dart';
import 'features/sources/webview_challenge.dart';
import 'features/sources/presentation/add_source_page.dart';
import 'features/sources/presentation/available_sources_view.dart';
import 'features/sources/presentation/sources_page.dart';
import 'features/sources/repositories.dart';
import 'features/sources/source_services.dart';
import 'features/statistics/domain/statistics.dart';
import 'features/statistics/reading_activity.dart';
import 'settings.dart';
import 'features/security/security_controller.dart';
import 'features/security/presentation/privacy_gate.dart';

class NextReader extends StatefulWidget {
  const NextReader({
    super.key,
    required this.library,
    this.preferences,
    this.downloads,
    this.statistics,
    this.storage,
    this.security,
    this.services,
  });
  final LinkedLibrary library;
  final SecurityController? security;
  final BackupDestination? storage;
  final SourceLibrary? downloads;
  final StatisticsRepository? statistics;
  final SharedPreferences? preferences;
  final AppServices? services;
  @override
  State<NextReader> createState() => _NextReaderState();
}

class _NextReaderState extends State<NextReader> {
  late bool _started = widget.storage?.completed ?? true;
  late final downloads =
      widget.downloads ?? createDownloads(widget.library, widget.preferences);
  late final settings = ReadingPreferences(widget.preferences);
  late final AppServices services =
      widget.services ?? AppServices.create(preferences: widget.preferences);
  late final ReadingActivity? activity = _activity();

  ReadingActivity? _activity() {
    final repo = widget.statistics ?? widget.library;
    return repo is StatisticsRepository
        ? ReadingActivity(repo, settings)
        : null;
  }

  @override
  void dispose() {
    if (widget.downloads == null) downloads.dispose();
    if (widget.services == null) services.dispose();
    activity?.dispose();
    settings.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AppServicesScope(
    services: services,
    child: StorageScope(
      storage: widget.storage,
      child: DownloadScope(
        downloads: downloads,
        child: StatisticsScope(
          activity: activity,
          child: ReadingScope(
            preferences: settings,
            child: ListenableBuilder(
              listenable: settings,
              builder: (context, _) {
                final ink = settings.palette == Palette.ink;
                return MaterialApp(
                  title: 'NextReader',
                  navigatorKey: challengeNavigatorKey,
                  locale: AppStrings.localeFor(settings.languageTag),
                  supportedLocales: AppStrings.supportedLocales,
                  localizationsDelegates: AppStrings.delegates,
                  localeListResolutionCallback: AppStrings.resolve,
                  debugShowCheckedModeBanner: false,
                  theme: ReaderDesign.theme(settings.palette, Brightness.light),
                  darkTheme: ReaderDesign.theme(
                    settings.palette,
                    Brightness.dark,
                  ),
                  themeAnimationDuration: ink
                      ? Duration.zero
                      : kThemeAnimationDuration,
                  builder: (context, child) {
                    final screen = ink
                        ? MediaQuery(
                            data: MediaQuery.of(context)
                                .copyWith(disableAnimations: true),
                            child: child!,
                          )
                        : child!;
                    final security = widget.security;
                    return security == null
                        ? screen
                        : PrivacyGate(controller: security, child: screen);
                  },
                  home: _started
                      ? _Home(library: widget.library, settings: settings)
                      : OnboardingScreen(
                          settings: settings,
                          repository: widget.storage!,
                          onComplete: () => setState(() => _started = true),
                        ),
                );
              },
            ),
          ),
        ),
      ),
    ),
  );
}

class _Home extends StatefulWidget {
  const _Home({required this.library, required this.settings});
  final LinkedLibrary library;
  final ReadingPreferences settings;
  @override
  State<_Home> createState() => _HomeState();
}

class _HomeState extends State<_Home> {
  ReaderTab tab = ReaderTab.library;
  late Future<List<Book>> shelf = widget.library.books();
  StreamSubscription<AppDeepLink>? _deepLinkSub;
  bool selecting = false;
  bool importing = false;
  bool updating = false;
  bool _stopUpdate = false;
  double? updateProgress;

  @override
  void initState() {
    super.initState();
    _deepLinkSub = deepLinkChannel.links.listen((link) {
      unawaited(_handleDeepLink(link));
    });
    unawaited(
      deepLinkChannel.initialLink().then((link) {
        if (link != null && mounted) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) unawaited(_handleDeepLink(link));
          });
        }
      }),
    );
  }

  @override
  void dispose() {
    unawaited(_deepLinkSub?.cancel());
    super.dispose();
  }

  Future<void> _handleDeepLink(AppDeepLink link) async {
    if (!mounted || !link.isValid) return;
    switch (link.kind) {
      case DeepLinkKind.book:
      case DeepLinkKind.reader:
        final books = await widget.library.books();
        final match = books.where((b) => b.id == link.bookId).firstOrNull;
        if (!mounted) return;
        if (match == null) {
          notify(
            context,
            'Book #${link.bookId} was not found in your library.',
          );
          return;
        }
        await _open(match, link.chapterIndex);
      case DeepLinkKind.settings:
        await showSettings(
          context,
          settings: widget.settings,
          library: widget.library,
          onChanged: _refresh,
        );
      case DeepLinkKind.community:
        await showCommunityHubPage(context);
      case DeepLinkKind.addRepository:
        await showRepositories(context);
      case DeepLinkKind.oauthCallback:
        try {
          await cloudSyncStore.completeOAuthCallback(link.raw);
          if (mounted) {
            notify(context, 'Verified OAuth callback (${link.oauthProvider}).');
          }
        } on FormatException catch (err) {
          if (mounted) notify(context, err.message);
        }
      case DeepLinkKind.unknown:
        break;
    }
  }

  Future<void> _checkSources() async {
    if (updating) return;
    setState(() {
      updating = true;
      updateProgress = null;
      _stopUpdate = false;
    });
    try {
      final report = await DownloadScope.of(context).refreshAll(
        cancelled: () => !mounted || _stopUpdate,
        progress: (current, total) {
          if (mounted) setState(() => updateProgress = current / total);
        },
      );
      if (!mounted) return;
      _refresh();
      if (report.checked > 0) {
        final result = _stopUpdate
            ? 'Update stopped'
            : report.added == 0
            ? 'No new chapters'
            : '${report.added} new chapters';
        notify(
          context,
          report.failed == 0
              ? result
              : '$result · ${report.failed} books could not update',
        );
      }
    } catch (_) {
      if (mounted) notify(context, 'Could not check your library for updates.');
    } finally {
      if (mounted) setState(() => updating = false);
    }
  }

  void _select(ReaderTab item) => setState(() => tab = item);
  void _refresh() {
    if (!mounted) return;
    final reading = widget.library.books();
    setState(() {
      shelf = reading;
    });
  }

  Future<void> _import() async {
    if (importing) return;
    setState(() => importing = true);
    try {
      final book = await widget.library.importBook();
      if (book != null && mounted) {
        _refresh();
        final chapterLabel = book.count == 1
            ? '1 chapter'
            : '${book.count} chapters';
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              behavior: SnackBarBehavior.floating,
              content: Text(
                '“${book.title}” ($chapterLabel) is in your library.',
              ),
              action: SnackBarAction(
                label: 'Summary',
                onPressed: () {
                  if (mounted) {
                    unawaited(
                      showImportSummaryDialog(
                        context,
                        book: book,
                        onOpen: () => _open(book),
                      ),
                    );
                  }
                },
              ),
            ),
          );
      }
    } catch (_) {
      if (mounted) {
        notify(
          context,
          'Couldn’t import this file. Choose a readable EPUB, UTF-8 text file, or a text-based PDF up to 32 MiB.',
        );
      }
    } finally {
      if (mounted) setState(() => importing = false);
    }
  }

  Future<void> _save(
    Source source,
    BookDetails details,
    List<RemoteChapter> chapters,
  ) async {
    await DownloadScope.of(context).save(source, details, chapters);
    if (mounted) _refresh();
  }

  Future<void> _open(Book book, [int? chapter]) async {
    if (chapter == null) {
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => BookPage(
            book: book,
            library: widget.library,
            settings: widget.settings,
          ),
        ),
      );
    } else {
      await openChapter(
        context,
        book: book,
        library: widget.library,
        settings: widget.settings,
        index: chapter,
      );
    }
    if (mounted) _refresh();
  }

  Widget _body() {
    if (tab == ReaderTab.more) {
      return MorePage(
        library: widget.library,
        settings: widget.settings,
        onChanged: () {
          if (mounted) _refresh();
        },
      );
    }
    if (tab == ReaderTab.sources) {
      return _SourcesHub(onSave: _save);
    }
    return FutureBuilder<List<Book>>(
      future: shelf,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return EmptyPanel(
            title: 'Library unavailable',
            message: 'Could not open the library on this device.',
            action: FilledButton(
              onPressed: _refresh,
              child: const Text('Try again'),
            ),
          );
        }
        final books = snapshot.data;
        if (books == null) {
          return const Center(child: CircularProgressIndicator());
        }
        if (tab != ReaderTab.library) {
          return ActivityPage(
            key: ValueKey(tab),
            library: widget.library,
            books: books,
            history: tab == ReaderTab.history,
            open: _open,
            onChanged: _refresh,
            onRefresh: _checkSources,
          );
        }
        return LibraryShelf(
          library: widget.library,
          books: books,
          settings: widget.settings,
          open: _open,
          onImport: _import,
          onChanged: _refresh,
          onSelectionChanged: (value) {
            if (mounted && selecting != value) {
              setState(() => selecting = value);
            }
          },
          onRefresh: _checkSources,
          onSources: () => _select(ReaderTab.sources),
        );
      },
    );
  }

  Future<void> _openCommandPalette() async {
    final books = await shelf.catchError((_) => const <Book>[]);
    if (!mounted) return;
    final actions = <CommandAction>[
      CommandAction(
        title: 'Library',
        icon: Icons.menu_book_rounded,
        shortcut: 'Ctrl+1',
        category: 'Navigate',
        onSelected: () => _select(ReaderTab.library),
      ),
      CommandAction(
        title: 'Updates',
        icon: Icons.notifications_outlined,
        shortcut: 'Ctrl+2',
        category: 'Navigate',
        onSelected: () => _select(ReaderTab.updates),
      ),
      CommandAction(
        title: 'History',
        icon: Icons.history_rounded,
        shortcut: 'Ctrl+3',
        category: 'Navigate',
        onSelected: () => _select(ReaderTab.history),
      ),
      CommandAction(
        title: 'Sources',
        icon: Icons.explore_outlined,
        shortcut: 'Ctrl+4',
        category: 'Navigate',
        onSelected: () => _select(ReaderTab.sources),
      ),
      CommandAction(
        title: 'More',
        icon: Icons.more_horiz_rounded,
        shortcut: 'Ctrl+5',
        category: 'Navigate',
        onSelected: () => _select(ReaderTab.more),
      ),
      CommandAction(
        title: 'Settings',
        icon: Icons.settings_outlined,
        category: 'Tools',
        onSelected: () => showSettings(
          context,
          settings: widget.settings,
          library: widget.library,
          onChanged: _refresh,
        ),
      ),
      CommandAction(
        title: 'Audio Studio',
        subtitle: 'Piper, Kokoro / OpenAI, Coqui & Gradio TTS',
        icon: Icons.graphic_eq_rounded,
        category: 'Tools',
        onSelected: () => showAudioStudio(context),
      ),
      CommandAction(
        title: 'Storage & cleanup',
        subtitle: 'Inspect offline chapters and clean read downloads',
        icon: Icons.cleaning_services_outlined,
        category: 'Tools',
        onSelected: () => showStorageCleanup(context),
      ),
      CommandAction(
        title: 'Downloads',
        icon: Icons.download_outlined,
        category: 'Tools',
        onSelected: () => showDownloads(context),
      ),
      CommandAction(
        title: 'Text & translation',
        icon: Icons.translate_rounded,
        category: 'Tools',
        onSelected: () => showTranslationSettings(context),
      ),
      CommandAction(
        title: 'Repositories',
        icon: Icons.dns_outlined,
        category: 'Tools',
        onSelected: () => showRepositories(context),
      ),
      CommandAction(
        title: 'Keyboard shortcuts',
        icon: Icons.keyboard_rounded,
        shortcut: 'Ctrl+/',
        category: 'Help',
        onSelected: () => showKeyboardShortcutsDialog(context),
      ),
      CommandAction(
        title: 'Switch theme: Warm Gold',
        icon: Icons.palette_outlined,
        category: 'Theme',
        onSelected: () => widget.settings.update(palette: Palette.gold),
      ),
      CommandAction(
        title: 'Switch theme: E-Ink',
        icon: Icons.contrast_rounded,
        category: 'Theme',
        onSelected: () => widget.settings.update(palette: Palette.ink),
      ),
      CommandAction(
        title: 'Switch theme: Dark',
        icon: Icons.dark_mode_outlined,
        category: 'Theme',
        onSelected: () => widget.settings.update(palette: Palette.night),
      ),
      for (final book in books)
        CommandAction(
          title: book.title,
          subtitle: book.author.isEmpty
              ? '${book.count} chapters'
              : book.author,
          icon: Icons.auto_stories_outlined,
          category: 'Book',
          onSelected: () => _open(book),
        ),
    ];
    await showCommandPalette(context, actions: actions);
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final wide =
        size.width >= Space.rail || (size.width >= 540 && size.height < 460);
    final floatingNav = !wide && !selecting;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyK, control: true):
            _openCommandPalette,
        const SingleActivator(LogicalKeyboardKey.slash, control: true): () =>
            showKeyboardShortcutsDialog(context),
        const SingleActivator(LogicalKeyboardKey.digit1, control: true): () =>
            _select(ReaderTab.library),
        const SingleActivator(LogicalKeyboardKey.digit2, control: true): () =>
            _select(ReaderTab.updates),
        const SingleActivator(LogicalKeyboardKey.digit3, control: true): () =>
            _select(ReaderTab.history),
        const SingleActivator(LogicalKeyboardKey.digit4, control: true): () =>
            _select(ReaderTab.sources),
        const SingleActivator(LogicalKeyboardKey.digit5, control: true): () =>
            _select(ReaderTab.more),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          extendBody: floatingNav,
          body: SafeArea(
            bottom: !floatingNav,
            child: Row(
              children: [
                if (wide && !selecting) ...[
                  ReaderNavigation(
                    selected: tab,
                    onSelect: _select,
                    rail: true,
                  ),
                  const VerticalDivider(width: 1),
                ],
                Expanded(
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        maxWidth: Space.maxWidth,
                      ),
                      child: Column(
                        children: [
                          if (importing) const LinearProgressIndicator(),
                          if (updating)
                            Padding(
                              padding: Space.gutter,
                              child: Row(
                                children: [
                                  Expanded(
                                    child: LinearProgressIndicator(
                                      value: updateProgress,
                                    ),
                                  ),
                                  TextButton(
                                    onPressed: _stopUpdate
                                        ? null
                                        : () => setState(
                                            () => _stopUpdate = true,
                                          ),
                                    child: const Text('Stop update'),
                                  ),
                                ],
                              ),
                            ),
                          Expanded(child: _body()),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          bottomNavigationBar: wide || selecting
              ? null
              : ReaderNavigation(selected: tab, onSelect: _select),
        ),
      ),
    );
  }
}

/// IReader-style segmented Installed / Available Sources hub with pill toggle,
/// count badges, and top-right Search, Refresh, and More actions.
class _SourcesHub extends StatefulWidget {
  const _SourcesHub({required this.onSave});
  final SaveSelection onSave;

  @override
  State<_SourcesHub> createState() => _SourcesHubState();
}

class _SourcesHubState extends State<_SourcesHub> {
  int _tab = 0;
  bool _searching = false;
  final _search = TextEditingController();
  int _refreshTick = 0;
  int? _availableCount;

  @override
  void initState() {
    super.initState();
    unawaited(
      sourceRegistry.load().then((_) {
        if (mounted) setState(() {});
      }),
    );
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _openAddSource() async {
    final ok = await Navigator.of(context)
        .push<bool>(MaterialPageRoute(builder: (_) => const AddSourcePage()));
    if (mounted && ok == true) {
      notify(context, 'Source installed');
      setState(() => _refreshTick++);
    }
  }

  Future<void> _openRepositories() async {
    await showRepositories(context);
    if (mounted) setState(() => _refreshTick++);
  }

  void _refresh() {
    unawaited(sourceRegistry.reload());
    setState(() => _refreshTick++);
  }

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final colors = Theme.of(context).colorScheme;
    final theme = Theme.of(context);

    Widget segment(int index, String label, int? count) {
      final active = _tab == index;
      return Expanded(
        child: InkWell(
          borderRadius: Space.pill,
          onTap: () => setState(() => _tab = index),
          child: AnimatedContainer(
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : const Duration(milliseconds: 160),
            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
            decoration: BoxDecoration(
              color: active ? colors.surface : Colors.transparent,
              borderRadius: Space.pill,
              boxShadow: active
                  ? [
                      BoxShadow(
                        color: colors.shadow.withValues(alpha: .10),
                        blurRadius: 4,
                        offset: const Offset(0, 1),
                      ),
                    ]
                  : null,
            ),
            alignment: Alignment.center,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelLarge?.copyWith(
                      fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                      color: active ? colors.primary : colors.onSurfaceVariant,
                    ),
                  ),
                ),
                if (count != null) ...[
                  const SizedBox(width: 6),
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: active
                          ? colors.primary.withValues(alpha: .16)
                          : colors.onSurfaceVariant.withValues(alpha: .14),
                      borderRadius: Space.pill,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 1,
                      ),
                      child: Text(
                        '$count',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: active
                              ? colors.primary
                              : colors.onSurfaceVariant,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    }

    return StreamBuilder<void>(
      stream: sourceRegistry.changes,
      builder: (context, _) {
        final installedCount = sourceRegistry.entries
            .where((e) => e.enabled)
            .length;
        return Column(
          children: [
            if (_searching)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                child: TextField(
                  controller: _search,
                  autofocus: true,
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search_rounded),
                    hintText: _tab == 0
                        ? 'Search installed sources'
                        : 'Search available sources',
                    suffixIcon: IconButton(
                      tooltip: 'Close search',
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () {
                        _search.clear();
                        setState(() => _searching = false);
                      },
                    ),
                  ),
                  onChanged: (_) => setState(() {}),
                ),
              )
            else
              HomeToolbar(
                strings.sources,
                actions: [
                  IconButton(
                    tooltip: 'Search sources',
                    icon: const Icon(Icons.search_rounded),
                    onPressed: () => setState(() => _searching = true),
                  ),
                  IconButton(
                    tooltip: 'Refresh sources',
                    icon: const Icon(Icons.refresh_rounded),
                    onPressed: _refresh,
                  ),
                  PopupMenuButton<String>(
                    tooltip: 'More source options',
                    icon: const Icon(Icons.more_vert_rounded),
                    onSelected: (value) {
                      if (value == 'repos') unawaited(_openRepositories());
                      if (value == 'add') unawaited(_openAddSource());
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(
                        value: 'repos',
                        child: Text('Repositories'),
                      ),
                      PopupMenuItem(
                        value: 'add',
                        child: Text('Add source / .wasm file'),
                      ),
                    ],
                  ),
                ],
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.surfaceContainerHighest.withValues(alpha: .72),
                  borderRadius: Space.pill,
                ),
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: Row(
                    children: [
                      segment(0, 'Installed', installedCount),
                      segment(1, 'Available', _availableCount),
                    ],
                  ),
                ),
              ),
            ),
            Expanded(
              child: _tab == 0
                  ? SourcesPage(
                      key: const ValueKey('sources-discover'),
                      discover: true,
                      searchQuery: _search.text,
                      onSave: widget.onSave,
                    )
                  : AvailableSourcesView(
                      key: const ValueKey('sources-available'),
                      searchQuery: _search.text,
                      refreshSignal: _refreshTick,
                      onCountChanged: (n) {
                        if (mounted && _availableCount != n) {
                          setState(() => _availableCount = n);
                        }
                      },
                    ),
            ),
          ],
        );
      },
    );
  }
}
