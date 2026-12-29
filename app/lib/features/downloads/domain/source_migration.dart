part of 'source_library.dart';

/// A review pins both the chosen installation and the engine's snapshot.
/// Updates or even a disable/enable cycle invalidate previous approval.
final class MigrationReview {
  const MigrationReview._(
    this.bookId,
    this._entry,
    this.details,
    this.choices,
    this.plan,
  );
  final int bookId;
  final InstalledSource _entry;
  Source get source => _entry.source;
  final BookDetails details;
  final Map<int, int?> choices;
  final MigrationPlan plan;
}

extension SourceMigration on SourceLibrary {
  MigrationRepository get _moves {
    final target = library;
    if (target is! MigrationRepository) {
      throw const SourceFailure(SourceIssue.migrationTarget);
    }
    return target as MigrationRepository;
  }

  Future<MigrationOrigin?> migrationOrigin(int id) async {
    if (library is! MigrationRepository) return null;
    return _moves.migrationOrigin(id);
  }

  Future<List<Source>> migrationSources() async {
    await registry.load();
    return [
      for (final row in registry.entries)
        if (row.enabled && row.source.canSearch) row.source,
    ];
  }

  Future<({Source source, Uri url})?> legacySuggestion(
    int bookId,
    List<Source> sources,
  ) async {
    final Object backend = registry.repository;
    if (backend is! LegacySourceHints || sources.isEmpty) return null;
    try {
      return await backend.legacyMatch(bookId, sources);
    } on SourceFailure {
      // Manual search remains available on older hosts and after upgrades.
      return null;
    }
  }

  InstalledSource _installation(Source source, Uri url) {
    final entry = _authorized(source.id, url);
    if (!identical(entry.source, source)) {
      throw const SourceFailure(SourceIssue.changed);
    }
    return entry;
  }

  Future<Results> findReplacement(
    Source source,
    String term,
    int page, {
    bool Function()? cancelled,
  }) async {
    await registry.load();
    final entry = _installation(source, source.base);
    if (term.trim().isEmpty || !source.canSearch) {
      throw const SourceFailure(SourceIssue.migrationSearch);
    }
    final result = await FindBooks(catalog)(
      [source],
      term.trim(),
      page,
      cancelled: cancelled,
    );
    _recheck(entry, source.base);
    return result;
  }

  Future<MigrationReview> prepareMigration(
    int id,
    BookMatch match, {
    bool Function()? active,
  }) async {
    await registry.load();
    if (active?.call() == false) throw const SourceFailure(SourceIssue.changed);
    final entry = _installation(match.source, match.book.url);
    final details = await _details(
      entry,
      match.book,
      active == null ? null : (current: active, whilePresented: active),
    );
    if (active?.call() == false) throw const SourceFailure(SourceIssue.changed);
    _recheck(entry, match.book.url);
    if (details.book.url != match.book.url ||
        details.chapters.any((c) => c.url.origin != match.source.base.origin)) {
      throw const SourceFailure(SourceIssue.changed);
    }
    return _review(id, entry, (
      book: details.book,
      summary: details.summary,
      genres: details.genres,
      publicationStatus: details.publicationStatus,
      chapters: List<RemoteChapter>.unmodifiable(details.chapters),
    ), const {});
  }

  Future<MigrationReview> reviseMigration(
    MigrationReview previous,
    Map<int, int?> choices,
  ) => _review(
    previous.bookId,
    previous._entry,
    previous.details,
    Map.unmodifiable(choices),
  );

  Future<MigrationReview> _review(
    int id,
    InstalledSource entry,
    BookDetails details,
    Map<int, int?> choices,
  ) async {
    _recheck(entry, details.book.url);
    final plan = await _moves.previewMove(
      id,
      entry.source.id,
      details,
      choices,
    );
    _recheck(entry, details.book.url);
    return MigrationReview._(id, entry, details, choices, plan);
  }

  Future<Book> migrate(
    MigrationReview review, {
    bool Function()? active,
  }) async {
    if (review.plan.matched == 0) {
      throw const SourceFailure(SourceIssue.migrationMatch);
    }
    final id = review.bookId;
    final url = review.details.book.url;
    _recheck(review._entry, url);
    await queue.cancel(id);
    if (active != null && !active()) {
      throw const SourceFailure(SourceIssue.changed);
    }
    _recheck(review._entry, url);
    final book = await _moves.applyMove(
      id,
      review.source.id,
      review.details,
      review.choices,
      review.plan.token,
    );
    forget(id);
    return _cover(book, review._entry, url);
  }

  Future<Book> undoMigration(
    int id,
    int revision, {
    bool Function()? active,
  }) async {
    await queue.cancel(id);
    if (active != null && !active()) {
      throw const SourceFailure(SourceIssue.changed);
    }
    final book = await _moves.undoMove(id, revision);
    forget(id);
    return book;
  }
}
