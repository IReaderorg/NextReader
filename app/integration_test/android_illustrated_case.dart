import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/reader/domain/reader_options.dart';
import 'package:nextreader/features/reader/presentation/reader_page.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/settings.dart';

import 'probe_pixel.dart';

const _lead = 'بحر 🌊';
const _tail = 'ضوء';
const _alt = 'الميناء';

class _IllustratedBook extends PreviewLibrary
    implements PreparedChapterReader, ChapterImageReader {
  _IllustratedBook() : super(empty: true);

  final pixel = probePixel();
  final requests = <(int, int, int, String)>[];

  @override
  Future<PreparedReading> readPrepared(
    int id,
    int index, {
    void Function(ReaderPosition)? onPosition,
  }) async {
    final chapter = await read(id, index);
    final offset = index == 0 ? _lead.length : 0;
    return (
      original: chapter,
      prepared: chapter,
      highlightOffsets: null,
      images: (
        revision: 'revision-$index',
        items: [
          for (final sequence in index == 0 ? const [2] : const [1, 5])
            (
              sequence: sequence,
              offset: offset,
              preparedOffset: offset,
              alt: index == 0 ? _alt : null,
              width: 1,
              height: 1,
              bytes: pixel.length,
            ),
        ],
      ),
    );
  }

  @override
  Future<Uint8List> readChapterImage(
    int id,
    int index,
    int sequence,
    String revision,
  ) async {
    requests.add((id, index, sequence, revision));
    return Uint8List.fromList(pixel);
  }
}

void androidIllustratedCase() {
  testWidgets(
    'the RTL reader draws mixed pages and keeps the second image on reflow',
    (tester) async {
      // The binding resets lifecycle state after the preceding platform view
      // test. An inactive reader intentionally blocks turns and image reads.
      if (tester.binding.lifecycleState == null) {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
      }
      expect(tester.binding.lifecycleState, AppLifecycleState.resumed);
      final library = _IllustratedBook();
      final inset = ValueNotifier<double>(0);
      addTearDown(inset.dispose);
      const chapters = <Chapter>[
        (title: 'الشاطئ', text: '$_lead$_tail'),
        (title: 'الصور', text: ''),
      ];
      final book = await library.saveBook('الساحل', 'كاتب', chapters);
      final settings = ReadingPreferences(null);
      addTearDown(settings.dispose);
      await settings.update(incognito: true);
      // The image viewer has its own reading direction, independent of locale.
      await settings.saveImageReadingMode('rtl');
      await settings.saveReaderOptions(
        const ReaderOptions(mode: ReadingMode.paged, transitions: false),
      );
      await tester.pumpWidget(
        ReadingScope(
          preferences: settings,
          child: MaterialApp(
            locale: const Locale('ar'),
            builder: (_, child) => ValueListenableBuilder<double>(
              valueListenable: inset,
              child: child,
              builder: (_, value, navigator) => Padding(
                padding: EdgeInsets.symmetric(horizontal: value),
                child: navigator,
              ),
            ),
            localizationsDelegates: AppStrings.delegates,
            supportedLocales: AppStrings.supportedLocales,
            theme: ReaderDesign.theme(Palette.night, Brightness.dark),
            home: ReaderPage(
              library: library,
              book: book,
              start: 0,
              settings: settings,
              chapters: [
                // Both are local, including the chapter whose only content is art.
                for (final chapter in chapters)
                  (
                    title: chapter.title,
                    available: true,
                    wasRead: false,
                    bookmarked: false,
                    addedAt: 0,
                    uploadedAtMs: null,
                  ),
              ],
            ),
          ),
        ),
      );

      final deadline = tester.binding.clock.fromNowBy(
        const Duration(seconds: 16),
      );
      Future<void> ready(Finder target) async {
        do {
          await tester.pump(const Duration(milliseconds: 50));
          if (target.evaluate().isNotEmpty) break;
          // Decoder callbacks can arrive independently of the Flutter clock.
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
        } while (tester.binding.clock.now().isBefore(deadline));
        await tester.pumpAndSettle(
          const Duration(milliseconds: 50),
          EnginePhase.sendSemanticsUpdate,
          const Duration(seconds: 3),
        );
        expect(target, findsOneWidget);
      }

      final pages = find.byType(PageView);
      final prose = find.byType(ChapterBody);
      final decoded = find.descendant(
        of: pages,
        matching: find.byWidgetPredicate(
          (w) => w is RawImage && w.image != null,
          description: 'decoded chapter frame',
        ),
      );

      Future<void> forward() async {
        final rect = tester.getRect(pages);
        await tester.timedDragFrom(
          rect.centerLeft + Offset(rect.width * .15, 0),
          Offset(rect.width * .7, 0),
          const Duration(milliseconds: 300),
        );
        await tester.pumpAndSettle();
      }

      Future<void> picture(int index, int sequence, String label) async {
        await ready(find.bySemanticsLabel(label));
        await ready(decoded);
        expect(prose, findsNothing);
        expect(library.requests.last, (
          book.id,
          index,
          sequence,
          'revision-$index',
        ));
      }

      await ready(prose);
      final context = tester.element(pages);
      final labels = context.l10n;
      expect(Directionality.of(context), TextDirection.rtl);
      expect(tester.widget<ChapterBody>(prose).text, _lead);
      await forward();
      await picture(0, 2, _alt);
      await forward();
      await ready(prose);
      expect(tester.widget<ChapterBody>(prose).text, _tail);

      await tester.tap(find.byTooltip(labels.nextChapter));
      await picture(1, 1, labels.chapterIllustration(1));
      await forward();
      await picture(1, 5, labels.chapterIllustration(2));
      final width = tester.getSize(pages).width;
      // Exercise actual viewport reflow. Text margins apply only to prose.
      inset.value = 36;
      await picture(1, 5, labels.chapterIllustration(2));
      expect(tester.getSize(pages).width, lessThan(width));
      expect(
        tester.getSemantics(find.byKey(const Key('reader-image-jump'))).value,
        labels.imageReaderPage(2, 2),
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );
}
