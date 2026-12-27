import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/features/reader/presentation/auto_scroll.dart';
import 'package:nextreader/features/reader/presentation/reader_navigation.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/settings.dart';

import '../l10n/feature_locale.dart';

void main() {
  for (final language in ['en', 'ar']) {
    for (final scale in [1.0, 2.0]) {
      testWidgets(
        'compact desktop reader keeps 48 dp targets in $language at $scale',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = const Size(320, 640);
          addTearDown(tester.view.reset);
          final settings = ReadingPreferences(null);
          final scroll = ScrollController();
          final progress = ValueNotifier(.25);
          final auto = ReaderAutoScroll(scroll, settings, () {});
          addTearDown(settings.dispose);
          addTearDown(scroll.dispose);
          addTearDown(progress.dispose);
          addTearDown(auto.dispose);
          final taps = <String>[];
          final theme =
              ReaderDesign.theme(
                Palette.system,
                Brightness.dark,
                locale: Locale(language),
              ).copyWith(
                platform: TargetPlatform.windows,
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              );
          await tester.pumpWidget(
            localizedFeature(
              Theme(
                data: theme,
                child: Scaffold(
                  bottomNavigationBar: ReaderNavigationBar(
                    index: 1,
                    count: 12,
                    chapterTitle: 'North 02',
                    progress: progress,
                    seek: (_) {},
                    jumpToChapter: (_) {},
                    previous: () => taps.add('previous'),
                    next: () => taps.add('next'),
                    chapters: () => taps.add('chapters'),
                    onListen: () => taps.add('listen'),
                    autoScroll: auto,
                    onSettings: () => taps.add('settings'),
                  ),
                ),
              ),
              language: language,
              scale: scale,
            ),
          );
          // Non-English catalogs finish loading after the first frame.
          await tester.pumpAndSettle();
          final toolbar = find.byType(ReaderNavigationBar);
          expect(toolbar, findsOneWidget);
          final context = tester.element(toolbar);
          final s = context.l10n;
          expect(s.locale.languageCode, language);
          expect(
            Directionality.of(context),
            language == 'ar' ? TextDirection.rtl : TextDirection.ltr,
          );
          expect(MediaQuery.textScalerOf(context).scale(12), 12 * scale);
          for (final size in const [Size(320, 640), Size(640, 320)]) {
            tester.view.physicalSize = size;
            await tester.pumpAndSettle();
            final rects = <Rect>[];
            taps.clear();
            for (final (label, button) in [
              (
                s.previousChapter,
                find.widgetWithIcon(IconButton, Icons.arrow_back_rounded),
              ),
              (
                s.nextChapter,
                find.widgetWithIcon(IconButton, Icons.arrow_forward_rounded),
              ),
              (s.chapters, find.byKey(const Key('reader-chapters'))),
              (
                s.bookListen,
                find.widgetWithIcon(TextButton, Icons.headphones_rounded),
              ),
              (
                s.bookPreferences,
                find.widgetWithIcon(TextButton, Icons.tune_rounded),
              ),
              (
                s.autoScroll,
                find.widgetWithIcon(TextButton, Icons.speed_rounded),
              ),
            ]) {
              expect(button, findsOneWidget, reason: label);
              final control = tester.widget<Widget>(button);
              if (control is IconButton) {
                expect(control.tooltip, label);
                expect(find.byTooltip(label), findsOneWidget, reason: label);
              } else {
                // Shortcuts supply their own accessible name. Flutter's
                // byTooltip cannot see a material_ui Tooltip when its
                // RawTooltip deliberately omits the duplicate semantics.
                final tooltip = find.byWidgetPredicate(
                  (widget) => widget is Tooltip && widget.message == label,
                );
                expect(tooltip, findsOneWidget, reason: label);
                expect(
                  find.ancestor(of: button, matching: tooltip),
                  findsOneWidget,
                  reason: label,
                );
                expect(tester.getSemantics(button).label, label);
              }
              final rect = tester.getRect(button);
              expect(
                rect.size.shortestSide,
                greaterThanOrEqualTo(48),
                reason: label,
              );
              expect(rect.intersect(Offset.zero & size), rect, reason: label);
              expect(rects.any(rect.overlaps), isFalse, reason: label);
              rects.add(rect);
              // The chapter slider also says "Chapters". Inspect the button.
              expect(
                tester.getSemantics(button).rect.size.shortestSide,
                greaterThanOrEqualTo(48),
                reason: label,
              );
              if (label == s.autoScroll) continue; // No scroll extent here.
              expect(button.hitTestable(), findsOneWidget, reason: label);
              await tester.tap(button);
              await tester.pumpAndSettle();
            }
            expect(rects[0].center.dx > rects[1].center.dx, language == 'ar');
            expect(taps, [
              'previous',
              'next',
              'chapters',
              'listen',
              'settings',
            ]);
            expect(tester.takeException(), isNull);
          }
        },
      );
    }
  }
}
