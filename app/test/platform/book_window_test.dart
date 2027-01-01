import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/app.dart';
import 'package:omnira/app_services.dart';
import 'package:omnira/features/library/domain/library.dart';
import 'package:omnira/features/library/presentation/book_page.dart';
import 'package:omnira/features/platform/platform_services.dart';
import 'package:omnira/features/platform/presentation/platform_controls.dart';
import 'package:omnira/features/reader/presentation/reader_page.dart';
import 'package:omnira/features/security/domain/app_lock.dart';
import 'package:omnira/features/security/security_controller.dart';
import 'package:omnira/features/speech/presentation/speech_sheet.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/preview.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../security/session_case.dart' show TestVerifier, TestVault;

class _BlockedWindows implements MultiWindowOpener {
  @override
  bool supported = false;
  final attempts = <int>[];

  @override
  Future<bool> openBookWindow({required int bookId, int? chapter}) async {
    attempts.add(bookId);
    return false;
  }
}

class _Books extends PreviewLibrary {
  final lookups = <List<int>>[];
  Completer<void>? wait;

  @override
  Future<List<Book>> shelfPage(List<int> ids) async {
    lookups.add(ids);
    await wait?.future;
    return super.shelfPage(ids);
  }
}

Future<SecurityController> _locked(WidgetTester tester, _Books books) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  final vault = TestVault();
  final first = AppLock(vault, TestVerifier());
  await first.open();
  await first.setSecret(SecretKind.pin, '7489');
  final owner = SecurityController(
    AppLock(vault, TestVerifier()),
    protect: (_) async => true,
    authenticate: (_) async => true,
    supportsDevice: () async => true,
  );
  addTearDown(owner.dispose);
  await tester.pumpWidget(Omnira(library: books, security: owner));
  await tester.pumpAndSettle();
  expect(find.text('Unlock'), findsOneWidget);
  return owner;
}

Future<void> _unlock(WidgetTester tester) async {
  await tester.enterText(find.byType(TextField), '7489');
  await tester.tap(find.text('Unlock'));
  await tester.pumpAndSettle();
}

void main() {
  final desktop = TargetPlatformVariant.only(TargetPlatform.windows);

  for (final delayed in [false, true]) {
    testWidgets(
      'a pending initial link expires at cover before ${delayed ? 'the first frame' : 'the platform reply'}',
      (tester) async {
        const channel = MethodChannel('dev.omnira.app/deep_links');
        final messenger = tester.binding.defaultBinaryMessenger;
        final result = Completer<String>();
        var requests = 0;
        messenger.setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'initialDeepLink');
          requests++;
          return result.future;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        final books = _Books();
        final owner = await _locked(tester, books);
        expect(requests, 0);
        await _unlock(tester);
        expect(requests, 1);
        if (delayed) {
          await owner.session.changePrivacy(delay: LockDelay.minute);
          result.complete('omnira://book/2');
          await tester.idle();
        }
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        expect(owner.sealed, isTrue);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(owner.sealed, !delayed);
        if (!delayed) {
          await _unlock(tester);
          result.complete('omnira://book/2');
          await tester.pumpAndSettle();
        }
        expect(books.lookups, isEmpty);
        expect(find.byType(BookPage, skipOffstage: false), findsNothing);
        deepLinkChannel.dispatchRaw('omnira://book/1');
        await tester.pumpAndSettle();
        expect(books.lookups, [
          [1],
        ]);
        expect(tester.widget<BookPage>(find.byType(BookPage)).book.id, 1);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
      skip: kIsWeb,
    );
  }

  testWidgets('a pending Resume cannot cross lock and unlock', (tester) async {
    final books = _Books();
    final owner = await _locked(tester, books);
    await _unlock(tester);
    await tester.tap(find.text('Wild Orchard'));
    await tester.pumpAndSettle();
    final pause = books.wait = Completer<void>();
    await tester.tap(find.byType(FloatingActionButton));
    await tester.pump();
    expect(books.lookups, [
      [2],
    ]);
    owner.lockNow();
    await tester.pumpAndSettle();
    await _unlock(tester);
    pause.complete();
    await tester.pumpAndSettle();
    expect(find.byType(ReaderPage, skipOffstage: false), findsNothing);
    expect(find.byType(BookPage), findsOneWidget);
    await tester.tap(find.byType(FloatingActionButton));
    await tester.pumpAndSettle();
    expect(books.lookups, [
      [2],
      [2],
    ]);
    expect(tester.widget<ReaderPage>(find.byType(ReaderPage)).book.id, 2);
  });

  testWidgets('device options describe only the available window action', (
    tester,
  ) async {
    final windows = _BlockedWindows();
    final services = AppServices.create(bookWindows: windows);
    addTearDown(services.dispose);
    Future<void> mount() async {
      await tester.pumpWidget(
        AppServicesScope(
          services: services,
          child: MaterialApp(
            locale: const Locale('es'),
            supportedLocales: AppStrings.supportedLocales,
            localizationsDelegates: AppStrings.delegates,
            home: Scaffold(
              key: ValueKey(windows.supported),
              body: Builder(
                builder: (context) =>
                    BookWindowPreference.maybeBuild(context) ??
                    const SizedBox.shrink(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await mount();
    final s = tester.element(find.byType(Scaffold)).l10n;
    expect(find.text(s.readerWindowHint), findsNothing);
    windows.supported = true;
    await mount();
    expect(find.text(s.readerWindowHint), findsOneWidget);
    expect(windows.attempts, isEmpty);
  }, variant: desktop);

  testWidgets(
    'the Spanish menu offers supported launches and reports refusal',
    (tester) async {
      SharedPreferences.setMockInitialValues({'languageTag': 'es'});
      addTearDown(() => SharedPreferences.setMockInitialValues({}));
      final windows = _BlockedWindows();
      final services = AppServices.create(bookWindows: windows);
      addTearDown(services.dispose);
      await tester.pumpWidget(
        Omnira(
          library: _Books(),
          services: services,
          preferences: await SharedPreferences.getInstance(),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Wild Orchard'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Acciones del libro'));
      await tester.pumpAndSettle();
      expect(find.text('Abrir en otra ventana'), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      windows.supported = true;
      await tester.tap(find.byTooltip('Acciones del libro'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Abrir en otra ventana'));
      await tester.pumpAndSettle();
      expect(windows.attempts, [2]);
      expect(
        find.text('No se pudo abrir otra ventana en este dispositivo.'),
        findsOneWidget,
      );
      expect(tester.widget<BookPage>(find.byType(BookPage)).book.id, 2);
      expect(tester.takeException(), isNull);
    },
    variant: desktop,
  );

  testWidgets(
    'a desktop book launch waits for unlock and opens that book once',
    (tester) async {
      final books = _Books();
      deepLinkChannel.captureWindowLaunch(
        AppDeepLink.buildWindowArguments(bookId: 2),
      );
      final owner = await _locked(tester, books);
      expect(books.lookups, isEmpty);
      expect(find.byType(BookPage, skipOffstage: false), findsNothing);
      await _unlock(tester);
      expect(books.lookups, [
        [2],
      ]);
      expect(tester.widget<BookPage>(find.byType(BookPage)).book.id, 2);
      expect(await deepLinkChannel.initialLink(), isNull);
      await tester.pageBack();
      await tester.pumpAndSettle();
      owner.background();
      await tester.pumpAndSettle();
      owner.resume();
      await tester.pumpAndSettle();
      if (owner.sealed) await _unlock(tester);
      expect(find.byType(BookPage), findsNothing);
      expect(books.lookups, hasLength(1));
    },
    variant: desktop,
    skip: kIsWeb,
  );

  testWidgets(
    'a desktop chapter launch reaches the requested reader',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final books = _Books();
      deepLinkChannel.captureWindowLaunch(
        AppDeepLink.buildWindowArguments(bookId: 1, chapter: 0),
      );
      await tester.pumpWidget(Omnira(library: books));
      await tester.pumpAndSettle();
      expect(books.lookups, [
        [1],
      ]);
      final reader = tester.widget<ReaderPage>(find.byType(ReaderPage));
      expect(reader.book.id, 1);
      expect(reader.start, 0);
      await tester.pageBack();
      await tester.pumpAndSettle();
    },
    variant: desktop,
    skip: kIsWeb,
  );

  testWidgets(
    'a late launch result never replaces a newer book destination',
    (tester) async {
      final books = _Books();
      final paused = books.wait = Completer<void>();
      deepLinkChannel.captureWindowLaunch(['--book', '2']);
      await tester.pumpWidget(Omnira(library: books));
      await tester.pumpAndSettle();
      expect(books.lookups.single, [2]);
      books.wait = null;
      deepLinkChannel.dispatchRaw('omnira://book/1');
      await tester.pumpAndSettle();
      expect(tester.widget<BookPage>(find.byType(BookPage)).book.id, 1);
      paused.complete();
      await tester.pumpAndSettle();
      expect(tester.widget<BookPage>(find.byType(BookPage)).book.id, 1);
      expect(find.byType(BookPage, skipOffstage: false), findsOneWidget);
    },
    variant: desktop,
    skip: kIsWeb,
  );

  testWidgets(
    'invalid or conflicting desktop switches never select a library book',
    (tester) async {
      for (final args in <List<String>>[
        [],
        ['--book'],
        ['--book', '0'],
        ['--book', '-1'],
        ['--book', '4294967297'],
        ['--book', '0x1'],
        ['--book', '1', '--chapter'],
        ['--book', '1', '--chapter', '-1'],
        ['--book', '1', '--chapter', '4294967297'],
        ['--book', '2', '--book', '1'],
        ['--book', '2', '--chapter', '0', '--chapter', '1'],
        ['--chapter', '1', '--book', '1'],
        ['--book', '1', '--profile', 'private'],
        ['omnira://book/1'],
      ]) {
        deepLinkChannel.captureWindowLaunch(args);
        expect(await deepLinkChannel.initialLink(), isNull);
      }
      final books = _Books();
      await tester.pumpWidget(Omnira(library: books));
      await tester.pumpAndSettle();
      expect(books.lookups, isEmpty);
      expect(find.byType(BookPage), findsNothing);
      expect(find.textContaining('private'), findsNothing);
    },
    variant: desktop,
    skip: kIsWeb,
  );

  testWidgets('a delayed book lookup cannot change routes across a lock', (
    tester,
  ) async {
    final books = _Books();
    final owner = await _locked(tester, books);
    await _unlock(tester);
    final pause = books.wait = Completer<void>();
    deepLinkChannel.dispatchRaw('omnira://book/2');
    await tester.pump();
    expect(books.lookups, [
      [2],
    ]);
    owner.background();
    await tester.pumpAndSettle();
    pause.complete();
    await tester.pumpAndSettle();
    owner.resume();
    await tester.pumpAndSettle();
    if (owner.sealed) await _unlock(tester);
    expect(find.byType(BookPage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'omnira://tts opens SpeechSheet after resume without duplicating it',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      const speechChannel = MethodChannel('dev.omnira.app/speech');
      const speechStateChannel = MethodChannel('dev.omnira.app/speech/state');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(speechChannel, (call) async {
        if (call.method == 'hasBookPosition' ||
            call.method == 'hasPreviousPosition') {
          return false;
        }
        return null;
      });
      messenger.setMockMethodCallHandler(speechStateChannel, (_) async => null);
      addTearDown(() {
        messenger.setMockMethodCallHandler(speechChannel, null);
        messenger.setMockMethodCallHandler(speechStateChannel, null);
      });
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final books = _Books();
      await tester.pumpWidget(Omnira(library: books));
      await tester.pumpAndSettle();

      // Simulate tapping the Android notification button while backgrounded:
      // onNewIntent arrives before onResume.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      deepLinkChannel.dispatchRaw('omnira://tts/1/0');
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(find.byType(SpeechSheet), findsOneWidget);
      expect(isListeningPlayerOpen, isTrue);

      // Tapping again while SpeechSheet is already open must not push a copy.
      deepLinkChannel.dispatchRaw('omnira://tts/1/0');
      await tester.pumpAndSettle();
      expect(find.byType(SpeechSheet), findsOneWidget);

      // Pressing Back returns to ReaderPage; tapping again reopens SpeechSheet
      // on the existing ReaderPage without duplicating the reader route.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(SpeechSheet), findsNothing);
      expect(find.byType(ReaderPage), findsOneWidget);

      deepLinkChannel.dispatchRaw('omnira://tts/1/0');
      await tester.pumpAndSettle();
      expect(find.byType(SpeechSheet), findsOneWidget);
      expect(find.byType(ReaderPage, skipOffstage: false), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
    skip: kIsWeb,
  );
}
