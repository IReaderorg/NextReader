import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/controls.dart';
import 'package:nextreader/features/translation/domain/reading_rules.dart';
import 'package:nextreader/features/translation/domain/translation_job.dart';
import 'package:nextreader/features/translation/domain/translation_settings.dart';
import 'package:nextreader/features/translation/presentation/translation_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'test_settings_store.dart';
import 'translation_job_test.dart' show SpyTranslator;

void main() {
  late TestSettingsStore store;
  late SpyTranslator provider;
  String? answer;
  setUp(() {
    provider = SpyTranslator();
    answer = null;
  });

  Future<void> tap(WidgetTester tester, String label) async {
    final action = find.text(label);
    await tester.ensureVisible(action);
    await tester.tap(action);
    await tester.pumpAndSettle();
  }

  Future<void> open(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    store = TestSettingsStore(
      TranslationSettings(
        ReadingRules(const [
          TextRule(
            id: '1',
            source: 'Dear',
            target: 'Hi',
            kind: RuleKind.replacement,
          ),
          TextRule(
            id: '2',
            source: 'Sun',
            target: 'Soleil',
            note: 'Private annotation',
            kind: RuleKind.glossary,
            bookId: 3,
          ),
        ]),
        null,
      ),
    );
    store.prepare = (id, text, {required glossary}) async {
      expect(id, 3);
      expect(text, 'Dear Sun');
      return glossary ? 'Hi Soleil' : 'Hi Sun';
    };
    await store.setServer(
      TranslationServer.parse('https://translator.test', target: 'fr'),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                answer = await sheet<String>(
                  context,
                  TranslationSheet(
                    title: 'Chapter one',
                    bookId: 3,
                    text: 'Dear Sun',
                    repository: store,
                    provider: provider,
                    prepare: PrepareTranslation(
                      (task) async => task(),
                      prepareText: store.prepareText,
                    ),
                  ),
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tap(tester, 'Open');
  }

  testWidgets(
    'only a confirmed chapter is sent, without notes or persistent credentials',
    (tester) async {
      tester.view.physicalSize = const Size(320, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await open(tester);
      expect(provider.calls, isEmpty);
      await tester.enterText(
        find.byKey(const ValueKey('translation-key')),
        'fake-key',
      );
      expect(provider.calls, isEmpty);
      await tap(tester, 'Translate');
      expect(provider.calls, [
        ['Hi Soleil'],
      ]);
      expect(answer, 'HI SOLEIL');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey('translation.settings.v1'), isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('retry is explicit after provider errors', (tester) async {
    provider.respond = (_, _) async =>
        throw const TranslationFailure(TranslationIssue.busy);
    await open(tester);
    await tap(tester, 'Translate');
    expect(provider.calls.length, 1);
    expect(answer, isNull);
    provider.respond = null;
    await tap(tester, 'Retry');
    expect(provider.calls.length, 2);
    expect(answer, 'HI SOLEIL');
  });

  testWidgets(
    'closing a live translation aborts the request and ignores late results',
    (tester) async {
      final response = Completer<List<String>>();
      var cancelled = false;
      provider.respond = (texts, token) {
        token.onCancel(() => cancelled = true);
        return response.future;
      };
      await open(tester);
      await tester.ensureVisible(find.text('Translate'));
      await tester.tap(find.text('Translate'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(provider.calls.length, 1);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(cancelled, isTrue);
      response.complete(['Late response']);
      await tester.pumpAndSettle();
      expect(answer, isNull);
      expect(tester.takeException(), isNull);
    },
  );
}
