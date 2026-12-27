import 'dart:ui' show SemanticsAction;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart' show ReadingScope;
import 'package:nextreader/features/reader/domain/reader_options.dart';
import 'package:nextreader/features/reader/presentation/paged_chapter.dart';
import 'package:nextreader/features/reader/presentation/reader_navigation.dart';
import 'package:nextreader/features/reader/presentation/reader_page.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/settings.dart';

import '../l10n/feature_locale.dart';

const _restore = 'Mostrar controles de lectura para El faro';

Future<ValueNotifier<bool>> _read(WidgetTester tester, ReadingMode mode) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await tester.binding.setSurfaceSize(const Size(390, 780));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final library = PreviewLibrary(empty: true);
  final book = await library.saveBook('Mar', 'Demo', [
    (title: 'El faro', text: 'Luz del puerto.\n' * 180),
    (title: 'El barco', text: 'Fin.'),
  ]);
  final settings = ReadingPreferences(null);
  final accessible = ValueNotifier(false);
  addTearDown(settings.dispose);
  addTearDown(accessible.dispose);
  await settings.saveReaderOptions(
    ReaderOptions(mode: mode, transitions: false),
  );
  final chapters = await library.contents(book.id);
  await tester.pumpWidget(
    ReadingScope(
      preferences: settings,
      child: localizedFeature(
        ValueListenableBuilder<bool>(
          valueListenable: accessible,
          builder: (context, value, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(accessibleNavigation: value),
            child: child!,
          ),
          child: ReaderPage(
            book: book,
            library: library,
            chapters: chapters,
            settings: settings,
            start: 0,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tapVisible(tester, find.byTooltip('Marcar capítulo'));
  expect(find.byTooltip('Quitar marcador'), findsOneWidget);
  expect(find.semantics.byLabel(_restore).evaluate(), isEmpty);
  return accessible;
}

Future<void> _hide(WidgetTester tester, Finder surface) async {
  await tester.tapAt(tester.getCenter(surface));
  await tester.pumpAndSettle();
  expect(find.byType(ReaderNavigationBar), findsNothing);
}

Future<void> _restoreControls(WidgetTester tester) async {
  final heading = find.semantics.byLabel(_restore);
  // The heading stays in the bar's normal slot. It must not turn the whole
  // reading viewport into a button that contains the scrollable prose.
  expect(
    heading.evaluate().single.rect.height,
    lessThan(tester.getSize(find.byType(ReaderPage)).height / 2),
  );
  expect(
    heading.evaluate().single,
    isSemantics(
      isHeader: true,
      isButton: true,
      isHidden: false,
      hasTapAction: true,
    ),
  );
  // The completion card repeats the title below the current viewport.
  // Only the restore action may expose it to accessibility at this position.
  expect(
    find.semantics.byLabel('El faro').evaluate(),
    everyElement(isSemantics(isHidden: true)),
  );
  tester.semantics.tap(heading);
  await tester.pumpAndSettle();
  expect(find.semantics.byLabel(_restore).evaluate(), isEmpty);
  expect(find.byType(ReaderNavigationBar), findsOneWidget);
  expect(find.byTooltip('Quitar marcador'), findsOneWidget);
}

void main() {
  testWidgets(
    'Enabling accessible navigation mid-chapter leaves controls reachable',
    (tester) async {
      final accessible = await _read(tester, ReadingMode.continuous);
      final scroll = find.byKey(const Key('reader-scroll'));
      final controller = tester
          .widget<SingleChildScrollView>(scroll)
          .controller!;
      await _hide(tester, scroll);
      final offset = controller.position.viewportDimension * 3.5;
      controller.jumpTo(offset);
      await tester.pumpAndSettle();
      expect(
        tester
            .getBottomLeft(
              find.descendant(of: scroll, matching: find.text('El faro')).first,
            )
            .dy,
        lessThan(0),
      );
      accessible.value = true;
      await tester.pumpAndSettle();
      expect(
        find.semantics.byAction(SemanticsAction.scrollUp).evaluate(),
        isNotEmpty,
      );
      expect(
        find.semantics.byAction(SemanticsAction.scrollDown).evaluate(),
        isNotEmpty,
      );
      await _restoreControls(tester);
      expect(controller.offset, closeTo(offset, .01));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Restoring the dock from the spoken heading keeps the active page',
    (tester) async {
      final accessible = await _read(tester, ReadingMode.paged);
      void expectCounter({required bool docked}) {
        final counter = find.byKey(const Key('reader-position'));
        expect(counter, findsOneWidget);
        expect(
          find.descendant(of: find.byType(ReaderTopBar), matching: counter),
          docked ? findsOneWidget : findsNothing,
        );
        final label = tester.widget<Text>(counter).semanticsLabel!;
        expect(find.semantics.byLabel(label).evaluate(), hasLength(1));
      }

      expectCounter(docked: true);
      accessible.value = true;
      await tester.pumpAndSettle();
      final pages = tester.widget<PageView>(find.byType(PageView)).controller!;
      pages.jumpToPage(2);
      await tester.pumpAndSettle();
      final chapter = find.byType(PagedChapter);
      final viewport = tester.getRect(chapter);
      await _hide(tester, chapter);
      expectCounter(docked: false);
      expect(tester.getRect(chapter), viewport);
      expect(
        tester.widget<PageView>(find.byType(PageView)).controller,
        same(pages),
      );
      expect(pages.page, 2);
      final label = tester
          .widget<Text>(find.byKey(const Key('reader-position')))
          .semanticsLabel!;
      final action = find.semantics.byLabel(label).evaluate().single;
      expect(action, isSemantics(isButton: true, hasTapAction: true));
      expect(action.rect.width, greaterThanOrEqualTo(kMinInteractiveDimension));
      expect(
        action.rect.height,
        greaterThanOrEqualTo(kMinInteractiveDimension),
      );

      // Tap below the digits, within the counter's target. The surrounding
      // tap zone must neither turn the page nor restore the dock.
      final button = find
          .ancestor(
            of: find.byKey(const Key('reader-position')),
            matching: find.byType(InkWell),
          )
          .first;
      await tester.tapAt(tester.getBottomRight(button) - const Offset(4, 4));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('reader-text-jump-input')), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('reader-text-jump-input')), findsNothing);
      expect(find.byType(ReaderNavigationBar), findsNothing);
      expect(tester.getRect(chapter), viewport);
      expect(pages.page, 2);
      await _restoreControls(tester);
      expectCounter(docked: true);
      expect(tester.getRect(chapter), viewport);
      expect(
        tester.widget<PageView>(find.byType(PageView)).controller,
        same(pages),
      );
      expect(pages.page, 2);
      final settings = tester
          .widget<ReaderPage>(find.byType(ReaderPage))
          .settings;
      await settings.update(showPageNumber: false);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('reader-position')), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
}
