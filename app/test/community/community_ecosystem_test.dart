import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/app_services.dart';
import 'package:nextreader/features/community/community_services.dart';
import 'package:nextreader/features/community/data/supabase_community_repository.dart';
import 'package:nextreader/features/community/presentation/community_hub_page.dart';
import 'package:nextreader/features/community/presentation/developer_admin_page.dart';
import 'package:nextreader/features/community/presentation/feature_store_page.dart';
import 'package:nextreader/features/community/presentation/leaderboard_profile_page.dart';
import 'package:nextreader/features/storage/storage_scope.dart';
import 'package:nextreader/platform/cloud_credentials.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../storage/sync_config_fixture.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  test(
    'signed-in private reads and writes never cross a project boundary',
    () async {
      const other = SyncEndpoint(
        url: 'https://public.supabase.co',
        anonKey: 'public-key',
        acceptsSession: false,
      );
      final store = SyncConfigFixture.connected(
        url: 'https://auth.supabase.co',
        overrides: const {
          SyncProject.bookReviews: other,
          SyncProject.library: other,
        },
      );
      await cloudVault.replace(
        supabaseCredentialKey,
        jsonEncode({
          'projectUrl': 'https://auth.supabase.co',
          'accessToken': 'private-session',
          'refreshToken': 'private-refresh',
          'userId': 'private-reader',
          'expiresAtMs': 999999999,
        }),
      );
      final requests = <http.Request>[];
      final repository = SupabaseCommunityRepository(
        syncConfigStore: store,
        nowMs: () => 1000,
        client: MockClient((request) async {
          requests.add(request);
          return http.Response('[]', 200);
        }),
      );
      await repository.fetchBookReviews('Dune');
      expect(requests, hasLength(1));
      expect(requests.single.url.host, 'public.supabase.co');
      expect(requests.single.headers['Authorization'], 'Bearer public-key');
      expect(requests.single.headers['apikey'], 'public-key');
      expect(requests.single.url.toString(), isNot(contains('private-reader')));
      final denied = throwsA(
        isA<CommunityBackendException>().having(
          (e) => e.message,
          'reason',
          'syncConfig.origin',
        ),
      );
      await expectLater(repository.toggleCharacterArtLike('art'), denied);
      await expectLater(
        repository.submitBookReview(
          bookTitle: 'Dune',
          rating: 5,
          reviewText: 'Private draft',
        ),
        denied,
      );
      expect(requests, hasLength(1));
    },
  );

  test(
    'Unconfigured Supabase returns zero demo data and rejects queries',
    () async {
      final configStore = SyncConfigFixture();
      final repo = SupabaseCommunityRepository(
        syncConfigStore: configStore,
        client: MockClient((req) async {
          if (req.url.host == 'discord.com') {
            return http.Response(
              jsonEncode({'name': 'IReader', 'presence_count': 412}),
              200,
            );
          }
          return http.Response('Not found', 404);
        }),
      );

      final overview = await repo.loadHubOverview();
      expect(overview.supabaseConfigured, isFalse);
      expect(overview.profile, isNull);
      expect(overview.announcements, isEmpty);
      expect(overview.discordStatus?.onlineCount, 412);

      await expectLater(
        repo.fetchReadingLeaderboard,
        throwsA(isA<CommunityBackendException>()),
      );
      await expectLater(
        repo.fetchCommunityBooks,
        throwsA(isA<CommunityBackendException>()),
      );
      await expectLater(
        repo.fetchApprovedCharacterArt,
        throwsA(isA<CommunityBackendException>()),
      );
    },
  );

  final expired = jsonEncode({
    'projectUrl': 'https://auth.supabase.co',
    'accessToken': 'expired',
    'refreshToken': 'retryable',
    'userId': 'reader',
    'expiresAtMs': 1,
  });

  Future<SyncConfigFixture> expiredReader() async {
    final config = SyncConfigFixture.connected(
      url: 'https://auth.supabase.co',
      key: 'anon-auth',
    );
    await cloudVault.replace(supabaseCredentialKey, expired);
    return config;
  }

  test(
    'unbound and changed projects never receive saved credentials',
    () async {
      for (final project in [null, 'https://other.supabase.co']) {
        final config = await expiredReader();
        await cloudVault.replace(
          supabaseCredentialKey,
          jsonEncode({
            'projectUrl': ?project,
            'accessToken': 'expired',
            'refreshToken': 'old-refresh',
            'userId': 'reader',
            'expiresAtMs': 1,
          }),
        );
        var calls = 0;
        final repo = SupabaseCommunityRepository(
          syncConfigStore: config,
          client: MockClient((request) async {
            calls++;
            return http.Response('{}', 401);
          }),
        );
        expect(await repo.getCurrentProfile(), isNull);
        await repo.signOut();
        expect(calls, 0);
        expect(await cloudVault.read(supabaseCredentialKey), isNull);
      }
    },
  );

  test(
    'failed refresh leaves a retryable session in the secure vault',
    () async {
      final repo = SupabaseCommunityRepository(
        syncConfigStore: await expiredReader(),
        client: MockClient((_) async => http.Response('', 503)),
      );
      expect(await repo.getCurrentProfile(), isNull);
      expect(await cloudVault.read(supabaseCredentialKey), expired);
      await repo.signOut();
      expect(await cloudVault.read(supabaseCredentialKey), isNull);
    },
  );

  test('revoked Supabase refresh credentials are removed', () async {
    final repo = SupabaseCommunityRepository(
      syncConfigStore: await expiredReader(),
      client: MockClient(
        (_) async =>
            http.Response('{"code":"refresh_token_already_used"}', 400),
      ),
    );
    expect(await repo.getCurrentProfile(), isNull);
    expect(await cloudVault.read(supabaseCredentialKey), isNull);
  });

  test('concurrent profile requests share one refresh and retain an unrotated token', () async {
    final config = await expiredReader();
    var renewals = 0;
    final client = MockClient((request) async {
      if (request.url.queryParameters['grant_type'] == 'refresh_token') {
        renewals++;
        await Future<void>.delayed(Duration.zero);
        return http.Response(
          jsonEncode({
            'access_token': 'rotated',
            'user': {'id': 'reader'},
          }),
          200,
        );
      }
      return http.Response('[]', 200);
    });
    final profiles = await Future.wait([
      for (var i = 0; i < 2; i++)
        SupabaseCommunityRepository(
          syncConfigStore: config,
          client: client,
        ).getCurrentProfile(),
    ]);
    expect(renewals, 1);
    expect(profiles.map((profile) => profile?.id), ['reader', 'reader']);
    final updated = jsonDecode(
      (await cloudVault.read(supabaseCredentialKey))!,
    ) as Map<String, dynamic>;
    expect(updated['projectUrl'], 'https://auth.supabase.co');
    expect(updated, containsPair('accessToken', 'rotated'));
    expect(updated, containsPair('refreshToken', 'retryable'));
  });

  for (final replaceAccount in [false, true]) {
    test(
      'a late Supabase refresh cannot undo ${replaceAccount ? 'a new login' : 'sign-out'}',
      () async {
        final config = await expiredReader();
        final started = Completer<void>();
        final pending = Completer<http.Response>();
        final client = MockClient((request) async {
          if (request.url.queryParameters['grant_type'] == 'refresh_token') {
            started.complete();
            return pending.future;
          }
          return http.Response('[]', 200);
        });
        final repo = SupabaseCommunityRepository(
          syncConfigStore: config,
          client: client,
        );
        final refreshing = repo.getCurrentProfile();
        await started.future.timeout(const Duration(seconds: 3));
        final other = SupabaseCommunityRepository(
          syncConfigStore: config,
          client: client,
        );
        await other.signOut();
        final newer = replaceAccount
            ? jsonEncode({
                'accessToken': 'new',
                'refreshToken': 'new-refresh',
                'userId': 'other',
              })
            : null;
        if (newer != null) {
          await cloudVault.replace(supabaseCredentialKey, newer);
        }
        pending.complete(
          replaceAccount
              ? http.Response('{"error_code":"refresh_token_not_found"}', 400)
              : http.Response(
                  jsonEncode({
                    'access_token': 'rotated',
                    'refresh_token': 'rotated-refresh',
                    'user': {'id': 'reader'},
                  }),
                  200,
                ),
        );
        expect(await refreshing, isNull);
        expect(await cloudVault.read(supabaseCredentialKey), newer);
      },
    );
  }

  test('SupabaseCommunityRepository talks to real IReader Supabase REST, Auth, RPC, and Plugin Repo endpoints', () async {
    final configStore = SyncConfigFixture.connected(
      url: 'https://auth.supabase.co',
      key: 'anon-auth',
      overrides: const {
        SyncProject.library: SyncEndpoint(
          url: 'https://library.supabase.co',
          anonKey: 'anon-library',
          acceptsSession: false,
        ),
        SyncProject.badges: SyncEndpoint(
          url: 'https://auth.supabase.co',
          anonKey: 'anon-badges',
          acceptsSession: true,
        ),
        SyncProject.analytics: SyncEndpoint(
          url: 'https://analytics.supabase.co',
          anonKey: 'anon-analytics',
          acceptsSession: false,
        ),
      },
    );

    final calls = <String>[];
    var isAdminFlag = false;

    final client = MockClient((req) async {
      calls.add('${req.method} ${req.url.host}${req.url.path}');

      // Official IReader GitHub Plugin Repo
      if (req.url.host == 'raw.githubusercontent.com') {
        return http.Response(
          jsonEncode({
            'version': 1,
            'plugins': [
              {
                'id': 'org.ireader.theme.oled',
                'name': 'OLED Pure Dark',
                'version': '1.2.0',
                'versionCode': 2,
                'description': 'Official OLED theme plugin',
                'author': {'name': 'IReader Team'},
                'type': 'THEME',
                'platforms': ['ANDROID', 'DESKTOP'],
                'monetization': {'type': 'FREE'},
                'downloadUrl': 'https://example.org/oled.iplugin',
              },
            ],
          }),
          200,
        );
      }

      // Auth sign-in
      if (req.url.path == '/auth/v1/token') {
        expect(req.url.host, 'auth.supabase.co');
        expect(req.headers['apikey'], 'anon-auth');
        return http.Response(
          jsonEncode({
            'access_token': 'jwt-user-token',
            'refresh_token': 'refresh-tok',
            'expires_in': 3600,
            'user': {'id': 'uid-1', 'email': 'reader@example.org'},
          }),
          200,
        );
      }

      // Users profile
      if (req.url.path == '/rest/v1/users') {
        expect(req.url.host, 'auth.supabase.co');
        expect(req.headers['Authorization'], 'Bearer jwt-user-token');
        return http.Response(
          jsonEncode([
            {
              'id': 'uid-1',
              'email': 'reader@example.org',
              'username': 'real_reader',
              'display_name': 'Real Reader',
              'level': 7,
              'xp': 2400,
              'level_title': 'Adept Reader',
              'spirit_stones': 120,
              'checkin_streak': 4,
              'is_admin': isAdminFlag,
              'is_supporter': true,
            },
          ]),
          200,
        );
      }

      // RPCs
      if (req.url.path == '/rest/v1/rpc/is_user_admin') {
        return http.Response(jsonEncode(isAdminFlag), 200);
      }
      if (req.url.path == '/rest/v1/rpc/get_user_badges') {
        expect(req.url.host, 'auth.supabase.co');
        expect(req.headers['apikey'], 'anon-badges');
        expect(req.headers['Authorization'], 'Bearer jwt-user-token');
        return http.Response(jsonEncode([]), 200);
      }
      if (req.url.path == '/rest/v1/rpc/checkin_daily') {
        return http.Response(
          jsonEncode({'already': false, 'streak_day': 5, 'reward': 10}),
          200,
        );
      }
      if (req.url.path == '/rest/v1/rpc/get_donation_leaderboard') {
        expect(req.url.host, 'analytics.supabase.co');
        expect(req.headers['Authorization'], 'Bearer anon-analytics');
        return http.Response(
          jsonEncode([
            {
              'user_id': 'uid-1',
              'username': 'real_reader',
              'total_donation_amount': 25.0,
              'badge_count': 2,
              'highest_badge_rarity': 'EPIC',
            },
          ]),
          200,
        );
      }
      if (req.url.path == '/rest/v1/rpc/grant_badge_to_user') {
        expect(req.url.host, 'auth.supabase.co');
        expect(req.headers['apikey'], 'anon-badges');
        expect(req.headers['Authorization'], 'Bearer jwt-user-token');
        return http.Response('true', 200);
      }

      // Analytics project tables
      if (req.url.path == '/rest/v1/leaderboard') {
        expect(req.url.host, 'analytics.supabase.co');
        expect(req.headers['Authorization'], 'Bearer anon-analytics');
        return http.Response(
          jsonEncode([
            {
              'user_id': 'uid-1',
              'username': 'real_reader',
              'total_reading_time_minutes': 540,
              'total_chapters_read': 42,
              'books_completed': 3,
              'reading_streak': 5,
              'has_badge': true,
              'badge_type': 'supporter',
            },
          ]),
          200,
        );
      }
      if (req.url.path == '/rest/v1/community_books') {
        expect(req.url.host, 'analytics.supabase.co');
        expect(req.headers['Authorization'], 'Bearer anon-analytics');
        return http.Response(
          jsonEncode([
            {
              'id': 'book-uuid-1',
              'title': 'Server Real Novel',
              'author': 'Actual Author',
              'description': 'Fetched from Supabase.',
              'genres': ['Fantasy'],
              'status': 'Ongoing',
              'chapter_count': 12,
              'view_count': 88,
            },
          ]),
          200,
        );
      }

      // Library project tables (character art)
      if (req.url.path == '/rest/v1/character_art') {
        expect(req.url.host, 'library.supabase.co');
        expect(req.headers['Authorization'], 'Bearer anon-library');
        return http.Response(
          jsonEncode([
            {
              'id': 'art-uuid-1',
              'character_name': 'Real Hero',
              'book_title': 'Server Real Novel',
              'image_url': 'https://cdn.example.org/hero.png',
              'submitter_username': 'real_reader',
              'likes_count': 9,
              'status': 'APPROVED',
            },
          ]),
          200,
        );
      }
      if (req.url.path == '/rest/v1/character_art_likes') {
        expect(req.url.host, 'library.supabase.co');
        expect(req.headers['Authorization'], 'Bearer anon-library');
        return http.Response(jsonEncode([]), 200);
      }

      // Badges project payment proofs
      if (req.url.path == '/rest/v1/payment_proofs') {
        expect(req.url.host, 'auth.supabase.co');
        expect(req.headers['apikey'], 'anon-badges');
        expect(req.headers['Authorization'], 'Bearer jwt-user-token');
        if (req.method == 'PATCH') {
          return http.Response(
            jsonEncode([
              {
                'id': 'proof-1',
                'user_id': 'uid-2',
                'badge_id': 'supporter_gold',
                'transaction_id': 'TX-99',
                'payment_method': 'PayPal',
                'status': 'APPROVED',
              },
            ]),
            200,
          );
        }
        return http.Response(
          jsonEncode([
            {
              'id': 'proof-1',
              'user_id': 'uid-2',
              'badge_id': 'supporter_gold',
              'transaction_id': 'TX-99',
              'payment_method': 'PayPal',
              'status': 'PENDING',
            },
          ]),
          200,
        );
      }

      return http.Response('[]', 200);
    });

    final repo = SupabaseCommunityRepository(
      syncConfigStore: configStore,
      client: client,
    );

    final plugins = await repo.fetchOfficialPlugins();
    expect(plugins, hasLength(1));
    expect(plugins.single.name, 'OLED Pure Dark');

    final profile = await repo.signIn(
      email: 'reader@example.org',
      password: 'password123',
    );
    expect(profile.effectiveName, 'Real Reader');
    expect(
      (await SharedPreferences.getInstance()).containsKey(
        supabaseCredentialKey,
      ),
      isFalse,
    );
    expect(
      await cloudVault.read(supabaseCredentialKey),
      contains('accessToken'),
    );
    expect(profile.spiritStones, 120);
    expect(profile.isAdmin, isFalse);

    // Non-admin is rejected from admin endpoints.
    await expectLater(
      repo.fetchPendingPaymentProofs,
      throwsA(isA<CommunityBackendException>()),
    );

    final checkin = await repo.claimDailyCheckIn();
    expect(checkin.alreadyClaimed, isFalse);
    expect(checkin.reward, 10);

    final board = await repo.fetchReadingLeaderboard();
    expect(board, hasLength(1));
    expect(board.single.username, 'real_reader');
    expect(board.single.isCurrentUser, isTrue);

    final donors = await repo.fetchDonationLeaderboard();
    expect(donors, hasLength(1));
    expect(donors.single.totalDonationAmount, 25.0);

    final books = await repo.fetchCommunityBooks();
    expect(books.single.title, 'Server Real Novel');

    final art = await repo.fetchApprovedCharacterArt();
    expect(art.single.characterName, 'Real Hero');
    expect(
      calls,
      isNot(contains('GET library.supabase.co/rest/v1/character_art_likes')),
    );

    // Server-verified admin unlocks moderation and calls grant_badge_to_user RPC.
    isAdminFlag = true;
    final pending = await repo.fetchPendingPaymentProofs();
    expect(pending, hasLength(1));
    await repo.reviewPaymentProof(
      proofId: 'proof-1',
      decision: ModerationStatus.approved,
    );
    expect(
      calls,
      contains('POST auth.supabase.co/rest/v1/rpc/grant_badge_to_user'),
    );
    await SupabaseCommunityRepository(
      syncConfigStore: configStore,
      client: client,
    ).signOut();
    expect(await repo.getCurrentProfile(), isNull);
  });

  testWidgets(
    'CommunityHub shows honest unconfigured state (zero demo rows) and loads live official plugins',
    (tester) async {
      final configStore = SyncConfigFixture();
      final repo = SupabaseCommunityRepository(
        syncConfigStore: configStore,
        client: MockClient((req) async {
          if (req.url.host == 'discord.com') {
            return http.Response(
              jsonEncode({'name': 'IReader', 'presence_count': 285}),
              200,
            );
          }
          if (req.url.host == 'raw.githubusercontent.com') {
            return http.Response(
              jsonEncode({
                'version': 1,
                'plugins': [
                  {
                    'id': 'org.ireader.tts.gradio',
                    'name': 'Gradio Neural TTS',
                    'version': '2.0.0',
                    'versionCode': 4,
                    'description': 'Live repository plugin',
                    'author': {'name': 'IReader'},
                    'type': 'TTS',
                    'downloadUrl': 'https://example.org/gradio.iplugin',
                  },
                ],
              }),
              200,
            );
          }
          return http.Response('[]', 200);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(home: CommunityHubPage(repository: repo)),
      );
      await tester.pumpAndSettle();

      expect(find.text('Supabase backend not configured'), findsOneWidget);
      expect(find.textContaining('285 members online'), findsOneWidget);
      // Verify zero fake demo names or fake role-switchers exist.
      expect(find.textContaining('Linnea Sol'), findsNothing);
      expect(find.textContaining('Role: Reader'), findsNothing);

      // Feature Store renders real live plugin from official repo index.
      await tester.scrollUntilVisible(find.text('Feature Store'), 200);
      await tester.tap(find.text('Feature Store'));
      await tester.pumpAndSettle();
      expect(find.byType(FeatureStorePage), findsOneWidget);
      expect(find.text('Gradio Neural TTS'), findsOneWidget);

      await tester.pageBack();
      await tester.pumpAndSettle();

      // Admin Tools strictly enforces server admin privilege.
      await tester.scrollUntilVisible(
        find.text('Admin & Moderation Tools'),
        200,
      );
      await tester.tap(find.text('Admin & Moderation Tools'));
      await tester.pumpAndSettle();
      expect(find.byType(AdminToolsPage), findsOneWidget);
      expect(find.text('Supabase Admin privilege required'), findsOneWidget);

      await tester.pageBack();
      await tester.pumpAndSettle();

      // Leaderboard shows honest unconfigured state, zero fake entries.
      await tester.scrollUntilVisible(find.text('Online Leaderboards'), -200);
      await tester.tap(find.text('Online Leaderboards'));
      await tester.pumpAndSettle();
      expect(find.byType(CommunityLeaderboardPage), findsOneWidget);
      expect(find.text('Could not load leaderboard'), findsOneWidget);
      expect(find.textContaining('Linnea'), findsNothing);
    },
  );

  test('Supabase reviews, glossaries, achievements, and AppServices DI cache invalidation work end-to-end', () async {
    final configStore = SyncConfigFixture.connected(
      url: 'https://auth.supabase.co',
      key: 'anon-key',
      overrides: const {
        SyncProject.bookReviews: SyncEndpoint(
          url: 'https://auth.supabase.co',
          anonKey: 'anon-bookrev',
          acceptsSession: true,
        ),
        SyncProject.chapterReviews: SyncEndpoint(
          url: 'https://auth.supabase.co',
          anonKey: 'anon-chaprev',
          acceptsSession: true,
        ),
      },
    );

    final client = MockClient((req) async {
      if (req.url.path == '/auth/v1/token') {
        return http.Response(
          jsonEncode({
            'access_token': 'jwt-1',
            'refresh_token': 'ref-1',
            'expires_in': 3600,
            'user': {'id': 'uid-1', 'email': 'u@example.org'},
          }),
          200,
        );
      }
      if (req.url.path == '/rest/v1/users') {
        return http.Response(
          jsonEncode([
            {'id': 'uid-1', 'email': 'u@example.org', 'username': 'reader1'},
          ]),
          200,
        );
      }
      if (req.url.path == '/rest/v1/book_reviews') {
        expect(req.url.host, 'auth.supabase.co');
        expect(req.headers['apikey'], 'anon-bookrev');
        expect(req.headers['Authorization'], 'Bearer jwt-1');
        return http.Response(
          jsonEncode([
            {
              'id': 'rev-1',
              'user_id': 'uid-1',
              'book_title': 'dune',
              'rating': 5,
              'review_text': 'Masterpiece',
              'users': {'username': 'reader1'},
            },
          ]),
          req.method == 'POST' ? 201 : 200,
        );
      }
      if (req.url.path == '/rest/v1/chapter_reviews') {
        expect(req.url.host, 'auth.supabase.co');
        expect(req.headers['apikey'], 'anon-chaprev');
        expect(req.headers['Authorization'], 'Bearer jwt-1');
        return http.Response(
          jsonEncode([
            {
              'id': 'crev-1',
              'user_id': 'uid-1',
              'book_title': 'dune',
              'chapter_name': 'Chapter 1',
              'rating': 4,
              'review_text': 'Strong opener',
            },
          ]),
          req.method == 'POST' ? 201 : 200,
        );
      }
      if (req.url.path == '/rest/v1/glossary_entries') {
        return http.Response(
          jsonEncode([
            {
              'id': 'gl-1',
              'book_key': 'global',
              'book_title': 'Global',
              'source_term': 'Dao',
              'target_term': 'The Way',
              'term_type': 'custom',
            },
          ]),
          req.method == 'POST' ? 201 : 200,
        );
      }
      if (req.url.path == '/rest/v1/achievement_definitions') {
        return http.Response(
          jsonEncode([
            {
              'id': 'first_100',
              'name': 'Centurion',
              'description': 'Read 100 chapters',
              'tier': 'SILVER',
              'threshold': 100,
              'reward_xp': 250,
            },
          ]),
          200,
        );
      }
      if (req.url.path == '/rest/v1/user_achievements') {
        return http.Response(
          jsonEncode([
            {
              'achievement_id': 'first_100',
              'progress': 64,
              'is_completed': false,
            },
          ]),
          200,
        );
      }
      if (req.url.path == '/rest/v1/rpc/evaluate_achievements') {
        return http.Response(
          jsonEncode([
            {
              'achievement_id': 'first_100',
              'name': 'Centurion',
              'tier': 'SILVER',
              'reward_xp': 250,
              'reward_stones': 50,
            },
          ]),
          200,
        );
      }
      return http.Response('[]', 200);
    });

    final repo = SupabaseCommunityRepository(
      syncConfigStore: configStore,
      client: client,
    );
    final services = AppServices.create(
      syncConfig: configStore,
      community: repo,
    );

    await services.community.signIn(
      email: 'u@example.org',
      password: 'password123',
    );

    final createdRev = await services.community.submitBookReview(
      bookTitle: 'Dune',
      rating: 5,
      reviewText: 'Masterpiece',
    );
    expect(createdRev.rating, 5);
    final fetchedRevs = await services.community.fetchBookReviews('Dune');
    expect(fetchedRevs.single.username, 'reader1');

    final chapRev = await services.community.submitChapterReview(
      bookTitle: 'Dune',
      chapterName: 'Chapter 1',
      rating: 4,
      reviewText: 'Strong opener',
    );
    expect(chapRev.chapterName, 'Chapter 1');

    await services.community.syncGlossaryEntry(
      bookKey: 'global',
      bookTitle: 'Global',
      sourceTerm: 'Dao',
      targetTerm: 'The Way',
    );
    final glossaries = await services.community.fetchMyGlossaries();
    expect(glossaries.single.targetTerm, 'The Way');

    final achvs = await services.community.fetchAchievements();
    expect(achvs.single.progress, 64);
    final unlocked = await services.community.evaluateAchievements();
    expect(unlocked.single.name, 'Centurion');

    services.invalidateSupabaseCaches();
    services.dispose();
  });
}
