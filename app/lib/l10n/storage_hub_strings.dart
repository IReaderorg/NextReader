part of 'app_strings.dart';

extension StorageHubStrings on AppStrings {
  String get storageHubCategoriesHint =>
      _text('storageHub.categoriesHint', 'Organize your library');
  String get storageHubReposHint =>
      _text('storageHub.reposHint', 'Manage external WASM source repositories');
  String get storageHubSourcesHint =>
      _text('storageHub.sourcesHint', 'Manage installed WASM novel sources');
  String get storageHubPrivacyHint => _text(
    'storageHub.privacyHint',
    'App lock, incognito mode & reading privacy',
  );
  String get storageHubPlatform =>
      _text('storageHub.platform', 'Notifications & Platform');
  String get storageHubPlatformHint => _text(
    'storageHub.platformHint',
    'Download limits, notifications, device unlock and app links',
  );
  String get storageHubCleanTitle =>
      _text('storageHub.cleanTitle', 'Clean read downloads?');
  String storageHubCleanDetail(int chapters, int books) => _text(
    'storageHub.cleanDetail',
    'Offline copies to remove · {0}\nBooks linked to a source · {1}\n\nYour books, bookmarks and reading progress will stay in your library.',
    [formatNumber(chapters), formatNumber(books)],
  );
  String get storageHubClean => _text('storageHub.clean', 'Clean');
  String storageHubRemoved(int count) =>
      _plural('storageHub.removed', count, const {
        'one': 'Removed {0} downloaded chapter.',
        'other': 'Removed {0} downloaded chapters.',
      });
  String get storageHubChanged => _text(
    'storageHub.changed',
    'Downloads changed. Review the library and try again.',
  );
  String get storageHubLimit => _text(
    'storageHub.limit',
    'This selection is too large. Remove downloads from one book or individual chapters.',
  );
  String storageHubOfflineRatio(int done, int total) => _text(
    'storageHub.offlineRatio',
    '{0}/{1}',
    [formatNumber(done), formatNumber(total)],
  );
  String get storageHubFailed =>
      _text('storageHub.failed', 'Could not remove downloaded chapters.');
  String get storageHubReadTitle =>
      _text('storageHub.readTitle', 'Clean read chapters?');
  String storageHubRemoveTitle(String title) =>
      _text('storageHub.removeTitle', 'Remove downloads for {0}?', [title]);
  String storageHubRemoveDetail(int count) =>
      _plural('storageHub.removeDetail', count, const {
        'one': 'Remove {0} offline chapter? You can download it again from the source.',
        'other': 'Remove {0} offline chapters? You can download them again from the source.',
      });
  String get storageHubRescan => _text('storageHub.rescan', 'Rescan library');
  String get storageHubScanFailed =>
      _text('storageHub.scanFailed', 'Storage scan unavailable');
  String get storageHubScanHint => _text(
    'storageHub.scanHint',
    'Could not inspect offline chapters right now.',
  );
  String get storageHubSummary =>
      _text('storageHub.summary', 'Offline library summary');
  String get storageHubLinked => _text('storageHub.linked', 'Online-linked');
  String get storageHubReclaimable =>
      _text('storageHub.reclaimable', 'Read & cleanable');
  String storageHubProtected(int count) => _text(
    'storageHub.protected',
    'Local and unverified copies stay on this device, as do chapters awaiting repair ({0} protected).',
    [formatNumber(count)],
  );
  String get storageHubNoRead =>
      _text('storageHub.noRead', 'No read downloads to clean');
  String storageHubCleanRead(int count) =>
      _plural('storageHub.cleanRead', count, const {
        'one': 'Clean {0} read download',
        'other': 'Clean {0} read downloads',
      });
  String get storageHubBooksHere =>
      _text('storageHub.booksHere', 'Books on device');
  String storageHubOnlineRow(int done, int total) => _text(
    'storageHub.onlineRow',
    '{0}/{1} offline · Online source',
    [formatNumber(done), formatNumber(total)],
  );
  String storageHubLocalRow(int done, int total) => _text(
    'storageHub.localRow',
    '{0}/{1} offline · Local file',
    [formatNumber(done), formatNumber(total)],
  );
  String get storageHubBookActions =>
      _text('storageHub.bookActions', 'Book cleanup actions');
  String storageHubRemoveAll(int count) => _plural(
    'storageHub.removeAll',
    count,
    const {'one': 'Remove {0} download', 'other': 'Remove all {0} downloads'},
  );
  String get storageHubMaintenance =>
      _text('storageHub.maintenance', 'Cache & maintenance');
  String get storageHubClearImageCache =>
      _text('storageHub.clearImageCache', 'Clear cover & image cache');
  String storageHubImageCacheDetail(int count, int kilobytes) =>
      _text('storageHub.imageCacheDetail', '{0} · {1} KB in memory', [
        _plural('storageHub.cachedImages', count, const {
          'one': '{0} cached image',
          'other': '{0} cached images',
        }),
        formatNumber(kilobytes),
      ]);
  String get storageHubImageCacheCleared =>
      _text('storageHub.imageCacheCleared', 'Cover and image cache cleared.');
  String get storageHubResetReader =>
      _text('storageHub.resetReader', 'Reset reader settings');
  String get storageHubResetReaderHint => _text(
    'storageHub.resetReaderHint',
    'Restore default font size, margins, colors and reader controls',
  );
  String get storageHubResetReaderTitle =>
      _text('storageHub.resetReaderTitle', 'Reset reader settings?');
  String get storageHubResetReaderDetail => _text(
    'storageHub.resetReaderDetail',
    'Typography, margins, colors and reading controls will return to defaults. Your books, progress, theme and language will stay unchanged.',
  );
  String get storageHubReaderResetDone => _text(
    'storageHub.resetReaderDone',
    'Reader settings restored to defaults.',
  );
  String get storageHubResetThemes =>
      _text('storageHub.resetThemes', 'Reset custom themes');
  String get storageHubResetThemesHint => _text(
    'storageHub.resetThemesHint',
    'Remove all saved custom themes from this device',
  );
  String get storageHubResetThemesTitle =>
      _text('storageHub.resetThemesTitle', 'Reset custom themes?');
  String get storageHubResetThemesDetail => _text(
    'storageHub.resetThemesDetail',
    'All saved custom themes will be removed. Your active theme and library will stay unchanged.',
  );
  String get storageHubResetThemesDone =>
      _text('storageHub.resetThemesDone', 'Custom themes cleared.');
  String get storageHubResetLibrary =>
      _text('storageHub.resetLibrary', 'Reset library layout');
  String get storageHubResetLibraryHint => _text(
    'storageHub.resetLibraryHint',
    'Restore default shelf layout, columns, filters and sorting',
  );
  String get storageHubResetLibraryTitle =>
      _text('storageHub.resetLibraryTitle', 'Reset library layout?');
  String get storageHubResetLibraryDetail => _text(
    'storageHub.resetLibraryDetail',
    'Books, categories and reading progress are kept.',
  );
  String get storageHubResetLibraryDone =>
      _text('storageHub.resetLibraryDone', 'Library layout reset to defaults.');
  String get storageHubDiagnosticsHint => _text(
    'storageHub.diagnosticsHint',
    'Inspect database integrity, counts and source status',
  );
}
