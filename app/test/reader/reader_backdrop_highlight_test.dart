import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/features/reader/domain/reader_options.dart';
import 'package:nextreader/features/reader/presentation/notebook/anchors.dart';
import 'package:nextreader/features/reader/presentation/reader_page.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/settings.dart';

import '../l10n/feature_locale.dart';
import 'backdrop_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Uint8List sample;
  setUpAll(() async => sample = await paperSample());

  testWidgets('all note tints stay readable on photos and revert on removal', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final library = PreviewLibrary(empty: true);
    const text = 'abcdef';
    final book = await library.saveBook('Local', 'Fixture', [
      (title: 'First', text: text),
    ]);
    for (final mark in HighlightColor.values) {
      final i = mark.index;
      await library.annotate(book.id, 0, i, i + 1, text[i], '', i);
    }
    final store = BackdropFixture()
      ..current = 'saved'
      ..bytes = sample;
    final settings = ReadingPreferences(null, backdrop: store);
    addTearDown(settings.dispose);
    await tester.pumpWidget(
      ReadingScope(
        preferences: settings,
        child: localizedFeature(
          ReaderPage(
            book: book,
            library: library,
            chapters: await library.contents(book.id),
            start: 0,
            settings: settings,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await waitForPaper(tester, 'image');
    final body = find.byType(ChapterBody);
    List<TextSpan> spans() => tester.widget<ChapterBody>(body).spans!;
    for (final (paper, ink) in [
      (0xff262626, 0xffe9e9e9),
      (0xff000000, 0xffffffff),
      (0xfff0e2c4, 0xff463826),
      (0xffaaaaaa, 0xff777777),
    ]) {
      await settings.saveReaderOptions(ReaderOptions(paper: paper, ink: ink));
      await tester.pumpAndSettle();
      final layer = tester.widget<DecoratedBox>(paperControl('veil'));
      final veil = (layer.decoration as BoxDecoration).color!;
      final normal = DefaultTextStyle.of(tester.element(body)).style.color!;
      expect(TextSpan(children: spans()).toPlainText(), text);
      expect(spans(), hasLength(HighlightColor.values.length));
      for (final mark in HighlightColor.values) {
        final style = spans()[mark.index].style!;
        final fg = (style.color ?? normal).computeLuminance() + .05;
        for (final source in [Colors.white, Colors.black, Color(paper)]) {
          final bg =
              Color.alphaBlend(
                style.backgroundColor!,
                Color.alphaBlend(veil, source),
              ).computeLuminance() +
              .05;
          expect(
            bg > fg ? bg / fg : fg / bg,
            greaterThanOrEqualTo(4.5),
            reason: '$mark on $source over ${Color(paper)}',
          );
        }
      }
    }
    store.current = null;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(paperControl('image'), findsNothing);
    for (final mark in HighlightColor.values) {
      final style = spans()[mark.index].style!;
      expect(style.color, isNull);
      expect(style.backgroundColor, mark.color.withValues(alpha: .4));
    }
  });
}
