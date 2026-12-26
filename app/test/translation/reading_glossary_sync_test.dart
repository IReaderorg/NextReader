import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/app_services.dart';
import 'package:nextreader/features/community/community_services.dart';
import 'package:nextreader/features/storage/domain/sync_config.dart';
import 'package:nextreader/features/translation/domain/reading_rules.dart';
import 'package:nextreader/features/translation/domain/translation_settings.dart';
import 'package:nextreader/features/translation/presentation/settings_page.dart';
import 'package:nextreader/l10n/app_strings.dart';

import '../storage/sync_config_fixture.dart';
import 'test_settings_store.dart';

const _destination = 'https://auth.example.org';
const _configured = SyncConfig(
  configured: true,
  revision: 17,
  singleUrl: 'https://single.example.org',
  authUrl: _destination,
  hasOverrides: true,
);

class _Glossary extends Fake implements CommunityRepository {
  final calls = <(int, int, String)>[];
  CommunityIssue? problem;
  int uploaded = 1;

  @override
  Future<int> syncReadingGlossary({
    required int revision,
    required int configRevision,
    required String approvedUrl,
  }) async {
    calls.add((revision, configRevision, approvedUrl));
    if (problem case final issue?) {
      throw CommunityBackendException(issue, operation: 'private-operation');
    }
    return uploaded;
  }
}

class _ReviewedGlossary extends _Glossary implements ReviewedGlossarySync {
  _ReviewedGlossary(this.rules);

  final ReadingRules rules;
  final previews = <(int, int, String)>[];
  final uploads = <(int, int, String, String)>[];
  final selections = <List<String>>[];

  @override
  Future<GlossaryUploadReview?> reviewReadingGlossary({
    required int revision,
    required int configRevision,
    required String approvedUrl,
  }) async {
    previews.add((revision, configRevision, approvedUrl));
    return (
      account: 'Fixture Reader',
      approval: 'review-${previews.length}',
      terms: [
        for (final rule in rules.entries)
          (
            id: rule.id,
            enabled: rule.enabled,
            bookKey: 'global',
            bookTitle: '',
            sourceTerm: rule.source,
            targetTerm: rule.target,
            termType: rule.type.name,
            notes: rule.note,
          ),
      ],
    );
  }

  @override
  Future<int> uploadReviewedGlossary({
    required int revision,
    required int configRevision,
    required String approvedUrl,
    required String approval,
    required List<String> selected,
  }) async {
    uploads.add((revision, configRevision, approvedUrl, approval));
    selections.add(List.of(selected));
    return selected.length;
  }
}

class _LocalRules extends TestSettingsStore {
  _LocalRules()
    : super(
        TranslationSettings(
          ReadingRules(const [
            TextRule(
              id: 'term',
              source: 'Personal text',
              target: 'Private translation',
              kind: RuleKind.glossary,
              note: 'Private notes',
              enabled: false,
            ),
          ], revision: 31),
          null,
        ),
      );
  int loads = 0;
  @override
  Future<TranslationSettings> load() {
    loads++;
    return super.load();
  }
}

Future<AppStrings> _mount(
  WidgetTester tester,
  _Glossary community, {
  SyncConfig config = _configured,
  _LocalRules? local,
}) async {
  await tester.pumpWidget(
    AppServicesScope(
      services: AppServices.create(
        community: community,
        syncConfig: SyncConfigFixture(state: config),
      ),
      child: MaterialApp(
        locale: const Locale('es'),
        localizationsDelegates: AppStrings.delegates,
        supportedLocales: AppStrings.supportedLocales,
        home: TranslationSettingsPage(repository: local ?? _LocalRules()),
      ),
    ),
  );
  await tester.pumpAndSettle();
  final labels = tester.element(find.byType(TranslationSettingsPage)).l10n;
  await _tap(tester, find.text(labels.glossary));
  return labels;
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'cancelling selected terms sends nothing and a new review uploads only its selection',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(540, 1080));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final local = _LocalRules();
      await local.putRule(
        const TextRule(
          id: '',
          kind: RuleKind.glossary,
          source: 'Maple',
          target: 'Arce',
          note: 'Tree name',
        ),
        revision: 31,
      );
      final rules = local.settings.rules;
      final service = _ReviewedGlossary(rules);
      final s = await _mount(tester, service, local: local);
      final dialog = find.byType(Dialog);
      Finder inside(Finder item) => find.descendant(of: dialog, matching: item);
      final upload = inside(find.text(s.cloudUpload));

      Future<void> review() async {
        await _tap(tester, find.text(s.readingRuleSync));
        final rows = inside(find.byType(CheckboxListTile));
        expect(rows, findsNWidgets(2));
        for (final row in tester.widgetList<CheckboxListTile>(rows)) {
          expect(row.value, isFalse);
        }
        await _tap(tester, inside(find.byKey(ValueKey(rules.entries.last.id))));
        await _tap(
          tester,
          inside(find.text(s.libraryCareGlossaryReviewSelected)),
        );
        expect(inside(find.text(_destination)), findsOneWidget);
        expect(inside(find.textContaining('Fixture Reader')), findsOneWidget);
        expect(inside(find.text(s.libraryCareGlossaryConsent)), findsOneWidget);
        for (final value in ['Maple', 'Arce', 'Tree name']) {
          expect(inside(find.textContaining(value)), findsOneWidget);
        }
        for (final value in [
          'Personal text',
          'Private notes',
          'Private translation',
        ]) {
          expect(inside(find.textContaining(value)), findsNothing);
        }
        expect(upload, findsOneWidget);
        expect(service.calls, isEmpty);
        expect(service.uploads, isEmpty);
      }

      await review();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await _tap(tester, inside(find.byType(CloseButton)));
      expect(dialog, findsNothing);
      expect(service.calls, isEmpty);
      expect(service.uploads, isEmpty);
      expect(local.settings.rules, same(rules));

      await review();
      await _tap(tester, upload);
      final request = (rules.revision, 17, _destination);
      expect(service.previews, [request, request]);
      expect(service.uploads, [(rules.revision, 17, _destination, 'review-2')]);
      expect(service.selections.single, [rules.entries.last.id]);
      expect(service.calls, isEmpty);
      expect(find.text(s.readingRuleSyncResult(1)), findsOneWidget);
    },
  );

  testWidgets(
    'a private upload names the actual auth project and requires fresh approval',
    (tester) async {
      final service = _Glossary();
      final s = await _mount(tester, service);
      final sync = find.text(s.readingRuleSync);
      await _tap(tester, sync);
      final dialog = find.byType(AlertDialog);
      expect(dialog, findsOneWidget);
      expect(
        find.descendant(
          of: dialog,
          matching: find.text(
            [
              s.libraryCareGlossaryUpgrade,
              s.readingRuleSyncConfirm(_destination),
              s.libraryCareGlossaryTotal(1),
            ].join('\n\n'),
          ),
        ),
        findsOneWidget,
      );
      // The editor underneath the dialog still contains the user's terms.
      for (final sensitive in [
        'https://single.example.org',
        'Private notes',
        'Personal text',
        'Private translation',
      ]) {
        expect(
          find.descendant(of: dialog, matching: find.textContaining(sensitive)),
          findsNothing,
        );
      }
      expect(service.calls, isEmpty);
      await _tap(tester, find.text(s.cancel));
      expect(service.calls, isEmpty);
      await _tap(tester, sync);
      await _tap(tester, find.text(s.libraryCareGlossaryUploadAll));
      expect(service.calls, [(31, 17, _destination)]);
      expect(find.text('Se subió 1 término del glosario.'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('an unresolved project has no upload action', (tester) async {
    final service = _Glossary();
    final s = await _mount(
      tester,
      service,
      config: const SyncConfig(requiresReview: true, authUrl: _destination),
    );
    await _tap(tester, find.text(s.readingRuleSync));
    expect(find.text(s.syncConfigReview), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(service.calls, isEmpty);
  });

  testWidgets(
    'an empty glossary reports no uploads and skips reading the account',
    (tester) async {
      final service = _Glossary()..uploaded = 0;
      final s = await _mount(tester, service);
      await _tap(tester, find.text(s.readingRuleSync));
      await _tap(tester, find.text(s.libraryCareGlossaryUploadAll));
      expect(find.text(s.readingRuleSyncResult(0)), findsOneWidget);
      expect(service.calls, hasLength(1));
    },
  );

  for (final issue in [
    CommunityIssue.stale,
    CommunityIssue.conflict,
    CommunityIssue.partial,
    CommunityIssue.origin,
  ]) {
    testWidgets('a ${issue.name} upload is localized and never replayed', (
      tester,
    ) async {
      final local = _LocalRules();
      final service = _Glossary()..problem = issue;
      final s = await _mount(tester, service, local: local);
      await _tap(tester, find.text(s.readingRuleSync));
      await _tap(tester, find.text(s.libraryCareGlossaryUploadAll));
      final message = switch (issue) {
        CommunityIssue.stale => s.readingRuleSyncStale,
        CommunityIssue.conflict => s.readingRuleSyncConflict,
        CommunityIssue.partial => s.readingRuleSyncPartial,
        _ => s.syncConfigOrigin,
      };
      expect(find.text(message), findsOneWidget);
      expect(find.textContaining('private-operation'), findsNothing);
      expect(service.calls, hasLength(1));
      expect(local.loads, issue == CommunityIssue.stale ? 2 : 1);
      expect(local.settings.rules.entries.single.note, 'Private notes');
      expect(tester.takeException(), isNull);
    });
  }
}
