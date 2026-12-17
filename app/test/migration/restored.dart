import 'package:nextreader/features/downloads/data/queue_preferences.dart';
import 'package:nextreader/features/downloads/domain/source_library.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/migration/domain/migration.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/features/sources/domain/source.dart';
import 'package:nextreader/preview.dart';

import '../downloads/source_library_test.dart' show Store, TestCatalog;
import '../sources/fixtures.dart';

class Restored extends PreviewLibrary implements MigrationRepository {
  Restored() : super(empty: true);
  final source = decodeSources(sourceJson).sources.single;
  final registry = SourceRegistry(Store());
  final catalog = TestCatalog();
  late final service = SourceLibrary(
    this,
    registry,
    catalog,
    QueuePreferences(null),
  );
  String? applied;
  int previews = 0;
  bool undo = false;

  @override
  Future<MigrationOrigin?> migrationOrigin(int bookId) async => (
    sourceId: null,
    bookUrl: null,
    legacySourceId: '55',
    legacyBookKey: 'https://private.invalid/do-not-fetch',
    canUndo: false,
  );
  @override
  Future<MigrationPlan> previewMove(
    int bookId,
    String sourceId,
    BookDetails details,
    Map<int, int?> choices,
  ) async {
    previews++;
    final match = choices.containsKey(0) ? choices[0] : 0;
    return (
      token: 'reviewed-$match',
      matched: match == null ? 0 : 1,
      unmatched: match == null ? 1 : 0,
      append: [
        for (final idx in [0, 1])
          if (idx != match) idx,
      ],
      rows: [
        (
          index: 0,
          title: 'Spring',
          available: true,
          bookmarked: true,
          wasRead: false,
          notes: 1,
          targetIndex: match,
          reason: 'title',
        ),
      ],
    );
  }

  @override
  Future<Book> applyMove(
    int bookId,
    String sourceId,
    BookDetails details,
    Map<int, int?> choices,
    String token,
  ) async {
    applied = token;
    return (await books()).first;
  }

  @override
  Future<Book> undoMove(int bookId, int revision) async {
    undo = true;
    return (await books()).first;
  }
}
