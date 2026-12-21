import '../../library/domain/library.dart';
import '../../sources/domain/source.dart';

typedef MigrationGroup = ({String sourceId, int count});
typedef MigrationCandidates = ({
  List<MigrationGroup> groups,
  List<int> ids,
  bool more,
});

abstract interface class MigrationCandidateRepository {
  Future<MigrationCandidates> migrationCandidates({
    String? sourceId,
    required int after,
    required String query,
  });
}

/// Only explicit, reviewed migrations can turn backup keys into active URLs.
typedef MigrationOrigin = ({
  String? legacySourceId,
  String? legacyBookKey,
  String? sourceId,
  String? bookUrl,
  bool canUndo,
});

typedef MigrationRow = ({
  int index,
  String title,
  bool available,
  bool bookmarked,
  bool wasRead,
  int notes,
  int? targetIndex,
  String reason,
});

typedef MigrationPlan = ({
  String token,
  List<MigrationRow> rows,
  List<int> append,
  int matched,
  int unmatched,
});

abstract interface class MigrationRepository {
  Future<MigrationOrigin?> migrationOrigin(int bookId);
  Future<MigrationPlan> previewMove(
    int bookId,
    String sourceId,
    BookDetails details,
    Map<int, int?> choices,
  );
  Future<Book> applyMove(
    int bookId,
    String sourceId,
    BookDetails details,
    Map<int, int?> choices,
    String token,
  );
  Future<Book> undoMove(int bookId, int revision);
}
