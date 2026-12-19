import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/translation/data/settings_store.dart';
import 'package:nextreader/features/translation/domain/reading_rules.dart';
import 'package:nextreader/features/translation/translation.dart';

import 'test_settings_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('reader applies local rules to a copy of the text and falls back on engine errors', () async {
    final store = await openRuleStore(
      books: 2,
      rules: const [
        TextRule(
          id: '',
          source: 'Sky',
          target: 'Sea',
          kind: RuleKind.replacement,
          bookId: 2,
        ),
      ],
    );
    final ui = testReadingSettings! as TestSettingsStore;
    ui.prepare = store.prepareText;
    final raw = 'The sky is blue. ' * 500;
    expect(
      await applyReadingRules(bookId: 2, text: raw),
      'The Sea is blue. ' * 500,
    );
    expect(await applyReadingRules(bookId: 1, text: raw), raw);
    ui.prepare = (id, text, {required glossary}) async =>
        throw const RuleFailure(RuleIssue.storage);
    expect(await applyReadingRules(bookId: 2, text: raw), raw);
  });
}
