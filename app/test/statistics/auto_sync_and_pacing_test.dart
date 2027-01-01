import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/features/sources/domain/source.dart';
import 'package:omnira/features/sources/domain/wasm_backend.dart';
import 'package:omnira/features/sources/presentation/source_settings_page.dart';
import 'package:omnira/features/statistics/domain/reading_clock.dart';
import 'package:omnira/features/statistics/presentation/reading_hub.dart';
import 'package:omnira/features/statistics/reading_activity.dart';
import 'package:omnira/l10n/app_strings.dart';

import 'statistics_fixture.dart';

class _FakeWasmBackend extends Fake implements WasmSourceBackend {
  final Map<String, String> settings = {'custom_key': 'hello'};
  final List<(String, String, String)> writes = [];

  @override
  Future<List<SourceSetting>> getSettings(String id) async => [
    for (final entry in settings.entries) (key: entry.key, value: entry.value),
  ];

  @override
  Future<void> setSetting(String id, String key, String value) async {
    settings[key] = value;
    writes.add((id, key, value));
  }
}

void main() {
  test('ReadingClock triggers onSessionEnded after flushing final checkpoint', () async {
    final store = StatisticsFixture();
    var nowMs = 0;
    var ended = 0;
    final clock = ReadingClock(
      store,
      milliseconds: () => nowMs,
      now: () => DateTime.utc(2026, 6, 1, 12),
      onSessionEnded: () => ended++,
    );

    clock.show((bookId: 1, index: 0), 0.25);
    nowMs = 15000;
    // Leaving the reader flushes the final checkpoint and fires onSessionEnded.
    clock.show(null, 0.25);
    await clock.checkpoint();
    expect(ended, 1);

    // Disabled / incognito tracking must not fire onSessionEnded.
    clock.configure(enabled: false, foreground: true);
    clock.show((bookId: 1, index: 1), 0.5);
    nowMs = 30000;
    clock.show(null, 0.5);
    await clock.checkpoint();
    expect(ended, 1);
    await clock.close();
  });

  testWidgets(
    'ReadingHub refreshes immediately on cloud sync signal and on returning from another route',
    (tester) async {
      final store = StatisticsFixture();
      await tester.pumpWidget(
        MaterialApp(
          supportedLocales: AppStrings.supportedLocales,
          localizationsDelegates: AppStrings.delegates,
          home: ReadingHub(repository: store),
        ),
      );
      await tester.pumpAndSettle();
      expect(store.loads, 1);

      // Signal while visible reloads immediately.
      notifyStatisticsSynced();
      await tester.pumpAndSettle();
      expect(store.loads, 2);

      // Push a route (e.g. Community / Profile), fire sync while covered, then pop.
      final navigator = Navigator.of(tester.element(find.byType(ReadingHub)));
      navigator.push<void>(
        MaterialPageRoute(
          builder: (_) => const Scaffold(body: Text('Profile')),
        ),
      );
      await tester.pumpAndSettle();
      notifyStatisticsSynced();
      await tester.pumpAndSettle();
      expect(store.loads, 2);

      navigator.pop();
      await tester.pumpAndSettle();
      expect(store.loads, 3);
    },
  );

  testWidgets(
    'SourceSettingsPage exposes per-source request pace and hides internal delay key from raw list',
    (tester) async {
      final backend = _FakeWasmBackend()
        ..settings['__omnira_request_delay_ms'] = '500';
      final source = Source(
        id: 'strict.site',
        name: 'Strict Novel Site',
        base: Uri.parse('https://strict.example.org/'),
        language: 'en',
        version: 1,
        origins: const ['https://strict.example.org'],
        sha256: 'a' * 64,
      );

      await tester.pumpWidget(
        MaterialApp(
          supportedLocales: AppStrings.supportedLocales,
          localizationsDelegates: AppStrings.delegates,
          home: SourceSettingsPage(source: source, backend: backend),
        ),
      );
      await tester.pumpAndSettle();

      // Internal delay key is filtered out of raw settings entries.
      expect(find.text('__omnira_request_delay_ms'), findsNothing);
      expect(find.text('custom_key'), findsOneWidget);

      // Dedicated Request pace tile reflects saved preset (500ms -> Gentle).
      expect(find.text('Request pace (Slow mode)'), findsOneWidget);
      expect(find.text('Gentle (0.5 s delay)'), findsOneWidget);

      await tester.tap(find.text('Request pace (Slow mode)'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Slow (1.5 s delay)'));
      await tester.pumpAndSettle();

      expect(backend.settings['__omnira_request_delay_ms'], '1500');
      expect(backend.writes.last, (
        'strict.site',
        '__omnira_request_delay_ms',
        '1500',
      ));
      expect(find.text('Slow (1.5 s delay)'), findsOneWidget);
    },
  );
}
