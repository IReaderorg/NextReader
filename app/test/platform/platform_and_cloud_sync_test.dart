import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/bridge/native_library.dart';
import 'package:omnira/features/platform/data/platform_services_impl.dart';
import 'package:omnira/features/platform/platform_services.dart';
import 'package:omnira/features/platform/presentation/platform_controls.dart';
import 'package:omnira/features/storage/data/cloud_sync_store.dart';
import 'package:omnira/features/storage/presentation/sync_backup_page.dart';
import 'package:omnira/features/storage/storage_scope.dart';
import 'package:omnira/features/tracking/presentation/tracking_page.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../storage/cloud_fixture.dart';
import '../storage/sync_config_fixture.dart';
import '../support/manual_downloads.dart';
import '../tracking/tracking_fixture.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('window builders reject invalid targets before opening a window', () {
    final base = Uri.parse('https://reader.invalid/');
    for (final (book, chapter) in [
      (0, 0),
      (1, -1),
      (4294967297, 0),
      (1, 4294967296),
    ]) {
      expect(
        () =>
            AppDeepLink.buildWebWindowUri(base, bookId: book, chapter: chapter),
        throwsRangeError,
      );
      expect(
        () => AppDeepLink.buildWindowArguments(bookId: book, chapter: chapter),
        throwsRangeError,
      );
    }
  });

  test(
    'window links cannot select a different book or chapter on bad input',
    () {
      for (final url in [
        'https://reader.invalid/?book=1&chapter=4294967296',
        'https://reader.invalid/?book=1&chapter=-1',
        'https://reader.invalid/?book=1&chapter=oops',
        'https://reader.invalid/?book=1&book=2',
        'https://reader.invalid/?book=1&chapter=1&chapter=2',
        'omnira://book/0x2',
        'omnira://book/1/2',
        'omnira://book/1?id=2',
        'omnira://reader/1/0?chapter=1',
        'omnira://reader/2/4294967296',
        'omnira://reader?book=3&book=2',
      ]) {
        expect(AppDeepLink.parse(url).isValid, isFalse, reason: url);
      }
      expect(AppDeepLink.parse('omnira://book?id=12').bookId, 12);
      expect(AppDeepLink.parse('omnira://reader/12').chapterIndex, 0);
      expect(AppDeepLink.parse('omnira://reader/12?chapter=5').chapterIndex, 5);
      expect(
        AppDeepLink.parse('omnira://reader?book=12&chapter=0').chapterIndex,
        0,
      );
      expect(
        AppDeepLink.parse('https://reader.invalid/?book=4294967295').bookId,
        4294967295,
      );
    },
  );

  test('AppDeepLink parses omnira:// schemes and web multi-window URIs', () {
    final book = AppDeepLink.parse('omnira://book/42');
    expect(book.kind, DeepLinkKind.book);
    expect(book.bookId, 42);

    final reader = AppDeepLink.parse('omnira://reader/42/5');
    expect(reader.kind, DeepLinkKind.reader);
    expect(reader.bookId, 42);
    expect(reader.chapterIndex, 5);

    final tts = AppDeepLink.parse('omnira://tts');
    expect(tts.kind, DeepLinkKind.tts);
    expect(tts.bookId, isNull);
    expect(tts.chapterIndex, isNull);

    final ttsChapter = AppDeepLink.parse('omnira://tts/42/5');
    expect(ttsChapter.kind, DeepLinkKind.tts);
    expect(ttsChapter.bookId, 42);
    expect(ttsChapter.chapterIndex, 5);

    final ttsDefaultChapter = AppDeepLink.parse('omnira://tts/42');
    expect(ttsDefaultChapter.kind, DeepLinkKind.tts);
    expect(ttsDefaultChapter.bookId, 42);
    expect(ttsDefaultChapter.chapterIndex, 0);

    expect(AppDeepLink.parse('omnira://tts/0/0').isValid, isFalse);
    expect(AppDeepLink.parse('omnira://tts/42/5/extra').isValid, isFalse);

    final oauth = AppDeepLink.parse(
      'omnira://oauth/callback?provider=gdrive&code=xyz&state=abc',
    );
    expect(oauth.kind, DeepLinkKind.oauthCallback);
    expect(oauth.repoUrl, isNull);
    expect(oauth.bookId, isNull);
    expect(
      AppDeepLink.parse('http://127.0.0.1/?oauth=gdrive&error=private').kind,
      DeepLinkKind.oauthCallback,
    );
    expect(
      AppDeepLink.parse('omnira://oauth/callback').kind,
      DeepLinkKind.unknown,
    );

    final repoOk = AppDeepLink.parse(
      'omnira://source/add?repo=https://sources.example.org/index.json',
    );
    expect(repoOk.kind, DeepLinkKind.addRepository);
    expect(repoOk.repoUrl?.host, 'sources.example.org');

    final repoHttp = AppDeepLink.parse(
      'omnira://source/add?repo=http://sources.example.org/index.json',
    );
    expect(repoHttp.kind, DeepLinkKind.addRepository);
    expect(repoHttp.repoUrl?.host, 'sources.example.org');

    final repoInvalid = AppDeepLink.parse(
      'omnira://source/add?repo=ftp://sources.example.org/index.json',
    );
    expect(repoInvalid.isValid, isFalse);

    final webUri = AppDeepLink.buildWebWindowUri(
      Uri.parse(
        'http://127.0.0.1:18799/?oauth=gdrive&code=private#token=private',
      ),
      bookId: 9,
      chapter: 3,
    );
    expect(webUri.toString(), isNot(contains('private')));
    final webParsed = AppDeepLink.parse(webUri.toString());
    expect(webParsed.kind, DeepLinkKind.reader);
    expect(webParsed.bookId, 9);
    expect(webParsed.chapterIndex, 3);
  });

  test(
    'PlatformAutomationSettings quiet hours and persistence work cleanly',
    () async {
      const settings = PlatformAutomationSettings(
        quietHoursEnabled: true,
        quietStartHour: 22,
        quietEndHour: 7,
        backgroundUpdateIntervalHours: 24,
        openBooksInNewWindow: true,
      );
      expect(settings.isQuietAt(23), isTrue);
      expect(settings.isQuietAt(3), isTrue);
      expect(settings.isQuietAt(14), isFalse);

      final store = SharedPreferencesPlatformSettingsStore();
      await store.save(settings);
      final reloaded = await SharedPreferencesPlatformSettingsStore().load();
      expect(reloaded.quietHoursEnabled, isTrue);
      expect(reloaded.backgroundUpdateIntervalHours, 24);
      expect(reloaded.openBooksInNewWindow, isTrue);
    },
  );

  testWidgets(
    'the AniList code exchange is one-way and leaves sync preferences alone',
    (tester) async {
      final preferences = await SharedPreferences.getInstance();
      await preferences.setBool('sync-enabled', false);
      final tracker = TrackingFixture();
      await tester.pumpWidget(
        MaterialApp(
          home: TrackingPage(service: tracker, createBrowser: FakeBrowser.new),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(Finder target) async {
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await tap(find.text('AniList'));
      await tap(find.text('Sign in with your browser'));
      expect(find.text('https://list.example.org/return'), findsOneWidget);
      await tester.enterText(
        find.byKey(const Key('tracker-client')),
        'public-id',
      );
      await tester.enterText(
        find.byKey(const Key('anilist-secret')),
        'sample-secret',
      );
      final code = find.byKey(const Key('anilist-code'));
      expect(tester.widget<TextField>(code).obscureText, isTrue);
      await tester.enterText(code, 'sample-code');
      expect(tracker.calls, isEmpty);
      await tap(find.byKey(const Key('anilist-exchange-btn')));
      expect(tracker.calls, ['aniListCode']);
      expect(tracker.code, 'sample-code');
      expect(tracker.client, 'public-id');
      expect(tracker.secret, 'sample-secret');
      expect(find.textContaining('sample-'), findsNothing);
      expect(preferences.getKeys(), {'sync-enabled'});
      expect(preferences.getBool('sync-enabled'), isFalse);
    },
  );

  test(
    'Rust snapshots reading positions and rejects stale device edits',
    () async {
      // The test runner has no OS keychain plugin. Keep the device key local
      // to this test while exercising the real Rust vault and snapshot store.
      FlutterSecureStorage.setMockInitialValues({});
      final root = await Directory.systemTemp.createTemp('omnira-cloud-');
      addTearDown(() => root.delete(recursive: true));
      final path = '${root.path}/library.db';
      final library = NativeLibrary(database: path);
      addTearDown(library.releaseIdleConnections);
      final store = EngineCloudSyncStore(database: path);
      final initial = await store.load();
      expect(initial.devices.single.isCurrent, isTrue);
      await expectLater(
        store.enqueueSnapshot(initial.revision),
        throwsA(
          isA<CloudException>().having(
            (e) => e.issue,
            'issue',
            CloudIssue.empty,
          ),
        ),
      );
      final book = await library.saveBook('Redwood', 'Rae', [
        (title: 'One', text: 'First'),
        (title: 'Two', text: 'Second'),
      ]);
      await library.position(book.id, 1, .375);
      final queued = await store.enqueueSnapshot(initial.revision);
      expect(queued.queue.single.title, 'Redwood');
      expect(queued.queue.single.chapter, 1);
      expect(queued.queue.single.progress, closeTo(.375, .001));
      final chosen = await store.setStrategy(
        queued.revision,
        CloudStrategy.keepRemote,
      );
      final companion = await store.registerDevice(
        chosen.revision,
        'Desk',
        'Linux',
      );
      final id = companion.devices.singleWhere((d) => !d.isCurrent).id;
      final other = EngineCloudSyncStore(database: path);
      await expectLater(
        other.renameDevice(chosen.revision, id, 'Stale'),
        throwsA(
          isA<CloudException>().having(
            (e) => e.issue,
            'issue',
            CloudIssue.stale,
          ),
        ),
      );
      final renamed = await store.renameDevice(
        companion.revision,
        id,
        'Kitchen',
      );
      await store.revokeDevice(renamed.revision, id);
      final loaded = await other.load();
      expect(loaded.strategy, CloudStrategy.keepRemote);
      expect(loaded.queue.single.title, 'Redwood');
      expect(
        loaded.devices.singleWhere((d) => d.name == 'Kitchen').revoked,
        isTrue,
      );
      await expectLater(
        other.revokeDevice(
          loaded.revision,
          loaded.devices.singleWhere((d) => d.isCurrent).id,
        ),
        throwsA(
          isA<CloudException>().having(
            (e) => e.issue,
            'issue',
            CloudIssue.currentDevice,
          ),
        ),
      );
    },
  );

  testWidgets(
    'the deep link tester clears legacy codes and never renders provider errors',
    (tester) async {
      useManualDownloads(tester);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          home: const Scaffold(
            body: SingleChildScrollView(child: DeepLinkTesterSection()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final field = find.byKey(const ValueKey('deeplink-input'));
      await tester.ensureVisible(field);
      await tester.enterText(
        field,
        'omnira://oauth/callback?provider=gdrive&code=private-code&error=private-error',
      );
      await tester.tap(find.text('Dispatch'));
      await tester.pumpAndSettle();
      expect(find.textContaining('private-code'), findsNothing);
      expect(find.textContaining('private-error'), findsNothing);
      expect(find.textContaining('omnira://oauth/callback'), findsNothing);
    },
  );

  testWidgets(
    'platform links and sync work without changing dormant preferences',
    (tester) async {
      useManualDownloads(tester);
      final platformStore = SharedPreferencesPlatformSettingsStore();
      const previous = PlatformAutomationSettings(
        quietHoursEnabled: true,
        backgroundUpdateIntervalHours: 72,
        openBooksInNewWindow: true,
      );
      await platformStore.save(previous);
      AppDeepLink? received;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: Column(
                children: [
                  const DownloadPolicySection(),
                  DeepLinkTesterSection(onDeepLink: (link) => received = link),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('OS Notification Settings'), findsOneWidget);
      expect(find.text('Downloads can use mobile data'), findsOneWidget);
      expect(find.byType(SwitchListTile), findsNothing);
      expect(find.byType(ChoiceChip), findsNothing);

      await tester.ensureVisible(find.text('Dispatch'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Dispatch'));
      await tester.pumpAndSettle();
      expect(received?.kind, DeepLinkKind.book);
      expect(received?.bookId, 1);
      expect((await platformStore.load()).toJson(), previous.toJson());

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          home: SyncAndBackupPage(
            store: SyncConfigFixture(),
            cloudStore: CloudFixture(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('Queue snapshot'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(find.text('Queue snapshot'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Queue snapshot'));
      await tester.pumpAndSettle();
      expect(find.textContaining('1 queued'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text('Trusted Devices'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Trusted Devices'), findsOneWidget);
    },
  );
}
