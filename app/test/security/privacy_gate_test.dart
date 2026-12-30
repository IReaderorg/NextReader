import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/app.dart';
import 'package:omnira/design/chapter_body.dart' show ReadingScope;
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/preview.dart';
import 'package:omnira/features/library/domain/library.dart';
import 'package:omnira/features/library/domain/shelf/shelf_queries.dart';
import 'package:omnira/features/library/domain/shelf/shelf_view.dart';
import 'package:omnira/features/security/domain/app_lock.dart';
import 'package:omnira/features/security/security_controller.dart';
import 'package:omnira/features/security/presentation/privacy_gate.dart';
import 'package:omnira/features/preferences/presentation/preference_pages.dart';
import 'package:omnira/settings.dart';

import 'package:omnira/features/security/presentation/security_controls.dart';

import 'session_case.dart' show TestVerifier, TestVault;

final class _Library extends PreviewLibrary {
  int fullReads = 0;
  int shelfReads = 0;
  int get reads => fullReads + shelfReads;

  @override
  Future<ShelfSnapshot> queryShelf(
    ShelfView view, {
    String? search,
    int limit = 64,
  }) {
    shelfReads++;
    return super.queryShelf(view, search: search, limit: limit);
  }

  @override
  Future<List<Book>> books() async {
    fullReads++;
    return super.books();
  }
}

SecurityController _controller(
  TestVault store,
  List<bool> requests, {
  void Function(bool)? restrictAdult,
}) => SecurityController(
  AppLock(store, TestVerifier()),
  restrictAdult: restrictAdult,
  protect: (on) async {
    requests.add(on);
    return true;
  },
  authenticate: (_) async => true,
  supportsDevice: () async => true,
);

void main() {
  testWidgets('locking hides the active incognito banner until unlock', (
    tester,
  ) async {
    final store = TestVault();
    final setup = AppLock(store, TestVerifier());
    await setup.open();
    await setup.setSecret(SecretKind.pin, '7489');
    final controller = _controller(store, []);
    addTearDown(controller.dispose);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(Omnira(library: _Library(), security: controller));
    await tester.pumpAndSettle();
    final prefs = ReadingScope.maybeOf(
      tester.element(find.byType(PrivacyGate)),
    )!;
    final banner = find.byKey(const Key('incognito-banner'));
    await prefs.update(incognito: true);
    await tester.pumpAndSettle();
    expect(banner, findsNothing);
    await tester.enterText(find.byType(TextField), '7489');
    await tester.tap(find.text('Unlock'));
    await tester.pumpAndSettle();
    expect(banner, findsOneWidget);
    controller.lockNow();
    await tester.pumpAndSettle();
    expect(find.text('Unlock'), findsOneWidget);
    expect(banner, findsNothing);
    expect(prefs.incognito, isTrue);
  });

  testWidgets(
    'locked cold start keeps the shelf sealed at 320dp with large text and keyboard',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      tester.view.physicalSize = const Size(320, 720);
      addTearDown(tester.view.resetPhysicalSize);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      const keyboard = 280.0;
      tester.view.viewInsets = const FakeViewPadding(bottom: keyboard);
      addTearDown(tester.view.resetViewInsets);

      final store = TestVault();
      final setup = AppLock(store, TestVerifier());
      await setup.open();
      await setup.setSecret(SecretKind.pin, '7489');
      final library = _Library();
      final controller = _controller(store, []);
      addTearDown(controller.dispose);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(Omnira(library: library, security: controller));
      await tester.pumpAndSettle();
      expect(controller.sealed, isTrue);
      expect(library.reads, 0);
      expect(tester.takeException(), isNull);

      final field = find.byType(TextField);
      final context = tester.element(field);
      final wrongCode = context.l10n.safeLockWrong;
      expect(MediaQuery.sizeOf(context).width, 320);
      expect(MediaQuery.textScalerOf(context).scale(16), 32);
      expect(find.text(wrongCode), findsNothing);

      Future<void> submit(String pin) async {
        await tester.ensureVisible(field);
        await tester.enterText(field, pin);
        await tester.pump();
        expect(
          tester.widget<TextField>(field).textInputAction,
          TextInputAction.done,
        );
        expect(controller.sealed, isTrue);
        expect(library.reads, 0);
        await tester.testTextInput.receiveAction(TextInputAction.done);
      }

      await submit('1111');
      await tester.pumpAndSettle();
      expect(controller.sealed, isTrue);
      expect(library.reads, 0);
      final error = find.text(wrongCode);
      expect(error, findsOneWidget);
      await tester.ensureVisible(error);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(error).dy, greaterThanOrEqualTo(0));
      expect(
        tester.getBottomRight(error).dy,
        lessThanOrEqualTo(720 - keyboard),
      );
      expect(tester.takeException(), isNull);

      await submit('7489');
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      expect(controller.sealed, isFalse);
      expect(error, findsNothing);
      expect(library.shelfReads, 1);
      expect(library.fullReads, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a pending translation never flashes English or the shelf', (
    tester,
  ) async {
    tester.platformDispatcher.localesTestValue = const [Locale('es')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    final previous = AppStrings.testCatalogLoader;
    addTearDown(() => AppStrings.testCatalogLoader = previous);
    final catalog = Completer<String>();
    AppStrings.testCatalogLoader = (_) => catalog.future;
    final library = _Library();
    final store = TestVault()
      ..saved = const PrivacyProfile(
        credential: (kind: SecretKind.pin, verifier: 'fixture'),
      );
    final controller = _controller(store, []);
    addTearDown(controller.dispose);
    await tester.pumpWidget(Omnira(library: library, security: controller));
    await tester.pump();
    expect(find.text('Unlock'), findsNothing);
    expect(controller.sealed, isTrue);
    expect(library.reads, 0);

    catalog.complete('{"unlockApp":"Desbloquear aplicación"}');
    await tester.pumpAndSettle();
    expect(find.text('Desbloquear aplicación'), findsOneWidget);
    expect(find.text('Unlock'), findsNothing);
    expect(controller.sealed, isTrue);
    expect(library.reads, 0);
  });

  testWidgets('built-in English reaches the privacy gate on the first frame', (
    tester,
  ) async {
    tester.platformDispatcher.localesTestValue = const [Locale('en', 'GB')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    final library = _Library();
    final store = TestVault()..saved = const PrivacyProfile(secureScreen: true);
    final screen = Completer<bool>();
    final requests = <bool>[];
    final controller = SecurityController(
      AppLock(store, TestVerifier()),
      protect: (enabled) {
        requests.add(enabled);
        return screen.future;
      },
      authenticate: (_) async => false,
      supportsDevice: () async => false,
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(Omnira(library: library, security: controller));
    expect(find.byType(PrivacyGate), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(requests, [true]);
    expect(controller.sealed, isTrue);
    expect(library.reads, 0);

    screen.complete(true);
    await tester.pumpAndSettle();
    expect(requests, [true]);
    expect(controller.sealed, isFalse);
    expect(library.shelfReads, 1);
    expect(library.fullReads, 0);
  });

  testWidgets(
    'cold start is sealed, failed verification stays sealed, returning from background preserves the current route',
    (tester) async {
      final store = TestVault();
      final setup = AppLock(store, TestVerifier());
      await setup.open();
      await setup.setSecret(SecretKind.pin, '7489');
      await setup.changePrivacy(secureScreen: true);
      final requests = <bool>[];
      final library = _Library();
      final controller = _controller(store, requests);
      addTearDown(controller.dispose);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(Omnira(library: library, security: controller));
      await tester.pumpAndSettle();
      expect(requests, [true]);
      expect(library.reads, 0);
      expect(find.text('Unlock'), findsOneWidget);
      Future<void> enter(String secret) async {
        await tester.enterText(find.byType(TextField), secret);
        await tester.tap(find.text('Unlock'));
        await tester.pumpAndSettle();
      }

      await enter('1111');
      expect(library.reads, 0);
      await enter('7489');
      expect(library.shelfReads, 1);
      expect(library.fullReads, 0);
      await tester.tap(find.byTooltip('Open last chapter').first);
      await tester.pumpAndSettle();
      expect(find.byTooltip('Reader actions'), findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pumpAndSettle();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.byTooltip('Reader actions'), findsNothing);
      await enter('7489');
      expect(find.byTooltip('Reader actions'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'first-time PIN setup, screen privacy and authenticated removal use the shared preference page',
    (tester) async {
      tester.view.physicalSize = const Size(340, 760);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final store = TestVault();
      final requests = <bool>[];
      final restricted = <bool>[];
      final controller = _controller(
        store,
        requests,
        restrictAdult: restricted.add,
      );
      final settings = ReadingPreferences(null);
      addTearDown(controller.dispose);
      addTearDown(settings.dispose);
      await tester.pumpWidget(
        MaterialApp(
          builder: (_, child) =>
              PrivacyGate(controller: controller, child: child!),
          home: Builder(
            builder: (context) => Scaffold(
              body: Column(
                children: [
                  const AdultAccessButton(),
                  TextButton(
                    onPressed: () => showPrivacyPreferences(context, settings),
                    child: const Text('Open'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> select(String text) async {
        final entry = find.text(text).last;
        await tester.ensureVisible(entry);
        await tester.pumpAndSettle();
        await tester.tap(entry);
        await tester.pumpAndSettle();
      }

      await select('Open');
      await select('Enable App Lock');
      await select('Use PIN');
      await tester.enterText(find.byType(TextField).first, '5643');
      await tester.enterText(find.byType(TextField).last, '5643');
      await tester.pumpAndSettle();
      await select('Save');
      expect(store.saved.protected, isTrue);
      await select('Adult Content Lock');
      await tester.enterText(find.byType(TextField), '5643');
      await select('Save');
      expect(store.saved.adultLock, isTrue);
      expect(restricted.last, isTrue);
      await tester.pageBack();
      await tester.pumpAndSettle();
      final labels = tester.element(find.byType(AdultAccessButton)).l10n;
      await select(labels.safeUnlockAdult);
      await tester.enterText(find.byType(TextField), '0000');
      await select(labels.safeUnlockAdult);
      expect(restricted.last, isTrue);
      await tester.enterText(find.byType(TextField), '5643');
      await select(labels.safeUnlockAdult);
      expect(restricted.last, isFalse);
      await select('Adult Content Lock');
      expect(restricted.last, isTrue);
      await select('Open');
      await select('Secure Screen');
      expect(requests.last, isTrue);
      await select('Hide Content');
      expect(store.saved.hideCovers, isTrue);
      await select('Enable App Lock');
      await tester.enterText(find.byType(TextField), '5643');
      await tester.pumpAndSettle();
      await select('Disable');
      expect(store.saved.protected, isFalse);
      expect(restricted.last, isFalse);
      expect(store.saved.secureScreen, isTrue);
      expect(tester.takeException(), isNull);
    },
  );
}
