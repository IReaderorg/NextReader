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

  String formatMarkdown() {
    final attribution = [
      '*${bookTitle.trim()}*',
      if (author.trim().isNotEmpty) author.trim(),
      if (chapterTitle.trim().isNotEmpty) chapterTitle.trim(),
    ].join(' · ');
    final quotedLines = text
        .trim()
        .split('\n')
        .map((line) => '> $line')
        .join('\n');
    return '$quotedLines\n>\n> — $attribution';
  }

  /// Generates a self-contained styled SVG quote card matching [style].
  String formatSvgCard() {
    final (bg, fg, accent) = switch (style) {
      QuoteStyle.paper => ('#FDFBFF', '#1B1B1E', '#0057CE'),
      QuoteStyle.midnight => ('#141824', '#F0F3FA', '#AEC6FF'),
      QuoteStyle.sepia => ('#F5ECD7', '#3E2F1C', '#8C5A2B'),
      QuoteStyle.ocean => ('#0D2538', '#E6F4FA', '#64B5F6'),
      QuoteStyle.forest => ('#14281D', '#E9F5EC', '#81C784'),
    };
    final attribution = [
      bookTitle.trim(),
      if (author.trim().isNotEmpty) author.trim(),
      if (chapterTitle.trim().isNotEmpty) chapterTitle.trim(),
    ].join(' · ');
    final wrapped = _wrapLines(text.trim(), 46, maxLines: 8);
    final height = 170 + (wrapped.length * 32);
    final tspans = [
      for (final (i, line) in wrapped.indexed)
        '    <tspan x="48" dy="${i == 0 ? 0 : 32}">${_escapeXml(line)}</tspan>',
    ].join('\n');
    return '''<svg xmlns="http://www.w3.org/2000/svg" width="800" height="$height" viewBox="0 0 800 $height">
  <rect width="800" height="$height" rx="24" fill="$bg"/>
  <text x="48" y="64" font-family="Georgia, serif" font-size="44" fill="$accent">“</text>
  <text x="48" y="102" font-family="Georgia, serif" font-size="22" fill="$fg">
$tspans
  </text>
  <text x="48" y="${height - 36}" font-family="system-ui, sans-serif" font-size="16" font-weight="600" fill="$accent">— ${_escapeXml(attribution)}</text>
</svg>''';
  }
}

List<String> _wrapLines(String input, int width, {required int maxLines}) {
  final words = input.split(RegExp(r'\s+'));
  final lines = <String>[];
  var current = '';
  for (final word in words) {
    if (word.isEmpty) continue;
    final candidate = current.isEmpty ? word : '$current $word';
    if (candidate.length <= width || current.isEmpty) {
      current = candidate;
    } else {
      lines.add(current);
      current = word;
      if (lines.length == maxLines - 1) break;
    }
  }
  if (current.isNotEmpty) lines.add(current);
  return lines.isEmpty ? [''] : lines;
}

String _escapeXml(String raw) => raw
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&apos;');

abstract interface class QuoteRepository {
  Future<List<SavedQuote>> load();
  Future<void> save(SavedQuote quote);
  Future<void> delete(String id);
}
