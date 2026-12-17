import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'shelf filters survive a restart without changing per-book chapter filters',
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = await SharedPreferences.getInstance();
      final settings = ReadingPreferences(store);
      expect(settings.shelfView, isEmpty);
      await settings.saveChapterView(5, 'chapters');
      await settings.update(shelfView: 'library');
      final restored = ReadingPreferences(store);
      expect(restored.shelfView, 'library');
      expect(restored.chapterView(5), 'chapters');
    },
  );
}
