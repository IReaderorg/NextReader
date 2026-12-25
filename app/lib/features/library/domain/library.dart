import 'dart:typed_data';

import 'chapter_health.dart';
import 'notebook.dart';
import 'shelf/shelf_queries.dart';

typedef Chapter = ({String title, String text});

/// Offsets are UTF-16 boundaries. Several pictures can share one boundary.
typedef ChapterImage = ({
  int sequence,
  int offset,
  int? preparedOffset,
  String? alt,
  int width,
  int height,
  int bytes,
});

typedef ChapterImages = ({String revision, List<ChapterImage> items});
typedef PreparedReading = ({
  Chapter original,
  Chapter prepared,
  ChapterImages? images,
});

/// A single snapshot for explicit reader entry. Prefetch only needs the text
/// and images in [PreparedReading].
typedef OpenedReading = ({
  PreparedReading reading,
  ReaderPosition? position,
  String? translation,
  bool translationUnavailable,
});

abstract interface class ReaderChapterOpener {
  Future<OpenedReading> openReading(int id, int index);
}

typedef PreloadedReading = ({
  int bookId,
  int index,
  String identity,
  PreparedReading reading,
});

/// A preload must never establish the baseline for a position write.
abstract interface class ReaderPreloader implements ReaderChapterOpener {
  Future<PreloadedReading?> preloadReading(int id, int index);
  Future<OpenedReading?> openPreloaded(PreloadedReading chapter);
}

abstract interface class ChapterImageReader {
  Future<Uint8List> readChapterImage(
    int id,
    int index,
    int sequence,
    String revision,
  );
}

typedef ReaderPosition = ({
  int chapter,
  double progress,
  double lastRead,
  String revision,
});

typedef PositionUpdate = ({bool saved, ReaderPosition current});

/// A checked reader must never fall back to an unconditional write.
abstract interface class CheckedReaderPositions {
  Future<ReaderPosition> readerPosition(int id);
  Future<PositionUpdate> savePosition(
    int id,
    int chapter,
    double progress, {
    required String expectedRevision,
  });
}

/// Engine readers can return the optional transformed version in the same
/// call as the original used for annotations and saved translation matching.
abstract interface class PreparedChapterReader {
  Future<PreparedReading> readPrepared(
    int id,
    int index, {
    void Function(ReaderPosition)? onPosition,
  });
}

typedef ChapterInfo = ({
  String title,
  bool bookmarked,
  bool available,
  bool wasRead,
  double addedAt,
  int? uploadedAtMs,
});

enum BackupNoticeKind {
  unmatchedHistory,
  missingOfflineText,
  booksWithoutChapters,
  skippedPages,
  numericHistory,
  unsupportedFields,
  excludedTrackers,
  excludedThemes,
  excludedStatistics,
  excludedSettings,
  pendingBooks,
  collections,
  annotations,
  keepGoals,
  importGoals,
  readingSessions,
  categoryRules,
  readingRules,
  downloads,
  cloudStrategy,
  providerLinks,
}

typedef BackupNotice = ({BackupNoticeKind kind, int count});

typedef BackupReport = ({
  int added,
  int duplicates,
  int unavailable,
  int quotes,
  int reviews,
  int translations,
  List<BackupNotice> warnings,
});

class Collection {
  const Collection(this.id, this.name);
  final int id;
  final String name;
  static const all = Collection(0, 'All');
}

/// Recoverable outcomes that need guidance beyond a generic file error.
enum RestoreIssue implements Exception { stale, limit }

abstract interface class BackupRepository {
  Future<bool> backup();
  Future<BackupReport?> restore(Future<bool> Function(BackupReport) approve);
}

enum BackupSection {
  covers,
  categories,
  annotations,
  translations,
  reviews,
  quotes,
  readingRules,
  statistics,
  downloads,
  cloud,
}

abstract interface class CustomBackupRepository {
  Future<bool> backupCustom(
    Set<BackupSection> sections,
    bool Function() stillApproved,
  );
}

typedef LegacyRecovery = ({int books, int chapters});

abstract interface class LegacyTextRecovery {
  Future<LegacyRecovery?> recoverLegacyText(
    Future<bool> Function(LegacyRecovery) approve,
  );
}

abstract interface class RestorableBackupArchive {
  Future<Uint8List> backupBytes();
  Future<BackupReport?> restoreBytes(
    String name,
    List<int> bytes,
    Future<bool> Function(BackupReport) approve,
  );
}

abstract interface class CollectionRepository {
  Future<List<Collection>> collections();
  Future<Set<int>> members(int category);
  Future<Set<int>> bookCollections(int id);
  Future<int> createCollection(String name, {int? bookId});
  Future<void> assign(int category, int id, bool value);
  Future<void> deleteCollection(int category);
}

typedef ChapterActivity = ({
  int bookId,
  int index,
  String title,
  double time,
  bool available,
  bool wasRead,
});

enum ActivityFilterKind { all, uncategorized, category }

class ActivityFilter {
  const ActivityFilter.all()
    : kind = ActivityFilterKind.all,
      categoryId = null,
      search = null,
      groupByNovel = false,
      since = null,
      until = null;
  const ActivityFilter.uncategorized()
    : kind = ActivityFilterKind.uncategorized,
      categoryId = null,
      search = null,
      groupByNovel = false,
      since = null,
      until = null;
  const ActivityFilter.category(int id)
    : kind = ActivityFilterKind.category,
      categoryId = id,
      search = null,
      groupByNovel = false,
      since = null,
      until = null;
  const ActivityFilter.history({
    this.search,
    this.groupByNovel = false,
    this.since,
    this.until,
  }) : kind = ActivityFilterKind.all,
       categoryId = null;

  final ActivityFilterKind kind;
  final int? categoryId;
  final String? search;
  final bool groupByNovel;
  final double? since;
  final double? until;

  bool get isDefault =>
      kind == ActivityFilterKind.all &&
      (search == null || search!.trim().isEmpty) &&
      !groupByNovel &&
      since == null &&
      until == null;

  @override
  bool operator ==(Object other) =>
      other is ActivityFilter &&
      other.kind == kind &&
      other.categoryId == categoryId &&
      other.search == search &&
      other.groupByNovel == groupByNovel &&
      other.since == since &&
      other.until == until;

  @override
  int get hashCode =>
      Object.hash(kind, categoryId, search, groupByNovel, since, until);
}

abstract interface class HistorySelectionRepository {
  Future<void> removeHistorySelected(
    List<ChapterActivity> entries, {
    required bool byBook,
  });
}

abstract interface class ActivityRepository {
  Future<List<ChapterActivity>> activity({
    required bool history,
    required int offset,
    int limit = 60,
    ActivityFilter filter = const ActivityFilter.all(),
  });
  Future<void> clearHistory({int? id});
  Future<void> removeHistoryEntry(int id, int index);
  Future<void> clearUpdates();
  Future<void> markRead(int id, int index, bool value);
}

/// Formatting choices shown in the pre-export EPUB sheet.
class EpubExportOptions {
  const EpubExportOptions({
    this.includeCover = true,
    this.includeToc = true,
    this.numberedChapters = false,
    this.relaxedSpacing = false,
  });

  final bool includeCover;
  final bool includeToc;
  final bool numberedChapters;
  final bool relaxedSpacing;

  EpubExportOptions copyWith({
    bool? includeCover,
    bool? includeToc,
    bool? numberedChapters,
    bool? relaxedSpacing,
  }) => EpubExportOptions(
    includeCover: includeCover ?? this.includeCover,
    includeToc: includeToc ?? this.includeToc,
    numberedChapters: numberedChapters ?? this.numberedChapters,
    relaxedSpacing: relaxedSpacing ?? this.relaxedSpacing,
  );
}

class Book {
  const Book({
    required this.id,
    required this.title,
    required this.author,
    required this.count,
    this.unread,
    this.downloaded,
    this.chapter = 0,
    this.progress = 0,
    this.lastRead = 0,
    this.isLocal = false,
    this.sourceId,
    this.sourceLanguage,
    this.fetchedAt = 0,
    this.publicationStatus = 0,
    this.lastUpdated = 0,
    this.hasCover = false,
    this.favorite = false,
    this.pinned = false,
    this.archived = false,
  });
  final int id;
  final String title;
  final String author;
  final int count;
  final int? unread;
  final int? downloaded;
  final int chapter;
  final double progress;
  final double lastRead;
  final bool isLocal;
  final String? sourceId;
  final String? sourceLanguage;
  final double fetchedAt;
  final int publicationStatus;
  final double lastUpdated;
  final bool hasCover;
  final bool favorite;
  final bool pinned;
  final bool archived;

  double get fraction => count == 0 ? 0 : (chapter + progress) / count;
  bool get started => lastRead > 0;
  bool get finished => fraction >= 1;
}

abstract interface class CoverAccentReader {
  Future<int?> coverAccent(int id);
}

abstract interface class LibraryRepository
    implements
        CollectionRepository,
        ShelfQueries,
        BackupRepository,
        ActivityRepository,
        Notebook {
  Future<List<Book>> books();
  Future<Book?> importBook();
  Future<Book> saveBook(String title, String author, List<Chapter> chapters);
  Future<Uint8List?> cover(int id);
  Future<List<ChapterInfo>> contents(int id);
  Future<Chapter> read(int id, int chapter);

  /// Inspect downloaded chapters without fetching missing text. Progress
  /// counts only available chapters. Callers discard cancelled results.
  Future<ChapterHealthReport> scanChapterHealth(
    int id, {
    void Function(int done, int total)? onProgress,
    bool Function()? cancelled,
  });

  Future<void> position(int id, int chapter, double progress);
  Future<void> bookmark(int id, int chapter, bool value);
  Future<void> favorite(int id, bool value);
  Future<void> remove(int id);
  Future<bool> export(
    Book book, {
    EpubExportOptions options = const EpubExportOptions(),
  });
}
