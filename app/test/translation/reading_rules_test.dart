import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/translation/domain/reading_rules.dart';

import 'test_settings_store.dart';

TextRule rule(
  String from,
  String to, {
  int? book,
  bool exact = false,
  bool glossary = false,
  bool enabled = true,
}) => TextRule(
  id: '',
  bookId: book,
  source: from,
  target: to,
  matchCase: exact,
  kind: glossary ? RuleKind.glossary : RuleKind.replacement,
  enabled: enabled,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'literal rules support deletion, case matching and sequential order',
    () async {
      final store = await openRuleStore(
        rules: [
          rule('Ad.*', ''),
          rule('sun', 'moon'),
          rule('moon', 'star'),
          rule('A.B', 'Exact', exact: true),
          rule('wrong', 'ignore', enabled: false),
        ],
      );
      expect(
        await store.prepareText(1, 'Ad.*SUN A.B a.b wrong', glossary: false),
        'star Exact a.b wrong',
      );
    },
  );

  test(
    'active book overrides a matching global entry and ignores other books',
    () async {
      final store = await openRuleStore(
        books: 3,
        rules: [
          rule('Town', 'World'),
          rule('Town', 'Village', book: 1),
          rule('World', 'Earth', book: 2),
        ],
      );
      expect(await store.prepareText(1, 'TOWN', glossary: false), 'Village');
      expect(await store.prepareText(2, 'TOWN', glossary: false), 'Earth');
      expect(await store.prepareText(3, 'TOWN', glossary: false), 'World');
    },
  );

  test(
    'only translation uses the longest matching glossary term once',
    () async {
      final store = await openRuleStore(
        rules: [
          rule('Xi', 'Azure'),
          rule('Azure', 'Sky', glossary: true),
          rule('Azure Palace', 'Citadel', glossary: true),
          rule('Citadel', 'Castle', glossary: true),
          rule('Azure', 'Ocean', glossary: true, book: 1),
        ],
      );
      const raw = 'Xi Palace, Xi';
      expect(
        await store.prepareText(1, raw, glossary: false),
        'Azure Palace, Azure',
      );
      expect(await store.prepareText(1, raw, glossary: true), 'Citadel, Ocean');
    },
  );

  test(
    'invalid entries, duplicate rules and excessive expansion fail safely',
    () async {
      final store = await openRuleStore();
      final initial = (await store.load()).rules;
      Matcher failsWith(RuleIssue issue) =>
          throwsA(isA<RuleFailure>().having((e) => e.issue, 'issue', issue));

      for (final invalid in [rule(' ', ''), rule('term', '', glossary: true)]) {
        await expectLater(
          store.putRule(invalid, revision: initial.revision),
          failsWith(RuleIssue.invalid),
        );
      }
      await store.putRule(rule('a', 'X' * 512), revision: initial.revision);
      final saved = (await store.load()).rules;
      await expectLater(
        store.putRule(rule('A', 'C'), revision: saved.revision),
        failsWith(RuleIssue.duplicate),
      );
      await expectLater(
        store.prepareText(1, 'a' * 10000, glossary: false),
        failsWith(RuleIssue.expansion),
      );
      expect((await store.load()).rules.revision, saved.revision);
      expect(await store.prepareText(1, 'a', glossary: false), 'X' * 512);
    },
  );
}
