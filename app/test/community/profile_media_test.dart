import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/community/community_services.dart';
import 'package:nextreader/features/community/presentation/leaderboard_profile_page.dart';
import 'package:nextreader/features/security/domain/app_lock.dart';
import 'package:nextreader/features/security/security_controller.dart';
import 'package:nextreader/l10n/app_strings.dart';

import '../security/session_case.dart' show TestVault, TestVerifier;
import 'community_fixture.dart';

const _account = CloudProfile(
  id: 'my-profile',
  email: 'reader@example.org',
  username: 'Reader',
  avatarUrl: 'https://photos.example.org/small.png',
  coverUrl: 'https://covers.example.org/banner.png',
);

Uint8List _pixel() => base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

class _MediaFixture extends CommunityFixture implements ProfileActivity {
  _MediaFixture() {
    profile = _account;
  }

  final pictures = <(String, String, bool)>[];
  final coverResponse = Completer<Uint8List>();
  final edits = <(String?, String?, String?)>[];
  bool rejected = false;
  int loads = 0;

  @override
  Future<ProfileSummary> localSummary(CloudProfile profile, int today) async =>
      (
        hours: 2,
        books: 1,
        chapters: 3,
        streak: 1,
        level: 1,
        xp: 3,
        progress: .5,
      );

  @override
  Future<Uint8List> avatar(
    String profileId,
    String url, {
    required bool approved,
  }) async {
    pictures.add((profileId, url, approved));
    return _pixel();
  }

  @override
  Future<Uint8List> cover(
    String profileId,
    String url, {
    required bool approved,
  }) {
    pictures.add((profileId, url, approved));
    return coverResponse.future;
  }

  @override
  Future<CloudProfile> updateProfile({
    String? username,
    String? displayName,
    String? bio,
    String? ethWalletAddress,
    String? avatarUrl,
    String? coverUrl,
    String? expectedProfileId,
  }) async {
    expect([
      username,
      displayName,
      bio,
      ethWalletAddress,
    ], everyElement(isNull));
    edits.add((expectedProfileId, avatarUrl, coverUrl));
    if (rejected) {
      throw const CommunityBackendException(
        CommunityIssue.rejected,
        operation: 'update_profile',
      );
    }
    return profile = CloudProfile(
      id: _account.id,
      email: _account.email,
      username: _account.username,
      avatarUrl: avatarUrl ?? _account.avatarUrl,
      coverUrl: coverUrl ?? _account.coverUrl,
    );
  }

  @override
  Future<ProfileSocial> social(String profileId) async {
    expect(profileId, _account.id);
    loads++;
    return (
      followers: 3,
      following: 2,
      comments: const <ProfileComment>[],
      recentActivity: List<ProfileActivityItem>.generate(
        13,
        (i) => (
          id: 'event-$i',
          activityType: i == 0 ? 'REVIEW' : 'READING',
          bookId: 'title-$i',
          bookTitle: 'Story $i',
          description: i == 0 ? '' : 'Reading story $i',
          chapterNumber: i == 0 ? 8 : null,
          createdAt: '',
        ),
      ),
    );
  }
}

class _PendingSocial extends _MediaFixture {
  final response = Completer<ProfileSocial>();
  final awards = Completer<List<RemoteAchievementItem>>();
  int evaluations = 0;

  @override
  Future<ProfileSocial> social(String profileId) => response.future;

  @override
  Future<List<RemoteAchievementItem>> evaluateAchievements() {
    evaluations++;
    return awards.future;
  }
}

Finder _confirm() => find.descendant(
  of: find.byType(AlertDialog),
  matching: find.byType(FilledButton),
);

void main() {
  for (final submitted in [false, true]) {
    testWidgets(
      'social sign-out invalidates achievement ${submitted ? "result" : "approval"}',
      (tester) async {
        final fixture = _PendingSocial();
        final s = await mountCommunity(
          tester,
          fixture,
          CloudProfilePage(repository: fixture),
        );
        await pressCommunity(tester, find.text(s.profileMediaSocial));
        await pressCommunity(
          tester,
          find.text(s.communityEvaluateAchievements),
        );
        if (submitted) {
          await pressCommunity(tester, _confirm());
          expect(fixture.evaluations, 1);
        }
        fixture.response.completeError(
          const CommunityBackendException(
            CommunityIssue.signedOut,
            operation: 'social',
          ),
        );
        await tester.pumpAndSettle();
        if (!submitted) await pressCommunity(tester, _confirm());
        fixture.awards.complete(const []);
        await tester.pumpAndSettle();
        expect(fixture.evaluations, submitted ? 1 : 0);
        expect(find.text(s.communityNoUnlocks), findsNothing);
        expect(find.text(s.profileMediaSocial), findsNothing);
      },
    );
  }

  testWidgets(
    'a declined image and a response from an earlier session stay hidden',
    (tester) async {
      final security = SecurityController(
        AppLock(TestVault(), TestVerifier()),
        protect: (_) async => true,
        authenticate: (_) async => false,
        supportsDevice: () async => false,
      );
      addTearDown(security.dispose);
      await security.load();
      final fixture = _MediaFixture();
      final s = await mountCommunity(
        tester,
        fixture,
        SecurityScope(
          controller: security,
          child: CloudProfilePage(repository: fixture),
        ),
      );
      expect(fixture.pictures, isEmpty);
      await pressCommunity(tester, find.byTooltip(s.profileLoadAvatar));
      expect(
        find.text(s.profileAvatarNotice('photos.example.org')),
        findsOneWidget,
      );
      await pressCommunity(tester, find.text(s.cancel));
      expect(fixture.pictures, isEmpty);

      await pressCommunity(tester, find.byTooltip(s.profileLoadAvatar));
      await pressCommunity(tester, _confirm());
      expect(find.byTooltip(s.profileLoadAvatar), findsNothing);
      await pressCommunity(tester, find.byTooltip(s.profileMediaLoadCover));
      expect(
        find.text(s.profileAvatarNotice('covers.example.org')),
        findsOneWidget,
      );
      await tester.tap(_confirm());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(fixture.pictures, [
        (_account.id, _account.avatarUrl, true),
        (_account.id, _account.coverUrl, true),
      ]);
      security.background();
      security.resume();
      fixture.coverResponse.complete(_pixel());
      await tester.pumpAndSettle();
      expect(find.byTooltip(s.profileLoadAvatar), findsOneWidget);
      expect(find.byTooltip(s.profileMediaLoadCover), findsOneWidget);
    },
  );

  testWidgets(
    'profile edit preserves a declined change and clears only the cover',
    (tester) async {
      final fixture = _MediaFixture()..rejected = true;
      final s = await mountCommunity(
        tester,
        fixture,
        CloudProfilePage(repository: fixture),
        locale: 'es',
      );
      await pressCommunity(tester, find.byTooltip(s.moreOptions));
      await pressCommunity(tester, find.text(s.communityEditProfile));
      final cover = communityField('profile-cover-url');
      await tester.ensureVisible(cover);
      await tester.enterText(cover, '');
      await pressCommunity(tester, find.text(s.profileReviewChanges));
      expect(fixture.edits, isEmpty);
      expect(
        find.textContaining('${s.profileMediaCoverUrl}\n${s.remove}'),
        findsOneWidget,
      );
      await pressCommunity(tester, find.text(s.save));
      expect(fixture.edits.single, (_account.id, null, ''));
      expect(find.text(s.communityRejected), findsOneWidget);
      fixture.rejected = false;
      await pressCommunity(tester, find.text(s.profileReviewChanges));
      expect(fixture.edits, hasLength(1));
      expect(
        find.textContaining('${s.profileMediaCoverUrl}\n${s.remove}'),
        findsOneWidget,
      );
      await pressCommunity(tester, find.text(s.save));
      expect(fixture.edits, hasLength(2));
      expect(fixture.edits.last, (_account.id, null, ''));
      expect(find.byTooltip(s.profileMediaLoadCover), findsNothing);
      expect(find.byTooltip(s.profileLoadAvatar), findsOneWidget);
      expect(fixture.pictures, isEmpty);
    },
  );

  testWidgets(
    'recent activity loads with social details and displays the newest twelve',
    (tester) async {
      final fixture = _MediaFixture();
      final s = await mountCommunity(
        tester,
        fixture,
        CloudProfilePage(repository: fixture),
      );
      expect(fixture.loads, 0);
      await pressCommunity(tester, find.text(s.profileMediaSocial));
      expect(fixture.loads, 1);
      expect(find.text(s.profileMediaRecent), findsOneWidget);
      expect(find.text(s.profileMediaReviewed), findsOneWidget);
      expect(
        find.text(s.communityPair('Story 0', s.profileMediaChapter('8'))),
        findsOneWidget,
      );
      expect(find.text('Reading story 11'), findsOneWidget);
      expect(find.text('Reading story 12'), findsNothing);
      expect(find.text(s.profileNoComments), findsOneWidget);
      expect(fixture.pictures, isEmpty);
    },
  );
}
