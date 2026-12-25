import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart' show ReadingScope;
import 'package:nextreader/features/reader/domain/reader_options.dart';
import 'package:nextreader/features/reader/presentation/reader_navigation_controls.dart';
import 'package:nextreader/features/reader/presentation/reader_page.dart';
import 'package:nextreader/features/reader/presentation/reading_break.dart';
import 'package:nextreader/features/security/domain/app_lock.dart';
import 'package:nextreader/features/security/security_controller.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n/feature_locale.dart';
import '../security/session_case.dart' show TestVault, TestVerifier;

Future<AppStrings> _read(
  WidgetTester tester,
  ReadingPreferences settings, {
  SecurityController? security,
}) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  final library = PreviewLibrary(empty: true);
  final book = await library.saveBook('A walk', 'Ada', [
    (title: 'One', text: 'Open the door.'),
  ]);
  final reader = ReadingScope(
    preferences: settings,
    child: localizedFeature(
      ReaderPage(
        book: book,
        library: library,
        chapters: await library.contents(book.id),
        start: 0,
        settings: settings,
      ),
    ),
  );
  await tester.pumpWidget(
    security == null
        ? reader
        : SecurityScope(controller: security, child: reader),
  );
  await tester.pumpAndSettle();
  return tester.element(find.byType(ReaderPage)).l10n;
}

void main() {
  test('old and malformed break settings leave unrelated options intact', () {
    final old = const ReaderOptions(mode: ReadingMode.paged).encode();
    final defaults = ReaderOptions.restore(old);
    expect(defaults.readingBreakReminderEnabled, isFalse);
    expect(defaults.readingBreakInterval, 60);
    final data = jsonDecode(old) as Map<String, dynamic>;
    data['readingBreakReminderEnabled'] = 'true';
    for (final invalid in [0, -1, 120.5, '30', 100000]) {
      data['readingBreakInterval'] = invalid;
      final options = ReaderOptions.restore(jsonEncode(data));
      expect(options.mode, ReadingMode.paged);
      expect(options.readingBreakReminderEnabled, isFalse);
      expect(options.readingBreakInterval, 60);
    }
    for (final minutes in [30, 45, 60, 90, 120]) {
      final options = defaults.copyWith(
        readingBreakReminderEnabled: true,
        readingBreakInterval: minutes,
      );
      final loaded = ReaderOptions.restore(
        options.copyWith(bionic: true).encode(),
      );
      expect(loaded.readingBreakReminderEnabled, isTrue);
      expect(loaded.readingBreakInterval, minutes);
      expect(loaded.bionic, isTrue);
    }
  });

  testWidgets('full preferences and compact controls share saved choices', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final store = await SharedPreferences.getInstance();
    final settings = ReadingPreferences(store);
    addTearDown(settings.dispose);

    Future<void> open({required bool compact}) async {
      await tester.pumpWidget(
        localizedFeature(
          Scaffold(
            body: SingleChildScrollView(
              child: ListenableBuilder(
                listenable: settings,
                builder: (context, _) => compact
                    ? Column(
                        children: ReaderNavigationControls.sections(
                          context,
                          settings,
                        ),
                      )
                    : ReaderNavigationControls(settings: settings),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await open(compact: false);
    final toggle = find.byKey(const Key('reader-break-toggle'));
    final s = tester.element(toggle).l10n;
    expect(find.text(s.readingBreakInterval), findsNothing);
    await tapVisible(tester, toggle);
    for (final minutes in [30, 45, 60, 90, 120]) {
      expect(find.text(s.readingBreakMinutes(minutes)), findsOneWidget);
    }
    await tapVisible(tester, find.text(s.readingBreakMinutes(45)));
    final reopened = ReadingPreferences(store);
    addTearDown(reopened.dispose);
    expect(reopened.readerOptions.readingBreakReminderEnabled, isTrue);
    expect(reopened.readerOptions.readingBreakInterval, 45);

    await open(compact: true);
    await tapVisible(tester, find.byType(DropdownButtonFormField<int>).last);
    await tapVisible(tester, find.text(s.readingBreakMinutes(90)).last);
    expect(settings.readerOptions.readingBreakInterval, 90);
    await tapVisible(tester, toggle);
    expect(settings.readerOptions.readingBreakReminderEnabled, isFalse);
    expect(settings.readerOptions.readingBreakInterval, 90);
  });

  testWidgets('snooze once, pause for a break, then restart a full interval', (
    tester,
  ) async {
    final settings = ReadingPreferences(null);
    addTearDown(settings.dispose);
    final s = await _read(tester, settings);
    final dialog = find.byType(ReadingBreakReminderDialog);
    await tester.pump(const Duration(hours: 3));
    expect(dialog, findsNothing);
    await settings.saveReaderOptions(
      const ReaderOptions(
        readingBreakReminderEnabled: true,
        readingBreakInterval: 30,
      ),
    );
    await tester.pump(const Duration(minutes: 30));
    await tester.pumpAndSettle();
    expect(dialog, findsOneWidget);
    await tapVisible(tester, find.text(s.readingBreakSnooze));
    await tester.pump(const Duration(seconds: 20));
    for (final minutes in [5, 10, 15, 30]) {
      expect(find.text(s.communityMinutes(minutes)), findsOneWidget);
    }
    await tapVisible(tester, find.text(s.communityMinutes(5)));
    await tester.pump(const Duration(minutes: 4));
    expect(dialog, findsNothing);
    await tester.pump(const Duration(minutes: 1));
    await tester.pumpAndSettle();
    expect(find.text(s.readingBreakElapsed(35)), findsOneWidget);
    await tapVisible(tester, find.text(s.readingBreakTake));
    await tester.pump(const Duration(hours: 1));
    expect(find.text(s.readingBreakPaused), findsOneWidget);
    await tapVisible(tester, find.text(s.continueReading));
    await tester.pump(const Duration(minutes: 29));
    expect(dialog, findsNothing);
    await tester.pump(const Duration(minutes: 1));
    await tester.pumpAndSettle();
    expect(dialog, findsOneWidget);
    await tester.pump(const Duration(seconds: 15));
    await tester.pumpAndSettle();
    expect(dialog, findsNothing);
    await settings.saveReaderOptions(const ReaderOptions());
    await tester.pump(const Duration(hours: 2));
    expect(dialog, findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'inactive reader, drawer, lock and covered dialog suspend timers',
    (tester) async {
      final gate = SecurityController(
        AppLock(TestVault(), TestVerifier()),
        protect: (_) async => true,
        authenticate: (_) async => true,
        supportsDevice: () async => false,
      );
      addTearDown(gate.dispose);
      await gate.load();
      await gate.session.setSecret(SecretKind.pin, '4567');
      final settings = ReadingPreferences(null);
      addTearDown(settings.dispose);
      await settings.saveReaderOptions(
        const ReaderOptions(readingBreakReminderEnabled: true),
      );
      final s = await _read(tester, settings, security: gate);
      final dialog = find.byType(ReadingBreakReminderDialog);
      Future<void> stillHidden() async {
        await tester.pumpAndSettle();
        await tester.pump(const Duration(hours: 2));
        expect(dialog, findsNothing);
      }

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await stillHidden();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final scaffold = tester.state<ScaffoldState>(find.byType(Scaffold).first);
      scaffold.openDrawer();
      await stillHidden();
      scaffold.closeDrawer();
      await tester.pumpAndSettle();
      gate.lockNow();
      await stillHidden();
      await gate.run(() => gate.session.unlock('4567'));
      await tester.pumpAndSettle();
      final route = tester.element(find.byType(ReaderPage));
      final overlay = showDialog<void>(
        context: route,
        builder: (_) => const AlertDialog(content: Text('Menu')),
      );
      await stillHidden();
      Navigator.of(route).pop();
      await overlay;
      await tester.pumpAndSettle();
      await tester.pump(const Duration(minutes: 60));
      await tester.pumpAndSettle();
      expect(dialog, findsOneWidget);
      gate.lockNow();
      await tester.pumpAndSettle();
      await tester.pump(const Duration(minutes: 1));
      expect(dialog, findsOneWidget);
      await gate.run(() => gate.session.unlock('4567'));
      await tester.pumpAndSettle();
      await tapVisible(tester, find.text(s.continueReading));
      expect(dialog, findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
