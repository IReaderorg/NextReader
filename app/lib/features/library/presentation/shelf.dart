import 'dart:async';

import 'package:flutter/foundation.dart' show mapEquals;
import 'package:material_ui/material_ui.dart';
import 'package:omnira/l10n/app_strings.dart';

import '../../../design/controls.dart';
import '../../../design/mira.dart';
import '../../../design/motion.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../settings.dart';
import '../domain/library.dart';
import '../domain/shelf/shelf_mutations.dart';
import '../domain/shelf/shelf_media.dart';
import '../domain/shelf/shelf_selection.dart';
import '../domain/shelf/shelf_queries.dart';
import '../domain/shelf/shelf_transfer.dart';
import '../../downloads/download_services.dart';
import '../../downloads/domain/downloads.dart';
import '../../downloads/domain/source_library.dart';
import '../../downloads/download_actions.dart';
import '../../security/security_controller.dart';
import '../../sources/presentation/saved_media.dart';
import 'book_cover.dart';
import 'book_viewport.dart';
import 'chapter_actions/chapter_bar.dart';
import 'shelf_actions.dart';
import 'shelf_tabs.dart';
import 'shelf_pages.dart';
import '../domain/shelf/shelf_view.dart';
import 'activity_page.dart';
import 'collections_sheet.dart';
import 'library_options.dart';
import 'library_media.dart';
import 'library_modes.dart';
import 'library_resume.dart';
import 'shelf_tile.dart';

enum _Action {
  customize,
  archive,
  savedMedia,
  updateLibrary,
  updateVisible,
  updateCategory,
  opds,
  importFile,
  categories,
  random,
  sync,
  refresh,
}

/// Owned by one home route. Keep only the last ordinary shelf, never a
/// search, archive, selection or controller from a departed tab.
final class ShelfReturnCache with WidgetsBindingObserver {
  ShelfWindow? _window;
  LibraryRepository? _library;
  ReadingPreferences? _settings;
  SecurityController? _security;
  int? _session, _artRevision;
  String? _view;
  int _revision = 0;
  int _epoch = 0;
  Timer? _expiry;
  bool _disposed = false;

  void _remember(
    LibraryShelf shelf,
    ShelfPages pages,
    SecurityController? security,
  ) {
    clear();
    final snapshot = pages.snapshot;
    if (_disposed ||
        shelf.settings.incognito ||
        security?.sealed == true ||
        snapshot.ids.isEmpty ||
        snapshot.ids.length > 32768 ||
        snapshot.tabs.length > 256 ||
        snapshot.items.length > ShelfPages.size) {
      return;
    }
    _library = shelf.library;
    _revision = shelf.revision;
    _settings = shelf.settings;
    _view = shelf.settings.shelfView;
    _security = security;
    _session = security?.coverSession;
    _artRevision = security?.artRevision;
    _window = pages.freeze();
    security?.addListener(_invalidate);
    shelf.settings.addListener(_invalidate);
    WidgetsBinding.instance.addObserver(this);
    _expiry = Timer(const Duration(seconds: 45), clear);
  }

  void _invalidate() {
    if (_security?.sealed == true ||
        _security?.coverSession != _session ||
        _security?.artRevision != _artRevision ||
        _settings?.incognito == true ||
        _settings?.shelfView != _view) {
      clear();
    }
  }

  ShelfWindow? _preview(LibraryShelf shelf, SecurityController? security) {
    if (_window == null ||
        !identical(shelf.library, _library) ||
        !identical(shelf.settings, _settings) ||
        !identical(security, _security) ||
        shelf.revision != _revision) {
      return null;
    }
    _invalidate();
    return _window;
  }

  @override
  void didHaveMemoryPressure() => clear();

  void clear() {
    _epoch++;
    if (_window == null) return;
    _expiry?.cancel();
    _expiry = null;
    WidgetsBinding.instance.removeObserver(this);
    _security?.removeListener(_invalidate);
    _settings?.removeListener(_invalidate);
    _window = null;
    _library = null;
    _security = null;
    _settings = null;
    _view = null;
  }

  void dispose() {
    _disposed = true;
    clear();
  }
}

class LibraryShelf extends StatefulWidget {
  const LibraryShelf({
    super.key,
    required this.library,
    this.revision = 0,
    required this.settings,
    required this.open,
    required this.onImport,
    required this.onRefresh,
    this.onRefreshBooks,
    required this.onSources,
    this.onSync,
    this.onOpds,
    this.onChanged,
    this.onSelectionChanged,
    this.returnCache,
  });
  final ShelfReturnCache? returnCache;
  final LibraryRepository library;
  final int revision;
  final ReadingPreferences settings;
  final OpenChapter open;
  final VoidCallback onImport, onSources;
  final VoidCallback? onSync, onOpds;
  final VoidCallback? onChanged;
  final ValueChanged<bool>? onSelectionChanged;
  final Future<void> Function() onRefresh;
  final Future<void> Function(Iterable<int>)? onRefreshBooks;
  @override
  State<LibraryShelf> createState() => LibraryShelfState();
}

class LibraryShelfState extends State<LibraryShelf> {
  LibraryMode? _chosenMode;
  late LibraryModes _savedModes;
  bool _showingMediaOnly = false;
  bool _mediaAccess = false;
  int _mediaEpoch = 0;

  bool get _canShowMedia =>
      _mediaAccess &&
      !_sealed &&
      !widget.settings.incognito &&
      widget.library is LibraryMediaQueries &&
      downloads != null;

  List<LibraryMode> get _modes {
    final prefs = widget.settings.libraryModes;
    if (_archiveOpen || !prefs.enabled || _sealed) return const [];
    final media = _canShowMedia;
    return [
      for (final mode in LibraryMode.values)
        if (prefs.visible.contains(mode) && (media || !mode.mediaOnly)) mode,
    ];
  }

  LibraryMode? get _mode {
    final available = _modes;
    final wanted = _chosenMode ?? widget.settings.libraryModes.initial;
    return available.contains(wanted) ? wanted : available.firstOrNull;
  }

  bool get _mediaOnly => _mode?.mediaOnly == true;

  // Settings may notify the home route before the editor closes. Keep the
  // selected tab unless its default or visibility actually changed.
  void _adoptModes() {
    final next = widget.settings.libraryModes;
    if (identical(_savedModes, next)) return;
    if (!next.enabled ||
        !_savedModes.enabled ||
        _savedModes.initial != next.initial ||
        !next.visible.contains(_chosenMode)) {
      _chosenMode = null;
    }
    _savedModes = next;
  }

  void _chooseMode(LibraryMode value) {
    if (busy ||
        selection.active ||
        !_active(_request) ||
        !_modes.contains(value) ||
        value == _mode) {
      return;
    }
    setState(() {
      _chosenMode = value;
      if (_showingMediaOnly != _mediaOnly) _reload();
    });
  }

  Future<void> _customize() async {
    final settings = widget.settings;
    final original = settings.libraryModes;
    final result = await sheet<LibraryModes>(
      context,
      LibraryModesSheet(
        settings: settings,
        selected: _mode ?? original.initial,
      ),
    );
    if (!mounted ||
        result == null ||
        !identical(settings, widget.settings) ||
        !identical(settings.libraryModes, result)) {
      return;
    }
    setState(() {
      _adoptModes();
      // Layout, artwork and badges do not change the ordered book IDs.
      if (_showingMediaOnly != _mediaOnly) _reload();
    });
  }

  Future<void> _savedMedia() async {
    await SavedMediaShelf.open(context);
    if (mounted && _canShowMedia && widget.settings.libraryModes.enabled) {
      setState(() => _mediaEpoch++);
    }
  }

  String? _query;
  bool _archiveOpen = false;
  bool get _archived =>
      _archiveOpen || view.filters[ShelfRule.archived] == true;

  void _archive(bool open) {
    if (busy || selection.active) return;
    _searchText.clear();
    setState(() {
      _query = null;
      _archiveOpen = open;
      _reload();
    });
  }

  bool get searching => _query != null;
  bool get handlesBack => _archiveOpen || searching || selection.active || busy;
  final _searchText = TextEditingController();
  final _searchFocus = FocusNode();
  final _searchPreview = ShelfReturnCache();
  int _shownSearch = 0;
  int? _runningSearch, _runningShelf;
  (int, bool)? _nextLoad;
  late String _savedView = widget.settings.shelfView;
  late ShelfView view = ShelfView.decode(_savedView);
  final selection = ShelfSelection();
  final _selectionEdits = ValueNotifier(0);
  // Search offsets stay local to this shelf. Never put search text or a
  // succession of query keys in the home route's PageStorage.
  final _searchScroll = ScrollController();
  PageStorageBucket _searchPosition = PageStorageBucket();
  Object? _searchGeometry;
  // Only a completed query owns actionable IDs. Preview tiles are read-only.
  List<int> get scope => _pages?.snapshot.ids ?? const [];
  List<ShelfTab> _tabs = const [];
  bool _categoriesEdited = false;
  var _pageReads = ShelfPageReads();
  ShelfPages? _pages;
  SecurityController? _security;
  int? _coverSession;
  late bool _incognito;
  bool _sealed = false;
  int? _cacheEpoch;
  Timer? _debounce;
  int _request = 0;
  bool _failed = false;
  bool busy = false;
  bool transferring = false;
  bool stopped = false;
  DownloadIssue? _downloadIssue;

  SourceLibrary? get downloads =>
      context.getInheritedWidgetOfExactType<DownloadScope>()?.downloads;

  // ReadingScope also signals every reader slider and narration change.
  // Only display and privacy changes affect the mounted book viewport.
  Record get _display => (
    widget.settings.shelfView,
    widget.settings.libraryModes,
    widget.settings.layout,
    widget.settings.columns,
    widget.settings.landscapeColumns,
    widget.settings.showLibraryFab,
    widget.settings.maxPerformanceMode,
    widget.settings.incognito,
  );
  late Record _lastDisplay;

  void _displayChanged() {
    if (!mounted || _lastDisplay == _display) return;
    setState(() => _syncDisplay());
  }

  @override
  void initState() {
    super.initState();
    _incognito = widget.settings.incognito;
    _savedModes = widget.settings.libraryModes;
    _lastDisplay = _display;
    widget.settings.addListener(_displayChanged);
    _reload();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _mediaAccess = SavedMediaShelf.available(context, watchReading: false);
    final security = SecurityScope.maybeOf(context);
    final sealed = security?.sealed == true;
    final changed = _security != null && !identical(_security, security);
    final sessionChanged =
        _security != null && _coverSession != security?.coverSession;
    _security = security;
    _coverSession = security?.coverSession;
    if (changed || sealed != _sealed) {
      _sealed = sealed;
      _runningSearch = _runningShelf = null;
      _resetSelection();
      _reload();
    } else if (_showingMediaOnly != _mediaOnly ||
        (sessionChanged && _pages == null && !_failed && !sealed)) {
      _reload();
    }
  }

  void _resetSelection() {
    _downloadIssue = null;
    if (!selection.active) return;
    selection.clear();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !selection.active) widget.onSelectionChanged?.call(false);
    });
  }

  bool _currentLoad(int request) =>
      mounted &&
      request == _request &&
      !_sealed &&
      _security?.sealed != true &&
      _security?.coverSession == _coverSession &&
      _incognito == widget.settings.incognito;

  bool _active(int request) =>
      _currentLoad(request) &&
      _security?.busy != true &&
      ModalRoute.isCurrentOf(context) != false;

  @override
  void didUpdateWidget(LibraryShelf oldWidget) {
    super.didUpdateWidget(oldWidget);
    final preferencesChanged = !identical(widget.settings, oldWidget.settings);
    if (preferencesChanged) {
      oldWidget.settings.removeListener(_displayChanged);
      widget.settings.addListener(_displayChanged);
    }
    _syncDisplay(
      replaced: !identical(widget.library, oldWidget.library),
      preferencesChanged: preferencesChanged,
      revised: widget.revision != oldWidget.revision,
    );
  }

  void _syncDisplay({
    bool replaced = false,
    bool preferencesChanged = false,
    bool revised = false,
  }) {
    _lastDisplay = _display;
    final privacyChanged = _incognito != widget.settings.incognito;
    _incognito = widget.settings.incognito;
    if (preferencesChanged || privacyChanged) {
      _mediaAccess = SavedMediaShelf.available(context, watchReading: false);
    }
    if (replaced || preferencesChanged) _runningSearch = _runningShelf = null;
    if (replaced || preferencesChanged) _chosenMode = null;
    _adoptModes();
    if (replaced) {
      _pageReads = ShelfPageReads();
      _tabs = const [];
      _categoriesEdited = false;
      _resetSelection();
    }
    var changed = false;
    if (_savedView != widget.settings.shelfView) {
      _savedView = widget.settings.shelfView;
      changed = _adoptView(ShelfView.decode(_savedView));
    }
    if (changed ||
        replaced ||
        preferencesChanged ||
        _showingMediaOnly != _mediaOnly ||
        (privacyChanged && _pages == null && !_failed) ||
        revised) {
      _reload(
        keepSearchPosition:
            searching &&
            !changed &&
            !privacyChanged &&
            !replaced &&
            !preferencesChanged &&
            !widget.settings.incognito &&
            !_sealed,
      );
    }
  }

  @override
  void dispose() {
    widget.settings.removeListener(_displayChanged);
    _debounce?.cancel();
    _nextLoad = null;
    final cache = widget.returnCache;
    final pages = _pages;
    if (cache != null &&
        cache._epoch == _cacheEpoch &&
        pages != null &&
        !_archived &&
        !searching &&
        !busy &&
        !selection.active &&
        _savedView == widget.settings.shelfView) {
      cache._remember(widget, pages, _security);
    }
    _pages?.dispose();
    _selectionEdits.dispose();
    _searchScroll.dispose();
    _searchPreview.dispose();
    _searchText.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void openSearch() {
    if (busy || selection.active) return;
    if (!searching) {
      _search('');
    } else {
      _searchFocus.requestFocus();
      _searchText.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _searchText.text.length,
      );
    }
  }

  void _search(String? query) {
    if (busy || selection.active || _sealed) {
      if (_searchText.text != (_query ?? '')) _searchText.text = _query ?? '';
      return;
    }
    if (query == _query) return;
    final keepPreview = searching && query != null;
    // The field already renders the edit. While the same read-only preview
    // is waiting, another nonempty query only needs to replace the request.
    if (!_mediaOnly &&
        _pages == null &&
        !_failed &&
        _query?.isNotEmpty == true &&
        query != null &&
        query.isNotEmpty) {
      _query = query;
      _reload(debounce: true, keepPreview: true);
      return;
    }
    if ((query == null || query.isEmpty) && _searchText.text.isNotEmpty) {
      _searchText.clear();
    }
    setState(() {
      _query = query;
      _reload(
        debounce: query != null && query.isNotEmpty,
        keepPreview: keepPreview,
      );
    });
  }

  void _reload({
    bool debounce = false,
    bool retryStale = true,
    bool keepPreview = false,
    bool keepSearchPosition = false,
  }) {
    _debounce?.cancel();
    _nextLoad = null;
    final visible = _pages;
    if (!keepSearchPosition) _searchGeometry = null;
    if (!keepPreview) {
      _searchPreview.clear();
    } else if (visible != null) {
      // Reuse only the last visible read-only tiles while typing. The same
      // privacy, size and memory-pressure rules apply as on tab return.
      _searchPreview._remember(widget, visible, _security);
    }
    if (_request != 0) widget.returnCache?.clear();
    _pages?.dispose();
    _pages = null;
    _failed = false;
    final request = ++_request;
    _showingMediaOnly = _mediaOnly;
    if (_showingMediaOnly && selection.active) _resetSelection();
    if (_sealed || _showingMediaOnly) return;
    void run() {
      if (!_currentLoad(request)) return;
      if ((searching ? _runningSearch : _runningShelf) != null) {
        _nextLoad = (request, retryStale);
      } else {
        unawaited(_loadLatest(request, retryStale));
      }
    }

    if (debounce) {
      _debounce = Timer(const Duration(milliseconds: 180), run);
    } else {
      scheduleMicrotask(run);
    }
  }

  // A snapshot includes every matching ID. Skip intermediate tab and filter
  // choices, but let closing a slow search return to the shelf immediately.
  Future<void> _loadLatest(int request, bool retryStale) async {
    final search = searching;
    if (search) {
      _runningSearch = request;
    } else {
      _runningShelf = request;
    }
    try {
      await _load(request, retryStale);
    } finally {
      // A replacement library can already have started its own read.
      if ((search ? _runningSearch : _runningShelf) == request) {
        if (search) {
          _runningSearch = null;
        } else {
          _runningShelf = null;
        }
        final next = _nextLoad;
        if (next != null && _currentLoad(next.$1) && searching == search) {
          _nextLoad = null;
          unawaited(_loadLatest(next.$1, next.$2));
        }
      }
    }
  }

  Future<void> _load(int request, bool retryStale) async {
    if (!_currentLoad(request)) return;
    final library = widget.library;
    void failed(Object error, {bool retry = true}) {
      if (!_currentLoad(request)) return;
      setState(() {
        if (error is StaleShelf && retryStale && retry) {
          _reload(retryStale: false);
        } else {
          _pages?.dispose();
          _pages = null;
          _failed = true;
        }
      });
    }

    final ordinary = !searching && !_archiveOpen;
    late ShelfSnapshot result;
    List<int>? retained;
    try {
      result = await library.queryShelf(
        _archiveOpen ? view.archive : view,
        search: _query ?? (_archiveOpen ? '' : null),
        limit: ShelfPages.size,
      );
      if (!_currentLoad(request)) return;
      if (ordinary && result.category != view.category) {
        // The engine resolved a hidden/deleted tab using the old tab's
        // constraints. Never expose those IDs under a different rule set.
        widget.returnCache?.clear();
        final fallback = view.inCategory(result.category);
        if (!_sameRules(view, fallback)) {
          result = await library.queryShelf(fallback, limit: ShelfPages.size);
          if (!_currentLoad(request)) return;
          if (!_sameRules(fallback, view.inCategory(result.category))) {
            // A second conflicting fallback must not start a query loop.
            failed(const StaleShelf(), retry: false);
            return;
          }
        }
      }
      if (ordinary &&
          view.perCategory &&
          (_categoriesEdited ||
              view.category > 0 &&
                  result.category != view.category &&
                  view.hasCategoryOverride)) {
        // Empty categories can be hidden, so tabs alone cannot prove deletion.
        try {
          final groups = await library.collections();
          if (!_currentLoad(request)) return;
          retained = [
            for (final group in groups) group.id,
            for (final smart in SmartCategory.values) smart.id,
          ];
          _categoriesEdited = false;
        } catch (_) {
          // Keep the saved overrides if the full category list is unavailable.
        }
      }
    } catch (error) {
      failed(error);
      return;
    }
    if (!mounted || !_currentLoad(request)) return;
    final previousCount = selection.count;
    final categoryChanged = ordinary && result.category != view.category;
    final categoryIds = retained;
    if (categoryIds != null &&
        result.category > 0 &&
        !categoryIds.contains(result.category)) {
      failed(const StaleShelf());
      return;
    }
    setState(() {
      _searchPreview.clear();
      if (searching) _shownSearch = request;
      if (ordinary) {
        _tabs = result.tabs;
        if (categoryChanged) view = view.inCategory(result.category);
        if (categoryIds != null) view = view.retainCategories(categoryIds);
      }
      if (selection.active) {
        selection.restrict(result.ids);
        if (selection.count != previousCount) {
          _selectionEdits.value++;
          _downloadIssue = null;
        }
      }
      _pages = ShelfPages(
        result,
        reads: _pageReads,
        load: library.shelfPage,
        failed: failed,
        retryPageFailures: true,
      );
      widget.returnCache?.clear();
      _cacheEpoch = widget.returnCache?._epoch;
    });
    if (categoryChanged || categoryIds != null) _saveView();
    if (previousCount > selection.count && _security?.sealed != true) {
      notify(
        context,
        context.l10n.bookFlowShelfDropped(previousCount - selection.count),
      );
    } else if (categoryChanged &&
        selection.active &&
        _security?.sealed != true) {
      notify(context, context.l10n.bookFlowShelfChanged);
    }
    if (previousCount > 0 && !selection.active) {
      widget.onSelectionChanged?.call(false);
    }
  }

  void _setCategory(int id) {
    if (busy ||
        selection.active ||
        searching ||
        _archiveOpen ||
        id == view.category) {
      return;
    }
    setState(() {
      view = view.inCategory(id);
      _reload();
    });
    _saveView();
  }

  void _saveView() {
    final encoded = view.encode();
    if (encoded == _savedView || _savedView != widget.settings.shelfView) {
      return;
    }
    _savedView = encoded;
    widget.settings.update(shelfView: _savedView).catchError((Object _) {
      if (mounted && _savedView == encoded) {
        notify(context, context.l10n.categoryRuleSelectionFailed);
      }
    });
  }

  Future<void> _categories({int? bookId}) async {
    final library = widget.library;
    final selected = await sheet<Collection>(
      context,
      CollectionsSheet(
        library: widget.library,
        bookId: bookId,
        selectedCategoryId: view.category,
      ),
    );
    if (!mounted || !identical(library, widget.library)) return;
    _categoriesEdited = view.perCategory;
    if (selected != null && selected.id != view.category && !selection.active) {
      _setCategory(selected.id);
    } else {
      setState(_reload);
    }
  }

  bool _sameRules(ShelfView a, ShelfView b) =>
      a.order == b.order &&
      a.ascending == b.ascending &&
      mapEquals(a.filters, b.filters);

  // Only ordering, membership and the set of category tabs affect the query.
  // Layout, count visibility and badges can reuse the current ID snapshot.
  bool _adoptView(ShelfView next) {
    final old = view;
    view = next;
    return !_sameRules(old, next) ||
        old.category != next.category ||
        old.show(ShelfDisplay.all) != next.show(ShelfDisplay.all) ||
        old.show(ShelfDisplay.smartCategories) !=
            next.show(ShelfDisplay.smartCategories) ||
        old.show(ShelfDisplay.hideCategorized) !=
            next.show(ShelfDisplay.hideCategorized);
  }

  Future<void> showFilters() async {
    if (selection.active || busy || _archiveOpen) return;
    if (_mediaOnly) return _customize();
    final settings = widget.settings;
    final mode = _mode;
    final result = await sheet<ShelfView>(
      context,
      LibraryOptionsSheet(
        view: view,
        settings: settings,
        modeStyle: mode == null ? null : settings.libraryModes.style(mode),
        categoryName: _tabs
            .where((tab) => tab.id == view.category)
            .firstOrNull
            ?.name,
      ),
    );
    if (result != null &&
        mounted &&
        identical(settings, widget.settings) &&
        _savedView != settings.shelfView) {
      setState(() {
        // Settings can notify the parent before the sheet finishes closing.
        _savedView = settings.shelfView;
        if (_adoptView(ShelfView.decode(_savedView))) _reload();
      });
    }
  }

  void _changeSelection(VoidCallback change) {
    final before = selection.active;
    setState(() {
      _downloadIssue = null;
      change();
      _selectionEdits.value++;
    });
    if (before != selection.active) {
      // Move focus out of the hidden search field without losing the
      // surrounding home keyboard shortcuts.
      if (selection.active) Focus.maybeOf(context)?.requestFocus();
      widget.onSelectionChanged?.call(selection.active);
    }
  }

  void _toggle(Book book, ShelfWindow origin) {
    if (busy || !identical(origin, _pages) || !_active(_request)) return;
    if (widget.library is! ShelfMutations) {
      _categories(bookId: book.id);
      return;
    }
    if (selection.active &&
        _downloadIssue == null &&
        (selection.count > 1 || !selection.contains(book.id))) {
      selection.toggle(book.id);
      _selectionEdits.value++;
      return;
    }
    if (!selection.active) triggerHaptic(context);
    _changeSelection(() => selection.toggle(book.id));
  }

  void _changed() {
    setState(_reload);
    widget.onChanged?.call();
  }

  Future<void> _restore(
    ShelfMutations repository,
    String token,
    bool Function() current,
  ) async {
    if (!current()) return;
    try {
      final restored = await repository.restoreShelfRead(token);
      if (!mounted || !identical(repository, widget.library)) return;
      if (restored) {
        _changed();
      } else if (current()) {
        notify(context, context.l10n.shelfUndoExpired);
      }
    } catch (_) {
      if (mounted && current()) {
        notify(context, context.l10n.shelfUndoFailed);
      }
    }
  }

  Future<void> _edit(ShelfAction action) async {
    if (busy || !selection.active || _pages == null || !_active(_request)) {
      return;
    }
    final ids = selection.ids;
    final editsAtOpen = _selectionEdits.value;
    var request = _request;
    final repo = widget.library as ShelfMutations;
    final revision = widget.revision;
    final settings = widget.settings;
    final private = settings.incognito;
    final route = ModalRoute.of(context);
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    bool attached() =>
        mounted &&
        identical(repo, widget.library) &&
        identical(settings, widget.settings) &&
        settings.incognito == private &&
        security?.sealed != true &&
        security?.busy != true &&
        security?.coverSession == session &&
        identical(
          security,
          context.getInheritedWidgetOfExactType<SecurityScope>()?.notifier,
        );
    bool visible() => attached() && route?.isCurrent != false;
    // Display options (including language badges) do not replace the query.
    // These generations also catch a change back to an earlier search or set.
    bool sameSelection() =>
        revision == widget.revision &&
        request == _request &&
        editsAtOpen == _selectionEdits.value &&
        selection.count == ids.length;

    // The shelf can refresh behind a dialog. Never apply the old selection
    // or silently retarget its approval to the books that remain.
    bool current({bool submitting = false}) {
      if (!visible()) return false;
      if (sameSelection() && (!submitting || _pages != null)) {
        return true;
      }
      if (submitting) notify(context, context.l10n.bookFlowShelfChanged);
      return false;
    }

    if (!current(submitting: true)) return;
    setState(() {
      busy = true;
      _downloadIssue = null;
    });
    try {
      String? undo;
      switch (action) {
        case ShelfAction.archive:
        case ShelfAction.unarchive:
        case ShelfAction.pin:
        case ShelfAction.unpin:
          if (repo is! BookOrganizer || !current(submitting: true)) return;
          if (ids.length > 10000) {
            notify(context, context.l10n.organizeLimit);
            return;
          }
          final archiving =
              action == ShelfAction.archive || action == ShelfAction.unarchive;
          await (repo as BookOrganizer).organizeBooks(
            ids.toList(),
            archived: archiving ? action == ShelfAction.archive : null,
            pinned: archiving ? null : action == ShelfAction.pin,
          );
          if (mounted && current()) {
            final strings = context.l10n;
            notify(context, switch (action) {
              ShelfAction.archive => strings.organizeArchivedDone,
              ShelfAction.unarchive => strings.organizeRestored,
              ShelfAction.pin => strings.organizePinnedDone,
              _ => strings.organizeUnpinned,
            });
          }
        case ShelfAction.categories:
          final library = widget.library;
          final frozen = List<int>.unmodifiable(ids);
          final access = security?.artRevision;
          // The editor covers the shelf and checks its own topmost route.
          // A new shelf query must not retarget an open review.
          bool filingCurrent() =>
              attached() &&
              route?.isActive == true &&
              busy &&
              security?.artRevision == access &&
              sameSelection();
          if (!filingCurrent()) return;
          var review = await library.reviewShelfFiling(frozen);
          if (review.memberships.isEmpty) {
            if (!current() || !filingCurrent()) return;
            await _categories();
            // Returning from category creation intentionally reloads the shelf.
            if (!mounted || request + 1 != _request) return;
            request = _request;
            if (!current() || !filingCurrent()) return;
            review = await library.reviewShelfFiling(frozen);
          }
          if (!mounted ||
              review.memberships.isEmpty ||
              !current() ||
              !filingCurrent()) {
            return;
          }
          var staleReview = false;
          final saved = await editShelfCategories(
            context,
            review,
            ids,
            current: filingCurrent,
            refresh: () => library.reviewShelfFiling(frozen),
            save: (edits, revision) async {
              if (!filingCurrent() || _pages == null || !edits.changed) {
                throw const StaleShelf();
              }
              try {
                await edits.apply(repo, revision: revision);
              } on StaleShelf {
                staleReview = true;
                rethrow;
              }
            },
          );
          if (!visible() || !filingCurrent()) return;
          if (!saved) {
            if (staleReview) setState(_reload);
            return;
          }
        case ShelfAction.read:
        case ShelfAction.unread:
          undo = await repo.markShelfRead(
            ids.toList(),
            action == ShelfAction.read,
          );
        case ShelfAction.remove:
          final removal = await widget.library.reviewShelfFiling(
            ids.toList(),
            unfile: true,
          );
          if (!mounted || !current()) return;
          if (!await confirmUnfile(context, ids.length) ||
              !current(submitting: true)) {
            return;
          }
          await repo.unfileShelf(ids.toList(), revision: removal.revision);
        case ShelfAction.download:
        case ShelfAction.downloadUnread:
          final completed = await _transfer(
            ids,
            action == ShelfAction.download
                ? TransferKind.all
                : TransferKind.unread,
            current: () => current() && _pages != null,
          );
          if (!completed) return;
      }
      if (!mounted || !identical(repo, widget.library)) return;
      // A completed write invalidates the current shelf even if locking
      // or navigating away ended the original selection. Only its owner
      // may clear the selection or expose the undo token.
      final ownsSelection = current();
      if (ownsSelection) _changeSelection(selection.clear);
      _changed();
      if (ownsSelection && undo != null && visible()) {
        final strings = context.l10n;
        final token = undo;
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(
                action == ShelfAction.read
                    ? strings.shelfMarkedRead
                    : strings.shelfMarkedUnread,
              ),
              action: SnackBarAction(
                label: strings.undo,
                onPressed: () => _restore(repo, token, visible),
              ),
            ),
          );
      }
    } on DownloadException catch (error) {
      // A floating message would cover the buttons needed for a retry.
      if (current()) setState(() => _downloadIssue = error.issue);
    } catch (error) {
      if (mounted && current()) {
        if (error is StaleShelf) setState(_reload);
        notify(context, context.l10n.shelfUpdateFailed);
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<bool> _transfer(
    Iterable<int> ids,
    TransferKind kind, {
    required bool Function() current,
  }) async {
    final service = downloads;
    if (service == null || !current()) return false;
    bool valid() => current() && identical(service, downloads);
    stopped = false;
    setState(() => transferring = true);
    try {
      final result = await ShelfTransfer(
        download: service.queue.addBooks,
        refresh: service.refreshAll,
      ).run(ids, kind, cancelled: () => stopped || !valid());
      if (!mounted || !valid()) return false;
      final s = context.l10n;
      final messages = [
        if (result.stopped)
          kind == TransferKind.refresh
              ? s.shelfStopped
              : s.bookFlowShelfStopped(result.amount)
        else if (result.amount > 0)
          kind == TransferKind.refresh
              ? s.shelfNewChapters(result.amount)
              : s.downloadQueuedChapters(result.amount)
        else if (result.failed == 0)
          kind == TransferKind.refresh ? s.noNewChapters : s.shelfNoMissing,
        if (result.failed > 0)
          kind == TransferKind.refresh
              ? s.shelfTransferFailures(result.failed)
              : s.downloadSkippedBooks(result.failed),
      ];
      notify(context, messages.join('\n'));
      return !result.stopped;
    } finally {
      if (mounted) setState(() => transferring = false);
    }
  }

  Future<void> _updateCategory() async {
    if (busy || selection.active || !_active(_request)) return;
    final request = _request;
    final security = _security;
    final session = security?.coverSession;
    final settings = widget.settings;
    final private = settings.incognito;
    bool current() =>
        _active(request) &&
        !selection.active &&
        identical(security, _security) &&
        security?.coverSession == session &&
        identical(settings, widget.settings) &&
        settings.incognito == private;
    setState(() => busy = true);
    try {
      final rows = await widget.library.collections();
      if (!mounted || !current()) return;
      if (rows.isEmpty) {
        notify(context, context.l10n.shelfCreateFirst);
        return;
      }
      final selected = await chooseUpdateCategory(context, rows);
      if (!mounted || selected == null || !current()) return;
      final members = await widget.library.members(selected.id);
      if (!mounted || !current()) return;
      if (members.isEmpty) {
        notify(context, context.l10n.noNewChapters);
        return;
      }
      await _transfer(members, TransferKind.refresh, current: current);
      if (current()) _changed();
    } catch (_) {
      if (mounted && current()) {
        notify(context, context.l10n.shelfCategoryUpdateFailed);
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void _action(_Action action, int request) {
    if (busy || selection.active || !_active(request)) return;
    switch (action) {
      case _Action.customize:
        unawaited(_customize());
      case _Action.archive:
        _archive(!_archiveOpen);
      case _Action.savedMedia:
        unawaited(_savedMedia());
      case _Action.updateVisible:
        if (_pages != null && scope.isNotEmpty) {
          widget.onRefreshBooks?.call(List.of(scope));
        }
      case _Action.updateLibrary:
        widget.onRefresh();
      case _Action.updateCategory:
        _updateCategory();
      case _Action.opds:
        widget.onOpds?.call();
      case _Action.importFile:
        widget.onImport();
      case _Action.categories:
        _categories();
      case _Action.random:
        unawaited(_randomBook());
      case _Action.sync:
        widget.onSync?.call();
      case _Action.refresh:
        setState(() {
          _mediaEpoch++;
          _reload();
        });
    }
  }

  Future<void> _randomBook() async {
    try {
      final book = await widget.library.randomBook();
      if (mounted && book != null) await widget.open(book, null);
    } catch (_) {
      if (mounted) notify(context, context.l10n.shelfLoadFailed);
    }
  }

  void _closeSearch() => _search(null);

  @override
  Widget build(BuildContext context) => BookCoverWindow(
    revision: (widget.library, widget.revision),
    settings: widget.settings,
    child: _shelf(context),
  );

  Widget _shelf(BuildContext context) {
    final request = _request;
    void selectMatching(int edits, void Function(List<int>) change) {
      if (!_active(request) ||
          busy ||
          _pages == null ||
          !selection.active ||
          edits != _selectionEdits.value) {
        return;
      }
      _changeSelection(() => change(scope));
    }

    final theme = Theme.of(context);
    final strings = context.l10n;
    final showMedia = _mediaAccess && !_sealed && !_incognito;
    final modes = _modes;
    final mode = _mode;
    final mediaOnly = mode?.mediaOnly == true;
    final resumeBook = _pages?.snapshot.resume;
    final showFab =
        !mediaOnly &&
        !_archived &&
        widget.settings.showLibraryFab &&
        !searching &&
        !selection.active &&
        !_incognito &&
        resumeBook != null;
    final searchLabel = mediaOnly
        ? strings.savedMediaSearch
        : strings.shelfSearch;
    return PopScope(
      canPop: !handlesBack,
      onPopInvokedWithResult: (popped, _) {
        if (popped || busy) return;
        if (selection.active) {
          _changeSelection(selection.clear);
        } else if (searching) {
          _closeSearch();
        } else {
          _archive(false);
        }
      },
      child: Column(
        children: [
          if (selection.active)
            SizedBox(
              height: kToolbarHeight,
              child: ValueListenableBuilder<int>(
                valueListenable: _selectionEdits,
                builder: (context, edits, _) => chapterSelectionBar(
                  context,
                  count: selection.count,
                  busy: busy,
                  loading: _pages == null,
                  close: () {
                    if (!busy && selection.active) {
                      _changeSelection(selection.clear);
                    }
                  },
                  selectAll: () => selectMatching(edits, selection.all),
                  invert: () => selectMatching(edits, selection.invert),
                  between: () => selectMatching(edits, selection.between),
                ),
              ),
            ),
          Offstage(
            offstage: selection.active,
            child: IgnorePointer(
              ignoring: busy,
              child: HomeToolbar(
                _archiveOpen
                    ? strings.organizeArchive
                    : modes.length == 1
                    ? modes.first.title(strings)
                    : strings.library,
                leading: _archiveOpen
                    ? BackButton(onPressed: () => _archive(false))
                    : null,
                hint: searchLabel,
                controller: _searchText,
                searchFocus: _searchFocus,
                onSearch: (text) {
                  if (searching) _search(text);
                },
                onSubmit: (_) {
                  if (!busy &&
                      !selection.active &&
                      !_sealed &&
                      _debounce?.isActive == true) {
                    setState(() => _reload(keepPreview: true));
                  }
                },
                onClear: (_query?.isNotEmpty ?? false)
                    ? () => _search('')
                    : null,
                onClose: searching ? _closeSearch : null,
                actions: [
                  if (!_archiveOpen &&
                      !mediaOnly &&
                      !view.show(ShelfDisplay.tabs))
                    IconButton(
                      tooltip: strings.categories,
                      onPressed: () => _categories(),
                      icon: const Icon(Icons.category_outlined),
                    ),
                  if (!_archiveOpen)
                    IconButton(
                      tooltip: mediaOnly
                          ? strings.libraryModes
                          : strings.filter,
                      onPressed: showFilters,
                      icon: Icon(
                        Icons.tune_rounded,
                        color: mediaOnly || view.filters.isEmpty
                            ? null
                            : theme.colorScheme.primary,
                      ),
                    ),
                  IconButton(
                    tooltip: searchLabel,
                    icon: const Icon(Icons.search_rounded),
                    onPressed: openSearch,
                  ),
                  PopupMenuButton<(int, _Action)>(
                    tooltip: strings.moreOptions,
                    onSelected: (choice) => _action(choice.$2, choice.$1),
                    itemBuilder: (_) {
                      PopupMenuItem<(int, _Action)> item(
                        _Action value,
                        IconData icon,
                        String label,
                      ) => PopupMenuItem(
                        value: (request, value),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(icon, size: 20),
                            const SizedBox(width: Space.md),
                            Flexible(child: Text(label)),
                          ],
                        ),
                      );
                      return [
                        if (!_archiveOpen && !mediaOnly)
                          item(
                            _Action.customize,
                            Icons.dashboard_customize_outlined,
                            strings.libraryModes,
                          ),
                        if (showMedia)
                          item(
                            _Action.savedMedia,
                            Icons.video_library_outlined,
                            strings.savedMediaTitle,
                          ),
                        if (widget.library is BookOrganizer)
                          item(
                            _Action.archive,
                            _archiveOpen
                                ? Icons.library_books_outlined
                                : Icons.archive_outlined,
                            _archiveOpen
                                ? strings.library
                                : strings.organizeArchive,
                          ),
                        if (downloads != null) ...[
                          item(
                            _Action.updateLibrary,
                            Icons.update_rounded,
                            strings.updateAllBooks,
                          ),
                          if (!mediaOnly &&
                              widget.onRefreshBooks != null &&
                              scope.isNotEmpty &&
                              (view.category != 0 ||
                                  view.filters.isNotEmpty ||
                                  searching ||
                                  view.show(ShelfDisplay.hideCategorized)))
                            item(
                              _Action.updateVisible,
                              Icons.filter_list_rounded,
                              strings.bookFlowShelfUpdateMatches(scope.length),
                            ),
                          if (!mediaOnly)
                            item(
                              _Action.updateCategory,
                              Icons.category_outlined,
                              strings.updateCategory,
                            ),
                        ],
                        if (widget.onOpds != null)
                          item(_Action.opds, Icons.public, strings.opdsCatalog),
                        item(
                          _Action.importFile,
                          Icons.upload_file_outlined,
                          strings.importFile,
                        ),
                        if (!mediaOnly)
                          item(
                            _Action.categories,
                            Icons.label_outline_rounded,
                            strings.categories,
                          ),
                        if ((_pages?.snapshot.libraryCount ?? 0) > 0)
                          item(
                            _Action.random,
                            Icons.shuffle_rounded,
                            strings.openRandom,
                          ),
                        if (widget.onSync != null)
                          item(
                            _Action.sync,
                            Icons.cloud_sync_outlined,
                            strings.cloudTitle,
                          ),
                        item(
                          _Action.refresh,
                          Icons.refresh_rounded,
                          strings.refresh,
                        ),
                      ];
                    },
                  ),
                ],
              ),
            ),
          ),
          if (mode != null && modes.length > 1 && !selection.active)
            LibraryModeTabs(
              modes: modes,
              selected: mode,
              onChoose: busy || _security?.busy == true ? null : _chooseMode,
            ),
          if (transferring)
            Row(
              children: [
                Expanded(
                  child: stopped
                      ? Semantics(
                          liveRegion: true,
                          child: Text(strings.bookFlowShelfStopping),
                        )
                      : const LoadingBar(),
                ),
                TextButton(
                  onPressed: stopped
                      ? null
                      : () => setState(() => stopped = true),
                  child: Text(strings.stop),
                ),
              ],
            ),
          Expanded(
            child: Stack(
              children: [
                Positioned.fill(child: _content()),
                if (!mediaOnly &&
                    searching &&
                    _pages == null &&
                    !_failed &&
                    _searchPreview._preview(widget, _security) != null)
                  const PositionedDirectional(
                    start: 0,
                    end: 0,
                    top: 0,
                    child: LoadingBar(),
                  ),
                if (showFab)
                  PositionedDirectional(
                    end: Space.lg,
                    bottom: MediaQuery.paddingOf(context).bottom + Space.lg,
                    child: FloatingActionButton.extended(
                      key: const Key('library-resume-fab'),
                      onPressed: () =>
                          widget.open(resumeBook, resumeBook.chapter),
                      icon: const Icon(Icons.play_arrow_rounded),
                      label: Text(strings.continueReading),
                    ),
                  ),
              ],
            ),
          ),
          if (_pages case final pages?)
            ValueListenableBuilder<bool>(
              valueListenable: pages.needsRetry,
              builder: (_, retry, _) => !retry
                  ? const SizedBox.shrink()
                  : Semantics(
                      liveRegion: true,
                      child: ListTile(
                        title: Text(strings.shelfLoadFailed),
                        trailing: TextButton(
                          onPressed: busy
                              ? null
                              : () {
                                  if (identical(pages, _pages) &&
                                      _active(request)) {
                                    pages.retryFailed();
                                  }
                                },
                          child: Text(strings.retry),
                        ),
                      ),
                    ),
            ),
          if (selection.active && _downloadIssue != null)
            Semantics(
              liveRegion: true,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: Space.lg,
                  vertical: Space.sm,
                ),
                child: Text(
                  strings.queueIssue(_downloadIssue!),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            ),
          if (selection.active)
            ShelfActionBar(
              matchingCount: scope.length > 1 ? scope.length : null,
              canDownload: downloads != null,
              canOrganize: widget.library is BookOrganizer,
              archived: _archived,
              onAction: busy || _pages == null
                  ? null
                  : (action) {
                      if (_active(request)) unawaited(_edit(action));
                    },
            ),
        ],
      ),
    );
  }

  Widget _content() {
    final strings = context.l10n;
    final mode = _mode;
    if (mode != null && mode.mediaOnly) return _mediaPanel(mode);
    final pages =
        _pages ??
        (searching && !_failed
            ? _searchPreview._preview(widget, _security)
            : null) ??
        (_request == 1 && !_failed && !searching && !_archived
            ? widget.returnCache?._preview(widget, _security)
            : null);
    final tabs = pages?.snapshot.tabs ?? _tabs;
    final page = _failed
        ? EmptyPanel(
            title: strings.shelfUnavailable,
            message: strings.shelfLoadFailed,
            action: TextButton(
              onPressed: () => setState(_reload),
              child: Text(strings.retry),
            ),
          )
        : pages == null
        ? const Center(child: LoadingSpinner.page())
        : IgnorePointer(
            ignoring: _pages == null,
            child: ExcludeFocus(
              excluding: _pages == null,
              child: ExcludeSemantics(
                excluding: _pages == null,
                child: _books(pages),
              ),
            ),
          );
    // ShelfTabs resolves the active ID once per snapshot and keeps the
    // plain page visible while a newly created category is still loading.
    if (_archiveOpen ||
        searching ||
        _sealed ||
        tabs.isEmpty ||
        !view.show(ShelfDisplay.tabs)) {
      return page;
    }
    final request = _request;
    return ShelfTabs(
      tabs: tabs,
      view: view,
      selecting: selection.active || busy || _security?.busy == true,
      onChoose: (id) {
        if (_active(request)) _setCategory(id);
      },
      onManage: () {
        if (_active(request) && !selection.active && !busy) {
          unawaited(_categories());
        }
      },
      page: page,
    );
  }

  Widget _books(ShelfWindow pages) {
    final mode = _mode;
    if (mode != null) {
      final registry = downloads?.registry;
      if (registry != null &&
          identical(pages, _pages) &&
          pages.snapshot.ids.isNotEmpty &&
          !widget.settings.incognito &&
          widget.settings.libraryModes.style(mode).source) {
        return LibrarySourceNames(
          registry: registry,
          builder: (_) => _bookList(pages),
        );
      }
      return _bookList(pages);
    }
    final list = _bookList(pages);
    final book = pages.snapshot.resume;
    if (book == null ||
        _archived ||
        searching ||
        !view.show(ShelfDisplay.resume) ||
        widget.settings.incognito) {
      return list;
    }
    return LayoutBuilder(
      builder: (context, box) {
        if (box.maxHeight < 250) return list;
        return Column(
          children: [
            if (!selection.active)
              ListTile(
                leading: BookCover(
                  book: book,
                  library: widget.library,
                  width: 36,
                ),
                title: Text(
                  context.l10n.continueReading,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: MetadataLabel(book.title),
                trailing: const Icon(Icons.play_arrow_rounded),
                onTap: () => widget.open(book, book.chapter),
              ),
            Expanded(child: list),
          ],
        );
      },
    );
  }

  Widget _mediaPanel(LibraryMode mode, {Widget? emptyBooks}) {
    final Object queries = widget.library;
    final registry = downloads?.registry;
    if (!_canShowMedia || queries is! LibraryMediaQueries || registry == null) {
      return emptyBooks ?? const SizedBox.shrink();
    }
    return ExcludeFocus(
      excluding: busy,
      child: IgnorePointer(
        ignoring: busy,
        child: LibraryMediaView(
          key: ValueKey((
            mode,
            widget.revision,
            _mediaEpoch,
            _coverSession,
            _security?.artRevision,
          )),
          mode: mode,
          queries: queries,
          registry: registry,
          settings: widget.settings,
          style: widget.settings.libraryModes.style(mode),
          search: _query,
          debounceSearch: mode.mediaOnly,
          showResume: !searching && !selection.active,
          onSources: widget.onSources,
          openItem: SavedMediaShelf.openItem,
          emptyBooks: emptyBooks,
        ),
      ),
    );
  }

  bool _mixMedia(ShelfWindow pages) =>
      _mode == LibraryMode.universal &&
      _canShowMedia &&
      identical(pages, _pages) &&
      !selection.active &&
      !_archived &&
      (searching ||
          (pages.snapshot.category == 0 &&
              view.filters.isEmpty &&
              !view.show(ShelfDisplay.hideCategorized)));

  String? _sourceName(Book book) {
    if (widget.settings.incognito) return null;
    if (book.isLocal) return context.l10n.bookLocal;
    final id = book.sourceId;
    if (id == null) return null;
    final entry = downloads?.registry.find(id);
    if (entry == null || !entry.enabled || entry.source.adult) return null;
    return entry.source.name;
  }

  Widget? _header(ShelfWindow pages, LibraryMode mode, LibraryStyle style) {
    if (_archived ||
        selection.active ||
        !identical(pages, _pages) ||
        widget.settings.incognito) {
      return null;
    }
    final book = pages.snapshot.resume;
    final media = _mixMedia(pages);
    final source = book != null && style.source ? _sourceName(book) : null;
    if (!media && (book == null || searching || !style.resume)) return null;
    void open(Book target, int chapter) {
      if (!busy &&
          !selection.active &&
          identical(pages, _pages) &&
          _active(_request)) {
        widget.open(target, chapter);
      }
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (book != null && book.count > 0 && !searching && style.resume)
          LibraryResume(
            key: ValueKey(book.id),
            art: BookCover.inTile(book: book, library: widget.library),
            ratio: style.ratioFor(mode) ?? Space.coverRatio,
            label: context.l10n.continueReading,
            title: book.title,
            details: [
              if (style.progress)
                context.l10n.profileMediaChapter(
                  context.l10n.formatNumber(book.chapter + 1),
                ),
              if (style.metadata && book.author.trim().isNotEmpty) book.author,
              ?source,
            ].join(' · '),
            progress: style.progress ? book.fraction : null,
            onOpen: () => open(book, book.chapter),
            onNextChapter: book.nextChapter == null
                ? null
                : () => open(book, book.nextChapter!),
          ),
        if (media) _mediaPanel(mode),
      ],
    );
  }

  Widget _bookList(ShelfWindow pages) {
    final page = pages.snapshot.category;
    final strings = context.l10n;
    if (pages.snapshot.ids.isEmpty) {
      if (searching && identical(pages, _pages)) _searchGeometry = null;
      if (_archiveOpen && !searching) {
        return EmptyPanel(
          icon: Icons.archive_outlined,
          title: strings.organizeEmpty,
          message: strings.organizeHint,
          action: TextButton(
            onPressed: () => _archive(false),
            child: Text(strings.library),
          ),
        );
      }
      final filtered = view.filters.isNotEmpty || searching;
      final empty = EmptyPanel(
        illustration: filtered
            ? const Mira(pose: MiraPose.confused, size: 112)
            : page == 0 && pages.snapshot.libraryCount == 0
            ? const Mira(pose: MiraPose.waving, size: 112)
            : null,
        title: filtered
            ? strings.noMatchesFound
            : page == 0
            ? strings.shelfEmpty
            : strings.shelfCategoryEmpty,
        message: filtered ? strings.shelfFilterHint : strings.shelfBrowseHint,
        action: filtered
            ? FilledButton.icon(
                onPressed: searching ? _closeSearch : showFilters,
                icon: const Icon(Icons.filter_list_rounded),
                label: Text(
                  searching ? strings.shelfCloseSearch : strings.filter,
                ),
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  FilledButton.icon(
                    onPressed: widget.onSources,
                    icon: const Icon(Icons.explore_rounded, size: 20),
                    label: Text(strings.shelfBrowseSources),
                  ),
                  if (widget.library is BookOrganizer &&
                      pages.snapshot.libraryCount > 0)
                    TextButton.icon(
                      onPressed: () => _archive(true),
                      icon: const Icon(Icons.archive_outlined),
                      label: Text(strings.organizeArchive),
                    ),
                  const SizedBox(height: 4),
                  TextButton.icon(
                    onPressed: widget.onImport,
                    icon: const Icon(Icons.folder_open_rounded, size: 20),
                    label: Text(strings.importFile),
                  ),
                ],
              ),
      );
      return _mixMedia(pages)
          ? _mediaPanel(LibraryMode.universal, emptyBooks: empty)
          : empty;
    }
    // Saving another tab's rules must not invalidate this tab's scroll
    // position or put the entire category preference table in every key.
    final active = _archiveOpen ? view.archive : view;
    final mode = _mode;
    final style = mode == null
        ? null
        : widget.settings.libraryModes.style(mode);
    final layout = style?.layout ?? widget.settings.layout;
    final ratio = mode == null ? null : style?.ratioFor(mode);
    final orientation = MediaQuery.orientationOf(context);
    final columns =
        style?.columnsFor(widget.settings, orientation) ??
        widget.settings.columnsFor(orientation);
    Key viewportKey() {
      if (searching) {
        return _incognito
            ? const ValueKey('private-search')
            : const PageStorageKey('shelf-search');
      }
      final identity = (
        _archiveOpen ? 'archive' : 'library',
        page,
        active.order,
        active.ascending,
        // Only the effective rules affect this list's rows.
        active.filters.isEmpty
            ? ''
            : ShelfRule.values.map((rule) => active.filters[rule]).join(','),
        page == 0 && active.show(ShelfDisplay.hideCategorized),
        mode == null ? layout : (mode, layout, ratio),
      );
      // Private scrolling must not read or overwrite the regular offset.
      return _incognito ? ValueKey(identity) : PageStorageKey(identity);
    }

    final list = RefreshIndicator(
      onRefresh: widget.onRefresh,
      notificationPredicate: (n) => !selection.active && !busy && n.depth == 0,
      child: BookViewport(
        controller: searching ? _searchScroll : null,
        key: viewportKey(),
        layout: layout,
        columns: columns,
        coverRatio: ratio,
        header: mode == null || style == null
            ? null
            : _header(pages, mode, style),
        itemCount: pages.snapshot.ids.length,
        canDeferBuild: (i) => pages.at(i)?.hasCover == false,
        itemBuilder: (context, i, layout) {
          Widget buildTile(Book b) => ShelfTile(
            key: ValueKey(b.id),
            book: b,
            library: widget.library,
            layout: layout,
            style: style,
            coverRatio: ratio,
            sourceName: style?.source == true ? _sourceName(b) : null,
            view: view,
            selecting: selection.active,
            selected: selection.contains(b.id),
            open: () {
              if (!identical(pages, _pages)) return;
              if (selection.active) {
                _toggle(b, pages);
              } else if (!busy) {
                widget.open(b, null);
              }
            },
            resume: () {
              if (!busy && !selection.active && identical(pages, _pages)) {
                widget.open(b, b.chapter);
              }
            },
            onLongPress: () => _toggle(b, pages),
          );
          Widget tile(Book b) {
            if (!selection.active) return buildTile(b);
            final initial = selection.contains(b.id);
            return ListenableBuilder(
              key: ValueKey(b.id),
              listenable: _selectionEdits,
              child: buildTile(b),
              builder: (_, child) =>
                  initial == selection.contains(b.id) ? child! : buildTile(b),
            );
          }

          final book = pages.at(i);
          if (book != null) return tile(book);
          final placeholder = SizedBox(
            height: 96,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerLow,
                borderRadius: Space.book,
              ),
            ),
          );
          if (pages is! ShelfPages) return placeholder;
          return ValueListenableBuilder<List<Book>?>(
            key: ValueKey(pages.snapshot.ids[i]),
            valueListenable: pages.pendingPage(i),
            child: placeholder,
            builder: (_, ready, waiting) =>
                ready == null ? waiting! : tile(ready[i % ShelfPages.size]),
          );
        },
      ),
    );
    if (!searching) return list;
    // Replace the one bucket rather than adding a key for every desktop
    // resize. An old read-only preview cannot seed the next query's offset.
    final geometry = (
      mode,
      layout,
      ratio,
      columns,
      MediaQuery.sizeOf(context).width,
      MediaQuery.textScalerOf(context).scale(14),
      _security?.coverSession,
      widget.settings.incognito,
      identical(pages, _pages),
    );
    if (_searchGeometry != geometry) {
      _searchGeometry = geometry;
      _searchPosition = PageStorageBucket();
    }
    return PageStorage(
      key: ValueKey(_shownSearch),
      bucket: _searchPosition,
      child: list,
    );
  }
}
