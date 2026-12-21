part of 'app_strings.dart';

extension StorageMaintenanceStrings on AppStrings {
  String get maintenanceClearDownloads => _text(
    'storageMaintenance.clearDownloads',
    'Clear downloaded chapters',
  );
  String get maintenanceClearDownloadsHint => _text(
    'storageMaintenance.clearDownloadsHint',
    'Review offline copies across all books, including unread chapters. A source may no longer offer them for download.',
  );
  String maintenanceClearDownloadsDetail(int chapters, int books) => _text(
    'storageMaintenance.clearDownloadsDetail',
    'Remove {0} downloaded chapters across {1} books, including unread copies? This cannot be undone. Sources may no longer offer the chapters. Local imports, mixed editions, saved reading positions, bookmarks, annotations, translations and pending repairs stay on this device.',
    [formatNumber(chapters), formatNumber(books)],
  );
  String get maintenanceNoDownloads => _text(
    'storageMaintenance.noDownloads',
    'No downloaded chapters are eligible for removal.',
  );
  String get maintenanceCaches => _text(
    'storageMaintenance.caches',
    'Cache management',
  );
  String get maintenanceImports => _text(
    'storageMaintenance.imports',
    'Import books',
  );
  String get maintenanceEpub => _text(
    'storageMaintenance.epub',
    'Import EPUB',
  );
  String get maintenancePdf => _text(
    'storageMaintenance.pdf',
    'Import PDF',
  );
  String get maintenancePdfHint => _text(
    'storageMaintenance.pdfHint',
    'Choose a text-based PDF up to 32 MiB.',
  );
  String get maintenanceNetwork => _text(
    'storageMaintenance.network',
    'Advanced network',
  );
  String get maintenanceDanger => _text(
    'storageMaintenance.danger',
    'Danger zone',
  );
  String get maintenanceScope => _text(
    'storageMaintenance.scope',
    'Review each action before confirming. Resets keep your books and reading progress.',
  );
  String get maintenanceCovers => _text(
    'storageMaintenance.covers',
    'Clear source cover previews',
  );
  String get maintenanceCoverHint => _text(
    'storageMaintenance.coverHint',
    'Free temporary thumbnails in memory. Saved book covers stay in your library.',
  );
  String maintenanceCoverSize(int kb) => _text(
    'storageMaintenance.coverSize',
    'Clear about {0} KB of source previews for this library? Open previews may stop loading. Browsing can download them again.',
    [formatNumber(kb)],
  );
  String get maintenanceNoCovers => _text(
    'storageMaintenance.noCovers',
    'No source previews are cached for this library.',
  );
  String get maintenanceCoversDone => _text(
    'storageMaintenance.coversDone',
    'Source cover previews cleared.',
  );
  String get maintenanceCoversFailed => _text(
    'storageMaintenance.coversFailed',
    'Could not clear the source cover previews.',
  );
  String get maintenanceCategories => _text(
    'storageMaintenance.categories',
    'Rebuild category index',
  );
  String get maintenanceChapters => _text(
    'storageMaintenance.chapters',
    'Rebuild chapter indexes',
  );
  String get maintenanceCategoryHint => _text(
    'storageMaintenance.categoryHint',
    'Keep category names and book assignments.',
  );
  String get maintenanceChapterHint => _text(
    'storageMaintenance.chapterHint',
    'Refresh lookups for offline and read chapters. Chapter text stays unchanged.',
  );
  String get maintenanceRebuildDetail => _text(
    'storageMaintenance.rebuildDetail',
    'Check the library first, then rebuild the selected indexes in one transaction. Other writes may pause. This cannot repair a damaged database or recover lost records.',
  );
  String get maintenanceRebuild => _text(
    'storageMaintenance.rebuild',
    'Rebuild',
  );
  String get maintenanceRebuilt => _text(
    'storageMaintenance.rebuilt',
    'Selected indexes rebuilt.',
  );
  String get maintenanceIndexFailed => _text(
    'storageMaintenance.indexFailed',
    'Index rebuild stopped. Open Diagnostics to check library status.',
  );
  String get maintenanceUndoThemes => _text(
    'storageMaintenance.undoThemes',
    'Undo saved theme reset',
  );
  String get maintenanceUndoHint => _text(
    'storageMaintenance.undoHint',
    'You can undo this here until you leave this page or save another theme.',
  );
  String get maintenanceUndoDone => _text(
    'storageMaintenance.undoDone',
    'Saved themes restored.',
  );
}
