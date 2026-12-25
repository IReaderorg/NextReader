import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/plugins/plugin_scope.dart';
import 'package:nextreader/features/speech/domain/speech_server.dart';
import 'package:nextreader/features/speech/presentation/audio_studio_page.dart';
import 'package:nextreader/features/translation/domain/translation_settings.dart';
import 'package:nextreader/features/translation/presentation/editors.dart';
import 'package:nextreader/l10n/app_strings.dart';

import '../speech/speech_fixture.dart';
import '../translation/test_settings_store.dart';

const _voice = InstalledPlugin(
  id: 'test.voice',
  name: 'Cloud storyteller',
  version: 1,
  author: 'Fixture',
  description: '',
  speech: SpeechServer(
    kind: ServerKind.gradio,
    address: 'https://voice.example.org',
    speaker: 'story-reader',
    apiName: 'synthesize_story',
    parameters: '["{text}","{studio.voice}",0.75]',
  ),
);

const _translation = InstalledPlugin(
  id: 'test.translation',
  name: 'Local translator',
  version: 1,
  author: 'Fixture',
  description: '',
  translation: TranslationServer(
    'http://127.0.0.1:11434',
    provider: TranslationProviderKind.ollama,
    model: 'example-model',
  ),
);

Widget _app(Widget child, {String language = 'en'}) => MaterialApp(
  locale: Locale(language),
  localizationsDelegates: AppStrings.delegates,
  supportedLocales: AppStrings.supportedLocales,
  home: child,
);

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'a voice plugin opens a new draft without testing or selecting it',
    (tester) async {
      final store = SpeechProfileFixture();
      final probe = SpeechProbeFixture();
      final selected = <SpeechServer?>[];
      await tester.pumpWidget(
        PluginScope(
          enabled: const [_voice, _translation],
          child: _app(
            AudioStudioPage(
              store: store,
              probe: probe,
              onServerSelected: selected.add,
            ),
            language: 'es',
          ),
        ),
      );
      await tester.pumpAndSettle();
      final s = tester.element(find.byType(AudioStudioPage)).l10n;
      await _tap(tester, find.text(s.studioModels));
      await _tap(tester, find.text(s.pluginPresets));
      expect(find.text(_translation.name), findsNothing);
      await _tap(tester, find.text(_voice.name));
      final fields = tester
          .widgetList<TextField>(find.byType(TextField))
          .map((field) => field.controller?.text);
      final server = _voice.speech!;
      expect(
        fields,
        containsAll([
          _voice.name,
          server.address,
          server.apiName,
          server.parameters,
          server.speaker,
        ]),
      );
      expect(store.revisions, isEmpty);
      expect(probe.calls, isEmpty);
      expect(selected, isEmpty);
    },
  );

  testWidgets('translation drafts keep languages and isolate private prompts', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 680);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final store = TestSettingsStore();
    const current = TranslationServer(
      'http://127.0.0.1:11435',
      provider: TranslationProviderKind.ollama,
      source: 'ja',
      target: 'fa',
      model: 'my-model',
      prompt: 'Private instructions',
    );
    await tester.pumpWidget(
      PluginScope(
        enabled: const [_voice, _translation],
        child: _app(
          Scaffold(
            body: TranslationServerEditor(repository: store, server: current),
          ),
          language: 'fa',
        ),
      ),
    );
    await tester.pumpAndSettle();
    final s = tester.element(find.byType(TranslationServerEditor)).l10n;
    String field(String key) =>
        tester.widget<TextField>(find.byKey(Key(key))).controller!.text;
    await _tap(tester, find.text(s.pluginPresets));
    expect(find.text(_voice.name), findsNothing);
    await _tap(tester, find.text(_translation.name));
    expect(field('server-url'), _translation.translation!.endpoint);
    expect(field('server-model'), _translation.translation!.model);
    expect(field('server-prompt'), isEmpty);
    expect(find.text(current.source), findsOneWidget);
    expect(find.text(current.target), findsOneWidget);
    await tester.enterText(find.byKey(const Key('server-model')), 'edited');
    await _tap(tester, find.byKey(const Key('plugin-reset')));
    expect(field('server-url'), current.endpoint);
    expect(field('server-model'), current.model);
    expect(field('server-prompt'), current.prompt);
    await _tap(tester, find.text(s.pluginPresets));
    await _tap(tester, find.text(_translation.name));
    expect(field('server-model'), 'edited');
    expect(store.settings.server, isNull);
  });

  testWidgets('a preset replaced during review cannot overwrite the editor', (
    tester,
  ) async {
    final enabled = ValueNotifier<List<InstalledPlugin>>(const [_voice]);
    addTearDown(enabled.dispose);
    final store = TestSettingsStore();
    await tester.pumpWidget(
      ValueListenableBuilder<List<InstalledPlugin>>(
        valueListenable: enabled,
        builder: (_, plugins, child) =>
            PluginScope(enabled: plugins, child: child!),
        child: _app(
          Scaffold(
            body: TranslationServerEditor(repository: store, server: null),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final s = tester.element(find.byType(TranslationServerEditor)).l10n;
    expect(find.text(s.pluginPresets), findsNothing);
    enabled.value = const [_translation];
    await tester.pumpAndSettle();
    await _tap(tester, find.text(s.pluginPresets));
    enabled.value = [
      InstalledPlugin(
        id: _translation.id,
        version: 2,
        name: _translation.name,
        author: _translation.author,
        description: '',
        translation: _translation.translation,
      ),
    ];
    await tester.pumpAndSettle();
    await _tap(tester, find.text(_translation.name));
    expect(find.text(s.pluginStale), findsOneWidget);
    expect(find.byKey(const Key('server-model')), findsNothing);
    expect(store.settings.server, isNull);
  });
}
