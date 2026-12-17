import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/translation/domain/reading_rules.dart';

TextRule rule(
  String from,
  String to, {
  int? book,
  bool exact = false,
  bool glossary = false,
  bool enabled = true,
}) => TextRule(
  id: '$from-$book-$glossary',
  bookId: book,
  source: from,
  target: to,
  matchCase: exact,
  kind: glossary ? RuleKind.glossary : RuleKind.replacement,
  enabled: enabled,
);

void main() {
  test(
    'literal rules support deletion, case matching and sequential order',
    () {
      final rules = ReadingRules([
        rule('Ad.*', ''),
        rule('sun', 'moon'),
        rule('moon', 'star'),
        rule('A.B', 'Exact', exact: true),
        rule('wrong', 'ignore', enabled: false),
      ]);
      expect(
        rules.apply('Ad.*SUN A.B a.b wrong', bookId: 5),
        'star Exact a.b wrong',
      );
    },
  );

  test(
    'active book overrides a matching global entry and ignores other books',
    () {
      final rules = ReadingRules([
        rule('Town', 'World'),
        rule('Town', 'Village', book: 8),
        rule('World', 'Earth', book: 2),
      ]);
      expect(rules.apply('TOWN', bookId: 8), 'Village');
      expect(rules.apply('TOWN', bookId: 2), 'Earth');
      expect(rules.apply('TOWN', bookId: 4), 'World');
    },
  );

  test('reading leaves glossary terms alone; translation uses longest matches once', () {
    final rules = ReadingRules([
      rule('Xi', 'Azure'),
      rule('Azure', 'Sky', glossary: true),
      rule('Azure Palace', 'Citadel', glossary: true),
      rule('Citadel', 'Castle', glossary: true),
      rule('Azure', 'Ocean', glossary: true, book: 4),
    ]);
    expect(rules.apply('Xi Palace, Xi', bookId: 4), 'Azure Palace, Azure');
    expect(
      rules.apply('Xi Palace, Xi', bookId: 4, forTranslation: true),
      'Citadel, Ocean',
    );
  });

  test(
    'invalid entries, duplicate rules and excessive expansion fail safely',
    () {
      expect(() => ReadingRules([rule(' ', '')]), throwsFormatException);
      expect(
        () => ReadingRules([rule('term', '', glossary: true)]),
        throwsFormatException,
      );
      expect(
        () => ReadingRules([rule('A', 'B'), rule('a', 'C')]),
        throwsFormatException,
      );
      final rules = ReadingRules([rule('a', 'X' * 512)]);
      expect(() => rules.apply('a' * 10000, bookId: 9), throwsFormatException);
    },
  );
}
