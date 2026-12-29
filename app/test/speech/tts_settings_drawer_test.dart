import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/features/speech/data/listening_store.dart';
import 'package:omnira/features/speech/domain/listening_preferences.dart';
import 'package:omnira/features/speech/domain/speech.dart';
import 'package:omnira/features/speech/domain/speech_server.dart';
import 'package:omnira/features/speech/domain/voices.dart';
import 'package:omnira/features/speech/presentation/listening_settings.dart';
import 'package:omnira/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'playback_test.dart' show TestSpeech;

class _DummyVoices implements VoiceRepository {
  @override
  Future<void> chooseVoice(String engine, DeviceVoice voice) async {}

  @override
  Future<void> installVoices(String engine) async {}

  @override
  Future<VoiceCatalog> voiceCatalog(String engine) async => const VoiceCatalog(
    engines: {'native': 'Native TTS'},
    engine: 'native',
    voices: [],
  );
}

void main() {
  testWidgets(
    'TTS Settings drawer renders IReader sections, toggles remote TTS and sleep timer',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      SharedPreferences.setMockInitialValues({});
      final prefs = ListeningPreferences(LocalListeningStore());
      await prefs.load();
      final reading = ReadingPreferences(null);
      final paper = ReadingPreferences.preview(reading);
      addTearDown(reading.dispose);
      addTearDown(paper.dispose);

      final events = StreamController<SpeechState>.broadcast(sync: true);
      addTearDown(events.close);
      final speech = TestSpeech(stream: events.stream);
      final sleepUpdates = <int>[];
      SpeechServer? currentServer = const SpeechServer(
        kind: ServerKind.piper,
        address: 'https://tts.example.org/',
      );
      var paged = false;

      Widget buildDrawer({int minutes = 0}) => MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => ListeningSettings(
              state: SpeechState(minutes: minutes),
              repository: speech,
              run: (fn) => fn(),
              voiceManager: _DummyVoices(),
              server: currentServer,
              setServer: (next) => setState(() => currentServer = next),
              preferences: prefs,
              settings: reading,
              paper: paper,
              immersive: (_) {},
              readTranslated: (_) {},
              translated: false,
              manageRules: () {},
              awaiting: false,
              continuous: false,
              setContinuous: (_) {},
              nextStatus: null,
              paged: paged,
              setPaged: (v) => setState(() => paged = v),
              clearResume: () {},
              onSleepTimer: sleepUpdates.add,
            ),
          ),
        ),
      );

      await tester.pumpWidget(buildDrawer());
      await tester.pumpAndSettle();

      expect(find.text('TTS Settings'), findsOneWidget);
      final engine = find.text('Current Engine');
      expect(engine, findsOneWidget);
      expect(find.textContaining('https://tts.example.org'), findsOneWidget);
      expect(find.text('Select Voice'), findsNothing);
      expect(find.text('Audio Studio'), findsOneWidget);
      expect(find.text('1.0×'), findsWidgets);
      expect(find.text('Auto-next Chapter'), findsOneWidget);
      expect(find.text('Reading original'), findsOneWidget);
      expect(find.text('Scroll paragraphs'), findsOneWidget);

      // Changing the draft engine should not switch voices until Save.
      await tester.tap(engine);
      await tester.pumpAndSettle();
      final piper = find.widgetWithText(ChoiceChip, 'Piper');
      expect(tester.widget<ChoiceChip>(piper).selected, isTrue);
      final device = find.widgetWithText(ChoiceChip, 'Default').hitTestable();
      await tester.tap(device);
      await tester.pumpAndSettle();
      expect(tester.widget<ChoiceChip>(device).selected, isTrue);
      expect(currentServer?.kind, ServerKind.piper);
      final save = find.widgetWithText(FilledButton, 'Save');
      await tester.ensureVisible(save);
      await tester.pumpAndSettle();
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(currentServer, isNull);
      expect(find.text('Select Voice'), findsOneWidget);

      // Toggle Page Mode updates dynamic subtitle.
      final pageMode = find.text('Page Mode');
      await tester.ensureVisible(pageMode);
      await tester.pumpAndSettle();
      await tester.tap(pageMode);
      await tester.pumpAndSettle();
      expect(find.text('Page through paragraphs'), findsOneWidget);

      // Text replacement helper text and Sleep Timer section.
      final rules = find.text('Manage Text Replacements');
      await tester.ensureVisible(rules);
      expect(rules, findsOneWidget);

      final timer = find.text('Sleep Timer');
      await tester.ensureVisible(timer);
      await tester.pumpAndSettle();
      await tester.tap(timer);
      await tester.pumpAndSettle();
      final off = find.widgetWithText(ChoiceChip, 'Off');
      final preset = find.widgetWithText(ChoiceChip, '15 min');
      expect(tester.widget<ChoiceChip>(off).selected, isTrue);
      await tester.tap(preset);
      await tester.pumpAndSettle();
      expect(sleepUpdates, [15]);

      // Reflect the confirmed timer, then explicitly switch it off.
      await tester.pumpWidget(buildDrawer(minutes: 15));
      await tester.pumpAndSettle();
      await tester.ensureVisible(timer);
      await tester.pumpAndSettle();
      expect(find.text('Stops after 15 min'), findsOneWidget);
      await tester.tap(timer);
      await tester.pumpAndSettle();
      expect(tester.widget<ChoiceChip>(preset).selected, isTrue);
      await tester.tap(off);
      await tester.pumpAndSettle();
      expect(sleepUpdates, [15, 0]);

      // Secondary appearance section starts collapsed and expands on tap.
      expect(find.text('Use Custom Colors'), findsNothing);
      final appearanceHeader = find.text('Color Theme');
      await tester.ensureVisible(appearanceHeader);
      await tester.pumpAndSettle();
      await tester.tap(appearanceHeader);
      await tester.pumpAndSettle();
      expect(find.text('Use Custom Colors'), findsOneWidget);

      // Collapsing Engine hides its controls and reveals the compact summary.
      final engineHeader = find.text('TTS Engine');
      await tester.ensureVisible(engineHeader);
      await tester.pumpAndSettle();
      await tester.tap(engineHeader);
      await tester.pumpAndSettle();
      expect(find.text('Current Engine'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('TTS Settings drawer fits 320px width at 2x text scale in RTL', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 680);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues({});
    final prefs = ListeningPreferences(LocalListeningStore());
    await prefs.load();
    final reading = ReadingPreferences(null);
    final paper = ReadingPreferences.preview(reading);
    addTearDown(reading.dispose);
    addTearDown(paper.dispose);

    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => Directionality(
          textDirection: TextDirection.rtl,
          child: MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
        ),
        home: Scaffold(
          body: ListeningSettings(
            state: const SpeechState(),
            repository: TestSpeech(),
            run: (fn) => fn(),
            voiceManager: _DummyVoices(),
            server: null,
            setServer: (_) {},
            preferences: prefs,
            settings: reading,
            paper: paper,
            immersive: (_) {},
            readTranslated: (_) {},
            translated: false,
            manageRules: () {},
            awaiting: false,
            continuous: false,
            setContinuous: (_) {},
            nextStatus: null,
            paged: false,
            setPaged: (_) {},
            clearResume: () {},
            onSleepTimer: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('TTS Settings'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
