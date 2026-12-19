import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/controls.dart';
import 'package:nextreader/features/translation/domain/translation_service.dart';
import 'package:nextreader/features/translation/presentation/translation_sheet.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'test_settings_store.dart';
import 'translation_fixture.dart';

void main() {
  late TestSettingsStore store;
  late TranslationFixture service;
  TranslationReceipt? answer;
  final key = find.byKey(const ValueKey('translation-key'));

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    store = configuredSettings();
    service = TranslationFixture()..current = snapshot();
    answer = null;
  });

  Future<void> tap(WidgetTester tester, String label) async {
    final action = find.text(label);
    await tester.ensureVisible(action);
    await tester.tap(action);
    await tester.pumpAndSettle();
  }

  Future<void> open(
    WidgetTester tester, {
    bool batch = false,
    bool speech = false,
    String language = 'en',
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale(language),
        supportedLocales: AppStrings.supportedLocales,
        localizationsDelegates: AppStrings.delegates,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                answer = await sheet<TranslationReceipt>(
                  context,
                  TranslationSheet(
                    repository: store,
                    service: service,
                    bookId: 3,
                    chapterIndices: batch ? [0, 3, 5] : [if (!speech) 0],
                    title: batch ? null : 'Chapter one',
                    text: batch ? null : 'Dear Sun',
                  ),
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tap(tester, 'Open');
  }

  testWidgets(
    'only an approved chapter and settings revision reach the engine',
    (tester) async {
      tester.view.physicalSize = const Size(320, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await open(tester);
      expect(find.textContaining('https://translator.test'), findsWidgets);
      expect(find.textContaining('Private annotation'), findsNothing);
      expect(service.submissions, isEmpty);
      await tester.enterText(key, 'fake-key');
      expect(service.submissions, isEmpty);
      await tap(tester, 'Translate');
      final request = service.submissions.single;
      expect(request.bookId, 3);
      expect(request.chapterIndices, [0]);
      expect(request.text, 'Dear Sun');
      expect(request.apiKey, 'fake-key');
      expect(request.useGlossary, isTrue);
      expect(request.revision, 8);
      expect(service.results, ['task-1']);
      expect(answer?.text, 'Bonjour Soleil');
      expect(service.actions.single.action, TranslationAction.dismiss);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey('translation.settings.v1'), isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a retry resumes the failed job with the edited key', (
    tester,
  ) async {
    service.current = snapshot(
      status: TranslationTaskStatus.failed,
      issue: TranslationIssue.credentials,
    );
    await open(tester);
    await tap(tester, 'Translate');
    expect(service.submissions, hasLength(1));
    expect(service.actions, isEmpty);
    expect(answer, isNull);
    await tester.enterText(key, 'replacement');
    service.current = snapshot();
    await tap(tester, 'Retry');
    expect(service.submissions, hasLength(1));
    expect(service.actions.first, (
      action: TranslationAction.retry,
      id: 'task-1',
      apiKey: 'replacement',
    ));
    expect(answer?.text, 'Bonjour Soleil');
  });

  testWidgets(
    'a lost result response retries retrieval without resending text',
    (tester) async {
      service.onResult = () async =>
          throw const TranslationFailure(TranslationIssue.unavailable);
      await open(tester);
      await tap(tester, 'Translate');
      expect(answer, isNull);
      expect(find.text('Queue'), findsNothing);
      expect(key, findsNothing);
      expect(
        find.textContaining('without sending the chapter again'),
        findsOneWidget,
      );
      service.onResult = null;
      await tap(tester, 'Retry');
      expect(service.submissions, hasLength(1));
      expect(service.results, ['task-1', 'task-1']);
      expect(service.actions.single.action, TranslationAction.dismiss);
      expect(answer?.text, 'Bonjour Soleil');
    },
  );

  testWidgets('a server change clears the key before a new approval', (
    tester,
  ) async {
    await open(tester);
    await tester.enterText(key, 'private');
    store.settings = configuredSettings(
      revision: 9,
      endpoint: 'https://other.test/translate',
    ).settings;
    service.onSubmit = () async =>
        throw const TranslationFailure(TranslationIssue.stale);
    await tap(tester, 'Translate');
    expect(find.textContaining('https://other.test'), findsWidgets);
    expect(tester.widget<TextField>(key).controller!.text, isEmpty);
    expect(service.submissions, hasLength(1));
    service.onSubmit = null;
    await tap(tester, 'Retry');
    expect(service.submissions.last.apiKey, isEmpty);
    expect(service.submissions.last.revision, 9);
  });

  testWidgets(
    'closing while submission is pending dismisses the late foreground job',
    (tester) async {
      final pending = Completer<TranslationSnapshot>();
      service.onSubmit = () => pending.future;
      await open(tester);
      await tester.ensureVisible(find.text('Translate'));
      await tester.tap(find.text('Translate'));
      await tester.pump();
      await tap(tester, 'Cancel');
      pending.complete(snapshot(status: TranslationTaskStatus.running));
      await tester.pumpAndSettle();
      expect(service.actions.single.action, TranslationAction.dismiss);
      expect(service.actions.single.id, 'task-1');
      expect(service.results, isEmpty);
      expect(answer, isNull);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('live progress stops when the user cancels', (tester) async {
    service.current = snapshot(
      status: TranslationTaskStatus.running,
      done: 1,
      total: 3,
    );
    await open(tester);
    await tester.ensureVisible(find.text('Translate'));
    await tester.tap(find.text('Translate'));
    await tester.pump();
    expect(find.textContaining('1/3'), findsOneWidget);
    await tap(tester, 'Cancel');
    final reads = service.reads;
    await tester.pump(const Duration(seconds: 2));
    expect(service.reads, reads);
    expect(service.actions.single.action, TranslationAction.dismiss);
    expect(answer, isNull);
  });

  testWidgets(
    'background approval sends indices without reading chapter text',
    (tester) async {
      service.current = const TranslationSnapshot(submitted: ['a', 'b', 'c']);
      await open(tester, batch: true);
      expect(service.submissions, isEmpty);
      expect(find.text('Queue translation'), findsOneWidget);
      await tester.enterText(key, 'temporary');
      await tap(tester, 'Queue 3 chapters');
      final request = service.submissions.single;
      expect(request.chapterIndices, [0, 3, 5]);
      expect(request.text, isNull);
      expect(request.apiKey, 'temporary');
      expect(answer?.queued, 3);
      expect(service.actions, isEmpty);
    },
  );

  testWidgets('a single queued chapter also submits indices only', (
    tester,
  ) async {
    service.current = const TranslationSnapshot(submitted: ['queued']);
    await open(tester);
    await tap(tester, 'Queue');
    expect(service.submissions.single.text, isNull);
    expect(service.submissions.single.chapterIndices, [0]);
    expect(answer?.queued, 1);
    expect(service.actions, isEmpty);
  });

  testWidgets('an oversized queue keeps the sheet open with recovery advice', (
    tester,
  ) async {
    service.onSubmit = () async =>
        throw const TranslationFailure(TranslationIssue.tooLarge);
    await open(tester, batch: true);
    await tap(tester, 'Queue 3 chapters');
    final labels = tester.element(find.byType(TranslationSheet)).l10n;
    expect(find.text(labels.translationQueueLimit), findsOneWidget);
    expect(answer, isNull);
    expect(service.submissions, hasLength(1));
  });

  testWidgets('speech translates without attaching to a chapter or queue', (
    tester,
  ) async {
    service.current = snapshot(saved: false);
    await open(tester, speech: true);
    expect(find.text('Queue'), findsNothing);
    await tap(tester, 'Translate');
    expect(service.submissions.single.chapterIndices, isEmpty);
    expect(service.submissions.single.text, 'Dear Sun');
    expect(answer?.text, 'Bonjour Soleil');
    expect(find.text('Could not save this translation.'), findsNothing);
  });

  testWidgets('narrow RTL consent is localized and cancel sends nothing', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await open(tester, batch: true, language: 'fa');
    final context = tester.element(find.byType(TranslationSheet));
    expect(Directionality.of(context), TextDirection.rtl);
    expect(find.text('Queue translation'), findsNothing);
    expect(find.textContaining('https://translator.test'), findsWidgets);
    expect(find.text(context.l10n.translationQueueChapters(3)), findsOneWidget);
    await tap(tester, context.l10n.cancel);
    expect(service.submissions, isEmpty);
    expect(tester.takeException(), isNull);
  });
}
