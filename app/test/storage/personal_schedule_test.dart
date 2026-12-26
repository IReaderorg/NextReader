import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/app_services.dart';
import 'package:nextreader/features/storage/domain/personal_sync.dart';
import 'package:nextreader/features/storage/presentation/personal_schedule.dart';
import 'package:nextreader/l10n/app_strings.dart';

class _LaunchStore extends Fake implements PersonalSyncStore {
  _LaunchStore(this.failures);

  final List<PersonalIssue> failures;
  final attempts = <SyncTrigger>[];
  int revision = 1;
  int loads = 0;
  String destination = 'drive';

  @override
  Stream<PersonalSyncState> get changes => const Stream.empty();

  @override
  Future<PersonalSyncState> load() async {
    loads++;
    return PersonalSyncState(
      revision: revision,
      provider: PersonalProvider.drive,
      destination: destination,
      supabaseUrl: '',
      webDavUrl: '',
      hasDrive: true,
      connected: true,
      sharedSignIn: false,
      content: const SyncContent(
        books: false,
        chapters: false,
        content: false,
        progress: true,
        tracking: false,
        reader: false,
        launch: true,
        changes: false,
        wifi: true,
      ),
      lastSynced: null,
      applied: 0,
      pending: false,
      reader: null,
    );
  }

  @override
  Future<PersonalSyncState> sync(
    PersonalSyncState current,
    SyncTrigger trigger,
    ReaderSnapshot? reader,
  ) async {
    attempts.add(trigger);
    if (failures.isNotEmpty) {
      throw PersonalFailure(failures.removeAt(0), 'sync');
    }
    return current;
  }

  @override
  void dispose() {}
}

Future<String> _launch(WidgetTester tester, _LaunchStore store) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  final services = AppServices.create(personalSync: store);
  addTearDown(services.dispose);
  await tester.pumpWidget(
    AppServicesScope(
      services: services,
      child: MaterialApp(
        home: Scaffold(
          body: PersonalSyncSchedule(
            onChanged: () => fail('No changes were applied'),
            child: const SizedBox.shrink(),
          ),
        ),
      ),
    ),
  );
  final error = tester
      .element(find.byType(PersonalSyncSchedule))
      .l10n
      .personalAutomaticError;
  await tester.pump(const Duration(seconds: 4));
  expect(store.attempts, [SyncTrigger.launch]);
  return error;
}

void main() {
  testWidgets('launch-only sync retries transient failures and then stops', (
    tester,
  ) async {
    final store = _LaunchStore([PersonalIssue.busy, PersonalIssue.network]);
    final error = await _launch(tester, store);
    await tester.pump(const Duration(seconds: 299));
    expect(store.attempts, [SyncTrigger.launch]);
    await tester.pump(const Duration(seconds: 1));
    expect(store.attempts, [SyncTrigger.launch, SyncTrigger.launch]);
    await tester.pump(const Duration(minutes: 5));
    expect(store.attempts, List.filled(3, SyncTrigger.launch));
    expect(find.text(error), findsNothing);
    await tester.pump(const Duration(minutes: 15));
    expect(store.loads, 3);
  });

  testWidgets('a new revision cannot inherit the pending launch retry', (
    tester,
  ) async {
    final store = _LaunchStore([PersonalIssue.network]);
    await _launch(tester, store);
    store.revision++;
    await tester.pump(const Duration(minutes: 5));
    expect(store.loads, 2);
    expect(store.attempts, [SyncTrigger.launch]);
  });

  testWidgets('a changed destination cannot inherit a launch retry', (
    tester,
  ) async {
    final store = _LaunchStore([PersonalIssue.busy]);
    await _launch(tester, store);
    store.destination = 'another drive';
    await tester.pump(const Duration(minutes: 5));
    expect(store.loads, 2);
    expect(store.attempts, [SyncTrigger.launch]);
  });

  testWidgets('leaving the foreground cancels a launch retry', (tester) async {
    final store = _LaunchStore([PersonalIssue.network]);
    await _launch(tester, store);
    final lifecycle = tester.binding.handleAppLifecycleStateChanged;
    lifecycle(AppLifecycleState.paused);
    await tester.pump(const Duration(minutes: 5));
    expect(store.loads, 1);
    lifecycle(AppLifecycleState.resumed);
    await tester.pump(const Duration(seconds: 4));
    expect(store.loads, 2);
    expect(store.attempts, [SyncTrigger.launch]);
  });

  testWidgets('launch-only sync reports exhausted retries and stops', (
    tester,
  ) async {
    final store = _LaunchStore(
      List.filled(3, PersonalIssue.network, growable: true),
    );
    final error = await _launch(tester, store);
    await tester.pump(const Duration(minutes: 5));
    await tester.pump(const Duration(minutes: 5));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text(error), findsOneWidget);
    await tester.pump(const Duration(minutes: 10));
    expect(store.attempts, List.filled(3, SyncTrigger.launch));
  });
}
