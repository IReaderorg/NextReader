import 'dart:async';

import 'package:flutter/rendering.dart' show BackdropFilterLayer;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/app.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/design/navigation.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/features/reader/presentation/reader_navigation.dart';
import 'package:nextreader/features/reader/presentation/reader_page.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _home = find.byType(ReaderNavigation);
final _footer = find.byType(ReaderNavigationBar);

Finder _surface(Finder child) => find
    .ancestor(
      of: child,
      matching: find.byWidgetPredicate(
        (widget) => widget is Material && widget.shape is OutlinedBorder,
      ),
    )
    .first;

Future<PreviewLibrary> _start(WidgetTester tester, Palette palette) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  tester.view.physicalSize = const Size(320, 740);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  tester.platformDispatcher.textScaleFactorTestValue = 1.4;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  SharedPreferences.setMockInitialValues({
    'languageTag': 'ar',
    'palette': palette.name,
  });
  addTearDown(() => SharedPreferences.setMockInitialValues({}));
  final library = PreviewLibrary(empty: true);
  await library.saveBook('River', 'Test', [
    (title: 'Dawn', text: 'Light on the water.\n' * 120),
    (title: 'Dusk', text: 'Evening.'),
  ]);
  final preferences = await SharedPreferences.getInstance();
  await tester.pumpWidget(
    NextReader(library: library, preferences: preferences),
  );
  await tester.pumpAndSettle();
  expect(Directionality.of(tester.element(_home)), TextDirection.rtl);
  return library;
}

Future<void> _read(WidgetTester tester, PreviewLibrary library) async {
  final book = (await library.books()).single;
  final context = tester.element(_home);
  unawaited(
    openChapter(
      context,
      book: book,
      library: library,
      settings: ReadingScope.maybeOf(context)!,
      index: 0,
    ),
  );
  await tester.pumpAndSettle();
  expect(find.text('River'), findsOneWidget);
  expect(_footer, findsOneWidget);
}

void main() {
  testWidgets('phone bar does not filter the shelf during tab changes', (
    tester,
  ) async {
    await _start(tester, Palette.gold);
    final filters = <int>[];
    void sample(ReaderTab tab) {
      expect(tester.widget<ReaderNavigation>(_home).selected, tab);
      filters.add(tester.layers.whereType<BackdropFilterLayer>().length);
    }

    sample(ReaderTab.library);
    await tester.tap(
      find.descendant(of: _home, matching: find.byIcon(ReaderTab.history.icon)),
    );
    await tester.pump();
    sample(ReaderTab.history);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit1);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    sample(ReaderTab.library);
    expect(filters, [0, 0, 0]);
  });

  testWidgets('reader bars protect taps without sampling scrolling text', (
    tester,
  ) async {
    await _read(tester, await _start(tester, Palette.night));
    final filters = <int>[];
    final labels = tester.element(_footer).l10n;
    final scroll = find.byKey(const Key('reader-scroll'));
    final position = tester
        .widget<SingleChildScrollView>(scroll)
        .controller!
        .position;
    void sample() =>
        filters.add(tester.layers.whereType<BackdropFilterLayer>().length);

    sample();
    final top = tester.getRect(_surface(find.text('River')));
    await tester.tapAt(top.topCenter + const Offset(0, 2));
    await tester.pumpAndSettle();
    expect(position.pixels, 0);
    expect(_footer, findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 48));
    sample();
    await tester.pumpAndSettle();
    expect(position.pixels, greaterThan(0));
    expect(_footer, findsOneWidget);
    sample();
    await tester.tap(find.byTooltip(labels.readerBookmarkChapter));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('reader-chapters')));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byTooltip(labels.readerRemoveBookmark), findsOneWidget);
    sample();
    expect(filters, [0, 0, 0, 0]);
  });

  for (final (name, palette, features) in [
    ('E-Ink', Palette.ink, const FakeAccessibilityFeatures()),
    (
      'high contrast',
      Palette.paper,
      const FakeAccessibilityFeatures(highContrast: true),
    ),
    (
      'reduced motion',
      Palette.night,
      const FakeAccessibilityFeatures(disableAnimations: true),
    ),
  ]) {
    testWidgets('$name keeps solid bars and working chapter navigation', (
      tester,
    ) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue = features;
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      final library = await _start(tester, palette);
      expect(tester.layers.whereType<BackdropFilterLayer>(), isEmpty);
      void solid(Finder child) {
        expect(tester.widget<Material>(_surface(child)).color?.a, 1);
      }

      final homeBar = find
          .descendant(of: _home, matching: find.byType(Material))
          .first;
      expect(tester.widget<Material>(homeBar).color?.a, 1);
      await _read(tester, library);
      await tester.tap(
        find.byTooltip(tester.element(_footer).l10n.nextChapter),
      );
      await tester.pumpAndSettle();
      expect(tester.widget<ReaderNavigationBar>(_footer).index, 1);
      expect(tester.layers.whereType<BackdropFilterLayer>(), isEmpty);
      solid(find.text('River'));
      solid(find.byKey(const Key('reader-chapters')));
    });
  }
}
