enum QuoteStyle {
  paper,
  midnight,
  sepia,
  ocean,
  forest;

  String get label => switch (this) {
    QuoteStyle.paper => 'Paper',
    QuoteStyle.midnight => 'Midnight',
    QuoteStyle.sepia => 'Sepia',
    QuoteStyle.ocean => 'Ocean',
    QuoteStyle.forest => 'Forest',
  };
}

final class SavedQuote {
  const SavedQuote({
    required this.id,
    required this.text,
    required this.bookTitle,
    this.author = '',
    this.chapterTitle = '',
    this.style = QuoteStyle.paper,
    required this.createdAtMs,
  });

  static const maxQuotes = 500;
  static const maxTextLength = 1000;
  static const maxMetaLength = 200;

  final String id;
  final String text;
  final String bookTitle;
  final String author;
  final String chapterTitle;
  final QuoteStyle style;
  final int createdAtMs;

  void validate() {
    if (id.isEmpty ||
        id.length > 128 ||
        text.trim().isEmpty ||
        text.length > maxTextLength ||
        bookTitle.trim().isEmpty ||
        bookTitle.length > maxMetaLength ||
        author.length > maxMetaLength ||
        chapterTitle.length > maxMetaLength) {
      throw const FormatException(
        'Enter quote text and a book title within the allowed length.',
      );
    }
  }

  String formatCopy() {
    final attribution = [
      bookTitle.trim(),
      if (author.trim().isNotEmpty) author.trim(),
      if (chapterTitle.trim().isNotEmpty) chapterTitle.trim(),
    ].join(' · ');
    return '“${text.trim()}”\n— $attribution';
  }
}

abstract interface class QuoteRepository {
  Future<List<SavedQuote>> load();
  Future<void> save(SavedQuote quote);
  Future<void> delete(String id);
}
