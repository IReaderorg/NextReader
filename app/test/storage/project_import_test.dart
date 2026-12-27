import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/app_services.dart';
import 'package:nextreader/features/storage/domain/personal_sync.dart';
import 'package:nextreader/features/storage/domain/sync_config.dart';
import 'package:nextreader/features/storage/presentation/community_server.dart';
import 'package:nextreader/features/storage/presentation/personal_panel.dart';
import 'package:nextreader/features/storage/presentation/sync_backup_page.dart';
import 'package:nextreader/l10n/app_strings.dart';

import 'cloud_fixture.dart';
import 'sync_config_fixture.dart';

class _Personal extends Fake implements PersonalSyncStore {
  final saves = <(int, String?)>[];

  @override
  Stream<PersonalSyncState> get changes => const Stream.empty();

  @override
  Future<PersonalSyncState> load() async => const PersonalSyncState(
    revision: 7,
    provider: PersonalProvider.disabled,
    destination: '',
    supabaseUrl: 'https://personal.example',
    webDavUrl: '',
    hasDrive: false,
    connected: false,
    sharedSignIn: false,
    content: SyncContent(
      books: false,
      chapters: false,
      content: false,
      progress: true,
      tracking: false,
      reader: false,
      launch: false,
      changes: false,
      wifi: true,
    ),
    lastSynced: null,
    applied: 0,
    pending: false,
    reader: null,
  );

  @override
  Future<PersonalSyncState> save(
    int revision, {
    String url = '',
    String key = '',
    String? config,
  }) {
    saves.add((revision, config));
    return load();
  }

  @override
  void dispose() {}
}

Future<AppStrings> _mount(
  WidgetTester tester,
  Widget child, {
  double scale = 2,
}) async {
  await tester.binding.setSurfaceSize(const Size(320, 800));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('ar'),
      localizationsDelegates: AppStrings.delegates,
      supportedLocales: AppStrings.supportedLocales,
      builder: (context, page) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: page!,
      ),
      home: child,
    ),
  );
  await tester.pumpAndSettle();
  return tester.element(find.byType(Scaffold).first).l10n;
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Finder _inDialog(String text) =>
    find.descendant(of: find.byType(AlertDialog), matching: find.text(text));

Future<void> _open(WidgetTester tester, String label, String scope) async {
  final button = find.text(label);
  await tester.ensureVisible(button);
  await tester.pumpAndSettle();
  expect(tester.getSemantics(button).label, contains(scope));
  expect(tester.getSemantics(button).label, contains(label));
  await _tap(tester, button);
  final title = _inDialog(scope);
  expect(title, findsOneWidget);
  expect(Directionality.of(tester.element(title)), TextDirection.rtl);
  expect(tester.takeException(), isNull);
}

void main() {
  for (final review in [false, true]) {
    testWidgets(
      'community import distinguishes empty and incomplete settings (review $review)',
      (tester) async {
        final store = SyncConfigFixture(
          state: SyncConfig(revision: 4, requiresReview: review),
        );
        final s = await _mount(
          tester,
          SyncAndBackupPage(store: store, cloudStore: CloudFixture()),
          scale: 1.35,
        );
        expect(
          find.descendant(
            of: find.byType(CommunityServerEditor),
            matching: find.text(s.cloudProjectHint),
          ),
          findsNothing,
        );
        await _open(tester, s.cloudImportConfig, s.communityServerTitle);
        expect(
          _inDialog(review ? s.syncConfigImportReplace : s.cloudImportHint),
          findsOneWidget,
        );
        await _tap(tester, _inDialog(s.cancel));
        expect(store.calls, isEmpty);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'community import identifies replacement and keeps a draft on cancel',
    (tester) async {
      final store = SyncConfigFixture.connected();
      final s = await _mount(
        tester,
        SyncAndBackupPage(store: store, cloudStore: CloudFixture()),
        scale: 1.35,
      );
      final url = find.byKey(const ValueKey('sync-project-url'));
      await tester.ensureVisible(url);
      await tester.enterText(url, 'https://draft.example');
      await tester.pumpAndSettle();
      await _open(tester, s.cloudImportConfig, s.communityServerTitle);
      expect(_inDialog(s.syncConfigImportReplace), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('supabase-import-input')),
        'synthetic community draft',
      );
      await _tap(tester, _inDialog(s.cancel));
      expect(
        tester.widget<TextField>(url).controller!.text,
        'https://draft.example',
      );
      expect(store.calls, isEmpty);
      expect(store.imported, isNull);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'personal import keeps both cancellation points and the dirty guard',
    (tester) async {
      final personal = _Personal();
      final community = SyncConfigFixture();
      final services = AppServices.create(
        personalSync: personal,
        syncConfig: community,
        cloudSync: CloudFixture(),
      );
      addTearDown(services.dispose);
      final s = await _mount(
        tester,
        AppServicesScope(
          services: services,
          child: const Scaffold(
            body: SingleChildScrollView(
              child: PersonalSyncPanel(config: SyncConfig()),
            ),
          ),
        ),
      );
      const draft = 'synthetic personal draft';
      final field = find.byKey(const ValueKey('personal-import'));
      expect(
        tester.getTopLeft(find.text(s.importAction)).dy,
        greaterThan(tester.getBottomLeft(find.text(s.personalCopySql)).dy),
      );
      await _open(tester, s.importAction, s.personalDatabase);
      expect(_inDialog(s.cloudImportHint), findsNothing);
      expect(_inDialog(s.syncConfigImportReplace), findsNothing);
      await tester.enterText(field, draft);
      await _tap(tester, _inDialog(s.cancel));
      expect(personal.saves, isEmpty);
      for (final confirm in [false, true]) {
        await _open(tester, s.importAction, s.personalDatabase);
        await tester.enterText(field, draft);
        await _tap(tester, _inDialog(s.continueAction));
        expect(_inDialog(s.personalChange), findsOneWidget);
        expect(personal.saves, isEmpty);
        await _tap(tester, _inDialog(confirm ? s.save : s.cancel));
      }
      expect(personal.saves, [(7, draft)]);
      expect(community.calls, isEmpty);
      await tester.enterText(
        find.byType(TextField).first,
        'https://edit.example',
      );
      await tester.pumpAndSettle();
      final button = find.ancestor(
        of: find.text(s.importAction),
        matching: find.byWidgetPredicate((widget) => widget is OutlinedButton),
      );
      expect(tester.widget<OutlinedButton>(button).onPressed, isNull);
      expect(find.text(s.libraryCareProjectDraft), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
