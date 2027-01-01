import 'package:omnira/design/motion.dart';

import 'dart:async';

import '../../speech/domain/listening_catalog.dart';
import '../../speech/presentation/speech_sheet.dart';
import '../../speech/speech_services.dart' show findSpokenText;
import '../../translation/domain/saved_translation.dart'
    show SavedTextSearch, SavedTranslationIndexIssue;
import '../../translation/translation.dart';
import '../../tracking/tracking.dart';
import '../../statistics/reading_activity.dart';
import '../../security/security_controller.dart';

import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/l10n/app_strings.dart';

import '../../downloads/download_services.dart';
import '../../downloads/domain/linked_library.dart' show LinkedSelection;
import '../../plugins/plugin_scope.dart';
import '../../plugins/presentation/plugins_page.dart'
    show readerImageTool, readerTextTool;
import '../../preferences/presentation/reader_controls.dart'
    show savePreference;
import '../../../platform/validated_wifi.dart';
import '../../sources/domain/source.dart';
import '../../sources/presentation/source_report_sheet.dart';
import '../../sources/presentation/source_site.dart' show SourceSiteButton;
import '../../sources/presentation/book_web_page.dart';
import '../../sources/presentation/shared.dart' show SourceIssueLabel;
import 'notebook/anchors.dart' show validRange;
import 'notebook/notebook.dart';
import 'position_review.dart';
import 'preferences_sheet.dart';
import 'reader_backdrop.dart';
import 'reader_chapter.dart';
import 'reader_lifecycle.dart';
import 'chapter_illustrations.dart';
import 'source_illustrated_action.dart'
    show IllustratedVisit, LinkedIllustratedReader, linkedIllustratedReader;
import 'image_viewer.dart';
import 'chapter_prompt.dart';
import 'reader_load_view.dart';
import 'reader_navigation.dart';
import 'auto_scroll.dart';
import 'reader_navigation_controls.dart';
import 'reading_break.dart';
import 'paged_chapter.dart';
import 'infinite_reader.dart';
import '../domain/bilingual.dart';
import '../domain/chapter_stream.dart';
import 'volume_keys.dart';
import '../domain/reader_options.dart';
import '../display.dart';
import '../../../design/chapter_body.dart' show ChapterBody;
import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../library/domain/library.dart';
import '../../library/domain/notebook.dart' show PreparedOffsets;
import '../../library/presentation/chapter_drawer.dart';
import '../../library/presentation/reviews_sheet.dart';
import '../../../settings.dart';

part 'bilingual_body.dart';
part 'catalog_reader.dart';
part 'chapter_opening.dart';
part 'reader_preload.dart';
part 'direct_chapter.dart';

// Explicit chapter shortcuts skip page turns. Each reader still owns its
// chapter lookup, including the URL check for an unsaved chapter.
Map<SingleActivator, VoidCallback> _chapterShortcuts(ValueChanged<bool> step) =>
    {
      const SingleActivator(LogicalKeyboardKey.arrowLeft, control: true): () =>
          step(false),
      const SingleActivator(LogicalKeyboardKey.arrowRight, control: true): () =>
          step(true),
    };

// Only availability changed. Keep the caller's reviewed marks and timestamps.
ChapterInfo _storedHeading(ChapterInfo row) => (
  title: row.title,
  bookmarked: row.bookmarked,
  available: true,
  wasRead: row.wasRead,
  addedAt: row.addedAt,
  uploadedAtMs: row.uploadedAtMs,
);

List<ChapterInfo> _withStoredChapter(List<ChapterInfo> rows, int index) =>
    List<ChapterInfo>.of(rows, growable: false)
      ..[index] = _storedHeading(rows[index]);

final _activeReaders = <_ReaderPageState>[];

/// If a visible [ReaderPage] is currently on top for [bookId] (or any book
/// when [bookId] is null), opens its TTS listening screen directly.
bool openListeningOnActiveReader({int? bookId}) {
  for (final reader in _activeReaders.reversed) {
    if (reader._openListeningIfActive(bookId: bookId)) return true;
  }
  return false;
}

/// Opens only readable chapters and keeps all callers on one navigation path.
Future<void> openChapter(
  BuildContext context, {
  required Book book,
  required LibraryRepository library,
  required ReadingPreferences settings,
  required int index,
  List<ChapterInfo>? chapters,
  String? bookmarkRevision,
  NotebookTarget? focus,
  bool openSpeech = false,
  bool Function()? stillCurrent,
}) async {
  if (!context.mounted) return;
  final route = ModalRoute.of(context);
  final gate = SecurityScope.maybeOf(context);
  final session = gate?.coverSession;
  final adultLocked = gate?.session.adultLocked;
  final private = settings.incognito;
  bool owns() =>
      context.mounted &&
      route?.isCurrent != false &&
      readerInForeground &&
      gate?.sealed != true &&
      gate?.coverSession == session &&
      gate?.session.adultLocked == adultLocked &&
      settings.incognito == private &&
      identical(gate, SecurityScope.maybeOf(context)) &&
      stillCurrent?.call() != false;
  if (!owns()) return;
  // A supplied catalog can predate a completed download or a previous visit.
  // Let Back or a newer open cancel that lookup on the same route too.
  if (route != null) _ChapterOpening.cancelOn(route);
  final needsLookup =
      chapters == null ||
      index >= 0 && index < chapters.length && !chapters[index].available;
  final opening = needsLookup && route != null
      ? _ChapterOpening(route, gate, settings, owns)
      : null;
  bool current() => opening?.current() ?? owns();
  try {
    // Opening a local or downloaded chapter need not transfer the catalog.
    // A linked book may have grown since the shelf was last displayed.
    final linked = book.sourceId != null;
    if (focus != null && (focus.bookId != book.id || focus.index != index)) {
      notify(context, context.l10n.noteChanged);
      return;
    }
    final sourceId = book.sourceId;
    final comic =
        sourceId != null &&
        focus == null &&
        library is ChapterWindowReader &&
        context
                .getInheritedWidgetOfExactType<DownloadScope>()
                ?.downloads
                .registry
                .find(sourceId)
                ?.source
                .illustratedOnly ==
            true;
    final largeLocal =
        book.count > 2048 &&
        (linked
            ? book.downloaded != 0 && library is ReaderBookmarkStore
            : book.isLocal);
    if (chapters == null &&
        focus?.isBookmark != true &&
        (comic || largeLocal) &&
        book.count <= 100000 &&
        index >= 0 &&
        index < book.count &&
        (comic || !_needsReaderCatalog(library, settings)) &&
        library is ReviewedChapters &&
        library is ReaderChapterOpener &&
        library is ChapterHeadingReader) {
      final read = focus != null
          ? _passageHeading(library, book, focus, current)
          : comic
          ? _illustratedHeading(
              library as ChapterWindowReader,
              book,
              index,
              current,
            )
          : linked
          ? _downloadedHeading(library as ReaderBookmarkStore, book, index)
          : library.headingAt(book.id, index);
      final heading = await (opening?.waitFor(read) ?? read);
      if (!context.mounted || !current()) return;
      if (heading != null && (heading.available || comic)) {
        opening?.dispose(restoreFocus: false);
        await Navigator.push<void>(
          context,
          MaterialPageRoute(
            builder: (_) => ReaderPage._direct(
              book: book,
              library: library,
              start: index,
              initialHeading: heading,
              focus: focus,
              openSpeech: openSpeech,
              settings: settings,
            ),
          ),
        );
        return;
      }
    }
    ChapterCatalog? catalog;
    if (chapters == null && library is ReviewedChapters) {
      final read = (library as ReviewedChapters).chapterCatalog(
        book.id,
        current: current,
      );
      catalog = await (opening?.waitFor<ChapterCatalog?>(read) ?? read);
      if (!context.mounted || !current()) return;
    }
    final supplied = chapters ?? catalog?.rows;
    final List<ChapterInfo>? loaded;
    if (supplied != null) {
      loaded = supplied;
    } else {
      final read = library.contents(book.id);
      loaded = await (opening?.waitFor(read) ?? read);
    }
    if (!context.mounted || !current() || loaded == null) return;
    if (index < 0 || index >= loaded.length) {
      notify(context, context.l10n.safeSourceBackupMissing);
      return;
    }
    var rows = loaded;
    if (chapters != null &&
        !rows[index].available &&
        library is ChapterHeadingReader) {
      final read = library.headingAt(book.id, index);
      final latest = await (opening?.waitFor(read) ?? read);
      if (!context.mounted || !current()) return;
      if (latest == null || latest.title != rows[index].title) {
        final s = context.l10n;
        notify(context, focus == null ? s.catalogChanged : s.noteChanged);
        return;
      }
      if (latest.available) rows = _withStoredChapter(rows, index);
    }
    if (focus != null &&
        ((focus.title != null && focus.title != rows[index].title) ||
            (!focus.isBookmark && !rows[index].available))) {
      notify(context, context.l10n.noteChanged);
      return;
    }
    if (!rows[index].available) {
      final read = DownloadScope.of(context).mappedChapters(book.id, [index]);
      final linked = await (opening?.waitFor(read) ?? read);
      if (!context.mounted || !current()) return;
      if (linked?.contains(index) != true) {
        notify(context, context.l10n.safeSourceBackupMissing);
        return;
      }
    }
    opening?.dispose(restoreFocus: false);
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => ReaderPage(
          book: book,
          library: library,
          chapters: rows,
          bookmarkRevision: catalog?.bookmarkRevision ?? bookmarkRevision,
          start: index,
          focus: focus,
          openSpeech: openSpeech,
          settings: settings,
        ),
      ),
    );
  } catch (error) {
    if (context.mounted && current()) {
      final s = context.l10n;
      notify(
        context,
        error == ChapterFlagsIssue.stale && focus != null
            ? s.noteChanged
            : error is SourceFailure
            ? error.issue.label(s)
            : s.safeSourceReadTitle,
      );
    }
  } finally {
    opening?.dispose();
  }
}

class ReaderPage extends StatefulWidget {
  const ReaderPage({
    super.key,
    required this.book,
    required this.library,
    required this.chapters,
    this.bookmarkRevision,
    required this.start,
    this.focus,
    this.openSpeech = false,
    required this.settings,
  }) : initialHeading = null;

  const ReaderPage._direct({
    required this.book,
    required this.library,
    required this.start,
    required this.initialHeading,
    required this.focus,
    this.openSpeech = false,
    required this.settings,
  }) : chapters = const [],
       bookmarkRevision = null;

  final ChapterInfo? initialHeading;
  final Book book;
  final LibraryRepository library;
  final List<ChapterInfo> chapters;
  final String? bookmarkRevision;
  final int start;
  final NotebookTarget? focus;
  final bool openSpeech;
  final ReadingPreferences settings;

  @override
  State<ReaderPage> createState() => _ReaderPageState();
}

// The book owns the reviewed revision. Individual chapter viewers can come
// and go without re-reading it or committing their temporary controls.
class _BookLayoutSession {
  _BookLayoutSession(this.owner);
  final (Record, Record) owner;
  final display = ImageDisplaySession();
  bool requested = false, ready = false, saving = false;
  bool localOnly = false;
  int edits = 0;
  ImageBookLayoutState? review;
  ImageBookLayout? choice;
}

class _ReaderPageState extends State<ReaderPage> with WidgetsBindingObserver {
  late int index = widget.start;
  late List<ChapterInfo> _chapters = widget.chapters;
  bool _ownsChapterRows = false;
  late ChapterInfo? _singleHeading = widget.initialHeading;
  int get _chapterCount =>
      _singleHeading == null ? _chapters.length : widget.book.count;
  ChapterInfo get _currentHeading => _singleHeading ?? _chapters[index];
  Future<bool>? _catalogRead;
  ChapterHeadingWindow? _drawerWindow;
  bool _catalogForDrawer = false;
  void Function()? _afterDrawerClose;
  bool _catalogFailed = false;
  ({Object ticket, _HeadingTurn turn, bool Function() current})?
  _headingRequest;
  Object? _catalogTicket;
  late final scroll = _ReaderScroll(
    () => _infinite || _focus != null || _speechFocus != null ? 0 : fraction,
  );
  final _session = WidgetsBinding.instance.samplingClock.stopwatch();
  late final _auto = ReaderAutoScroll(
    scroll,
    widget.settings,
    () {
      if (!_canScroll) return;
      final next = index + 1;
      // Auto-scroll can advance one local chapter. Remote chapters still need
      // explicit user action before any network request.
      if (next < _chapterCount &&
          (widget.settings.readerOptions.filteredSteps ||
              _singleHeading != null ||
              _chapters[next].available)) {
        fraction = 1;
        unawaited(_stepChapter(true, automatic: true));
      } else {
        unawaited(_save());
      }
    },
    canRun: () => _canScroll,
    sectionEnd: () =>
        _infinite ? _stream.currentState?.sectionEnd ?? scroll.offset : null,
  );
  ReadingActivity? activity;
  SecurityController? _security;
  bool _visible = false;
  bool _prefersStrip = false;
  final _readerFocus = FocusNode();
  final _findField = FocusNode();
  ChapterFind? _find;
  Object? _openingSavedFind;
  double? _temporaryFindPage;
  ({double pixels, (Size, TextScaler)? viewport})? _findOrigin;
  TextRange? _match;
  int _listeningRequest = 0;
  late bool _pendingOpenSpeech = widget.openSpeech;
  ({int? offset, bool Function() current})? _openingListen;
  int _selectionSettings = 0;
  TextRange? _speechFocus;
  bool _awaitingReveal = false;
  ModalRoute<dynamic>? _readerRoute;
  late final _display = DisplayRequest(
    onUnavailable: () {
      if (mounted && _displayActive) {
        notify(context, context.l10n.readerWakeDenied);
      }
    },
    onBrightnessUnavailable: () {
      if (mounted && _displayActive) {
        notify(context, context.l10n.readerBrightnessDenied);
      }
    },
  );
  var _pager = GlobalKey<PagedChapterState>();
  var _stream = GlobalKey<InfiniteReaderState>();
  var _imageViewer = GlobalKey<ImageChapterViewerState>();
  bool _imagePreview = false;
  double? _previewPosition;
  int? _previewPage;
  late _BookLayoutSession _layouts = _BookLayoutSession(_layoutOwner);
  bool get _hasImages => _images?.items.isNotEmpty == true;
  bool get _viewingImages =>
      _hasImages && (_imagePreview || original?.text.isEmpty == true);
  bool get _infinite =>
      _singleHeading == null &&
      !_viewingImages &&
      widget.settings.readerOptions.mode == ReadingMode.infinite &&
      translated == null;
  final _position = ValueNotifier<double>(0);
  final _pages = ValueNotifier<PageProgress?>(null);
  ReaderOptions get _windowOptions => _viewingImages
      ? _layouts.display.options(widget.settings)
      : widget.settings.readerOptions;

  late final _keys = ReaderVolumeKeys((up) {
    final action = _windowOptions.volume(up: up);
    if (_displayActive && action != null) {
      _move(action);
    }
  });
  bool get _paged => widget.settings.readerOptions.mode == ReadingMode.paged;

  // isCurrent changes synchronously, before the next inherited route update.
  // A queued key or a finishing animation must not turn a covered chapter.
  bool get _acceptsInput => _inReader && !_drawerOpen;

  bool get _displayActive => _acceptsInput && chapter != null;
  bool get _checkingTurn => _headingRequest != null || _chapterStep != null;
  bool get _canScroll =>
      _displayActive && !_checkingTurn && !_paged && !_viewingImages;

  bool get _canFind => !_viewingImages && original?.text.isNotEmpty == true;

  // While bilingual layout is being prepared the translation can appear
  // alone for a frame. Only a selected, saved single edition is searchable.
  bool get _savedFindAvailable =>
      _visibleEdition == ReaderEdition.translated &&
      !_bilingualMode &&
      _translationPreview == null &&
      _savedText?.isNotEmpty == true &&
      savedTranslations is SavedTextSearch;

  bool get _showingPrepared =>
      !showOriginal &&
      translated == null &&
      _translationPreview == null &&
      !_viewingImages;

  bool get _preparedFindAvailable =>
      _showingPrepared &&
      chapter?.text.isNotEmpty == true &&
      chapter?.text != original?.text;

  ValueChanged<TextRange>? _findSelection(Chapter part) {
    final saved = _savedFindAvailable;
    final cleaned = _preparedFindAvailable;
    if (_find != null ||
        _awaitingReveal ||
        !_canFind ||
        !widget.settings.readerOptions.selectable ||
        (!saved &&
            (_visibleEdition != ReaderEdition.original ||
                part != (cleaned ? chapter : original)))) {
      return null;
    }
    final owns = _editionGuard();
    final settings = _selectionSettings;
    final rules = _rulesVersion;
    final plain = showOriginal;
    return (range) async {
      // The selection sheet completes before route visibility is updated.
      await WidgetsBinding.instance.endOfFrame;
      if (!owns() ||
          !_displayActive ||
          _find != null ||
          _awaitingReveal ||
          _selectionSettings != settings ||
          _rulesVersion != rules ||
          showOriginal != plain ||
          displayed != part ||
          saved != _savedFindAvailable ||
          cleaned != _preparedFindAvailable ||
          (!saved && _visibleEdition != ReaderEdition.original)) {
        return;
      }
      await _startFind(selection: range);
    };
  }

  Future<void> _startFind({TextRange? selection}) async {
    if (!_displayActive || !_canFind) return;
    if (_find != null) {
      _findField.requestFocus();
      return;
    }
    if (_openingSavedFind != null ||
        (_savedFindAvailable || _preparedFindAvailable) && _awaitingReveal) {
      return;
    }
    _pauseReading();
    final raw = original!;
    final shown = displayed!;
    final library = widget.library;
    final bookId = widget.book.id;
    final chapterIndex = index;
    final owns = _editionGuard();
    final route = _readerRoute;
    final settings = widget.settings;
    final preferences = _selectionSettings;
    final rules = _rulesVersion;
    final edition = _visibleEdition;
    bool sameChapter() =>
        owns() &&
        original == raw &&
        !_viewingImages &&
        identical(route, _readerRoute) &&
        identical(settings, widget.settings);
    bool sameOpening() =>
        sameChapter() &&
        _find == null &&
        !_awaitingReveal &&
        preferences == _selectionSettings &&
        rules == _rulesVersion &&
        edition == _visibleEdition &&
        shown == displayed;
    if (selection != null &&
        !validRange(shown.text, selection.start, selection.end)) {
      return;
    }

    ChapterFind? scoped;
    if (_preparedFindAvailable) {
      if (ChapterFind.canSearchPrepared(shown.text)) {
        scoped = ChapterFind.prepared(
          bookId: bookId,
          index: chapterIndex,
          original: shown.text,
          title: shown.title,
          current: () =>
              sameChapter() &&
              rules == _rulesVersion &&
              _preparedFindAvailable &&
              displayed == shown &&
              route?.isCurrent == true,
          lookup: (query, from, limit) =>
              findSpokenText(shown.text, query, from: from, limit: limit),
        );
      } else if (selection != null) {
        notify(context, context.l10n.readerFindCleanedUnavailable);
        return;
      }
    } else if (savedTranslations case final SavedTextSearch owner
        when _savedFindAvailable) {
      final request = _openingSavedFind = Object();
      bool current() =>
          identical(request, _openingSavedFind) &&
          sameOpening() &&
          _displayActive &&
          _savedFindAvailable;
      try {
        final view = await owner.openSavedView(bookId, chapterIndex);
        if (!current()) return;
        if (view != null &&
            view.entry.bookId == bookId &&
            view.entry.chapterIndex == chapterIndex &&
            view.entry.text == shown.text) {
          scoped = ChapterFind.saved(
            bookId: bookId,
            index: chapterIndex,
            original: view.entry.text,
            title: view.entry.title,
            current: () =>
                sameChapter() &&
                _savedFindAvailable &&
                displayed == shown &&
                route?.isCurrent == true,
            lookup: (query, from, limit) =>
                owner.findSavedText(view, query, from, limit),
          );
        }
      } on SavedTranslationIndexIssue {
        if (!current()) return;
        // A changed or unsupported snapshot cannot supply display offsets.
      } catch (_) {
        if (!mounted || !current()) return;
        notify(context, context.l10n.savedTranslationLoadFailed);
      } finally {
        if (identical(request, _openingSavedFind)) _openingSavedFind = null;
      }
    }

    if (!mounted) return;
    final switchEdition =
        scoped == null &&
        !showOriginal &&
        (translated != null || chapter != raw);
    // Never use another edition's selection to seed the original search.
    if (selection != null &&
        scoped == null &&
        (switchEdition || shown != raw)) {
      return;
    }
    if (switchEdition) {
      final s = context.l10n;
      final approved = await confirmReaderAction(
        context,
        s.readerSearchChapter,
        s.readingFlowFindOriginal,
        action: s.showOriginal,
      );
      if (!approved || !sameOpening() || route?.isCurrent != true) return;
    }
    final search =
        scoped ??
        ChapterFind(
          notebook: library,
          bookId: bookId,
          index: chapterIndex,
          original: raw.text,
          title: raw.title,
          current: () => sameChapter() && displayed == raw,
        );
    search.addListener(_matchChanged);
    setState(() {
      if (switchEdition) {
        _speechFocus = null;
        showOriginal = true;
      }
      _find = search;
      if ((selection != null || search.prepared) &&
          !_paged &&
          !_infinite &&
          scroll.positions.length == 1 &&
          scroll.position.hasPixels) {
        _findOrigin = (pixels: scroll.offset, viewport: _viewport);
      }
    });
    _syncReaderWindow();
    if (selection != null) {
      search.change(
        shown.text.substring(selection.start, selection.end),
        selectionStart: selection.start,
      );
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && identical(_find, search) && _displayActive) {
        _findField.requestFocus();
      }
    });
    if (selection == null) _preserveLayoutPosition();
  }

  void _matchChanged() {
    final search = _find;
    if (search == null || !search.current() || _match == search.match) return;
    _layoutRequest++;
    setState(() => _match = search.match);
  }

  void _clearFind() {
    _openingSavedFind = null;
    if (_find == null) return;
    _find?.dispose();
    _find = null;
    _findOrigin = null;
    _match = null;
    _syncReaderWindow();
  }

  void _closeFind() {
    final search = _find;
    if (!mounted || search == null) return;
    final restore =
        (search.prepared || search.previewingSelection) && search.current();
    final shown = displayed;
    final origin = _findOrigin;
    final progress = fraction;
    setState(_clearFind);
    _readerFocus.requestFocus();
    if (!restore) return;
    final current = _editionGuard();
    final request = ++_layoutRequest;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!current() ||
          !_displayActive ||
          _find != null ||
          request != _layoutRequest ||
          _viewingImages ||
          displayed != shown) {
        return;
      }
      if (origin != null &&
          !_paged &&
          !_infinite &&
          origin.viewport == _viewport &&
          scroll.positions.length == 1 &&
          scroll.position.hasContentDimensions) {
        final pos = scroll.position;
        if (!pos.isScrollingNotifier.value) {
          final target = origin.pixels.clamp(
            pos.minScrollExtent,
            pos.maxScrollExtent,
          );
          if ((pos.pixels - target).abs() > .01) pos.jumpTo(target.toDouble());
        }
      } else {
        _seek(progress);
      }
    });
  }

  void _pauseReading() {
    _auto.stop();
    _pager.currentState?.pauseTurns();
  }

  void _toggleAutoScroll() {
    if (!_canScroll) return;
    if (_auto.running) {
      _auto.stop();
    } else if (_auto.available) {
      unawaited(_auto.start(MediaQuery.devicePixelRatioOf(context)));
    }
  }

  bool _wasAutoScrolling = false;

  void _scrollStateChanged() {
    // Availability changes at the end of a manual drag also notify us.
    if (_wasAutoScrolling == _auto.running) return;
    _wasAutoScrolling = _auto.running;
    if (!mounted || closing || _wasAutoScrolling) return;
    // The slider replaces the speed buttons on pause. Give it the exact
    // location even if the last checkpoint just fired or a drag took over.
    _position.value = fraction;
    if (_idle.isRunning || _debounce?.isActive != true) return;
    _debounce?.cancel();
    _debounce = null;
    unawaited(_save());
  }

  Timer? _breakTimer;
  int? _breakInterval;
  InstalledPlugin? _breakPlugin;
  int _breakStep = 0;
  int _readingMinutes = 0;
  Duration? _nextBreak;

  // Only reconcile installed timers when settings or inherited data change.
  // Opening the drawer or switching chapters must not reset a focus cycle.
  void _syncBreakSettings() {
    final options = widget.settings.readerOptions;
    final enabled = options.readingBreakReminderEnabled;
    if (!enabled && _breakInterval == null) return;
    final key = enabled ? options.readingBreakPluginKey : null;
    final plugin = key == null
        ? null
        : PluginScope.enabledOf(context)
              .where((p) => p.selectionKey == key && p.timer.isNotEmpty)
              .firstOrNull;
    final fixed = enabled ? options.readingBreakInterval : null;
    if (plugin?.selectionKey == _breakPlugin?.selectionKey &&
        plugin?.version == _breakPlugin?.version &&
        plugin?.sha256 == _breakPlugin?.sha256 &&
        (plugin != null || _breakInterval == fixed)) {
      return;
    }
    _breakTimer?.cancel();
    _breakTimer = null;
    _breakPlugin = plugin;
    _breakStep = 0;
    final interval = plugin?.timer.first.focusMinutes ?? fixed;
    _breakInterval = interval;
    _readingMinutes = interval ?? 0;
    _nextBreak = interval == null
        ? null
        : _session.elapsed + Duration(minutes: interval);
  }

  // Deadlines use the same foreground stopwatch as the chapter header. Pauses
  // preserve the remaining time across chapter loads, menus and app switches.
  void _syncBreak() {
    final due = _nextBreak;
    if (!_session.isRunning || due == null) {
      _breakTimer?.cancel();
      _breakTimer = null;
      return;
    }
    _breakTimer ??= Timer(due - _session.elapsed, _showBreak);
  }

  Future<void> _showBreak() async {
    _breakTimer = null;
    final interval = _breakInterval;
    if (!mounted ||
        interval == null ||
        !_displayActive ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    _nextBreak = null;
    _pauseReading();
    final minutes = _readingMinutes;
    final cycle = _breakPlugin?.timer;
    final step = _breakStep;
    final snooze = await showDialog<int>(
      context: context,
      useRootNavigator: false,
      builder: (_) => ReadingBreakReminderDialog(
        minutes: minutes,
        interval: cycle?[step],
        session: step + 1,
        total: cycle?.length ?? 0,
      ),
    );
    if (!mounted || _nextBreak != null || _breakInterval != interval) return;
    var next = interval;
    if (snooze == null && cycle != null) {
      _breakStep = (step + 1) % cycle.length;
      next = cycle[_breakStep].focusMinutes;
      _breakInterval = next;
    }
    _readingMinutes = snooze == null ? next : minutes + snooze;
    _nextBreak = _session.elapsed + Duration(minutes: snooze ?? next);
    _syncBreak();
  }

  void _syncDisplay() {
    final active = _displayActive;
    _syncBookLayout(active);
    if (!active) _openingSavedFind = null;
    if (!active &&
        !(_onlineChapter != null && _acceptsInput) &&
        _checkingTurn) {
      setState(() {
        _chapterStep = null;
        _headingRequest = null;
      });
    }
    if (!_inReader) {
      _retireHeadingWindow();
    } else if (_singleHeading != null && !_catalogFailed && !marking) {
      if (_drawerOpen && _drawerWindow == null) {
        unawaited(_requireCatalog(drawerOnly: true));
      } else if (active &&
          _needsReaderCatalog(widget.library, widget.settings)) {
        unawaited(_requireCatalog());
      }
    }
    _stream.currentState?.syncActivity();
    _syncOfflinePreload();
    if (!active ||
        _infinite ||
        _cachePressure ||
        widget.settings.incognito ||
        !widget.settings.preloadOnWifi ||
        widget.settings.readerOptions.filteredSteps ||
        !widget.settings.preloadNextChapter) {
      _cancelWifiPreload();
    }
    if (active) {
      _session.start();
    } else {
      _session.stop();
    }
    _syncBreak();
    if (!active || _paged || _viewingImages) _auto.stop();
    if (!active || !_paged || _viewingImages) _pager.currentState?.pauseTurns();
    _syncReaderWindow();
  }

  void _syncReaderWindow() {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    final foreground =
        lifecycle == null || lifecycle == AppLifecycleState.resumed;
    final active = _displayActive && foreground;
    // Find can open from a shortcut or selection with the toolbar hidden.
    final controls = chrome || _find != null;
    final options = _windowOptions;
    final level = active ? options.windowBrightness : null;
    final dim = level != null && level < ReaderOptions.minControlsBrightness;
    _display.update(
      active && widget.settings.keepScreenOn,
      brightness: controls && dim ? null : level,
      immersive: active && !controls && options.immersiveMode,
    );
    // Find disables page turns, so Android keeps its normal volume controls.
    unawaited(_keys.update(active && _find == null && options.volumeKeys));
  }

  void _settingsChanged() {
    if (_privateReading != widget.settings.incognito) {
      _privateReading = widget.settings.incognito;
      _privacyRevision++;
      _debounce?.cancel();
      _idle.stop();
    }
    _selectionSettings++;
    _openingSavedFind = null;
    if (_find?.current() == false) _clearFind();
    _syncBreakSettings();
    _columnBody = null;
    final previous = _editionPreferences;
    _editionPreferences = _configuredEdition;
    if (previous != _editionPreferences) _editionChoice = null;
    final visibilityChanged = previous.$1 != _editionPreferences.$1;
    if (visibilityChanged && _edition != null) {
      _showSaved = _editionPreferences.$1;
      showOriginal = false;
    }
    final refreshTranslation =
        previous != _editionPreferences ||
        (_bilingualMode && _bilingualLayout != _effectiveLayout);
    // Applying a preset can change both visibility and layout together.
    // Keep only the active representation and pair it once.
    if (refreshTranslation &&
        _edition != null &&
        (visibilityChanged || (!showOriginal && _showSaved))) {
      _displayTranslation(_showSaved);
    }
    _syncDisplay();
    setState(() {});
    _preserveLayoutPosition();
  }

  (Size, TextScaler)? _viewport;
  int _layoutRequest = 0;

  void _preserveLayoutPosition() {
    final request = ++_layoutRequest;
    if (chapter == null ||
        closing ||
        _paged ||
        _viewingImages ||
        _match != null ||
        _awaitingReveal ||
        _auto.running) {
      return;
    }
    if (_infinite) {
      _stream.currentState?.preservePosition(index, fraction);
      return;
    }
    final revision = generation;
    final current = index;
    final value = fraction;
    final before = scroll.positions.length == 1 ? scroll.position : null;
    final extent = before != null && before.hasContentDimensions
        ? before.maxScrollExtent
        : null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          closing ||
          request != _layoutRequest ||
          revision != generation ||
          current != index ||
          _paged ||
          _infinite ||
          _viewingImages ||
          _auto.running ||
          fraction != value ||
          scroll.positions.length != 1) {
        return;
      }
      final after = scroll.position;
      if (!after.hasContentDimensions ||
          after.isScrollingNotifier.value ||
          (identical(before, after) && extent == after.maxScrollExtent)) {
        return;
      }
      _seek(value);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    activity = StatisticsScope.of(context);
    _security = SecurityScope.maybeOf(context);
    final sourceId = widget.book.sourceId;
    _prefersStrip =
        sourceId != null &&
        context
                .dependOnInheritedWidgetOfExactType<DownloadScope>()
                ?.downloads
                .registry
                .find(sourceId)
                ?.source
                .prefersStrip ==
            true;
    final session = (_security, _security?.coverSession);
    if (_columnSession != session) {
      _debounce?.cancel();
      _idle.stop();
      _columnSession = session;
      _columnBody = null;
    }
    _readerRoute = ModalRoute.of(context);
    final visible = _readerRoute?.isCurrent ?? true;
    if (_visible && !visible && !closing && _debounce?.isActive == true) {
      _debounce?.cancel();
      unawaited(_save());
    }
    _visible = visible;
    if (!visible || _find?.current() == false) _clearFind();
    final viewport = (
      MediaQuery.sizeOf(context),
      MediaQuery.textScalerOf(context),
    );
    if (_viewport != null && _viewport != viewport) {
      // Stop the run against the old extent before reflow. Waiting for
      // scroll metrics would leave the old pixel offset in the new layout.
      _auto.stop();
      _preserveLayoutPosition();
    }
    _viewport = viewport;
    _syncBreakSettings();
    _syncActivity();
  }

  void _syncActivity() {
    _syncDisplay();
    activity?.clock.show(
      _visible && !closing && _security?.sealed != true && chapter != null
          ? (bookId: widget.book.id, index: index)
          : null,
      fraction,
    );
  }

  Timer? _debounce;
  final _idle = WidgetsBinding.instance.samplingClock.stopwatch();
  static const _saveDelay = Duration(milliseconds: 350);
  Future<void> _writing = Future.value();
  Chapter? chapter;
  Chapter? original;
  ChapterImages? _images;
  PreparedOffsets? _highlightOffsets;
  late final _imageRequests = ChapterImageRequests();
  String? _savedText;
  String? _translationPreview;
  bool _translationUnavailable = false;
  bool _showSaved = true;
  String? get _edition => _translationPreview ?? _savedText;
  String? get translated => _showSaved ? _edition : null;
  String? _paired;
  BilingualRows? _columns;
  _SideBySideBilingualBody? _columnBody;
  (SecurityController?, int?)? _columnSession;
  // The title menu applies to this chapter only. A change to the user's
  // language preferences takes precedence, a typography change does not.
  ReaderEdition? _editionChoice;
  (bool, bool, BilingualLayout) get _configuredEdition => (
    widget.settings.showTranslatedContent,
    widget.settings.bilingualMode,
    widget.settings.bilingualLayout,
  );
  late (bool, bool, BilingualLayout) _editionPreferences;
  bool get _bilingualMode => _editionChoice == null
      ? widget.settings.bilingualMode
      : _editionChoice != ReaderEdition.translated;
  BilingualLayout get _effectiveLayout => switch (_editionChoice) {
    ReaderEdition.sideBySide => BilingualLayout.sideBySide,
    ReaderEdition.interleaved => BilingualLayout.interleaved,
    _ => widget.settings.bilingualLayout,
  };
  ReaderEdition get _visibleEdition {
    if (showOriginal || translated == null) return ReaderEdition.original;
    if (_columns != null) return ReaderEdition.sideBySide;
    if (_paired != null) return ReaderEdition.interleaved;
    return ReaderEdition.translated;
  }

  int _translationVersion = 0;
  late BilingualLayout _bilingualLayout;

  void _setTranslation(
    String? text, {
    bool show = true,
    bool preview = false,
    bool unavailable = false,
  }) {
    _editionChoice = null;
    if (!preview) {
      _translationUnavailable = unavailable;
      _savedText = unavailable || text?.isEmpty == true ? null : text;
    }
    _translationPreview = preview ? text : null;
    _displayTranslation(show);
  }

  void _displayTranslation(bool show, {TextRange? speechFocus}) {
    _clearFind();
    _temporaryFindPage = null;
    _bilingualLayout = _effectiveLayout;
    _speechFocus = speechFocus;
    _translationVersion++;
    _showSaved = show;
    _paired = null;
    _columns = null;
    _columnBody = null;
    _spoken = null;
    if (translated != null && _bilingualMode && speechFocus == null) {
      unawaited(_pairTranslation());
    }
  }

  bool Function() _editionGuard() {
    final version = _translationVersion;
    final revision = generation;
    final target = index;
    final bookId = widget.book.id;
    final owner = widget.library;
    final gate = _security;
    final session = gate?.coverSession;
    final private = widget.settings.incognito;
    return () =>
        mounted &&
        !closing &&
        revision == generation &&
        version == _translationVersion &&
        target == index &&
        bookId == widget.book.id &&
        identical(owner, widget.library) &&
        identical(gate, _security) &&
        gate?.sealed != true &&
        gate?.coverSession == session &&
        private == widget.settings.incognito;
  }

  void _chooseEdition(ReaderEdition choice) {
    if (_edition == null || _viewingImages || _awaitingReveal) return;
    if (choice == _visibleEdition &&
        !(choice == ReaderEdition.translated && _bilingualMode)) {
      return;
    }
    _pauseReading();
    setState(() {
      _focus = null;
      showOriginal = choice == ReaderEdition.original;
      _editionChoice = showOriginal ? null : choice;
      _displayTranslation(!showOriginal);
    });
    _preserveLayoutPosition();
  }

  /// Pair once per chapter or mode change. Keep the translation readable if
  /// preparation fails, and never apply a response to a different chapter.
  Future<void> _pairTranslation() async {
    final source = chapter?.text;
    final target = translated;
    if (source == null || target == null) return;
    final current = _editionGuard();
    try {
      // Collapse successive preference callbacks before requesting a large
      // chapter projection, and discard work superseded by navigation.
      await Future<void>.value();
      if (!current() || showOriginal) return;
      if (_bilingualLayout == BilingualLayout.sideBySide) {
        final bounds = await translationService.bilingualColumns(
          source,
          target,
        );
        if (!mounted || !current() || showOriginal) return;
        if (bounds.isEmpty) {
          notify(context, context.l10n.translationPairFailed);
          return;
        }
        _spoken = null;
        _columns = BilingualRows(source, target, bounds);
      } else {
        final paired = await translationService.bilingual(source, target);
        if (!mounted || !current() || showOriginal) return;
        if (paired.isEmpty) {
          notify(context, context.l10n.translationPairFailed);
          return;
        }
        _paired = paired;
      }
      _settingsChanged();
    } catch (_) {
      if (mounted && current() && !showOriginal) {
        notify(context, context.l10n.translationPairFailed);
      }
    }
  }

  bool showOriginal = false;
  NotebookTarget? _focus;
  int _rulesVersion = 0;
  Chapter? get displayed {
    final raw = original;
    if (raw == null || showOriginal) return raw;
    if (translated != null) {
      final text =
          _bilingualMode && _bilingualLayout == BilingualLayout.interleaved
          ? _paired ?? translated!
          : translated!;
      return (title: raw.title, text: text);
    }
    return chapter;
  }

  Future<void> _rulesChanged() async {
    _clearOfflinePreload();
    final raw = original;
    if (raw == null) return;
    if (_find?.prepared == true) setState(_clearFind);
    final key = ++_rulesVersion;
    final request = generation;
    final target = index;
    bool current() =>
        request == generation && key == _rulesVersion && target == index;
    // The engine projects illustrations and unchanged highlights together.
    final ReaderSection? section;
    try {
      section = widget.library is PreparedChapterReader || _images != null
          ? await _readSection(target)
          : null;
    } catch (_) {
      if (mounted && current()) {
        notify(context, context.l10n.safeSourceReadTitle);
      }
      return;
    }
    if (section != null && section.original != raw) return;
    final next =
        section?.prepared.text ??
        await applyReadingRules(bookId: widget.book.id, text: raw.text);
    if (!mounted || !current()) return;
    setState(() {
      _stream = GlobalKey<InfiniteReaderState>();
      _images = section?.images;
      _highlightOffsets = section?.highlightOffsets;
      if (!_hasImages) _imagePreview = false;
      chapter = (title: raw.title, text: next);
      // A settings change may replace the prepared original. The saved
      // translation is still tied to the same raw chapter.
      _displayTranslation(_showSaved);
    });
    _syncBookLayout(_displayActive);
  }

  // Retry a local edition without reopening the route, fetching a chapter
  // or changing progress if the saved text no longer belongs to this page.
  bool _loadingEdition = false;

  Future<void> _loadEdition() async {
    if (_loadingEdition || _edition != null || _awaitingReveal) return;
    final owns = _editionGuard();
    bool current() =>
        owns() &&
        _readerRoute?.isCurrent == true &&
        !_viewingImages &&
        _find == null;
    if (!current()) return;
    _loadingEdition = true;
    try {
      final snapshot = await _localPassage(index, current);
      if (!mounted || !current()) return;
      if (snapshot.reading.original != original) {
        notify(context, context.l10n.translationStale);
        return;
      }
      if (snapshot.translationUnavailable) {
        notify(context, context.l10n.savedTranslationLoadFailed);
        return;
      }
      final text = snapshot.translation;
      if (text == null || text.isEmpty) {
        notify(context, context.l10n.readingFlowNoMatchingTranslation);
        return;
      }
      _pauseReading();
      setState(() {
        _focus = null;
        showOriginal = false;
        _setTranslation(text);
      });
      _preserveLayoutPosition();
    } catch (_) {
      if (mounted && current()) {
        notify(context, context.l10n.savedTranslationLoadFailed);
      }
    } finally {
      _loadingEdition = false;
    }
  }

  bool _checkingTranslation = false;

  Future<void> _translateNext() async {
    final target = index + 1;
    if (_checkingTranslation || closing || target >= _chapterCount) return;
    _checkingTranslation = true;
    _auto.stop();
    final owns = _editionGuard();
    bool current() => owns() && ModalRoute.of(context)?.isCurrent == true;
    try {
      final row = await widget.library.headingAt(widget.book.id, target);
      if (!mounted || !current()) return;
      if (row == null ||
          !row.available ||
          (_singleHeading == null && row.title != _chapters[target].title)) {
        notify(context, context.l10n.translationDownloadFirst);
        return;
      }
      final saved = await savedTranslations.load(
        widget.book.id,
        target,
        matching: false,
      );
      if (!mounted || !current()) return;
      if (saved != null) {
        final matching = await savedTranslations.load(
          widget.book.id,
          target,
          matching: true,
        );
        if (!mounted || !current()) return;
        notify(
          context,
          matching == null
              ? context.l10n.readingFlowOldTranslation
              : context.l10n.readerAlreadyTranslated,
        );
        return;
      }
      final queued = await showBatchChapterTranslation(
        context,
        bookId: widget.book.id,
        chapterIndices: [target],
      );
      if (mounted && current() && queued > 0) {
        notify(context, context.l10n.readingRuleQueued(queued));
      }
    } catch (_) {
      if (mounted && current()) {
        notify(context, context.l10n.savedTranslationLoadFailed);
      }
    } finally {
      _checkingTranslation = false;
    }
  }

  // Opening the exact linked page is also a recovery action when the reader
  // has no chapter text yet. Text actions still require an original edition.
  Future<void> _readerSource(LinkedSelection? site) async {
    final id = widget.book.sourceId;
    if (id == null || _security?.sealed == true) return;
    final registry = DownloadScope.of(context).registry;
    final shown = registry.find(id);
    final revision = generation;
    final session = _security?.coverSession;
    try {
      await registry.load();
      if (!mounted ||
          closing ||
          revision != generation ||
          _security?.sealed == true ||
          session != _security?.coverSession ||
          ModalRoute.isCurrentOf(context) != true) {
        return;
      }
      final item = registry.find(id);
      if (item == null ||
          !item.enabled ||
          (shown != null && !identical(shown, item))) {
        notify(context, context.l10n.catalogChanged);
        return;
      }
      if (site == null) {
        await showSourceReportSheet(context, item);
        return;
      }
      final owner = DownloadScope.of(context);
      final bookId = widget.book.id;
      if (owner.library != widget.library) return;
      final currentChapter = index;
      final link = (await owner.library.refreshTargets([bookId])).firstOrNull;
      final mapping = await owner.chapterLinks(bookId, [currentChapter]);
      final chapter = mapping?.byIndex[currentChapter];
      if (!mounted ||
          closing ||
          revision != generation ||
          _security?.sealed == true ||
          session != _security?.coverSession ||
          ModalRoute.isCurrentOf(context) != true) {
        return;
      }
      if (link == null ||
          link.bookId != bookId ||
          link.sourceId != id ||
          index != currentChapter ||
          mapping?.sourceId != id ||
          mapping?.revision != link.revision ||
          chapter == null ||
          site.revision != link.revision ||
          site.byIndex[currentChapter]?.url != chapter.url ||
          !SourceSiteButton.hasPublicLocation(chapter.url) ||
          !identical(registry.find(id), item)) {
        notify(context, context.l10n.catalogChanged);
        return;
      }
      final saved = await showBookWebPage(
        context,
        title: chapter.title,
        chapter: (index: currentChapter, url: chapter.url),
        stillCurrent: () =>
            mounted &&
            !closing &&
            revision == generation &&
            index == currentChapter &&
            !widget.settings.incognito &&
            identical(registry.find(id), item),
        target: (
          bookId: bookId,
          revision: link.revision,
          sourceId: link.sourceId,
          bookUrl: link.book.url,
        ),
        onCommitted: () => owner.forget(bookId),
      );
      if (saved &&
          mounted &&
          !closing &&
          revision == generation &&
          index == currentChapter &&
          ModalRoute.isCurrentOf(context) == true) {
        await _open(currentChapter, focus: _focus, localOnly: true);
      }
    } catch (_) {
      if (mounted && _security?.sealed != true && revision == generation) {
        notify(context, context.l10n.sourceHubLoadFailed);
      }
    }
  }

  Future<void> _readerAction(String choice) async {
    final raw = original;
    if (raw == null) return;
    switch (choice) {
      case 'pictures':
        _setImagePreview(!_imagePreview);
      case 'source_report':
        await _readerSource(null);
      case 'search':
      case 'notes':
        final revision = generation;
        final owner = widget.library;
        final start = index;
        final gate = _security;
        final session = gate?.coverSession;
        final private = widget.settings.incognito;
        final result = await showNotebook(
          context,
          notebook: widget.library,
          bookId: widget.book.id,
          index: index,
          search: choice == 'search',
        );
        if (!mounted || result == null) return;
        await WidgetsBinding.instance.endOfFrame;
        bool current() =>
            mounted &&
            revision == generation &&
            index == start &&
            identical(owner, widget.library) &&
            result.bookId == widget.book.id &&
            identical(gate, _security) &&
            gate?.coverSession == session &&
            private == widget.settings.incognito &&
            _displayActive;
        if (!current()) return;
        if (result.isBookmark &&
            _singleHeading != null &&
            (!await _requireCatalog() || !current())) {
          return;
        }
        if (!mounted) return;
        final target = result.index;
        if (target < 0 ||
            target >= _chapterCount ||
            (_singleHeading == null &&
                result.title != null &&
                result.title != _chapters[target].title)) {
          notify(
            context,
            result.isBookmark
                ? context.l10n.readingFlowBookmarkChanged
                : context.l10n.noteChanged,
          );
          return;
        }
        if (result.isBookmark) {
          if (target != index) await _open(target);
          return;
        }
        await _openNotebookPassage(result, current);
      case 'original':
        setState(() {
          _focus = null;
          _speechFocus = null;
          showOriginal = !showOriginal;
        });
        _preserveLayoutPosition();
      case 'close_preview':
        setState(() {
          _setTranslation(
            _savedText,
            show: widget.settings.showTranslatedContent,
            unavailable: _translationUnavailable,
          );
          showOriginal = false;
        });
        _preserveLayoutPosition();
      case 'load_translation':
        await _loadEdition();
      case 'community_translation':
        final current = _editionGuard();
        final result = await showCommunityTranslation(
          context,
          bookId: widget.book.id,
          chapterIndex: index,
        );
        if (current() &&
            _readerRoute?.isCurrent == true &&
            result != null &&
            result.isNotEmpty &&
            original == raw) {
          setState(() {
            _focus = null;
            _setTranslation(result);
            showOriginal = false;
          });
          _preserveLayoutPosition();
        }
      case 'translate_next':
        await _translateNext();
      case 'translate':
        final current = _editionGuard();
        var preview = false;
        final result = await showChapterTranslation(
          context,
          onPreview: () => preview = true,
          bookId: widget.book.id,
          chapterIndex: index,
          title: raw.title,
          text: raw.text,
        );
        if (current() &&
            _readerRoute?.isCurrent == true &&
            result != null &&
            result.isNotEmpty &&
            original == raw) {
          setState(() {
            _focus = null;
            _setTranslation(result, preview: preview);
            showOriginal = false;
          });
          _preserveLayoutPosition();
        }
      case 'clear_translation':
        final current = _editionGuard();
        try {
          await savedTranslations.delete(widget.book.id, chapterIndex: index);
        } catch (_) {
          if (mounted && current() && original == raw) {
            notify(context, context.l10n.savedTranslationRemoveFailed);
          }
          return;
        }
        if (current() && original == raw) {
          setState(() {
            _setTranslation(null);
          });
          _preserveLayoutPosition();
        }
      case 'art':
        _auto.stop();
        await showChapterPrompt(
          context,
          book: widget.book.title,
          chapter: raw.title,
          text: showOriginal ? raw.text : translated ?? (chapter ?? raw).text,
        );
      case 'comments':
        _auto.stop();
        await showChapterComments(
          context,
          bookId: widget.book.id,
          bookTitle: widget.book.title,
          chapterIndex: index,
          chapterTitle: raw.title,
        );
      case 'review':
        await showChapterReviewDialog(
          context,
          bookId: widget.book.id,
          chapterIndex: index,
          chapterTitle: raw.title,
        );
      case 'copy_quote':
      case 'quote':
        final sourceText =
            (translated != null && !showOriginal
                    ? translated!
                    : showOriginal
                    ? raw.text
                    : (chapter ?? raw).text)
                .trimLeft();
        // Inspect only the first excerpt, even for a very long chapter.
        final prefix = sourceText.substring(0, sourceText.length.clamp(0, 401));
        final lineEnd = prefix.indexOf(RegExp(r'[\r\n]'));
        final end = lineEnd < 0 ? sourceText.length : lineEnd;
        var cut = end.clamp(0, 400);
        if (cut < end && (sourceText.codeUnitAt(cut) & 0xfc00) == 0xdc00) {
          cut--;
        }
        final first = sourceText.substring(0, cut).trimRight();
        final excerpt = cut < end ? '$first…' : first;
        if (choice == 'copy_quote') {
          if (excerpt.isNotEmpty) {
            await copyText(context, excerpt, success: context.l10n.quoteCopied);
          }
          return;
        }
        await _quote(excerpt, (chapter ?? raw).title);
      case 'share':
        final shareTitle = (chapter ?? raw).title;
        final shareText =
            (showOriginal ? raw.text : translated ?? (chapter ?? raw).text)
                .trim();
        final excerpt = shareText.length > 600
            ? '${shareText.substring(0, 600).trimRight()}…'
            : shareText;
        final payload = '${widget.book.title} — $shareTitle\n\n$excerpt';
        await copyText(
          context,
          payload,
          success: context.l10n.readerExcerptCopied,
        );
    }
  }

  ({SourceIssue issue, bool localOnly, bool following, bool translated})?
  _failedTurn;
  LinkedIllustratedReader? _onlineChapter;
  final _illustratedVisit = IllustratedVisit();
  int generation = 0;
  bool chrome = true;
  Completer<void>? _leaving;
  bool get closing => _leaving != null;
  ReaderPosition? _opened;
  String? _acknowledged;
  ReaderPosition? _conflict;
  bool _saveFailed = false;
  bool get _needsReview => _conflict != null || _saveFailed;
  (int, double)? _lastRequested;
  late bool _privateReading;
  int _privacyRevision = 0;
  late final AppLifecycleListener lifecycle;

  // A chapter turn or a normal Back can leave a final checkpoint queued.
  // A lock or a round trip through incognito must revoke it instead.
  bool Function() _positionSession() {
    final gate = _security;
    final session = gate?.coverSession;
    final privacy = _privacyRevision;
    return () =>
        identical(gate, _security) &&
        gate?.sealed != true &&
        gate?.coverSession == session &&
        privacy == _privacyRevision;
  }

  Future<void> _leave() async {
    if (!mounted || closing || _security?.sealed == true) return;
    final route = ModalRoute.of(context);
    if (route == null) return;
    final session = _positionSession();
    // A drawer can acquire a local history entry during the final save.
    // Popping that entry would leave this reader mounted and permanently
    // closing, with its pending chapter discarded.
    bool current() =>
        mounted &&
        session() &&
        route.isCurrent &&
        !_drawerOpen &&
        !route.willHandlePopInternally &&
        readerInForeground;
    if (!current()) return;
    final leaving = Completer<void>();
    _leaving = leaving;
    var leavingReader = false;
    var retry = false;
    try {
      activity?.clock.progress(fraction);
      _syncActivity();
      _debounce?.cancel();
      await _save();
      // Another surface may have opened while the engine saved the visit.
      if (!mounted || !current()) return;
      final target = _lastRequested;
      if (_needsReview && target != null && !widget.settings.incognito) {
        final reviewed = _conflict;
        final decision = await reviewPosition(
          context,
          other: reviewed,
          index: target.$1,
          fraction: target.$2,
        );
        if (!mounted || !current() || decision == null) return;
        if (decision == PositionDecision.save) {
          if (widget.settings.incognito) return;
          retry = true;
          if (reviewed != null) _acknowledged = reviewed.revision;
          _conflict = null;
          _saveFailed = false;
          await _queueSave(target.$1, target.$2);
          if (!mounted || !current() || _needsReview) return;
        }
      }
      leavingReader = true;
      generation++; // Ignore a pending read during the route exit animation.
      Navigator.of(context).pop();
    } finally {
      if (!leavingReader && mounted) {
        _leaving = null;
        _syncActivity();
        if (retry && current()) _reportPositionIssue();
      }
      leaving.complete();
    }
  }

  Future<void> _quote(String text, String title) async {
    if (!mounted ||
        closing ||
        _security?.sealed == true ||
        _readerRoute?.isCurrent == false) {
      return;
    }
    _pauseReading();
    await showQuoteEditor(
      context,
      repository: quoteRepository,
      prefillText: text,
      prefillBookTitle: widget.book.title,
      prefillAuthor: widget.book.author,
      prefillChapter: title,
    );
  }

  ((Chapter, int, bool), Stream<TextRange?>)? _spoken;

  Stream<TextRange?>? _paragraphs(Chapter part) {
    if (!speechSupported) return null;
    // Keep the passive subscription stable through toolbar and style changes.
    final remember = !widget.settings.incognito;
    final key = (part, index, remember);
    if (_spoken?.$1 != key) {
      final chapter = Narration.forChapter(
        widget.book,
        index,
        part,
        remember: remember,
      );
      _spoken = (key, spokenParagraphs(chapter));
    }
    return _spoken?.$2;
  }

  // Selection offsets belong to one displayed edition. Normal Play may
  // prefer another language, but its offsets cannot be inferred from this one.
  ValueChanged<TextRange>? _listenSelection(Chapter part) {
    final settings = widget.settings;
    if (!speechSupported ||
        !settings.readerOptions.selectable ||
        part.text.isEmpty ||
        _viewingImages ||
        original == null) {
      return null;
    }
    final speaksSaved =
        settings.readTranslatedAloud && _savedText?.isNotEmpty == true;
    final showsTranslation = !showOriginal && translated != null;
    if (showsTranslation != speaksSaved) return null;
    if (showsTranslation &&
        (_bilingualMode ||
            _translationPreview != null ||
            part.text != _savedText)) {
      return null;
    }
    if (!showsTranslation && part != (showOriginal ? original : chapter)) {
      return null;
    }

    final book = widget.book;
    final owner = widget.library;
    final chapterIndex = index;
    final revision = generation;
    final version = _translationVersion;
    final rules = _rulesVersion;
    final request = _listeningRequest;
    final preferences = _selectionSettings;
    final plain = showOriginal;
    final gate = _security;
    final session = gate?.coverSession;
    final private = settings.incognito;
    return (range) async {
      // The note sheet returns before the reader's route visibility updates.
      // Recheck the captured selection after that transition, even for offset 0.
      await WidgetsBinding.instance.endOfFrame;
      if (!_displayActive ||
          _viewingImages ||
          revision != generation ||
          request != _listeningRequest ||
          chapterIndex != index ||
          !identical(book, widget.book) ||
          !identical(owner, widget.library) ||
          !identical(settings, widget.settings) ||
          preferences != _selectionSettings ||
          private != settings.incognito ||
          !identical(gate, _security) ||
          session != gate?.coverSession ||
          version != _translationVersion ||
          rules != _rulesVersion ||
          plain != showOriginal ||
          part != displayed ||
          range.start < 0 ||
          range.end <= range.start ||
          range.end > part.text.length) {
        return;
      }
      await _listen(part, listenFrom: range.start);
    };
  }

  Future<void> _listen(Chapter part, {int? listenFrom}) async {
    if (!_displayActive || original == null || part != displayed) return;
    final pending = _openingListen;
    if (pending != null && pending.offset == listenFrom && pending.current()) {
      return;
    }
    _pauseReading();
    final request = ++_listeningRequest;
    final owner = widget.library;
    final book = widget.book;
    final settings = widget.settings;
    final gate = _security;
    final session = gate?.coverSession;
    final route = _readerRoute;
    final revision = generation;
    final start = index;
    final version = _translationVersion;
    final rules = _rulesVersion;
    final private = settings.incognito;
    final remember = !private;
    final plain = showOriginal;
    final mode = settings.readerOptions.mode;
    bool ownsReader() =>
        mounted &&
        request == _listeningRequest &&
        revision == generation &&
        start == index &&
        identical(route, _readerRoute) &&
        _displayActive &&
        identical(gate, _security) &&
        gate?.coverSession == session &&
        identical(widget.library, owner) &&
        identical(widget.settings, settings) &&
        widget.book.id == book.id &&
        widget.book.sourceId == book.sourceId &&
        widget.book.title == book.title &&
        !_viewingImages;
    ListeningCatalog? catalog;
    final privacy = _privacyRevision;
    bool preparing() =>
        _openingListen != null &&
        ownsReader() &&
        widget.book.count == book.count &&
        _privacyRevision == privacy &&
        settings.incognito == private &&
        part == displayed &&
        original != null &&
        settings.readerOptions.mode == mode &&
        _translationVersion == version &&
        rules == _rulesVersion &&
        showOriginal == plain &&
        !_checkingTurn;
    (Narration, int)? requested;
    _openingListen = (offset: listenFrom, current: preparing);
    try {
      if (!preparing()) return;
      if (_singleHeading != null) {
        if (owner case final ChapterWindowReader reader) {
          try {
            catalog = await _listeningWindow(reader, preparing);
          } catch (issue) {
            if (mounted && preparing()) {
              notify(
                context,
                issue == ChapterFlagsIssue.stale
                    ? context.l10n.catalogChanged
                    : context.l10n.safeSourceReadTitle,
              );
            }
            return;
          }
          if (!mounted || !preparing()) return;
        }
        // Only a host without a window can fall back to the full catalog.
        if (catalog == null && !await _requireCatalog()) return;
        if (!mounted || !preparing()) return;
      }
      await showListeningPlayer(
        context,
        book: widget.book,
        library: widget.library,
        catalog: catalog,
        chapters: catalog?.chapters ?? _chapters,
        index: index,
        original: original!,
        displayed: part,
        prepared: chapter,
        translated: _savedText,
        showOriginal: showOriginal,
        settings: settings,
        listenFrom: listenFrom,
        canOpen: preparing,
        onReadFromHere: (narration, offset) async {
          requested = (narration, offset);
        },
      );
    } finally {
      if (request == _listeningRequest) _openingListen = null;
    }
    final selection = requested;
    if (selection == null || !mounted) return;

    // Let the player pop and the reader regain its route before resolving
    // the request. Ordinary Back never enters this path.
    await WidgetsBinding.instance.endOfFrame;
    if (!ownsReader()) return;
    final before = fraction;
    final layout = _layoutRequest;
    bool current() =>
        ownsReader() &&
        settings.incognito == private &&
        settings.readerOptions.mode == mode &&
        layout == _layoutRequest &&
        version == _translationVersion &&
        rules == _rulesVersion &&
        showOriginal == plain &&
        part == displayed &&
        fraction == before &&
        (catalog == null ||
            widget.book.count == book.count &&
                _headingRequest == null &&
                _chapterStep == null) &&
        !_auto.running;
    void unavailable() {
      if (ownsReader()) {
        notify(context, context.l10n.readingFlowPassageUnavailable);
      }
    }

    final (narration, offset) = selection;
    final target = narration.chapterIndex;
    final text = narration.text;
    if (!current() ||
        narration.bookId != book.id ||
        narration.remember != remember ||
        target == null ||
        target < 0 ||
        target >= _chapterCount ||
        offset < 0 ||
        offset >= text.length) {
      unavailable();
      return;
    }
    // Never round a split surrogate or combining sequence to a different word.
    final cluster = CharacterRange.at(text, offset, offset + 1);
    if (cluster.stringBeforeLength != offset) {
      unavailable();
      return;
    }
    final range = TextRange(
      start: offset,
      end: text.length - cluster.stringAfterLength,
    );
    final ChapterInfo row;
    final OpenedReading snapshot;
    try {
      final reviewed = catalog == null
          ? (target < _chapters.length ? _chapters[target] : null)
          : catalog.heading(target) ??
                await catalog.headingAt(target, current: current);
      if (!current() ||
          reviewed == null ||
          catalog != null && !reviewed.available) {
        unavailable();
        return;
      }
      final matches = await owner.shelfPage([book.id]);
      if (!current() ||
          matches.length != 1 ||
          matches.single.id != book.id ||
          matches.single.title != book.title ||
          matches.single.author != book.author ||
          (catalog != null && matches.single.count != book.count) ||
          matches.single.sourceId != book.sourceId ||
          matches.single.sourceLanguage != book.sourceLanguage) {
        unavailable();
        return;
      }
      final latest = await owner.headingAt(book.id, target);
      if (!current() ||
          latest == null ||
          !latest.available ||
          latest.title != reviewed.title ||
          latest.addedAt != reviewed.addedAt ||
          latest.uploadedAtMs != reviewed.uploadedAtMs) {
        unavailable();
        return;
      }
      row = latest;
      snapshot = await _localPassage(target, current);
    } catch (_) {
      unavailable();
      return;
    }
    final section = snapshot.reading;
    final raw = section.original;
    final useRaw = !narration.translated && plain && raw.text == text;
    final expected = narration.translated
        ? snapshot.translation
        : useRaw
        ? raw.text
        : section.prepared.text;
    if (!current() ||
        raw.title != row.title ||
        raw.text.isEmpty ||
        (target == start && raw != original) ||
        expected != text ||
        narration.title !=
            Narration.forChapter(book, target, raw, remember: remember).title ||
        (narration.translated && snapshot.translationUnavailable)) {
      unavailable();
      return;
    }
    _revealPassage(
      target,
      snapshot,
      range,
      narration.translated,
      useRaw,
      heading: row,
    );
  }

  // Stage a local snapshot without disturbing the current viewport or
  // falling through to the download path used by ordinary chapter navigation.
  Future<OpenedReading> _localPassage(
    int target,
    bool Function() current,
  ) async {
    final id = widget.book.id;
    if (widget.library case final ReaderChapterOpener reader) {
      return reader.openReading(id, target);
    }
    final section = await _readSection(target, active: current);
    if (!current()) throw const SourceFailure(SourceIssue.cancelled);
    String? saved;
    var unavailableTranslation = false;
    try {
      saved = (await savedTranslations.load(id, target, matching: true))?.text;
    } catch (_) {
      unavailableTranslation = true;
    }
    return (
      reading: (
        original: section.original,
        prepared: section.prepared,
        images: section.images,
        highlightOffsets: section.highlightOffsets,
      ),
      position: null,
      translation: saved,
      translationUnavailable: unavailableTranslation,
    );
  }

  Future<void> _openNotebookPassage(
    NotebookTarget target,
    bool Function() ownsReader,
  ) async {
    final layout = _layoutRequest;
    final version = _translationVersion;
    final before = fraction;
    bool current() =>
        ownsReader() &&
        version == _translationVersion &&
        layout == _layoutRequest &&
        fraction == before &&
        !_auto.running &&
        _headingRequest == null &&
        _chapterStep == null &&
        !marking;
    if (!current()) return;
    final ChapterInfo heading;
    final OpenedReading snapshot;
    try {
      final active = _singleHeading;
      final reviewed = active == null
          ? null
          : await _passageHeading(
              widget.library,
              widget.book,
              target,
              current,
              active: (index: index, heading: active),
            );
      if (!current()) return;
      if (reviewed == null &&
          _singleHeading != null &&
          (!await _requireCatalog() || !current())) {
        return;
      }
      final row =
          reviewed ??
          await widget.library.headingAt(target.bookId, target.index);
      if (!current()) return;
      if (row == null ||
          !row.available ||
          target.title != null && target.title != row.title ||
          _singleHeading == null &&
              !_samePassageHeading(row, _chapters[target.index])) {
        throw ChapterFlagsIssue.stale;
      }
      heading = row;
      snapshot = await _localPassage(target.index, current);
    } catch (error) {
      if (mounted && current()) {
        notify(
          context,
          error == ChapterFlagsIssue.stale
              ? context.l10n.noteChanged
              : context.l10n.noteLoadFailed,
        );
      }
      return;
    }
    if (!mounted || !current()) return;
    final raw = snapshot.reading.original;
    final range = target.resolve(
      raw.text,
      bookId: widget.book.id,
      index: target.index,
    );
    if (raw.title != heading.title ||
        range == null ||
        _singleHeading == null &&
            !_samePassageHeading(heading, _chapters[target.index])) {
      notify(context, context.l10n.noteChanged);
      return;
    }
    _revealPassage(
      target.index,
      snapshot,
      range,
      false,
      true,
      notebook: target,
      heading: heading,
    );
  }

  void _revealPassage(
    int target,
    OpenedReading snapshot,
    TextRange range,
    bool translatedAudio,
    bool useRaw, {
    NotebookTarget? notebook,
    ChapterInfo? heading,
  }) {
    _pauseReading();
    _cancelWifiPreload();
    _clearOfflinePreload();
    _debounce?.cancel();
    _layoutRequest++;
    final revision = ++generation;
    final section = snapshot.reading;
    setState(() {
      if (_singleHeading != null && heading != null) {
        _retireHeadingWindow();
        _headingRequest = null;
        _chapterStep = null;
        _catalogFailed = false;
        _bookmarkRevision = null;
        _singleHeading = heading;
        _imageViewer = GlobalKey<ImageChapterViewerState>();
      }
      _stream = GlobalKey<InfiniteReaderState>();
      _pager = GlobalKey<PagedChapterState>();
      _pages.value = null;
      _spoken = null;
      _timedText = null;
      _previewPage = null;
      _previewPosition = null;
      _focus = notebook;
      _imagePreview = false;
      index = target;
      original = section.original;
      chapter = section.prepared;
      _images = section.images;
      _highlightOffsets = section.highlightOffsets;
      _translationPreview = null;
      _translationUnavailable = snapshot.translationUnavailable;
      _savedText = _translationUnavailable ? null : snapshot.translation;
      _editionChoice = translatedAudio ? ReaderEdition.translated : null;
      showOriginal = useRaw;
      // One exact passage has one coordinate space. Do not pair it or
      // change the reader's saved language or bilingual preferences.
      _displayTranslation(translatedAudio, speechFocus: range);
      _awaitingReveal = true;
      fraction = range.start / displayed!.text.length;
      _position.value = fraction;
    });
    _syncActivity();
    if (snapshot.translationUnavailable) {
      notify(context, context.l10n.savedTranslationLoadFailed);
    }
    // A caret already in view may not generate a scroll notification. Sample
    // the laid-out viewport after ChapterBody's post-frame reveal in that case.
    if (!_paged && !_infinite) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted ||
              revision != generation ||
              !_awaitingReveal ||
              !_canScroll ||
              _infinite ||
              _speechFocus != range ||
              scroll.positions.length != 1) {
            return;
          }
          final pos = scroll.position;
          if (!pos.hasContentDimensions) return;
          _record(
            pos.maxScrollExtent > 0 ? pos.pixels / pos.maxScrollExtent : 0,
          );
        });
        WidgetsBinding.instance.ensureVisualUpdate();
      });
    }
  }

  bool marking = false;
  late String? _bookmarkRevision = widget.bookmarkRevision;
  late bool? _reviewSupport = widget.bookmarkRevision == null ? null : true;
  bool? _rowBookmarkSupport;
  bool _refreshBookmarks = false;
  bool _catalogChanged = false;
  bool _openingSite = false;
  ({Object key, Future<LinkedSelection?> read})? _siteMapping;
  double fraction = 0;
  // A requested chapter may fail or be superseded before it can be shown.
  // Keep the last open chapter's location until another one actually opens.
  late ({int chapter, double progress}) _resume = (
    chapter: widget.book.chapter,
    progress: widget.book.progress,
  );
  List<bool>? _editedMarks;
  bool _marked(int target) =>
      _editedMarks?[target] ?? (_singleHeading ?? _chapters[target]).bookmarked;
  List<bool> get marks =>
      _editedMarks ??= [for (final row in _chapters) row.bookmarked];

  @override
  void initState() {
    super.initState();
    _activeReaders.add(this);
    WidgetsBinding.instance.addObserver(this);
    _privateReading = widget.settings.incognito;
    // The initial open starts before didChangeDependencies subscribes.
    _security = context
        .getInheritedWidgetOfExactType<SecurityScope>()
        ?.notifier;
    _editionPreferences = _configuredEdition;
    _bilingualLayout = _effectiveLayout;
    readingRulesChanged.addListener(_rulesChanged);
    widget.settings.addListener(_settingsChanged);
    _auto.addListener(_scrollStateChanged);
    lifecycle = AppLifecycleListener(
      onStateChange: (_) => _syncDisplay(),
      onInactive: () {
        _openingListen = null;
        _pauseReading();
        _debounce?.cancel();
        unawaited(_save());
      },
    );
    unawaited(_open(index, focus: widget.focus));
  }

  PreloadedReading? _preparedNext;
  Timer? _preloadDelay;
  Object? _preloadTicket;
  SecurityController? _preloadOwner;
  int? _preloadSession;
  bool _cachePressure = false;
  bool _preloadBusy = false;

  @override
  void didHaveMemoryPressure() {
    final update = !_cachePressure && _infinite;
    _cachePressure = true;
    _clearOfflinePreload();
    _cancelWifiPreload();
    _stream.currentState?.trimMemory();
    if (update && mounted) setState(() {});
  }

  ReaderSection? _prefetched;
  Timer? _wifiDelay;
  Object? _wifiTicket;
  bool _wifiInFlight = false;

  void _cancelWifiPreload() {
    _wifiDelay?.cancel();
    _wifiDelay = null;
    _wifiTicket = null;
  }

  void _scheduleWifiPreload(int next, int revision, String expectedTitle) {
    final source = widget.book.sourceId;
    final security = _security;
    if (source == null ||
        security == null ||
        _wifiInFlight ||
        !supportsValidatedWifi ||
        !widget.settings.preloadOnWifi) {
      return;
    }
    final session = security.coverSession;
    final ticket = Object();
    _wifiTicket = ticket;
    bool active() =>
        mounted &&
        identical(ticket, _wifiTicket) &&
        generation == revision &&
        next == index + 1 &&
        _displayActive &&
        !_needsReview &&
        !_infinite &&
        !widget.settings.readerOptions.filteredSteps &&
        identical(security, _security) &&
        security.coverSession == session &&
        !widget.settings.incognito &&
        widget.settings.preloadNextChapter &&
        widget.settings.preloadOnWifi &&
        ModalRoute.isCurrentOf(context) == true;
    if (!active()) return;
    // Let rapid chapter changes and the first paint finish before any work.
    _wifiDelay = Timer(const Duration(milliseconds: 1500), () async {
      if (!mounted || !active() || _wifiInFlight) return;
      final downloads = DownloadScope.of(context);
      if (downloads.library != widget.library) return;
      _wifiInFlight = true;
      try {
        if (!await onValidatedWifi() || !active()) return;
        final latest = await widget.library.headingAt(widget.book.id, next);
        if (!active() ||
            latest == null ||
            latest.available ||
            latest.title != expectedTitle) {
          return;
        }
        await downloads.preloadNext(
          widget.book.id,
          next,
          source,
          active: active,
          onWifi: onValidatedWifi,
        );
      } catch (_) {
        // A later explicit open owns errors, permission prompts and retries.
      } finally {
        _wifiInFlight = false;
        if (identical(ticket, _wifiTicket)) _cancelWifiPreload();
      }
    });
  }

  Future<void> _open(
    int target, {
    NotebookTarget? focus,
    ({Source source, int revision, Uri chapter})? prose,
    bool localOnly = false,
    bool following = false,
    String? expectedHeading,
  }) async {
    if (target < 0 || target >= _chapterCount || closing) return;
    _chapterStep = null;
    ChapterInfo? nextHeading;
    if (_singleHeading != null && target != index) {
      final turn = (
        target: target,
        expected: expectedHeading,
        localOnly: localOnly,
        following: following,
        focus: focus,
      );
      // The visible index stays put until the heading arrives. Key repeats
      // must not keep restarting the same turn on a slow store.
      final pending = _headingRequest;
      if (pending != null && pending.turn == turn && pending.current()) return;
      // Prioritize the explicit heading lookup over a pending speculative read.
      if (target != index + 1 || _preparedNext == null) _clearOfflinePreload();
      _pauseReading();
      final request = Object();
      final heading = _nextHeading(turn, request);
      setState(() {});
      nextHeading = await heading;
      final active = _headingRequest;
      if (!mounted || active == null || !identical(request, active.ticket)) {
        return;
      }
      final current = active.current();
      setState(() => _headingRequest = null);
      if (!current) return;
      if (nextHeading == null ||
          (_singleHeading == null &&
              nextHeading.title != _chapters[target].title)) {
        // The failed jump left the original chapter on screen after
        // cancelling its delayed local read. Reuse the normal opt-in gate.
        if (widget.book.isLocal && widget.book.sourceId == null) {
          _syncOfflinePreload();
        }
        return;
      }
    } else {
      _headingRequest = null;
    }
    final replacing = generation > 0 && chapter == null && _failedTurn == null;
    if (replacing && target == index && focus == _focus && prose == null) {
      return;
    }
    _pauseReading();
    if (chapter != null) {
      _resume = (chapter: index, progress: fraction);
      activity?.clock.progress(fraction);
      unawaited(_save());
    }
    final nextChapter = target == index + 1;
    // Retry starts with the failed index already selected and its previous
    // edition cleared. Keep the original turn's restrictions and intent.
    final retry = target == index ? _failedTurn : null;
    final requireLocal = localOnly || (retry?.localOnly ?? false);
    final follow = retry?.following ?? (following || nextChapter);
    final continuingTranslation =
        retry?.translated ??
        (follow &&
            focus == null &&
            !showOriginal &&
            translated != null &&
            _translationPreview == null);
    final canReuse =
        nextChapter &&
        focus == null &&
        !_needsReview &&
        !_cachePressure &&
        !widget.settings.readerOptions.filteredSteps &&
        widget.settings.preloadNextChapter &&
        !widget.settings.incognito &&
        _security?.sealed != true &&
        identical(_security, _preloadOwner) &&
        _security?.coverSession == _preloadSession;
    final staged = canReuse ? _preparedNext : null;
    final hit = canReuse && target != widget.start ? _prefetched : null;
    _clearOfflinePreload();
    _cancelWifiPreload();
    _cachePressure = false;
    final revision = ++generation;
    _debounce?.cancel();
    setState(() {
      _awaitingReveal = false;
      _stream = GlobalKey<InfiniteReaderState>();
      _pager = GlobalKey<PagedChapterState>();
      _imageViewer = GlobalKey<ImageChapterViewerState>();
      _imagePreview = false;
      _previewPage = null;
      _previewPosition = null;
      fraction = target == _resume.chapter ? _resume.progress : 0;
      if (_singleHeading != null && target != index) {
        _singleHeading = nextHeading;
      }
      index = target;
      _spoken = null;
      chapter = null;
      _timedText = null;
      original = null;
      _images = null;
      _highlightOffsets = null;
      _setTranslation(null);
      _focus = focus;
      showOriginal = focus != null;
      _failedTurn = null;
      _onlineChapter = null;
    });
    _syncActivity();
    bool current() => mounted && revision == generation;
    // A final checkpoint can require a decision. Hold the current read (or
    // its failure) until Back is committed or cancelled, without retrying it.
    Future<void> waitForExit() async {
      while (current() && closing) {
        await _leaving!.future;
      }
    }

    final positionSession = _positionSession();
    try {
      // Repeated key presses and fast chapter taps may supersede a read
      // before its result arrives. Dispatch just the latest replacement.
      if (replacing) {
        await WidgetsBinding.instance.endOfFrame;
      }
      // Disposal can enqueue one last illustrated checkpoint. Cross the
      // boundary only after it has proved the corresponding library revision.
      final checkpoint = _illustratedVisit.checkpoint;
      if (checkpoint != null) {
        await checkpoint;
        if (!current()) return;
        if (identical(_illustratedVisit.checkpoint, checkpoint)) {
          _illustratedVisit.checkpoint = null;
          final stamp = _illustratedVisit.takePosition(
            _security,
            widget.settings.incognito,
          );
          if (stamp != null && positionSession() && !_needsReview) {
            _acknowledged = stamp;
            _lastRequested = null;
          }
        }
      }
      if (closing) await waitForExit();
      if (!mounted || revision != generation) return;
      if (!requireLocal && !_currentHeading.available) {
        // A direct turn already read this exact row. Only a deferred
        // replacement crossed another frame since its heading was approved.
        final latest = nextHeading != null && !replacing
            ? nextHeading
            : await widget.library.headingAt(widget.book.id, target);
        if (closing) await waitForExit();
        if (!mounted || !current()) return;
        if (latest == null || latest.title != _currentHeading.title) {
          throw const SourceFailure(SourceIssue.changed);
        }
        if (!latest.available) {
          // Initial opens start in initState. Bind the route after the local
          // heading lookup, once didChangeDependencies has supplied it.
          final route = _readerRoute;
          final downloads = DownloadScope.of(context);
          bool ownsChapter() =>
              current() &&
              !closing &&
              !_drawerOpen &&
              identical(route, _readerRoute) &&
              route?.isActive == true &&
              positionSession() &&
              identical(downloads, DownloadScope.of(context));
          // The verification page pops before the inherited visibility
          // update arrives. Consult the route itself on resume.
          bool active() =>
              ownsChapter() && route?.isCurrent == true && readerInForeground;
          if (!active()) throw const SourceFailure(SourceIssue.cancelled);
          if (!identical(downloads.library, widget.library)) {
            throw const SourceFailure(SourceIssue.changed);
          }
          LinkedIllustratedReader? online;
          await downloads.readNow(
            widget.book.id,
            target,
            active,
            whilePresented: ownsChapter,
            missing: SourceIssue.backupMissing,
            expectedSourceId: widget.book.sourceId,
            checkedHeading: latest,
            prose: prose,
            openPages: (link, source, remote) async {
              // Let the preceding local save settle before Rust captures the
              // linked chapter's compare-and-swap baseline.
              await _writing;
              if (!active()) return false;
              online = await linkedIllustratedReader(
                registry: downloads.registry,
                library: downloads.library,
                link: link,
                source: source,
                bookId: widget.book.id,
                ordinal: target,
                chapter: remote,
                visit: _illustratedVisit,
                onText: () {
                  if (!active()) return;
                  unawaited(
                    _open(
                      target,
                      focus: focus,
                      prose: (
                        source: source,
                        revision: link.revision,
                        chapter: remote.url,
                      ),
                    ),
                  );
                },
                current: active,
              );
              return online != null;
            },
          );
          if (!current()) return;
          if (!active()) throw const SourceFailure(SourceIssue.cancelled);
          if (online != null) {
            setState(() => _onlineChapter = online);
            _syncBookLayout(true);
            return;
          }
        }
        if (!mounted || revision != generation) return;
      }
      final PreparedReading section;
      ReaderPosition? opened;
      String? cached;
      var translationUnavailable = false;
      if (widget.library case final ReaderChapterOpener reader) {
        OpenedReading? validated;
        if (staged != null &&
            staged.index == target &&
            staged.bookId == widget.book.id &&
            staged.reading.original.title == _currentHeading.title &&
            reader is ReaderPreloader) {
          try {
            validated = await reader.openPreloaded(staged);
          } catch (_) {
            // A stale prefetch or an older server must not block a regular open.
          }
          if (closing) await waitForExit();
          if (!mounted || revision != generation) return;
        }
        final snapshot =
            validated ?? await reader.openReading(widget.book.id, target);
        section = snapshot.reading;
        opened = snapshot.position;
        cached = snapshot.translation;
        translationUnavailable = snapshot.translationUnavailable;
      } else {
        final ReaderSection part;
        if (hit != null && hit.index == target) {
          part = hit;
        } else {
          part = await _readSection(
            target,
            active: current,
            onPosition: (position) => opened = position,
          );
          if (closing) await waitForExit();
          if (!mounted || revision != generation) return;
        }
        section = (
          original: part.original,
          prepared: part.prepared,
          images: part.images,
          highlightOffsets: part.highlightOffsets,
        );
        try {
          final saved = await savedTranslations.load(
            widget.book.id,
            target,
            matching: true,
          );
          cached = saved?.text;
        } catch (_) {
          translationUnavailable = true;
        }
      }
      if (closing) await waitForExit();
      if (!mounted || revision != generation) return;
      if (!positionSession()) {
        throw const SourceFailure(SourceIssue.cancelled);
      }
      // A catalog can outlive a provider refresh in another window.
      if (section.original.title != _currentHeading.title) {
        if (focus != null) notify(context, context.l10n.noteChanged);
        throw const SourceFailure(SourceIssue.changed);
      }
      if (_lastRequested == null) _opened ??= opened;
      if (focus != null && !focus.isBookmark) {
        final raw = section.original;
        final range = focus.resolve(
          raw.text,
          bookId: widget.book.id,
          index: target,
        );
        if (range == null ||
            (focus.title != null && focus.title != raw.title)) {
          notify(context, context.l10n.noteChanged);
          throw const SourceFailure(SourceIssue.changed);
        }
        _revealPassage(
          target,
          (
            reading: section,
            position: opened,
            translation: cached,
            translationUnavailable: translationUnavailable,
          ),
          range,
          false,
          true,
          notebook: focus,
        );
        return;
      }
      final expectedTranslation =
          continuingTranslation &&
          widget.settings.autoTranslateNext &&
          section.original.text.isNotEmpty;
      final missing = expectedTranslation && (cached == null || cached.isEmpty);
      if (_security?.sealed != true && _readerRoute?.isCurrent == true) {
        if (translationUnavailable) {
          notify(context, context.l10n.savedTranslationLoadFailed);
        } else if (missing) {
          notify(context, context.l10n.readingFlowNoMatchingTranslation);
        }
      }
      setState(() {
        // Publish only a successful, title-matched local open. The drawer,
        // continuous reader and offline stepper share this catalog.
        if (!_currentHeading.available) {
          if (_singleHeading != null) {
            _singleHeading = _storedHeading(_currentHeading);
          } else if (_ownsChapterRows) {
            _chapters[target] = _storedHeading(_chapters[target]);
          } else {
            // Keep the caller's catalog immutable. Subsequent chapter opens
            // update our own row without copying a long book on every turn.
            _chapters = _withStoredChapter(_chapters, target);
            _ownsChapterRows = true;
          }
        }
        _pages.value = null;
        _position.value = fraction;
        original = section.original;
        _images = section.images;
        _highlightOffsets = section.highlightOffsets;
        chapter = section.prepared;
        _setTranslation(
          cached,
          unavailable: translationUnavailable || missing,
          show: follow
              ? widget.settings.autoTranslateNext
              : widget.settings.showTranslatedContent,
        );
      });
      _syncActivity();
      if (_pendingOpenSpeech) {
        _pendingOpenSpeech = false;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _openListeningIfActive(bookId: widget.book.id);
        });
      }
      final next = target + 1;
      if (_singleHeading == null &&
          !_infinite &&
          !widget.settings.readerOptions.filteredSteps &&
          widget.settings.preloadNextChapter &&
          next < _chapterCount &&
          !_chapters[next].available) {
        _scheduleWifiPreload(next, revision, _chapters[next].title);
      }
      if (focus == null && positionSession()) {
        unawaited(_save());
      }
    } catch (e) {
      if (closing) await waitForExit();
      if (mounted &&
          revision == generation &&
          _readerRoute?.isActive != false) {
        final sameSession = positionSession();
        setState(() {
          _failedTurn = (
            issue: !sameSession
                ? SourceIssue.cancelled
                : e is SourceFailure
                ? e.issue
                : SourceIssue.readChapter,
            localOnly: requireLocal,
            following: follow,
            translated: sameSession && continuingTranslation,
          );
        });
      }
    }
  }

  Future<ReaderSection> _readSection(
    int target, {
    void Function(ReaderPosition)? onPosition,
    bool Function()? active,
  }) async {
    final book = widget.book.id;
    if (widget.library case final PreparedChapterReader reader) {
      final part = await reader.readPrepared(
        book,
        target,
        onPosition: onPosition,
      );
      return (
        index: target,
        original: part.original,
        prepared: part.prepared,
        images: part.images,
        highlightOffsets: part.highlightOffsets,
      );
    }
    final raw = await widget.library.read(book, target);
    if (active?.call() == false) {
      throw const SourceFailure(SourceIssue.cancelled);
    }
    final text = await applyReadingRules(bookId: book, text: raw.text);
    return (
      index: target,
      original: raw,
      images: null,
      highlightOffsets: null,
      prepared: (title: raw.title, text: text),
    );
  }

  void _visibleSection(ReaderSection section, double next) {
    if (!_displayActive || !_infinite) return;
    if (_find?.temporary == true || _find?.previewingSelection == true) return;
    if (section.index != index) {
      _auto.stop();
      _debounce?.cancel();
      if (section.index > index) fraction = 1;
      activity?.clock.progress(fraction);
      unawaited(_save());
      setState(() {
        index = section.index;
        _previewPage = null;
        _previewPosition = null;
        _setTranslation(null);
        original = section.original;
        _images = section.images;
        _highlightOffsets = section.highlightOffsets;
        chapter = section.prepared;
        _focus = null;
        _spoken = null;
        fraction = next;
      });
      _syncActivity();
    }
    _record(next);
  }

  Future<void> _save() {
    if (chapter == null ||
        _awaitingReveal ||
        widget.settings.incognito ||
        _security?.sealed == true ||
        _lastRequested == (index, fraction)) {
      return _writing;
    }
    _lastRequested = (index, fraction);
    return _needsReview ? _writing : _queueSave(index, fraction);
  }

  void _reportPositionIssue() {
    if (!mounted ||
        closing ||
        widget.settings.incognito ||
        _security?.sealed == true) {
      return;
    }
    final labels = context.l10n;
    notify(
      context,
      _conflict != null
          ? labels.readerPositionChanged
          : labels.readerSaveProgressFailed,
      behavior: SnackBarBehavior.fixed,
    );
  }

  Future<void> _queueSave(int current, double value) {
    final repo = widget.library;
    final book = widget.book;
    final id = book.id;
    final total = _chapterCount;
    final preferences = widget.settings;
    final session = _positionSession();
    late final Future<void> pending;
    bool canWrite() {
      if (session() && !preferences.incognito) return true;
      // Permit a fresh save of the same location after unlocking. Never
      // remove a newer request's duplicate suppression.
      if (identical(_writing, pending)) _lastRequested = null;
      return false;
    }

    pending = _writing
        .then((_) async {
          if (!canWrite() || _needsReview) return;
          if (repo case final CheckedReaderPositions checked) {
            // Only the first displayed read may establish a baseline. Never
            // adopt a later chapter's snapshot or a prefetch as approval.
            var expected = _acknowledged;
            if (expected == null) {
              final opening = _opened ?? await checked.readerPosition(id);
              if (!canWrite()) return;
              if (opening.chapter != book.chapter ||
                  opening.progress != book.progress ||
                  opening.lastRead != book.lastRead) {
                _conflict = opening;
                _reportPositionIssue();
                return;
              }
              expected = opening.revision;
              _acknowledged = expected;
            }
            final result = await checked.savePosition(
              id,
              current,
              value,
              expectedRevision: expected,
            );
            if (!result.saved) {
              _conflict = result.current;
              if (session()) _reportPositionIssue();
              return;
            }
            _acknowledged = result.current.revision;
          } else {
            await repo.position(id, current, value);
          }
          if (value >= 1 &&
              trackingSupported &&
              session() &&
              !preferences.incognito) {
            unawaited(
              recordTrackingProgress(
                bookId: id,
                chapter: current + 1,
                chapterCount: total,
                incognito: preferences.incognito,
              ),
            );
          }
        })
        .catchError((Object _) {
          _saveFailed = true;
          if (session()) _reportPositionIssue();
        });
    return _writing = pending;
  }

  void _record(double next) {
    if (chapter == null ||
        closing ||
        _imagePreview ||
        _security?.sealed == true) {
      return;
    }
    // A cleaned or translated hit is a transient location. Its reveal can
    // generate scroll and page callbacks, including during IME reflow.
    if (_find?.temporary == true) {
      if (_paged) _temporaryFindPage = next;
      return;
    }
    // Paged layout republishes its exact anchor when the field and keyboard
    // close. Wait for a different position before resuming progress writes.
    if (_paged && _temporaryFindPage == next && !_awaitingReveal) return;
    _temporaryFindPage = null;
    // A selected passage may reveal a different occurrence while the IME is
    // open. Only an intentional scroll or match navigation commits that move.
    if (_find?.previewingSelection == true) return;
    _awaitingReveal = false;
    final focus = _speechFocus;
    if (focus != null && (!_paged || _pages.value != null)) {
      final revision = generation;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && revision == generation && _speechFocus == focus) {
          setState(() => _speechFocus = null);
        }
      });
    }
    fraction = next.clamp(0, 1);
    // Keep every sample for resume and statistics. During auto-scroll
    // only the rounded percentage is visible, not the slider thumb.
    final previous = _position.value;
    if (_paged ||
        _viewingImages ||
        fraction == 0 ||
        fraction == 1 ||
        (!_auto.running && (previous - fraction).abs() >= 0.0005) ||
        (previous * 100).round() != (fraction * 100).round()) {
      _position.value = fraction;
    }
    activity?.clock.progress(fraction);
    if (_debounce?.isActive != true &&
        _lastRequested == (index, fraction) &&
        _position.value == fraction) {
      return;
    }
    // A fling can deliver hundreds of updates. Reset the quiet period in
    // place and rearm only when the existing timer actually fires.
    if (_debounce?.isActive == true) {
      if (_auto.running) return;
      if (_idle.isRunning) {
        _idle.reset();
        return;
      }
      _debounce!.cancel();
    }
    if (_auto.running) {
      _idle.stop();
      _debounce = Timer(const Duration(seconds: 10), _flushProgress);
    } else {
      _idle
        ..reset()
        ..start();
      _debounce = Timer(_saveDelay, _flushProgress);
    }
  }

  void _flushProgress() {
    if (!mounted || closing) return;
    if (_idle.isRunning) {
      final remaining = _saveDelay - _idle.elapsed;
      if (remaining > Duration.zero) {
        _debounce = Timer(remaining, _flushProgress);
        return;
      }
      _idle.stop();
    }
    _debounce = null;
    if (!_auto.running) _position.value = fraction;
    unawaited(_save());
  }

  void _seek(double value) {
    _layoutRequest++;
    _auto.stop();
    if (_viewingImages) {
      _imageViewer.currentState?.seek(value);
    } else if (_paged) {
      _pager.currentState?.seek(value);
    } else if (_infinite) {
      _stream.currentState?.seek(value);
    } else if (scroll.positions.length == 1) {
      final position = scroll.position;
      if (!position.hasContentDimensions ||
          !position.maxScrollExtent.isFinite) {
        return;
      }
      final target = value.clamp(0.0, 1.0) * position.maxScrollExtent;
      if ((target - position.pixels).abs() > .01) position.jumpTo(target);
    }
  }

  void _showControls() {
    if (!mounted || closing || chrome) return;
    _move(ReadingAction.controls);
  }

  void _move(ReadingAction action) {
    if (!_displayActive || _checkingTurn) return;
    if (_find != null) {
      _findField.unfocus();
      return;
    }
    _auto.stop();
    if (action == ReadingAction.controls) {
      setState(() => chrome = !chrome);
      _syncDisplay();
      return;
    }
    final forward = action == ReadingAction.forward;
    if (_viewingImages) {
      _imageViewer.currentState?.step(forward);
      return;
    }
    if (_paged) {
      unawaited(_pager.currentState?.step(forward));
      return;
    }
    scroll.movePage(
      context,
      forward: forward,
      animate: widget.settings.readerOptions.animate,
      onBoundary: () {
        if (forward && _infinite) {
          unawaited(_stream.currentState?.advance());
        } else {
          _boundary(action);
        }
      },
    );
  }

  ({Object id, bool forward})? _chapterStep;

  Future<void> _stepChapter(bool forward, {bool automatic = false}) async {
    if (!_acceptsInput || _find != null || _chapterStep?.forward == forward) {
      return;
    }
    final options = widget.settings.readerOptions;
    final anchor = index;
    final immediate = anchor + (forward ? 1 : -1);
    if (immediate < 0 || immediate >= _chapterCount) return;
    if (!options.filteredSteps) {
      await _open(immediate, localOnly: automatic);
      return;
    }
    final library = widget.library;
    if (library is! ChapterStepReader) {
      notify(context, context.l10n.stepUpgrade);
      return;
    }
    final local = automatic || options.offlineChapterSteps;
    final pending = _headingRequest;
    // A direct filtered turn has already resolved its adjacent chapter.
    // Key repeats need not query it again while that heading is loading.
    if (pending != null &&
        pending.turn.expected != null &&
        pending.turn.following == forward &&
        pending.turn.localOnly == local &&
        pending.current()) {
      return;
    }
    final revision = generation;
    final security = _security;
    final session = security?.coverSession;
    final private = widget.settings.incognito;
    final ticket = (id: Object(), forward: forward);
    _pauseReading();
    setState(() {
      // Retire an old heading before waiting on the opposite lookup.
      _headingRequest = null;
      _chapterStep = ticket;
    });
    bool current() =>
        _acceptsInput &&
        _find == null &&
        ticket == _chapterStep &&
        index == anchor &&
        revision == generation &&
        identical(library, widget.library) &&
        identical(options, widget.settings.readerOptions) &&
        identical(security, _security) &&
        security?.coverSession == session &&
        private == widget.settings.incognito;
    try {
      final row = await (library as ChapterStepReader).adjacentChapter(
        widget.book.id,
        anchor,
        forward: forward,
        unreadOnly: options.skipReadChapters,
        offlineOnly: local,
        skipRepeat: options.skipRepeatedTitles,
      );
      if (!mounted || !current()) return;
      if (row == null) {
        if (automatic) unawaited(_save());
        notify(context, context.l10n.stepNoMatch);
        return;
      }
      if (row.index < 0 ||
          row.index >= _chapterCount ||
          (_singleHeading == null && row.title != _chapters[row.index].title)) {
        throw ChapterStepIssue.stale;
      }
      // The requested chapter is still opened through the normal guarded path.
      await _open(
        row.index,
        localOnly: local,
        following: forward,
        expectedHeading: row.title,
      );
    } catch (error) {
      if (!mounted || !current()) return;
      final s = context.l10n;
      notify(context, switch (error) {
        ChapterStepIssue.upgrade => s.stepUpgrade,
        ChapterStepIssue.stale => s.noteChanged,
        _ => s.stepFailed,
      });
    } finally {
      if (mounted && ticket == _chapterStep) {
        setState(() => _chapterStep = null);
      }
    }
  }

  void _boundary(ReadingAction action) {
    if (!_displayActive || _checkingTurn) return;
    if (action == ReadingAction.backward) {
      unawaited(_stepChapter(false));
    } else if (action == ReadingAction.forward) {
      fraction = 1;
      unawaited(index == _chapterCount - 1 ? _leave() : _stepChapter(true));
    }
  }

  void _horizontal(bool right) {
    if (!_acceptsInput) return;
    if (_viewingImages) {
      final forward = right != (_imageMode == 'rtl');
      _move(forward ? ReadingAction.forward : ReadingAction.backward);
    } else if (_paged) {
      _move(right ? ReadingAction.forward : ReadingAction.backward);
    } else {
      unawaited(_stepChapter(right));
    }
  }

  final _scaffold = GlobalKey<ScaffoldState>();
  bool _drawerOpen = false;

  void _catalogResult(
    List<ChapterInfo>? rows,
    String? revision, {
    ChapterHeadingWindow? window,
  }) {
    final wasInfinite = _infinite;
    setState(() {
      _drawerWindow = window;
      _catalogFailed = rows == null && window == null;
      if (rows == null) return;
      _chapters = rows;
      _ownsChapterRows = false;
      _bookmarkRevision = revision;
      _reviewSupport = revision != null;
      _singleHeading = null;
    });
    if (rows == null) return;
    _syncDisplay();
    if (wasInfinite != _infinite) _preserveLayoutPosition();
  }

  void _retryHeadings() {
    setState(() => _catalogFailed = false);
    unawaited(_requireCatalog(drawerOnly: _drawerOpen));
  }

  void _drawerChanged(bool open) {
    if (!mounted) return;
    final action = _afterDrawerClose;
    setState(() {
      _drawerOpen = open;
      _afterDrawerClose = null;
      if (open) {
        _catalogFailed = false;
      } else {
        _drawerWindow = null;
        if (_catalogForDrawer) {
          _catalogTicket = null;
          _catalogRead = null;
          _catalogForDrawer = false;
        }
      }
    });
    _syncDisplay();
    if (!open) action?.call();
  }

  void _jumpToTextPage() {
    if (!_displayActive ||
        !_paged ||
        _viewingImages ||
        _find != null ||
        _awaitingReveal ||
        (_pages.value?.count ?? 0) < 2) {
      return;
    }
    unawaited(_pager.currentState?.jumpToPage(current: _editionGuard()));
  }

  Future<void> _mark(int target, bool shown, bool Function() owns) async {
    if (marking ||
        !owns() ||
        !_displayActive ||
        target != index ||
        _marked(target) != shown) {
      return;
    }
    if (_singleHeading != null &&
        (widget.library is! ChapterWindowReader || _catalogRead != null)) {
      if (!await _requireCatalog() ||
          !mounted ||
          !owns() ||
          !_displayActive ||
          target != index ||
          marking) {
        return;
      }
      if (_marked(target) != shown) {
        notify(context, context.l10n.readingFlowBookmarksRefreshed);
        return;
      }
    }
    final library = widget.library;
    final book = widget.book;
    final rows = _chapters;
    final route = _readerRoute;
    final raw = original;
    if (_catalogChanged || raw == null || raw.title != _currentHeading.title) {
      notify(context, context.l10n.readingFlowBookmarkCatalogChanged);
      return;
    }
    bool current() =>
        owns() &&
        _displayActive &&
        identical(route, _readerRoute) &&
        identical(book, widget.book) &&
        identical(rows, _chapters) &&
        target == index &&
        raw == original;
    setState(() => marking = true);
    try {
      if (_singleHeading != null &&
          _rowBookmarkSupport != false &&
          library is ReaderBookmarkStore &&
          await _markDirect(
            library as ReaderBookmarkStore,
            target,
            shown,
            current,
          )) {
        return;
      }
      if (!current()) return;
      if (library case final ReviewedChapters reviewed
          when _reviewSupport != false || _singleHeading != null) {
        if (_singleHeading != null ||
            _bookmarkRevision == null ||
            _refreshBookmarks) {
          if (!await _reviewBookmarks(reviewed, target, shown, current)) return;
        }
        if (!current() || _marked(target) != shown) return;
        final revision = _bookmarkRevision;
        if (revision != null) {
          try {
            final result = await reviewed.changeChapterFlags(
              book.id,
              [target],
              bookmark: true,
              value: !shown,
              revision: revision,
            );
            if (!current()) return;
            if (result.revision.isEmpty ||
                result.changed.length != 1 ||
                result.changed.single != target) {
              _refreshBookmarks = true;
            } else {
              _bookmarkRevision = result.revision;
              _setBookmark(target, !shown);
            }
          } on ChapterFlagsIssue catch (issue) {
            if (issue != ChapterFlagsIssue.stale) rethrow;
            if (!current()) return;
            _refreshBookmarks = true;
          }
          if (_refreshBookmarks) {
            await _reviewBookmarks(reviewed, target, shown, current);
          }
          return;
        }
      }
      // Only a reader that has never received a revision may use the old
      // single-chapter operation. A rejected review is never downgraded.
      if (_reviewSupport == true) throw ChapterFlagsIssue.unavailable;
      if (!current()) return;
      await library.bookmark(book.id, target, !shown);
      if (current()) _setBookmark(target, !shown);
    } on ChapterFlagsIssue {
      if (mounted && current()) {
        notify(context, context.l10n.bookFlowFlagsUnavailable);
      }
    } catch (_) {
      if (mounted && current()) {
        notify(context, context.l10n.readerBookmarkFailed);
      }
    } finally {
      if (mounted) {
        setState(() => marking = false);
        if (_singleHeading != null) _syncDisplay();
      }
    }
  }

  // Supplied chapter lists may predate reviewed flags. Resolve once on the
  // first edit, then only after a conflict. Never replace the reading list.
  Future<bool> _reviewBookmarks(
    ReviewedChapters reviewed,
    int target,
    bool shown,
    bool Function() current,
  ) async {
    final id = widget.book.id;
    if (_singleHeading != null && reviewed is ChapterWindowReader) {
      return _reviewCurrentBookmark(
        reviewed as ChapterWindowReader,
        target,
        shown,
        current,
      );
    }
    final snapshot = await reviewed.chapterCatalog(id, current: current);
    // Remember host support even if the user left this chapter mid-read.
    // The returned rows and revision still require the original tap owner.
    if (snapshot != null &&
        mounted &&
        id == widget.book.id &&
        identical(reviewed, widget.library)) {
      _reviewSupport = true;
    }
    if (!current()) return false;
    if (snapshot == null) {
      if (_reviewSupport == true) throw ChapterFlagsIssue.unavailable;
      _reviewSupport = false;
      return true;
    }
    if (snapshot.bookmarkRevision.isEmpty) throw ChapterFlagsIssue.unavailable;
    final rows = _chapters;
    final fresh = snapshot.rows;
    final next = <bool>[];
    final budget = Stopwatch()..start();
    if (fresh.length == rows.length) {
      for (var i = 0; i < fresh.length; i++) {
        if (fresh[i].title != rows[i].title) break;
        next.add(fresh[i].bookmarked);
        if (i % 256 == 255 && budget.elapsedMicroseconds >= 2500) {
          await WidgetsBinding.instance.endOfFrame;
          if (!current()) return false;
          budget.reset();
        }
      }
    }
    if (!mounted || !current()) return false;
    if (next.length != rows.length) {
      _catalogChanged = true;
      notify(context, context.l10n.readingFlowBookmarkCatalogChanged);
      return false;
    }
    final changed = _refreshBookmarks || next[target] != shown;
    _bookmarkRevision = snapshot.bookmarkRevision;
    _refreshBookmarks = false;
    _editedMarks = next;
    if (changed) {
      notify(context, context.l10n.readingFlowBookmarksRefreshed);
    }
    return !changed;
  }

  bool _openListeningIfActive({int? bookId}) {
    if (!mounted ||
        !_displayActive ||
        _readerRoute?.isCurrent != true ||
        (bookId != null && widget.book.id != bookId)) {
      return false;
    }
    final part = displayed;
    if (part == null || part.text.isEmpty || !speechSupported) return false;
    unawaited(_listen(part));
    return true;
  }

  @override
  void dispose() {
    _activeReaders.remove(this);
    WidgetsBinding.instance.removeObserver(this);
    _visible = false;
    unawaited(_keys.dispose());
    _clearFind();
    _readerFocus.dispose();
    _findField.dispose();
    _clearOfflinePreload();
    _cancelWifiPreload();
    _debounce?.cancel();
    _auto.removeListener(_scrollStateChanged);
    readingRulesChanged.removeListener(_rulesChanged);
    _session.stop();
    _breakTimer?.cancel();
    lifecycle.dispose();
    widget.settings.removeListener(_settingsChanged);
    _position.dispose();
    _pages.dispose();
    _display.update(false);
    if (!closing) {
      activity?.clock.show(null, 0);
      unawaited(_save());
    }
    _auto.dispose();
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_onlineChapter case final reader?) return _illustratedChapter(reader);
    final last = index == _chapterCount - 1;
    final part = displayed;
    // Loading temporarily masks the controls. Never change the reader's
    // choice, even if the request fails or a later turn supersedes it.
    final waitingForLayout =
        _viewingImages &&
        _layoutAccess &&
        !_layouts.ready &&
        _imageViewer.currentState == null;
    final loading =
        _checkingTurn ||
        (part == null && _failedTurn == null) ||
        waitingForLayout ||
        (part != null &&
            _paged &&
            !_viewingImages &&
            _pager.currentState?.hasFirstLayout != true);
    final showNavigation =
        !loading && chrome && !_viewingImages && _find == null;
    final settings = widget.settings;
    final title = part?.title ?? _currentHeading.title;
    final strings = context.l10n;
    return PopScope<void>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_drawerOpen) {
          _scaffold.currentState?.closeDrawer();
          return;
        }
        if (_find != null) {
          _closeFind();
          return;
        }
        if (_imagePreview) {
          _setImagePreview(false);
          return;
        }
        unawaited(_leave());
      },
      child: CallbackShortcuts(
        bindings: _drawerOpen
            ? const {}
            : {
                if (!loading && _canFind) ...{
                  const SingleActivator(LogicalKeyboardKey.keyF, control: true):
                      _startFind,
                  const SingleActivator(LogicalKeyboardKey.keyF, meta: true):
                      _startFind,
                },
                if (_find != null)
                  const SingleActivator(LogicalKeyboardKey.escape): _closeFind
                else ...{
                  if (loading || part == null)
                    const SingleActivator(
                      LogicalKeyboardKey.escape,
                      includeRepeats: false,
                    ): () =>
                        Navigator.maybePop(context),
                  if (!loading && _paged && !_viewingImages)
                    const SingleActivator(
                      LogicalKeyboardKey.keyG,
                      includeRepeats: false,
                    ): _jumpToTextPage,
                  for (final key in [
                    LogicalKeyboardKey.pageDown,
                    LogicalKeyboardKey.arrowDown,
                    LogicalKeyboardKey.space,
                  ])
                    SingleActivator(key): () => _move(ReadingAction.forward),
                  for (final key in [
                    LogicalKeyboardKey.pageUp,
                    LogicalKeyboardKey.arrowUp,
                  ])
                    SingleActivator(key): () => _move(ReadingAction.backward),
                  if (!_paged && !_viewingImages)
                    for (final shortcut in const [
                      SingleActivator(
                        LogicalKeyboardKey.pause,
                        includeRepeats: false,
                      ),
                      SingleActivator(
                        LogicalKeyboardKey.space,
                        control: true,
                        includeRepeats: false,
                      ),
                    ])
                      shortcut: _toggleAutoScroll,
                  const SingleActivator(LogicalKeyboardKey.home): () {
                    if (!loading && _displayActive) _seek(0);
                  },
                  const SingleActivator(LogicalKeyboardKey.end): () {
                    if (!loading && _displayActive) _seek(1);
                  },
                  const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
                      _horizontal(false),
                  const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
                      _horizontal(true),
                  ..._chapterShortcuts(
                    (forward) => unawaited(_stepChapter(forward)),
                  ),
                },
              },
        child: Focus(
          focusNode: _readerFocus,
          autofocus: true,
          child: Scaffold(
            key: _scaffold,
            // A page-number dialog must not repaginate the book underneath it.
            resizeToAvoidBottomInset:
                !_paged || _viewingImages || _find != null || _drawerOpen,
            backgroundColor: _viewingImages
                ? Theme.of(context).colorScheme.surfaceContainerLowest
                : null,
            drawerEnableOpenDragGesture: !loading && _find == null,
            drawerEdgeDragWidth: 44,
            onDrawerChanged: _drawerChanged,
            drawer: _chapterDrawer(),
            // Keep transient notices above chapter controls without changing
            // the reading viewport when the controls appear or disappear.
            extendBody: part != null,
            bottomNavigationBar: showNavigation
                ? _toolbarKeys(
                    ReaderNavigationBar(
                      index: index,
                      count: _chapterCount,
                      chapterTitle: title,
                      titleAt: (i) => i == index
                          ? title
                          : _singleHeading == null
                          ? _chapters[i].title
                          : context.l10n.chapterPosition(i + 1, _chapterCount),
                      jumpToChapter: part == null ? null : (i) => _open(i),
                      progress: _position,
                      autoScroll: _paged || part == null ? null : _auto,
                      seek: part == null ? null : _seek,
                      previous: index == 0 ? null : () => _stepChapter(false),
                      next: last ? null : () => _stepChapter(true),
                      chapters: () => _scaffold.currentState?.openDrawer(),
                      onListen:
                          speechSupported &&
                              part != null &&
                              part.text.isNotEmpty
                          ? () => _listen(part)
                          : null,
                      onSettings: _showPreferences,
                    ),
                  )
                : null,
            body: MediaQuery(
              data: MediaQuery.of(context),
              child: _findLayout(
                Stack(
                  children: [
                    if (part != null && !waitingForLayout)
                      Positioned.fill(
                        // Keep the current position while checking a heading
                        // and let the first page lay out at its final size.
                        child: Visibility(
                          visible: !loading,
                          maintainState: true,
                          child: SafeArea(
                            top: _find == null,
                            child: _viewingImages
                                ? _imageContent(last)
                                : ReaderBackdropSurface(
                                    settings: settings,
                                    child: _content(part, last),
                                  ),
                          ),
                        ),
                      ),
                    if (loading)
                      Positioned.fill(
                        child: _toolbarKeys(const ReaderLoadView()),
                      )
                    else if (part == null)
                      Positioned.fill(child: _readFailure(_failedTurn!.issue))
                    else if (_find == null)
                      Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        child: chrome
                            ? _toolbarKeys(_topBar(part))
                            // Keep the heading reachable beyond the first viewport.
                            // A sibling leaves the text and scroll semantics intact.
                            : SafeArea(
                                bottom: false,
                                child: Semantics(
                                  container: true,
                                  header: true,
                                  button: true,
                                  label: strings.readerShowControls(
                                    title.isEmpty
                                        ? strings.bookOrdinal(
                                            strings.formatNumber(index + 1),
                                          )
                                        : title,
                                  ),
                                  onTap: _showControls,
                                  child: const SizedBox(
                                    height: kMinInteractiveDimension,
                                  ),
                                ),
                              ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _readFailure(SourceIssue issue) {
    final s = context.l10n;
    final revision = generation;
    Widget panel(Widget? siteAction) => EmptyPanel(
      title: s.safeSourceReadTitle,
      message: issue.label(s),
      action: Wrap(
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          FilledButton(
            onPressed: () {
              if (!_acceptsInput || _checkingTurn || generation != revision) {
                return;
              }
              unawaited(_open(index, focus: _focus));
            },
            child: Text(s.retry),
          ),
          ?siteAction,
        ],
      ),
    );
    if (!chrome) {
      return _toolbarKeys(ReaderLoadView(child: _withChapterSite(panel)));
    }
    return _toolbarKeys(
      Column(
        children: [
          _topBar(null),
          Expanded(child: SafeArea(top: false, child: panel(null))),
        ],
      ),
    );
  }

  // Keep the scrollable mounted and reserve real space for both the keyboard
  // and search controls, including when a narrow layout needs two rows.
  Widget _findLayout(Widget body) => Column(
    children: [
      if (_find case final search?)
        _findPanel(
          context,
          search: search,
          field: _findField,
          hint: search.prepared
              ? context.l10n.readerFindCleaned
              : search.temporary
              ? context.l10n.readingFlowFindSaved
              : null,
          onClose: _closeFind,
        ),
      Expanded(
        child: NotificationListener<UserScrollNotification>(
          onNotification: (event) {
            if (event.depth == 0 && event.direction != ScrollDirection.idle) {
              _openingSavedFind = null;
              _find?.acceptPosition();
            }
            return false;
          },
          child: Listener(
            onPointerDown: (_) => _openingSavedFind = null,
            child: body,
          ),
        ),
      ),
    ],
  );

  // Keep the Space page shortcut on the reading surface, including galleries.
  Widget _toolbarKeys(Widget bar) => Shortcuts(
    shortcuts: const {
      SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
    },
    child: bar,
  );

  Future<void> _showPreferences() async {
    _pauseReading();
    final revision = generation;
    final settings = widget.settings;
    await sheet<void>(
      context,
      PreferencesSheet(
        settings: settings,
        navigation: ReaderNavigationControls.sections,
        bookId: widget.book.id,
        bookTitle: widget.book.title,
        isTranslationVisible: () => _edition == null
            ? settings.showTranslatedContent
            : _showSaved && !showOriginal,
        displayTranslation: (enabled) {
          if (!mounted ||
              closing ||
              revision != generation ||
              _edition == null) {
            return;
          }
          setState(() {
            _focus = null;
            showOriginal = false;
            _editionChoice = null;
            _displayTranslation(enabled);
          });
          _preserveLayoutPosition();
        },
      ),
    );
  }

  Widget _topBar(Chapter? part) =>
      _withChapterSite((action) => _chapterBar(part, siteAction: action));

  Widget _withChapterSite(Widget Function(Widget?) build) {
    final downloads = DownloadScope.maybeOf(context);
    final book = widget.book;
    final id = book.sourceId;
    final entry = id == null ? null : downloads?.registry.find(id);
    if (id == null ||
        downloads == null ||
        !identical(downloads.library, widget.library) ||
        entry?.enabled == false ||
        entry?.source.extractorOnly == true ||
        _catalogChanged ||
        widget.settings.incognito ||
        _security?.sealed == true) {
      _siteMapping = null;
      return build(null);
    }
    // Offline text has no URL. Resolve just the visible chapter locally,
    // once per turn, and recheck the reviewed mapping on a deliberate tap.
    final key = (
      downloads,
      book.id,
      id,
      index,
      generation,
      entry,
      _security?.coverSession,
    );
    var mapping = _siteMapping;
    if (mapping == null || mapping.key != key) {
      mapping = _siteMapping = (
        key: key,
        read: downloads.chapterLinks(book.id, [index]),
      );
    }
    return FutureBuilder<LinkedSelection?>(
      key: ObjectKey(mapping.read),
      future: mapping.read,
      builder: (_, state) {
        final site = state.data;
        final url = site?.byIndex[index]?.url;
        if (site == null ||
            site.sourceId != id ||
            url == null ||
            !SourceSiteButton.hasPublicLocation(url)) {
          return build(null);
        }
        final current = _editionGuard();
        final rows = widget.chapters;
        return build(
          IconButton(
            tooltip: context.l10n.bookWebsite,
            icon: const Icon(Icons.public_rounded),
            onPressed: () async {
              if (!current() ||
                  !identical(widget.book, book) ||
                  !identical(widget.chapters, rows) ||
                  !_acceptsInput ||
                  _checkingTurn ||
                  _openingSite ||
                  _catalogChanged ||
                  !identical(DownloadScope.maybeOf(context), downloads) ||
                  entry != null &&
                      !identical(downloads.registry.find(id), entry)) {
                return;
              }
              _openingSite = true;
              _pauseReading();
              try {
                await _readerSource(site);
              } finally {
                _openingSite = false;
              }
            },
          ),
        );
      },
    );
  }

  Widget _chapterBar(Chapter? part, {Widget? siteAction}) {
    final canChoose =
        part != null &&
        !_viewingImages &&
        _edition != null &&
        !_awaitingReveal &&
        _find == null;
    final current = _editionGuard();
    final target = index;
    final shown = _marked(target);
    final book = widget.book;
    final rows = widget.chapters;
    bool sameChapter() =>
        current() &&
        identical(widget.book, book) &&
        identical(widget.chapters, rows);
    return ReaderTopBar(
      key: ValueKey((
        generation,
        index,
        _translationVersion,
        _security?.coverSession,
        widget.settings.incognito,
        _paged,
      )),
      title: widget.book.title,
      edition: canChoose ? _visibleEdition : null,
      onEditionOpened: _pauseReading,
      onEdition: (choice) {
        if (canChoose && current() && _readerRoute?.isCurrent == true) {
          _chooseEdition(choice);
        }
      },
      onFind: _canFind ? _startFind : null,
      siteAction: siteAction,
      counter: _viewingImages && part != null
          ? Text(
              part.title.isEmpty
                  ? context.l10n.chapterPosition(index + 1, _chapterCount)
                  : part.title,
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                color: Theme.of(context).appBarTheme.foregroundColor,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            )
          : _paged && part != null && widget.settings.showPageNumber
          ? ReaderCounter(
              index: index,
              count: _chapterCount,
              pages: _pages,
              onJumpToPage: _jumpToTextPage,
            )
          : null,
      bookmarked: shown,
      bookmarkBusy: marking,
      onBookmark: marking || part == null
          ? null
          : () => _mark(target, shown, sameChapter),
      onActions: part == null ? null : () => _showActions(part),
    );
  }

  Future<void> _showActions(Chapter part) async {
    if (closing || _security?.sealed == true || original == null) return;
    _pauseReading();
    final current = _editionGuard();
    final selected = await sheet<String>(
      context,
      Builder(builder: (context) => _readerActions(context, part)),
    );
    if (!mounted ||
        !current() ||
        selected == null ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    if (selected == 'reload') {
      await _open(index);
    } else {
      await _readerAction(selected);
    }
  }

  Widget _readerActions(BuildContext context, Chapter part) {
    final s = context.l10n;
    final hasText = !_viewingImages && part.text.isNotEmpty;
    final canTranslate = original?.text.isNotEmpty == true;
    final translations = [
      if (canTranslate) ('translate', Icons.translate_rounded, s.translate),
      if (translated == null && original?.text != chapter?.text)
        (
          'original',
          Icons.swap_horiz_rounded,
          showOriginal ? s.translationApplyReplacements : s.showOriginal,
        ),
      if (canTranslate &&
          _edition == null &&
          (_translationUnavailable || _infinite))
        (
          'load_translation',
          Icons.refresh_rounded,
          s.readingFlowLoadTranslation,
        ),
      if (index + 1 < _chapterCount)
        ('translate_next', Icons.skip_next_rounded, s.readerTranslateNext),
      if (!widget.settings.incognito && canTranslate)
        ('community_translation', Icons.groups_outlined, s.sharingTitle),
      if (_translationPreview != null)
        ('close_preview', Icons.close_rounded, s.chapterLanguageClosePreview)
      else if (_savedText != null)
        (
          'clear_translation',
          Icons.delete_outline_rounded,
          s.savedTranslationClear,
        ),
    ];
    return ReaderActionSheet(
      groups: [
        (
          s.chapter,
          [
            if (_imagePreview)
              ('pictures', Icons.subject_rounded, s.imageReaderText)
            else if (_hasImages && !_viewingImages)
              ('pictures', Icons.photo_library_outlined, s.imageReaderOpen),
            if (!_viewingImages)
              ('search', Icons.search_rounded, s.readingFlowSearchResults),
            ('notes', Icons.edit_note_rounded, s.bookNotes),
            ('reload', Icons.refresh_rounded, s.readerReloadChapter),
          ],
        ),
        if (!_imagePreview && translations.isNotEmpty)
          (s.translation, translations),
        if (hasText)
          (
            _visibleEdition == ReaderEdition.sideBySide ||
                    _visibleEdition == ReaderEdition.interleaved
                ? s.readingFlowShareTranslation
                : s.share,
            [
              ('quote', Icons.format_quote_rounded, s.readerSaveQuote),
              ('copy_quote', Icons.copy_rounded, s.quoteCopy),
              ('share', Icons.ios_share_rounded, s.readerShareChapter),
              ('art', Icons.brush_outlined, s.readerArtPrompt),
            ],
          ),
        (
          s.community,
          [
            ('comments', Icons.chat_bubble_outline_rounded, s.readerComments),
            ('review', Icons.rate_review_outlined, s.reviewChapter),
          ],
        ),
        if (widget.book.sourceId != null)
          (
            s.source,
            [('source_report', Icons.flag_outlined, s.sourceReportTitle)],
          ),
      ],
    );
  }

  String? _timedText;
  int _timedWpm = 0, _minutes = 0;

  int? _readingEstimate(String text) {
    final options = widget.settings.readerOptions;
    if (!options.showReadingTime) {
      _timedText = null;
      return null;
    }
    if (!identical(_timedText, text) || _timedWpm != options.readingSpeedWpm) {
      _timedText = text;
      _timedWpm = options.readingSpeedWpm;
      _minutes = estimateReadingMinutes(text, wpm: _timedWpm);
    }
    return _minutes;
  }

  // Illustrated prose owns the saved text position. Its gallery starts near
  // that passage and remembers its own page only while this chapter is open.
  void _setImagePreview(bool show) {
    if (closing || !_hasImages || original?.text.isNotEmpty != true) return;
    _auto.stop();
    if (show && _previewPosition == null && _previewPage == null) {
      final items = _images!.items;
      final offset = (fraction * original!.text.length).round();
      var nearest = 0;
      for (var i = 1; i < items.length; i++) {
        if ((items[i].offset - offset).abs() <
            (items[nearest].offset - offset).abs()) {
          nearest = i;
        }
      }
      // Paged and strip fractions use different denominators. A book-level
      // layout may still be loading when the preview is first requested.
      _previewPage = nearest;
    }
    setState(() {
      _imagePreview = show;
      _pages.value = null;
    });
    _syncDisplay();
  }

  ChapterIllustrations _pictures(
    ChapterImages images,
    int chapterIndex, {
    required bool prepared,
  }) {
    final Object reader = widget.library;
    return (
      images: images,
      bookId: widget.book.id,
      index: chapterIndex,
      reader: reader is ChapterImageReader ? reader : null,
      requests: _imageRequests,
      prepared: prepared,
    );
  }

  (Record, Record) get _layoutOwner => (
    (ObjectKey(widget.library), widget.book.id, widget.settings.incognito),
    (
      ObjectKey(_security),
      _security?.coverSession,
      _security?.session.adultLocked,
      _security?.sealed,
    ),
  );

  bool get _layoutAccess =>
      widget.library is BookImageLayouts &&
      widget.library is ChapterImageReader &&
      !widget.settings.incognito &&
      _security?.sealed == false;

  String get _imageMode =>
      _layouts.choice?.mode ??
      widget.settings.imageModeFor(_prefersStrip ? 'webtoon' : 'ltr');

  void _syncBookLayout(bool active) {
    final owner = _layoutOwner;
    if (_layouts.owner != owner) {
      final previous = _layouts;
      _layouts = _BookLayoutSession(owner);
      // Retire the revision immediately on lock. Keep the mounted viewport
      // stable while unlocking the same book, never across privacy modes.
      if (previous.owner.$1 == owner.$1 && _imageViewer.currentState != null) {
        _layouts.choice = previous.choice;
      }
    }
    if (!active ||
        (!_hasImages && _onlineChapter == null) ||
        !_layoutAccess ||
        _layouts.requested) {
      return;
    }
    _layouts.requested = true;
    unawaited(_loadBookLayout(_layouts, widget.library as BookImageLayouts));
  }

  Future<void> _loadBookLayout(
    _BookLayoutSession session,
    BookImageLayouts library,
  ) async {
    final id = widget.book.id;
    final mode = widget.settings.imageReadingDefault;
    ImageBookLayoutState? review;
    try {
      review = await library.imageBookLayout(id);
    } catch (_) {
      // Failure is not proof that no override exists. Never route a change
      // to global preferences just because the local review failed.
      session.localOnly = true;
    }
    if (!mounted ||
        closing ||
        !identical(session, _layouts) ||
        session.owner != _layoutOwner ||
        !_layoutAccess) {
      return;
    }
    final snapshot = review;
    void accept() {
      session.ready = true;
      if (snapshot == null) return;
      session.localOnly = true;
      if (snapshot.revision.isEmpty) return;
      session.review = snapshot;
      if (session.edits == 0 && mode == widget.settings.imageReadingDefault) {
        session.choice = snapshot.layout;
      }
    }

    // Inline illustrations share this book-wide snapshot, but completing
    // the read must not rebuild prose or move its reading position.
    if (_viewingImages || _onlineChapter != null) {
      setState(accept);
    } else {
      accept();
    }
  }

  Future<void> _saveBookLayout(
    _BookLayoutSession session,
    ImageBookLayout? choice,
    bool Function() currentView,
  ) async {
    final review = session.review;
    if (session.saving ||
        review == null ||
        !_layoutAccess ||
        (choice == null && review.layout == null)) {
      return;
    }
    final library = widget.library as BookImageLayouts;
    final id = widget.book.id;
    final edits = session.edits;
    final viewer = _imageViewer.currentState;
    final mode = _imageMode;
    bool current() =>
        currentView() &&
        identical(session, _layouts) &&
        viewer != null &&
        identical(viewer, _imageViewer.currentState) &&
        mode == _imageMode &&
        session.owner == _layoutOwner &&
        _layoutAccess &&
        edits == session.edits &&
        session.review == review &&
        !_drawerOpen &&
        _readerRoute?.isCurrent == true &&
        readerInForeground;
    if (!current()) return;
    setState(() => session.saving = true);
    try {
      final saved = await library.saveImageBookLayout(
        id,
        review.revision,
        choice,
        current: current,
      );
      if (!mounted || !current()) return;
      if (saved.revision.isEmpty || saved.layout != choice) {
        throw ImageLayoutIssue.stale;
      }
      session.review = saved;
      session.choice = saved.layout;
      final labels = context.l10n;
      notify(
        context,
        choice == null
            ? labels.readingFlowLayoutReset
            : labels.readingFlowLayoutSaved,
      );
    } catch (issue) {
      if (!mounted || !current()) return;
      final stale = issue == ImageLayoutIssue.stale;
      // Never replay a rejected choice against another device's revision.
      if (stale || issue == ImageLayoutIssue.unavailable) session.review = null;
      final labels = context.l10n;
      notify(
        context,
        stale
            ? labels.readingFlowLayoutChanged
            : labels.readingFlowLayoutFailed,
      );
    } finally {
      if (mounted && identical(session, _layouts)) {
        setState(() => session.saving = false);
      }
    }
  }

  Widget _illustratedChapter(LinkedIllustratedReader reader) {
    final layouts = _layouts;
    final turn = generation;
    bool current() =>
        mounted &&
        !closing &&
        generation == turn &&
        identical(reader, _onlineChapter) &&
        identical(layouts, _layouts) &&
        layouts.owner == _layoutOwner &&
        _security?.sealed != true;
    final view = reader((
      viewer: _imageViewer,
      display: layouts.display,
      layout: layouts.choice,
      choose: (choice) {
        if (!current() || choice == layouts.choice) return;
        setState(() {
          layouts.edits++;
          layouts.choice = choice;
        });
      },
      save: _layoutAccess && layouts.review != null
          ? (choice) => unawaited(_saveBookLayout(layouts, choice, current))
          : null,
      saved: layouts.review?.layout != null,
      saving: layouts.saving,
      readOnlyProgress: _needsReview,
      first: index == 0,
      last: index == _chapterCount - 1,
      drawer: _chapterDrawer(),
      drawerChanged: (value) {
        if (current()) _drawerChanged(value);
      },
      turn: (forward) {
        if (current() && _acceptsInput) unawaited(_stepChapter(forward));
      },
    ));
    // A text checkpoint can conflict just before the first image is opened.
    // Leave the local review decision with its original owner on Back.
    return PopScope<void>(
      canPop: !_needsReview || _drawerOpen,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && !_drawerOpen && current()) unawaited(_leave());
      },
      child: view,
    );
  }

  Widget _imageContent(bool last) {
    final revision = generation;
    final settings = widget.settings;
    final layouts = _layouts;
    final mode = _imageMode;
    final controlled =
        settings.incognito ||
        layouts.choice != null ||
        layouts.localOnly ||
        (_layoutAccess && !layouts.ready);
    final pictures = _pictures(_images!, index, prepared: false);
    final count = pictures.images.items.length;
    final preview =
        _previewPosition ??
        (count < 2
            ? 0.0
            : (_previewPage ?? 0) / (mode == 'webtoon' ? count : count - 1));
    final local = pictures.reader;
    final canTrim =
        !_imagePreview &&
        original?.text.isEmpty == true &&
        local is ChapterImagePreviewReader;
    final options = layouts.display.options(settings);
    final owns = _editionGuard();
    final onPageTool =
        local == null ||
            !widget.book.isLocal ||
            settings.incognito ||
            _security?.sealed != false
        ? null
        : readerImageTool(
            context,
            count: pictures.images.items.length,
            size: (page) => pictures.images.items[page].bytes,
            current: () =>
                owns() &&
                _viewingImages &&
                widget.book.isLocal &&
                identical(_images, pictures.images),
            read: (page) => local.readChapterImage(
              pictures.bookId,
              pictures.index,
              pictures.images.items[page].sequence,
              pictures.images.revision,
            ),
          );
    bool current() =>
        mounted &&
        revision == generation &&
        !closing &&
        _viewingImages &&
        identical(layouts, _layouts) &&
        identical(_images, pictures.images) &&
        _security?.sealed != true;
    bool layoutCurrent() =>
        current() && owns() && layouts.owner == _layoutOwner;
    void choose(ImageBookLayout layout) {
      if (!layoutCurrent() || layout == layouts.choice) return;
      setState(() {
        layouts.edits++;
        layouts.choice = layout;
      });
    }

    return LayoutBuilder(
      builder: (context, box) => ImageChapterViewer(
        key: _imageViewer,
        pictures: pictures,
        onPageTool: onPageTool,
        size: box.biggest,
        mode: mode,
        bookLayout: layouts.choice,
        onLayoutChanged: controlled ? choose : null,
        hasSavedLayout: layouts.review?.layout != null,
        savingLayout: layouts.saving,
        onSaveLayout: _layoutAccess && layouts.review != null
            ? (choice) =>
                  unawaited(_saveBookLayout(layouts, choice, layoutCurrent))
            : null,
        options: options,
        trimBorders:
            canTrim &&
            (mode == 'webtoon'
                ? options.trimStripBorders
                : options.trimPageBorders),
        onImageDisplay: () => unawaited(
          layouts.display.edit(
            context,
            settings,
            canTrim: canTrim && !pictures.requests.trimUnsupported,
            current: () =>
                layoutCurrent() &&
                !_drawerOpen &&
                identical(widget.settings, settings),
            refresh: () {
              setState(() {});
              _syncReaderWindow();
            },
          ),
        ),
        initialFraction: _imagePreview ? preview : fraction,
        chrome: chrome,
        firstChapter: index == 0,
        lastChapter: last,
        returnToText: _imagePreview,
        onAction: _move,
        onChapters: () => _scaffold.currentState?.openDrawer(),
        onSettings: _showPreferences,
        onMode: (next) {
          if (!layoutCurrent() || next == _imageMode) return;
          if (controlled) {
            final layout = layouts.choice;
            choose((
              mode: next,
              fit: layout?.fit ?? options.imagePageFit,
              paired: layout?.paired ?? false,
              cover: layout?.cover ?? true,
              wide: layout?.wide ?? false,
            ));
            return;
          }
          unawaited(
            savePreference(context, () => settings.saveImageReadingMode(next)),
          );
        },
        onProgress: (next) {
          if (!current()) return;
          if (_imagePreview) {
            _previewPosition = next;
          } else {
            _record(next);
          }
        },
        onBoundary: (action) {
          if (!current() || !_displayActive) return;
          if (!_imagePreview) {
            _boundary(action);
          } else if (action == ReadingAction.forward && last) {
            _setImagePreview(false);
          } else {
            unawaited(_stepChapter(action == ReadingAction.forward));
          }
        },
      ),
    );
  }

  _SideBySideBilingualBody _buildColumns(BilingualRows rows, String title) {
    final owns = _editionGuard();
    final preferences = _selectionSettings;
    bool current() =>
        owns() &&
        preferences == _selectionSettings &&
        identical(rows, _columns) &&
        !_viewingImages &&
        _visibleEdition == ReaderEdition.sideBySide;
    return _SideBySideBilingualBody(
      rows: rows,
      settings: widget.settings,
      onAction: _move,
      onQuote: (text) {
        if (current()) unawaited(_quote(text, title));
      },
      onTranslate: (passage) {
        if (!current()) return;
        _pauseReading();
        unawaited(
          showPassageTranslation(
            context,
            bookId: widget.book.id,
            passage: passage,
            current: current,
          ),
        );
      },
    );
  }

  Widget _content(Chapter part, bool last) {
    final settings = widget.settings;
    final revision = generation;
    final stream = _stream;
    final owner = widget.library;
    final bookId = widget.book.id;
    // A filtered turn keeps the viewport mounted while its anchor is
    // reviewed. A queued fling must not replace that anchor under the turn.
    bool streamActive() =>
        _canScroll &&
        revision == generation &&
        _infinite &&
        identical(stream, _stream) &&
        identical(owner, widget.library) &&
        bookId == widget.book.id;
    final currentEdition = _editionGuard();
    final preferences = _selectionSettings;
    final rules = _rulesVersion;
    bool passageCurrent() =>
        currentEdition() &&
        _selectionSettings == preferences &&
        _rulesVersion == rules &&
        identical(settings, widget.settings) &&
        displayed == part &&
        !_viewingImages &&
        !settings.incognito &&
        _security?.sealed == false;
    final textTool = settings.incognito || _security?.sealed != false
        ? null
        : readerTextTool(context, current: passageCurrent);
    void useTextTool(String text) {
      if (textTool == null || !passageCurrent() || !_displayActive) return;
      _pauseReading();
      unawaited(textTool(text));
    }

    void addTerm(String text) {
      if (!passageCurrent() ||
          !_displayActive ||
          original != part ||
          _visibleEdition != ReaderEdition.original) {
        return;
      }
      _pauseReading();
      unawaited(
        showReaderGlossaryDraft(
          context,
          bookId: bookId,
          bookTitle: widget.book.title,
          term: text,
          current: passageCurrent,
        ),
      );
    }

    final ReaderSection anchor = (
      index: index,
      original: original!,
      prepared: chapter!,
      images: _images,
      highlightOffsets: _highlightOffsets,
    );
    final columns =
        _bilingualMode &&
            translated != null &&
            !showOriginal &&
            _bilingualLayout == BilingualLayout.sideBySide
        ? _columns
        : null;
    Widget section(ReaderSection data) {
      final active = data.index == index;
      final shown = active
          ? part
          : showOriginal
          ? data.original
          : data.prepared;
      final images = data.images;
      final prepared = shown.text != data.original.text;
      final ChapterIllustrations? pictures =
          images == null ||
              images.items.isEmpty ||
              (prepared &&
                  (shown.text != data.prepared.text ||
                      images.items.any((item) => item.preparedOffset == null)))
          ? null
          : _pictures(images, data.index, prepared: prepared);
      final mixed = active && _visibleEdition == ReaderEdition.interleaved;
      final columnBody = !active || columns == null
          ? null
          : (_columnBody ??= _buildColumns(columns, shown.title));
      Widget paginate(ChapterBody content) => PagedChapter(
        key: _pager,
        onFirstLayout: () {
          if (mounted && revision == generation) setState(() {});
        },
        content: content,
        pictures: columnBody == null ? pictures : null,
        rows: columnBody?.rows,
        buildPairPage: columnBody?.page,
        initialFraction: fraction,
        transitions: settings.readerOptions.animate,
        canTurn: () =>
            revision == generation &&
            _displayActive &&
            !_checkingTurn &&
            _paged &&
            !_viewingImages,
        onBoundary: (action) {
          if (revision == generation && _paged && !_viewingImages) {
            _boundary(action);
          }
        },
        onPartialProgress: (next) {
          if (!currentEdition() ||
              displayed != shown ||
              !_paged ||
              _viewingImages) {
            return;
          }
          _pages.value = null;
          if (next != null && (_awaitingReveal || next != fraction)) {
            _record(next);
          }
        },
        onProgress: (progress) {
          if (!currentEdition() ||
              displayed != shown ||
              !_paged ||
              _viewingImages) {
            return;
          }
          _pages.value = progress;
          _record(progress.fraction);
        },
      );
      // Paired ranges belong to their own cells. They must never become
      // notebook anchors or search offsets in the original chapter.
      final Widget body = columnBody != null
          ? (_paged
                ? paginate(ChapterBody(text: shown.text))
                : const SizedBox.shrink())
          : NotebookBody(
              notebook: widget.library,
              bookId: widget.book.id,
              index: data.index,
              text: shown.text,
              original: data.original.text,
              mixedEdition: mixed,
              highlightOffsets: data.highlightOffsets,
              allowPreparedHighlights:
                  _showingPrepared &&
                  prepared &&
                  shown == data.prepared &&
                  shown.text.isNotEmpty,
              target:
                  active &&
                      _visibleEdition == ReaderEdition.original &&
                      shown == data.original
                  ? _focus
                  : null,
              findMatch: active && _find?.current() == true ? _match : null,
              findInset: active ? MediaQuery.viewInsetsOf(context).bottom : 0,
              readFromHere: active ? _speechFocus : null,
              onGlossary:
                  active &&
                      _visibleEdition == ReaderEdition.original &&
                      shown == data.original &&
                      !settings.incognito &&
                      _security?.sealed == false
                  ? addTerm
                  : null,
              onTextTool: active && !mixed && textTool != null
                  ? useTextTool
                  : null,
              onFind: active && !mixed ? _findSelection(shown) : null,
              onListen: active && !mixed ? _listenSelection(shown) : null,
              onQuote: mixed
                  ? null
                  : (text) {
                      if (!mounted ||
                          revision != generation ||
                          closing ||
                          (active && !currentEdition()) ||
                          (data.index == index && shown != displayed)) {
                        return;
                      }
                      unawaited(_quote(text, shown.title));
                    },
              spoken: active && !mixed && shown.text.isNotEmpty
                  ? _paragraphs(shown)
                  : null,
              compose: _paged ? paginate : pictures?.flow,
            );
      return ReaderChapter(
        sliverBody: _paged ? null : columnBody,
        title: shown.title,
        index: data.index,
        count: _chapterCount,
        active: active,
        headerInViewport: active && !chrome,
        finding: _find != null,
        pagedBarVisible: _paged && chrome,
        pages: _paged ? _pages : null,
        onJumpToPage: active && _paged ? _jumpToTextPage : null,
        settings: settings,
        onAction: _move,
        elapsed: settings.readerOptions.showReadingTime
            ? () => _session.elapsed
            : null,
        estimatedMinutes: active ? _readingEstimate(shown.text) : null,
        child: pictures == null && images?.items.isNotEmpty == true
            ? originalIllustrationsNotice(
                context,
                paged: _paged,
                content: body,
                onOriginal: () => setState(() {
                  _clearFind();
                  _speechFocus = null;
                  showOriginal = true;
                }),
              )
            : body,
      );
    }

    void advance() {
      if (mounted &&
          revision == generation &&
          !_drawerOpen &&
          _security?.sealed != true &&
          ModalRoute.of(context)?.isCurrent == true) {
        _boundary(ReadingAction.forward);
      }
    }

    Widget continuous() {
      const key = Key('reader-scroll');
      final physics = last ? null : const AlwaysScrollableScrollPhysics();
      final padding = EdgeInsets.only(
        left: settings.sideMargin,
        right:
            settings.readerOptions.rightMargin?.toDouble() ??
            settings.sideMargin,
        top: settings.verticalMargin + 56,
        bottom:
            140 +
            (settings.readerOptions.bottomMargin?.toDouble() ??
                settings.verticalMargin),
      );
      final prose = settings.prose;
      final end = ReaderChapterEnd(
        complete: last,
        title: part.title,
        fontFamily: prose.fontFamily,
        fontFamilyFallback: prose.fontFamilyFallback,
        pullHint: true,
        comments: () => _readerAction('comments'),
        onPressed: advance,
      );
      if (columns != null) {
        return CustomScrollView(
          key: key,
          controller: scroll,
          physics: physics,
          slivers: [
            SliverPadding(
              padding: padding,
              sliver: SliverMainAxisGroup(
                slivers: [
                  section(anchor),
                  SliverToBoxAdapter(child: end),
                ],
              ),
            ),
          ],
        );
      }
      return SingleChildScrollView(
        key: key,
        physics: physics,
        controller: scroll,
        padding: padding,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [section(anchor), end],
        ),
      );
    }

    Widget flow() => ReaderScrollEvents(
      // Even an immediate read of identical text starts a new chapter.
      key: _infinite ? null : ValueKey(revision),
      controller: _auto,
      onFraction: _infinite
          ? null
          : (next) {
              if (_canScroll &&
                  currentEdition() &&
                  displayed == part &&
                  !_infinite) {
                _record(next);
              }
            },
      onViewport: _infinite
          ? () => stream.currentState?.viewportChanged()
          : null,
      child: _infinite
          ? InfiniteReader(
              key: stream,
              active: streamActive,
              preload:
                  settings.preloadNextChapter &&
                  !_cachePressure &&
                  !_needsReview &&
                  !settings.incognito,
              controller: scroll,
              anchor: anchor,
              focus: _match ?? _speechFocus,
              initialFraction: _focus == null && _speechFocus == null
                  ? fraction
                  : 0,
              count: _chapterCount,
              available: (next) => _chapters[next].available,
              read: (next) async {
                if (!streamActive() || !_chapters[next].available) {
                  throw const SourceFailure(SourceIssue.cancelled);
                }
                final title = _chapters[next].title;
                final section = await _readSection(next, active: streamActive);
                if (!streamActive()) {
                  throw const SourceFailure(SourceIssue.cancelled);
                }
                if (section.original.title != title ||
                    _chapters[next].title != title) {
                  throw const SourceFailure(SourceIssue.changed);
                }
                return section;
              },
              body: section,
              progress: (data, next) {
                if (streamActive()) _visibleSection(data, next);
              },
              horizontal: settings.sideMargin,
              vertical: settings.verticalMargin,
              right: settings.readerOptions.rightMargin?.toDouble(),
              bottom: settings.readerOptions.bottomMargin?.toDouble(),
              onBoundary: advance,
            )
          : PullToContinue(onNext: last ? null : advance, child: continuous()),
    );

    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: _paged && columns != null ? 1440 : 720,
        ),
        child: _paged ? section(anchor) : flow(),
      ),
    );
  }
}

Widget _findPanel(
  BuildContext context, {
  required ChapterFind search,
  required FocusNode field,
  required VoidCallback onClose,
  String? hint,
}) {
  final available =
      MediaQuery.sizeOf(context).height -
      MediaQuery.viewInsetsOf(context).bottom;
  return ConstrainedBox(
    constraints: BoxConstraints(
      maxHeight: available.clamp(0.0, double.infinity) * .65,
    ),
    child: SingleChildScrollView(
      primary: false,
      child: ChapterFindBar(
        search: search,
        field: field,
        hint: hint,
        onClose: onClose,
      ),
    ),
  );
}

/// Resolve a saved fraction once the real continuous chapter height is known,
/// before the viewport paints. Search hits and infinite sections own their
/// own anchors. A rebuilt position keeps Flutter's existing scroll offset.
class _ReaderScroll extends ScrollController {
  _ReaderScroll(this.initialFraction);
  final double Function() initialFraction;

  void movePage(
    BuildContext context, {
    required bool forward,
    required bool animate,
    required VoidCallback onBoundary,
  }) {
    if (positions.length != 1 || !position.hasContentDimensions) return;
    final target =
        (position.pixels + position.viewportDimension * (forward ? .85 : -.85))
            .clamp(0.0, position.maxScrollExtent);
    if ((position.pixels - target).abs() < .5) {
      onBoundary();
    } else if (animate && !MediaQuery.disableAnimationsOf(context)) {
      unawaited(
        animateTo(
          target,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        ),
      );
    } else {
      jumpTo(target);
    }
  }

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) {
    final start = initialFraction();
    if (oldPosition != null || start <= 0) {
      return super.createScrollPosition(physics, context, oldPosition);
    }
    return _ResumedPosition(
      physics: physics,
      context: context,
      fraction: start.clamp(0, 1),
    );
  }
}

class _ResumedPosition extends ScrollPositionWithSingleContext {
  _ResumedPosition({
    required super.physics,
    required super.context,
    required this.fraction,
  });
  final double fraction;

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    if (!hasContentDimensions &&
        maxScrollExtent.isFinite &&
        maxScrollExtent > minScrollExtent) {
      final target =
          minScrollExtent + fraction * (maxScrollExtent - minScrollExtent);
      if ((pixels - target).abs() > .01) {
        correctPixels(target);
        super.applyContentDimensions(minScrollExtent, maxScrollExtent);
        // A sliver viewport laid out rows at the old offset. Request a
        // second pass before paint so the restored row is actually present.
        return false;
      }
    }
    return super.applyContentDimensions(minScrollExtent, maxScrollExtent);
  }
}
