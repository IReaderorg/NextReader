import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/community/community_services.dart';
import 'package:nextreader/features/community/presentation/developer_admin_page.dart';
import 'package:nextreader/features/community/presentation/feature_store_page.dart';
import 'package:nextreader/features/community/presentation/stories_gallery_page.dart';
import 'package:nextreader/l10n/app_strings.dart';

import 'community_fixture.dart';

void main() {
  testWidgets(
    'a rejected story draft remains editable and forwards raw genres once per submit',
    (tester) async {
      final fixture = CommunityFixture()
        ..storyProblem = CommunityIssue.chapterContent;
      final s = await mountCommunity(
        tester,
        fixture,
        CommunityStoriesPage(repository: fixture),
      );
      await pressCommunity(tester, find.text(s.communityPublish));
      expect(find.text(s.communityStoryAudience), findsOneWidget);
      final submit = find.widgetWithText(FilledButton, s.communityPublish);
      await tester.enterText(communityField('story-title'), firstBook.title);
      await tester.enterText(
        communityField('story-genres'),
        '  Mystery , Poetry, ',
      );
      await tester.enterText(communityField('story-body'), 'Draft');
      await pressCommunity(tester, submit);
      expect(find.text(s.communityBadChapter), findsOneWidget);
      expect(find.text('Draft'), findsOneWidget);
      expect(fixture.stories.single, (
        firstBook.title,
        '  Mystery , Poetry, ',
        'Draft',
      ));
      fixture.storyProblem = null;
      await tester.enterText(communityField('story-body'), 'Updated');
      await pressCommunity(tester, submit);
      expect(fixture.stories, hasLength(2));
      expect(fixture.stories.last.$3, 'Updated');
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text(firstBook.title), findsOneWidget);
      expect(find.text(s.communityPublishedStory), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('an older search does not replace newer stories', (tester) async {
    final fixture = CommunityFixture()
      ..pendingBooks = Completer<List<CommunityBookItem>>();
    final s = await mountCommunity(
      tester,
      fixture,
      CommunityStoriesPage(repository: fixture),
    );
    final search = find.byType(TextField);
    await tester.enterText(search, 'old');
    await tester.tap(find.byTooltip(s.search));
    await tester.pump();
    fixture.books = [firstBook];
    await tester.enterText(search, 'new');
    await tester.tap(find.byTooltip(s.search));
    await tester.pumpAndSettle();
    expect(find.text(firstBook.title), findsOneWidget);
    fixture.pendingBooks!.complete([]);
    await tester.pumpAndSettle();
    expect(find.text(firstBook.title), findsOneWidget);
    expect(find.text(s.communityNoStories), findsNothing);
  });

  testWidgets(
    'gallery requests a thumbnail by ID, redacts the failure and retries on demand',
    (tester) async {
      final fixture = CommunityFixture()..gallery = [art];
      final s = await mountCommunity(
        tester,
        fixture,
        CharacterArtGalleryPage(repository: fixture),
      );
      expect(fixture.artworkIds, [art.id]);
      expect(find.byTooltip(s.retry), findsOneWidget);
      expect(find.text(art.imageUrl), findsNothing);
      expect(find.textContaining('unavailable'), findsNothing);
      await pressCommunity(tester, find.byTooltip(s.retry));
      expect(fixture.artworkIds, [art.id, art.id]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a badge purchase uses the exact approved item and cost', (
    tester,
  ) async {
    final fixture = CommunityFixture()
      ..profile = reader
      ..badges = [badge];
    final s = await mountCommunity(
      tester,
      fixture,
      FeatureStorePage(repository: fixture),
    );
    final detail = s.communityRedeem(badge.name, s.communityStones(2));
    await pressCommunity(tester, find.byTooltip(detail));
    expect(fixture.spends, isEmpty);
    expect(find.text(detail), findsOneWidget);
    await pressCommunity(tester, find.text(s.cancel));
    expect(fixture.spends, isEmpty);
    await pressCommunity(tester, find.byTooltip(detail));
    await pressCommunity(
      tester,
      find.widgetWithText(FilledButton, s.communityRedeemAction),
    );
    expect(fixture.spends, [(badge.id, 2)]);
    expect(
      find.text(s.communityUnlockedBadge(badge.name, s.communityStones(7))),
      findsOneWidget,
    );
  });

  testWidgets('the wallet localizes a single daily reward', (tester) async {
    final fixture = CommunityFixture()..profile = reader;
    final s = await mountCommunity(
      tester,
      fixture,
      SpiritStonesWalletPage(repository: fixture),
    );
    await pressCommunity(tester, find.text(s.communityDailyReward));
    expect(fixture.dailyClaims, 1);
    expect(
      find.text(s.communityClaimed(s.communityStones(1), 1)),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'a reader cannot trigger a developer fetch or register a plugin',
    (tester) async {
      final fixture = CommunityFixture()..profile = reader;
      final s = await mountCommunity(
        tester,
        fixture,
        DeveloperPortalPage(repository: fixture),
      );
      expect(
        find.text(s.communityDeveloperDenied(reader.email)),
        findsOneWidget,
      );
      expect(communityField('dev-package-id'), findsNothing);
      expect(fixture.developerReads, 0);
    },
  );

  testWidgets('a developer must approve registration and can keep the draft', (
    tester,
  ) async {
    final fixture = CommunityFixture()..profile = moderator;
    final s = await mountCommunity(
      tester,
      fixture,
      DeveloperPortalPage(repository: fixture),
    );
    await tester.enterText(communityField('dev-package-id'), 'reader.dev');
    await tester.enterText(communityField('dev-package-name'), 'Reading tools');
    await pressCommunity(tester, find.text(s.communityRegister));
    expect(find.text(s.communityConfirmRegister), findsOneWidget);
    expect(fixture.registrations, isEmpty);
    await pressCommunity(tester, find.text(s.cancel));
    expect(find.text('Reading tools'), findsOneWidget);
    expect(fixture.registrations, isEmpty);
    await pressCommunity(tester, find.text(s.communityRegister));
    await pressCommunity(
      tester,
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text(s.communityRegister),
      ),
    );
    expect(fixture.registrations, [('reader.dev', 'Reading tools')]);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'announcement text stays local until a moderator confirms publication',
    (tester) async {
      final fixture = CommunityFixture()..profile = moderator;
      final s = await mountCommunity(
        tester,
        fixture,
        AdminToolsPage(repository: fixture),
      );
      await tester.ensureVisible(communityField('announcement-title'));
      await tester.enterText(communityField('announcement-title'), 'Update');
      await tester.enterText(communityField('announcement-body'), 'Details');
      await pressCommunity(tester, find.text(s.communityPost));
      expect(find.text(s.communityConfirmAnnouncement), findsOneWidget);
      expect(fixture.announcements, isEmpty);
      await pressCommunity(tester, find.text(s.cancel));
      expect(find.text('Details'), findsOneWidget);
      expect(fixture.announcements, isEmpty);
      await pressCommunity(tester, find.text(s.communityPost));
      await pressCommunity(
        tester,
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text(s.communityPost),
        ),
      );
      expect(fixture.announcements, [('Update', 'Details')]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a moderator sees conflicts and a successful decision refreshes the pending list',
    (tester) async {
      final fixture = CommunityFixture()
        ..profile = moderator
        ..proofs = const [
          PaymentProofItem(
            id: 'pending',
            userId: 'other',
            badgeId: 'blue',
            transactionId: 'transaction',
            paymentMethod: 'bank',
            status: ModerationStatus.pending,
          ),
        ]
        ..moderationProblem = CommunityIssue.conflict;
      final s = await mountCommunity(
        tester,
        fixture,
        AdminToolsPage(repository: fixture),
      );
      await pressCommunity(tester, find.byTooltip(s.communityApproveProof));
      expect(fixture.moderation.single, ('pending', ModerationStatus.approved));
      expect(find.text(s.communityConflict), findsOneWidget);
      expect(find.byTooltip(s.communityRejectProof), findsOneWidget);
      fixture.moderationProblem = null;
      await pressCommunity(tester, find.byTooltip(s.communityRejectProof));
      expect(fixture.moderation.last, ('pending', ModerationStatus.rejected));
      expect(fixture.adminReads, 2);
      expect(find.text(s.communityNonePending), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
