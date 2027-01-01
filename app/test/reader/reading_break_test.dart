import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/chapter_body.dart' show ReadingScope;
import 'package:omnira/features/plugins/plugin_scope.dart';
import 'package:omnira/features/reader/domain/reader_options.dart';
import 'package:omnira/features/reader/presentation/reader_navigation_controls.dart';
import 'package:omnira/features/reader/presentation/reader_page.dart';
import 'package:omnira/features/reader/presentation/reading_break.dart';
import 'package:omnira/features/security/domain/app_lock.dart';
import 'package:omnira/features/security/security_controller.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/preview.dart';
import 'package:omnira/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n/feature_locale.dart';
import '../security/session_case.dart' show TestVault, TestVerifier;

const _timerKey =
    'ab0123456789ab0123456789ab0123456789ab0123456789ab0123456789abcd';
const _timer = InstalledPlugin(
  id: 'test.timer',
  name: 'Focus cycle',
  author: 'Fixture',
  description: '',
  version: 1,
  selectionKey: _timerKey,
  timer: [
    PluginInterval(focusMinutes: 5, restMinutes: 1),
    PluginInterval(focusMinutes: 5, restMinutes: 2),
  ],
);

Future<AppStrings> _read(
  WidgetTester tester,
  ReadingPreferences settings, {
  SecurityController? security,
  ValueNotifier<List<InstalledPlugin>>? plugins,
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
  final secured = security == null
      ? reader
      : SecurityScope(controller: security, child: reader);
  await tester.pumpWidget(
    plugins == null
        ? secured
        : ValueListenableBuilder<List<InstalledPlugin>>(
            valueListenable: plugins,
            builder: (_, enabled, child) =>
                PluginScope(enabled: enabled, child: child!),
            child: secured,
          ),
  );
  await tester.pumpAndSettle();
  return tester.element(find.byType(ReaderPage)).l10n;
}

void main() {
  test('an optional timer keeps the original interval as a safe fallback', () {
    final options = const ReaderOptions(readingBreakInterval: 45)
        .copyWith(readingBreakPluginKey: _timerKey);
    final stored = ReaderOptions.restore(
      options.copyWith(bionic: true).encode(),
    );
    expect(stored.readingBreakPluginKey, _timerKey);
    expect(stored.readingBreakInterval, 45);
    expect(stored.readingBreakReminderEnabled, isFalse);
    expect(
      stored.copyWith(readingBreakInterval: 60).readingBreakPluginKey,
      isNull,
    );
    final bad = ReaderOptions.restore(
      options.encode().replaceFirst(_timerKey, 'bad'),
    );
    expect(bad.readingBreakPluginKey, isNull);
    expect(bad.readingBreakInterval, 45);
  });

  testWidgets(
    'a timer requires explicit selection and can return to regular reminders',
    (tester) async {
      final settings = ReadingPreferences(null);
      addTearDown(settings.dispose);
      await tester.pumpWidget(
        PluginScope(
          enabled: const [_timer],
          child: localizedFeature(
            Scaffold(
              body: SingleChildScrollView(
                child: ListenableBuilder(
                  listenable: settings,
                  builder: (_, _) =>
                      ReaderNavigationControls(settings: settings),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final toggle = find.byKey(const Key('reader-break-toggle'));
      final s = tester.element(toggle).l10n;
      final picker = find.byType(DropdownButtonFormField<String>).last;
      expect(find.text(s.pluginPresets), findsNothing);
      await tapVisible(tester, toggle);
      expect(settings.readerOptions.readingBreakPluginKey, isNull);
      await tapVisible(tester, picker);
      await tapVisible(tester, find.text(_timer.name).last);
      expect(settings.readerOptions.readingBreakPluginKey, _timerKey);
      expect(find.text(s.pluginTimerInterval(5, 1)), findsOneWidget);
      expect(find.text(s.pluginTimerLast(2, 2)), findsOneWidget);
      await tapVisible(tester, picker);
      await tapVisible(tester, find.text(s.pluginTimerDefault).last);
      expect(settings.readerOptions.readingBreakPluginKey, isNull);
      expect(find.text(s.readingBreakMinutes(60)), findsOneWidget);
    },
  );

  testWidgets(
    'focus cycles survive snooze, suspend during rest and fall back when disabled',
    (tester) async {
      final settings = ReadingPreferences(null);
      addTearDown(settings.dispose);
      final plugins = ValueNotifier<List<InstalledPlugin>>(const [_timer]);
      addTearDown(plugins.dispose);
      await settings.saveReaderOptions(
        const ReaderOptions(
          readingBreakReminderEnabled: true,
          readingBreakPluginKey: _timerKey,
          readingBreakInterval: 30,
        ),
      );
      final s = await _read(tester, settings, plugins: plugins);
      final dialog = find.byType(ReadingBreakReminderDialog);
      Future<void> read(int minutes) async {
        await tester.pump(Duration(minutes: minutes));
        await tester.pumpAndSettle();
      }

      await read(5);
      expect(find.text(s.pluginTimerCycle(1, 2)), findsOneWidget);
      await tapVisible(tester, find.text(s.readingBreakSnooze));
      await tapVisible(tester, find.text(s.communityMinutes(5)));
      await read(5);
      expect(find.text(s.pluginTimerCycle(1, 2)), findsOneWidget);
      expect(find.text(s.readingBreakElapsed(10)), findsOneWidget);
      await tapVisible(tester, find.text(s.readingBreakTake));
      expect(find.text(s.pluginTimerRest('01:00')), findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await read(10);
      expect(find.text(s.pluginTimerRest('01:00')), findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await read(1);
      expect(dialog, findsNothing);
      await read(5);
      expect(find.text(s.pluginTimerCycle(2, 2)), findsOneWidget);
      expect(find.text(s.pluginTimerInterval(5, 2)), findsOneWidget);
      await tapVisible(tester, find.text(s.continueReading));
      await read(5);
      expect(find.text(s.pluginTimerCycle(1, 2)), findsOneWidget);
      plugins.value = const [];
      await tester.pumpAndSettle();
      await tapVisible(tester, find.text(s.continueReading));
      await read(29);
      expect(dialog, findsNothing);
      await read(1);
      expect(find.text(s.readingBreakElapsed(30)), findsOneWidget);
      expect(find.text(s.pluginTimerCycle(1, 2)), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );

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
    'detached reader, drawer, lock and covered dialog suspend timers',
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

      for (final state in const [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.detached,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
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
