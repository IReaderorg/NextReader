@Tags(['golden'])
library;

import 'dart:io';

import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../playground/catalog.dart';
import '../../playground/preview.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final roboto = FontLoader('Roboto');
    for (final weight in ['regular', 'medium', 'bold']) {
      roboto.addFont(rootBundle.load('assets/fonts/roboto-$weight.ttf'));
    }
    final lora = FontLoader('Lora')
      ..addFont(rootBundle.load('assets/fonts/Lora.ttf'));
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    final bytes = await File('test/playground/fonts/NotoSansArabic.ttf')
        .readAsBytes();
    final arabic = FontLoader('PlaygroundArabic')
      ..addFont(Future.value(ByteData.sublistView(bytes)));
    await Future.wait([
      roboto.load(),
      lora.load(),
      icons.load(),
      arabic.load(),
    ]);
  });

  const narrow = Size(320, 680);
  const largePhone = Size(430, 932);
  const tablet = Size(800, 1024);
  const wide = Size(1280, 760);
  testWidgets('wide rail fits translated destinations at regular size', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = wide;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      const StoryView(
        sample: Preview(story: Story.navigation, size: wide, locale: 'es'),
        stationary: true,
      ),
    );
    await tester.pump();
    final updates = find.text('Actualizaciones');
    expect(updates, findsOneWidget);
    expect(
      tester.renderObject<RenderParagraph>(updates).didExceedMaxLines,
      isFalse,
    );
    await tester.tap(updates);
    await tester.pumpAndSettle();
    for (final item in tester.renderObjectList<RenderParagraph>(updates)) {
      expect(item.didExceedMaxLines, isFalse);
    }
  });
  const examples = <String, Preview>{
    'buttons-es': Preview(
      story: Story.buttons,
      locale: 'es',
      size: narrow,
      scale: 1.6,
    ),
    'library': Preview(story: Story.library),
    'library-tablet-dark': Preview(
      story: Story.library,
      size: tablet,
      appearance: Appearance.dark,
    ),
    'speech-large-phone': Preview(
      story: Story.speech,
      size: largePhone,
      appearance: Appearance.dark,
      locale: 'es',
    ),
    'reader-fa-ink': Preview(
      story: Story.reader,
      locale: 'fa',
      appearance: Appearance.ink,
      longText: true,
    ),
    'book-details': Preview(story: Story.bookDetails),
    'chapter-row-ar': Preview(
      story: Story.chapterRow,
      locale: 'ar',
      longText: true,
      scale: 1.4,
    ),
    'downloads-partial': Preview(story: Story.downloads, scene: Scene.partial),
    'sources-narrow': Preview(story: Story.sources, size: narrow),
    'settings-rtl': Preview(story: Story.settings, locale: 'fa', size: tablet),
    'dialog': Preview(story: Story.dialog),
    'sheet': Preview(story: Story.sheet, appearance: Appearance.dark),
    'navigation-desktop': Preview(story: Story.navigation, size: wide),
    'empty': Preview(story: Story.emptyPanel, locale: 'es'),
    'error': Preview(story: Story.states, scene: Scene.error),
    'loading': Preview(story: Story.states, scene: Scene.loading),
  };
  for (final entry in examples.entries) {
    testWidgets('reviewed scene ${entry.key}', (tester) async {
      final sample = entry.value;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = sample.size;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        RepaintBoundary(
          key: const Key('golden'),
          child: StoryView(sample: sample, stationary: true),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      if (sample.story == Story.dialog || sample.story == Story.sheet) {
        await tester.tap(find.byKey(const Key('sample-open')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 550));
        expect(
          sample.story == Story.dialog
              ? find.byType(AlertDialog)
              : find.byType(BottomSheet),
          findsOneWidget,
        );
      }
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byKey(const Key('golden')),
        matchesGoldenFile('goldens/${entry.key}.png'),
      );
    });
  }
}
