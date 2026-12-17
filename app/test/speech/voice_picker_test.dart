import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/speech/domain/voices.dart';
import 'package:nextreader/features/speech/presentation/voice_picker.dart';

class _Voices implements VoiceRepository {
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
  }

  @override
  Future<void> installVoices(String engine) async {}
}

void main() {
  testWidgets(
    'voice and language choices support a narrow RTL phone at double type',
    (tester) async {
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
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(voices.inspected, ['a']);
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
