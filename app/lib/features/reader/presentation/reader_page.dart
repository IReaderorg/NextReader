import 'dart:async';

import '../../speech/presentation/speech_sheet.dart';
import '../../translation/translation.dart';
import '../../tracking/tracking.dart';
import '../../statistics/reading_activity.dart';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/l10n/app_strings.dart';

import '../../downloads/download_services.dart';
import '../../sources/domain/source.dart';
import 'notebook/notebook.dart';
import 'reader_time.dart';
import 'reader_navigation.dart';
import 'auto_scroll.dart';
import 'reader_navigation_controls.dart';
import 'paged_chapter.dart';
import 'volume_keys.dart';
import '../domain/reader_options.dart';
import '../display.dart';
import '../../../design/controls.dart';
import '../../../design/chapter_body.dart';
import '../../../design/theme.dart';
import '../../library/domain/library.dart';
import '../../../settings.dart';

/// Opens only readable chapters and keeps all callers on one navigation path.
Future<void> openChapter(
  BuildContext context, {
  required Book book,
  required LibraryRepository library,
  required ReadingPreferences settings,
  required int index,
  List<ChapterInfo>? chapters,
  NotebookTarget? focus,
}) async {
  try {
    final rows = chapters ?? await library.contents(book.id);
    if (!context.mounted) return;
    if (index < 0 || index >= rows.length) {
      notify(context, 'Chapter text is missing from the backup.');
      return;
    }
    if (!rows[index].available &&
        (await DownloadScope.of(context).library.linkedBook(book.id))?.byIndex
                .containsKey(index) !=
            true) {
      if (context.mounted) {
        notify(context, 'Chapter text is missing from the backup.');
      }
      return;
    }
    if (!context.mounted) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => ReaderPage(
          book: book,
          library: library,
          chapters: rows,
          start: index,
          focus: focus,
          settings: settings,
        ),
      ),
    );
  } catch (_) {
    if (context.mounted) notify(context, 'Could not open this chapter.');
  }
}

class ReaderPage extends StatefulWidget {
  const ReaderPage({
    super.key,
    required this.book,
    required this.library,
    required this.chapters,
    required this.start,
    this.focus,
    required this.settings,
  });
  final Book book;
  final LibraryRepository library;
  final List<ChapterInfo> chapters;
  final int start;
  final NotebookTarget? focus;
  final ReadingPreferences settings;

  @override
  State<ReaderPage> createState() => _ReaderPageState();
}

class _ReaderPageState extends State<ReaderPage> {
  late int index = widget.start;
  final scroll = ScrollController();
  late final _auto = ReaderAutoScroll(scroll, widget.settings, () {
    if (!mounted || closing || !_visible || _paged || chapter == null) return;
    final next = index + 1;
    // Auto-scroll can advance one local chapter. Remote chapters still need
    // explicit user action before any network request.
    if (next < widget.chapters.length && widget.chapters[next].available) {
      _boundary(ReadingAction.forward);
    } else {
      unawaited(_save());
    }
  });
  ReadingActivity? activity;
  bool _visible = false;
  final _display = DisplayRequest();
  final _pager = GlobalKey<PagedChapterState>();
  final _position = ValueNotifier<double>(0);
  final _pages = ValueNotifier<PageProgress?>(null);
  late final _keys = ReaderVolumeKeys((up) {
    final action = widget.settings.readerOptions.volume(up: up);
    if (mounted && _visible && !closing && action != null) _move(action);
  });
  bool get _paged => widget.settings.readerOptions.mode == ReadingMode.paged;

  void _syncDisplay() {
    final active =
        _visible &&
        !closing &&
        chapter != null &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    if (!active || _paged) _auto.stop();
    _display.update(active && widget.settings.keepScreenOn);
    unawaited(_keys.update(active && widget.settings.readerOptions.volumeKeys));
  }

  void _settingsChanged() {
    _syncDisplay();
    setState(() {});
    if (!_paged && !_auto.running) {
      final request = generation;
      final value = fraction;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && request == generation && !_paged && fraction == value) {
          _seek(value);
        }
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    activity = StatisticsScope.of(context);
    _visible = ModalRoute.isCurrentOf(context) ?? true;
    _syncActivity();
  }

  void _syncActivity() {
    _syncDisplay();
    activity?.clock.show(
      _visible && !closing && chapter != null
          ? (bookId: widget.book.id, index: index)
          : null,
      fraction,
    );
  }

  Timer? _debounce;
  Future<void> _writing = Future.value();
  Chapter? chapter;
  Chapter? original;
  String? translated;
  bool showOriginal = false;
  NotebookTarget? _focus;
  int _rulesVersion = 0;
  Chapter? get displayed {
    final raw = original;
    if (raw == null || showOriginal) return raw;
    if (translated != null) return (title: raw.title, text: translated!);
    return chapter;
  }

  Future<void> _rulesChanged() async {
    final raw = original;
    if (raw == null) return;
    final key = ++_rulesVersion;
    final request = generation;
    final next = await applyReadingRules(
      bookId: widget.book.id,
      text: raw.text,
    );
    if (!mounted || request != generation || key != _rulesVersion) return;
    setState(() {
      chapter = (title: raw.title, text: next);
      translated = null;
      showOriginal = false;
    });
  }

  Future<void> _readerAction(String choice) async {
    final raw = original;
    if (raw == null) return;
    switch (choice) {
      case 'search':
      case 'notes':
        final result = await showNotebook(
          context,
          notebook: widget.library,
          bookId: widget.book.id,
          index: index,
          search: choice == 'search',
        );
        if (mounted && result != null && result.bookId == widget.book.id) {
          await _open(result.index, focus: result);
        }
      case 'original':
        setState(() => showOriginal = !showOriginal);
      case 'rules':
        await showTranslationSettings(
          context,
          bookId: widget.book.id,
          bookTitle: widget.book.title,
        );
      case 'translate':
        final request = generation;
        final result = await showChapterTranslation(
          context,
          bookId: widget.book.id,
          title: raw.title,
          text: raw.text,
        );
        if (mounted && request == generation && result != null) {
          setState(() {
            translated = result;
            showOriginal = false;
          });
        }
    }
  }

  Object? error;
  int generation = 0;
  bool chrome = true;
  bool closing = false;
  (int, double)? saved;
  late final AppLifecycleListener lifecycle;
  Future<void> _leave() async {
    if (closing) return;
    closing = true;
    final part = displayed;
    if (speechSupported && part != null) {
      unawaited(leavingSpeechReader(_narration(widget.book, part)));
    }
    activity?.clock.progress(fraction);
    _syncActivity();
    _debounce?.cancel();
    await _save();
    if (mounted) Navigator.of(context).pop();
  }

  static Narration _narration(Book book, Chapter part) =>
      Narration(title: '${book.title} · ${part.title}', text: part.text);

  (Chapter, Stream<TextRange?>)? _spoken;

  Stream<TextRange?>? _paragraphs(Chapter part) {
    if (!speechSupported) return null;
    // Keep the passive subscription stable through toolbar and style changes.
    if (_spoken?.$1 != part) {
      _spoken = (part, spokenParagraphs(_narration(widget.book, part)));
    }
    return _spoken?.$2;
  }

  void _listen(Chapter part) {
    final first = index;
    final book = widget.book;
    final rows = widget.chapters;
    final library = widget.library;
    final plain = showOriginal;
    final single = translated != null && !plain;
    final sessions = activity;
    final narration = _narration(book, part);
    sessions?.register(narration, (bookId: book.id, index: first));
    bool available(int offset) {
      final next = first + offset;
      return !single && next >= 0 && next < rows.length && rows[next].available;
    }

    Future<Narration?> load(int offset) async {
      if (!available(offset)) return null;
      final next = first + offset;
      final chapter = await library.read(book.id, next);
      final narration = _narration(book, (
        title: chapter.title,
        text: plain
            ? chapter.text
            : await applyReadingRules(bookId: book.id, text: chapter.text),
      ));
      sessions?.register(narration, (bookId: book.id, index: next));
      return narration;
    }

    final adjacent = available(-1) || available(1);
    showSpeechSheet(
      context,
      title: narration.title,
      text: part.text,
      loadNextChapter: adjacent ? load : null,
      chapterAvailable: adjacent ? available : null,
    );
  }

  bool marking = false;
  double fraction = 0;
  late final marks = [for (final row in widget.chapters) row.bookmarked];

  @override
  void initState() {
    super.initState();
    readingRulesChanged.addListener(_rulesChanged);
    widget.settings.addListener(_settingsChanged);
    lifecycle = AppLifecycleListener(
      onStateChange: (_) => _syncDisplay(),
      onInactive: () {
        unawaited(_save());
      },
    );
    unawaited(_open(index, initial: true, focus: widget.focus));
  }

  Future<void> _open(
    int target, {
    bool initial = false,
    NotebookTarget? focus,
  }) async {
    if (target < 0 || target >= marks.length || closing) return;
    if (!initial && chapter != null) {
      activity?.clock.progress(fraction);
      unawaited(_save());
    }
    final revision = ++generation;
    _debounce?.cancel();
    setState(() {
      index = target;
      _spoken = null;
      chapter = null;
      original = null;
      translated = null;
      _focus = focus;
      showOriginal = focus != null;
      error = null;
    });
    _syncActivity();
    try {
      if (!widget.chapters[target].available) {
        final downloads = DownloadScope.of(context);
        final latest = await widget.library.contents(widget.book.id);
        if (!mounted || revision != generation) return;
        if (!latest[target].available) {
          if (await downloads.library.linkedBook(widget.book.id) == null) {
            throw const SourceFailure(
              'Chapter text is missing from the backup.',
            );
          }
          await downloads.readNow(
            widget.book.id,
            target,
            () => mounted && !closing && revision == generation,
          );
        }
        if (!mounted || revision != generation) return;
      }
      final part = await widget.library.read(widget.book.id, target);
      final text = await applyReadingRules(
        bookId: widget.book.id,
        text: part.text,
      );
      if (!mounted || revision != generation) return;
      fraction = initial && target == widget.book.chapter
          ? widget.book.progress
          : 0;
      setState(() {
        _pages.value = null;
        _position.value = fraction;
        original = part;
        chapter = (title: part.title, text: text);
      });
      _syncActivity();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || revision != generation || !scroll.hasClients) return;
        if (focus == null) {
          scroll.jumpTo(fraction * scroll.position.maxScrollExtent);
          unawaited(_save());
        }
      });
    } catch (e) {
      if (mounted && revision == generation) setState(() => error = e);
    }
  }

  Future<void> _save() {
    if (chapter == null ||
        widget.settings.incognito ||
        saved == (index, fraction)) {
      return _writing;
    }
    saved = (index, fraction);
    final current = index;
    final value = fraction;
    final repo = widget.library;
    final id = widget.book.id;
    final total = widget.chapters.length;
    final preferences = widget.settings;
    return _writing = _writing
        .then((_) async {
          if (preferences.incognito) return;
          await repo.position(id, current, value);
          if (value >= 1 && trackingSupported && !preferences.incognito) {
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
        .catchError((Object e) {
          if (saved == (current, value)) saved = null;
          if (mounted) notify(context, 'Could not save reading progress.');
        });
  }

  void _record(double next) {
    if (chapter == null || closing) return;
    fraction = next.clamp(0, 1);
    _position.value = fraction;
    activity?.clock.progress(fraction);
    if (_auto.running && _debounce?.isActive == true) return;
    _debounce?.cancel();
    _debounce = Timer(
      _auto.running
          ? const Duration(seconds: 10)
          : const Duration(milliseconds: 350),
      _save,
    );
  }

  void _seek(double value) {
    _auto.stop();
    if (_paged) {
      _pager.currentState?.seek(value);
    } else if (scroll.hasClients) {
      scroll.jumpTo(value * scroll.position.maxScrollExtent);
    }
  }

  void _move(ReadingAction action) {
    _auto.stop();
    if (chapter == null || closing) return;
    if (action == ReadingAction.controls) {
      setState(() => chrome = !chrome);
      return;
    }
    final forward = action == ReadingAction.forward;
    if (_paged) {
      unawaited(_pager.currentState?.step(forward));
      return;
    }
    if (!scroll.hasClients) return;
    final pos = scroll.position;
    final target = (pos.pixels + pos.viewportDimension * (forward ? .85 : -.85))
        .clamp(0.0, pos.maxScrollExtent);
    if ((pos.pixels - target).abs() < .5) {
      _boundary(action);
    } else if (widget.settings.readerOptions.transitions &&
        !MediaQuery.disableAnimationsOf(context)) {
      unawaited(
        scroll.animateTo(
          target,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        ),
      );
    } else {
      scroll.jumpTo(target);
    }
  }

  void _boundary(ReadingAction action) {
    if (chapter == null || closing) return;
    if (action == ReadingAction.backward) {
      unawaited(_open(index - 1));
    } else if (action == ReadingAction.forward) {
      fraction = 1;
      unawaited(index == marks.length - 1 ? _leave() : _open(index + 1));
    }
  }

  Future<void> _chooseChapter() async {
    final target = await chooseReaderChapter(
      context,
      widget.chapters,
      marks,
      index,
    );
    if (mounted && target != null && target != index) await _open(target);
  }

  Future<void> _mark() async {
    final current = index;
    setState(() => marking = true);
    try {
      await widget.library.bookmark(widget.book.id, current, !marks[current]);
      marks[current] = !marks[current];
    } catch (_) {
      if (mounted) notify(context, 'Could not update bookmark.');
    } finally {
      if (mounted) setState(() => marking = false);
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    readingRulesChanged.removeListener(_rulesChanged);
    lifecycle.dispose();
    widget.settings.removeListener(_settingsChanged);
    unawaited(_keys.dispose());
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
    final theme = Theme.of(context);
    final last = index == marks.length - 1;
    final part = displayed;
    final settings = widget.settings;
    return PopScope<void>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_leave());
      },
      child: CallbackShortcuts(
        bindings: {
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
          const SingleActivator(LogicalKeyboardKey.home): () => _seek(0),
          const SingleActivator(LogicalKeyboardKey.end): () => _seek(1),
          const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
              _paged ? _move(ReadingAction.backward) : _open(index - 1),
          const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
              _paged ? _move(ReadingAction.forward) : _open(index + 1),
          const SingleActivator(
            LogicalKeyboardKey.arrowLeft,
            control: true,
          ): () =>
              _open(index - 1),
          const SingleActivator(
            LogicalKeyboardKey.arrowRight,
            control: true,
          ): () =>
              _open(index + 1),
        },
        child: Focus(
          autofocus: true,
          child: Scaffold(
            appBar: chrome
                ? AppBar(
                    title: Text(
                      widget.book.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium,
                    ),
                    actions: [
                      if (speechSupported && part != null)
                        IconButton(
                          tooltip: "Listen",
                          icon: const Icon(Icons.headphones_rounded),
                          onPressed: () => _listen(part),
                        ),
                      IconButton(
                        onPressed: marking ? null : _mark,
                        tooltip: marks[index]
                            ? 'Remove bookmark'
                            : 'Bookmark chapter',
                        icon: Icon(
                          marks[index]
                              ? Icons.bookmark_rounded
                              : Icons.bookmark_border_rounded,
                        ),
                      ),
                      IconButton(
                        onPressed: () => sheet<void>(
                          context,
                          PreferencesSheet(
                            settings: settings,
                            navigation: (_) =>
                                ReaderNavigationControls(settings: settings),
                          ),
                        ),
                        icon: const Icon(Icons.text_fields_rounded),
                        tooltip: 'Reading preferences',
                      ),
                      PopupMenuButton<String>(
                        tooltip: 'Reader actions',
                        enabled: part != null,
                        onSelected: _readerAction,
                        itemBuilder: (_) => [
                          const PopupMenuItem(
                            value: 'search',
                            child: Text('Search in chapter'),
                          ),
                          const PopupMenuItem(
                            value: 'notes',
                            child: Text('Notes'),
                          ),
                          if (translated != null ||
                              original?.text != chapter?.text)
                            PopupMenuItem(
                              value: 'original',
                              child: Text(
                                !showOriginal
                                    ? context.l10n.showOriginal
                                    : translated == null
                                    ? 'Apply replacements'
                                    : context.l10n.showTranslation,
                              ),
                            ),
                          PopupMenuItem(
                            value: 'translate',
                            child: Text(context.l10n.translate),
                          ),
                          const PopupMenuItem(
                            value: 'rules',
                            child: Text('Text & translation'),
                          ),
                        ],
                      ),
                    ],
                  )
                : null,
            body: SafeArea(
              child: part == null
                  ? error == null
                        ? const Center(child: CircularProgressIndicator())
                        : EmptyPanel(
                            title: 'Couldn’t open chapter',
                            message: error is SourceFailure
                                ? (error! as SourceFailure).message
                                : 'Try opening this chapter again.',
                            action: FilledButton(
                              onPressed: () => _open(index),
                              child: Text(context.l10n.retry),
                            ),
                          )
                  : ReaderPaper(
                      settings: settings,
                      child: Builder(
                        builder: (context) => _content(context, part, last),
                      ),
                    ),
            ),
            bottomNavigationBar: chrome
                ? ReaderNavigationBar(
                    index: index,
                    count: marks.length,
                    progress: _position,
                    autoScroll: _paged ? null : _auto,
                    seek: part == null ? null : _seek,
                    previous: index == 0 ? null : () => _open(index - 1),
                    next: last ? null : () => _open(index + 1),
                    chapters: _chooseChapter,
                  )
                : null,
          ),
        ),
      ),
    );
  }

  Widget _content(BuildContext context, Chapter part, bool last) {
    final theme = Theme.of(context);
    final settings = widget.settings;
    final options = settings.readerOptions;
    final labels = context.l10n;
    final revision = generation;
    final body = NotebookBody(
      notebook: widget.library,
      bookId: widget.book.id,
      index: index,
      text: part.text,
      original: original!.text,
      target: _focus,
      spoken: _paragraphs(part),
      compose: !_paged
          ? null
          : (content) => PagedChapter(
              key: _pager,
              content: content,
              initialFraction: fraction,
              transitions: options.transitions,
              onBoundary: _boundary,
              onProgress: (progress) {
                if (!mounted || revision != generation || !_paged) return;
                _pages.value = progress;
                _record(progress.fraction);
              },
            ),
    );
    final header = <Widget>[
      if (settings.showPageNumber || settings.showCurrentTime) ...[
        DefaultTextStyle(
          style: theme.textTheme.labelLarge!.copyWith(
            color: theme.colorScheme.primary,
          ),
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            spacing: Space.sm,
            children: [
              if (settings.showPageNumber)
                ValueListenableBuilder<PageProgress?>(
                  valueListenable: _pages,
                  builder: (context, value, _) {
                    final page = _paged ? value : null;
                    final current = labels.formatNumber(
                      (page?.page ?? index) + 1,
                    );
                    final total = labels.formatNumber(
                      page?.count ?? marks.length,
                    );
                    return Text(
                      '$current / $total',
                      key: const Key('reader-position'),
                    );
                  },
                ),
              if (settings.showCurrentTime) const ReaderTime(),
            ],
          ),
        ),
        const SizedBox(height: Space.sm),
      ],
      Text(
        part.title,
        style: _paged
            ? theme.textTheme.titleMedium
            : theme.textTheme.headlineMedium,
        maxLines: _paged ? 1 : null,
        overflow: _paged ? TextOverflow.ellipsis : null,
      ),
      SizedBox(height: _paged ? Space.sm : Space.section),
    ];
    Widget surface(Widget child) =>
        ReaderTouchSurface(options: options, onAction: _move, child: child);
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: _paged
            ? surface(
                Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: settings.sideMargin,
                    vertical: settings.verticalMargin,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      ...header,
                      Expanded(child: body),
                    ],
                  ),
                ),
              )
            : Listener(
                onPointerDown: (_) => _auto.stop(),
                onPointerSignal: (_) => _auto.stop(),
                child: NotificationListener<ScrollMetricsNotification>(
                  onNotification: (event) {
                    if (event.depth == 0) _auto.report(event.metrics);
                    return false;
                  },
                  child: NotificationListener<ScrollNotification>(
                    onNotification: (event) {
                      if (event.depth == 0 &&
                          event is ScrollUpdateNotification &&
                          event.metrics.maxScrollExtent > 0) {
                        _auto.report(event.metrics);
                        _record(
                          event.metrics.pixels / event.metrics.maxScrollExtent,
                        );
                      }
                      return false;
                    },
                    child: SingleChildScrollView(
                      key: const Key('reader-scroll'),
                      controller: scroll,
                      padding: EdgeInsets.fromLTRB(
                        settings.sideMargin,
                        settings.verticalMargin,
                        settings.sideMargin,
                        64,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          surface(
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [...header, body],
                            ),
                          ),
                          const SizedBox(height: Space.section),
                          FilledButton.tonal(
                            onPressed: () => _boundary(ReadingAction.forward),
                            child: Text(last ? 'Finish book' : 'Next chapter'),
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
}
