import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/bridge/api_client_io.dart' as api;
import 'package:nextreader/bridge/native_library.dart';
import 'package:nextreader/features/community/data/engine_community_repository.dart';
import 'package:nextreader/features/community/domain/community_models.dart';
import 'package:nextreader/features/community/domain/community_repository.dart';
import 'package:nextreader/features/storage/data/sync_config_store.dart';
import 'package:nextreader/features/translation/data/settings_store.dart';
import 'package:nextreader/features/translation/domain/reading_rules.dart';
import 'package:nextreader/platform/secure_vault.dart';

void communityServiceTests() {
  testWidgets(
    'native community uses a protected session and verifies the signed-in user',
    (_) async {
      final directory = await Directory.systemTemp.createTemp(
        'reader-community-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final db = '${directory.path}/library.sqlite3';
      final library = NativeLibrary(database: db);
      addTearDown(library.releaseIdleConnections);
      if (!Platform.isWindows) {
        final alias = 'device.v1.${await api.deviceVaultSlot(db: db)}';
        addTearDown(
          () => PlatformVault('nextreader_cloud').replace(alias, null),
        );
      }
      final provider = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => provider.close(force: true));
      final projectUrl = 'http://127.0.0.1:${provider.port}';
      final requests = <String>[];
      provider.listen((request) async {
        final path = request.uri.path;
        requests.add(path);
        final raw = await utf8.decoder.bind(request).join();
        expect(request.headers.value('apikey'), 'fixture-public');
        if (path == '/auth/v1/token') {
          final login = jsonDecode(raw) as Map<String, dynamic>;
          expect(login['email'], 'reader@example.test');
        } else {
          expect(
            request.headers.value('authorization'),
            'Bearer synthetic-access',
          );
        }
        if (path == '/rest/v1/user_titles') {
          expect(request.method, 'GET');
          expect(request.uri.queryParameters['user_id'], 'eq.reader-7');
          expect(request.uri.queryParameters['is_active'], 'eq.true');
        }
        if (path == '/rest/v1/glossary_entries') {
          expect(request.method, 'POST');
          final entries = jsonDecode(raw) as List<dynamic>;
          final entry = entries.single as Map<String, dynamic>;
          expect(entry['is_public'], isFalse);
          expect(entry['user_id'], 'reader-7');
          expect(entry['source_term'], 'harbor');
          expect(entry['target_term'], 'puerto');
          expect(entry['book_title'], 'A Winter Passage');
          expect(entry['notes'], 'place');
        }
        final response = request.response;
        response.headers.contentType = ContentType.json;
        final Object data = switch (path) {
          '/auth/v1/token' => {
            'access_token': 'synthetic-access',
            'refresh_token': 'synthetic-rotation',
            'expires_in': 3600,
            'user': {'id': 'reader-7', 'email': 'reader@example.test'},
          },
          '/rest/v1/users' => [
            {
              'id': 'reader-7',
              'display_name': 'Núria',
              'is_admin': true,
              'level': 4,
            },
          ],
          '/rest/v1/user_titles' => [
            {
              'user_id': 'reader-7',
              'title_id': 'title_wayfarer',
              'title_name': 'Wayfarer',
              'rarity': 'rare',
              'is_active': true,
            },
          ],
          '/rest/v1/rpc/is_user_admin' => false,
          '/rest/v1/rpc/get_user_badges' => [],
          '/rest/v1/glossary_entries' => [],
          '/rest/v1/community_books' => [
            {'id': 'winter', 'title': 'A Winter Passage'},
          ],
          '/auth/v1/logout' => <String, Object>{},
          _ => throw StateError('Unexpected fixture operation'),
        };
        response.write(jsonEncode(data));
        await response.close();
      });
      final settings = EngineSyncConfigStore(database: db);
      EngineCommunityRepository open() =>
          EngineCommunityRepository(database: db, settings: settings);
      final config = await settings.load();
      final project = await settings.project(
        config.revision,
        projectUrl,
        anonKey: 'fixture-public',
      );
      final community = open();
      expect(await community.getCurrentProfile(), isNull);
      await expectLater(
        community.syncReadingStats(today: 20260705, approved: false),
        throwsA(
          isA<CommunityBackendException>().having(
            (e) => e.issue,
            'issue',
            CommunityIssue.consent,
          ),
        ),
      );
      expect(requests, isEmpty);
      expect(project.authUrl, projectUrl);
      final profile = await community.signIn(
        target: (revision: project.revision, url: projectUrl),
        email: 'reader@example.test',
        password: 'synthetic-pass',
      );
      expect(profile.effectiveName, 'Núria');
      expect(profile.level, 4);
      expect(profile.activeTitleId, 'title_wayfarer');
      expect(profile.activeTitleName, 'Wayfarer');
      expect(profile.isAdmin, isFalse);
      await library.releaseIdleConnections();
      final reopened = open();
      expect(
        (await reopened.getCurrentProfile(forceRefresh: true))?.id,
        profile.id,
      );
      final beforeReview = List.of(requests);
      final approvals = <String, String>{};
      for (final kind in ['badge', 'proof', 'story', 'art']) {
        final review = (await reopened.reviewSubmission(kind))!;
        expect(review.account, 'reader@example.test');
        expect(Uri.parse(review.destination).origin, projectUrl);
        expect(review.approval, isNotEmpty);
        approvals[kind] = review.approval;
      }
      expect(approvals.values.toSet(), hasLength(4));
      await expectLater(
        reopened.redeemBadge(
          approval: approvals['story']!,
          badgeId: 'blue',
          cost: 2,
        ),
        throwsA(
          isA<CommunityBackendException>().having(
            (e) => e.issue,
            'issue',
            CommunityIssue.stale,
          ),
        ),
      );
      expect(requests, beforeReview);
      expect(
        (await reopened.fetchCommunityBooks(query: 'winter')).single.title,
        'A Winter Passage',
      );
      final book = await library.saveBook('A Winter Passage', 'Ada', [
        (title: 'First', text: 'At the harbor.'),
      ]);
      final rules = SettingsStore(database: db);
      final before = (await rules.load()).rules.revision;
      await rules.putRule(
        TextRule(
          id: '',
          kind: RuleKind.glossary,
          source: 'harbor',
          target: 'puerto',
          bookId: book.id,
          note: 'place',
        ),
        revision: before,
      );
      Future<int> sync(int revision) => reopened.syncReadingGlossary(
        revision: revision,
        configRevision: project.revision,
        approvedUrl: projectUrl,
      );
      await expectLater(
        sync(before),
        throwsA(
          isA<CommunityBackendException>().having(
            (e) => e.issue,
            'issue',
            CommunityIssue.stale,
          ),
        ),
      );
      expect(await sync((await rules.load()).rules.revision), 1);
      expect(
        requests.where((p) => p == '/rest/v1/glossary_entries'),
        hasLength(1),
      );
      final bytes = latin1.decode(await File(db).readAsBytes());
      for (final secret in [
        'synthetic-access',
        'synthetic-rotation',
        'synthetic-pass',
      ]) {
        expect(bytes, isNot(contains(secret)));
      }
      await reopened.signOut();
      expect(requests.last, '/auth/v1/logout');
      expect(await community.getCurrentProfile(), isNull);
    },
  );
}
