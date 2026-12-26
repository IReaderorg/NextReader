part of 'app_strings.dart';

extension QuoteStrings on AppStrings {
  String get quoteSaved => _text('quote.saved', 'Saved quotes');
  String get quoteNew => _text('quote.new', 'New quote');
  String get quoteHubHint => _text(
    'quote.hubHint',
    'Capture favorite passages and style literary quote cards.',
  );
  String get quoteCountFailed =>
      _text('quote.countFailed', 'Could not load the quote count.');
  String get quoteLoadFailed =>
      _text('quote.loadFailed', 'Could not load saved quotes');
  String get quoteRetryHint =>
      _text('quote.retryHint', 'Check access to your library and try again.');
  String get quoteSearch => _text('quote.search', 'Search quotes');
  String get quoteEmpty => _text('quote.empty', 'No saved quotes yet');
  String get quoteEmptyHint => _text(
    'quote.emptyHint',
    'Save memorable passages from your novels and customize literary quote cards.',
  );
  String get quoteCreate => _text('quote.create', 'Create quote');
  String get quoteNoMatch => _text('quote.noMatch', 'No matching quotes');
  String get quoteSearchHint => _text(
    'quote.searchHint',
    'Try a keyword, book title, author or chapter name.',
  );
  String get quoteExport => _text('quote.export', 'Export quote card');
  String get quoteExportFailed =>
      _text('quote.exportFailed', 'Could not prepare this quote for export.');
  String get quoteCopy => _text('quote.copy', 'Copy quote');
  String get quoteCopied => _text('quote.copied', 'Quote copied.');
  String get quoteCopyFailed =>
      _text('quote.copyFailed', 'Could not copy this quote.');
  String get quoteEdit => _text('quote.edit', 'Edit quote');
  String get quoteDelete => _text('quote.delete', 'Delete quote');
  String get quoteRemoved => _text('quote.removed', 'Quote removed.');
  String get quoteDeleteFailed => _text(
    'quote.deleteFailed',
    'Could not delete this quote. Refresh and try again.',
  );
  String get quotePreview =>
      _text('quote.preview', 'Your quote preview appears here…');
  String get quoteEditor => _text('quote.editor', 'Quote editor');
  String get quoteText => _text('quote.text', 'Quote text');
  String get quoteAuthor => _text('quote.author', 'Author (optional)');
  String get quoteChapter => _text('quote.chapter', 'Chapter (optional)');
  String get quoteSave => _text('quote.save', 'Save quote');
  String get quoteSaveFailed => _text(
    'quote.saveFailed',
    'Could not save this quote. Check the text and book title, then try again.',
  );
  String get quoteCopyPlain => _text('quote.copyPlain', 'Copy plain quote');
  String get quotePlainHint =>
      _text('quote.plainHint', 'Formatted text with book & author attribution');
  String get quoteCopyMarkdown =>
      _text('quote.copyMarkdown', 'Copy Markdown blockquote');
  String get quoteMarkdownHint =>
      _text('quote.markdownHint', 'Ready for notes, Obsidian, or Notion');
  String get quoteMarkdownCopied =>
      _text('quote.markdownCopied', 'Markdown quote copied.');
  String get quoteCopySvg => _text('quote.copySvg', 'Copy styled SVG card');
  String get quoteSvgCopied =>
      _text('quote.svgCopied', 'SVG quote card copied.');
  String get quotePaper => _text('quote.paper', 'Paper');
  String get quoteMidnight => _text('quote.midnight', 'Midnight');
  String get quoteSepia => _text('quote.sepia', 'Sepia');
  String get quoteOcean => _text('quote.ocean', 'Ocean');
  String get quoteForest => _text('quote.forest', 'Forest');

  String quoteCount(int count) => _plural('quote.count', count, const {
    'one': '{0} saved quote card',
    'other': '{0} saved quote cards',
  });

  String quoteAttribution(String attribution) =>
      _text('quote.attribution', '— {0}', [attribution]);

  String quoteSvgHint(String style) =>
      _text('quote.svgHint', 'Self-contained {0} vector card markup', [style]);
}
