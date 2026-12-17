import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'design/chapter_body.dart';
import 'design/controls.dart';
import 'design/theme.dart';
import 'features/library/domain/library.dart';
import 'features/library/presentation/book_page.dart';
import 'features/library/presentation/shelf.dart';
import 'features/sources/presentation/sources_page.dart';
import 'settings.dart';

class NextReader extends StatefulWidget {
  const NextReader({super.key, required this.library, this.preferences});
  final LibraryRepository library;
  final SharedPreferences? preferences;
  @override
  State<NextReader> createState() => _NextReaderState();
}

class _NextReaderState extends State<NextReader> {
  late final settings = ReadingPreferences(widget.preferences);
  @override
  void dispose() {
    settings.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ReadingScope(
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
          themeAnimationDuration: ink ? Duration.zero : kThemeAnimationDuration,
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
  );
}

enum _Tab {
  library('Library', Icons.local_library_outlined, Icons.local_library_rounded),
  discover('Discover', Icons.explore_outlined, Icons.explore_rounded),
  sources('Sources', Icons.extension_outlined, Icons.extension_rounded),
  history('History', Icons.history_rounded, Icons.history_rounded);

  const _Tab(this.title, this.icon, this.active);
  final String title;
  final IconData icon;
  final IconData active;
}

class _Home extends StatefulWidget {
  const _Home({required this.library, required this.settings});
  final LibraryRepository library;
  final ReadingPreferences settings;
  @override
  State<_Home> createState() => _HomeState();
}

class _HomeState extends State<_Home> {
  _Tab tab = _Tab.library;
  late Future<List<Book>> shelf = widget.library.books();
  bool importing = false;

  void _select(int index) => setState(() => tab = _Tab.values[index]);
  void _refresh() => setState(() => shelf = widget.library.books());

  Future<void> _import() async {
    if (importing) return;
    setState(() => importing = true);
    try {
      final book = await widget.library.importBook();
      if (book != null && mounted) {
        _refresh();
        notify(context, '“${book.title}” is in your library.');
      }
    } catch (error) {
      if (mounted) {
        notify(
          context,
          error is String ? error : 'Couldn’t import this file. Choose a readable EPUB or UTF-8 text file.',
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

  Future<void> _open(Book book) async {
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
    if (mounted) _refresh();
  }

  Widget _body() {
    if (tab == _Tab.discover || tab == _Tab.sources) {
      return SourcesPage(discover: tab == _Tab.discover, onSave: _save);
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
        return LibraryShelf(
          key: ValueKey(tab),
          library: widget.library,
          books: books,
          history: tab == _Tab.history,
          settings: widget.settings,
          open: _open,
          onImport: _import,
          onSources: () => _select(_Tab.sources.index),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= Space.rail;
    final theme = Theme.of(context);
    return Scaffold(
      body: SafeArea(
        child: Row(
          children: [
            if (wide)
              NavigationRail(
                backgroundColor: theme.colorScheme.surface,
                labelType: NavigationRailLabelType.all,
                leading: const Padding(
                  padding: EdgeInsets.symmetric(vertical: Space.lg),
                  child: BrandMark(size: 44),
                ),
                selectedIndex: tab.index,
                onDestinationSelected: _select,
                destinations: [
                  for (final item in _Tab.values)
                    NavigationRailDestination(
                      icon: Icon(item.icon),
                      selectedIcon: Icon(item.active),
                      label: Text(item.title),
                    ),
                ],
              ),
            if (wide) const VerticalDivider(width: 1),
            Expanded(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: Space.maxWidth),
                  child: Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(
                          Space.page,
                          Space.md,
                          Space.sm,
                          Space.md,
                        ),
                        child: Row(
                          children: [
                            if (!wide) ...[
                              const BrandMark(),
                              const SizedBox(width: Space.sm),
                            ],
                            Expanded(
                              child: Text(
                                tab.title,
                                style: theme.textTheme.headlineMedium,
                              ),
                            ),
                            if (tab == _Tab.library)
                              IconButton(
                                tooltip: 'Import file',
                                onPressed: importing ? null : _import,
                                icon: const Icon(Icons.add_rounded),
                              ),
                            IconButton(
                              tooltip: 'Settings',
                              icon: const Icon(Icons.tune_rounded),
                              onPressed: () => sheet<void>(
                                context,
                                PreferencesSheet(settings: widget.settings),
                              ),
                            ),
                          ],
                        ),
                      ),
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
          : NavigationBar(
              selectedIndex: tab.index,
              onDestinationSelected: _select,
              destinations: [
                for (final item in _Tab.values)
                  NavigationDestination(
                    icon: Icon(item.icon),
                    selectedIcon: Icon(item.active),
                    label: item.title,
                  ),
              ],
            ),
    );
  }
}
