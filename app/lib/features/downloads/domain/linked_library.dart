import 'dart:typed_data';

import '../../library/domain/library.dart';
import '../../migration/domain/migration.dart'
    show MigrationOrigin, MigrationRepository;
import '../../sources/domain/source.dart';
import 'storage_cleanup.dart';

typedef RefreshTarget = ({
  int bookId,
  int revision,
  String sourceId,
  RemoteBook book,
});
typedef RefreshResult = ({Book book, int added});

abstract interface class RefreshDownloads {
  Future<RefreshResult> refreshAndDownload(
    int id,
    int revision,
    String sourceId,
    BookDetails details,
  );
}

typedef RefreshReport = ({int added, int failed, int checked});

/// No provider response, URL, credentials or exception escapes to the view.
typedef RefreshProblem = ({
  int bookId,
  String title,
  SourceIssue issue,
  bool canRetry,
});

/// Bulk selection is deliberately separate from explicit book access. A
/// one-book selection made through "refresh all" still respects a pause.
abstract interface class BulkRefreshLibrary {
  Future<List<RefreshTarget>> bulkRefreshTargets(List<int> bookIds);
}

enum BookUpdateMode { inherit, manual, paused, interval }

typedef BookUpdatePolicy = ({
  int bookId,
  int revision,
  BookUpdateMode mode,
  int intervalHours,
});

enum BookUpdateIssue { invalid, stale, limit, storage }

final class BookUpdateFailure implements Exception {
  const BookUpdateFailure(this.issue, [this.cause]);
  final BookUpdateIssue issue;
  final Object? cause;
}

abstract interface class BookUpdatePolicyStore {
  Future<BookUpdatePolicy> bookUpdatePolicy(int bookId);
  Future<BookUpdatePolicy> setBookUpdatePolicy(BookUpdatePolicy policy);
}

/// A single active library identity. A chapter ordinal is present only for
/// a requested key that still maps to a local chapter, including sparse links.
typedef CatalogLink = ({Book book, int revision, int read, int? ordinal});

/// An active mapping at one link revision. Only requested ordinals are present.
typedef LinkedSelection = ({
  String sourceId,
  int revision,
  Map<int, RemoteChapter> byIndex,
});

abstract interface class LinkedChapterReader {
  /// One snapshot of 1–256 distinct ordinals. Missing mappings stay absent.
  Future<LinkedSelection?> linkedChapterWindow(int bookId, List<int> ordinals);
}

/// Book-level actions never need chapter URLs or a full remote catalog.
abstract interface class LinkedBookReference {
  String get sourceId;
  RemoteBook get book;
  int get revision;
}

final class ActiveBookLink implements LinkedBookReference {
  ActiveBookLink({
    required this.sourceId,
    required this.book,
    required this.revision,
    required this.summary,
    required this.genres,
    required this.publicationStatus,
    required Iterable<int> ordinals,
  }) : mapped = Set<int>.unmodifiable(ordinals);

  @override
  final String sourceId;
  @override
  final RemoteBook book;
  @override
  final int revision;
  final String summary;
  final List<String>? genres;
  final int? publicationStatus;
  final Set<int> mapped;
}

typedef BookLinkReview = ({MigrationOrigin? origin, ActiveBookLink? active});

abstract interface class BookLinkReader {
  Future<BookLinkReview> readBookLinks(int bookId);
}

extension BookLinkLookup on LinkedLibrary {
  Future<BookLinkReview> bookLinks(int bookId) async {
    final owner = this;
    if (owner is BookLinkReader) {
      return (owner as BookLinkReader).readBookLinks(bookId);
    }
    // Existing preview and embedded libraries can still provide the full link.
    final full = await linkedBook(bookId);
    final origin = owner is MigrationRepository
        ? await (owner as MigrationRepository).migrationOrigin(bookId)
        : null;
    return (
      origin: origin,
      active: full == null
          ? null
          : ActiveBookLink(
              sourceId: full.sourceId,
              book: full.book,
              revision: full.revision,
              summary: full.details.summary,
              genres: full.details.genres,
              publicationStatus: full.details.publicationStatus,
              ordinals: full.byIndex.keys,
            ),
    );
  }
}

class LinkedBook implements LinkedBookReference {
  LinkedBook({
    required this.sourceId,
    required this.details,
    this.revision = 0,
    List<int>? ordinals,
  }) : byIndex = Map.unmodifiable({
         for (final (i, chapter) in details.chapters.indexed)
           (ordinals?[i] ?? i): chapter,
       });
  @override
  final String sourceId;
  final BookDetails details;
  @override
  RemoteBook get book => details.book;
  @override
  final int revision;

  /// Sparse after switching sources. A missing ordinal stays local-only.
  final Map<int, RemoteChapter> byIndex;
}

abstract interface class LinkedLibrary
    implements LibraryRepository, StorageCleanup {
  /// A concurrent add leaves the other book unchanged and returns null.
  Future<Book?> addSource(String sourceId, BookDetails details);
  Future<Book> linkSource(String sourceId, BookDetails details);
  Future<CatalogLink?> linkedCatalog(
    String sourceId,
    Uri bookUrl, {
    Uri? chapterUrl,
  });
  Future<LinkedBook?> linkedBook(int id);
  Future<List<int>> linkedIds();

  /// Active links only, in requested order, for up to 128 library IDs.
  Future<List<RefreshTarget>> refreshTargets(List<int> bookIds);
  Future<void> storeLinked(
    int id,
    int revision,
    int index,
    Uri url,
    String text,
  );
  Future<int> evictLinked(int id, int revision, List<Uri> urls);

  /// The added count belongs to this commit, even if another refresh ran.
  Future<RefreshResult> refreshLinked(
    int id,
    int revision,
    String sourceId,
    BookDetails details,
  );
  Future<Book> saveCover(int id, int revision, Uri url, Uint8List bytes);
}
