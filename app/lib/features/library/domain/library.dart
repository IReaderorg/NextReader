import 'dart:collection' show UnmodifiableListView;
import 'dart:typed_data';

import 'chapter_health.dart';
import 'notebook.dart';
import 'shelf/shelf_queries.dart';

enum BookImportIssue {
  damagedComic,
  comicLimit,
  unsupportedComic,
  unsupportedScan,
  protectedPdf,
  pdfLimit,
  fileLimit,
  countLimit,
}

/// A transient system picker selection. No paths, provider URIs or book bytes
/// cross into the UI. Each call stages at most one book for the Rust importer.
typedef PickedBooks = ({
  int count,
  String? Function(int index) displayName,
  Future<Book?> Function(int index, bool Function() current) importAt,
  Future<void> Function() release,
});

abstract interface class BatchBookImporter {
  static const maxFiles = 50;
  Future<PickedBooks?> pickBooks();
}

final class BookImportFailure implements Exception {
  const BookImportFailure(this.issue, this.cause);
  final BookImportIssue issue;
  final Object cause;
}

/// Optional file metadata and previously stored IReader descriptions.
typedef ImportedBookDetails = ({
  String synopsis,
  List<String> genres,
  String publisher,
  String language,
  String series,
});

abstract interface class ImportedBookReader {
  Future<ImportedBookDetails?> importedBookDetails(int bookId);
}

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
  PreparedOffsets? highlightOffsets,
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

/// Local, explicit per-title settings. No page content or provider URLs.
typedef ImageBookLayout = ({
  String mode,
  String fit,
  bool paired,
  bool cover,
  bool wide,
});

typedef ImageBookLayoutState = ({String revision, ImageBookLayout? layout});

enum ImageLayoutIssue implements Exception { stale, unavailable, invalid }

abstract interface class BookImageLayouts {
  /// Null means the host predates per-book settings.
  Future<ImageBookLayoutState?> imageBookLayout(int bookId);
  Future<ImageBookLayoutState> saveImageBookLayout(
    int bookId,
    String revision,
    ImageBookLayout? layout, {
    required bool Function() current,
  });
}

abstract interface class ChapterImageReader {
  Future<Uint8List> readChapterImage(
    int id,
    int index,
    int sequence,
    String revision,
  );
}

/// Optional reader-only crop. A null result means an older host. Fetch the
/// original only in that case, never on a failed revision or transport error.
abstract interface class ChapterImagePreviewReader {
  Future<Uint8List?> readTrimmedChapterImage(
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

enum ChapterStepIssue implements Exception { upgrade, unavailable, stale }

/// A directional lookup in the live chapter catalog never starts a download
/// or changes the reading position. Null means no remaining matching chapter.
abstract interface class ChapterStepReader {
  Future<({int index, String title})?> adjacentChapter(
    int bookId,
    int anchor, {
    required bool forward,
    required bool unreadOnly,
    required bool offlineOnly,
    required bool skipRepeat,
  });
}

/// Indexed access for readers that need one live row before an action.
abstract interface class ChapterHeadingReader {
  Future<ChapterInfo?> readHeading(int bookId, int index);
}

/// Optional display read for artwork tiles. The original remains available
/// through LibraryRepository.cover for sharing and export.
abstract interface class ShelfCoverReader {
  Future<Uint8List?> shelfCover(int bookId, int maxWidth);
}

extension ChapterLookup on LibraryRepository {
  Future<ChapterInfo?> headingAt(int bookId, int index) async {
    if (index < 0) return null;
    if (this case final ChapterHeadingReader reader) {
      return reader.readHeading(bookId, index);
    }
    final rows = await contents(bookId);
    return index < rows.length ? rows[index] : null;
  }
}

/// Book Details can offer an inverse edit for exactly the rows that changed.
/// Read and bookmark revisions are independent and specific to one edition.
typedef ChapterCatalog = ({
  List<ChapterInfo> rows,
  String readRevision,
  String bookmarkRevision,
});
typedef ChapterFlagChange = ({List<int> changed, String revision});

enum ChapterFlagsIssue implements Exception { stale, unavailable }

typedef ReaderBookmark = ({ChapterInfo row, int total, String revision});

/// A row revision cannot be used for a catalog mutation or a different book.
/// Only a missing operation on an older server returns no review.
abstract interface class ReaderBookmarkStore {
  Future<ReaderBookmark?> reviewReaderBookmark(int bookId, int index);
  Future<ReaderBookmark> changeReaderBookmark(
    int bookId,
    int index, {
    required bool value,
    required String revision,
  });
}

/// Opening a drawer needs only the first page and a handle for later pages.
abstract interface class ChapterWindowReader {
  Future<ChapterHeadingWindow?> headingWindow(
    int bookId, {
    bool Function()? current,
  });
}

typedef HeadingSearch = ({
  String term,
  int? ordinal,
  bool unreadOnly,
  bool bookmarkedOnly,
  bool offlineOnly,
});

/// Keep the engine's page stamps with the immutable rows that they describe.
/// The previous screen result is the only cache. It expires with that result.
final class _StampedHeadings extends UnmodifiableListView<ChapterInfo> {
  _StampedHeadings(List<ChapterInfo> super.rows, List<String> stamps)
    : stamps = List.unmodifiable(stamps);

  final List<String> stamps;
}

/// Pages and sparse search results share the opening's chapter revisions.
final class ChapterHeadingWindow {
  const ChapterHeadingWindow({
    required this.total,
    required this.first,
    required this._read,
    this._stamps = const [],
    this._match,
  });

  static const pageSize = 512;
  static const batchPages = 4;
  final int total;
  final ChapterCatalog first;
  final List<String> _stamps;

  static bool canReuse(ChapterCatalog? catalog) =>
      catalog?.rows is _StampedHeadings;

  final Future<List<ChapterInfo>> Function(int, bool, bool Function()?) _read;
  final Future<Map<int, ChapterInfo>?> Function(HeadingSearch)? _match;

  /// An empty map is a completed search. Null delegates a broad search or
  /// an older host to the existing full-catalog path.
  Future<Map<int, ChapterInfo>?> matches({
    required String term,
    required int? ordinal,
    required bool unreadOnly,
    required bool bookmarkedOnly,
    required bool offlineOnly,
    bool Function()? current,
  }) async {
    if (current?.call() == false) throw ChapterFlagsIssue.stale;
    final match = _match;
    if (match == null || term.length > 512) return null;
    final result = await match((
      term: term,
      ordinal: ordinal,
      unreadOnly: unreadOnly,
      bookmarkedOnly: bookmarkedOnly,
      offlineOnly: offlineOnly,
    ));
    if (current?.call() == false) throw ChapterFlagsIssue.stale;
    return result;
  }

  Future<List<ChapterInfo>> page(int start, {bool Function()? current}) async {
    if (start < 0 ||
        start >= total ||
        start % pageSize != 0 ||
        current?.call() == false) {
      throw ChapterFlagsIssue.stale;
    }
    if (start == 0) return first.rows;
    return _read(start, false, current);
  }

  Future<ChapterCatalog> collect({
    bool Function()? current,
    ChapterCatalog? previous,
  }) async {
    if (current?.call() == false) throw ChapterFlagsIssue.stale;
    if (first.rows.length == total) return first;
    final stamped =
        first.rows.length == pageSize &&
        _stamps.length == (total - 1) ~/ pageSize;
    final old = previous?.rows;
    final prior =
        stamped &&
            old is _StampedHeadings &&
            old.length == total &&
            old.stamps.length == _stamps.length
        ? old
        : null;
    // The opening already includes the first page. All other stamps cover
    // edition, position, titles, flags, availability and both dates.
    bool matches(int i) => prior != null && prior.stamps[i] == _stamps[i];
    ChapterCatalog result(List<ChapterInfo> rows) => (
      rows: rows,
      readRevision: first.readRevision,
      bookmarkRevision: first.bookmarkRevision,
    );
    if (prior != null) {
      var i = 0;
      while (i < _stamps.length && matches(i)) {
        i++;
      }
      if (i == _stamps.length) {
        var row = 0;
        while (row < pageSize && first.rows[row] == prior[row]) {
          row++;
        }
        if (row == pageSize) return result(prior);
      }
    }

    final rows = List<ChapterInfo>.of(first.rows);
    while (rows.length < total) {
      if (current?.call() == false) throw ChapterFlagsIssue.stale;
      final start = rows.length;
      final offset = start ~/ pageSize - 1;
      if (stamped && start % pageSize != 0) throw ChapterFlagsIssue.stale;
      if (prior != null && matches(offset)) {
        final end = start + pageSize;
        rows.addAll(prior.getRange(start, end > total ? total : end));
        continue;
      }
      // Don't transfer an already reviewed page to fill a batch.
      var batch = true;
      if (prior != null) {
        for (
          var i = offset + 1;
          i < _stamps.length && i < offset + batchPages;
          i++
        ) {
          if (matches(i)) {
            batch = false;
            break;
          }
        }
      }
      final next = await _read(start, batch, current);
      if (next.isEmpty ||
          start + next.length > total ||
          current?.call() == false) {
        throw ChapterFlagsIssue.stale;
      }
      rows.addAll(next);
    }
    return result(stamped ? _StampedHeadings(rows, _stamps) : rows);
  }
}

abstract interface class ReviewedChapters {
  /// Stop fetching further heading pages when the caller has left this
  /// book or superseded the read. Null is reserved for an older host.
  Future<ChapterCatalog?> chapterCatalog(
    int bookId, {
    bool Function()? current,
  });
  Future<ChapterFlagChange> changeChapterFlags(
    int bookId,
    List<int> indices, {
    required bool bookmark,
    required bool value,
    required String revision,
  });
}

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
  savedMedia,
  existingMedia,
  illustratedResume,
  illustratedBookmarks,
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
enum RestoreIssue implements Exception {
  stale,
  limit,
  storage,
  illustratedUnsupported,
}

/// A null percentage means the picker does not know the final byte count.
/// Cancellation is withdrawn before the transaction passes its commit point.
typedef RestoreProgress = ({int? percent, Future<bool> Function()? cancel});

abstract interface class CancellableBackupRestore implements BackupRepository {
  Future<BackupReport?> restoreWithProgress(
    Future<bool> Function(BackupReport) approve,
    void Function(RestoreProgress progress) report,
  );
}

abstract interface class BackupRepository {
  /// Recheck the initiating session before handing bytes to the destination.
  Future<bool> backup({bool Function()? stillApproved});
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

/// Slot numbers are temporary, valid only for the reviewed archive and library.
typedef LegacyRecoveryBook = ({
  int slot,
  String title,
  String author,
  int chapters,
});

typedef RecoverySelection = Future<List<int>?> Function(
  LegacyRecovery plan,
  List<LegacyRecoveryBook> choices,
);

abstract interface class SelectedLegacyTextRecovery
    implements LegacyTextRecovery {
  Future<LegacyRecovery?> recoverSelectedText({
    required RecoverySelection select,
    required Future<bool> Function(LegacyRecovery) approveLegacy,
  });
}

/// Only explicitly selected, completely missing illustrated chapters from a
/// portable archive. A text-only preview cannot authorize this operation.
abstract interface class IllustratedChapterRecovery
    implements SelectedLegacyTextRecovery {
  Future<LegacyRecovery?> recoverIllustratedChapters({
    required RecoverySelection select,
  });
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
  const ActivityFilter.all({this.search})
    : kind = ActivityFilterKind.all,
      categoryId = null,
      groupByNovel = false,
      since = null,
      until = null;
  const ActivityFilter.uncategorized({this.search})
    : kind = ActivityFilterKind.uncategorized,
      categoryId = null,
      groupByNovel = false,
      since = null,
      until = null;
  const ActivityFilter.category(int id, {this.search})
    : kind = ActivityFilterKind.category,
      categoryId = id,
      groupByNovel = false,
      since = null,
      until = null;
  ActivityFilter.updates(
    ActivityFilter scope, {
    this.search,
    this.since,
    this.until,
  }) : kind = scope.kind,
       categoryId = scope.categoryId,
       groupByNovel = false;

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

enum UpdateSelectionIssue { stale, upgrade }

/// Local feed visibility only. A host without this capability must not
/// substitute a global clear or change the chapter's fetched timestamp.
abstract interface class UpdateDismissalRepository {
  Future<void> dismissReviewedUpdates(List<ReviewedUpdate> entries);
}

typedef ReviewedUpdate = ({
  int bookId,
  int index,
  String revision,
  bool bookmarked,
});

typedef ActivityWindow = ({
  List<ReviewedUpdate> updates,
  List<ChapterActivity> events,
  List<Book> books,
  bool hasNextPage,
});

typedef ActivityClearPreview = ({bool history, int count, String revision});

enum ActivityClearIssue { stale, upgrade }

/// Optional combined read for stores which own both the book and its events.
abstract interface class ActivityWindowRepository {
  Future<ActivityClearPreview> previewActivityClear({required bool history});
  Future<void> clearActivityReviewed(ActivityClearPreview preview);

  Future<void> changeReviewedUpdates(
    List<ReviewedUpdate> entries, {
    bool? read,
    bool? bookmarked,
  });

  Future<ActivityWindow> activityWindow({
    required bool history,
    required int offset,
    required int limit,
    required ActivityFilter filter,
  });
}

/// Legacy stores can supply events and book summaries separately. Never issue
/// their second read after the user has left the page or changed the filter.
extension LibraryActivityPages on LibraryRepository {
  Future<ActivityWindow?> readActivityWindow({
    required bool history,
    required int offset,
    required int limit,
    required bool Function() current,
    ActivityFilter filter = const ActivityFilter.all(),
    List<Book> supplied = const [],
    Map<int, Book> known = const {},
  }) async {
    final store = this;
    if (store is ActivityWindowRepository) {
      final result = await (store as ActivityWindowRepository).activityWindow(
        history: history,
        offset: offset,
        limit: limit,
        filter: filter,
      );
      return current() ? result : null;
    }
    final events = await activity(
      history: history,
      offset: offset,
      limit: limit,
      filter: filter,
    );
    if (!current()) return null;
    final missing = {
      for (final event in events)
        if (!known.containsKey(event.bookId)) event.bookId,
    };
    final books = [
      for (final book in supplied)
        if (missing.remove(book.id)) book,
    ];
    if (missing.isNotEmpty) {
      books.addAll(await shelfPage(missing.toList(growable: false)));
    }
    if (!current()) return null;
    return (
      events: events,
      books: books,
      updates: const <ReviewedUpdate>[],
      hasNextPage: events.length == limit,
    );
  }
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

/// A nonempty set of available chapter ordinals in original book order.
typedef EpubSelection = ({
  List<int> indices,
  bool translated,
  bool includeImages,
});

typedef EpubExportReview = ({
  String revision,
  String readRevision,
  int chapters,
  int images,
  String? language,
});

enum EpubExportIssue implements Exception {
  selection,
  missing,
  imagesRequired,
  translation,
  stale,
  limit,
  unsupported,
  failed,
}

abstract interface class SelectedEpubExporter {
  Future<EpubExportReview> previewSelectedEpub(int id, EpubSelection selection);
  Future<bool> exportSelectedEpub(
    Book book,
    EpubSelection selection,
    EpubExportReview review,
    EpubExportOptions options, {
    required bool Function() current,
  });
}

/// Optional portable typography in CSS pixels, percentages and hundredths of an em.
final class EpubTypography {
  const EpubTypography({
    this.family = 'serif',
    this.fontSize = 16,
    this.headingPercent = 150,
    this.paragraphSpacing = 100,
  });

  final String family;
  final int fontSize, headingPercent, paragraphSpacing;

  EpubTypography copyWith({
    String? family,
    int? fontSize,
    int? headingPercent,
    int? paragraphSpacing,
  }) => EpubTypography(
    family: family ?? this.family,
    fontSize: fontSize ?? this.fontSize,
    headingPercent: headingPercent ?? this.headingPercent,
    paragraphSpacing: paragraphSpacing ?? this.paragraphSpacing,
  );
}

/// Formatting choices shown in the pre-export EPUB sheet.
class EpubExportOptions {
  const EpubExportOptions({
    this.includeCover = true,
    this.includeToc = true,
    this.numberedChapters = false,
    this.relaxedSpacing = false,
    this.typography,
  });

  final bool includeCover;
  final bool includeToc;
  final bool numberedChapters;
  final bool relaxedSpacing;
  final EpubTypography? typography;

  EpubExportOptions copyWith({
    bool? includeCover,
    bool? includeToc,
    bool? numberedChapters,
    bool? relaxedSpacing,
    EpubTypography? typography,
    bool clearTypography = false,
  }) => EpubExportOptions(
    includeCover: includeCover ?? this.includeCover,
    includeToc: includeToc ?? this.includeToc,
    numberedChapters: numberedChapters ?? this.numberedChapters,
    relaxedSpacing: relaxedSpacing ?? this.relaxedSpacing,
    typography: clearTypography ? null : typography ?? this.typography,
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
    this.nextChapter,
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
  final int? nextChapter;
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

enum BookRemovalIssue implements Exception { changed, limit, unavailable }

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

  /// Capture exactly what the removal prompt is asking the reader to delete.
  Future<Future<void> Function()> reviewRemoval(int id);
  Future<void> remove(int id);
  Future<bool> export(
    Book book, {
    EpubExportOptions options = const EpubExportOptions(),
  });
}
