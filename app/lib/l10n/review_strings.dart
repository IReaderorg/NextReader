part of 'app_strings.dart';

extension ReviewStrings on AppStrings {
  String get reviewLookup => _text('review.lookup', 'Find community reviews');
  String get reviewLookupHint => _text(
    'review.lookupHint',
    'Send this book’s title to your Community server to find public reviews.',
  );
  String get reviewLookupLoading =>
      _text('review.lookupLoading', 'Looking for reviews…');
  String get reviewLookupEmpty =>
      _text('review.lookupEmpty', 'No public reviews found.');
  String get reviewPublishConfirm =>
      _text('review.publishConfirm', 'Publish this review?');
  String get reviewPublishAudience => _text(
    'review.publishAudience',
    'Other readers in your community may see the book title, rating, headline and review notes with your username.',
  );
  String get reviewPublishSpoilers => _text(
    'review.publishSpoilers',
    'Other readers in your community may see the book title, rating, headline and review notes with your username. The local spoiler warning will not appear with the published review.',
  );
  String get reviewLoadFailed =>
      _text('review.loadFailed', 'Could not load reviews.');
  String get reviewEmpty => _text('review.empty', 'No reviews yet');
  String get reviewYours => _text('review.yours', 'Your review');
  String get reviewWrite => _text('review.write', 'Write a review');
  String get reviewEdit => _text('review.edit', 'Edit review');
  String get reviewBook => _text('review.book', 'Book review');
  String get reviewChapter => _text('review.chapter', 'Chapter review');
  String get reviewCopy => _text('review.copy', 'Copy review');
  String get reviewCopied =>
      _text('review.copied', 'Review copied to clipboard.');
  String get reviewCopyFailed =>
      _text('review.copyFailed', 'Could not copy review.');
  String get reviewDelete => _text('review.delete', 'Delete review');
  String get reviewDeleteChapter =>
      _text('review.deleteChapter', 'Delete chapter review');
  String get reviewHeadline => _text('review.headline', 'Headline (optional)');
  String get reviewHeadlineHint =>
      _text('review.headlineHint', 'Short summary of your thoughts');
  String get reviewNotes => _text('review.notes', 'Review notes');
  String get reviewNotesHint =>
      _text('review.notesHint', 'Write your personal review for this book…');
  String get reviewSpoilers => _text('review.spoilers', 'Contains spoilers');
  String get reviewSave => _text('review.save', 'Save review');
  String get reviewSaved => _text('review.saved', 'Review saved.');
  String get reviewChapterSaved =>
      _text('review.chapterSaved', 'Chapter review saved.');
  String get reviewRemoved => _text('review.removed', 'Review removed.');
  String get reviewSaveFailed =>
      _text('review.saveFailed', 'Could not save review.');
  String get reviewRemoveFailed =>
      _text('review.removeFailed', 'Could not remove review.');
  String get reviewPublish => _text('review.publish', 'Publish');
  String get reviewPublishEmpty => _text(
    'review.publishEmpty',
    'Write review notes before publishing to Supabase.',
  );
  String get reviewPublished =>
      _text('review.published', 'Review published to Supabase.');
  String get reviewPublishFailed => _text(
    'review.publishFailed',
    'Could not publish your review. Try again.',
  );
  String get reviewImpressions =>
      _text('review.impressions', 'Chapter impressions');
  String get reviewImpression => _text('review.impression', 'Impression');
  String get reviewImpressionHint =>
      _text('review.impressionHint', 'Jot down a thought about this chapter…');

  String reviewStars(int count) => _plural('review.stars', count, const {
    'one': '{0} star',
    'other': '{0} stars',
  });

  String reviewChapterCount(int count) => _plural(
    'review.chapterCount',
    count,
    const {'one': '{0} chapter review', 'other': '{0} chapter reviews'},
  );

  String reviewBadge(int rating) =>
      _text('review.badge', '{0}★', [formatNumber(rating)]);

  String reviewSummary(int rating, String headline, int chapters) {
    final summary = _text('review.summary', '{0}/{1} · {2}', [
      formatNumber(rating),
      formatNumber(5),
      headline.isEmpty ? reviewYours : headline,
    ]);
    return chapters == 0
        ? summary
        : _text('review.withChapters', '{0} · {1} ch.', [
            summary,
            formatNumber(chapters),
          ]);
  }

  String reviewShareTitle(String bookTitle, int rating) {
    final filled = rating.clamp(1, 5);
    final stars = '★' * filled + '☆' * (5 - filled);
    return _text('review.shareTitle', '{0} — {1} ({2}/{3})', [
      bookTitle,
      stars,
      formatNumber(rating),
      formatNumber(5),
    ]);
  }

  String get reviewChanged => _text(
    'review.reviewChanged',
    'This review changed elsewhere. Copy any edits you want to keep, then reopen the review.',
  );
  String get reviewDeleteLocalHint => _text(
    'review.reviewDeleteLocalHint',
    'Delete the review from this device? Published reviews are unaffected.',
  );
  String get reviewServerUpgrade => _text(
    'review.reviewServerUpgrade',
    'Update the reader server before editing reviews. Your draft is still here.',
  );
}
