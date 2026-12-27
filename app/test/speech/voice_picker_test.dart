import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/speech/domain/speech.dart';
import 'package:nextreader/features/speech/domain/voices.dart';
import 'package:nextreader/features/speech/presentation/speech_sheet.dart';
import 'package:nextreader/features/speech/presentation/voice_picker.dart';

import 'playback_test.dart' show TestSpeech;

class _Voices implements VoiceRepository {
  Future<void>? pending;
  final chosen = <String>[];
  final inspected = <String>[];
  @override
  Future<VoiceCatalog> voiceCatalog(String engine) async {
    inspected.add(engine);
    return VoiceCatalog(
      engines: const {'a': 'Engine A', 'b': 'Engine B'},
      engine: engine.isEmpty ? 'a' : engine,
      voices: const [
        DeviceVoice(
          id: 'Local',
          language: 'English',
          tag: 'en-US',
          online: false,
          installed: true,
        ),
        DeviceVoice(
          id: 'Cloud',
          language: 'French',
          tag: 'fr',
          online: true,
          installed: true,
        ),
        DeviceVoice(
          id: 'Uninstalled',
          language: 'French',
          tag: 'fr',
          online: false,
          installed: false,
        ),
      ],
    );
  }

  @override
  Future<void> chooseVoice(String engine, DeviceVoice voice) async {
    chosen.add('$engine-${voice.id}');
    await pending;
  }

  @override
  Future<void> installVoices(String engine) async {}
}

void main() {
  for (final failed in [false, true]) {
    testWidgets(
      'a late voice selection leaves the settings drawer open after Back (failed: $failed)',
      (tester) async {
        final result = Completer<void>();
        final voices = _Voices()..pending = result.future;
        final events = StreamController<SpeechState>.broadcast(sync: true);
        addTearDown(events.close);
        final speech = TestSpeech(stream: events.stream);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('es'),
            supportedLocales: AppStrings.supportedLocales,
            localizationsDelegates: AppStrings.delegates,
            home: SpeechSheet(
              chapter: const Narration(title: 'First', text: 'By sea.'),
              repository: speech,
              voiceManager: voices,
            ),
          ),
        );
        await tester.pumpAndSettle();
        events.add(const SpeechState(engine: 'a', voice: 'Local'));
        await tester.pumpAndSettle();
        final labels = tester.element(find.byType(SpeechSheet)).l10n;
        await tester.tap(find.byTooltip(labels.ttsSettings));
        await tester.pumpAndSettle();
        final select = find.text(labels.selectVoice);
        await tester.ensureVisible(select);
        await tester.tap(select);
        await tester.pumpAndSettle();
        expect(voices.inspected, ['a']);
        final cloud = find.text('Cloud');
        await tester.ensureVisible(cloud);
        await tester.pumpAndSettle();
        await tester.tap(cloud);
        await tester.pumpAndSettle();
        expect(voices.chosen, isEmpty);
        await tester.tap(find.text(labels.continueAction));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(voices.chosen, ['a-Cloud']);
        await tester.binding.handlePopRoute();
        await tester.pump();
        expect(find.text('Cloud'), findsOneWidget);
        if (failed) {
          result.completeError(const FormatException('private voice'));
        } else {
          result.complete();
        }
        await tester.pumpAndSettle();
        expect(select.hitTestable(), findsOneWidget);
        expect(find.byType(SnackBar), findsNothing);
        expect(speech.starts, 0);
      },
    );
  }

  testWidgets(
    'voice and language choices support a narrow RTL phone at double type',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      tester.view.physicalSize = const Size(320, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final voices = _Voices();
      await tester.pumpWidget(
        MaterialApp(
          locale: AppStrings.localeFor('fa'),
          supportedLocales: AppStrings.supportedLocales,
          localizationsDelegates: AppStrings.delegates,
          localeListResolutionCallback: AppStrings.resolve,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showVoicePicker(
                  context,
                  repository: voices,
                  engine: 'a',
                  voice: 'Local',
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        Directionality.of(tester.element(find.byType(TextField))),
        TextDirection.rtl,
      );
      await tester.enterText(find.byType(TextField), 'Loc');
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Local'));
      await tester.tap(find.text('Local'));
      await tester.pumpAndSettle();
      expect(voices.chosen, ['a-Local']);
    },
  );
  testWidgets(
    'browsing is silent and choosing a network voice requires explicit consent',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final voices = _Voices();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showVoicePicker(
                  context,
                  repository: voices,
                  engine: 'a',
                  voice: 'Local',
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      expect(voices.inspected, isEmpty);
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(voices.inspected, ['a']);
      expect(voices.chosen, isEmpty);
      await tester.tap(find.text('Engine A'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Engine B').last);
      await tester.pumpAndSettle();
      expect(voices.inspected, ['a', 'b']);
      await tester.enterText(find.byType(TextField), 'French');
      await tester.pumpAndSettle();
      expect(find.text('Local'), findsNothing);
      await tester.tap(find.text('Uninstalled'));
      await tester.pumpAndSettle();
      expect(voices.chosen, isEmpty);
      await tester.tap(find.text('Cloud'));
      await tester.pumpAndSettle();
      expect(voices.chosen, isEmpty);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(voices.chosen, isEmpty);
      await tester.tap(find.text('Cloud'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(voices.chosen, ['b-Cloud']);
    },
  );
}
