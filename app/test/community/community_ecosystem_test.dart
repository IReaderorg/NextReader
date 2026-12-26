import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/app_services.dart';
import 'package:nextreader/features/community/community_services.dart';
import 'package:nextreader/features/community/presentation/community_controls.dart';
import 'package:nextreader/features/community/presentation/community_hub_page.dart';
import 'package:nextreader/features/community/presentation/developer_admin_page.dart';
import 'package:nextreader/features/community/presentation/feature_store_page.dart';
import 'package:nextreader/features/community/presentation/leaderboard_profile_page.dart';
import 'package:nextreader/features/statistics/domain/statistics.dart';
import 'package:nextreader/l10n/app_strings.dart';

import 'community_fixture.dart';

void main() {
  testWidgets(
    'a guest sees only configured catalogs and no invented account or rankings',
    (tester) async {
      final fixture = CommunityFixture()
        ..hub = const CommunityHubSnapshot(
          supabaseConfigured: false,
          supabaseUrl: '',
          discordStatus: DiscordLiveStatus(
            guildName: 'Readers',
            onlineCount: 285,
          ),
        )
        ..plugins = [plugin]
        ..rankingProblem = const CommunityBackendException(
          CommunityIssue.unconfigured,
          operation: 'ranking',
        );

      final s = await mountCommunity(
        tester,
        fixture,
        CommunityHubPage(repository: fixture),
      );
      expect(find.text(s.communityBackendMissing), findsOneWidget);
      expect(find.text('Supabase backend not configured'), findsNothing);
      expect(find.text(s.communityMembers(285)), findsOneWidget);
      expect(find.text(reader.effectiveName), findsNothing);
      await pressCommunity(tester, find.text(s.featureStore));
      expect(find.byType(FeatureStorePage), findsOneWidget);
      expect(find.text(plugin.name), findsOneWidget);
      expect(find.text(s.communityFree), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await pressCommunity(tester, find.text(s.communityAdminTools));
      expect(find.byType(AdminToolsPage), findsOneWidget);
      expect(find.text(s.communityAdminAccess), findsOneWidget);
      expect(fixture.adminReads, 0);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await pressCommunity(tester, find.text(s.communityRankings));
      expect(find.text(s.communityRankingFailed), findsOneWidget);
      expect(find.text(s.communityConfigure), findsOneWidget);
      expect(find.text(s.cloudProjectHint), findsOneWidget);
      expect(fixture.rankingRequests, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('an injected settings owner invalidates the community service', (
    tester,
  ) async {
    final fixture = CommunityFixture();
    await mountCommunity(
      tester,
      fixture,
      CommunityHubPage(repository: fixture),
    );
    final services = AppServicesScope.maybeOf(
      tester.element(find.byType(CommunityHubPage)),
    )!;
    expect(services.community, same(fixture));
    services.invalidateSupabaseCaches();
    expect(fixture.invalidations, 1);
  });

  testWidgets(
    'narrow RTL hub shows a single origin warning and localized name fallback',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 680);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final fixture = CommunityFixture()
        ..hub = const CommunityHubSnapshot(
          supabaseConfigured: true,
          supabaseUrl: 'https://example.org',
          profile: CloudProfile(id: 'one', email: '', username: ''),
          issue: CommunityIssue.origin,
          originMismatch: true,
          announcements: [
            CommunityAnnouncementItem(id: 'one', title: '', body: 'Body'),
          ],
          discordStatus: DiscordLiveStatus(guildName: '', onlineCount: 2),
        );
      final s = await mountCommunity(
        tester,
        fixture,
        CommunityHubPage(repository: fixture),
        locale: 'ar',
        scale: 1.35,
        dark: true,
      );
      expect(find.text(s.communityReader), findsNothing);
      expect(find.text(s.communityCheckIn), findsNothing);
      expect(find.text(s.syncConfigOrigin), findsOneWidget);
      expect(find.text(s.communityNotice), findsOneWidget);
      expect(find.text(s.communityDiscord), findsOneWidget);
      expect(find.text(s.communityMembers(2)), findsOneWidget);
      expect(s.communityMembers(2), isNot(contains('Discord members')));
      expect(tester.takeException(), isNull);

      fixture.hub = const CommunityHubSnapshot(
        supabaseConfigured: true,
        supabaseUrl: 'https://example.org',
        profile: CloudProfile(id: 'one', email: '', username: ''),
      );
      await pressCommunity(tester, find.byTooltip(s.refresh));
      expect(find.text(s.syncConfigOrigin), findsNothing);
      expect(find.text(s.communityReader), findsOneWidget);
      expect(find.text(s.communityCheckIn), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('locked private access still allows the public leaderboard', (
    tester,
  ) async {
    final fixture = CommunityFixture()
      ..rightsProblem = CommunityIssue.storage
      ..rankingRows = [ranking];
    final s = await mountCommunity(
      tester,
      fixture,
      CommunityLeaderboardPage(repository: fixture),
    );
    void expectPlacement(String placement) {
      expect(
        find.descendant(
          of: find.byKey(ValueKey(('hall', placement, ranking.userId))),
          matching: find.text(s.communityYou(ranking.username)),
        ),
        findsOneWidget,
      );
    }

    expectPlacement('podium');
    expectPlacement('rank');
    expect(
      find.byKey(ValueKey(('hall', 'pinned', ranking.userId))),
      findsNothing,
    );
    expect(find.byTooltip(s.communitySyncStats), findsNothing);
    expect(fixture.approvalRequests, isEmpty);

    fixture
      ..rightsProblem = null
      ..profile = reader;
    await pressCommunity(tester, find.byTooltip(s.refresh));
    for (final placement in ['podium', 'rank', 'pinned']) {
      expectPlacement(placement);
    }
    expect(find.byTooltip(s.communitySyncStats), findsOneWidget);
    expect(fixture.approvalRequests, isEmpty);
  });

  testWidgets('ranking errors omit private diagnostics and allow a retry', (
    tester,
  ) async {
    final fixture = CommunityFixture()
      ..rankingProblem = StateError('private-diagnostics');
    final s = await mountCommunity(
      tester,
      fixture,
      CommunityLeaderboardPage(repository: fixture),
    );
    expect(find.textContaining('private-diagnostics'), findsNothing);
    expect(find.text(s.syncConfigService), findsOneWidget);
    fixture.rankingProblem = null;
    await pressCommunity(tester, find.text(s.retry));
    expect(find.text(s.communityNoRanking), findsOneWidget);
    expect(fixture.rankingRequests, 2);
  });

  testWidgets('an older reading response cannot replace a newer donation tab', (
    tester,
  ) async {
    final fixture = CommunityFixture()..rankingRows = [ranking];
    final s = await mountCommunity(
      tester,
      fixture,
      CommunityLeaderboardPage(repository: fixture),
    );
    final pending = Completer<List<LeaderboardEntry>>();
    fixture.pendingRanking = pending;
    await tester.tap(find.byTooltip(s.refresh));
    await tester.pump();
    expect(fixture.rankingRequests, 2);
    await tester.tap(find.text(s.communityDonations));
    await tester.pumpAndSettle();
    expect(find.text(s.communityNoDonors), findsOneWidget);
    pending.completeError(
      const CommunityBackendException(
        CommunityIssue.origin,
        operation: 'reading',
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(s.communityNoDonors), findsOneWidget);
    expect(find.text(s.syncConfigOrigin), findsNothing);
  });

  testWidgets('only explicit approval shares the current reading day', (
    tester,
  ) async {
    final fixture = CommunityFixture()..profile = reader;
    final s = await mountCommunity(
      tester,
      fixture,
      CommunityLeaderboardPage(repository: fixture),
    );
    await pressCommunity(tester, find.byTooltip(s.communitySyncStats));
    expect(find.text(s.communityShareStats), findsOneWidget);
    expect(fixture.approvalRequests, isEmpty);
    await pressCommunity(tester, find.text(s.cancel));
    expect(fixture.approvalRequests, isEmpty);
    await pressCommunity(tester, find.byTooltip(s.communitySyncStats));
    await pressCommunity(
      tester,
      find.widgetWithText(FilledButton, s.communitySyncStats),
    );
    expect(fixture.approvalRequests, [(readingDay(DateTime.now()), true)]);
    expect(find.text(s.communityStatsSynced), findsOneWidget);
  });

  testWidgets(
    'the login form keeps backend errors localized and clears the password on sign-out',
    (tester) async {
      final fixture = CommunityFixture()
        ..loginProblem = CommunityIssue.credentials;
      final s = await mountCommunity(
        tester,
        fixture,
        CloudProfilePage(repository: fixture),
      );
      await tester.enterText(communityField('auth-email'), reader.email);
      await tester.enterText(communityField('auth-password'), '  entered  ');
      await pressCommunity(tester, communityField('auth-submit'));
      expect(fixture.signs.single, (reader.email, '  entered  '));
      expect(find.text(s.communityCredentials), findsOneWidget);
      expect(
        tester.widget<TextField>(communityField('auth-password')).obscureText,
        isTrue,
      );
      fixture.loginProblem = null;
      await pressCommunity(tester, communityField('auth-submit'));
      expect(find.text(reader.effectiveName), findsOneWidget);
      expect(find.text(s.communityNoAchievements), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await pressCommunity(tester, find.text(s.signOut));
      expect(fixture.signOuts, 1);
      expect(
        tester
            .widget<TextField>(communityField('auth-password'))
            .controller!
            .text,
        isEmpty,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'all stable issues resolve without backend details in a second language',
    (tester) async {
      final fixture = CommunityFixture();
      final s = await mountCommunity(
        tester,
        fixture,
        CommunityHubPage(repository: fixture),
      );
      for (final issue in CommunityIssue.values) {
        final message = s.communityFailure(issue);
        expect(message, isNotEmpty, reason: issue.name);
        expect(message, isNot(contains('community.')));
        expect(message, isNot(contains('{0}')));
      }
      expect(s.communityStones(1), '1 piedra espiritual');
      expect(s.communityStones(2), '2 piedras espirituales');
    },
  );
}
