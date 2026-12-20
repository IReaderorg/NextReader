// Only the render probe mounts these input-blocked synthetic scenes.
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/design/navigation.dart';
import 'package:nextreader/features/reader/presentation/auto_scroll.dart';
import 'package:nextreader/features/reader/presentation/reader_chapter.dart';
import 'package:nextreader/features/reader/presentation/reader_navigation.dart';

Never _blocked() => throw StateError('unexpected interaction');

Widget renderNavigation() => ExcludeFocus(
  child: IgnorePointer(
    child: ReaderNavigation(
      selected: ReaderTab.library,
      onSelect: (_) => _blocked(),
      onShortcut: (_) => _blocked(),
    ),
  ),
);

/// Use the actual bars and progress updates without mounting ReaderPage,
/// which also opens the saved translations and reading rules stores.
class RenderReader extends StatefulWidget {
  const RenderReader({
    super.key,
    required this.title,
    required this.scroll,
    required this.chapter,
  });

  final String title;
  final ScrollController scroll;
  final ReaderChapter chapter;

  @override
  State<RenderReader> createState() => _RenderReaderState();
}

class _RenderReaderState extends State<RenderReader> {
  final _progress = ValueNotifier(0.0);
  late final _auto = ReaderAutoScroll(
    widget.scroll,
    widget.chapter.settings,
    _blocked,
  );

  @override
  void dispose() {
    _progress.dispose();
    _auto.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final chapter = widget.chapter;
    final settings = chapter.settings;
    final last = chapter.index == chapter.count - 1;
    final body = ReaderScrollEvents(
      controller: _auto,
      onFraction: (n) => _progress.value = n.clamp(0, 1),
      child: SingleChildScrollView(
        controller: widget.scroll,
        padding: EdgeInsetsDirectional.only(
          start: settings.sideMargin,
          end: settings.sideMargin,
          top: settings.verticalMargin + 56,
          bottom: 140,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            chapter,
            ReaderChapterEnd(complete: last, onPressed: _blocked),
          ],
        ),
      ),
    );
    return ExcludeFocus(
      child: IgnorePointer(
        child: Scaffold(
          extendBody: true,
          bottomNavigationBar: ReaderNavigationBar(
            chapterTitle: chapter.title,
            index: chapter.index,
            count: chapter.count,
            progress: _progress,
            autoScroll: _auto,
            seek: (_) => _blocked(),
            previous: chapter.index == 0 ? null : _blocked,
            next: last ? null : _blocked,
            chapters: _blocked,
            onListen: _blocked,
            onSettings: _blocked,
          ),
          body: MediaQuery(
            data: MediaQuery.of(context),
            child: Stack(
              children: [
                Positioned.fill(
                  child: SafeArea(
                    child: ReaderPaper(
                      settings: settings,
                      child: Align(
                        alignment: Alignment.topCenter,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 720),
                          child: body,
                        ),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: ReaderTopBar(
                    title: widget.title,
                    bookmarked: false,
                    onBookmark: _blocked,
                    onReload: _blocked,
                    onAction: (_) => _blocked(),
                    actions: (_) => _blocked(),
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
