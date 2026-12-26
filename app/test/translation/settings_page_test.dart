import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/translation/domain/reading_rules.dart';
import 'package:nextreader/features/translation/domain/translation_settings.dart';
import 'package:nextreader/features/translation/presentation/settings_page.dart';
import 'package:nextreader/l10n/app_strings.dart';

import 'test_settings_store.dart';

class _RuleStore extends TestSettingsStore {
  final writes = <({TextRule entry, int revision})>[];
  RuleIssue? nextIssue;
  bool failLoad = false;

  @override
  Future<TranslationSettings> load() async {
    if (failLoad) throw StateError('private detail');
    return super.load();
  }

  @override
  Future<void> setServer(TranslationServer? server) async {
    final issue = nextIssue;
    nextIssue = null;
    if (issue != null) throw RuleFailure(issue);
    await super.setServer(server);
  }

  @override
  Future<void> putRule(TextRule entry, {required int revision}) async {
    writes.add((entry: entry, revision: revision));
    final issue = nextIssue;
    nextIssue = null;
    if (issue != null) throw RuleFailure(issue, StateError('private detail'));
    await super.putRule(entry, revision: revision);
  }
}

void main() {
  Future<void> tap(WidgetTester tester, Finder finder, {RuleKind? list}) async {
    await tester.pumpAndSettle();
    if (list != null && finder.evaluate().isEmpty) {
      await tester.scrollUntilVisible(
        finder,
        180,
        scrollable: find
            .descendant(
              of: find.byWidgetPredicate(
                (widget) => widget is ReadingRuleList && widget.kind == list,
              ),
              matching: find.byType(Scrollable),
            )
            .first,
      );
    }
    await tester.ensureVisible(finder.first);
    await tester.pumpAndSettle();
    await tester.tap(finder.first);
    await tester.pumpAndSettle();
  }

  Future<void> cleanup(WidgetTester tester) async {
    final labels = tester.element(find.byType(TranslationSettingsPage)).l10n;
    await tap(tester, find.widgetWithText(Tab, labels.suiteCleanup));
    expect(find.text(labels.suiteReplacements), findsOneWidget);
  }

  Future<void> discardConflict(WidgetTester tester, AppStrings labels) async {
    await tap(tester, find.text(labels.close));
    expect(find.text(labels.providerDiscard), findsOneWidget);
    await tap(tester, find.text(labels.readerLeaveUnsaved));
  }

  Future<void> chooseLibreTranslate(WidgetTester tester) async {
    final chip = find.byKey(
      const ValueKey(TranslationProviderKind.libreTranslate),
    );
    await tap(tester, chip);
    expect(tester.widget<ChoiceChip>(chip).selected, isTrue);
  }

  testWidgets('localized filter validation keeps the draft for correction', (
    tester,
  ) async {
    final store = _RuleStore()..nextIssue = RuleIssue.pattern;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('es'),
        supportedLocales: AppStrings.supportedLocales,
        localizationsDelegates: AppStrings.delegates,
        home: TranslationSettingsPage(repository: store),
      ),
    );
    await tester.pumpAndSettle();
    await cleanup(tester);
    expect(find.text('Filtros de contenido'), findsOneWidget);
    await tap(tester, find.text('Filtros de contenido'));
    await tap(tester, find.byTooltip('Añadir filtro de contenido'));
    await tap(tester, find.text('Expresión regular'));
    final source = find.byKey(const ValueKey('rule-source'));
    await tester.enterText(source, '(?=draft)');
    await tap(tester, find.text('Guardar'));
    expect(find.textContaining('referencias inversas'), findsOneWidget);
    expect(find.textContaining('private detail'), findsNothing);
    expect(find.text('(?=draft)'), findsOneWidget);
    expect((await store.load()).rules.entries, isEmpty);
    await tester.enterText(source, '^draft');
    await tap(tester, find.text('Guardar'));
    final item = (await store.load()).rules.entries.single;
    expect(item.source, '^draft');
    expect(item.isRegex, isTrue);
    expect(item.kind, RuleKind.filter);
    expect(item.id, isNotEmpty);
    expect(store.writes.every((write) => write.entry.id.isEmpty), isTrue);
    expect(tester.takeException(), isNull);
  });

  for (final width in [320.0, 1080.0]) {
    testWidgets('manage book and global terms at width $width', (tester) async {
      tester.view.physicalSize = Size(width, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final store = _RuleStore();
      await tester.pumpWidget(
        MaterialApp(
          theme: width > 600 ? ThemeData.dark() : ThemeData.light(),
          builder: (context, child) => Directionality(
            textDirection: width > 600 ? TextDirection.rtl : TextDirection.ltr,
            child: MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(1.7)),
              child: child!,
            ),
          ),
          home: TranslationSettingsPage(
            repository: store,
            bookId: 6,
            bookTitle: 'A long road',
          ),
        ),
      );
      await tester.pumpAndSettle();
      await cleanup(tester);
      await tap(tester, find.text('Add replacement'));
      await tester.enterText(find.byKey(const ValueKey('rule-source')), 'Old');
      await tester.enterText(find.byKey(const ValueKey('rule-target')), 'New');
      await tap(tester, find.text('Save'));
      final saved = (await store.load()).rules;
      expect(saved.entries.single.source, 'Old');
      expect(saved.entries.single.target, 'New');
      expect(saved.entries.single.bookId, 6);
      expect(saved.entries.single.enabled, isTrue);
      expect(store.writes.single.entry.id, isEmpty);
      final labels = tester.element(find.byType(TranslationSettingsPage)).l10n;
      await tap(tester, find.text(labels.activityBackToTop));
      await tap(tester, find.byType(Switch), list: RuleKind.replacement);
      expect((await store.load()).rules.entries.single.enabled, isFalse);
      expect(store.writes.last.revision, saved.revision);
      await tap(tester, find.text(labels.libraryCareGlobalRules));
      expect(find.byType(Switch), findsNothing);
      await tap(tester, find.widgetWithText(Tab, 'Glossary'));
      await tap(tester, find.text(labels.libraryCareGlobalRules));
      await tap(tester, find.text('Add term'));
      await tester.enterText(find.byKey(const ValueKey('rule-source')), 'Yun');
      await tester.enterText(
        find.byKey(const ValueKey('rule-target')),
        'Cloud',
      );
      await tap(tester, find.text('Save'));
      final item = (await store.load()).rules.entries.last;
      expect(item.kind, RuleKind.glossary);
      expect(item.bookId, isNull);
      await tap(tester, find.text(labels.activityBackToTop));
      await tap(tester, find.text('Yun'), list: RuleKind.glossary);
      await tap(tester, find.text('Delete'));
      await tap(tester, find.text('Remove'));
      expect((await store.load()).rules.entries.length, 1);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'a concurrent change reloads the list and keeps the unsaved draft visible',
    (tester) async {
      final store = _RuleStore();
      TextRule rule(String source, {String id = ''}) => TextRule(
        id: id,
        source: source,
        target: 'Current',
        kind: RuleKind.replacement,
      );
      await store.putRule(
        rule('Initial'),
        revision: (await store.load()).rules.revision,
      );
      final original = (await store.load()).rules;
      await tester.pumpWidget(
        MaterialApp(home: TranslationSettingsPage(repository: store)),
      );
      await tester.pumpAndSettle();
      await cleanup(tester);
      await tap(tester, find.text('Initial'), list: RuleKind.replacement);
      await tester.enterText(
        find.byKey(const ValueKey('rule-target')),
        'Draft',
      );
      await store.putRule(
        rule('External change', id: original.entries.single.id),
        revision: original.revision,
      );
      final current = (await store.load()).rules;
      await tap(tester, find.text('Save'));
      expect(store.writes.last.revision, original.revision);
      expect(find.text('Draft'), findsOneWidget);
      expect(find.textContaining('changed elsewhere'), findsOneWidget);
      expect(find.text('Save'), findsNothing);
      await tap(tester, find.text('Review rules'));
      final labels = tester.element(find.byType(TranslationSettingsPage)).l10n;
      final review = find.byType(AlertDialog);
      for (final value in ['External change', 'Draft']) {
        expect(
          find.descendant(
            of: review,
            matching: find.byWidgetPredicate(
              (widget) =>
                  widget is SelectableText &&
                  widget.data?.contains(value) == true,
            ),
          ),
          findsOneWidget,
        );
      }
      await tap(
        tester,
        find.descendant(of: review, matching: find.text(labels.close)),
      );
      expect(find.text('Draft'), findsOneWidget);
      await discardConflict(tester, labels);
      expect(find.text('External change'), findsOneWidget);
      await tap(tester, find.byType(Switch));
      expect(store.writes.last.revision, current.revision);
      expect((await store.load()).rules.entries.single.enabled, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('an unsupported legacy filter stays disabled until corrected', (
    tester,
  ) async {
    final store = _RuleStore();
    await store.putRule(
      const TextRule(
        id: '',
        source: '(?=unsafe)',
        target: '',
        kind: RuleKind.filter,
        isRegex: true,
        enabled: false,
      ),
      revision: (await store.load()).rules.revision,
    );
    await tester.pumpWidget(
      MaterialApp(home: TranslationSettingsPage(repository: store)),
    );
    await tester.pumpAndSettle();
    await cleanup(tester);
    final labels = tester.element(find.byType(TranslationSettingsPage)).l10n;
    await tap(
      tester,
      find.text(labels.categoryRuleSmartCount(labels.readingRuleFilters, 1)),
    );
    store.nextIssue = RuleIssue.pattern;
    await tap(tester, find.byType(Switch));
    expect(find.textContaining('backreferences'), findsOneWidget);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    await tap(tester, find.text('(?=unsafe)'));
    await tester.enterText(find.byKey(const ValueKey('rule-source')), '^fixed');
    await tap(tester, find.text('Save'));
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    await tap(tester, find.byType(Switch));
    final fixed = (await store.load()).rules.entries.single;
    expect(fixed.source, '^fixed');
    expect(fixed.enabled, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'reordering uses the loaded revision and a failed reload can be retried',
    (tester) async {
      final store = _RuleStore();
      for (final source in ['One', 'Two']) {
        await store.putRule(
          TextRule(
            id: '',
            source: source,
            target: 'Term',
            kind: RuleKind.replacement,
          ),
          revision: (await store.load()).rules.revision,
        );
      }
      await tester.pumpWidget(
        MaterialApp(home: TranslationSettingsPage(repository: store)),
      );
      await tester.pumpAndSettle();
      await cleanup(tester);
      final labels = tester.element(find.byType(TranslationSettingsPage)).l10n;
      final first = store.settings.rules.entries.first;
      await tap(
        tester,
        find.descendant(
          of: find.byKey(ValueKey(first.id)),
          matching: find.byTooltip(labels.moreOptions),
        ),
        list: RuleKind.replacement,
      );
      store.failLoad = true;
      await tap(tester, find.text('Move down'));
      expect(find.text('Could not reload the rules.'), findsOneWidget);
      expect(find.textContaining('private detail'), findsNothing);
      store.failLoad = false;
      await tap(tester, find.text('Retry'));
      expect(
        tester.getTopLeft(find.text('Two')).dy,
        lessThan(tester.getTopLeft(find.text('One')).dy),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'conflicting server changes keep a draft and refresh settings on close',
    (tester) async {
      final store = _RuleStore();
      await tester.pumpWidget(
        MaterialApp(home: TranslationSettingsPage(repository: store)),
      );
      await tester.pumpAndSettle();
      await chooseLibreTranslate(tester);
      await tester.enterText(
        find.byKey(const ValueKey('server-url')),
        'https://draft.test',
      );
      await store.setServer(const TranslationServer('https://other.test'));
      store.nextIssue = RuleIssue.stale;
      await tap(tester, find.text('Save'));
      expect(find.text('https://draft.test'), findsOneWidget);
      final labels = tester.element(find.byType(TranslationSettingsPage)).l10n;
      expect(find.text(labels.readingRuleServerConflict), findsOneWidget);
      expect(find.text('Save'), findsNothing);
      await discardConflict(tester, labels);
      expect(find.text('https://other.test'), findsOneWidget);
      expect(find.text('https://draft.test'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'saving translation configuration does not need an API key or content',
    (tester) async {
      final store = _RuleStore()..nextIssue = RuleIssue.invalid;
      await tester.pumpWidget(
        MaterialApp(home: TranslationSettingsPage(repository: store)),
      );
      await tester.pumpAndSettle();
      await chooseLibreTranslate(tester);
      final address = find.byKey(const ValueKey('server-url'));
      await tester.enterText(address, 'http://remote.test');
      await tap(tester, find.text('Save'));
      expect((await store.load()).server, isNull);
      expect(find.textContaining('Check the server URL'), findsOneWidget);
      await tester.enterText(address, 'https://server.test');
      await tap(tester, find.text('Save'));
      expect((await store.load()).server!.endpoint, 'https://server.test');
      expect(tester.takeException(), isNull);
    },
  );
}
