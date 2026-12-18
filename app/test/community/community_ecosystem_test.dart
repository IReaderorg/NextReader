import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/community/community_services.dart';
import 'package:nextreader/features/community/data/local_community_store.dart';
import 'package:nextreader/features/community/presentation/community_hub_page.dart';
import 'package:nextreader/features/community/presentation/developer_admin_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'Role restrictions and entitlements are strictly enforced in repository',
    () async {
      final store = LocalCommunityStore();
      final initial = await store.load();
      expect(initial.profile.role, CommunityRole.reader);
      expect(initial.spiritStones, 200);

      // Reader cannot submit developer packages, moderate, or manage entitlements.
      await expectLater(
        () => store.submitDeveloperPackage(
          packageId: 'dev.test.pack',
          name: 'Test Pack',
          version: '1.0.0',
          abiVersion: 1,
          sha256: 'a' * 64,
          notes: '',
        ),
        throwsA(isA<CommunityAccessException>()),
      );
      await expectLater(
        () => store.moderateStory(
          storyId: initial.stories.first.id,
          status: ModerationStatus.rejected,
        ),
        throwsA(isA<CommunityAccessException>()),
      );
      await expectLater(
        () => store.adminGrantEntitlement(
          featureId: 'pack.amber_eink_theme',
          grant: true,
        ),
        throwsA(isA<CommunityAccessException>()),
      );

      // Reader cannot unlock a Developer-only feature store item.
      final devPack = communityFeatureCatalog.firstWhere(
        (i) => i.id == 'pack.dev_sdk_inspector',
      );
      await expectLater(
        () => store.unlockFeature(devPack),
        throwsA(isA<CommunityAccessException>()),
      );

      // Daily check-in rewards +25 stones once per day.
      final afterCheckIn = await store.claimDailyCheckIn(20500);
      expect(afterCheckIn.spiritStones, 225);
      await expectLater(
        () => store.claimDailyCheckIn(20500),
        throwsA(isA<CommunityAccessException>()),
      );

      // Unlocking a paid Feature Store pack deducts stones and grants entitlement.
      final einkPack = communityFeatureCatalog.firstWhere(
        (i) => i.id == 'pack.amber_eink_theme',
      );
      final afterUnlock = await store.unlockFeature(einkPack);
      expect(afterUnlock.spiritStones, 165);
      expect(afterUnlock.profile.hasEntitlement(einkPack.id), isTrue);

      // Supporter donation deducts stones and sets supporter tier.
      final afterDonate = await store.donateSpiritStones(
        tierId: 'supporter.lantern',
        badgeTitle: 'Lantern Supporter',
        stones: 50,
      );
      expect(afterDonate.spiritStones, 115);
      expect(afterDonate.profile.supporterTier, 'Lantern Supporter');
      expect(afterDonate.totalDonatedStones, 50);

      // Reader publishes a story & uploads art -> both enter pending moderation queue.
      await store.publishStory(
        title: 'Tide of Stars',
        genre: 'Fantasy',
        synopsis: 'A harbor beacon awakens.',
        body: 'The lantern swung gently above the dark sea.',
      );
      final withPending = await store.submitCharacterArt(
        characterName: 'Captain Lyra',
        novelTitle: 'Tide of Stars',
        styleTag: 'Painterly',
        caption: 'Standing on the bow.',
        accentHex: 0xFF1F4E79,
      );
      expect(withPending.pendingModerationCount, 2);

      // Promote to Developer -> can unlock dev pack and submit ABI v1 package,
      // still cannot moderate or grant admin entitlements.
      await store.setRole(CommunityRole.developer, adminOverride: true);
      await store.unlockFeature(devPack);
      final withSub = await store.submitDeveloperPackage(
        packageId: 'dev.reader.sample',
        name: 'Sample Extension',
        version: '1.0.0',
        abiVersion: 1,
        sha256: 'b' * 64,
        notes: 'Initial release',
      );
      expect(withSub.pendingModerationCount, 3);
      await expectLater(
        () => store.adminGrantEntitlement(
          featureId: 'pack.audio_studio_presets',
          grant: true,
        ),
        throwsA(isA<CommunityAccessException>()),
      );

      // Promote to Moderator -> can approve pending items, still blocked from Admin grants.
      await store.setRole(CommunityRole.moderator, adminOverride: true);
      await store.moderateStory(
        storyId: withPending.stories.first.id,
        status: ModerationStatus.approved,
      );
      await expectLater(
        () => store.adminGrantEntitlement(
          featureId: 'pack.audio_studio_presets',
          grant: true,
        ),
        throwsA(isA<CommunityAccessException>()),
      );

      // Promote to Admin -> full moderation + entitlement control + audit log + persistence.
      await store.setRole(CommunityRole.admin, adminOverride: true);
      await store.moderateArt(
        artId: withPending.artItems.first.id,
        status: ModerationStatus.approved,
      );
      await store.moderateSubmission(
        submissionId: withSub.submissions.first.id,
        status: ModerationStatus.approved,
      );
      final finalState = await store.adminGrantEntitlement(
        featureId: 'pack.audio_studio_presets',
        grant: true,
      );
      expect(finalState.pendingModerationCount, 0);
      expect(
        finalState.profile.hasEntitlement('pack.audio_studio_presets'),
        isTrue,
      );
      expect(finalState.auditLog, isNotEmpty);

      // Reload from fresh store instance to verify persistence.
      final reloaded = await LocalCommunityStore().load();
      expect(reloaded.spiritStones, 115);
      expect(reloaded.profile.role, CommunityRole.admin);
      expect(
        reloaded.profile.hasEntitlement('pack.audio_studio_presets'),
        isTrue,
      );
    },
  );

  testWidgets(
    'CommunityHub enforces Developer/Admin gates in UI and navigates all modules',
    (tester) async {
      final store = LocalCommunityStore();

      await tester.pumpWidget(
        MaterialApp(home: CommunityHubPage(repository: store)),
      );
      await tester.pumpAndSettle();

      expect(find.text('Community Hub'), findsOneWidget);
      expect(find.text('Online Leaderboards'), findsOneWidget);
      expect(find.text('Feature Store'), findsOneWidget);
      expect(find.text('Spirit Stones & Donations'), findsOneWidget);

      // Reader tapping Developer Portal sees role restriction panel.
      await tester.scrollUntilVisible(find.text('Developer Portal'), 200);
      await tester.tap(find.text('Developer Portal'));
      await tester.pumpAndSettle();
      expect(find.byType(DeveloperPortalPage), findsOneWidget);
      expect(find.text('Developer role required'), findsOneWidget);

      await tester.pageBack();
      await tester.pumpAndSettle();

      // Reader tapping Admin Tools sees Moderator/Admin restriction panel.
      await tester.scrollUntilVisible(
        find.text('Admin & Moderation Tools'),
        200,
      );
      await tester.tap(find.text('Admin & Moderation Tools'));
      await tester.pumpAndSettle();
      expect(find.byType(AdminToolsPage), findsOneWidget);
      expect(find.text('Moderator or Admin role required'), findsOneWidget);

      await tester.pageBack();
      await tester.pumpAndSettle();

      // Switch local role to Admin via role chip and verify Admin Tools unlocks.
      await tester.scrollUntilVisible(find.text('Role: Reader'), -200);
      await tester.tap(find.text('Role: Reader'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Admin'));
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('Admin & Moderation Tools'),
        200,
      );
      await tester.tap(find.text('Admin & Moderation Tools'));
      await tester.pumpAndSettle();
      expect(find.text('Pending moderation queue'), findsOneWidget);
      expect(find.text('Entitlement management'), findsOneWidget);
    },
  );
}
