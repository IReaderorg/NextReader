import 'dart:async';

import '../../speech/presentation/speech_sheet.dart';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart';
import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../library/domain/library.dart';
import '../../../settings.dart';

class ReaderPage extends StatefulWidget {
  const ReaderPage({
    super.key,
    required this.book,
    required this.library,
    required this.chapters,
    required this.start,
    required this.settings,
  });
  final Book book;
  final LibraryRepository library;
  final List<ChapterInfo> chapters;
  final int start;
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
  Object? error;
  int generation = 0;
  bool chrome = true;
  bool marking = false;
  double fraction = 0;
  late final marks = [for (final row in widget.chapters) row.bookmarked];

  @override
  void initState() {
    super.initState();
    unawaited(_open(index, initial: true));
  }

  Future<void> _open(int target, {bool initial = false}) async {
    if (target < 0 || target >= marks.length) return;
    final revision = ++generation;
    _debounce?.cancel();
    setState(() {
      index = target;
      chapter = null;
      error = null;
    });
    try {
      final part = await widget.library.read(widget.book.id, target);
      if (!mounted || revision != generation) return;
      fraction = initial && target == widget.book.chapter
          ? widget.book.progress
          : 0;
      setState(() => chapter = part);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || revision != generation || !scroll.hasClients) return;
        scroll.jumpTo(fraction * scroll.position.maxScrollExtent);
        unawaited(_save());
      });
    } catch (e) {
      if (mounted && revision == generation) setState(() => error = e);
    }
  }

  Future<void> _save() {
    if (chapter == null) return _writing;
    final current = index;
    final value = fraction;
    final repo = widget.library;
    final id = widget.book.id;
    return _writing = _writing
        .then((_) => repo.position(id, current, value))
        .catchError((Object e) {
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
    unawaited(_save());
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final last = index == marks.length - 1;
    final part = chapter;
    final settings = widget.settings;
    return CallbackShortcuts(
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
                        onPressed: () => showSpeechSheet(
                          context,
                          title: '${widget.book.title} · ${part.title}',
                          text: part.text,
                        ),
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
                  ],
                )
              : null,
          body: SafeArea(
            child: part == null
                ? error == null
                      ? const Center(child: CircularProgressIndicator())
                      : EmptyPanel(
                          title: 'Couldn’t open chapter',
                          message: 'Try opening this chapter again.',
                          action: FilledButton(
                            onPressed: () => _open(index),
                            child: const Text('Retry'),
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
                            padding: const EdgeInsets.fromLTRB(
                              Space.page,
                              Space.section,
                              Space.page,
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
                              ChapterBody(text: part.text),
                              const SizedBox(height: Space.section),
                              FilledButton.tonal(
                                onPressed: () async {
                                  if (!last) {
                                    await _open(index + 1);
                                    return;
                                  }
                                  fraction = 1;
                                  await _save();
                                  if (context.mounted) Navigator.pop(context);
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
                          onPressed: index == 0 ? null : () => _open(index - 1),
                          icon: const Icon(Icons.chevron_left),
                          tooltip: 'Previous chapter',
                        ),
                        Expanded(
                          child: TextButton.icon(
                            onPressed: () => Navigator.pop(context),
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
                          tooltip: 'Next chapter',
                        ),
                      ],
                    ),
                  ),
                )
              : null,
        ),
      ),
    );
  }
}
