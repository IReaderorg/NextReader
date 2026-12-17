import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/translation/data/settings_store.dart';
import 'package:nextreader/features/translation/domain/reading_rules.dart';
import 'package:nextreader/features/translation/translation.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'reader applies local rules to a copy of the text across a worker boundary',
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = SettingsStore();
      await store.editRules(
        (rules) => rules.put(
          const TextRule(
            id: '1',
            source: 'Sky',
            target: 'Sea',
            kind: RuleKind.replacement,
            bookId: 2,
          ),
        ),
      );
      final raw = 'The sky is blue. ' * 500;
      expect(
        await applyReadingRules(bookId: 2, text: raw),
        'The Sea is blue. ' * 500,
      );
      expect(await applyReadingRules(bookId: 6, text: raw), raw);
    },
  );
}
