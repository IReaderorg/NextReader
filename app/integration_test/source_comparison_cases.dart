import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/data/engine_source_comparison.dart';
import 'package:nextreader/features/sources/data/wasm_backend_native.dart';
import 'package:nextreader/features/sources/domain/source.dart';
import 'package:nextreader/features/sources/domain/source_comparison.dart';

void sourceComparisonTests() {
  testWidgets(
    'native comparison distinguishes a missing installation, an invalid selection and cancellation',
    (_) async {
      final directory = await Directory.systemTemp.createTemp(
        'reader-comparison-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final backend = NativeWasmBackend(directory: directory.path);
      final comparator = EngineSourceComparison(backend);
      final missing = Source(
        id: 'test.missing',
        name: 'Unavailable',
        language: 'en',
        version: 1,
        base: Uri.https('fixture.example.test'),
        sha256: 'f' * 64,
      );
      Future<SourceComparisonResult?> compare(
        List<Source> selection, {
        bool cancelled = false,
      }) => comparator.compare(
        title: 'Waves',
        sources: selection,
        currentSourceId: missing.id,
        cancelled: () => cancelled,
        onProgress: (done, total) {
          expect(total, selection.length);
          expect(done, inInclusiveRange(0, total));
        },
      );
      expect(await compare([missing], cancelled: true), isNull);
      final first = await compare([missing]);
      expect(first?.entries, isEmpty);
      expect(first?.unavailable, [missing]);
      await expectLater(
        compare([missing, missing]),
        throwsA(
          isA<ComparisonFailure>().having(
            (e) => e.issue,
            'issue',
            ComparisonIssue.invalid,
          ),
        ),
      );
      final second = await compare([]);
      expect(second?.entries, isEmpty);
      expect(second?.unavailable, isEmpty);
    },
  );
}
