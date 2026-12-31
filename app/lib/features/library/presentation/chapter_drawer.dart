import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/rendering.dart' show RenderAbstractViewport, RenderBox;
import 'package:flutter/services.dart'
    show HardwareKeyboard, KeyDownEvent, KeyEvent, LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_list.dart';
import '../../../design/motion.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../shared/domain/numbers.dart' show positiveInteger;
import '../../security/security_controller.dart'
    show SecurityController, SecurityScope;
import '../domain/library.dart';
import 'chapter_actions/chapter_view.dart';

part 'chapter_drawer_pages.dart';

enum _DrawerFilter {
  all,
  unread,
  bookmarked;

  String label(AppStrings s, {bool offline = false}) => switch (this) {
    _DrawerFilter.all => offline ? s.readingFlowAvailableOffline : s.all,
    _DrawerFilter.unread => offline ? s.readingFlowUnreadOffline : s.unread,
    _DrawerFilter.bookmarked =>
      offline ? s.readingFlowBookmarkedOffline : s.bookmarked,
  };
}

/// Both reading modes use the original chapter ordinal, even in search results.
class ChapterDrawer extends StatefulWidget {
  const ChapterDrawer({
    super.key,
    required this.chapters,
    required this.current,
    required this.onSelect,
    this.marks,
    this.canOpen,
    this.canOpenLoaded,
    this.window,
    this.loadAll,
    this.onSelectLoaded,
  });

  final List<ChapterInfo> chapters;
  final int current;
  final List<bool>? marks;
  final bool Function(int)? canOpen;

  /// Additional restriction for a loaded window heading, in source order.
  final bool Function(int index, ChapterInfo heading)? canOpenLoaded;
  final ValueChanged<int>? onSelect;
  final ChapterHeadingWindow? window;
  final Future<bool> Function()? loadAll;
  final void Function(int, ChapterInfo)? onSelectLoaded;

  @override
  State<ChapterDrawer> createState() => _ChapterDrawerState();
}

class _ChapterDrawerState extends State<ChapterDrawer>
    with WidgetsBindingObserver {
  final _scroll = ScrollController(keepScrollOffset: false);
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  final _number = TextEditingController();
  final _numberFocus = FocusNode();
  bool _jumping = false, _invalidNumber = false, _clearedForJump = false;
  bool _unavailableNumber = false;
  int? _jumpTarget;
  (SecurityController?, int?)? _session;
  final _rowFocus = FocusNode();
  final _listFocus = FocusNode();

  Timer? _filterDelay;
  Timer? _marksDelay;
  ChapterSearch? _pending;
  ChapterSearch? _completed;
  List<int>? _prepared;
  List<int>? _matches;
  bool _searching = false;
  bool _reverse = false;
  bool _locateAfterSearch = false;
  bool _focusAfterSearch = false;
  bool _selecting = false;
  _DrawerFilter _filter = _DrawerFilter.all;
  bool _offlineOnly = false;
  bool get _filtered => _offlineOnly || _filter != _DrawerFilter.all;
  bool _currentMark = false;
  int _request = 0;
  _DrawerPages? _pages;
  bool _scanningWindow = false;
  bool _loadingAll = false;
  bool _loadFailed = false;
  bool _visible = false;

  int get _total => widget.window?.total ?? widget.chapters.length;

  bool get _open =>
      mounted &&
      _visible &&
      !_selecting &&
      _session?.$1?.sealed != true &&
      _session?.$1?.coverSession == _session?.$2 &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
      Scaffold.of(context).isDrawerOpen;

  void _attachWindow() {
    final old = _pages;
    if (old != null) {
      old.hits = null;
      _scroll.removeListener(old.schedule);
    }
    _pages = null;
    _loadingAll = _loadFailed = false;
    final window = widget.window;
    if (window == null) return;
    final pages = _DrawerPages(window, this);
    _pages = pages;
    _scroll.addListener(pages.schedule);
  }

  void _pageChanged() {
    setState(() {
      if (_listFocus.hasPrimaryFocus && _focusOnReveal) _revealPending = true;
    });
  }

  ChapterInfo? _heading(int i) =>
      _pages == null ? widget.chapters[i] : _pages!.at(i);

  bool _canOpen(int index, ChapterInfo heading) =>
      widget.canOpen?.call(index) != false &&
      (_pages == null || widget.canOpenLoaded?.call(index, heading) != false);

  bool _marked(int i) {
    if (_pages != null) return _pages!.at(i)?.bookmarked == true;
    final marks = widget.marks;
    return marks != null && i < marks.length
        ? marks[i]
        : widget.chapters[i].bookmarked;
  }

  bool _bookmarkAt(int index) => index >= 0 && index < _total && _marked(index);

  bool _matchesFilter(int i) => switch (_filter) {
    _DrawerFilter.all => true,
    _DrawerFilter.unread => _heading(i)?.wasRead == false,
    _DrawerFilter.bookmarked => _marked(i),
  };

  bool _included(int i) =>
      (!_offlineOnly || _heading(i)?.available == true) && _matchesFilter(i);

  // Anchor in source order within the current results. A null anchor starts
  // at the first displayed result, including when the order is reversed.
  int? _anchor;
  GlobalKey _target = GlobalKey();
  bool _forceAnchor = false;
  bool _revealPending = true;
  bool _focusOnReveal = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    FocusManager.instance.addEarlyKeyEventHandler(_escape);
    _attachWindow();
    _anchor = widget.current;
    _currentMark = _bookmarkAt(widget.current);
  }

  void _retireJump() {
    _jumping = false;
    if (_jumpTarget != null) {
      _locateAfterSearch = _focusAfterSearch = _focusOnReveal = false;
      _jumpTarget = null;
    }
  }

  void _pauseSearch() {
    _request++;
    _filterDelay?.cancel();
    _marksDelay?.cancel();
    _marksDelay = null;
    // Local scans also yield between frames. Keep finished local results
    // and their anchor, but retire a window's reviewed rows on cover.
    if (_pages == null) return;
    _pending ??= _completed;
    _forgetResults();
  }

  void _resumeSearch() {
    if (!_open) return;
    final pending = _pending;
    if (pending != null && _filterDelay?.isActive != true) {
      unawaited(_scan(pending));
    } else if (pending == null && _pages != null) {
      _pages!.schedule();
      WidgetsBinding.instance.ensureVisualUpdate();
    }
    if (_pages == null &&
        _filter == _DrawerFilter.bookmarked &&
        widget.marks != null &&
        _marksDelay == null) {
      _marksDelay = Timer(ChapterSearch.delay, _refreshMarks);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final gate = SecurityScope.maybeOf(context);
    final session = (gate, gate?.coverSession);
    final visible =
        TickerMode.valuesOf(context).enabled &&
        ModalRoute.isCurrentOf(context) != false &&
        gate?.sealed != true;
    final changed = session != _session;
    if (!visible || changed) {
      _retireJump();
      if (_visible) _pauseSearch();
    }
    _session = session;
    if (visible &&
        (!_visible || changed) &&
        (_pending != null || _pages != null || _filtered)) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _resumeSearch());
    }
    _visible = visible;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.detached) {
      if (_pages != null ||
          _jumping ||
          _jumpTarget != null ||
          _pending != null ||
          _marksDelay != null) {
        setState(() {
          _retireJump();
          _pauseSearch();
        });
      }
    } else if (state == AppLifecycleState.resumed) {
      _resumeSearch();
    }
  }

  @override
  void didUpdateWidget(ChapterDrawer old) {
    super.didUpdateWidget(old);
    final replaced = !identical(old.window, widget.window);
    final previous = old.window;
    final promoted =
        previous != null &&
        widget.window == null &&
        _pending != null &&
        _loadingAll &&
        previous.total == widget.chapters.length &&
        previous.first.rows.isNotEmpty &&
        widget.chapters.isNotEmpty &&
        previous.first.rows.first == widget.chapters.first;
    if (!promoted && (replaced || !identical(old.chapters, widget.chapters))) {
      _retireJump();
    }
    if (replaced) _attachWindow();
    // The reader can toggle the current mark in place. A catalog refresh
    // instead supplies a new marks list. The speech drawer has no override.
    final changed =
        _pages == null &&
        _filter == _DrawerFilter.bookmarked &&
        (!identical(old.marks, widget.marks) ||
            _bookmarkAt(old.current) != _currentMark &&
                (!_offlineOnly ||
                    old.current >= 0 &&
                        old.current < widget.chapters.length &&
                        widget.chapters[old.current].available));
    _currentMark = _bookmarkAt(widget.current);
    if (replaced || !identical(old.chapters, widget.chapters) || changed) {
      _forgetResults();
      _applyQuery(keepIntent: promoted);
    } else if (_pages == null &&
        _filter == _DrawerFilter.bookmarked &&
        widget.marks != null) {
      // Other entries can also change in the same list. Coalesce parent
      // updates without losing the current scroll anchor on an unchanged set.
      _marksDelay?.cancel();
      _marksDelay = Timer(ChapterSearch.delay, _refreshMarks);
    } else if (old.current != widget.current &&
        _matches == null &&
        _pending == null) {
      _jumpTarget = null;
      _positionAt(widget.current);
    }
  }

  Future<void> _refreshMarks() async {
    final request = _marksDelay;
    final order = _prepared;
    if (!_open || _filter != _DrawerFilter.bookmarked) return;
    if (order == null) {
      final query = _completed;
      if (_pending != null || query == null || query.pattern != null) return;
      final number = query.number;
      if (number != null &&
          number > 0 &&
          number <= _total &&
          _included(number - 1) != (_matches?.isNotEmpty == true)) {
        setState(() => _applyQuery());
      }
      return;
    }
    var match = 0;
    for (var i = 0; i < widget.chapters.length; i++) {
      if (i > 0 && (i & 4095) == 0) {
        await WidgetsBinding.instance.endOfFrame;
        if (!_open || request != _marksDelay || !identical(order, _prepared)) {
          return;
        }
      }
      final included = match < order.length && order[match] == i;
      if (_included(i) != included) {
        setState(() {
          _forgetResults();
          _applyQuery();
        });
        return;
      }
      if (included) match++;
    }
  }

  void _positionAt(int? index, {bool focus = false}) {
    _anchor = index;
    // Replace just the lazy viewport. Its old offset, ballistic scroll and
    // pending reveal must not carry across a change of order or chapter.
    _target = GlobalKey();
    _forceAnchor = false;
    _revealPending = true;
    _focusOnReveal = focus;
  }

  void _forgetResults() {
    _marksDelay?.cancel();
    _marksDelay = null;
    _completed = null;
    _prepared = null;
    _matches = null;
    _pages?.hits = null;
  }

  void _applyQuery({bool keepIntent = false}) {
    _request++;
    _filterDelay?.cancel();
    if (!keepIntent) {
      _locateAfterSearch = _focusAfterSearch = false;
      _jumpTarget = null;
    }
    _pending = null;
    if (_pages != null) {
      _loadFailed = false;
      _forgetResults();
    }
    final query =
        _completed?.refine(_search.text) ?? ChapterSearch(_search.text);
    final rows = widget.chapters;
    // Only #N is an exact ordinal. A bare number also searches titles.
    final exact = query.term.startsWith('#') && query.number != null;
    if (query.term.isEmpty && !_filtered) {
      _forgetResults();
      _positionAt(_jumpTarget ?? widget.current, focus: _jumpTarget != null);
    } else if (_pages != null || (_prepared == null && _filtered && !exact)) {
      _pending = query;
      _filterDelay = Timer(
        query.term.isEmpty ? Duration.zero : ChapterSearch.delay,
        () => _scan(query),
      );
    } else if (identical(query, _completed) ||
        exact ||
        !ChapterSearch.defer(_prepared?.length ?? rows.length, query.term)) {
      // Reverting a pending edit can reuse the last complete result directly.
      if (exact && _filtered) {
        final target = query.number! - 1;
        _prepared = null;
        _matches = [
          if (target >= 0 && target < rows.length && _included(target)) target,
        ];
      } else {
        final order = _prepared ??= const ChapterView().prepare(rows);
        _matches = query.results(rows, order);
      }
      _completed = query;
      if (_locateAfterSearch) {
        _locateChapter();
      } else {
        _positionAt(null, focus: _focusAfterSearch);
      }
    } else {
      _pending = query;
      _filterDelay = Timer(ChapterSearch.delay, () => _scan(query));
    }
  }

  void _searchChanged(String _) {
    if (!_loadFailed && (_pending ?? _completed)?.term == _search.text.trim()) {
      return;
    }
    final wasPending = _pending != null;
    final wasFailed = _loadFailed;
    _applyQuery();
    if (!wasPending || _pending == null || wasFailed) setState(() {});
  }

  Future<void> _scanWindow(_DrawerPages pages, ChapterSearch query) async {
    if (_scanningWindow ||
        _loadingAll ||
        _loadFailed ||
        pages.stale ||
        !_open) {
      return;
    }
    final request = _request;
    int? destination;
    bool current() =>
        _open &&
        identical(pages, _pages) &&
        !pages.stale &&
        request == _request &&
        identical(query, _pending) &&
        (destination == null ||
            destination == _jumpTarget && _locateAfterSearch);
    _scanningWindow = true;
    var promoted = false;
    try {
      // An unfiltered numbered jump needs just the destination page, never
      // a search for every heading or promotion to the full catalog.
      if (query.term.isEmpty && !_filtered) {
        final target = _jumpTarget;
        if (_locateAfterSearch && target != null && pages.at(target) == null) {
          destination = target;
          await pages.loadPage(target, current);
        }
        if (current()) {
          setState(() {
            _pending = null;
            if (_locateAfterSearch) _locateChapter();
          });
        }
        return;
      }
      final number = query.number;
      // Reuse a completed search when a jump needs one extra destination page.
      final hits =
          pages.hits ??
          await pages.window.matches(
            term: query.pattern == null ? '' : query.term,
            ordinal: number == null ? null : math.min(number - 1, _total),
            unreadOnly: _filter == _DrawerFilter.unread,
            bookmarkedOnly: _filter == _DrawerFilter.bookmarked,
            offlineOnly: _offlineOnly,
            current: current,
          );
      if (!current()) return;
      if (hits == null) {
        // Only a missing operation or an oversized result needs all headings.
        _loadingAll = true;
        promoted = await widget.loadAll?.call() == true;
        if (!promoted && current()) setState(() => _loadFailed = true);
        return;
      }
      if (hits.length > ChapterHeadingWindow.pageSize ||
          hits.keys.any((i) => i < 0 || i >= _total)) {
        throw ChapterFlagsIssue.stale;
      }
      pages.hits = hits;
      final target = _jumpTarget;
      if (_locateAfterSearch && target != null && pages.at(target) == null) {
        destination = target;
        await pages.loadPage(target, current);
        if (!current()) return;
      }
      _finishScan(query, hits.keys.toList(growable: false));
    } catch (issue) {
      if (current()) {
        setState(() {
          if (issue == ChapterFlagsIssue.stale) {
            pages.stale = true;
            _forgetResults();
          } else {
            _loadFailed = true;
          }
        });
      }
    } finally {
      _scanningWindow = false;
      if (!promoted && identical(pages, _pages)) _loadingAll = false;
      // A newer debounce may have elapsed during the previous engine call.
      // Only the most recent request survives, even across a window change.
      final next = _pending;
      if (mounted &&
          _pages != null &&
          next != null &&
          _filterDelay?.isActive != true &&
          !_loadingAll &&
          !_loadFailed &&
          _pages?.stale != true &&
          _open) {
        unawaited(_scan(next));
      }
    }
  }

  Future<void> _scan(ChapterSearch query) async {
    if (!_open || !identical(query, _pending)) return;
    final pages = _pages;
    if (pages != null) return _scanWindow(pages, query);
    final rows = widget.chapters;
    final request = _request;
    bool current() =>
        _open &&
        request == _request &&
        identical(query, _pending) &&
        identical(rows, widget.chapters);
    if (_prepared == null && _filtered) {
      // Prepare only matching ordinals once, never a copy of the chapters.
      // Edits can then refine titles over this same order. Reverse stays O(1).
      final indices = <int>[];
      final clock = Stopwatch()..start();
      var start = 0;
      for (var i = 0; i < rows.length; i++) {
        if (_included(i)) indices.add(i);
        if ((i & 63) != 63 ||
            (i - start < 4095 && clock.elapsedMicroseconds < 2000)) {
          continue;
        }
        await WidgetsBinding.instance.endOfFrame;
        if (!current()) return;
        start = i + 1;
        clock.reset();
      }
      _prepared = indices;
      if (_marksDelay != null && !_marksDelay!.isActive) {
        _marksDelay = Timer(ChapterSearch.delay, _refreshMarks);
      }
    }
    final order = _prepared ??= const ChapterView().prepare(rows);
    final hits = query.term.isEmpty
        ? order
        : await query.scan(
            rows,
            order,
            current: current,
            yieldFrame: () => WidgetsBinding.instance.endOfFrame,
          );
    if (hits == null || !current()) return;
    _finishScan(query, hits);
  }

  void _finishScan(ChapterSearch query, List<int> hits) {
    setState(() {
      _pending = null;
      _completed = query;
      _matches = hits;
      if (_locateAfterSearch) {
        _locateChapter();
      } else {
        _positionAt(null, focus: _focusAfterSearch);
      }
    });
  }

  void _retryWindowScan() {
    final pending = _pending;
    if (pending == null ||
        !_loadFailed ||
        _pages?.stale != false ||
        _scanningWindow ||
        _loadingAll ||
        !_open) {
      return;
    }
    setState(() => _loadFailed = false);
    unawaited(_scan(pending));
  }

  void _chooseFilter(
    _DrawerFilter filter, {
    bool? offline,
    bool reset = false,
  }) {
    final offlineOnly = !reset && (offline ?? _offlineOnly);
    if (!mounted ||
        (!reset && _filter == filter && _offlineOnly == offlineOnly)) {
      return;
    }
    _searchFocus.unfocus();
    setState(() {
      _jumping = false;
      if (reset) _search.clear();
      _filter = filter;
      _offlineOnly = offlineOnly;
      _forgetResults();
      _applyQuery();
      _focusAfterSearch = _focusOnReveal = true;
    });
  }

  bool get _canJump =>
      _open && _total > 0 && _pages?.stale != true && !_loadFailed;

  void _showJump() {
    if (!_canJump) return;
    if (!_jumping) {
      _number.clear();
      setState(() {
        if (_pending != null) {
          _locateAfterSearch = _focusAfterSearch = false;
          _jumpTarget = null;
        }
        _invalidNumber = _unavailableNumber = false;
        _jumping = true;
      });
    }
    _numberFocus.requestFocus();
  }

  void _cancelJump() {
    setState(() => _jumping = false);
    if (_searching) {
      _searchFocus.requestFocus();
    } else {
      _listFocus.requestFocus();
    }
  }

  void _jump() {
    if (!_jumping || !_canJump || !_number.value.composing.isCollapsed) return;
    final number = positiveInteger(_number.text);
    if (number == null || number > _total) {
      setState(() {
        _unavailableNumber = false;
        _invalidNumber = true;
      });
      _numberFocus.requestFocus();
      _number.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _number.text.length,
      );
      return;
    }
    _submit(locate: true, chapter: number - 1);
  }

  void _showSearch() {
    if (!_searching || _jumping) {
      setState(() {
        _jumping = false;
        _searching = true;
      });
    }
    _searchFocus.requestFocus();
  }

  static const _escapeKey = SingleActivator(LogicalKeyboardKey.escape);

  // The open drawer owns Escape while focus moves between an editor and
  // the revealed row. Leave dialogs, covered routes and IME input alone.
  KeyEventResult _escape(KeyEvent event) {
    if (!_escapeKey.accepts(event, HardwareKeyboard.instance) ||
        !_open ||
        ModalRoute.of(context)?.isCurrent == false) {
      return KeyEventResult.ignored;
    }
    if ((_jumping || _searching) &&
        !(_jumping ? _number : _search).value.composing.isCollapsed) {
      return KeyEventResult.skipRemainingHandlers;
    }
    // A held key must not also clear a filter or close the drawer.
    if (event is! KeyDownEvent) return KeyEventResult.handled;
    if (_jumping) {
      _cancelJump();
    } else if (_searching) {
      _clearSearch(close: true);
    } else if (_filtered) {
      _chooseFilter(_DrawerFilter.all, reset: true);
    } else {
      Scaffold.of(context).closeDrawer();
    }
    return KeyEventResult.handled;
  }

  void _clearSearch({bool close = false}) {
    _search.clear();
    setState(() {
      _searching = !close;
      _applyQuery();
      _focusAfterSearch = _focusOnReveal = close;
    });
    if (!close) _searchFocus.requestFocus();
  }

  void _submit({bool locate = false, int? chapter}) {
    if (_jumping) {
      _numberFocus.unfocus();
      setState(() => _jumping = false);
    }
    _searchFocus.unfocus();
    _jumpTarget = chapter;
    _clearedForJump = false;
    final pending = _pending;
    if (pending != null) {
      _locateAfterSearch = locate;
      _focusAfterSearch = true;
      if (chapter == null && _filterDelay?.isActive == true) {
        _filterDelay!.cancel();
        unawaited(_scan(pending));
      }
      return;
    }
    setState(() {
      if (locate || _matches == null) {
        _locateChapter();
      } else {
        _positionAt(null, focus: true);
      }
    });
  }

  void _locateChapter() {
    final index = _jumpTarget ?? widget.current;
    if (index < 0 || index >= _total || (_jumpTarget != null && !_canJump)) {
      return;
    }
    if (_jumpTarget != null && _pages != null && widget.canOpenLoaded != null) {
      final heading = _heading(index);
      if (heading == null) {
        final query = _completed ?? ChapterSearch('');
        _pending = query;
        _locateAfterSearch = _focusAfterSearch = true;
        unawaited(_scan(query));
        return;
      }
      if (!_canOpen(index, heading)) {
        // Check before changing the anchor or clearing any search filters.
        _jumpTarget = null;
        _locateAfterSearch = _focusAfterSearch = false;
        _jumping = _unavailableNumber = true;
        _numberFocus.requestFocus();
        return;
      }
    }
    final matches = _matches;
    if (matches != null) {
      // Hits stay in source order. Reversing only changes the display mapping.
      // Locate a late chapter without walking every previous search hit.
      var first = 0;
      var end = matches.length;
      while (first < end) {
        final middle = (first + end) ~/ 2;
        if (matches[middle] < index) {
          first = middle + 1;
        } else {
          end = middle;
        }
      }
      if (first < matches.length &&
          matches[first] == index &&
          _included(index)) {
        _positionAt(first, focus: true);
        return;
      }
      if (_jumpTarget != null) {
        // Check just the requested row. A combined filter can hide it for
        // one reason while its title and other constraints still match.
        final query = _completed!;
        final row = _heading(index);
        if (row == null) {
          _pending = query;
          _locateAfterSearch = _focusAfterSearch = true;
          unawaited(_scan(query));
          return;
        }
        final clearSearch =
            query.term.isNotEmpty &&
            query.number != index + 1 &&
            query.pattern?.hasMatch(row.title) != true;
        final clearFilter = !_matchesFilter(index);
        final clearOffline = _offlineOnly && !row.available;
        _clearedForJump = clearSearch || clearFilter || clearOffline;
        if (_pages != null && !_clearedForJump) {
          // A reviewed result and destination page must describe the same row.
          _pages!.stale = true;
          _forgetResults();
          return;
        }
        if (clearSearch) _search.clear();
        if (clearFilter) _filter = _DrawerFilter.all;
        if (clearOffline) _offlineOnly = false;
        _forgetResults();
        _locateAfterSearch = _focusAfterSearch = true;
        _applyQuery(keepIntent: true);
        return;
      }
      _search.clear();
      _filter = _DrawerFilter.all;
      _offlineOnly = false;
      _forgetResults();
    }
    _positionAt(index, focus: true);
  }

  void _select(int index, GlobalKey view, ChapterInfo shown) {
    if (!_open || _pending != null || view != _target) return;
    final select = widget.onSelect;
    final loaded = widget.onSelectLoaded;
    final pages = _pages;
    if (pages != null) {
      if (loaded == null || !pages._active || pages.at(index) != shown) return;
    } else if (select == null) {
      return;
    }
    if (!_included(index) || !_canOpen(index, shown)) return;
    final scaffold = Scaffold.of(context);
    _selecting = true;
    scaffold.closeDrawer();
    if (pages == null) {
      select!(index);
    } else {
      loaded!(index, shown);
    }
  }

  void _reveal(GlobalKey view) {
    if (!_open || view != _target || _scroll.positions.length != 1) return;
    final position = _scroll.position;
    if (position.pixels != 0 || !position.hasContentDimensions) return;
    final target = view.currentContext?.findRenderObject();
    if (target == null) {
      // Wrapped titles can put an early chapter outside the build window.
      // Anchor directly there instead of measuring all preceding titles.
      if (!_forceAnchor && position.maxScrollExtent > 0) {
        setState(() {
          _forceAnchor = true;
          _revealPending = true;
        });
      }
      return;
    }
    if (_focusOnReveal &&
        !_jumping &&
        !_searchFocus.hasFocus &&
        (_jumpTarget == null || _canJump)) {
      final focusRow = _rowFocus.context != null && _rowFocus.canRequestFocus;
      (focusRow ? _rowFocus : _listFocus).requestFocus();
    }
    if (target.attached &&
        (position.maxScrollExtent > 0 || position.minScrollExtent < 0)) {
      final tall =
          target is RenderBox &&
          target.hasSize &&
          target.size.height >= position.viewportDimension;
      unawaited(
        position.ensureVisible(
          target,
          alignmentPolicy: tall
              ? ScrollPositionAlignmentPolicy.explicit
              : ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        ),
      );
    }
  }

  Widget _list({
    required int count,
    required int anchor,
    required IndexedWidgetBuilder row,
  }) => LayoutBuilder(
    builder: (context, constraints) {
      final height = constraints.maxHeight;
      if (height <= 0) return const SizedBox.shrink();
      // Start early selections at the real top. Space.target is a minimum,
      // so anchoring at that estimate can clip a scaled or wrapped first row.
      // _reveal falls back to a direct anchor if the target wasn't built.
      final before = anchor * Space.target;
      final after = (count - anchor) * Space.target;
      final startAtTop =
          count * Space.target <= height || before <= height * .3;
      final useAnchor = anchor > 0 && (!startAtTop || _forceAnchor);
      final offset = math.max(
        height - after,
        math.min(height * .3, height - Space.target),
      );
      final fraction = startAtTop ? 0.0 : (offset / height).clamp(0.0, 1.0);
      final view = _target;
      if (_revealPending) {
        _revealPending = false;
        WidgetsBinding.instance.addPostFrameCallback((_) => _reveal(view));
      }
      return CallbackShortcuts(
        bindings: {
          for (final end in [false, true])
            SingleActivator(
              end ? LogicalKeyboardKey.end : LogicalKeyboardKey.home,
            ): () => setState(() {
              _positionAt(end == _reverse ? 0 : count - 1, focus: true);
            }),
        },
        child: Focus(
          focusNode: _listFocus,
          skipTraversal: true,
          child: ScrollConfiguration(
            behavior: ScrollConfiguration.of(context)
                .copyWith(scrollbars: false),
            child: Scrollbar(
              controller: _scroll,
              interactive: true,
              // Share one ink surface, clipped to the scrolling rows so
              // cached chapter highlights don't paint behind the toolbar.
              child: Material(
                type: MaterialType.transparency,
                clipBehavior: Clip.hardEdge,
                child: ChapterList(
                  key: ValueKey((view, _forceAnchor)),
                  controller: _scroll,
                  padding: EdgeInsets.zero,
                  count: count,
                  anchor: useAnchor ? anchor : null,
                  anchorPosition: fraction,
                  row: row,
                ),
              ),
            ),
          ),
        ),
      );
    },
  );

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    FocusManager.instance.removeEarlyKeyEventHandler(_escape);
    _pages?.hits = null;
    _pages = null;
    _filterDelay?.cancel();
    _marksDelay?.cancel();
    _numberFocus.dispose();
    _number.dispose();
    _searchFocus.dispose();
    _rowFocus.dispose();
    _listFocus.dispose();
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Widget _toolbar(BuildContext context, int count) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final filtered = _filtered;
    final status = _pending == null
        ? s.bookCount(count)
        : _loadFailed
        ? s.syncConfigChapterLoad
        : s.loading;
    final title = filtered
        ? _filter.label(s, offline: _offlineOnly)
        : _pending != null || _matches != null
        ? status
        : s.content;
    return SizedBox(
      height: kToolbarHeight,
      child: Row(
        children: [
          IconButton(
            tooltip: _jumping
                ? s.cancel
                : _searching
                ? s.closeSearch
                : s.searchChapters,
            icon: Icon(
              _jumping || _searching
                  ? Icons.close_rounded
                  : Icons.search_rounded,
            ),
            onPressed: _jumping
                ? _cancelJump
                : _searching
                ? () => _clearSearch(close: true)
                : _showSearch,
          ),
          Expanded(
            // A popup route covers the reader and retires its heading
            // window. Keep this menu on the drawer's own route instead.
            child: MenuAnchor(
              consumeOutsideTap: true,
              menuChildren: [
                if (_total > 0 && _pages?.stale != true && !_loadFailed) ...[
                  MenuItemButton(
                    leadingIcon: const Icon(Icons.format_list_numbered_rounded),
                    onPressed: _showJump,
                    child: Text(s.bookFlowJump),
                  ),
                  const Divider(height: 1),
                ],
                for (final option in _DrawerFilter.values)
                  MenuItemButton(
                    leadingIcon: Icon(
                      option == _filter
                          ? Icons.radio_button_checked_rounded
                          : Icons.radio_button_unchecked_rounded,
                    ),
                    onPressed: () => _chooseFilter(option),
                    child: Semantics(
                      selected: option == _filter,
                      child: Text(option.label(s)),
                    ),
                  ),
                const Divider(height: 1),
                CheckboxMenuButton(
                  value: _offlineOnly,
                  onChanged: (value) => _chooseFilter(_filter, offline: value),
                  child: Text(s.readingFlowAvailableOffline),
                ),
                if (filtered || _search.text.isNotEmpty)
                  MenuItemButton(
                    leadingIcon: const Icon(Icons.filter_alt_off_rounded),
                    onPressed: () =>
                        _chooseFilter(_DrawerFilter.all, reset: true),
                    child: Text(s.clearFilters),
                  ),
              ],
              builder: (context, menu, child) => Tooltip(
                message: s.readingFlowFilterChapters,
                child: InkWell(
                  onTap: () => menu.isOpen ? menu.close() : menu.open(),
                  child: child,
                ),
              ),
              child: Semantics(
                liveRegion: (_searching || filtered) && _pending == null,
                header: true,
                button: true,
                child: SizedBox(
                  height: kToolbarHeight,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Flexible(
                        flex: 3,
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      if (filtered) ...[
                        const SizedBox(width: Space.xs),
                        Flexible(
                          child: Text(
                            _pending == null ? s.formatNumber(count) : status,
                            semanticsLabel: status,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelMedium,
                          ),
                        ),
                      ],
                      Icon(
                        _offlineOnly
                            ? Icons.offline_pin_rounded
                            : filtered
                            ? Icons.filter_alt_rounded
                            : Icons.arrow_drop_down_rounded,
                        size: 20,
                        color: filtered ? theme.colorScheme.primary : null,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          IconButton(
            tooltip: s.bookJump,
            icon: const Icon(Icons.location_on_rounded),
            onPressed: widget.current >= 0 && widget.current < _total
                ? () => _submit(locate: true)
                : null,
          ),
          IconButton(
            tooltip: s.reverseChapterOrder,
            icon: const Icon(Icons.sort_rounded),
            selectedIcon: Transform.flip(
              flipY: true,
              child: Icon(Icons.sort_rounded, color: theme.colorScheme.primary),
            ),
            isSelected: _reverse,
            onPressed: () => setState(() {
              _reverse = !_reverse;
              _positionAt(_anchor);
            }),
          ),
        ],
      ),
    );
  }

  Widget _jumpField(BuildContext context) {
    final s = context.l10n;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.lg, 0, Space.lg, Space.sm),
      child: TextField(
        key: const Key('drawer-chapter-number'),
        controller: _number,
        focusNode: _numberFocus,
        autofillHints: null,
        keyboardType: TextInputType.number,
        textInputAction: TextInputAction.done,
        textDirection: TextDirection.ltr,
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        decoration: InputDecoration(
          isDense: true,
          labelText: s.bookFlowOriginalNumber,
          hintText: s.transferRange(_total),
          errorText: _unavailableNumber
              ? s.activityUnavailable
              : _invalidNumber
              ? s.providerOnlineInvalidTarget(s.formatNumber(_total))
              : null,
          errorMaxLines: 4,
          suffixIcon: IconButton(
            tooltip: s.bookFlowJump,
            icon: const Icon(Icons.check_rounded),
            onPressed: _jump,
          ),
        ),
        onChanged: (_) {
          if (_invalidNumber || _unavailableNumber) {
            setState(() => _invalidNumber = _unavailableNumber = false);
          }
        },
        onEditingComplete: _jump,
      ),
    );
  }

  Widget _searchField(BuildContext context) {
    final s = context.l10n;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.lg, 0, Space.lg, Space.sm),
      child: TextField(
        controller: _search,
        focusNode: _searchFocus,
        // Closing the drawer editor must also retire its web textbox.
        autofillHints: null,
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          labelText: s.searchChapters,
          hintText: s.chapterSearchHint,
          hintMaxLines: 2,
          isDense: true,
          suffixIcon: ValueListenableBuilder<TextEditingValue>(
            valueListenable: _search,
            builder: (_, value, _) => value.text.isEmpty
                ? const SizedBox.shrink()
                : IconButton(
                    tooltip: s.clearSearch,
                    icon: const Icon(Icons.clear_rounded),
                    onPressed: () => _clearSearch(),
                  ),
          ),
        ),
        onChanged: _searchChanged,
        onSubmitted: (_) => _submit(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final contrast =
        MediaQuery.highContrastOf(context) ||
        colors.surface == colors.surfaceContainerHighest;
    final accent = contrast ? colors.onSurface : colors.primary;
    final ordinary = theme.textTheme.bodyLarge?.copyWith(
      color: colors.onSurface,
      height: 1.5,
      fontWeight: FontWeight.normal,
    );
    final currentStyle = ordinary?.copyWith(
      color: accent,
      fontWeight: FontWeight.w600,
    );
    final readStyle = contrast
        ? ordinary
        : ordinary?.copyWith(color: colors.onSurfaceVariant);
    final selectedFill = accent.withValues(alpha: .06);
    final readFill = accent.withValues(alpha: .085);
    final offline = SizedBox.square(
      dimension: 24,
      child: DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: accent.withValues(alpha: .22),
        ),
        child: Icon(
          Icons.check_circle_rounded,
          color: accent,
          size: 16,
          semanticLabel: s.offline,
        ),
      ),
    );
    final rows = widget.chapters;
    final view = _target;
    final pages = _pages;
    final matches = _matches;
    final reverse = _reverse;
    // Keep the existing viewport mounted while checking a numbered target.
    // Pending rows remain inert until the destination has been reviewed.
    final checkingJump =
        pages != null &&
        widget.canOpenLoaded != null &&
        _pending != null &&
        !_loadFailed &&
        (matches != null || !_filtered && _pending!.term.isEmpty);
    final waitingForResults = _pending != null && !checkingJump;
    final count = pages != null && waitingForResults
        ? 0
        : matches?.length ?? (waitingForResults && _filtered ? 0 : _total);
    int position(int i) => reverse ? count - 1 - i : i;
    final target = _anchor;
    final anchor = target == null || target < 0 || target >= count
        ? 0
        : position(target);

    Widget row(BuildContext context, int pos) {
      final mapped = position(pos);
      final i = matches?[mapped] ?? mapped;
      final chapter = pages == null ? rows[i] : pages.at(i);
      final active = i == widget.current;
      final revealed = i == _jumpTarget && _pending == null;
      if (chapter == null) {
        final waiting = pages!;
        final failed = waiting.failed(i);
        return Builder(
          key: ValueKey(i),
          builder: (context) {
            if (!failed) waiting.watch(context, i);
            return ListTile(
              key: pos == anchor ? view : null,
              selected: active,
              minTileHeight: Space.target,
              minVerticalPadding: Space.md,
              contentPadding: const EdgeInsets.symmetric(horizontal: Space.lg),
              title: Text(
                s.bookOrdinal(s.formatNumber(i + 1)),
                style: active ? currentStyle : readStyle,
              ),
              trailing: failed
                  ? IconButton(
                      tooltip: s.retry,
                      onPressed: () => waiting.retry(i),
                      icon: const Icon(Icons.refresh_rounded),
                    )
                  : Icon(Icons.more_horiz_rounded, semanticLabel: s.loading),
              subtitle: failed ? Text(s.syncConfigChapterLoad) : null,
            );
          },
        );
      }
      final marked = pages == null ? _marked(i) : chapter.bookmarked;
      final enabled =
          (pages == null
              ? widget.onSelect != null
              : widget.onSelectLoaded != null) &&
          !checkingJump &&
          _canOpen(i, chapter);
      final muted = chapter.wasRead || !enabled;
      return KeyedSubtree(
        key: ValueKey(i),
        child: ListTile(
          key: pos == anchor ? view : null,
          selectedTileColor: selectedFill,
          tileColor: revealed
              ? colors.secondaryContainer.withValues(alpha: .5)
              : chapter.wasRead
              ? readFill
              : Colors.transparent,
          focusNode: pos == anchor ? _rowFocus : null,
          contentPadding: const EdgeInsets.symmetric(horizontal: Space.lg),
          minTileHeight: Space.target,
          minVerticalPadding: Space.md,
          minLeadingWidth: 0,
          horizontalTitleGap: Space.md,
          selected: active,
          enabled: enabled,
          leading:
              (revealed || _searching || _filtered) && chapter.title.isNotEmpty
              ? ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: Space.target),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(s.formatNumber(i + 1)),
                  ),
                )
              : null,
          title: Text(
            chapter.title.isEmpty
                ? s.bookOrdinal(s.formatNumber(i + 1))
                : chapter.title,
            style: active
                ? currentStyle
                : muted
                ? readStyle
                : ordinary,
          ),
          subtitle: revealed && _clearedForJump
              ? Semantics(
                  liveRegion: true,
                  child: Text(s.readingFlowChapterFiltersCleared),
                )
              : null,
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (marked)
                Icon(
                  Icons.bookmark_rounded,
                  size: 18,
                  color: accent,
                  semanticLabel: s.bookmarked,
                ),
              if (chapter.available)
                offline
              else
                Icon(
                  Icons.cloud_outlined,
                  size: 20,
                  semanticLabel: s.activityUnavailable,
                ),
            ],
          ),
          onTap: enabled ? () => _select(i, view, chapter) : null,
        ),
      );
    }

    return Drawer(
      width: (MediaQuery.sizeOf(context).width * .825).clamp(0.0, 420.0),
      shape: const RoundedRectangleBorder(),
      backgroundColor:
          DrawerTheme.of(context).backgroundColor ?? colors.surface,
      semanticLabel: s.content,
      child: SafeArea(
        child: CallbackShortcuts(
          bindings: {
            const SingleActivator(
              LogicalKeyboardKey.keyG,
              control: true,
              includeRepeats: false,
            ): _showJump,
            const SingleActivator(
              LogicalKeyboardKey.keyG,
              meta: true,
              includeRepeats: false,
            ): _showJump,
            const SingleActivator(LogicalKeyboardKey.keyF, control: true):
                _showSearch,
            const SingleActivator(LogicalKeyboardKey.keyF, meta: true):
                _showSearch,
            if (!_searching && !_jumping)
              const SingleActivator(LogicalKeyboardKey.slash): _showSearch,
          },
          child: Focus(
            autofocus: true,
            skipTraversal: true,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _toolbar(context, count),
                if (_jumping)
                  _jumpField(context)
                else if (_searching)
                  _searchField(context),
                const Divider(height: 1),
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.only(
                      bottom: _searching || _jumping
                          ? MediaQuery.viewInsetsOf(context).bottom
                          : 0,
                    ),
                    child: pages != null && (pages.stale || waitingForResults)
                        ? Center(
                            child: pages.stale || _loadFailed
                                ? SingleChildScrollView(
                                    padding: const EdgeInsets.all(Space.lg),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          pages.stale
                                              ? s.bookFlowDrawerChanged
                                              : s.syncConfigChapterLoad,
                                          textAlign: TextAlign.center,
                                        ),
                                        if (!pages.stale)
                                          TextButton(
                                            onPressed: _retryWindowScan,
                                            child: Text(s.retry),
                                          ),
                                      ],
                                    ),
                                  )
                                : const LoadingSpinner(),
                          )
                        : count == 0
                        ? Center(
                            child: SingleChildScrollView(
                              padding: const EdgeInsets.all(Space.sm),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Semantics(
                                    liveRegion: true,
                                    child: Text(
                                      _pending == null
                                          ? s.noMatchesFound
                                          : s.loading,
                                      textAlign: TextAlign.center,
                                    ),
                                  ),
                                  if (_pending == null &&
                                      (_filtered || _search.text.isNotEmpty))
                                    TextButton(
                                      onPressed: () => _chooseFilter(
                                        _DrawerFilter.all,
                                        reset: true,
                                      ),
                                      child: Text(s.clearFilters),
                                    ),
                                ],
                              ),
                            ),
                          )
                        : IgnorePointer(
                            ignoring: _pending != null,
                            child: _list(
                              count: count,
                              anchor: anchor,
                              row: row,
                            ),
                          ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
