import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/library/domain/library.dart';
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
import 'package:nextreader/platform/cloud_credentials.dart';
import 'package:nextreader/preview.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _TestRestorableLibrary extends PreviewLibrary
    implements RestorableBackupArchive {
  List<int>? lastRestoredBytes;

  @override
  Future<Uint8List> backupBytes() async =>
      Uint8List.fromList([0x4E, 0x52, 0x42, 0x31]);

  @override
  Future<BackupReport?> restoreBytes(
    String name,
    List<int> bytes,
    Future<bool> Function(BackupReport) approve,
  ) async {
    const report = (
      added: 2,
      duplicates: 1,
      unavailable: 0,
      quotes: 0,
      reviews: 0,
      translations: 0,
      warnings: <BackupNotice>[],
    );
    if (!await approve(report)) return null;
    lastRestoredBytes = bytes;
    return report;
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  for (final replaceAccount in [false, true]) {
    test(
      'a late Drive refresh cannot undo ${replaceAccount ? 'a new login' : 'disconnect'}',
      () async {
        final started = Completer<void>();
        final pending = Completer<http.Response>();
        final store = SharedPreferencesCloudSyncStore(
          client: MockClient((request) async {
            started.complete();
            return pending.future;
          }),
        );
        await store.saveGoogleOAuthConfig(clientId: 'client');
        await store.saveGoogleAccessToken(
          accessToken: 'old',
          refreshToken: 'old-refresh',
        );
        final refreshing = store.refreshGoogleDriveToken();
        await started.future.timeout(const Duration(seconds: 3));
        final other = SharedPreferencesCloudSyncStore();
        await other.disconnectGoogleDrive();
        if (replaceAccount) {
          await other.saveGoogleAccessToken(
            accessToken: 'new',
            refreshToken: 'new-refresh',
          );
        }
        final expected = await cloudVault.read(driveCredentialKey);
        pending.complete(http.Response('{"access_token":"rotated"}', 200));
        final result = await refreshing;
        expect(await cloudVault.read(driveCredentialKey), expected);
        for (final state in [result, await other.load()]) {
          expect(state.oauth.googleConnected, replaceAccount);
          expect(state.oauth.hasGoogleAccessToken, replaceAccount);
          expect(state.oauth.hasGoogleRefreshToken, replaceAccount);
        }
      },
    );
  }

  test('Drive retains the refresh token on a temporary error and clears revoked credentials', () async {
    var unavailable = true;
    final store = SharedPreferencesCloudSyncStore(
      client: MockClient(
        (_) async => unavailable
            ? http.Response('', 503)
            : http.Response('{"error":"invalid_grant"}', 400),
      ),
    );
    await store.saveGoogleOAuthConfig(clientId: 'client');
    await store.saveGoogleAccessToken(
      accessToken: 'expired',
      refreshToken: 'retryable',
    );
    final original = await cloudVault.read(driveCredentialKey);
    await expectLater(store.refreshGoogleDriveToken(), throwsFormatException);
    expect(await cloudVault.read(driveCredentialKey), original);
    unavailable = false;
    final state = await store.refreshGoogleDriveToken();
    expect(await cloudVault.read(driveCredentialKey), isNull);
    expect(state.oauth.googleConnected, isFalse);
    expect(state.oauth.hasGoogleAccessToken, isFalse);
    expect(state.oauth.hasGoogleRefreshToken, isFalse);
    expect((await store.load()).oauth.googleConnected, isFalse);
  });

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
      expect(oauth.oauthProvider, 'gdrive');
      expect(oauth.oauthCode, 'xyz');
      expect(oauth.oauthState, 'abc');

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
        Uri.parse('http://127.0.0.1:18799/'),
        bookId: 9,
        chapter: 3,
      );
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
    'Supabase sync queue pushes updates, detects conflicts, and resolves them',
    () async {
      final pushed = <Map<String, Object?>>[];
      final client = MockClient((request) async {
        expect(request.headers['apikey'], 'anon-secret');
        expect(request.url.path, '/rest/v1/reading_progress');
        if (request.method == 'GET') {
          return http.Response(
            jsonEncode([
              {
                'user_id': 'device-current',
                'book_id': '2',
                'last_chapter_slug': 'Remote ch 15',
                'last_scroll_position': 0.5,
                'updated_at': 9000,
              },
            ]),
            200,
          );
        }
        if (request.method == 'POST') {
          pushed.add(jsonDecode(request.body) as Map<String, Object?>);
          return http.Response('[]', 201);
        }
        return http.Response('Method not allowed', 405);
      });

      final store = SharedPreferencesCloudSyncStore(
        client: client,
        nowMs: () => 5000,
      );
      await store.enqueue(
        const SyncQueueItem(
          id: 'q1',
          entityType: 'book',
          entityId: '1',
          summary: 'Local ch 4',
          updatedAtMs: 5000,
        ),
      );
      await store.enqueue(
        const SyncQueueItem(
          id: 'q2',
          entityType: 'book',
          entityId: '2',
          summary: 'Local ch 10',
          updatedAtMs:
              4000, // older than remote 9000 -> conflict under mergeLatest!
        ),
      );

      final synced = await store.runSupabaseSync(
        supabaseUrl: 'https://demo.supabase.co',
        supabaseAnonKey: 'anon-secret',
      );
      expect(pushed, hasLength(1));
      expect(pushed.single['book_id'], '1');
      expect(synced.conflicts, hasLength(1));
      expect(synced.conflicts.single.entityId, '2');

      final resolved = await store.resolveConflict(
        synced.conflicts.single.id,
        'remote',
      );
      expect(resolved.conflicts, isEmpty);
    },
  );

  test('Google Drive OAuth CSRF verification, Drive HTTP client, and Trusted Devices work', () async {
    final store = SharedPreferencesCloudSyncStore(nowMs: () => 10000);
    final initial = await store.load();
    expect(initial.devices, hasLength(1));
    expect(initial.devices.single.isCurrent, isTrue);

    // Register & revoke companion device; active device cannot self-revoke.
    final withCompanion = await store.registerDevice(
      name: 'Pixel 9',
      platform: 'Android',
    );
    expect(withCompanion.activeDeviceCount, 2);
    await expectLater(
      () => store.revokeDevice(initial.devices.single.id),
      throwsA(isA<FormatException>()),
    );
    final revoked = await store.revokeDevice(withCompanion.devices.last.id);
    expect(revoked.activeDeviceCount, 1);

    // Google Drive OAuth CSRF state validation.
    await store.saveGoogleOAuthConfig(
      clientId: 'client-123.apps.googleusercontent.com',
    );
    final started = await store.beginGoogleOAuth();
    final stateToken = started.oauth.pendingStateToken;
    expect(stateToken, isNotEmpty);
    expect(
      started.oauth.buildGoogleDriveAuthUri()?.host,
      'accounts.google.com',
    );

    await expectLater(
      () => store.completeOAuthCallback(
        'nextreader://oauth/callback?code=ok&state=wrong',
      ),
      throwsA(isA<FormatException>()),
    );
    final connected = await store.completeOAuthCallback(
      'nextreader://oauth/callback?code=authcode&state=$stateToken',
    );
    expect(connected.oauth.googleConnected, isTrue);

    // Google Drive OAuth exchange/refresh + appDataFolder list/upload/download/delete.
    final driveClient = GoogleDriveBackupClient(
      client: MockClient((req) async {
        if (req.url.host == 'oauth2.googleapis.com' &&
            req.url.path == '/token') {
          return http.Response(
            jsonEncode({
              'access_token': 'google-access-tok',
              'refresh_token': 'google-refresh-tok',
              'expires_in': 3600,
            }),
            200,
          );
        }
        if (req.method == 'POST' && req.url.path == '/upload/drive/v3/files') {
          expect(req.url.queryParameters['uploadType'], 'multipart');
          expect(req.headers['Content-Type'], startsWith('multipart/related'));
          return http.Response(jsonEncode({'id': 'drive-file-99'}), 200);
        }
        if (req.method == 'GET' &&
            req.url.path == '/drive/v3/files/drive-file-99') {
          expect(req.url.queryParameters['alt'], 'media');
          return http.Response.bytes([78, 82, 66, 1], 200);
        }
        if (req.method == 'DELETE' &&
            req.url.path == '/drive/v3/files/drive-file-99') {
          return http.Response('', 204);
        }
        expect(req.url.queryParameters['spaces'], 'appDataFolder');
        return http.Response(
          jsonEncode({
            'files': [
              {'id': 'file-1', 'name': 'NextReader-2026.nrb'},
            ],
          }),
          200,
        );
      }),
    );
    final exchanged = await driveClient.exchangeAuthCode(
      clientId: 'client-123',
      code: 'authcode',
      redirectUri: CloudOAuthState.callbackUri,
    );
    expect(exchanged.accessToken, 'google-access-tok');
    final refreshed = await driveClient.refreshAccessToken(
      clientId: 'client-123',
      refreshToken: exchanged.refreshToken,
    );
    expect(refreshed.accessToken, 'google-access-tok');
    final uploadedId = await driveClient.uploadAppDataBackup(
      accessToken: exchanged.accessToken,
      fileName: 'NextReader-2026.nrb',
      bytes: const [78, 82, 66, 1],
    );
    expect(uploadedId, 'drive-file-99');
    final downloaded = await driveClient.downloadAppDataBackup(
      accessToken: exchanged.accessToken,
      fileId: uploadedId,
    );
    expect(downloaded, [78, 82, 66, 1]);
    await driveClient.deleteAppDataBackup(
      accessToken: exchanged.accessToken,
      fileId: uploadedId,
    );
    final files = await driveClient.listAppDataBackups('token-xyz');
    expect(files.single.name, 'NextReader-2026.nrb');

    // Full Supabase synced_books + sync_manifest upload.
    final syncCalls = <String>[];
    final libSyncStore = SharedPreferencesCloudSyncStore(
      nowMs: () => 20000,
      client: MockClient((req) async {
        syncCalls.add('${req.method} ${req.url.path}');
        return http.Response('[]', req.method == 'POST' ? 201 : 200);
      }),
    );
    final libSynced = await libSyncStore.syncLibraryToSupabase(
      supabaseUrl: 'https://lib.supabase.co',
      supabaseAnonKey: 'anon-lib',
      books: const [
        SyncedBookPayload(
          bookId: '42',
          sourceId: 1,
          title: 'Dune',
          bookUrl: 'nextreader://book/42',
        ),
      ],
      manifestJson: '{"version":1,"books":[]}',
    );
    expect(syncCalls, contains('POST /rest/v1/synced_books'));
    expect(syncCalls, contains('POST /rest/v1/sync_manifest'));
    expect(libSynced.lastResultMessage, contains('Synced 1 library book'));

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
  });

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
            cloudStore: SharedPreferencesCloudSyncStore(),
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

  testWidgets(
    'SyncAndBackupPage Google Drive .nrb upload, list, restore, and delete UI',
    (tester) async {
      final prefs = await SharedPreferences.getInstance();
      final uploaded = <int>[];
      var deleted = false;
      final mockClient = MockClient((req) async {
        if (req.url.path == '/upload/drive/v3/files' && req.method == 'POST') {
          uploaded.addAll(req.bodyBytes);
          return http.Response(jsonEncode({'id': 'drv-ui-1'}), 200);
        }
        if (req.url.path == '/drive/v3/files' && req.method == 'GET') {
          return http.Response(
            jsonEncode({
              'files': [
                {'id': 'drv-ui-1', 'name': 'NextReader-cloud.nrb'},
              ],
            }),
            200,
          );
        }
        if (req.url.path == '/drive/v3/files/drv-ui-1' && req.method == 'GET') {
          return http.Response.bytes([0x4E, 0x52, 0x42, 0x31], 200);
        }
        if (req.url.path == '/drive/v3/files/drv-ui-1' &&
            req.method == 'DELETE') {
          deleted = true;
          return http.Response('', 204);
        }
        return http.Response('unexpected ${req.method} ${req.url}', 404);
      });

      final cloud = SharedPreferencesCloudSyncStore(client: mockClient);
      await cloud.saveGoogleAccessToken(accessToken: 'ya29.ui-test-token');
      final library = _TestRestorableLibrary();
      var changedCalls = 0;

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppStrings.delegates,
          supportedLocales: AppStrings.supportedLocales,
          home: SyncAndBackupPage(
            store: SharedPreferencesSyncConfigStore(prefs),
            cloudStore: cloud,
            library: library,
            onChanged: () => changedCalls++,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('drive-upload-nrb-btn')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey('drive-upload-nrb-btn')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('drive-upload-nrb-btn')));
      await tester.pumpAndSettle();
      expect(uploaded, isNotEmpty);

      await tester.ensureVisible(
        find.byKey(const ValueKey('drive-list-nrb-btn')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('drive-list-nrb-btn')));
      await tester.pumpAndSettle();
      expect(find.text('NextReader-cloud.nrb'), findsOneWidget);

      await tester.ensureVisible(find.text('Restore').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Restore').first);
      await tester.pumpAndSettle();
      expect(find.text('Restore Google Drive backup?'), findsOneWidget);
      await tester.tap(find.text('Restore').last);
      await tester.pumpAndSettle();
      expect(library.lastRestoredBytes, [0x4E, 0x52, 0x42, 0x31]);
      expect(changedCalls, 1);

      await tester.ensureVisible(find.byTooltip('Delete backup'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Delete backup'));
      await tester.pumpAndSettle();
      expect(deleted, isTrue);
      expect(find.text('NextReader-cloud.nrb'), findsNothing);
    },
  );
}
