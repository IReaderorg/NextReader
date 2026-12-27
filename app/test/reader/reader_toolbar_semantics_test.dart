import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/reader/presentation/auto_scroll.dart';
import 'package:nextreader/features/reader/presentation/reader_navigation.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/settings.dart';

import '../l10n/feature_locale.dart';

void _expectAction(String label, {bool enabled = true, bool? toggled}) {
  expect(
    find.semantics.byLabel(label).evaluate().single,
    isSemantics(
      label: label,
      isButton: true,
      hasEnabledState: true,
      isEnabled: enabled,
      hasTapAction: enabled,
      hasToggledState: toggled != null,
      isToggled: toggled,
    ),
  );
}

void main() {
  testWidgets(
    'the narrow automatic scroll control has a complete label and one full accessible name',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final settings = ReadingPreferences(null);
      final scroll = ScrollController();
      final progress = ValueNotifier(0.0);
      final auto = ReaderAutoScroll(scroll, settings, () {});
      addTearDown(settings.dispose);
      addTearDown(scroll.dispose);
      addTearDown(progress.dispose);
      addTearDown(auto.dispose);
      await tester.pumpWidget(
        localizedFeature(
          Scaffold(
            bottomNavigationBar: ReaderNavigationBar(
              index: 0,
              count: 1,
              progress: progress,
              seek: (_) {},
              previous: null,
              next: null,
              chapters: () {},
              onListen: () {},
              autoScroll: auto,
              onSettings: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final labels = tester.element(find.byType(ReaderNavigationBar)).l10n;
      _expectAction(labels.autoScroll, enabled: false, toggled: false);
      expect(find.byTooltip(labels.previousChapter), findsNothing);
      expect(find.byTooltip(labels.nextChapter), findsNothing);
      expect(
        find.byKey(const Key('reader-progress')).hitTestable(),
        findsOneWidget,
      );
      final label = find.byWidgetPredicate(
        (w) => w is Text && w.semanticsLabel == labels.autoScroll,
      );
      final paragraph = tester.renderObject<RenderParagraph>(
        find.descendant(of: label, matching: find.byType(RichText)),
      );
      expect(paragraph.didExceedMaxLines, isFalse);
      final text = tester.widget<Text>(label).data!;
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: 0, extentOffset: text.length),
      );
      expect(boxes.map((box) => box.top).toSet(), hasLength(1));
      for (final name in [
        labels.chapters,
        labels.bookListen,
        labels.autoScroll,
        labels.bookPreferences,
      ]) {
        final size = find.semantics.byLabel(name).evaluate().single.rect.size;
        expect(
          size.shortestSide,
          greaterThanOrEqualTo(kMinInteractiveDimension),
        );
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Reader toolbar exposes each Spanish action once with a button role',
    (tester) async {
      final progress = ValueNotifier(.5);
      addTearDown(progress.dispose);
      final actions = <String>[];
      await tester.pumpWidget(
        localizedFeature(
          Scaffold(
            body: ReaderNavigationBar(
              index: 0,
              count: 1,
              progress: progress,
              seek: null,
              previous: null,
              next: null,
              chapters: () => actions.add('chapters'),
              onListen: () => actions.add('listen'),
              onSettings: () => actions.add('settings'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final strings = tester.element(find.byType(ReaderNavigationBar)).l10n;
      for (final label in [
        strings.chapters,
        strings.bookListen,
        strings.bookPreferences,
      ]) {
        _expectAction(label);
        tester.semantics.tap(find.semantics.byLabel(label));
        await tester.pumpAndSettle();
      }
      expect(actions, ['chapters', 'listen', 'settings']);
      expect(find.semantics.byLabel(strings.autoScroll).evaluate(), isEmpty);
      expect(find.byKey(const Key('reader-progress')), findsNothing);
    },
  );

  testWidgets('progress ticks and seeking keep both chapter actions intact', (
    tester,
  ) async {
    final progress = ValueNotifier(.2);
    addTearDown(progress.dispose);
    final calls = <double>[];
    await tester.pumpWidget(
      localizedFeature(
        Scaffold(
          body: ReaderNavigationBar(
            index: 1,
            count: 3,
            progress: progress,
            seek: (value) {
              calls.add(value);
              progress.value = value;
            },
            previous: () {},
            next: () {},
            chapters: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final arrows = find.descendant(
      of: find.byType(ReaderNavigationBar),
      matching: find.byType(IconButton),
    );
    final before = tester.widgetList<IconButton>(arrows).toList();
    expect(before, hasLength(2));
    Slider slider() =>
        tester.widget<Slider>(find.byKey(const Key('reader-progress')));
    progress.value = .4;
    await tester.pump();
    expect(slider().value, .4);
    expect(tester.widgetList<IconButton>(arrows), before);
    slider().onChangeStart!(slider().value);
    slider().onChanged!(.8);
    progress.value = .5;
    await tester.pump();
    expect(slider().value, .8);
    expect(calls, isEmpty);
    slider().onChangeEnd!(.8);
    await tester.pumpAndSettle();
    expect(calls, [.8]);
    expect(tester.widgetList<IconButton>(arrows), before);
    expect(slider().value, .8);
  });

  testWidgets(
    'RTL auto-scroll reports disabled, available, running and stopped',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 740));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final scroll = ScrollController();
      final progress = ValueNotifier(0.0);
      final settings = ReadingPreferences(null);
      var ends = 0;
      final auto = ReaderAutoScroll(scroll, settings, () => ends++);
      addTearDown(scroll.dispose);
      addTearDown(progress.dispose);
      addTearDown(settings.dispose);
      addTearDown(auto.dispose);
      await tester.pumpWidget(
        localizedFeature(
          Scaffold(
            body: Column(
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    controller: scroll,
                    child: const SizedBox(height: 4000),
                  ),
                ),
                ReaderNavigationBar(
                  index: 0,
                  count: 1,
                  progress: progress,
                  seek: (_) {},
                  previous: null,
                  next: null,
                  chapters: () {},
                  autoScroll: auto,
                ),
              ],
            ),
          ),
          language: 'ar',
          scale: 1.4,
        ),
      );
      await tester.pumpAndSettle();
      final context = tester.element(find.byType(ReaderNavigationBar));
      expect(Directionality.of(context), TextDirection.rtl);
      final label = context.l10n.autoScroll;
      final slider = find.byKey(const Key('reader-progress'));
      final initial = tester.widget<Slider>(slider);
      final menu = find.byKey(const Key('reader-chapters'));
      final chapters = tester.widget<TextButton>(menu);
      _expectAction(label, enabled: false, toggled: false);
      auto.report(scroll.position);
      await tester.pumpAndSettle();
      _expectAction(label, toggled: false);
      expect(tester.widget<Slider>(slider), same(initial));
      expect(tester.widget<TextButton>(menu), same(chapters));
      tester.semantics.tap(find.semantics.byLabel(label));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(auto.running, isTrue);
      _expectAction(label, toggled: true);
      tester.semantics.tap(find.semantics.byLabel(label));
      await tester.pumpAndSettle();
      expect(auto.running, isFalse);
      _expectAction(label, toggled: false);
      expect(tester.widget<TextButton>(menu), same(chapters));
      expect(ends, 0);
      expect(tester.takeException(), isNull);
    },
  );
}
