enum RuleKind { replacement, glossary, filter }

enum TermType { character, place, item, custom }

final class TextRule {
  const TextRule({
    required this.id,
    required this.source,
    required this.target,
    required this.kind,
    this.bookId,
    this.matchCase = false,
    this.isRegex = false,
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
  final bool isRegex;
  final bool enabled;
  final TermType type;
  final String note;

  (RuleKind, bool, bool, String) get key =>
      (kind, matchCase, isRegex, matchCase ? source : source.toLowerCase());

  TextRule toggle() => TextRule(
    id: id,
    source: source,
    target: target,
    kind: kind,
    bookId: bookId,
    enabled: !enabled,
    matchCase: matchCase,
    isRegex: isRegex,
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
        (kind == RuleKind.glossary &&
            (target.trim().isEmpty || matchCase || isRegex)) ||
        (kind == RuleKind.replacement && isRegex) ||
        (kind == RuleKind.filter && target.isNotEmpty)) {
      throw const FormatException('Check the term and replacement text.');
    }
    if (isRegex) {
      if (source.length > 128) {
        throw const FormatException('Filter pattern is too long.');
      }
      try {
        RegExp(source, caseSensitive: matchCase, unicode: true);
      } on FormatException {
        throw const FormatException('Invalid regular expression pattern.');
      }
    }
  }
}

final class ReadingRules {
  ReadingRules(Iterable<TextRule> rules) : entries = List.unmodifiable(rules) {
    if (entries.length > maxRules) {
      throw const FormatException('Rule limit reached.');
    }
    final ids = <String>{};
    final terms = <(int?, (RuleKind, bool, bool, String))>{};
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
        (forTranslation ||
            entry.kind == RuleKind.replacement ||
            entry.kind == RuleKind.filter),
  );

  /// The book overrides a matching global rule. Other rules run global first,
  /// then book-specific, in the order selected by the reader. Content filters
  /// strip unwanted lines before replacements and glossary substitution run.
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
    final filters = [
      for (final entry in selected)
        if (entry.kind == RuleKind.filter) entry,
    ];
    if (filters.isNotEmpty) {
      result = _applyFilters(result, filters);
    }
    final terms = <String, String>{};
    for (final entry in selected) {
      if (entry.kind == RuleKind.filter) continue;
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

  static String _applyFilters(String text, List<TextRule> filters) {
    final compiled = [
      for (final filter in filters)
        (
          filter: filter,
          regex: filter.isRegex
              ? RegExp(
                  filter.source,
                  caseSensitive: filter.matchCase,
                  unicode: true,
                )
              : null,
          needleLower: filter.source.toLowerCase(),
        ),
    ];
    final lines = text.split('\n');
    final kept = <String>[];
    var removedAny = false;
    for (final rawLine in lines) {
      final line = rawLine.endsWith('\r')
          ? rawLine.substring(0, rawLine.length - 1)
          : rawLine;
      var matched = false;
      for (final item in compiled) {
        if (item.regex != null) {
          if (item.regex!.hasMatch(line)) {
            matched = true;
            break;
          }
        } else if (item.filter.matchCase) {
          if (line.contains(item.filter.source)) {
            matched = true;
            break;
          }
        } else {
          if (line.toLowerCase().contains(item.needleLower)) {
            matched = true;
            break;
          }
        }
      }
      if (matched) {
        removedAny = true;
      } else {
        kept.add(rawLine);
      }
    }
    if (!removedAny) return text;
    // Collapse excess blank lines left behind by stripped ad/note lines.
    return kept.join('\n').replaceAll(RegExp(r'(\r?\n){3,}'), '\n\n').trim();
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
