import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/app.dart';
import 'package:nextreader/design/navigation.dart';
import 'package:nextreader/features/security/domain/app_lock.dart';
import 'package:nextreader/features/security/security_controller.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../security/session_case.dart' show TestVault, TestVerifier;

ReaderTab _selected(WidgetTester tester) =>
    tester.widget<ReaderNavigation>(find.byType(ReaderNavigation)).selected;

Future<void> _select(WidgetTester tester, ReaderTab tab) async {
  await tester.tap(
    find.descendant(
      of: find.byType(ReaderNavigation),
      matching: find.byIcon(tab.icon),
    ),
  );
  await tester.pumpAndSettle();
  expect(_selected(tester), tab);
}

Future<void> _back(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('Back returns every other home tab to Library on a phone', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(NextReader(library: PreviewLibrary()));
    await tester.pumpAndSettle();

    for (final tab in ReaderTab.values.where((t) => t != ReaderTab.library)) {
      await _select(tester, tab);
      await _back(tester);
      expect(_selected(tester), ReaderTab.library, reason: tab.name);
    }

    final root = Navigator.of(tester.element(find.byType(ReaderNavigation)));
    expect(await root.maybePop(), isFalse);
  });

  testWidgets('RTL rail returns to Library by identity', (tester) async {
    tester.view.physicalSize = const Size(1024, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({'languageTag': 'fa'});
    addTearDown(() => SharedPreferences.setMockInitialValues({}));
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      NextReader(library: PreviewLibrary(), preferences: prefs),
    );
    await tester.pumpAndSettle();
    final rail = find.byType(ReaderNavigation);
    expect(tester.widget<ReaderNavigation>(rail).rail, isTrue);
    expect(Directionality.of(tester.element(rail)), TextDirection.rtl);
    await _select(tester, ReaderTab.more);
    await _back(tester);
    expect(_selected(tester), ReaderTab.library);
  });

  testWidgets('Back closes a reader or confirmation before changing tabs', (
    tester,
  ) async {
    final library = PreviewLibrary(empty: true);
    await library.importBook();
    await tester.pumpWidget(NextReader(library: library));
    await tester.pumpAndSettle();
    await _select(tester, ReaderTab.updates);
    await tester.tap(find.text('Chapter 2').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('By morning'), findsOneWidget);
    await _back(tester);
    expect(_selected(tester), ReaderTab.updates);

    await _select(tester, ReaderTab.history);
    await tester.tap(find.byIcon(Icons.delete_outline_rounded));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    await _back(tester);
    expect(find.byType(AlertDialog), findsNothing);
    expect(_selected(tester), ReaderTab.history);
    expect(find.text('Chapter 2'), findsOneWidget);
    await _back(tester);
    expect(_selected(tester), ReaderTab.library);
  });

  testWidgets('Library still consumes Back for selection and search', (
    tester,
  ) async {
    await tester.pumpWidget(NextReader(library: PreviewLibrary()));
    await tester.pumpAndSettle();
    final bar = find.byType(ReaderNavigation);
    final labels = tester.element(bar).l10n;
    await tester.longPress(find.text('An Atlas of Rain'));
    await tester.pumpAndSettle();
    expect(bar, findsNothing);
    await _back(tester);
    expect(_selected(tester), ReaderTab.library);
    await tester.tap(find.byTooltip(labels.shelfSearch));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    await _back(tester);
    expect(find.byType(TextField), findsNothing);
    expect(_selected(tester), ReaderTab.library);
    expect(await Navigator.of(tester.element(bar)).maybePop(), isFalse);
  });

  testWidgets('Back while locked leaves the covered tab unchanged', (
    tester,
  ) async {
    final session = AppLock(TestVault(), TestVerifier());
    final controller = SecurityController(
      session,
      protect: (_) async => true,
      authenticate: (_) async => true,
      supportsDevice: () async => true,
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      NextReader(library: PreviewLibrary(), security: controller),
    );
    await tester.pumpAndSettle();
    const pin = '1234';
    await controller.run(() => session.setSecret(SecretKind.pin, pin));
    await tester.pumpAndSettle();
    await _select(tester, ReaderTab.more);
    controller.lockNow();
    await tester.pumpAndSettle();
    await _back(tester);
    expect(controller.sealed, isTrue);
    expect(find.byType(ReaderNavigation), findsNothing);
    expect(await controller.run(() => session.unlock(pin)), isTrue);
    await tester.pumpAndSettle();
    expect(_selected(tester), ReaderTab.more);
  });
}
