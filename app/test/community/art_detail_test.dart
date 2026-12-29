import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/features/community/community_services.dart';
import 'package:omnira/features/community/presentation/art_detail.dart';
import 'package:omnira/l10n/app_strings.dart';

import 'community_fixture.dart';

const _art = CharacterArtItem(
  id: 'public-image',
  characterName: 'Scout',
  bookTitle: 'Northern shore',
  imageUrl: 'https://art.example.org/public-image.png',
  submitterUsername: 'Illustrator',
  aiModel: 'Model name',
  prompt: 'A reader on a hill',
  likesCount: 2,
);

class _Gallery extends CommunityFixture
    implements CharacterArtDetails, DiscordSharing {
  final requests = <(String, String, bool)>[];
  final reports = <(String, String, bool)>[];
  final saves = <Uint8List>[];
  bool? changed;
  bool rejectLike = false;
  bool emptyImage = false;
  bool liked = false;
  final image = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
  );

  @override
  Future<Uint8List> artDetail(
    String artId,
    String approvedUrl, {
    required bool approved,
  }) async {
    requests.add((artId, approvedUrl, approved));
    return emptyImage ? Uint8List(0) : image;
  }

  @override
  Future<bool> toggleCharacterArtLike(String artId) async {
    expect(artId, _art.id);
    if (rejectLike) {
      throw const CommunityBackendException(
        CommunityIssue.rejected,
        operation: 'art_like',
      );
    }
    return liked = !liked;
  }

  @override
  Future<bool> saveArtwork(Uint8List bytes) async {
    saves.add(bytes);
    return true;
  }

  @override
  Future<void> reportArt(
    String artId,
    String reason, {
    required bool approved,
  }) async {
    reports.add((artId, reason, approved));
  }
}

Future<AppStrings> _open(WidgetTester tester, _Gallery gallery) async {
  final s = await mountCommunity(
    tester,
    gallery,
    Scaffold(
      body: Builder(
        builder: (context) => IconButton(
          icon: const Icon(Icons.image_rounded),
          onPressed: () async {
            gallery.changed = await showArtDetail(
              context,
              repository: gallery,
              art: _art,
            );
          },
        ),
      ),
    ),
    locale: 'es',
  );
  await pressCommunity(tester, find.byIcon(Icons.image_rounded));
  return s;
}

void main() {
  testWidgets(
    'a full image requires consent, zoom is bounded and saving is separate',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(340, 670));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final gallery = _Gallery();
      final s = await _open(tester, gallery);
      expect(gallery.requests, isEmpty);
      expect(find.text(s.artDetailSave), findsNothing);
      await pressCommunity(tester, find.text(s.artDetailLoad));
      expect(find.text(s.artDetailApproval('art.example.org')), findsOneWidget);
      expect(find.textContaining(_art.imageUrl), findsNothing);
      await pressCommunity(tester, find.text(s.cancel));
      expect(gallery.requests, isEmpty);
      await pressCommunity(tester, find.text(s.artDetailLoad));
      await pressCommunity(
        tester,
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(FilledButton),
        ),
      );
      expect(gallery.requests.single, (_art.id, _art.imageUrl, true));
      expect(gallery.saves, isEmpty);
      for (var i = 0; i < 4; i++) {
        await pressCommunity(tester, find.byTooltip(s.artDetailZoomIn));
      }
      expect(find.text(s.artDetailZoomPercent('400')), findsOneWidget);
      await pressCommunity(tester, find.byTooltip(s.artDetailResetZoom));
      expect(find.text(s.artDetailZoomPercent('100')), findsOneWidget);
      await pressCommunity(tester, find.text(s.artDetailSave));
      expect(gallery.saves.single, same(gallery.image));
      expect(gallery.requests, hasLength(1));
    },
  );

  testWidgets('retry reuses approval for the same image in this view', (
    tester,
  ) async {
    final gallery = _Gallery()..emptyImage = true;
    final s = await _open(tester, gallery);
    await pressCommunity(tester, find.text(s.artDetailLoad));
    await pressCommunity(
      tester,
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(FilledButton),
      ),
    );
    expect(gallery.requests, hasLength(1));
    expect(find.text(s.artDetailSave), findsNothing);
    gallery.emptyImage = false;
    await pressCommunity(tester, find.text(s.artDetailLoad));
    expect(find.byType(AlertDialog), findsNothing);
    expect(gallery.requests, List.filled(2, (_art.id, _art.imageUrl, true)));
    expect(find.text(s.artDetailSave), findsOneWidget);
  });

  testWidgets(
    'a rejected like stays unselected and does not invalidate the gallery',
    (tester) async {
      final gallery = _Gallery()..rejectLike = true;
      final s = await _open(tester, gallery);
      await pressCommunity(tester, find.byTooltip(s.communityLike));
      expect(find.text(s.communityRejected), findsOneWidget);
      expect(find.byTooltip(s.communityUnlike), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(gallery.changed, isFalse);
    },
  );

  testWidgets(
    'accepted likes refresh on Back, and sharing excludes links and prompts',
    (tester) async {
      final gallery = _Gallery();
      final s = await _open(tester, gallery);
      await pressCommunity(tester, find.byTooltip(s.communityLike));
      expect(find.byTooltip(s.communityUnlike), findsOneWidget);
      await pressCommunity(tester, find.byTooltip(s.artDetailShare));
      final summary = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(SelectableText),
      );
      final text = tester.widget<SelectableText>(summary).data!;
      expect(text, contains(_art.characterName));
      expect(text, contains(_art.submitterUsername));
      expect(text, isNot(contains(_art.imageUrl)));
      expect(text, isNot(contains(_art.prompt)));
      await pressCommunity(tester, find.text(s.cancel));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(gallery.changed, isTrue);
      expect(gallery.requests, isEmpty);
    },
  );

  testWidgets('a report sends one selected reason only after confirmation', (
    tester,
  ) async {
    final gallery = _Gallery();
    final s = await _open(tester, gallery);
    await pressCommunity(tester, find.byTooltip(s.artDetailReport));
    await pressCommunity(tester, find.text(s.artDetailSpam));
    expect(gallery.reports, isEmpty);
    await pressCommunity(tester, find.text(s.cancel));
    expect(gallery.reports, isEmpty);
    await pressCommunity(tester, find.byTooltip(s.artDetailReport));
    await pressCommunity(tester, find.text(s.artDetailWrongBook));
    await pressCommunity(tester, find.text(s.artDetailSendReport));
    expect(gallery.reports.single, (_art.id, s.artDetailWrongBook, true));
    expect(find.byTooltip(s.artDetailReport), findsNothing);
    expect(gallery.requests, isEmpty);
  });
}
