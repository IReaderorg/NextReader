import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/data/repositories/preferences.dart';
import 'package:nextreader/features/sources/domain/repositories/directory.dart';
import 'package:nextreader/features/sources/domain/source.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const store = RepositoryPreferences();
  const first = 'https://example.org/first.json';
  const second = 'https://example.org/second.json';
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'restores ordered pins, disabled state and last successful check offline',
    () async {
      final checked = DateTime.utc(2026, 7, 2, 12);
      expect(await store.load(), isEmpty);
      await store.save([
        RepositoryPin(
          name: 'Second',
          url: second,
          enabled: false,
          checkedAt: checked,
          count: 18,
        ),
        RepositoryPin(name: 'First', url: first),
      ]);
      final loaded = await store.load();
      expect(loaded.map((p) => p.url.toString()), [second, first]);
      expect(loaded.first.name, 'Second');
      expect(loaded.first.enabled, isFalse);
      expect(loaded.first.count, 18);
      expect(loaded.first.checkedAt, checked);
      expect(loaded.last.checkedAt, isNull);
    },
  );
  test(
    'malformed persisted records fail closed without granting network access',
    () async {
      final prefs = await SharedPreferences.getInstance();
      const pin = {'name': 'A', 'url': first, 'enabled': true};
      for (final bad in [
        '{',
        '{}',
        '[42]',
        jsonEncode([
          {...pin, 'url': 'http://example.org'},
        ]),
        jsonEncode([
          {...pin, 'enabled': 'yes'},
        ]),
        jsonEncode([
          {...pin, 'count': -4},
        ]),
      ]) {
        await prefs.setString(RepositoryPreferences.key, bad);
        await expectLater(store.load(), throwsA(isA<SourceFailure>()));
        expect(prefs.getString(RepositoryPreferences.key), bad);
      }
    },
  );
}
