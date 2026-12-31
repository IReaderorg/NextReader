part of 'app_strings.dart';

extension BookStrings on AppStrings {
  String? bookPublication(int? status) => switch (status) {
    1 => ongoing,
    2 => completed,
    3 => licensed,
    4 => finished,
    5 => cancelled,
    6 => hiatus,
    _ => null,
  };

  String chapterIllustration(int number) => _text(
    'book.chapterIllustration',
    'Illustration {0}',
    [formatNumber(number)],
  );
  String get chapterIllustrationUnavailable => _text(
    'book.chapterIllustrationUnavailable',
    'Could not load this image.',
  );
  String get chapterIllustrationsOriginal => _text(
    'book.chapterIllustrationsOriginal',
    'Show the original chapter to see its images.',
  );
  String get bookWebOpen => _text('book.webOpen', 'Open book page');
  String get bookWebLoadPreview =>
      _text('book.webLoadPreview', 'Fetch book page preview');
  String get bookWebSnapshot =>
      _text('book.webSnapshot', 'Saved preview of the public book page');
  String get bookWebUnsupported => _text(
    'book.webUnsupported',
    'This app cannot open an embedded book page.',
  );
  String get bookWebForward => _text('book.webForward', 'Forward');
  String get bookWebActions => _text('book.webActions', 'Fetch Actions');
  String get bookWebDetails => _text('book.webDetails', 'Fetch Book Details');
  String get bookWebDetailsHint => _text(
    'book.webDetailsHint',
    'Review the details on this page before updating the book.',
  );
  String get bookWebChapterContent =>
      _text('book.webChapterContent', 'Fetch Chapter Content');
  String get bookWebChapters => _text('book.webChapters', 'Fetch All Chapters');
  String get bookWebChaptersHint => _text(
    'book.webChaptersHint',
    'Review the complete chapter list. Download chapter text separately.',
  );
  String get bookWebUnavailable => _text(
    'book.webUnavailable',
    'This source cannot update a book from the current page.',
  );
  String get bookWebWait => _text(
    'book.webWait',
    'Wait for this book’s approved page to load before fetching.',
  );
  String get bookWebReviewDetails =>
      _text('book.webReviewDetails', 'Update this book’s details?');
  String get bookWebReviewChapters =>
      _text('book.webReviewChapters', 'Update this book’s chapter list?');
  String get bookWebClosed => _text(
    'book.webClosed',
    'This browser session ended. Return to the book to reopen its page.',
  );
  String get bookWebUpdated => _text('book.webUpdated', 'Book updated.');

  String get bookOpenDownloads =>
      _text('book.openDownloads', 'Could not open downloads.');
  String get bookLinksUpdated =>
      _text('book.linksUpdated', 'Source links updated.');
  String get bookNewWindowError => _text(
    'book.newWindowError',
    'Could not open a new window on this platform.',
  );
  String get bookRemoveTitle =>
      _text('book.removeTitle', 'Remove from library?');
  String bookRemoveBody(String title) => _text(
    'book.removeBody',
    'Remove “{0}” and its offline chapters, progress, bookmarks, notes, highlights, reading rules, provider links and saved translations? This also cancels its downloads and translation jobs. The original file stays on your device.',
    [title],
  );
  String get bookRemoveChanged => _text(
    'book.removeChanged',
    'This book changed. Review it again before removing it.',
  );
  String get bookRemoveLimit => _text(
    'book.removeLimit',
    'This book is too large to check for changes. Nothing was removed.',
  );
  String get bookUnfavorite => _text('book.unfavorite', 'Remove favorite');
  String get bookFavorite => _text('book.favorite', 'Add to favorites');
  String get bookActions => _text('book.actions', 'Book actions');
  String get bookSearch => _text('book.search', 'Search in book');
  String get bookNotes => _text('book.notes', 'Notes');
  String get bookNewWindow => _text('book.newWindow', 'Open in new window');
  String get bookRemove => _text('book.remove', 'Remove from library');
  String get bookUnavailable =>
      _text('book.unavailable', 'Chapters unavailable');
  String get bookRetry => _text('book.retry', 'Try reading the library again.');
  String get bookLocal => _text('book.local', 'Local');
  String bookOfflineStatus(int available, int total) {
    if (available == 0) return bookNoOffline;
    if (available == total) return bookOfflineCount(total);
    return _text('book.partial', '{0} of {1} chapters available offline', [
      formatNumber(available),
      formatNumber(total),
    ]);
  }

  String get bookNoOffline => _text('book.noOffline', 'No offline chapters');
  String get bookAgain => _text('book.again', 'Read again');
  String get bookStart => _text('book.start', 'Start reading');
  String get bookCover => _text('book.cover', 'Book cover');
  String get bookShowTitle => _text('book.showTitle', 'Show full title');
  String get bookCopyTitle => _text('book.copyTitle', 'Copy title');
  String get bookSynopsis => _text('book.synopsis', 'Synopsis');
  String get bookCollapse => _text('book.collapse', 'Collapse synopsis');
  String get bookExpand => _text('book.expand', 'Expand synopsis');
  String get bookAddCategory => _text('book.addCategory', 'Add category');
  String bookMoreCount(int count) =>
      _text('book.moreCount', '+{0}', [formatNumber(count)]);
  String bookMoreCategories(int count) =>
      _plural('book.moreCategories', count, const {
        'one': 'Show {0} more category',
        'other': 'Show {0} more categories',
      });
  String bookMoreGenres(int count) => _plural('book.moreGenres', count, const {
    'one': 'Show {0} more genre',
    'other': 'Show {0} more genres',
  });
  String get bookShowFewer => _text('book.showFewer', 'Show fewer');
  String get bookManageCategories =>
      _text('book.manageCategories', 'Manage categories');
  String get bookListen => _text('book.listen', 'Listen');
  String get bookPreferences =>
      _text('book.preferences', 'Reading preferences');
  String get bookDateUploaded => _text('book.dateUploaded', 'Date Uploaded');
  String get bookJump => _text('book.jump', 'Jump to current chapter');
  String get bookCurrentChapterHidden => _text(
    'book.currentChapterHidden',
    'Your search or filters hide the current chapter.',
  );
  String get bookFinish => _text('book.finish', 'Finish book');
  String bookOrdinal(String number) =>
      _text('book.ordinal', 'Chapter {0}', [number]);
  String bookOfflineCount(int count) => _plural(
    'book.offlineCount',
    count,
    const {'one': '{0} chapter · Offline', 'other': '{0} chapters · Offline'},
  );
  String bookExported(int count) => _plural('book.exported', count, const {
    'one': 'EPUB exported ({0} chapter).',
    'other': 'EPUB exported ({0} chapters).',
  });
  String get bookSummary => _text('book.summary', 'Import summary');
  String get bookImported => _text('book.imported', 'Chapters imported');
  String bookCount(int count) => _plural('book.count', count, const {
    'one': '{0} chapter',
    'other': '{0} chapters',
  });
  String get bookImage => _text('book.image', 'Cover image');
  String get bookIncluded => _text('book.included', 'Included');
  String get bookGenerated => _text('book.generated', 'Generated');
  String get bookAvailability => _text('book.availability', 'Availability');
  String get bookReady => _text('book.ready', 'Offline ready');
  String get bookOpen => _text('book.open', 'Open book');
  String bookNeedsDownload(int count) => _plural(
    'book.needsDownload',
    count,
    const {
      'one': 'Download the remaining {0} offline chapter before exporting.',
      'other': 'Download the remaining {0} offline chapters before exporting.',
    },
  );
  String get bookUseCover => _text('book.useCover', 'Include cover image');
  String get bookEmbed =>
      _text('book.embed', 'Embed saved cover in EPUB package');
  String get bookNoCover =>
      _text('book.noCover', 'No cover image attached to this book');
  String get bookToc => _text('book.toc', 'Include table of contents');
  String get bookTocHelp =>
      _text('book.tocHelp', 'Add a page with links to each chapter');
  String get bookPrefix => _text('book.prefix', 'Prefix chapter numbers');
  String get bookNumbered =>
      _text('book.numbered', 'Numbered chapter headings');
  String get bookOriginal =>
      _text('book.original', 'Keep original chapter titles');
  String get bookSpacing => _text('book.spacing', 'Relaxed paragraph spacing');
  String get bookSpacingExtra =>
      _text('book.spacingExtra', 'Extra vertical spacing for long chapters');
  String get bookSpacingNormal =>
      _text('book.spacingNormal', 'Standard EPUB prose spacing');
  String bookLoadingChapters(int count) => count > 0
      ? _text('book.loadingChapters', 'Loading chapters… ({0})', [
          formatNumber(count),
        ])
      : _text('book.loadingChaptersEmpty', 'Loading chapters…');
}
