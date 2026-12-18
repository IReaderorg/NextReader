import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/library/data/reviews_store.dart';
import 'package:nextreader/features/library/domain/reviews.dart';
import 'package:nextreader/features/library/presentation/reviews_sheet.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test(
    'SharedPreferencesReviewsStore persists book and chapter reviews',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = SharedPreferencesReviewsStore(prefs);

      expect(await store.getBookReview(7), isNull);
      expect(await store.chapterReviews(7), isEmpty);

      await store.saveBookReview(
        BookReview(
          bookId: 7,
          rating: 4,
          headline: 'Strong pacing',
          body: 'Great worldbuilding from chapter one.',
          spoiler: true,
          updatedAt: DateTime.utc(2026, 12, 18),
        ),
      );
      await store.saveChapterReview(
        ChapterReview(
          bookId: 7,
          chapterIndex: 0,
          chapterTitle: 'Chapter 1: Dawn',
          rating: 5,
          note: 'Memorable opening scene',
          updatedAt: DateTime.utc(2026, 12, 18),
        ),
      );

      final reopened = SharedPreferencesReviewsStore(prefs);
      final bookReview = await reopened.getBookReview(7);
      expect(bookReview, isNotNull);
      expect(bookReview!.rating, 4);
      expect(bookReview.headline, 'Strong pacing');
      expect(bookReview.spoiler, isTrue);
      expect(
        bookReview.formatForShare('Iron Citadel'),
        contains('★★★★☆ (4/5)'),
      );

      final chapters = await reopened.chapterReviews(7);
      expect(chapters.length, 1);
      expect(chapters.first.note, 'Memorable opening scene');

      await reopened.deleteChapterReview(7, 0);
      await reopened.deleteBookReview(7);
      expect(await reopened.getBookReview(7), isNull);
      expect(await reopened.chapterReviews(7), isEmpty);
    },
  );

  testWidgets('BookReviewStrip opens editor sheet and displays saved review', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final store = SharedPreferencesReviewsStore(prefs);

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppStrings.delegates,
        supportedLocales: AppStrings.supportedLocales,
        home: Scaffold(
          body: BookReviewStrip(
            bookId: 42,
            bookTitle: 'Iron Citadel',
            store: store,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('No reviews yet'), findsOneWidget);
    await tester.tap(find.byTooltip('Write a review'));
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
    await tester.tap(find.text('Save review'));
    await tester.pumpAndSettle();

    expect(find.text('4/5 · Must read'), findsOneWidget);
  });
}
