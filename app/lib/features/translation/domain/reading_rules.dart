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
}

/// A revision belongs to the whole ordered collection. It prevents a stale
/// editor from replacing a change made in another window or browser tab.
final class ReadingRules {
  ReadingRules(Iterable<TextRule> rules, {this.revision = 0})
    : entries = List.unmodifiable(rules);

  static const maxRules = 512;
  static const maxCharacters = 2000000;
  final List<TextRule> entries;
  final int revision;
}

enum RuleIssue {
  invalid,
  limit,
  duplicate,
  pattern,
  tooLong,
  expansion,
  complexity,
  stale,
  unsupported,
  storage,
}

final class RuleFailure implements Exception {
  const RuleFailure(this.issue, [this.cause]);
  final RuleIssue issue;
  final Object? cause;
}

typedef PrepareText = Future<String> Function(
  int bookId,
  String text, {
  required bool glossary,
});

typedef RuleBook = ({int id, String title, String author, int count});

/// Exact changed lines from a local comparison. Line numbers start at one.
typedef RuleChange = ({
  int beforeLine,
  int afterLine,
  String before,
  String after,
});

abstract interface class RuleChangeReader {
  Future<List<RuleChange>> ruleChanges(String before, String after);
}

/// Runs saved rules and an optional unsaved edit on a local sample, using
/// the order and revision shown in the editor. No chapter data is loaded.
abstract interface class RuleSetPreview {
  Future<String> previewRuleSet(
    String text, {
    required int? bookId,
    required bool glossary,
    TextRule? draft,
    required int revision,
  });
}

/// One reviewed change to a single book scope and rule kind.
abstract interface class ReadingRuleSelection {
  Future<void> setRulesEnabled(
    List<String> ids, {
    required bool enabled,
    required int revision,
  });
}

abstract interface class RuleTools {
  Future<List<RuleBook>> booksForRules(
    RuleKind kind, {
    required String query,
    required int offset,
  });
  Future<List<TextRule>> cleanupPresets();
  Future<String> previewRule(TextRule entry, String text);
}
