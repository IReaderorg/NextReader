part of 'app_strings.dart';

extension SourceHubStrings on AppStrings {
  String get sourceHubEnabled => _text('sourceHub.enabled', 'Source enabled');
  String get sourceHubInstalled => _text('sourceHub.installed', 'Installed');
  String get sourceHubNotInstalled =>
      _text('sourceHub.notInstalled', 'Not installed');
  String get sourceHubAvailable => _text('sourceHub.available', 'Available');
  String get sourceHubSearchInstalled =>
      _text('sourceHub.searchInstalled', 'Search installed sources');
  String get sourceHubSearchAvailable =>
      _text('sourceHub.searchAvailable', 'Search available sources');
  String get sourceHubSearch => _text('sourceHub.search', 'Search sources');
  String get sourceHubRefresh => _text('sourceHub.refresh', 'Refresh sources');
  String get sourceHubOptions =>
      _text('sourceHub.options', 'More source options');
  String get sourceHubAddFile =>
      _text('sourceHub.addFile', 'Add source / .wasm file');
  String get sourceHubLoadFailed =>
      _text('sourceHub.loadFailed', 'Could not load sources.');
  String get sourceHubRefreshFailed =>
      _text('sourceHub.refreshFailed', 'Could not refresh sources. Try again.');
  String get sourceHubChangeFailed =>
      _text('sourceHub.changeFailed', 'Could not change the source status.');
  String get sourceHubRemoveFailed => _text(
    'sourceHub.removeFailed',
    'Could not remove the source. Try again.',
  );
  String get sourceHubApproved =>
      _text('sourceHub.approved', 'Approved origins & SHA-256');
  String sourceHubApprovalDetails(String origins, String digest) =>
      _text('sourceHub.approvalDetails', '{0}\n{1}…', [origins, digest]);
  String get sourceHubSettingsHint =>
      _text('sourceHub.settingsHint', 'Configure per-source preferences');
  String get sourceHubCheck => _text('sourceHub.check', 'Check for updates');
  String get sourceHubRemove => _text('sourceHub.remove', 'Remove source');
  String get sourceHubRemoveHint =>
      _text('sourceHub.removeHint', 'Saved books stay in your library.');
  String sourceHubRemoveTitle(String name) =>
      _text('sourceHub.removeTitle', 'Remove {0}?', [name]);
  String get sourceHubRemoveDetail => _text(
    'sourceHub.removeDetail',
    'Your offline books will stay in your library.',
  );
  String get sourceHubPaused => _text('sourceHub.paused', 'Sources are paused');
  String get sourceHubDiscover =>
      _text('sourceHub.discover', 'Find your next book');
  String get sourceHubFirst =>
      _text('sourceHub.first', 'Add your first source');
  String get sourceHubPausedHint => _text(
    'sourceHub.pausedHint',
    'Enable a source in Sources to browse its books.',
  );
  String get sourceHubEmptyHint => _text(
    'sourceHub.emptyHint',
    'Add an external HTTPS repository or install a local .wasm source to browse online and save chapters offline.',
  );
  String get sourceHubAdult => _text('sourceHub.adult', '18+');
  String get sourceHubPin => _text('sourceHub.pin', 'Pin source');
  String get sourceHubUnpin => _text('sourceHub.unpin', 'Unpin source');
  String sourceHubEnable(String name) =>
      _text('sourceHub.enable', 'Enable {0}', [name]);
  String sourceHubDisable(String name) =>
      _text('sourceHub.disable', 'Disable {0}', [name]);
  String get sourceHubNoSearch => _text(
    'sourceHub.noSearch',
    'Install or enable a source that supports search.',
  );
  String get sourceHubSearchAll =>
      _text('sourceHub.searchAll', 'Search all sources');
  String sourceHubNoMatch(String query) =>
      _text('sourceHub.noMatch', 'No sources match “{0}”.', [query]);
  String get sourceHubLastUsed => _text('sourceHub.lastUsed', 'Last Used');
  String get sourceHubPinned => _text('sourceHub.pinned', 'Pinned');

  String get sourceCatalogLimit => _text(
    'sourceCatalog.limit',
    'The chapter list is too large to load completely. No chapters were saved.',
  );
  String get sourceCatalogInvalid => _text(
    'sourceCatalog.invalid',
    'The source returned an invalid book or chapter list.',
  );
  String get sourceCatalogVerification => _text(
    'sourceCatalog.verification',
    'Browser verification did not finish. Open this source in the desktop or mobile app and try again.',
  );
}
