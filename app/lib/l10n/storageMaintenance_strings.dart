part of 'app_strings.dart';

extension StorageMaintenanceStrings on AppStrings {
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
