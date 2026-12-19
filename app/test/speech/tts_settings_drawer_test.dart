import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/speech/data/listening_store.dart';
import 'package:nextreader/features/speech/domain/listening_preferences.dart';
import 'package:nextreader/features/speech/domain/speech.dart';
import 'package:nextreader/features/speech/domain/speech_server.dart';
import 'package:nextreader/features/speech/domain/voices.dart';
import 'package:nextreader/features/speech/presentation/listening_settings.dart';
import 'package:nextreader/settings.dart';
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
      expect(find.text('Use Remote TTS'), findsOneWidget);
      expect(find.text('Audio Studio'), findsOneWidget);
      expect(find.text('1.0×'), findsWidgets);
      expect(find.text('Play next chapter automatically'), findsOneWidget);
      expect(find.text('Reading original'), findsOneWidget);
      expect(find.text('Scroll paragraphs'), findsOneWidget);

      // Turning off Use Remote TTS returns to System TTS and reveals Voice button.
      await tester.tap(find.text('Use Remote TTS'));
      await tester.pumpAndSettle();
      expect(currentServer, isNull);
      expect(find.text('Select Voice'), findsOneWidget);

      // Toggle Page Mode updates dynamic subtitle.
      final pageMode = find.text('Page Mode');
      await tester.ensureVisible(pageMode);
      await tester.tap(pageMode);
      await tester.pumpAndSettle();
      expect(find.text('Page through paragraphs'), findsOneWidget);

      // Text replacement helper text and Sleep Timer section.
      final rules = find.text('Manage Text Replacements');
      await tester.ensureVisible(rules);
      expect(rules, findsOneWidget);

      final timerToggle = find.text('Enable Timer');
      await tester.ensureVisible(timerToggle);
      await tester.tap(timerToggle);
      await tester.pumpAndSettle();
      expect(sleepUpdates, [15]);

      // When active, toggling Enable Timer turns it off (0 minutes).
      await tester.pumpWidget(buildDrawer(minutes: 15));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Enable Timer'));
      expect(find.text('Stops after 15 min'), findsOneWidget);
      await tester.tap(find.text('Enable Timer'));
      await tester.pumpAndSettle();
      expect(sleepUpdates, [15, 0]);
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
