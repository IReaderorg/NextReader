import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/speech/domain/voices.dart';
import 'package:nextreader/features/speech/presentation/sleep_timer.dart';
import 'package:nextreader/features/speech/presentation/voice_picker.dart';
import 'package:nextreader/l10n/app_strings.dart';

class _Voices implements VoiceRepository {
  final selections = <(String, String)>[];
  bool fail = false;
  bool unnamed = false;
  int generation = 0;

  @override
  Future<VoiceCatalog> voiceCatalog(String engine) async => VoiceCatalog(
    engine: unnamed ? '' : 'demo',
    engines: unnamed
        ? const <String, String>{}
        : {'demo': generation == 0 ? 'Demo TTS' : 'Updated TTS'},
    canInstall: true,
    voices: const [
      DeviceVoice(
        id: 'Pine',
        tag: 'es',
        language: 'Español',
        online: false,
        installed: true,
      ),
      DeviceVoice(
        id: 'Cloud',
        tag: 'es',
        language: 'Español',
        online: true,
        installed: true,
      ),
      DeviceVoice(
        id: 'Missing',
        tag: 'es',
        language: 'Español',
        online: false,
        installed: false,
      ),
    ],
  );

  @override
  Future<void> chooseVoice(String engine, DeviceVoice voice) async {
    if (fail) throw Exception('private speech diagnostic');
    selections.add((engine, voice.id));
  }

  @override
  Future<void> installVoices(String engine) async {
    if (fail) throw Exception('private installation diagnostic');
    generation++;
  }
}

Widget _app(String language, Widget body) => MaterialApp(
  locale: AppStrings.localeFor(language),
  supportedLocales: AppStrings.supportedLocales,
  localizationsDelegates: AppStrings.delegates,
  localeListResolutionCallback: AppStrings.resolve,
  home: Scaffold(body: body),
);

Future<void> _open(WidgetTester tester, _Voices voices) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await tester.pumpWidget(
    _app(
      'es',
      Builder(
        builder: (context) => TextButton(
          onPressed: () => showVoicePicker(
            context,
            repository: voices,
            engine: 'demo',
            voice: 'Pine',
          ),
          child: const Text('Open'),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('Open'));
  await tester.pumpAndSettle();
  expect(find.byType(TextField), findsOneWidget);
}

void main() {
  testWidgets(
    'A missing device name still explains online processing and allows cancellation',
    (tester) async {
      final voices = _Voices()..unnamed = true;
      await _open(tester, voices);
      final labels = tester.element(find.byType(TextField)).l10n;
      await tester.tap(find.text('Cloud'));
      await tester.pumpAndSettle();
      expect(find.textContaining(labels.systemDefault), findsOneWidget);
      expect(find.textContaining('capítulos siguientes'), findsOneWidget);
      await tester.tap(find.text(labels.cancel));
      await tester.pumpAndSettle();
      expect(voices.selections, isEmpty);
    },
  );

  testWidgets(
    'Spanish online voice consent names the engine and covers later chapters. Cancel and dismissal keep the local voice',
    (tester) async {
      final voices = _Voices();
      await _open(tester, voices);
      final labels = tester.element(find.byType(TextField)).l10n;
      expect(find.text('Español · Sin instalar'), findsOneWidget);
      await tester.tap(find.text('Missing'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      for (final dismissal in [true, false]) {
        await tester.tap(find.text('Cloud'));
        await tester.pumpAndSettle();
        expect(find.text('¿Usar una voz en línea?'), findsOneWidget);
        expect(find.textContaining('Demo TTS puede enviar'), findsOneWidget);
        expect(find.textContaining('capítulos siguientes'), findsOneWidget);
        if (dismissal) {
          await tester.tapAt(const Offset(2, 2));
        } else {
          await tester.tap(find.text(labels.cancel));
        }
        await tester.pumpAndSettle();
        expect(voices.selections, isEmpty);
        expect(
          tester
              .widget<ListTile>(find.widgetWithText(ListTile, 'Pine'))
              .selected,
          isTrue,
        );
      }
      await tester.tap(find.text('Cloud'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(labels.continueAction));
      await tester.pumpAndSettle();
      expect(voices.selections, [('demo', 'Cloud')]);
    },
  );

  testWidgets(
    'An installer refresh invalidates the consent for the previous catalog',
    (tester) async {
      final voices = _Voices();
      await _open(tester, voices);
      final labels = tester.element(find.byType(TextField)).l10n;
      await tester.tap(find.text(labels.download));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cloud'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Demo TTS'), findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      await tester.tap(find.text(labels.continueAction));
      await tester.pumpAndSettle();
      expect(voices.selections, isEmpty);
      await tester.tap(find.text('Cloud'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Updated TTS'), findsOneWidget);
      await tester.tap(find.text(labels.continueAction));
      await tester.pumpAndSettle();
      expect(voices.selections, [('demo', 'Cloud')]);
    },
  );

  testWidgets(
    'Spanish device failures stay private. A local retry needs no online consent',
    (tester) async {
      final voices = _Voices()..fail = true;
      await _open(tester, voices);
      final labels = tester.element(find.byType(TextField)).l10n;
      await tester.tap(find.text(labels.download));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('ajustes de voz del dispositivo'),
        findsOneWidget,
      );
      expect(find.textContaining('private'), findsNothing);
      await tester.tap(find.text('Pine'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('No se pudo seleccionar esta voz'),
        findsOneWidget,
      );
      expect(find.textContaining('private'), findsNothing);
      expect(voices.selections, isEmpty);
      voices.fail = false;
      await tester.tap(find.text('Pine'));
      await tester.pumpAndSettle();
      expect(voices.selections, [('demo', 'Pine')]);
    },
  );

  testWidgets(
    'Spanish timer rejects invalid submissions and accepts the boundary',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final choices = <int>[];
      await tester.pumpWidget(
        _app(
          'es',
          SleepTimerTile(
            minutes: 5,
            deadline: null,
            compact: true,
            onChanged: choices.add,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final timer = find.byTooltip(
        'Temporizador de apagado · Se detiene tras 5 min',
      );
      expect(timer, findsOneWidget);
      expect(find.text('5 min'), findsOneWidget);
      await tester.tap(timer);
      await tester.pumpAndSettle();
      final input = find.byType(TextField);
      expect(input, findsOneWidget);
      for (final invalid in ['0', '121', '۱۲۱', '١٢١']) {
        await tester.enterText(input, invalid);
        await tester.pump();
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
        expect(find.text('Elige entre 1 y 120 minutos.'), findsOneWidget);
        expect(choices, isEmpty);
        expect(
          tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
          isNull,
        );
      }
      await tester.enterText(input, '۱۲۰');
      await tester.pump();
      await tester.tap(find.byType(FilledButton));
      await tester.pumpAndSettle();
      expect(choices, [120]);
    },
  );

  testWidgets('Persian timer uses local digits and keeps the seconds padded', (
    tester,
  ) async {
    final now = DateTime.utc(2026);
    await tester.pumpWidget(
      _app(
        'fa',
        SleepTimerTile(
          minutes: 5,
          deadline: now.add(const Duration(seconds: 61)),
          now: () => now,
          onChanged: null,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('۱:۰۱'), findsOneWidget);
    expect(find.text('1:01'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
