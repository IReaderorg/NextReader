enum QuoteStyle {
  paper,
  midnight,
  sepia,
  ocean,
  forest,
  gradientSunset,
  gradientOcean,
  gradientForest,
  gradientLavender,
  gradientMidnight,
  minimalLight,
  minimalDark,
  paperTexture,
  bookCover,
  auroraBorealis,
  cyberpunk,
  roseGold,
  cosmicPurple,
}

/// The engine assigns identity and both timestamps on the first save.
/// Edits keep the same identity and carry the revision shown to the reader.
final class SavedQuote {
  const SavedQuote({
    this.id = '',
    required this.text,
    required this.bookTitle,
    this.author = '',
    this.chapterTitle = '',
    this.style = QuoteStyle.paper,
    this.createdAtMs = 0,
    this.updatedAtMs = 0,
  });

  final String id;
  final String text;
  final String bookTitle;
  final String author;
  final String chapterTitle;
  final QuoteStyle style;
  final int createdAtMs;
  final int updatedAtMs;
}

typedef QuoteExports = ({String plain, String markdown, String svg});

abstract interface class QuoteRepository {
  Future<int> count();
  Future<List<SavedQuote>> load({String? query});
  Future<SavedQuote> save(SavedQuote quote);
  Future<void> delete(SavedQuote quote);
  Future<QuoteExports> exports(
    SavedQuote quote, {
    required int background,
    required int foreground,
    required int accent,
  });
}
