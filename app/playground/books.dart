import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/chapter_body.dart';
import 'package:omnira/design/controls.dart';
import 'package:omnira/design/theme.dart';
import 'package:omnira/features/library/presentation/book_cover.dart';
import 'package:omnira/features/library/presentation/book_header.dart';
import 'package:omnira/features/library/presentation/book_tile.dart';
import 'package:omnira/features/library/presentation/book_viewport.dart';
import 'package:omnira/features/library/presentation/chapter_actions/chapter_bar.dart';
import 'package:omnira/features/reader/domain/reader_options.dart';
import 'package:omnira/features/reader/presentation/reader_appearance_controls.dart';
import 'package:omnira/features/reader/presentation/reader_chapter.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/settings.dart';

import 'catalog.dart';

class LibraryExample extends StatefulWidget {
  const LibraryExample({super.key, required this.sample});
  final Preview sample;

  @override
  State<LibraryExample> createState() => _LibraryExampleState();
}

class _LibraryExampleState extends State<LibraryExample> {
  final selected = <int>{};

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final sample = widget.sample;
    final card = sample.story == Story.bookCard;
    return BookViewport(
      layout: card ? ShelfLayout.comfortable : ShelfLayout.compact,
      columns: 0,
      itemCount: card ? 1 : 16,
      itemBuilder: (context, index, layout) {
        final title = sample.longText || index.isEven
            ? sample.title(s)
            : s.playgroundSampleChapter;
        void select() => setState(() {
          if (!selected.remove(index)) selected.add(index);
        });
        return BookTile(
          title: title,
          author: s.playgroundSampleAuthor,
          layout: layout,
          cover: MissingBookCover(seed: index),
          selected: selected.contains(index),
          onLongPress: select,
          onTap: selected.isNotEmpty
              ? select
              : () => sheet<void>(
                  context,
                  ChapterExample(sample: sample, title: title, seed: index),
                ),
        );
      },
    );
  }
}

class ChapterExample extends StatefulWidget {
  const ChapterExample({
    super.key,
    required this.sample,
    this.title,
    this.seed = 0,
  });
  final Preview sample;
  final String? title;
  final int seed;

  @override
  State<ChapterExample> createState() => _ChapterExampleState();
}

class _ChapterExampleState extends State<ChapterExample> {
  final selected = <int>{};
  final saved = <int>{0, 1, 2, 4};
  int active = 2;
  bool inLibrary = true;
  bool tracked = false;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final sample = widget.sample;
    return ListView(
      padding: Space.gutter,
      children: [
        if (sample.story != Story.chapterRow)
          BookHeader(
            title: widget.title ?? sample.title(s),
            author: s.playgroundSampleAuthor,
            publicationStatus: 1,
            chapters: 12,
            read: active,
            inLibrary: inLibrary,
            offlineStatus: s.bookOfflineStatus(saved.length, 12),
            tracked: tracked,
            onTrack: () => setState(() => tracked = !tracked),
            onRemove: () => setState(() => inLibrary = false),
            libraryAction: inLibrary
                ? null
                : FilledButton.icon(
                    onPressed: () => setState(() => inLibrary = true),
                    icon: const Icon(Icons.library_add_outlined),
                    label: Text(s.addToLibrary),
                  ),
            cover: (width) => SizedBox(
              width: width,
              height: width * Space.coverRatio,
              child: MissingBookCover(seed: widget.seed),
            ),
          ),
        for (int i = 0; i < 12; i++)
          ChapterRow(
            index: i,
            info: (
              title: sample.longText
                  ? s.playgroundLongTitle
                  : s.playgroundSampleChapter,
              bookmarked: i == 1,
              available: saved.contains(i),
              wasRead: i < active,
              addedAt: 0,
              uploadedAtMs: null,
            ),
            current: i == active,
            mapped: true,
            selected: selected.contains(i),
            selecting: selected.isNotEmpty,
            numbersOnly: false,
            open: () => setState(() => active = i),
            select: () => setState(() {
              if (!selected.remove(i)) selected.add(i);
            }),
            transfer: () => setState(() {
              if (!saved.remove(i)) saved.add(i);
            }),
          ),
      ],
    );
  }
}

class ReaderExample extends StatefulWidget {
  const ReaderExample({
    super.key,
    required this.sample,
    required this.settings,
  });
  final Preview sample;
  final ReadingPreferences settings;

  @override
  State<ReaderExample> createState() => _ReaderExampleState();
}

class _ReaderExampleState extends State<ReaderExample> {
  int index = 1;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final settings = widget.settings;
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) => ReaderPaper(
        settings: settings,
        child: SingleChildScrollView(
          padding: EdgeInsets.symmetric(
            horizontal: settings.sideMargin,
            vertical: settings.verticalMargin,
          ),
          child: ReaderChapter(
            title: index.isOdd
                ? s.playgroundSampleChapter
                : widget.sample.title(s),
            index: index,
            count: 12,
            active: true,
            settings: settings,
            onAction: (action) {
              switch (action) {
                case ReadingAction.controls:
                  showAppearance(context, settings);
                case ReadingAction.forward:
                  if (index < 11) setState(() => index++);
                case ReadingAction.backward:
                  if (index > 0) setState(() => index--);
              }
            },
            child: ChapterBody(text: widget.sample.prose(s)),
          ),
        ),
      ),
    );
  }
}

class AppearanceExample extends StatelessWidget {
  const AppearanceExample({super.key, required this.settings});
  final ReadingPreferences settings;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: Space.sheet,
    child: ListenableBuilder(
      listenable: settings,
      builder: (context, _) => ReaderAppearanceControls(settings: settings),
    ),
  );
}

Future<void> showAppearance(
  BuildContext context,
  ReadingPreferences settings,
) => sheet<void>(context, AppearanceExample(settings: settings));
