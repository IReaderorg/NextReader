import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/bridge/native_library.dart';
import 'package:nextreader/features/library/domain/chapter_health.dart';

void healthTests() {
  testWidgets('native chapter health can stop at a page boundary and retry', (
    tester,
  ) async {
    final dir = await Directory.systemTemp.createTemp('nextreader-health-');
    addTearDown(() => dir.delete(recursive: true));
    final library = NativeLibrary(database: '${dir.path}/health.db');
    addTearDown(library.releaseIdleConnections);
    final book = await library.saveBook('Weather', 'Iris', [
      for (var i = 0; i < 66; i++)
        (
          title: 'Part $i',
          text: switch (i) {
            1 => 'Tiny',
            64 => '404 not found',
            65 => 'Blue 🌊',
            _ => 'Long enough to be a normal chapter. ' * 4,
          },
        ),
    ]);
    final progress = <(int, int)>[];
    void record(int done, int total) => progress.add((done, total));
    final partial = await library.scanChapterHealth(
      book.id,
      onProgress: record,
      cancelled: () => progress.isNotEmpty,
    );
    expect(progress, [(64, 66)]);
    expect(partial.totalChapters, 66);
    expect(partial.scannedChapters, 64);
    expect(partial.issues.single.index, 1);
    progress.clear();
    final full = await library.scanChapterHealth(book.id, onProgress: record);
    expect(progress, [(64, 66), (66, 66)]);
    expect(full.scannedChapters, 66);
    expect(full.healthyChapters, 63);
    expect(full.issues.map((issue) => issue.index), [1, 64, 65]);
    expect(full.issues.map((issue) => issue.kind), [
      ChapterIssueKind.tooShort,
      ChapterIssueKind.errorPage,
      ChapterIssueKind.tooShort,
    ]);
    expect(full.issues.first.reason, ChapterIssueReason.tooShort);
    expect(full.issues.first.wordCount, 1);
    expect(full.issues.first.characterCount, 4);
    expect(full.issues[1].reason, ChapterIssueReason.errorPage);
    expect(full.issues.last.wordCount, 2);
    expect(full.issues.last.characterCount, 6);
    expect(full.repairableIndices, isEmpty);
  });
}
