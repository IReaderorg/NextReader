import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/theme.dart';
import 'package:omnira/features/library/presentation/book_header.dart';
import 'package:omnira/l10n/app_strings.dart';

import '../l10n/feature_locale.dart';

BookHeader _header(String title, {bool saved = false}) => BookHeader(
  inLibrary: saved,
  title: title,
  author: 'قسم',
  source: 'Local',
  chapters: 12,
  read: 3,
  cover: (width) => SizedBox(width: width, height: width * 1.5),
);

Future<void> _reach(WidgetTester tester, Finder label) async {
  for (var n = 0; n < 12; n++) {
    if (Focus.maybeOf(tester.element(label))?.hasPrimaryFocus == true) return;
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
  }
  fail('Tab did not reach the book detail control');
}

SelectableText _dialogText(WidgetTester tester, String text) =>
    tester.widget<SelectableText>(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byWidgetPredicate(
          (w) => w is SelectableText && w.data == text,
        ),
      ),
    );

List<String> _clipboard({bool reject = false}) {
  final texts = <String>[];
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.setData') {
      texts.add((call.arguments as Map<Object?, Object?>)['text'] as String);
      if (reject) {
        throw PlatformException(code: 'clipboard', message: 'private-fixture');
      }
    }
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
  return texts;
}

void main() {
  testWidgets('saved and online artwork share one accessible cover action', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const title = 'جبل الشمال 2026';
    for (final saved in [false, true]) {
      await tester.pumpWidget(
        localizedFeature(
          Scaffold(
            body: SingleChildScrollView(
              child: BookHeader(
                title: title,
                author: 'Author',
                source: 'Source',
                inLibrary: saved,
                chapters: 12,
                read: 3,
                showBackdrop: true,
                cover: (width) => SizedBox(
                  width: width,
                  height: width * 1.5,
                  child: const ColoredBox(color: Colors.teal),
                ),
              ),
            ),
          ),
          language: 'ar',
          scale: 2,
        ),
      );
      await tester.pumpAndSettle();
      final backdrop = find.byType(ImageFiltered);
      expect(
        find.descendant(of: backdrop, matching: find.byType(ColoredBox)),
        findsOneWidget,
      );
      final labels = tester.element(find.text(title)).l10n;
      final preview = find.semantics.byLabel(labels.bookCover);
      expect(preview.evaluate().single, isSemantics(hasTapAction: true));
      tester.semantics.tap(preview);
      await tester.pumpAndSettle();
      expect(find.byType(InteractiveViewer), findsOneWidget);
      await tester.tap(find.byTooltip(labels.close));
      await tester.pumpAndSettle();
      await tester.tap(find.text(title));
      await tester.pumpAndSettle();
      expect(_dialogText(tester, title).data, title);
      await tapVisible(tester, find.text(labels.close));
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('saved book actions wrap and keep separate targets in Arabic', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 760);
    addTearDown(tester.view.reset);
    final actions = <String>[];
    await tester.pumpWidget(
      localizedFeature(
        Scaffold(
          body: SingleChildScrollView(
            padding: Space.gutter,
            child: BookHeader(
              inLibrary: true,
              title: 'ليل',
              author: 'Ada',
              chapters: 12,
              read: 3,
              onOrganize: () => actions.add('organize'),
              onTrack: () => actions.add('track'),
              cover: (width) => SizedBox(width: width, height: width * 1.5),
            ),
          ),
        ),
        language: 'ar',
        scale: 2,
      ),
    );
    await tester.pumpAndSettle();
    final s = tester.element(find.byType(BookHeader)).l10n;
    final organize = find.byTooltip(s.categoryRuleOrganize);
    final tracking = find.byTooltip(s.tracking);
    expect(tester.getSize(organize).height, greaterThanOrEqualTo(Space.target));
    expect(tester.getSize(tracking).height, greaterThanOrEqualTo(Space.target));
    expect(
      tester.getRect(organize).overlaps(tester.getRect(tracking)),
      isFalse,
    );
    await tapVisible(tester, find.text(s.inLibrary));
    await tapVisible(tester, find.text(s.notTracked));
    expect(actions, ['organize', 'track']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the title opens by keyboard and copies only on request', (
    tester,
  ) async {
    final copied = _clipboard();
    const title = 'حديقة 12 — North';
    await tester.pumpWidget(localizedFeature(Scaffold(body: _header(title))));
    await tester.pumpAndSettle();
    final text = find.text(title);
    await _reach(tester, text);
    final strings = tester.element(text).l10n;
    expect(tester.widget<Text>(text).textDirection, TextDirection.rtl);
    final node = find.semantics
        .byLabel(RegExp(RegExp.escape(title)))
        .evaluate()
        .single;
    expect(
      node,
      isSemantics(
        isHeader: true,
        isButton: true,
        isFocused: true,
        hasTapAction: true,
        hasLongPressAction: true,
        onTapHint: 'Mostrar el título completo',
        onLongPressHint: strings.bookCopyTitle,
      ),
    );
    expect(node.rect.height, greaterThanOrEqualTo(Space.target));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    final value = _dialogText(tester, title);
    expect(value.data, title);
    expect(value.textDirection, TextDirection.rtl);
    expect(copied, isEmpty);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(copied, isEmpty);
    await _reach(tester, text);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    await tapVisible(tester, find.text(strings.bookCopyTitle));
    expect(copied, [title]);
    await tapVisible(tester, find.text(strings.close));
    expect(find.byType(AlertDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('long mixed titles scroll at 200% in RTL and preserve gestures', (
    tester,
  ) async {
    final copied = _clipboard(reject: true);
    await tester.binding.setSurfaceSize(const Size(320, 680));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final title = 'North, 12 — صباح ' * 45;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppStrings.delegates,
        supportedLocales: AppStrings.supportedLocales,
        theme: ReaderDesign.theme(Palette.ink, Brightness.light),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: const TextScaler.linear(2),
            disableAnimations: true,
          ),
          child: child!,
        ),
        home: Scaffold(
          body: SingleChildScrollView(child: _header(title, saved: true)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final heading = find.text(title);
    final context = tester.element(heading);
    final strings = context.l10n;
    expect(Directionality.of(context), TextDirection.rtl);
    expect(tester.widget<Text>(heading).maxLines, 4);
    expect(tester.widget<Text>(heading).textDirection, TextDirection.ltr);
    await tester.longPress(heading);
    await tester.pumpAndSettle();
    expect(copied, [title]);
    expect(find.text(strings.copyFailed), findsOneWidget);
    expect(find.textContaining('private-fixture'), findsNothing);
    expect(find.byType(AlertDialog), findsNothing);
    await tester.tap(heading);
    await tester.pumpAndSettle();
    expect(copied, [title]);
    final dialog = tester.widget<AlertDialog>(find.byType(AlertDialog));
    expect(dialog.scrollable, isTrue);
    final selectable = _dialogText(tester, title);
    expect(selectable.data, title);
    expect(selectable.textDirection, TextDirection.ltr);
    expect(_dialogText(tester, 'قسم').textDirection, TextDirection.rtl);
    expect(_dialogText(tester, 'Local').textDirection, TextDirection.ltr);
    final scroll = find
        .descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(Scrollable),
        )
        .first;
    final position = tester.state<ScrollableState>(scroll).position;
    expect(position.maxScrollExtent, greaterThan(0));
    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();
    await tapVisible(tester, find.text(strings.close));
    expect(find.byType(AlertDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('category count announces its action and expands independently', (
    tester,
  ) async {
    var managed = 0;
    await tester.pumpWidget(
      localizedFeature(
        Scaffold(
          body: BookTagChips(
            title: 'Rutas',
            isCategoryList: true,
            tags: const ['Mar', 'Bosque', 'Sol', 'Norte', 'Sur'],
            onManage: () => managed++,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final count = find.text('+2');
    expect(count, findsOneWidget);
    expect(find.text('Norte'), findsNothing);
    final more = find.semantics.byLabel('Mostrar 2 categorías más');
    await _reach(tester, count);
    expect(
      more.evaluate().single,
      isSemantics(isButton: true, isFocused: true, hasTapAction: true),
    );
    final target = more.evaluate().single.rect;
    expect(target.width, greaterThanOrEqualTo(Space.target));
    expect(target.height, greaterThanOrEqualTo(Space.target));
    expect(find.semantics.byLabel('+2').evaluate(), isEmpty);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(more.evaluate(), isEmpty);
    expect(find.text('Norte'), findsOneWidget);
    expect(find.text('Sur'), findsOneWidget);
    expect(managed, 0);
    await tester.tap(find.text('Sur'));
    await tester.pumpAndSettle();
    expect(managed, 1);
    await tapVisible(tester, find.text('Mostrar menos'));
    expect(find.text('Sur'), findsNothing);
    expect(more.evaluate(), hasLength(1));
    expect(managed, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('genre overflow announces the genre count', (tester) async {
    await tester.pumpWidget(
      localizedFeature(
        const Scaffold(
          body: BookTagChips(
            title: 'Géneros',
            tags: ['Mar', 'Bosque', 'Sol', 'Norte'],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final more = find.semantics.byLabel('Mostrar 1 género más');
    expect(more.evaluate().single, isSemantics(hasTapAction: true));
    tester.semantics.tap(more);
    await tester.pumpAndSettle();
    expect(find.text('Norte'), findsOneWidget);
  });

  testWidgets('RTL category overflow stays accessible without edit access', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 680));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    Future<void> mount(int extra) async {
      await tester.pumpWidget(
        localizedFeature(
          Scaffold(
            body: SingleChildScrollView(
              child: BookTagChips(
                key: ValueKey(extra),
                title: 'فئات',
                isCategoryList: true,
                tags: [
                  'حديقة',
                  'بحر',
                  'Autumn 4',
                  if (extra > 0) 'صباح',
                  if (extra > 1) 'مساء',
                ],
              ),
            ),
          ),
          language: 'ar',
          scale: 2,
        ),
      );
      await tester.pumpAndSettle();
    }

    await mount(1);
    final one = find.semantics.byLabel('إظهار فئة إضافية');
    expect(one.evaluate().single, isSemantics(hasTapAction: true));
    expect(find.text('صباح'), findsNothing);
    tester.semantics.tap(one);
    await tester.pumpAndSettle();
    expect(find.text('صباح'), findsOneWidget);
    await mount(2);
    final two = find.semantics.byLabel('إظهار فئتين إضافيتين');
    final labels = tester.element(find.byType(BookTagChips)).l10n;
    final counter = find.text('+${labels.formatNumber(2)}');
    expect(tester.widget<Text>(counter).textDirection, TextDirection.ltr);
    expect(find.byTooltip(labels.bookManageCategories), findsNothing);
    tester.semantics.tap(two);
    await tester.pumpAndSettle();
    expect(find.text('مساء'), findsOneWidget);
    expect(two.evaluate(), isEmpty);
    await mount(0);
    expect(one.evaluate(), isEmpty);
    expect(two.evaluate(), isEmpty);
    expect(tester.takeException(), isNull);
  });
}
