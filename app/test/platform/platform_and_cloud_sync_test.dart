import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/bridge/native_library.dart';
import 'package:nextreader/features/platform/data/platform_services_impl.dart';
import 'package:nextreader/features/platform/platform_services.dart';
import 'package:nextreader/features/platform/presentation/platform_settings_page.dart';
import 'package:nextreader/features/storage/data/cloud_sync_store.dart';
import 'package:nextreader/features/storage/data/sync_config_store.dart';
import 'package:nextreader/features/storage/presentation/sync_backup_page.dart';
import 'package:nextreader/features/storage/storage_scope.dart';
import 'package:nextreader/features/tracking/data/authorization.dart';
import 'package:nextreader/features/tracking/data/tracker_http.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../storage/cloud_fixture.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'AppDeepLink parses nextreader:// schemes and web multi-window URIs',
    () {
      final book = AppDeepLink.parse('nextreader://book/42');
      expect(book.kind, DeepLinkKind.book);
      expect(book.bookId, 42);

      final reader = AppDeepLink.parse('nextreader://reader/42/5');
      expect(reader.kind, DeepLinkKind.reader);
      expect(reader.bookId, 42);
      expect(reader.chapterIndex, 5);

      final oauth = AppDeepLink.parse(
        'nextreader://oauth/callback?provider=gdrive&code=xyz&state=abc',
      );
      expect(oauth.kind, DeepLinkKind.oauthCallback);
      expect(oauth.repoUrl, isNull);
      expect(oauth.bookId, isNull);
      expect(
        AppDeepLink.parse('http://127.0.0.1/?oauth=gdrive&error=private').kind,
        DeepLinkKind.oauthCallback,
      );
      expect(
        AppDeepLink.parse('nextreader://oauth/callback').kind,
        DeepLinkKind.unknown,
      );

      final repoOk = AppDeepLink.parse(
        'nextreader://source/add?repo=https://sources.example.org/index.json',
      );
      expect(repoOk.kind, DeepLinkKind.addRepository);
      expect(repoOk.repoUrl?.host, 'sources.example.org');

      final repoInsecure = AppDeepLink.parse(
        'nextreader://source/add?repo=http://sources.example.org/index.json',
      );
      expect(repoInsecure.isValid, isFalse);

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
    },
  );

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

  test(
    'Tracker OAuth exchange and refresh remain independent from Drive',
    () async {
      // Real Tracker OAuth token exchange & refresh (MAL, AniList, Kitsu).
      final trackerHttp = TrackerHttp(
        createClient: () => MockClient((req) async {
          if (req.url.host == 'myanimelist.net') {
            return http.Response(
              jsonEncode({
                'access_token': 'mal_access_token_123456',
                'refresh_token': 'mal_refresh_token_123456',
                'expires_in': 2592000,
              }),
              200,
            );
          }
          if (req.url.host == 'anilist.co') {
            return http.Response(
              jsonEncode({
                'access_token': 'al_access_token_123456',
                'expires_in': 31536000,
              }),
              200,
            );
          }
          if (req.url.host == 'kitsu.app') {
            return http.Response(
              jsonEncode({
                'access_token': 'kitsu_access_token_123456',
                'refresh_token': 'kitsu_refresh_token_123456',
                'expires_in': 2592000,
              }),
              200,
            );
          }
          return http.Response('{}', 404);
        }),
      );
      final malRef = await MalGrant.refresh(
        trackerHttp,
        clientId: 'mal-client-id',
        refreshToken: 'old_refresh_token_12345',
      );
      expect(malRef.accessToken, 'mal_access_token_123456');

      final alTok = await AniListGrant.exchange(
        trackerHttp,
        clientId: '12345',
        clientSecret: 'secret-val',
        code: 'anilist_auth_code_12345',
        redirectUri: 'nextreader://oauth/callback',
      );
      expect(alTok.accessToken, 'al_access_token_123456');

      final kitsuTok = await KitsuGrant.signIn(
        trackerHttp,
        username: 'reader@example.org',
        password: 'secret',
      );
      expect(kitsuTok.accessToken, 'kitsu_access_token_123456');
      final kitsuRef = await KitsuGrant.refresh(
        trackerHttp,
        refreshToken: kitsuTok.refreshToken,
      );
      expect(kitsuRef.accessToken, 'kitsu_access_token_123456');
    },
  );

  test(
    'Rust snapshots reading positions and rejects stale device edits',
    () async {
      final root = await Directory.systemTemp.createTemp('nextreader-cloud-');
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
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          home: PlatformSettingsPage(
            store: SharedPreferencesPlatformSettingsStore(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final field = find.byKey(const ValueKey('deeplink-input'));
      await tester.ensureVisible(field);
      await tester.enterText(
        field,
        'nextreader://oauth/callback?provider=gdrive&code=private-code&error=private-error',
      );
      await tester.tap(find.text('Dispatch'));
      await tester.pumpAndSettle();
      expect(find.textContaining('private-code'), findsNothing);
      expect(find.textContaining('private-error'), findsNothing);
      expect(find.textContaining('nextreader://oauth/callback'), findsNothing);
    },
  );

  testWidgets(
    'PlatformSettingsPage and SyncAndBackupPage render and persist new controls',
    (tester) async {
      final platformStore = SharedPreferencesPlatformSettingsStore();
      AppDeepLink? received;

      await tester.pumpWidget(
        MaterialApp(
          home: PlatformSettingsPage(
            store: platformStore,
            onDeepLink: (link) => received = link,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('OS Notification Settings'), findsOneWidget);
      expect(find.text('Background Downloads & Lifecycle'), findsOneWidget);

      await tester.ensureVisible(find.text('Dispatch'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Dispatch'));
      await tester.pumpAndSettle();
      expect(received?.kind, DeepLinkKind.book);
      expect(received?.bookId, 1);

      final prefs = await SharedPreferences.getInstance();
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          home: SyncAndBackupPage(
            store: SharedPreferencesSyncConfigStore(prefs),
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
