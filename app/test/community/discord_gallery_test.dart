import 'package:flutter_test/flutter_test.dart';
import 'package:omnira/features/community/community_services.dart';
import 'package:omnira/features/community/presentation/stories_gallery_page.dart';
import 'package:omnira/l10n/app_strings.dart';

import 'community_fixture.dart';

class _Gallery extends CommunityFixture
    implements DiscordSharing, CharacterArtDetails {
  final List<ArtworkReceipt> recent = [];
  final List<String> queries = [];
  int generalLoads = 0;

  @override
  List<ArtworkReceipt> recentArtwork(int? session) => recent;

  @override
  Future<List<CharacterArtItem>> artForBook(
    String bookTitle, {
    required bool approved,
  }) async {
    expect(approved, isTrue);
    queries.add(bookTitle);
    return const [];
  }

  @override
  Future<List<CharacterArtItem>> fetchApprovedCharacterArt({
    int limit = 50,
  }) async {
    generalLoads++;
    return const [];
  }
}

void main() {
  testWidgets('a book is searched only after approval', (tester) async {
    final fixture = _Gallery();
    const title = 'The Western Road';
    final s = await mountCommunity(
      tester,
      fixture,
      CharacterArtGalleryPage(repository: fixture, bookTitle: title),
    );
    expect(find.text(s.artGalleryDiscord), findsOneWidget);
    expect(fixture.generalLoads, 0);
    expect(fixture.queries, isEmpty);
    await pressCommunity(tester, find.text(s.artGalleryTitleSearch));
    expect(find.text(s.artGalleryTitleConsent(title)), findsOneWidget);
    await pressCommunity(tester, find.text(s.cancel));
    expect(fixture.queries, isEmpty);
    await pressCommunity(tester, find.text(s.artGalleryTitleSearch));
    await pressCommunity(tester, find.text(s.search));
    expect(fixture.queries, [title]);
    expect(fixture.generalLoads, 0);
    expect(find.text(s.communityNoArt), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await pressCommunity(tester, find.text(s.artGalleryTitleSearch));
    expect(find.text(s.artGalleryTitleConsent(title)), findsNothing);
    expect(fixture.queries, [title, title]);
  });

  testWidgets('forgetting an entry only affects the local recent list', (
    tester,
  ) async {
    final fixture = _Gallery();
    fixture.recent.add((
      character: 'Rook',
      title: 'The Western Road',
      author: 'Writer',
      description: 'First post',
      model: 'Example',
    ));
    final s = await mountCommunity(
      tester,
      fixture,
      CharacterArtGalleryPage(repository: fixture),
    );
    expect(find.text('Rook'), findsOneWidget);
    await pressCommunity(tester, find.byTooltip(s.artModelsForget));
    expect(fixture.recent, isEmpty);
    expect(find.text(s.artGalleryEmpty), findsOneWidget);
    expect(fixture.generalLoads, 0);
  });
}
