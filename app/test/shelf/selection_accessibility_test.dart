import 'dart:ui' show SemanticsAction;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/app.dart';
import 'package:nextreader/design/command_palette.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/library/presentation/book_tile.dart';
import 'package:nextreader/features/library/presentation/chapter_actions/chapter_bar.dart';
import 'package:nextreader/features/library/presentation/shelf_actions.dart';
import 'package:nextreader/features/library/presentation/shelf_tile.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/settings.dart';

Future<void> _select(WidgetTester tester, {bool repeat = false}) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
  if (repeat) await tester.sendKeyRepeatEvent(LogicalKeyboardKey.space);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  await tester.pumpAndSettle();
}

Future<void> _tabTo(WidgetTester tester, Finder label) async {
  for (var i = 0; i < 32; i++) {
    if (Focus.of(tester.element(label)).hasPrimaryFocus) return;
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
  }
  fail('Could not reach the row with Tab');
}

void main() {
  testWidgets('Tab and Shift+Space enter real shelf and chapter selection', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1080, 1150));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final library = PreviewLibrary(empty: true);
    for (final title in ['Alba', 'Brisa']) {
      await library.saveBook(title, 'Autor', [
        (title: 'Norte', text: 'Estrellas'),
        (title: 'Sur', text: 'Montañas'),
      ]);
    }
    await tester.pumpWidget(NextReader(library: library));
    await tester.pumpAndSettle();
    final book = find.text('Brisa');
    await _tabTo(tester, book);
    await _select(tester);
    expect(find.byType(ShelfActionBar), findsOneWidget);
    final selected = tester
        .widgetList<ShelfTile>(find.byType(ShelfTile))
        .where((tile) => tile.selected);
    expect(selected.single.book.title, 'Brisa');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(ShelfActionBar), findsNothing);
    await _tabTo(tester, book);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    final chapter = find.descendant(
      of: find.byType(ChapterRow),
      matching: find.text('Sur'),
    );
    await tester.ensureVisible(chapter);
    await tester.pumpAndSettle();
    await _tabTo(tester, chapter);
    await _select(tester);
    final actions = tester.widget<ChapterActionBar>(
      find.byType(ChapterActionBar),
    );
    expect(actions.selected, {1});
    expect(tester.takeException(), isNull);
  });

  testWidgets('selection excludes editable fields, resume and remote saves', (
    tester,
  ) async {
    final events = <String>[];
    final library = PreviewLibrary(empty: true);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              const TextField(),
              ShelfTile(
                book: const Book(id: 1, title: 'Local', author: 'A', count: 2),
                library: library,
                layout: ShelfLayout.list,
                open: () => events.add('open'),
                resume: () => events.add('resume'),
                onLongPress: () => events.add('select'),
              ),
              BookTile(
                title: 'Remote',
                author: 'B',
                layout: ShelfLayout.list,
                cover: const SizedBox.shrink(),
                onTap: () => events.add('details'),
                onLongPress: () => events.add('save'),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byType(TextField));
    await _select(tester);
    final editing = tester.widget<EditableText>(find.byType(EditableText));
    expect(editing.focusNode.hasPrimaryFocus, isTrue);
    await tester.enterText(find.byType(TextField), 'two words');
    expect(find.text('two words'), findsOneWidget);
    await _tabTo(tester, find.byIcon(Icons.import_contacts_rounded));
    await _select(tester);
    expect(events, isEmpty);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(events, ['resume']);
    await _tabTo(tester, find.text('Remote'));
    await _select(tester);
    expect(events, ['resume']);
    await _tabTo(tester, find.text('Local'));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await _select(tester);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(events, ['resume']);
    await _select(tester, repeat: true);
    expect(events, ['resume', 'select']);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(events, ['resume', 'select', 'open']);
    await tester.longPress(find.text('Remote'));
    await tester.pumpAndSettle();
    expect(events.last, 'save');
  });

  testWidgets('a scaled RTL chapter keeps selection separate from transfer', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 680));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var changes = 0;
    var opens = 0;
    var transfers = 0;
    var enabled = true;
    const title = 'الشتاء';
    late StateSetter update;
    await tester.pumpWidget(
      MaterialApp(
        theme: ReaderDesign.theme(Palette.ink, Brightness.light),
        locale: const Locale('ar'),
        supportedLocales: AppStrings.supportedLocales,
        localizationsDelegates: AppStrings.delegates,
        home: Scaffold(
          body: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 680),
              disableAnimations: true,
              textScaler: TextScaler.linear(2),
            ),
            child: StatefulBuilder(
              builder: (context, setState) {
                update = setState;
                void toggle() => setState(() => changes++);
                return ChapterRow(
                  index: 0,
                  info: (
                    title: title,
                    bookmarked: false,
                    available: false,
                    wasRead: false,
                    addedAt: 0,
                    uploadedAtMs: null,
                  ),
                  mapped: true,
                  current: false,
                  selecting: changes.isOdd,
                  selected: changes.isOdd,
                  numbersOnly: false,
                  open: () => opens++,
                  select: enabled ? toggle : null,
                  transfer: () => transfers++,
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final chapter = find.text(title);
    expect(Directionality.of(tester.element(chapter)), TextDirection.rtl);
    await _tabTo(tester, find.byIcon(Icons.download_outlined));
    await _select(tester);
    expect((changes, opens, transfers), (0, 0, 0));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect((changes, opens, transfers), (0, 0, 1));
    await _tabTo(tester, chapter);
    await _select(tester, repeat: true);
    expect((changes, opens, transfers), (1, 0, 1));
    final node = find.semantics.byAction(SemanticsAction.longPress);
    expect(
      node.evaluate().single,
      isSemantics(
        isSelected: true,
        hasLongPressAction: true,
        onLongPressHint: 'إلغاء تحديد العنصر',
      ),
    );
    tester.semantics.longPress(node);
    await tester.pumpAndSettle();
    expect(changes, 2);
    expect(
      node.evaluate().single,
      isSemantics(hasLongPressAction: true, onLongPressHint: 'تحديد العنصر'),
    );
    update(() => enabled = false);
    await tester.pumpAndSettle();
    await _tabTo(tester, chapter);
    await _select(tester);
    expect((changes, opens, transfers), (2, 0, 1));
    expect(node.evaluate(), isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Spanish keyboard help includes the selection gesture', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 680));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('es'),
        supportedLocales: AppStrings.supportedLocales,
        localizationsDelegates: AppStrings.delegates,
        home: Scaffold(
          body: Builder(
            builder: (context) => IconButton(
              onPressed: () => showKeyboardShortcutsDialog(context),
              icon: const Icon(Icons.keyboard),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.keyboard));
    await tester.pumpAndSettle();
    expect(find.text('Mayús + Espacio'), findsOneWidget);
    expect(
      find.text('Seleccionar o deseleccionar el libro o capítulo con el foco'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
