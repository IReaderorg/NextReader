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
}
