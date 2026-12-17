import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/app.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/preview.dart';

class ReviewLibrary extends PreviewLibrary {
  int writes = 0;
  @override
  Future<BackupReport?> restore(
    Future<bool> Function(BackupReport) approve,
  ) async {
    final plan = (
      added: 2,
      duplicates: 1,
      unavailable: 3,
      warnings: ['One source is missing.'],
    );
    if (!await approve(plan)) return null;
    writes++;
    return plan;
  }
}

void main() {
  testWidgets(
    'preview missing chapters and require confirmation before applying a backup',
    (tester) async {
      final library = ReviewLibrary();
      await tester.pumpWidget(NextReader(library: library));
      await tester.pumpAndSettle();
      await tester.tap(find.text('More').last);
      await tester.pumpAndSettle();
      Future<void> review() async {
        await tester.tap(find.text('Backup and restore'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Restore backup'));
        await tester.pumpAndSettle();
        expect(find.text('One source is missing.'), findsOneWidget);
        expect(find.textContaining('3 chapters'), findsWidgets);
      }

      await review();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(library.writes, 0);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await review();
      await tester.tap(find.text('Restore'));
      await tester.pumpAndSettle();
      expect(library.writes, 1);
    },
  );
}
