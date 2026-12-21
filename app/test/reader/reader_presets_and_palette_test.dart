import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/app.dart';
import 'package:nextreader/design/command_palette.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/features/library/presentation/book_page.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/features/reader/presentation/preferences_sheet.dart';
import 'package:nextreader/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets(
    'PreferencesSheet renders 4 IReader tabs, applies E-Ink preset, toggles Bilingual Mode, and searches Fonts',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = await SharedPreferences.getInstance();
      final settings = ReadingPreferences(store);

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          home: Scaffold(body: PreferencesSheet(settings: settings)),
        ),
      );
      await tester.pumpAndSettle();

      // Reader tab shows horizontal Reading Presets including E-Ink.
      expect(find.text('Reading Presets'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.byKey(const Key('reader-preset-eInk')),
        200,
        scrollable: find.byType(Scrollable).at(1),
      );
      await tester.tap(find.byKey(const Key('reader-preset-eInk')));
      await tester.pumpAndSettle();

      expect(settings.palette, Palette.ink);
      // E-Ink constrains actual motion without changing the saved choice.
      expect(settings.readerOptions.reducedMotion, isFalse);
      expect(settings.size, 21);

      // General tab toggles Bilingual Mode.
      await tester.tap(find.text('General'));
      await tester.pumpAndSettle();
      expect(find.text('Bilingual Mode'), findsOneWidget);
      await tester.tap(find.text('Bilingual Mode'));
      await tester.pumpAndSettle();
      expect(settings.bilingualMode, isTrue);

      // Colors tab exposes paper swatches and Warm Gold theme.
      await tester.tap(find.text('Colors'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('reader-paper-0')), findsOneWidget);
      final gold = find.text('Warm Gold');
      await tester.scrollUntilVisible(
        gold,
        160,
        scrollable: find
            .byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
            )
            .first,
      );
      await tester.pumpAndSettle();
      expect(gold.hitTestable(), findsOneWidget);

      // Fonts tab filters and selects Roboto.
      await tester.tap(find.text('Fonts'));
      await tester.pumpAndSettle();
      expect(find.text('Popular Fonts'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'Rob');
      await tester.pumpAndSettle();
      expect(find.text('Roboto'), findsOneWidget);
      expect(find.text('Lora'), findsNothing);
      await tester.tap(find.text('Roboto'));
      await tester.pumpAndSettle();
      expect(settings.serif, isFalse);
    },
  );

  testWidgets(
    'CommandPaletteDialog filters actions and runs selected command',
    (tester) async {
      var ran = '';
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => FilledButton(
                onPressed: () => showCommandPalette(
                  context,
                  actions: [
                    CommandAction(
                      title: 'Audio Studio',
                      subtitle: 'Piper and Kokoro TTS',
                      icon: Icons.graphic_eq_rounded,
                      onSelected: () => ran = 'audio',
                    ),
                    CommandAction(
                      title: 'Storage & cleanup',
                      icon: Icons.cleaning_services_outlined,
                      onSelected: () => ran = 'storage',
                    ),
                  ],
                ),
                child: const Text('Open palette'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open palette'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Kokoro');
      await tester.pumpAndSettle();

      expect(find.text('Audio Studio'), findsOneWidget);
      expect(find.text('Storage & cleanup'), findsNothing);
      await tester.tap(find.text('Audio Studio'));
      await tester.pumpAndSettle();
      expect(ran, 'audio');
    },
  );

  testWidgets(
    'commands work while book search is pending and stale pages never replace new results',
    (tester) async {
      final requests = <String>[];
      final first = Completer<CommandPage>();
      var selected = '';
      CommandAction command(String title) => CommandAction(
        title: title,
        icon: Icons.menu_book,
        onSelected: () => selected = title,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showCommandPalette(
                  context,
                  actions: [command('Settings')],
                  search: (term) async {
                    requests.add(term);
                    return term.isEmpty
                        ? await first.future
                        : CommandPage([command('Atlas'), command('Atlas II')]);
                  },
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pump();
      expect(find.text('Settings'), findsOneWidget);
      expect(requests, isEmpty);
      await tester.pump(const Duration(milliseconds: 300));
      expect(requests, ['']);
      final input = find.byType(TextField);
      await tester.enterText(input, 'Atl');
      await tester.pump(const Duration(milliseconds: 80));
      await tester.enterText(input, 'Atlas');
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      first.complete(CommandPage([command('Stale')]));
      await tester.pumpAndSettle();
      expect(requests, ['', 'Atlas']);
      expect(find.text('Stale'), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.go);
      await tester.pumpAndSettle();
      expect(selected, 'Atlas II');
    },
  );

  testWidgets(
    'book commands load another page at the tail and dismiss on session change',
    (tester) async {
      final allowed = ValueNotifier(true);
      addTearDown(allowed.dispose);
      final page = Completer<CommandPage>();
      var loads = 0;
      CommandAction command(int index) => CommandAction(
        title: 'Book $index',
        icon: Icons.menu_book,
        onSelected: () => fail('Expired selection'),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showCommandPalette(
                  context,
                  actions: const [],
                  policy: allowed,
                  active: () => allowed.value,
                  search: (_) async => CommandPage(
                    List.generate(32, command),
                    next: () {
                      loads++;
                      return page.future;
                    },
                  ),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(find.text('Book 0'), findsOneWidget);
      expect(loads, 0);
      final list = tester.widget<ListView>(find.byType(ListView));
      list.controller!.jumpTo(list.controller!.position.maxScrollExtent);
      await tester.pump();
      await tester.pump();
      expect(loads, 1);
      allowed.value = false;
      await tester.pumpAndSettle();
      page.complete(CommandPage([command(32)]));
      await tester.pumpAndSettle();
      expect(find.byType(CommandPaletteDialog), findsNothing);
      expect(find.text('Book 32'), findsNothing);
    },
  );

  testWidgets(
    'Ctrl+K inside NextReader opens palette and jumps directly to a book',
    (tester) async {
      await tester.pumpWidget(NextReader(library: PreviewLibrary()));
      await tester.pumpAndSettle();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      expect(find.byType(CommandPaletteDialog), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'Atlas');
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();

      await tester.tap(
        find.descendant(
          of: find.byType(CommandPaletteDialog),
          matching: find.text('An Atlas of Rain'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(BookPage), findsOneWidget);
    },
  );
}
