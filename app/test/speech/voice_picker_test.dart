import 'package:flutter_test/flutter_test.dart';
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
