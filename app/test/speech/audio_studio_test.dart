import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/speech/domain/audio_studio.dart';
import 'package:nextreader/features/speech/domain/speech_server.dart';
import 'package:nextreader/features/speech/presentation/audio_studio_page.dart';
import 'package:nextreader/l10n/app_strings.dart';

import 'speech_fixture.dart';

void main() {
  late SpeechProfileFixture store;
  late SpeechProbeFixture probe;
  late List<SpeechServer?> selections;

  const profile = AudioEngineProfile(
    id: 'one',
    name: 'Ada',
    server: SpeechServer(
      kind: ServerKind.piper,
      address: 'https://speech.example.org/',
    ),
  );
  const selected = SpeechProfiles(
    items: [profile],
    revision: 12,
    activeId: 'one',
  );

  setUp(() {
    store = SpeechProfileFixture();
    probe = SpeechProbeFixture();
    selections = [];
  });

  Future<void> tap(WidgetTester tester, Finder target) async {
    if (target.evaluate().isEmpty) {
      await tester.scrollUntilVisible(
        target,
        200,
        scrollable: find
            .descendant(
              of: find.byType(AudioStudioPage),
              matching: find.byType(Scrollable),
            )
            .first,
      );
    } else {
      await tester.ensureVisible(target);
    }
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  Future<AppStrings> open(WidgetTester tester, {String language = 'en'}) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale(language),
        localizationsDelegates: AppStrings.delegates,
        supportedLocales: AppStrings.supportedLocales,
        home: AudioStudioPage(
          store: store,
          probe: probe,
          onServerSelected: selections.add,
        ),
      ),
    );
    await tester.pumpAndSettle();
    return tester.element(find.byType(AudioStudioPage)).l10n;
  }

  for (final preset in [voxStudioPreset, inflectStudioPreset]) {
    testWidgets(
      'opening ${preset.name} prepares the IReader inputs with no traffic',
      (tester) async {
        final s = await open(tester, language: 'es');
        await tap(tester, find.text(s.studioModels));
        await tap(tester, find.text(preset.name).first);
        final fields = tester
            .widgetList<TextField>(find.byType(TextField))
            .map((field) => field.controller?.text)
            .toList();
        expect(fields, contains(preset.server.address));
        expect(fields, contains('generate'));
        expect(fields, contains(preset.server.parameters));
        if (preset == voxStudioPreset) {
          expect(fields, contains(preset.server.speaker));
          expect(find.text(s.studioInstruction), findsOneWidget);
        }
        expect(store.revisions, isEmpty);
        expect(selections, isEmpty);
        expect(probe.calls, isEmpty);
      },
    );
  }

  testWidgets(
    'a saved profile is inert until activation and confirmation of each test',
    (tester) async {
      final s = await open(tester);
      expect(find.text(s.studioTitle), findsOneWidget);
      await tap(tester, find.text('Add neural engine'));
      expect(find.text('Add neural TTS engine'), findsOneWidget);
      await tap(tester, find.text('Save engine'));
      expect(selections, isEmpty);
      expect(probe.calls, isEmpty);
      await tap(tester, find.text('Kokoro Local'));
      expect(selections.single?.kind, ServerKind.openai);
      expect(store.revisions, [0, 1]);
      expect(probe.calls, isEmpty);
      for (final approve in [false, true]) {
        await tap(tester, find.text('Test synthesis'));
        expect(find.text('http://127.0.0.1:8880'), findsOneWidget);
        expect(probe.calls, isEmpty);
        await tap(tester, find.text(approve ? s.test : s.cancel));
        expect(probe.calls.length, approve ? 1 : 0);
      }
      expect(probe.calls.single.$2, s.speechSampleText);
      expect(
        find.text(s.speechMetadata(24000, 1, 16, 0.5, 24044)),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a failed selection preserves the active engine and hides private details',
    (tester) async {
      tester.view.physicalSize = const Size(320, 680);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      store.current = selected;
      store.fail = SpeechIssue.storage;
      final s = await open(tester, language: 'fa');
      expect(
        Directionality.of(tester.element(find.byType(AudioStudioPage))),
        TextDirection.rtl,
      );
      await tap(tester, find.text(s.speechDefaultVoice));
      expect(find.text(s.speechStorage), findsOneWidget);
      expect(find.textContaining('private record'), findsNothing);
      expect(selections, isEmpty);
      expect(store.current.active, profile);
      expect(probe.calls, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a profile change in another session requires review before saving',
    (tester) async {
      store.current = selected;
      store.fail = SpeechIssue.stale;
      final s = await open(tester, language: 'es');
      await tap(tester, find.byTooltip(s.speechOptions));
      await tap(tester, find.text(s.edit));
      await tap(tester, find.text(s.speechSaveEngine));
      expect(find.text(s.speechStale), findsOneWidget);
      expect(store.revisions, [12]);
      expect(store.current.active, profile);
      expect(selections, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('cancel stops a sample and ignores late metadata', (
    tester,
  ) async {
    store.current = selected;
    final request = Completer<WaveMetadata>();
    probe.onProbe = () => request.future;
    final s = await open(tester);
    await tap(tester, find.text(s.speechTest));
    await tester.tap(find.text(s.test));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(probe.calls, hasLength(1));
    await tester.ensureVisible(find.text(s.cancel));
    await tester.pump();
    await tester.tap(find.text(s.cancel));
    await tester.pumpAndSettle();
    request.complete(
      const WaveMetadata(
        sampleRate: 16000,
        channels: 1,
        bitsPerSample: 16,
        bytes: 1024,
        durationSeconds: 0.1,
      ),
    );
    await tester.pumpAndSettle();
    expect(probe.cancellations, 1);
    expect(find.text(s.speechMetadata(16000, 1, 16, 0.1, 1024)), findsNothing);
    expect(find.text(s.speechTest), findsOneWidget);
  });
}
