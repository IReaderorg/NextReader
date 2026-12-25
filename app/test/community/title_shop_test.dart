import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/community/community_services.dart';
import 'package:nextreader/features/community/presentation/feature_store_page.dart';
import 'package:nextreader/features/community/presentation/leaderboard_profile_page.dart';
import 'package:nextreader/l10n/app_strings.dart';

import 'community_fixture.dart';

class _Shop extends CommunityFixture implements TitleRepository {
  _Shop() {
    profile = const CloudProfile(
      id: 'reader',
      username: 'reader',
      email: 'reader@example.org',
      spiritStones: 150,
    );
  }

  int reads = 0;
  bool enabled = false;
  bool committed = false;
  String? active = 'earned';
  final writes = <(String, String, int)>[];
  final equips = <(String, String?)>[];

  @override
  Future<TitleShelf> fetchTitles() async => (
    scope: (++reads).toString(),
    purchaseEnabled: enabled,
    owned: [
      (
        id: 'earned',
        name: 'Spring challenge',
        rarity: 'EPIC',
        active: active == 'earned',
      ),
      if (committed)
        (id: 'title_bookworm', name: 'Bookworm', rarity: 'RARE', active: false),
    ],
  );

  @override
  Future<void> equipTitle({required String scope, String? titleId}) async {
    equips.add((scope, titleId));
    active = titleId;
  }

  @override
  Future<int> purchaseTitle({
    required String scope,
    required String titleId,
    required int cost,
  }) async {
    writes.add((scope, titleId, cost));
    committed = true;
    throw CommunityBackendException(
      CommunityIssue.partial,
      operation: 'purchase_title',
    );
  }
}

void main() {
  testWidgets('a signed-out visitor only sees price labels', (tester) async {
    final fixture = _Shop()..profile = null;
    final s = await mountCommunity(
      tester,
      fixture,
      SpiritStonesWalletPage(
        repository: fixture,
        onSignIn: showCloudProfilePage,
      ),
    );
    expect(fixture.reads, 0);
    expect(find.text(s.communityBookworm), findsOneWidget);
    expect(communityField('purchase-title_bookworm'), findsNothing);
    expect(communityField('equip-earned'), findsNothing);
  });

  testWidgets(
    'an earned title can be equipped even while purchases are unavailable',
    (tester) async {
      final fixture = _Shop();
      final s = await mountCommunity(
        tester,
        fixture,
        SpiritStonesWalletPage(
          repository: fixture,
          onSignIn: showCloudProfilePage,
        ),
      );
      expect(find.text('Spring challenge'), findsOneWidget);
      expect(find.text(s.titleEquipped), findsOneWidget);
      expect(communityField('purchase-title_bookworm'), findsNothing);
      await pressCommunity(tester, communityField('equip-earned'));
      expect(fixture.equips.single, ('1', null));
      expect(find.text(s.titleEquipped), findsNothing);
      await pressCommunity(tester, communityField('equip-earned'));
      expect(fixture.equips.last, ('2', 'earned'));
      expect(fixture.writes, isEmpty);
    },
  );

  testWidgets(
    'exact cost, cancellation and uncertain delivery never replay a charge',
    (tester) async {
      final fixture = _Shop()..enabled = true;
      final s = await mountCommunity(
        tester,
        fixture,
        SpiritStonesWalletPage(
          repository: fixture,
          onSignIn: showCloudProfilePage,
        ),
      );
      final purchase = communityField('purchase-title_bookworm');
      expect(
        tester
            .widget<FilledButton>(communityField('purchase-title_speed_reader'))
            .onPressed,
        isNull,
      );
      await pressCommunity(tester, purchase);
      expect(
        find.text(
          s.communityRedeem(s.communityBookworm, s.communityStones(100)),
        ),
        findsOneWidget,
      );
      expect(fixture.writes, isEmpty);
      await pressCommunity(tester, find.text(s.cancel));
      expect(fixture.writes, isEmpty);
      await pressCommunity(tester, purchase);
      await pressCommunity(
        tester,
        find.widgetWithText(FilledButton, s.communityRedeemAction),
      );
      expect(fixture.writes.single, ('1', 'title_bookworm', 100));
      expect(fixture.reads, 2);
      expect(purchase, findsNothing);
      expect(communityField('equip-title_bookworm'), findsOneWidget);
      expect(fixture.equips, isEmpty);
    },
  );
}
