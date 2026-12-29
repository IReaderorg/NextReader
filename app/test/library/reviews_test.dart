import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/app_services.dart';
import 'package:omnira/features/community/community_services.dart';
import 'package:omnira/features/library/data/reviews_store.dart';
import 'package:omnira/features/library/domain/reviews.dart';
import 'package:omnira/features/library/presentation/reviews_sheet.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Community extends Fake
    implements CommunityRepository, ReviewedPublications {
  final firstLoad = Completer<List<RemoteBookReviewItem>>();
  final reviews = <RemoteBookReviewItem>[];
  int reads = 0;
  PublicReviewDraft? preview;
  String? submittedApproval;

  static const CommunityReviewApproval approval = (
    account: 'Ada',
    destination: 'https://reviews.example.org',
    approval: 'review-ticket',
  );

  @override
  Future<List<RemoteBookReviewItem>> fetchBookReviews(String bookTitle) async {
    reads++;
    return reads == 1 ? firstLoad.future : reviews;
  }

  @override
  Future<CommunityReviewApproval?> reviewPublication(
    PublicReviewDraft draft,
  ) async {
    preview = draft;
    return approval;
  }

  @override
  Future<RemoteBookReviewItem> publishBookReview(
    PublicReviewDraft draft,
    String token,
  ) async {
    submittedApproval = token;
    if (draft != preview || token != approval.approval) {
      throw StateError('Publication differs from the approved draft');
    }
    final item = RemoteBookReviewItem(
      id: 'review',
      userId: 'user',
      bookTitle: draft.bookTitle,
      rating: draft.rating,
      reviewText: draft.reviewText,
      username: 'Ada',
    );
    reviews.add(item);
    return item;
  }
}

class _TestStore extends MemoryReviewStore {
  int chapterLists = 0;
  bool failRead = false;
  bool failWrite = false;

  @override
  Future<BookReview?> getBookReview(int bookId) async {
    if (failRead) throw StateError('Read unavailable');
    return super.getBookReview(bookId);
  }

  @override
  Future<List<ChapterReview>> chapterReviews(int bookId) async {
    chapterLists++;
    return super.chapterReviews(bookId);
  }

  @override
  Future<ChapterReview?> getChapterReview(int bookId, int chapterIndex) async {
    if (failRead) throw StateError('Read unavailable');
    return super.getChapterReview(bookId, chapterIndex);
  }

  @override
  Future<void> saveBookReview(BookReview review) async {
    if (failWrite) throw StateError('Write unavailable');
    await super.saveBookReview(review);
  }

  @override
  Future<void> saveChapterReview(ChapterReview review) async {
    if (failWrite) throw StateError('Write unavailable');
    await super.saveChapterReview(review);
  }

  @override
  Future<void> deleteBookReview(int bookId) async {
    if (failWrite) throw StateError('Write unavailable');
    await super.deleteBookReview(bookId);
  }

  @override
  Future<void> deleteChapterReview(int bookId, int chapterIndex) async {
    if (failWrite) throw StateError('Write unavailable');
    await super.deleteChapterReview(bookId, chapterIndex);
  }
}

Widget _app(
  ReviewStore store,
  Widget child, {
  Locale locale = const Locale('en'),
  CommunityRepository? community,
}) => AppServicesScope(
  services: AppServices.create(
    reviews: store,
    community: community ?? _Community(),
  ),
  child: MaterialApp(
    locale: locale,
    localizationsDelegates: AppStrings.delegates,
    supportedLocales: AppStrings.supportedLocales,
    home: Scaffold(body: child),
  ),
);

Future<void> _reviewPublication(
  WidgetTester tester,
  _Community community,
  String book,
  String text, {
  bool spoiler = false,
}) async {
  final s = tester.element(find.byType(BookReviewsSheet)).l10n;
  final publish = find.text(s.reviewPublish);
  await tester.ensureVisible(publish);
  await tester.tap(publish);
  // The editor shows a busy indicator until the decision returns.
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  expect(community.preview, (
    bookTitle: book,
    chapterName: null,
    rating: 5,
    reviewText: text,
  ));
  const approval = _Community.approval;
  final dialog = find.byType(AlertDialog);
  for (final detail in [
    s.communitySignedIn('\u2068${approval.account}\u2069'),
    spoiler ? s.reviewPublishSpoilers : s.reviewPublishAudience,
    s.reviewShareTitle(book, 5),
    text,
  ]) {
    expect(
      find.descendant(of: dialog, matching: find.textContaining(detail)),
      findsOneWidget,
    );
  }
  expect(find.textContaining(approval.destination), findsNothing);
  expect(find.textContaining(approval.approval), findsNothing);
  expect(community.submittedApproval, isNull);
  expect(community.reviews, isEmpty);
}

Future<void> _confirmDelete(
  WidgetTester tester,
  Finder trigger,
  String title,
) async {
  final s = tester.element(trigger).l10n;
  await tester.tap(trigger);
  await tester.pumpAndSettle();
  final dialog = find.widgetWithText(AlertDialog, s.reviewDeleteLocalHint);
  expect(
    find.descendant(of: dialog, matching: find.text(title)),
    findsOneWidget,
  );
  await tester.tap(find.descendant(of: dialog, matching: find.text(s.delete)));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'public lookup requires a tap and a late reply cannot erase a new review',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final community = _Community();
      await tester.pumpWidget(
        _app(
          _TestStore(),
          const BookReviewsSheet(bookId: 7, bookTitle: 'Sea'),
          community: community,
        ),
      );
      await tester.pumpAndSettle();
      expect(community.reads, 0);
      final findReviews = find.text('Find community reviews');
      await tester.ensureVisible(findReviews);
      await tester.tap(findReviews);
      await tester.pumpAndSettle();
      expect(community.reads, 1);
      expect(community.reviews, isEmpty);
      await tester.enterText(
        find.widgetWithText(TextField, 'Review notes'),
        'New review',
      );
      await _reviewPublication(tester, community, 'Sea', 'New review');
      final s = tester.element(find.byType(BookReviewsSheet)).l10n;
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text(s.reviewPublish),
        ),
      );
      await tester.pumpAndSettle();
      expect(community.submittedApproval, _Community.approval.approval);
      expect(community.reviews.single.reviewText, 'New review');
      expect(community.reads, 1);
      expect(find.text('Ada'), findsOneWidget);
      community.firstLoad.complete([]);
      await tester.pumpAndSettle();
      expect(find.text('Ada'), findsOneWidget);
      await tester.ensureVisible(findReviews);
      await tester.tap(findReviews);
      await tester.pumpAndSettle();
      expect(community.reads, 2);
      expect(find.text('Ada'), findsOneWidget);
    },
  );

  testWidgets(
    'a spoiler review requires consent and dismissal keeps the local draft',
    (tester) async {
      final community = _Community();
      await tester.pumpWidget(
        _app(
          _TestStore(),
          const BookReviewsSheet(bookId: 7, bookTitle: 'El puerto'),
          locale: const Locale('es'),
          community: community,
        ),
      );
      await tester.pumpAndSettle();
      final s = tester.element(find.byType(BookReviewsSheet)).l10n;
      await tester.enterText(
        find.widgetWithText(TextField, s.reviewNotes),
        'Mi borrador',
      );
      await tester.tap(find.text(s.reviewSpoilers));
      await tester.pumpAndSettle();
      await _reviewPublication(
        tester,
        community,
        'El puerto',
        'Mi borrador',
        spoiler: true,
      );
      expect(find.text('¿Publicar esta reseña?'), findsOneWidget);
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text(s.cancel),
        ),
      );
      await tester.pumpAndSettle();
      expect(community.submittedApproval, isNull);
      expect(community.reviews, isEmpty);
      expect(find.text('Mi borrador'), findsOneWidget);
      expect(community.reads, 0);
      community.firstLoad.complete([]);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('review load recovery uses the active locale', (tester) async {
    final store = _TestStore()..failRead = true;
    await tester.pumpWidget(
      _app(
        store,
        const BookReviewStrip(bookId: 7, bookTitle: 'El puerto'),
        locale: const Locale('es'),
      ),
    );
    await tester.pumpAndSettle();
    final strings = tester.element(find.byType(BookReviewStrip)).l10n;
    expect(strings.locale.languageCode, 'es');
    expect(find.text(strings.retry), findsOneWidget);
    expect(find.text('Retry'), findsNothing);
    store.failRead = false;
    await tester.tap(find.text(strings.retry));
    await tester.pumpAndSettle();
    expect(find.text('Aún no hay reseñas'), findsOneWidget);
    await tester.tap(find.byTooltip('Escribir una reseña'));
    await tester.pumpAndSettle();
    expect(find.text('Reseña del libro'), findsOneWidget);
    expect(find.text('Notas de la reseña'), findsOneWidget);
    expect(find.text('Guardar reseña'), findsOneWidget);
    expect(find.byTooltip('1 estrella'), findsOneWidget);
    expect(find.byTooltip('4 estrellas'), findsOneWidget);
  });

  testWidgets(
    'Arabic review failures keep Retry visible and accessible at large scale',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 680));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = _TestStore()..failRead = true;
      await tester.pumpWidget(
        _app(
          store,
          const MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(1.6)),
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: 16),
              child: BookReviewStrip(bookId: 7, bookTitle: 'البحر'),
            ),
          ),
          locale: const Locale('ar'),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final strings = tester.element(find.byType(BookReviewStrip)).l10n;
      final retry = find.text('إعادة المحاولة');
      expect(
        tester.getSemantics(find.text(strings.reviewLoadFailed)),
        isSemantics(isLiveRegion: true),
      );
      expect(
        tester.getSemantics(retry),
        isSemantics(
          isButton: true,
          isEnabled: true,
          hasTapAction: true,
          label: strings.retry,
        ),
      );
      store.failRead = false;
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(find.text(strings.reviewEmpty), findsOneWidget);
      expect(retry, findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Arabic chapter counts use dual forms on narrow screens', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 680));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final store = _TestStore();
    for (final i in [0, 1]) {
      await store.saveChapterReview(
        ChapterReview(
          bookId: 7,
          chapterIndex: i,
          chapterTitle: 'البحر',
          rating: 4,
          note: '',
          updatedAt: DateTime.utc(2026),
        ),
      );
    }
    await tester.pumpWidget(
      _app(
        store,
        const BookReviewStrip(bookId: 7, bookTitle: 'البحر'),
        locale: const Locale('ar'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('مراجعتان لفصلين'), findsOneWidget);
    await tester.tap(find.byTooltip('كتابة مراجعة'));
    await tester.pumpAndSettle();
    expect(find.text('مراجعة الكتاب'), findsOneWidget);
    expect(find.byTooltip('نجمة واحدة'), findsOneWidget);
    expect(find.byTooltip('نجمتان'), findsOneWidget);
    final strings = tester.element(find.byType(BookReviewsSheet)).l10n;
    expect(find.byTooltip('${strings.formatNumber(4)} نجوم'), findsOneWidget);
  });

  testWidgets(
    'large review sheets mount visible rows and keep the draft on chapter deletion',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = _TestStore();
      for (var i = 0; i < 150; i++) {
        await store.saveChapterReview(
          ChapterReview(
            bookId: 7,
            chapterIndex: i,
            chapterTitle: 'Journey $i',
            rating: 4,
            note: 'The sea',
            updatedAt: DateTime.utc(2026),
          ),
        );
      }
      await tester.pumpWidget(
        _app(
          store,
          const BookReviewsSheet(bookId: 7, bookTitle: 'Iron Citadel'),
        ),
      );
      await tester.pumpAndSettle();
      final deletes = find.byTooltip(
        'Delete chapter review',
        skipOffstage: false,
      );
      expect(deletes.evaluate().length, lessThan(30));
      await tester.enterText(
        find.widgetWithText(TextField, 'Headline (optional)'),
        'Keep this',
      );
      await tester.ensureVisible(deletes.first);
      await tester.pumpAndSettle();
      await _confirmDelete(tester, deletes.first, 'Journey 0');
      expect(await store.getChapterReview(7, 0), isNull);
      expect(find.text('Keep this'), findsOneWidget);
    },
  );

  testWidgets('review strip reads scoped reviews and retries failed loads', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final store = _TestStore()..failRead = true;
    await store.saveBookReview(
      BookReview(
        bookId: 42,
        rating: 4,
        headline: 'Must read',
        body: 'A memorable ending.',
        spoiler: true,
        updatedAt: DateTime.utc(2026),
      ),
    );
    await tester.pumpWidget(
      _app(store, const BookReviewStrip(bookId: 42, bookTitle: 'Iron Citadel')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Could not load reviews.'), findsOneWidget);
    expect(find.text('No reviews yet'), findsNothing);
    store.failRead = false;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('4/5 · Must read'), findsOneWidget);
    expect(store.chapterLists, 0);
  });

  testWidgets('book editor keeps unsaved content when a write fails', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final store = _TestStore();
    await tester.pumpWidget(
      _app(store, const BookReviewStrip(bookId: 42, bookTitle: 'Iron Citadel')),
    );
    await tester.pumpAndSettle();
    expect(find.text('No reviews yet'), findsOneWidget);
    store.failRead = true;
    await tester.tap(find.byTooltip('Write a review'));
    await tester.pumpAndSettle();
    expect(find.text('Could not load reviews.'), findsOneWidget);
    store.failRead = false;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('Book review'), findsOneWidget);
    await tester.tap(find.byTooltip('4 stars'));
    await tester.enterText(
      find.widgetWithText(TextField, 'Headline (optional)'),
      'Must read',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Review notes'),
      'Tight plot and crisp dialogue.',
    );
    await tester.tap(find.text('Contains spoilers'));
    store.failWrite = true;
    await tester.tap(find.text('Save review'));
    await tester.pumpAndSettle();
    expect(find.text('Could not save review.'), findsOneWidget);
    expect(find.text('Must read'), findsOneWidget);
    expect(find.text('Tight plot and crisp dialogue.'), findsOneWidget);
    expect(await store.getBookReview(42), isNull);
    store.failWrite = false;
    await tester.tap(find.text('Save review'));
    await tester.pumpAndSettle();
    expect(find.text('4/5 · Must read'), findsOneWidget);
    final saved = (await store.getBookReview(42))!;
    expect(saved.spoiler, isTrue);
    await tester.tap(find.byTooltip('Edit review'));
    await tester.pumpAndSettle();
    String? copied;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String?;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.tap(find.byTooltip('Copy review'));
    await tester.pumpAndSettle();
    expect(
      copied,
      'Iron Citadel — ★★★★☆ (4/5)\nMust read\nTight plot and crisp dialogue.',
    );
    store.failWrite = true;
    final remove = find.byTooltip('Delete review');
    await _confirmDelete(tester, remove, 'Delete review');
    expect(find.text('Could not remove review.'), findsOneWidget);
    expect((await store.getBookReview(42))!.headline, 'Must read');
    store.failWrite = false;
    await _confirmDelete(tester, remove, 'Delete review');
    expect(find.text('No reviews yet'), findsOneWidget);
    expect(await store.getBookReview(42), isNull);
  });

  testWidgets('chapter comments retry and refresh after saving a review', (
    tester,
  ) async {
    final store = _TestStore()..failRead = true;
    await tester.pumpWidget(
      _app(
        store,
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showChapterComments(
              context,
              bookId: 7,
              bookTitle: 'Sea',
              chapterIndex: 0,
              chapterTitle: 'Dawn',
            ),
            child: const Text('Open'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final s = tester.element(find.text('Open')).l10n;
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text(s.reviewLoadFailed), findsOneWidget);
    store.failRead = false;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(s.reviewWrite));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('3 stars'));
    await tester.enterText(
      find.widgetWithText(TextField, 'Impression'),
      'Morning tide',
    );
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text(s.reviewEdit), findsOneWidget);
    expect(find.text('Morning tide'), findsOneWidget);
    expect((await store.getChapterReview(7, 0))?.note, 'Morning tide');
  });

  testWidgets(
    'chapter dialog retries and reports failures without losing notes',
    (tester) async {
      final store = _TestStore()..failRead = true;
      await tester.pumpWidget(
        _app(
          store,
          Builder(
            builder: (context) => TextButton(
              onPressed: () => showChapterReviewDialog(
                context,
                bookId: 7,
                chapterIndex: 0,
                chapterTitle: 'Dawn',
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.text('Could not load reviews.'), findsOneWidget);
      store.failRead = false;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('3 stars'));
      await tester.enterText(
        find.widgetWithText(TextField, 'Impression'),
        '🌊 Morning',
      );
      store.failWrite = true;
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.text('Could not save review.'), findsOneWidget);
      expect(find.text('🌊 Morning'), findsOneWidget);
      store.failWrite = false;
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.text('Chapter review'), findsNothing);
      final saved = (await store.getChapterReview(7, 0))!;
      expect(saved.note, '🌊 Morning');
      expect(saved.rating, 3);
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.text('🌊 Morning'), findsOneWidget);
      store.failWrite = true;
      await _confirmDelete(
        tester,
        find.text('Delete'),
        'Delete chapter review',
      );
      expect(find.text('Could not remove review.'), findsOneWidget);
      expect(await store.getChapterReview(7, 0), isNotNull);
      store.failWrite = false;
      await _confirmDelete(
        tester,
        find.text('Delete'),
        'Delete chapter review',
      );
      expect(await store.getChapterReview(7, 0), isNull);
    },
  );
}
