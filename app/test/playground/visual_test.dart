@Tags(['golden'])
library;

import 'dart:async';
import 'dart:ui' show SemanticsAction;

import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/controls.dart';
import 'package:omnira/design/navigation.dart';
import 'package:omnira/features/downloads/download_services.dart';
import 'package:omnira/features/downloads/presentation/downloads_page.dart';
import 'package:omnira/features/downloads/presentation/storage_cleanup_page.dart';
import 'package:omnira/features/library/domain/chapter_health.dart';
import 'package:omnira/features/library/presentation/book_cover.dart';
import 'package:omnira/features/library/presentation/chapter_health_sheet.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/preview.dart';

import '../../playground/catalog.dart';
import '../../playground/preview.dart';
import '../downloads/source_library_test.dart' show TestCatalog;

part 'review_scenes.dart';

Future<AppStrings> _mount(WidgetTester tester, Preview sample) async {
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
  return tester.element(find.byKey(const Key('preview-surface'))).l10n;
}

Future<void> _compare(WidgetTester tester, String name) async {
  expect(tester.takeException(), isNull);
  await expectLater(
    find.byKey(const Key('golden')),
    matchesGoldenFile('goldens/$name.png'),
  );
}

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
    final arabic = FontLoader('NotoNaskhArabic')
      ..addFont(rootBundle.load('assets/fonts/NotoNaskhArabic-Regular.ttf'));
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
  testWidgets('narrow source rows keep names and management visible', (
    tester,
  ) async {
    final s = await _mount(
      tester,
      const Preview(story: Story.sources, size: narrow),
    );
    final title = find.byWidgetPredicate(
      (w) => w is RichText && w.text.toPlainText() == s.playgroundSampleSource,
    );
    expect(title, findsNWidgets(2));
    for (final name in tester.renderObjectList<RenderParagraph>(title)) {
      expect(name.didExceedMaxLines, isFalse);
    }
    final manage = find.byTooltip(
      s.sourceManagerActions(s.playgroundSampleSource),
    );
    expect(manage.hitTestable(), findsNWidgets(2));
    expect(find.byType(Switch).hitTestable(), findsOneWidget);
    expect(find.byTooltip(s.sourceHubPin).hitTestable(), findsOneWidget);
    await tester.tap(manage.last);
    await tester.pumpAndSettle();
    expect(find.byType(CloseButton), findsOneWidget);
  });

  testWidgets('book preview keeps saved progress and tracking independent', (
    tester,
  ) async {
    final labels = await _mount(
      tester,
      const Preview(story: Story.bookDetails),
    );
    final progress = find.text(labels.bookReadCount(2, 12));
    expect(progress, findsOneWidget);
    expect(find.text(labels.bookOfflineStatus(4, 12)), findsOneWidget);
    final membership = tester.getCenter(find.text(labels.inLibrary));
    final tracking = tester.getCenter(find.text(labels.notTracked));
    expect(tracking.dy, closeTo(membership.dy, 1));
    expect(
      tester.getCenter(find.text(labels.bookRemove)).dy,
      greaterThan(tracking.dy),
    );
    await tester.tap(find.text(labels.notTracked));
    await tester.pumpAndSettle();
    expect(find.text(labels.tracked), findsOneWidget);
    await tester.tap(find.text(labels.bookRemove));
    await tester.pumpAndSettle();
    expect(progress, findsNothing);
    expect(find.text(labels.tracked), findsOneWidget);
    await tester.tap(find.text(labels.addToLibrary));
    await tester.pumpAndSettle();
    expect(progress, findsOneWidget);
  });

  _reviewScenes(narrow);
  testWidgets('reviewed scene navigation-phone-fa', (tester) async {
    final labels = await _mount(
      tester,
      const Preview(
        story: Story.navigation,
        size: narrow,
        locale: 'fa',
        scale: 2,
        appearance: Appearance.ink,
      ),
    );
    final actions = find.semantics.byAction(SemanticsAction.customAction);
    expect(actions, findsNWidgets(ReaderTab.values.length));
    var previous = narrow.width;
    for (final item in ReaderTab.values) {
      final x = tester.getCenter(find.byKey(ValueKey(item))).dx;
      expect(x, lessThan(previous));
      previous = x;
      final node = actions.evaluate().singleWhere(
        (node) => node.label == item.title(labels),
      );
      expect(
        node,
        isSemantics(
          isSelected: item == ReaderTab.library,
          isButton: true,
          hasTapAction: true,
          customActions: [
            CustomSemanticsAction(label: item.shortcutTitle(labels)),
          ],
        ),
      );
    }
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text(labels.updates), findsOneWidget);
    expect(
      actions.evaluate().singleWhere((node) => node.label == labels.updates),
      isSemantics(isSelected: true, isFocused: true),
    );
    await _compare(tester, 'navigation-phone-fa');
  });

  testWidgets('reviewed scene chapter-selection-ar', (tester) async {
    final labels = await _mount(
      tester,
      const Preview(
        story: Story.chapterRow,
        size: narrow,
        locale: 'ar',
        appearance: Appearance.dark,
        scale: 1.6,
      ),
    );
    final rows = find.semantics.byAction(SemanticsAction.longPress);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(rows.evaluate().first, isSemantics(isFocused: true));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    final selected = rows.evaluate().first;
    expect(
      selected,
      isSemantics(
        isSelected: true,
        hasLongPressAction: true,
        onLongPressHint: labels.selectionRemoveItem,
      ),
    );
    expect(labels.offline.allMatches(selected.label), hasLength(1));
    expect(find.byTooltip(labels.deleteContent), findsNothing);
    // Selection mode must expose the same selection control on the current chapter.
    expect(find.byIcon(Icons.menu_book_rounded), findsNothing);
    expect(find.byIcon(Icons.circle_outlined), findsWidgets);
    await _compare(tester, 'chapter-selection-ar');
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(
      rows.evaluate().first,
      isSemantics(isSelected: false, onLongPressHint: labels.selectionAddItem),
    );
    expect(find.byTooltip(labels.deleteContent), findsWidgets);
  });

  testWidgets('reviewed scene dialog-clear-es', (tester) async {
    final labels = await _mount(
      tester,
      const Preview(
        story: Story.downloads,
        scene: Scene.offline,
        size: narrow,
        locale: 'es',
        scale: 2,
      ),
    );
    Future<void> clearQueue() async {
      await tester.tap(find.byTooltip(labels.downloadActions));
      await tester.pumpAndSettle();
      await tester.tap(find.text(labels.downloadClearQueue));
      await tester.pumpAndSettle();
    }

    await clearQueue();
    final dialog = find.byType(AlertDialog);
    expect(dialog, findsOneWidget);
    final warning = find.text(labels.downloadClearHint);
    final paragraph = tester.renderObject<RenderParagraph>(warning);
    expect(
      paragraph.getMaxIntrinsicHeight(paragraph.size.width),
      lessThanOrEqualTo(paragraph.size.height),
    );
    expect(
      tester.getBottomLeft(warning).dy,
      lessThanOrEqualTo(tester.getTopLeft(find.text(labels.cancel)).dy),
    );
    for (final label in [labels.cancel, labels.downloadClearAll]) {
      final target = find.text(label);
      expect(target.hitTestable(), findsOneWidget);
      expect(
        tester.getSemantics(target),
        isSemantics(isButton: true, hasTapAction: true),
      );
    }
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await _compare(tester, 'dialog-clear-es');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(dialog, findsNothing);
    expect(find.text(labels.downloadCleared), findsNothing);
    expect(find.text(labels.playgroundSampleTitle), findsWidgets);
    await clearQueue();
    await tester.tap(find.text(labels.downloadClearAll));
    await tester.pumpAndSettle();
    expect(dialog, findsNothing);
    expect(find.text(labels.downloadCleared), findsOneWidget);
    expect(find.text(labels.downloadEmpty), findsOneWidget);
    expect(find.text(labels.playgroundSampleTitle), findsNothing);
  });

  testWidgets('a short dialog scrolls its warning above the actions', (
    tester,
  ) async {
    final labels = await _mount(
      tester,
      const Preview(
        story: Story.dialog,
        size: Size(320, 420),
        locale: 'es',
        scale: 2,
      ),
    );
    await tester.tap(find.byKey(const Key('sample-open')));
    await tester.pumpAndSettle();
    final cancel = find.text(labels.cancel);
    final detail = find.text(labels.downloadClearHint);
    final boundary = tester.getTopLeft(cancel).dy;
    expect(tester.getBottomLeft(detail).dy, greaterThan(boundary));
    await tester.drag(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(SingleChildScrollView),
      ),
      const Offset(0, -600),
    );
    await tester.pumpAndSettle();
    expect(tester.getBottomLeft(detail).dy, lessThan(boundary));
    expect(tester.getTopLeft(cancel).dy, boundary);
    expect(find.text(labels.downloadClearAll).hitTestable(), findsOneWidget);
    await tester.tap(cancel);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text(labels.downloadCleared), findsNothing);
  });

  testWidgets('wide rail fits translated destinations at regular size', (
    tester,
  ) async {
    await _mount(
      tester,
      const Preview(story: Story.navigation, size: wide, locale: 'es'),
    );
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
      await _mount(tester, sample);
      if (sample.story == Story.bookDetails) {
        // Virtual time does not wait for the bundled cover to decode.
        final cover = find.descendant(
          of: find.byType(MissingBookCover),
          matching: find.byType(Image),
        );
        final provider = tester.widget<Image>(cover).image;
        await tester.runAsync(
          () => precacheImage(provider, tester.element(cover)),
        );
        await tester.pumpAndSettle();
      }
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
      await _compare(tester, entry.key);
    });
  }
}
