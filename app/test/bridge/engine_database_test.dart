import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/bridge/engine.dart';
import 'package:nextreader/features/library/data/reviews_store.dart';
import 'package:nextreader/features/translation/data/saved_translations_store.dart';

void main() {
  test('widget tests explicitly select isolated stores', () {
    expect(createReviewStore(), isA<MemoryReviewStore>());
    expect(
      createSavedTranslationRepository(),
      isA<MemorySavedTranslationRepository>(),
    );
  });

  test(
    'concurrent callers share an attempt and a failed location can recover',
    () async {
      final first = Completer<String>();
      var calls = 0;
      final db = EngineDatabase.withResolver(() {
        calls++;
        return calls == 1 ? first.future : Future.value('library.sqlite3');
      });
      final left = expectLater(db.path, throwsStateError);
      final right = expectLater(db.path, throwsStateError);
      first.completeError(StateError('temporary directory failure'));
      await Future.wait([left, right]);
      expect(calls, 1);
      expect(await db.path, 'library.sqlite3');
      expect(await db.path, 'library.sqlite3');
      expect(calls, 2);
    },
  );
}
