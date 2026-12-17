enum RuleKind { replacement, glossary }

enum TermType { character, place, item, custom }

final class TextRule {
  const TextRule({
    required this.id,
    required this.source,
    required this.target,
    required this.kind,
    this.bookId,
    this.matchCase = false,
    this.enabled = true,
    this.type = TermType.custom,
    this.note = '',
  });

  final String id;
  final String source;
  final String target;
  final RuleKind kind;
  final int? bookId;
  final bool matchCase;
  final bool enabled;
  final TermType type;
  final String note;

  (RuleKind, bool, String) get key =>
      (kind, matchCase, matchCase ? source : source.toLowerCase());

  TextRule toggle() => TextRule(
    id: id,
    source: source,
    target: target,
    kind: kind,
    bookId: bookId,
    enabled: !enabled,
    matchCase: matchCase,
    type: type,
    note: note,
  );

  void validate() {
    if (id.isEmpty ||
        id.length > 128 ||
        source.trim().isEmpty ||
        source.length > 256 ||
        target.length > 512 ||
        note.length > 512 ||
        (kind == RuleKind.glossary && (target.trim().isEmpty || matchCase))) {
      throw const FormatException('Check the term and replacement text.');
    }
  }
}

final class ReadingRules {
  ReadingRules(Iterable<TextRule> rules) : entries = List.unmodifiable(rules) {
    if (entries.length > maxRules) {
      throw const FormatException('Rule limit reached.');
    }
    final ids = <String>{};
    final terms = <(int?, (RuleKind, bool, String))>{};
    for (final rule in entries) {
      rule.validate();
      if (!ids.add(rule.id) || !terms.add((rule.bookId, rule.key))) {
        throw const FormatException('This term already exists in this list.');
      }
    }
  }

  static const maxRules = 512;
  static const maxCharacters = 2000000;
  final List<TextRule> entries;

  ReadingRules put(TextRule rule) {
    final next = entries.toList();
    final index = next.indexWhere((r) => r.id == rule.id);
    if (index == -1) {
      next.add(rule);
    } else {
      next[index] = rule;
    }
    return ReadingRules(next);
  }

  ReadingRules remove(String id) =>
      ReadingRules(entries.where((r) => r.id != id));

  ReadingRules move(String id, int direction) {
    final next = entries.toList();
    final from = next.indexWhere((r) => r.id == id);
    if (from < 0 || direction.abs() != 1) return this;
    final source = next[from];
    for (
      int at = from + direction;
      at >= 0 && at < next.length;
      at += direction
    ) {
      final other = next[at];
      if (source.kind == other.kind && source.bookId == other.bookId) {
        next[at] = source;
        next[from] = other;
        return ReadingRules(next);
      }
    }
    return this;
  }

  bool hasRulesFor(int bookId, {bool forTranslation = false}) => entries.any(
    (entry) =>
        entry.enabled &&
        (entry.bookId == null || entry.bookId == bookId) &&
        (forTranslation || entry.kind == RuleKind.replacement),
  );

  /// The book overrides a matching global rule. Other rules run global first,
  /// then book-specific, in the order selected by the reader.
  String apply(
    String text, {
    required int bookId,
    bool forTranslation = false,
  }) {
    if (text.length > maxCharacters) {
      throw const FormatException('Chapter too long.');
    }
    final local = entries.where((e) => e.enabled && e.bookId == bookId);
    final overrides = local.map((e) => e.key).toSet();
    final selected = [
      ...entries.where(
        (e) => e.enabled && e.bookId == null && !overrides.contains(e.key),
      ),
      ...local,
    ];
    var result = text;
    final terms = <String, String>{};
    for (final entry in selected) {
      if (entry.kind == RuleKind.glossary) {
        if (forTranslation) terms[entry.source.toLowerCase()] = entry.target;
        continue;
      }
      final Pattern pattern = entry.matchCase
          ? entry.source
          : RegExp(
              RegExp.escape(entry.source),
              caseSensitive: false,
              unicode: true,
            );
      result = _replace(result, pattern, (_) => entry.target);
    }
    if (terms.isEmpty) return result;
    // Translate a matched term exactly once, preferring the longest phrase.
    final phrases = terms.keys.toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    final pattern = RegExp(
      phrases.map(RegExp.escape).join('|'),
      caseSensitive: false,
      unicode: true,
    );
    return _replace(
      result,
      pattern,
      (match) => terms[match[0]!.toLowerCase()] ?? match[0]!,
    );
  }

  static String _replace(
    String text,
    Pattern pattern,
    String Function(Match) replacement,
  ) {
    final out = StringBuffer();
    var offset = 0;
    for (final match in pattern.allMatches(text)) {
      final value = replacement(match);
      if (out.length + match.start - offset + value.length > maxCharacters) {
        throw const FormatException(
          'Text rules expanded this chapter too far.',
        );
      }
      out
        ..write(text.substring(offset, match.start))
        ..write(value);
      offset = match.end;
    }
    if (offset == 0) return text;
    if (out.length + text.length - offset > maxCharacters) {
      throw const FormatException('Text rules expanded this chapter too far.');
    }
    out.write(text.substring(offset));
    return out.toString();
  }
}
