import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/downloads/domain/source_library.dart';
import 'package:nextreader/features/sources/domain/source.dart';

import 'restored.dart';

void main() {
  test(
    'only an approved installed edition can apply a reviewed source migration',
    () async {
      final library = Restored();
      final service = library.service;
      addTearDown(service.dispose);
      final book = await library.importBook();
      final source = library.source;
      await library.registry.install([source], null);
      final matches = await service.findReplacement(source, 'Waves', 1);
      final review = await service.prepareMigration(
        book.id,
        matches.matches.single,
      );
      expect(review.plan.matched, 1);
      expect(library.applied, isNull);
      expect(library.catalog.calls, isEmpty);
      final skip = await service.reviseMigration(review, {0: null});
      await expectLater(service.migrate(skip), throwsA(isA<SourceFailure>()));
      final change = await service.reviseMigration(review, {0: 1});
      await library.registry.enable(source.id, false);
      await expectLater(service.migrate(change), throwsA(isA<SourceFailure>()));
      await library.registry.enable(source.id, true);
      await expectLater(service.migrate(change), throwsA(isA<SourceFailure>()));
      expect(library.applied, isNull);
      final latest = await service.prepareMigration(
        book.id,
        matches.matches.single,
      );
      final revised = await service.reviseMigration(latest, {0: 1});
      await service.migrate(revised);
      expect(library.applied, 'reviewed-1');
      expect(library.catalog.calls, isEmpty);
    },
  );
}
