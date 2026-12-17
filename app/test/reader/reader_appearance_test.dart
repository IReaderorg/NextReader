import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/features/reader/domain/reader_options.dart';
import 'package:nextreader/features/reader/presentation/reader_appearance_controls.dart';
import 'package:nextreader/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets(
    'reader and listening settings share a controlled alignment row',
    (tester) async {
      const prior = ReaderOptions(scrollSpeed: 5, paper: 0xff123456);
      ReaderOptions? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ReaderAlignmentControl(
              options: prior,
              onChanged: (next) => result = next,
            ),
          ),
        ),
      );
      expect(find.byType(IconButton), findsNWidgets(4));
      await tester.tap(find.byIcon(Icons.format_align_justify_rounded));
      await tester.pumpAndSettle();
      expect(result?.alignment, ProseAlignment.justify);
      expect(result?.scrollSpeed, 5);
      expect(result?.paper, prior.paper);
      expect(prior.alignment, ProseAlignment.left);
    },
  );
  testWidgets(
    'reader paper overrides stay local across restart, reset and RTL',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = await SharedPreferences.getInstance();
      final settings = ReadingPreferences(store);
      await tester.binding.setSurfaceSize(const Size(320, 760));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(1.6)),
              child: Directionality(
                textDirection: TextDirection.rtl,
                child: SingleChildScrollView(
                  child: ListenableBuilder(
                    listenable: settings,
                    builder: (context, _) => Column(
                      children: [
                        ReaderPaper(
                          settings: settings,
                          child: const ChapterBody(text: 'A passage.'),
                        ),
                        ReaderAppearanceControls(settings: settings),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final prior = settings.palette;
      await tester.tap(find.byKey(const Key('reader-paper-0')));
      await tester.pumpAndSettle();
      expect(settings.palette, prior);
      expect(settings.readerOptions.paper, 0xff000000);
      expect(ReadingPreferences(store).readerOptions.ink, 0xffffffff);
      expect(
        tester.widget<SelectableText>(find.byType(SelectableText)).style!.color,
        Colors.white,
      );
      await tester.tap(find.byKey(const Key('reader-paper-reset')));
      await tester.pumpAndSettle();
      expect(ReadingPreferences(store).readerOptions.paper, isNull);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a shared color choice validates hex values, transparency and reset',
    (tester) async {
      final results = <Color?>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ReaderColorChoice(
              label: 'Highlight',
              value: Colors.red,
              fallback: Colors.blue,
              transparent: true,
              onChanged: results.add,
            ),
          ),
        ),
      );
      Future<void> open() async {
        await tester.tap(find.text('Highlight'));
        await tester.pumpAndSettle();
      }

      await open();
      await tester.enterText(find.byType(TextField), 'GG');
      await tester.pump();
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
      await tester.enterText(find.byType(TextField), '#89abcd');
      await tester.pump();
      await tester.tap(find.byType(FilledButton));
      await tester.pumpAndSettle();
      expect(results, [const Color(0xff89abcd)]);
      await open();
      await tester.tap(find.byKey(const Key('reader-color-transparent')));
      await tester.pumpAndSettle();
      expect(results.last, Colors.transparent);
      await open();
      await tester.tap(find.text('Reset'));
      await tester.pumpAndSettle();
      expect(results.last, isNull);
    },
  );
}
