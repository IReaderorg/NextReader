import 'package:material_ui/material_ui.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'features/downloads/domain/linked_library.dart';
import 'features/downloads/domain/source_library.dart';
import 'features/downloads/download_services.dart';
import 'design/chapter_body.dart';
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
import 'features/library/presentation/shelf.dart';
import 'features/sources/domain/source.dart';
import 'features/sources/webview_challenge.dart';
import 'features/sources/presentation/sources_page.dart';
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
  });
  final LinkedLibrary library;
  final SecurityController? security;
  final BackupDestination? storage;
  final SourceLibrary? downloads;
  final StatisticsRepository? statistics;
  final SharedPreferences? preferences;
  @override
  State<NextReader> createState() => _NextReaderState();
}

class _NextReaderState extends State<NextReader> {
  late bool _started = widget.storage?.completed ?? true;
  late final downloads =
      widget.downloads ?? createDownloads(widget.library, widget.preferences);
  late final settings = ReadingPreferences(widget.preferences);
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
    activity?.dispose();
    settings.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => StorageScope(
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
  bool selecting = false;
  bool importing = false;
  bool updating = false;
  bool _stopUpdate = false;
  double? updateProgress;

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
        notify(context, '“${book.title}” is in your library.');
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

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final wide =
        size.width >= Space.rail || (size.width >= 540 && size.height < 460);
    final floatingNav = !wide && !selecting;
    return Scaffold(
      extendBody: floatingNav,
      body: SafeArea(
        bottom: !floatingNav,
        child: Row(
          children: [
            if (wide && !selecting) ...[
              ReaderNavigation(selected: tab, onSelect: _select, rail: true),
              const VerticalDivider(width: 1),
            ],
            Expanded(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: Space.maxWidth),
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
                                    : () => setState(() => _stopUpdate = true),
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
    );
  }
}

/// IReader-style segmented Sources / Extensions hub with pill toggle and
/// top-right Search, Refresh, and Repositories actions.
class _SourcesHub extends StatefulWidget {
  const _SourcesHub({required this.onSave});
  final SaveSelection onSave;

  @override
  State<_SourcesHub> createState() => _SourcesHubState();
}

class _SourcesHubState extends State<_SourcesHub> {
  int _tab = 0;

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final colors = Theme.of(context).colorScheme;
    final theme = Theme.of(context);

    Widget segment(int index, String label) {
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
        ),
      );
    }

    return Column(
      children: [
        HomeToolbar(strings.sources),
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
                  segment(0, strings.sources),
                  segment(1, strings.extensions),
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
                  onSave: widget.onSave,
                )
              : SourcesPage(
                  key: const ValueKey('sources-extensions'),
                  discover: false,
                  onSave: widget.onSave,
                ),
        ),
      ],
    );
  }
}
