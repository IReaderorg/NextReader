import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/community/community_services.dart';
import 'package:nextreader/features/community/presentation/leaderboard_profile_page.dart';
import 'package:nextreader/l10n/app_strings.dart';

import 'community_fixture.dart';

class _StandingFixture extends CommunityFixture implements ProfileStanding {
  int ranks = 0;
  int presence = 0;
  int donorRequests = 0;
  DonationLeaderboardEntry? personal;
  List<DonationLeaderboardEntry> donors = const [];

  @override
  Future<List<DonationLeaderboardEntry>> fetchDonationLeaderboard({
    int limit = 50,
    int offset = 0,
  }) async => donors;

  @override
  Future<DonationLeaderboardEntry?> ownDonation(String profileId) async {
    donorRequests++;
    return profileId == reader.id ? personal : null;
  }

  @override
  Future<LeaderboardEntry?> ownRank(String profileId) async {
    ranks++;
    return profileId == reader.id ? ranking : null;
  }

  @override
  Future<int?> discordOnline() async {
    presence++;
    return 36;
  }
}

void main() {
  testWidgets(
    'personal donor details and badges are independent of public placement',
    (tester) async {
      final fixture = _StandingFixture()
        ..profile = reader
        ..personal = const DonationLeaderboardEntry(
          userId: 'reader',
          username: 'Reader One',
          isCurrentUser: true,
          totalDonationAmount: 13.5,
          badgeCount: 1,
          rank: 167,
          highestBadgeRarity: 'Rare',
          badges: [
            DonorBadgeInfo(
              badgeId: 'b',
              badgeName: 'Cedar',
              badgeIcon: '',
              badgeRarity: 'Rare',
              price: 13.5,
              earnedAt: '2026-01-02T03:04:05Z',
            ),
          ],
        )
        ..donors = [
          for (var i = 1; i <= 3; i++)
            DonationLeaderboardEntry(
              userId: 'other-$i',
              username: 'Reader $i',
              totalDonationAmount: 120.0 - i,
              badgeCount: 4,
              rank: i,
            ),
        ];
      final s = await mountCommunity(
        tester,
        fixture,
        CommunityLeaderboardPage(repository: fixture),
      );
      expect(fixture.donorRequests, 0);
      await pressCommunity(tester, find.text(s.communityDonations));
      expect(fixture.donorRequests, 1);
      expect(find.text(s.leaderboardExtraRank), findsOneWidget);
      expect(find.text(s.communityRank(167)), findsOneWidget);
      await pressCommunity(tester, find.byKey(const Key('donation-badges')));
      expect(find.text('Cedar'), findsOneWidget);
      expect(fixture.donorRequests, 1);
    },
  );

  testWidgets('anonymous rankings never ask for a personal donor record', (
    tester,
  ) async {
    final fixture = _StandingFixture();
    final s = await mountCommunity(
      tester,
      fixture,
      CommunityLeaderboardPage(repository: fixture),
    );
    await pressCommunity(tester, find.text(s.communityDonations));
    expect(fixture.donorRequests, 0);
    expect(find.byKey(const Key('donation-standing')), findsNothing);
    expect(find.text(s.communityNoDonors), findsOneWidget);
  });

  testWidgets(
    'a signed-in reader can open their rank outside the public list',
    (tester) async {
      final fixture = _StandingFixture()..profile = reader;
      await mountCommunity(
        tester,
        fixture,
        CommunityLeaderboardPage(repository: fixture),
      );
      await pressCommunity(
        tester,
        find.byKey(ValueKey(('hall', 'pinned', reader.id))),
      );
      expect(fixture.ranks, 1);
      expect(fixture.presence, 0);
      expect(fixture.rankingRequests, 1);
    },
  );

  testWidgets('a pinned rank leaves narrow screen controls reachable', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 560));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final fixture = CommunityFixture()
      ..profile = reader
      ..rankingRows = [ranking];
    final s = await mountCommunity(
      tester,
      fixture,
      CommunityLeaderboardPage(repository: fixture),
      scale: 1.5,
    );
    final pinned = find.byKey(ValueKey(('hall', 'pinned', ranking.userId)));
    final tabs = find.text(s.communityDonations);
    expect(
      tester.getTopLeft(pinned).dy,
      greaterThan(tester.getBottomLeft(tabs).dy),
    );
    await tester.tap(tabs);
    await tester.pumpAndSettle();
    expect(find.text(s.communityNoDonors), findsOneWidget);
    expect(pinned, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('profile reads optional presence and standing once', (
    tester,
  ) async {
    final fixture = _StandingFixture()..profile = reader;
    final s = await mountCommunity(
      tester,
      fixture,
      CloudProfilePage(repository: fixture),
    );
    expect(find.text(s.communityMembers(36)), findsOneWidget);
    expect(find.text(s.communityRank(1)), findsWidgets);
    expect(fixture.ranks, 1);
    expect(fixture.presence, 1);
    expect(fixture.rankingRequests, 0);
  });

  testWidgets(
    'all reading placements open the fetched profile without another request',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(560, 1300));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      const reader = LeaderboardEntry(
        userId: 'current',
        username: 'reader',
        totalReadingTimeMinutes: 121,
        level: 7,
        totalChaptersRead: 30,
        booksCompleted: 3,
        readingStreak: 20,
        rank: 1,
        isCurrentUser: true,
        tier: 'diamond',
        levelTitle: 'Sky Reader',
        xp: 15,
        xpToNextLevel: 45,
      );
      final fixture = CommunityFixture()
        ..profile = CloudProfile(
          id: reader.userId,
          email: '',
          username: reader.username,
        )
        ..rankingRows = [reader];
      final s = await mountCommunity(
        tester,
        fixture,
        CommunityLeaderboardPage(repository: fixture),
        locale: 'es',
      );
      for (final placement in ['podium', 'rank', 'pinned']) {
        await pressCommunity(
          tester,
          find.byKey(ValueKey(('hall', placement, reader.userId))),
        );
        expect(find.text(s.communityYou(reader.username)), findsWidgets);
        expect(find.text(reader.levelTitle), findsOneWidget);
        expect(find.text(s.hallDiamond), findsOneWidget);
        expect(find.text(s.hallDuration(121)), findsOneWidget);
        expect(find.text(s.hallXp(15, 45)), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
      }
      expect(fixture.rankingRequests, 1);
    },
  );
}
