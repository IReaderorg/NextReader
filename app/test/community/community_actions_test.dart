import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/features/community/community_services.dart';
import 'package:omnira/features/community/presentation/community_hub_page.dart';
import 'package:omnira/features/community/presentation/developer_admin_page.dart';
import 'package:omnira/features/community/presentation/feature_store_page.dart';
import 'package:omnira/features/community/presentation/leaderboard_profile_page.dart';
import 'package:omnira/features/community/presentation/stories_gallery_page.dart';
import 'package:omnira/l10n/app_strings.dart';

import 'community_fixture.dart';

String _reviewedDetail(AppStrings s, String audience) =>
    [audience, s.communitySignedIn('\u2068${reader.email}\u2069')].join('\n\n');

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
      expect(
        find.text(_reviewedDetail(s, s.communityStoryAudience)),
        findsOneWidget,
      );
      expect(find.textContaining('opaque-'), findsNothing);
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
      expect(fixture.submissionReviews, ['story']);
      expect(fixture.submissionTokens, [
        ('story', 'opaque-story-1'),
        ('story', 'opaque-story-1'),
      ]);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text(firstBook.title), findsOneWidget);
      expect(find.text(s.communityPublishedStory), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a pending story review is single and expires on background', (
    tester,
  ) async {
    final pending = Completer<CommunityReviewApproval?>();
    final fixture = CommunityFixture()..pendingSubmission = pending;
    final s = await mountCommunity(
      tester,
      fixture,
      CommunityStoriesPage(repository: fixture),
    );
    final publish = find.text(s.communityPublish);
    await tester.tap(publish);
    await tester.pump();
    await tester.tap(publish);
    expect(fixture.submissionReviews, ['story']);
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    pending.complete((
      account: reader.email,
      destination: 'https://project.example.org',
      approval: 'expired',
    ));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(fixture.submissionTokens, isEmpty);
    fixture.pendingSubmission = null;
    await pressCommunity(tester, publish);
    expect(fixture.submissionReviews, ['story', 'story']);
    expect(communityField('story-title'), findsOneWidget);
    await pressCommunity(tester, find.text(s.cancel));
    expect(fixture.stories, isEmpty);
  });

  testWidgets('missing identity blocks the story form', (tester) async {
    final fixture = CommunityFixture()
      ..pendingSubmission = (Completer<CommunityReviewApproval?>()
        ..complete(null));
    final s = await mountCommunity(
      tester,
      fixture,
      CommunityStoriesPage(repository: fixture),
    );
    await pressCommunity(tester, find.text(s.communityPublish));
    expect(find.text(s.communityInvalidResponse), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(fixture.submissionTokens, isEmpty);
  });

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

  testWidgets('artwork submits only with the displayed account review', (
    tester,
  ) async {
    final fixture = CommunityFixture()..profile = reader;
    final s = await mountCommunity(
      tester,
      fixture,
      CharacterArtGalleryPage(repository: fixture),
    );
    await pressCommunity(tester, find.text(s.communitySubmitArt));
    expect(
      find.text(_reviewedDetail(s, s.communityArtAudience)),
      findsOneWidget,
    );
    expect(fixture.submissionReviews, ['art']);
    expect(fixture.submissionTokens, isEmpty);
    await tester.enterText(communityField('art-character'), art.characterName);
    await tester.enterText(communityField('art-novel'), art.bookTitle);
    await tester.enterText(communityField('art-image-url'), art.imageUrl);
    await pressCommunity(
      tester,
      find.widgetWithText(FilledButton, s.communitySubmit),
    );
    expect(fixture.submissionTokens, [('art', 'opaque-art-1')]);
    expect(find.text(s.communityArtSubmitted), findsOneWidget);
  });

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
    await tester.scrollUntilVisible(
      find.text(badge.name),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await pressCommunity(tester, find.byTooltip(detail));
    expect(fixture.spends, isEmpty);
    expect(find.text(_reviewedDetail(s, detail)), findsOneWidget);
    await pressCommunity(tester, find.text(s.cancel));
    expect(fixture.spends, isEmpty);
    expect(fixture.submissionTokens, isEmpty);
    await pressCommunity(tester, find.byTooltip(detail));
    expect(fixture.submissionReviews, ['badge', 'badge']);
    await pressCommunity(
      tester,
      find.widgetWithText(FilledButton, s.communityRedeemAction),
    );
    expect(fixture.spends, [(badge.id, 2)]);
    expect(fixture.submissionTokens, [('badge', 'opaque-badge-2')]);
    expect(
      find.text(s.communityUnlockedBadge(badge.name, s.communityStones(7))),
      findsOneWidget,
    );
  });

  testWidgets('payment proof uses only the approved wallet destination', (
    tester,
  ) async {
    final fixture = CommunityFixture()
      ..profile = reader
      ..badges = [badge];
    final s = await mountCommunity(
      tester,
      fixture,
      SpiritStonesWalletPage(
        repository: fixture,
        onSignIn: showCloudProfilePage,
      ),
    );
    final open = find.widgetWithText(FilledButton, s.communitySubmit);
    await tester.scrollUntilVisible(
      open,
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await pressCommunity(tester, open);
    expect(
      find.text(_reviewedDetail(s, s.communityProofAudience)),
      findsOneWidget,
    );
    expect(fixture.submissionReviews, ['proof']);
    expect(fixture.submissionTokens, isEmpty);
    await tester.enterText(communityField('proof-method'), 'Transfer');
    await tester.enterText(communityField('proof-transaction'), 'receipt-1');
    await pressCommunity(
      tester,
      find.widgetWithText(FilledButton, s.communitySubmitProof),
    );
    expect(fixture.submissionTokens, [('proof', 'opaque-proof-1')]);
    expect(find.text(s.communityProofSubmitted), findsOneWidget);
  });

  testWidgets('wallet sign-in and profile keep the same account on return', (
    tester,
  ) async {
    final service = CommunityFixture();
    final fallback = CommunityFixture();
    final s = await mountCommunity(
      tester,
      fallback,
      Scaffold(
        body: Builder(
          builder: (context) => IconButton(
            icon: const Icon(Icons.diamond_outlined),
            onPressed: () => showSpiritStonesPage(context, repository: service),
          ),
        ),
      ),
    );
    await pressCommunity(tester, find.byIcon(Icons.diamond_outlined));
    await pressCommunity(tester, find.widgetWithText(FilledButton, s.signIn));
    await tester.enterText(communityField('auth-email'), reader.email);
    await tester.enterText(communityField('auth-password'), 'test-password');
    await pressCommunity(tester, communityField('auth-submit'));
    expect(service.signs.single, (reader.email, 'test-password'));
    expect(fallback.signs, isEmpty);
    await pressCommunity(
      tester,
      find.text(s.communityStones(reader.spiritStones)).first,
    );
    expect(find.text(s.communityYourBalance), findsOneWidget);
    await pressCommunity(tester, find.byType(BackButton));
    expect(find.text(reader.effectiveName), findsOneWidget);
    await pressCommunity(tester, find.byIcon(Icons.arrow_back_rounded));
    expect(find.byType(CloudProfilePage), findsNothing);
    expect(find.byType(SpiritStonesWalletPage), findsOneWidget);
    expect(find.text(s.communityYourBalance), findsOneWidget);
    expect(find.text(s.communityWalletSignIn), findsNothing);
  });

  testWidgets('wallet rejects repeat taps and reports a prior claim', (
    tester,
  ) async {
    final pending = Completer<DailyCheckinResult>();
    final fixture = CommunityFixture()
      ..profile = reader
      ..pendingClaim = pending;
    final s = await mountCommunity(
      tester,
      fixture,
      SpiritStonesWalletPage(
        repository: fixture,
        onSignIn: showCloudProfilePage,
      ),
    );
    final checkIn = find.widgetWithText(FilledButton, s.communityCheckIn);
    await tester.scrollUntilVisible(
      checkIn,
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await pressCommunity(tester, checkIn);
    expect(find.byType(AlertDialog), findsNothing);
    expect(fixture.dailyClaims, 1);
    expect(tester.widget<FilledButton>(checkIn).onPressed, isNull);
    await tester.tapAt(tester.getCenter(checkIn));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(fixture.dailyClaims, 1);

    // The refreshed balance differs from both the old balance and old + reward.
    fixture.profile = CloudProfile(
      id: reader.id,
      username: reader.username,
      email: reader.email,
      spiritStones: 13,
      checkinStreak: 4,
    );
    pending.complete(
      const DailyCheckinResult(alreadyClaimed: true, streakDay: 4, reward: 2),
    );
    await tester.pumpAndSettle();
    expect(find.text(s.communityCheckedIn(4)), findsOneWidget);
    expect(
      find.text(s.communityClaimed(s.communityStones(2), 4)),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.text(s.formatNumber(13)),
      ),
      findsOneWidget,
    );
    expect(fixture.dailyClaims, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the wallet localizes a single daily reward', (tester) async {
    final fixture = CommunityFixture()..profile = reader;
    final s = await mountCommunity(
      tester,
      fixture,
      SpiritStonesWalletPage(
        repository: fixture,
        onSignIn: showCloudProfilePage,
      ),
    );
    final checkIn = find.widgetWithText(FilledButton, s.communityCheckIn);
    await tester.scrollUntilVisible(
      checkIn,
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await pressCommunity(tester, checkIn);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.textContaining('https://project.example.org'), findsNothing);
    expect(fixture.submissionReviews, ['check_in']);
    expect(find.textContaining('opaque-'), findsNothing);
    expect(fixture.dailyClaims, 1);
    expect(fixture.submissionTokens, [('check_in', 'opaque-check_in-1')]);
    expect(
      find.text(s.communityClaimed(s.communityStones(1), 1)),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('replacing the wallet retires an in-flight check-in', (
    tester,
  ) async {
    final pending = Completer<CommunityReviewApproval?>();
    final first = CommunityFixture()
      ..profile = reader
      ..pendingSubmission = pending;
    final next = CommunityFixture()..profile = reader;
    final owner = ValueNotifier(first);
    addTearDown(owner.dispose);
    final s = await mountCommunity(
      tester,
      first,
      ValueListenableBuilder(
        valueListenable: owner,
        builder: (_, repository, _) => SpiritStonesWalletPage(
          repository: repository,
          onSignIn: showCloudProfilePage,
        ),
      ),
    );
    final checkIn = find.widgetWithText(FilledButton, s.communityCheckIn);
    await tester.scrollUntilVisible(
      checkIn,
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(checkIn);
    await tester.pump();
    owner.value = next;
    await tester.pumpAndSettle();
    pending.complete((
      account: 'reader@example.org',
      destination: 'https://project.example.org',
      approval: 'opaque-check_in-1',
    ));
    await tester.pumpAndSettle();
    expect(first.dailyClaims, 0);
    expect(next.dailyClaims, 0);
    await tester.scrollUntilVisible(
      checkIn,
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await pressCommunity(tester, checkIn);
    expect(next.submissionReviews, ['check_in']);
    expect(next.dailyClaims, 1);
    expect(first.dailyClaims, 0);
  });

  testWidgets('retry after a lost response reads the wallet without claiming', (
    tester,
  ) async {
    final pending = Completer<DailyCheckinResult>();
    final fixture = CommunityFixture()
      ..profile = reader
      ..pendingClaim = pending;
    final s = await mountCommunity(
      tester,
      fixture,
      SpiritStonesWalletPage(
        repository: fixture,
        onSignIn: showCloudProfilePage,
      ),
    );
    final checkIn = find.widgetWithText(FilledButton, s.communityCheckIn);
    await tester.scrollUntilVisible(
      checkIn,
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await pressCommunity(tester, checkIn);
    pending.completeError(
      const CommunityBackendException(
        CommunityIssue.timeout,
        operation: 'check_in',
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(s.communityTimeout), findsOneWidget);
    expect(find.text(s.communityYourBalance), findsNothing);
    expect(checkIn, findsNothing);
    await pressCommunity(tester, find.text(s.retry));
    expect(find.text(s.communityYourBalance), findsOneWidget);
    expect(fixture.dailyClaims, 1);
    expect(fixture.submissionReviews, ['check_in']);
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

  test('checkedInToday matches Supabase UTC date boundaries', () {
    final now = DateTime.utc(2026, 12, 29, 4, 15);
    CloudProfile withDate(String date) => CloudProfile(
      id: reader.id,
      email: reader.email,
      username: reader.username,
      lastCheckinDate: date,
    );

    expect(withDate('').checkedInToday(now: now), isFalse);
    expect(withDate('2026-12-28').checkedInToday(now: now), isFalse);
    expect(withDate('2026-12-29').checkedInToday(now: now), isTrue);
    expect(withDate('2026-12-29T00:01:00Z').checkedInToday(now: now), isTrue);
    expect(
      withDate('2026-12-29T03:45:00+03:30').checkedInToday(now: now),
      isTrue,
    );
    expect(withDate('2026-12-28T23:59:59Z').checkedInToday(now: now), isFalse);
    expect(
      withDate('2026-12-29')
          .checkedInToday(now: DateTime.utc(2026, 12, 28, 23, 59, 30)),
      isTrue,
    );
    expect(withDate('2026-02-31').checkedInToday(now: now), isFalse);
  });

  testWidgets('already checked-in users do not see the check-in button', (
    tester,
  ) async {
    final todayUtc = DateTime.now().toUtc();
    String isoDate(DateTime date) =>
        '${date.year.toString().padLeft(4, '0')}-'
        '${date.month.toString().padLeft(2, '0')}-'
        '${date.day.toString().padLeft(2, '0')}';

    final claimedProfile = CloudProfile(
      id: reader.id,
      email: reader.email,
      username: reader.username,
      effectiveName: reader.effectiveName,
      spiritStones: 20,
      checkinStreak: 3,
      lastCheckinDate: isoDate(todayUtc),
    );
    final yesterdayProfile = CloudProfile(
      id: reader.id,
      email: reader.email,
      username: reader.username,
      effectiveName: reader.effectiveName,
      spiritStones: 10,
      checkinStreak: 2,
      lastCheckinDate: isoDate(todayUtc.subtract(const Duration(days: 1))),
    );

    final fixture = CommunityFixture()
      ..profile = claimedProfile
      ..hub = CommunityHubSnapshot(
        supabaseConfigured: true,
        supabaseUrl: 'https://project.example.org',
        profile: claimedProfile,
      );

    final s = await mountCommunity(
      tester,
      fixture,
      CloudProfilePage(repository: fixture),
    );
    expect(find.widgetWithText(FilledButton, s.communityCheckIn), findsNothing);
    expect(find.text(s.communityCheckIn), findsNothing);
    expect(find.text(s.communityStreak(3)), findsAtLeastNWidgets(1));
    expect(find.text(s.done), findsOneWidget);
    expect(tester.takeException(), isNull);

    await mountCommunity(
      tester,
      fixture,
      CommunityHubPage(repository: fixture),
    );
    expect(find.text(s.communityCheckIn), findsNothing);
    expect(tester.takeException(), isNull);

    await mountCommunity(
      tester,
      fixture,
      SpiritStonesWalletPage(
        repository: fixture,
        onSignIn: showCloudProfilePage,
      ),
    );
    await tester.scrollUntilVisible(
      find.text(s.done),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.widgetWithText(FilledButton, s.communityCheckIn), findsNothing);
    expect(find.text(s.communityCheckIn), findsNothing);
    expect(find.text(s.done), findsOneWidget);
    expect(tester.takeException(), isNull);

    fixture
      ..profile = yesterdayProfile
      ..hub = CommunityHubSnapshot(
        supabaseConfigured: true,
        supabaseUrl: 'https://project.example.org',
        profile: yesterdayProfile,
      );
    await mountCommunity(
      tester,
      fixture,
      CloudProfilePage(repository: fixture),
    );
    expect(
      find.widgetWithText(FilledButton, s.communityCheckIn),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
