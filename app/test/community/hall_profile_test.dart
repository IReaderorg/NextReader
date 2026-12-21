import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/community/community_services.dart';
import 'package:nextreader/features/community/presentation/leaderboard_profile_page.dart';

import 'community_fixture.dart';

void main() {
  testWidgets('all reading placements open the fetched profile without another request', (
    tester,
  ) async {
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
    final fixture = CommunityFixture()..rankingRows = [reader];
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
      await tester.pageBack();
      await tester.pumpAndSettle();
    }
    expect(fixture.rankingRequests, 1);
  });
}
