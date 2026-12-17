import 'dart:async';

import '../../speech/presentation/speech_sheet.dart';
import '../../translation/translation.dart';
import '../../tracking/tracking.dart';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/l10n/app_strings.dart';

import '../../downloads/download_services.dart';
import '../../sources/domain/source.dart';
import 'notebook/notebook.dart';
import '../../../design/controls.dart';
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
    _debounce?.cancel();
    await _save();
    if (mounted) Navigator.of(context).pop();
  }

  void _listen(Chapter part) {
    final first = index;
    final book = widget.book;
    final rows = widget.chapters;
    final library = widget.library;
    final plain = showOriginal;
    final single = translated != null && !plain;
    showSpeechSheet(
      context,
      title: '${book.title} · ${part.title}',
      text: part.text,
      loadNextChapter: (offset) async {
        final next = first + offset;
        if (single ||
            next < 0 ||
            next >= rows.length ||
            !rows[next].available) {
          return null;
        }
        final chapter = await library.read(book.id, next);
        return Narration(
          title: '${book.title} · ${chapter.title}',
          text: plain
              ? chapter.text
              : await applyReadingRules(bookId: book.id, text: chapter.text),
        );
      },
    );
  }

  bool marking = false;
  double fraction = 0;
  late final marks = [for (final row in widget.chapters) row.bookmarked];

  @override
  void initState() {
    super.initState();
    readingRulesChanged.addListener(_rulesChanged);
    lifecycle = AppLifecycleListener(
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
    if (!initial && chapter != null) unawaited(_save());
    final revision = ++generation;
    _debounce?.cancel();
    setState(() {
      index = target;
      chapter = null;
      original = null;
      translated = null;
      _focus = focus;
      showOriginal = focus != null;
      error = null;
    });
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
        original = part;
        chapter = (title: part.title, text: text);
      });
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

  void _progress(ScrollMetrics metrics) {
    if (metrics.maxScrollExtent <= 0 || chapter == null) return;
    fraction = (metrics.pixels / metrics.maxScrollExtent).clamp(0, 1);
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), _save);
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
    if (!closing) unawaited(_save());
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
          const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
              _open(index - 1),
          const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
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
                          PreferencesSheet(settings: settings),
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
                                    ? 'Show original'
                                    : translated == null
                                    ? 'Apply replacements'
                                    : 'Show translation',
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
                  : NotificationListener<ScrollNotification>(
                      onNotification: (notification) {
                        if (notification.depth == 0 &&
                            notification is ScrollUpdateNotification) {
                          _progress(notification.metrics);
                        }
                        return false;
                      },
                      child: GestureDetector(
                        behavior: HitTestBehavior.translucent,
                        onTap: () => setState(() => chrome = !chrome),
                        child: Align(
                          alignment: Alignment.topCenter,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 720),
                            child: ListView(
                              controller: scroll,
                              padding: EdgeInsets.fromLTRB(
                                settings.sideMargin,
                                settings.verticalMargin,
                                settings.sideMargin,
                                64,
                              ),
                              children: [
                                Text(
                                  '${index + 1} / ${marks.length}',
                                  style: theme.textTheme.labelLarge?.copyWith(
                                    color: theme.colorScheme.primary,
                                  ),
                                ),
                                const SizedBox(height: Space.sm),
                                Text(
                                  part.title,
                                  style: theme.textTheme.headlineMedium,
                                ),
                                const SizedBox(height: Space.section),
                                NotebookBody(
                                  notebook: widget.library,
                                  bookId: widget.book.id,
                                  index: index,
                                  text: part.text,
                                  original: original!.text,
                                  target: _focus,
                                ),
                                const SizedBox(height: Space.section),
                                FilledButton.tonal(
                                  onPressed: () async {
                                    if (!last) {
                                      fraction = 1;
                                      await _open(index + 1);
                                      return;
                                    }
                                    fraction = 1;
                                    await _leave();
                                  },
                                  child: Text(
                                    last ? 'Finish book' : 'Next chapter',
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
            ),
            bottomNavigationBar: chrome
                ? SafeArea(
                    child: Padding(
                      padding: Space.gutter,
                      child: Row(
                        children: [
                          IconButton(
                            onPressed: index == 0
                                ? null
                                : () => _open(index - 1),
                            icon: const Icon(Icons.chevron_left),
                            tooltip: context.l10n.previousChapter,
                          ),
                          Expanded(
                            child: TextButton.icon(
                              onPressed: _leave,
                              icon: const Icon(
                                Icons.format_list_bulleted_rounded,
                              ),
                              label: Text(
                                'Chapters · ${index + 1}/${marks.length}',
                              ),
                            ),
                          ),
                          IconButton(
                            onPressed: last ? null : () => _open(index + 1),
                            icon: const Icon(Icons.chevron_right),
                            tooltip: context.l10n.nextChapter,
                          ),
                        ],
                      ),
                    ),
                  )
                : null,
          ),
        ),
      ),
    );
  }
}
