part of 'app_strings.dart';

extension ReaderFontStrings on AppStrings {
  String readerFontFormats(int mebibytes) => _text(
    'readerFont.formats',
    'TTF or OTF up to {0} MiB',
    [formatNumber(mebibytes)],
  );
  String get readerFontDeleteFailed =>
      _text('readerFont.deleteFailed', 'Could not finish removing this font.');
  String readerFontReplace(String family) => _text(
    'readerFont.replace',
    'Delete the imported font to use {0}?',
    [family],
  );
  String get fontBuiltIn => _text('readerFont.builtIn', 'Built-in');
  String get fontGoogle => _text('readerFont.google', 'Google Fonts');
  String get fontMine => _text('readerFont.mine', 'My fonts');
  String get fontPrivacy => _text(
    'readerFont.privacy',
    'Tap a family for a small sample from Google. Your book text stays on this device.',
  );
  String get fontScript => _text('readerFont.script', 'Writing system');
  String get fontStyle => _text('readerFont.style', 'Style');
  String get fontPopular => _text('readerFont.popular', 'Most popular');
  String get fontNewest => _text('readerFont.newest', 'Newest');
  String get fontAlpha => _text('readerFont.alpha', 'Alphabetical');
  String get fontItalic => _text('readerFont.italic', 'Italic');
  String get fontPreviewError =>
      _text('readerFont.previewError', 'Preview unavailable');
  String get fontDownloadError => _text(
    'readerFont.downloadError',
    'Could not save this style. Check the connection and available font storage.',
  );
  String get fontApplyError => _text(
    'readerFont.applyError',
    'Cannot load this font. Try reopening the app or downloading the style again.',
  );
  String get fontEmpty => _text(
    'readerFont.empty',
    'Downloaded and imported fonts will appear here for offline reading.',
  );
  String get fontCatalogError =>
      _text('readerFont.catalogError', 'Could not load the font library.');
  String get fontSerif => _text('readerFont.serif', 'Serif');
  String get fontSans => _text('readerFont.sans', 'Sans serif');
  String get fontMono => _text('readerFont.mono', 'Monospace');
  String get fontHand => _text('readerFont.hand', 'Handwriting');
  String get fontDisplay => _text('readerFont.display', 'Display');
  String get fontLimits => _text(
    'readerFont.limits',
    'Up to 32 fonts, 16 MiB per file and 64 MiB total.',
  );
  String get fontCancelUnavailable => _text(
    'readerFont.cancelUnavailable',
    'Could not stop the download. It may still finish.',
  );
  String get fontPreview => _text('readerFont.preview', 'Font preview');
  String get fontFavorites => _text('readerFont.favorites', 'Favorites');
}
