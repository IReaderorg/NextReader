import 'package:material_ui/material_ui.dart';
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
import 'features/library/presentation/book_page.dart';
import 'features/library/presentation/shelf.dart';
import 'features/sources/presentation/sources_page.dart';
import 'settings.dart';

class NextReader extends StatefulWidget {
  const NextReader({
    super.key,
    required this.library,
    this.preferences,
    this.downloads,
  });
  final LinkedLibrary library;
  final SourceLibrary? downloads;
  final SharedPreferences? preferences;
  @override
  State<NextReader> createState() => _NextReaderState();
}

class _NextReaderState extends State<NextReader> {
  late final downloads =
      widget.downloads ?? createDownloads(widget.library, widget.preferences);
  late final settings = ReadingPreferences(widget.preferences);
  @override
  void dispose() {
    if (widget.downloads == null) downloads.dispose();
    settings.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => DownloadScope(
    downloads: downloads,
    child: ReadingScope(
      preferences: settings,
      child: ListenableBuilder(
        listenable: settings,
        builder: (context, _) {
          final ink = settings.palette == Palette.ink;
          return MaterialApp(
            title: 'NextReader',
            debugShowCheckedModeBanner: false,
            theme: ReaderDesign.theme(settings.palette, Brightness.light),
            darkTheme: ReaderDesign.theme(settings.palette, Brightness.dark),
            themeAnimationDuration: ink
                ? Duration.zero
                : kThemeAnimationDuration,
            builder: (context, child) => ink
                ? MediaQuery(
                    data: MediaQuery.of(context)
                        .copyWith(disableAnimations: true),
                    child: child!,
                  )
                : child!,
            home: _Home(library: widget.library, settings: settings),
          );
        },
      ),
    ),
  );
}

class _Home extends StatefulWidget {
  const _Home({required this.library, required this.settings});
  final LibraryRepository library;
  final ReadingPreferences settings;
  @override
  State<_Home> createState() => _HomeState();
}

class _HomeState extends State<_Home> {
  ReaderTab tab = ReaderTab.library;
  late Future<List<Book>> shelf = widget.library.books();
  bool importing = false;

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
    String title,
    String author,
    List<Chapter> chapters,
  ) async {
    await widget.library.saveBook(title, author, chapters);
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
      return DefaultTabController(
        length: 2,
        child: Column(
          children: [
            const HomeToolbar('Sources'),
            const TabBar(
              tabs: [
                Tab(text: 'Sources'),
                Tab(text: 'Extensions'),
              ],
            ),
            Expanded(
              child: TabBarView(
                children: [
                  SourcesPage(discover: true, onSave: _save),
                  SourcesPage(discover: false, onSave: _save),
                ],
              ),
            ),
          ],
        ),
      );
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
          );
        }
        return LibraryShelf(
          library: widget.library,
          books: books,
          settings: widget.settings,
          open: _open,
          onImport: _import,
          onRefresh: _refresh,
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
    return Scaffold(
      body: SafeArea(
        child: Row(
          children: [
            if (wide) ...[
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
                      Expanded(child: _body()),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: wide
          ? null
          : ReaderNavigation(selected: tab, onSelect: _select),
    );
  }
}
