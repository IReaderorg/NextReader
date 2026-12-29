part of 'app_strings.dart';

extension SourceInstallStrings on AppStrings {
  String get sourceInstallTitle =>
      _text('sourceInstall.title', 'Add external source');
  String get sourceInstallIntro => _text(
    'sourceInstall.intro',
    'Omnira has no built-in sources. Enter the HTTPS address of a repository index (index.json) or choose a compiled Rust .wasm file.',
  );
  String get sourceInstallUrl =>
      _text('sourceInstall.url', 'Repository HTTPS URL (index.json)');
  String get sourceInstallExample =>
      _text('sourceInstall.example', 'https://example.org/sources/index.json');
  String get sourceInstallReview =>
      _text('sourceInstall.review', 'Review repository');
  String get sourceInstallLocal =>
      _text('sourceInstall.local', 'Install local .wasm');
  String get sourceInstallOrigins =>
      _text('sourceInstall.origins', 'Approved HTTPS origins (one per line)');
  String get sourceInstallApproveLocal =>
      _text('sourceInstall.approveLocal', 'Approve & install .wasm');
  String sourceInstallAvailable(int count) => _text(
    'sourceInstall.available',
    'Available sources ({0})',
    [formatNumber(count)],
  );
  String sourceInstallNamedCount(String name, int count) => _text(
    'sourceInstall.namedCount',
    '{0} ({1})',
    [name, formatNumber(count)],
  );
  String sourceInstallPartial(String name) => _text(
    'sourceInstall.partial',
    'Some sources in {0} could not be refreshed. Try again to update the list.',
    [name],
  );
  String sourceInstallHidden(int count) =>
      _plural('sourceInstall.hidden', count, const {
        'one': '{0} 18+ source is hidden in Security & privacy.',
        'other': '{0} 18+ sources are hidden in Security & privacy.',
      });
  String sourceInstallSummary(String identity, String language, int version) =>
      _text('sourceInstall.summary', '{0} · {1} · v{2}', [
        identity,
        language,
        version,
      ]);
  String sourceInstallAdultSummary(
    String identity,
    String language,
    int version,
  ) => _text('sourceInstall.adultSummary', '{0} · {1} · v{2} · 18+', [
    identity,
    language,
    version,
  ]);
  String sourceInstallConfirm(String name) =>
      _text('sourceInstall.confirm', 'Install {0}?', [name]);
  String sourceInstallAbi(String name, int requiredAbi, int supportedAbi) =>
      _text(
        'sourceInstall.abi',
        '{0} requires ABI {1}. This app supports ABI {2}.',
        [name, requiredAbi, supportedAbi],
      );
  String get sourceInstallAddress => _text(
    'sourceInstall.address',
    'Enter a public HTTPS repository URL without credentials.',
  );
  String get sourceInstallRepositoryFailed => _text(
    'sourceInstall.repositoryFailed',
    'Could not load the repository. Check the index URL and try again.',
  );
  String get sourceInstallInspectFailed => _text(
    'sourceInstall.inspectFailed',
    'Could not open this .wasm file. Choose a compiled source compatible with Omnira.',
  );
  String get sourceInstallNeedsOrigins => _text(
    'sourceInstall.needsOrigins',
    'Enter at least one HTTPS origin to approve.',
  );
  String get sourceInstallMismatch => _text(
    'sourceInstall.mismatch',
    'The package does not match the repository listing. Refresh the repository and review the source again.',
  );
  String get sourceInstallFailed => _text(
    'sourceInstall.failed',
    'Could not install this source. Refresh the repository and try again.',
  );
  String get sourceInstallLocalFailed => _text(
    'sourceInstall.localFailed',
    'Could not install this .wasm file. Check the file and approved HTTPS origins.',
  );
  String get sourceInstallReloadFailed => _text(
    'sourceInstall.reloadFailed',
    'Could not reload installed sources. Reopen Sources to check the result.',
  );
  String get sourceInstallLocked => _text(
    'sourceInstall.locked',
    'This source is hidden in Security & privacy.',
  );
  String get sourceInstallAdd => _text('sourceInstall.add', 'Add source');
  String get sourceInstallRepositories =>
      _text('sourceInstall.repositories', 'Repositories');
  String sourceInstallRepositoryCount(int count) => _text(
    'sourceInstall.repositoryCount',
    'Repositories ({0})',
    [formatNumber(count)],
  );
  String get sourceInstallRefresh =>
      _text('sourceInstall.refresh', 'Refresh repositories');
  String get sourceInstallEmpty =>
      _text('sourceInstall.empty', 'No repositories added yet');
  String get sourceInstallEmptyHelp => _text(
    'sourceInstall.emptyHelp',
    'Add an external HTTPS repository to browse sources here. You can also install a local .wasm file.',
  );
  String get sourceInstallUpdates =>
      _text('sourceInstall.updates', 'Updates available');
  String sourceInstallUpdateAll(int count) => _text(
    'sourceInstall.updateAll',
    'Update all ({0})',
    [formatNumber(count)],
  );
  String sourceInstallConfirmUpdates(int count) => _plural(
    'sourceInstall.confirmUpdates',
    count,
    const {'one': 'Update {0} source?', 'other': 'Update {0} sources?'},
  );
  String get sourceInstallApproveUpdates =>
      _text('sourceInstall.approveUpdates', 'Approve & update all');
  String sourceInstallUpdated(int done, int total) => _text(
    'sourceInstall.updated',
    'Updated {0} of {1} sources.',
    [formatNumber(done), formatNumber(total)],
  );
  String sourceInstallSuccess(String name) =>
      _text('sourceInstall.success', '{0} installed', [name]);
  String get sourceInstallNoSources => _text(
    'sourceInstall.noSources',
    'No sources found in your enabled repositories.',
  );
  String sourceInstallNoMatches(String query) => _text(
    'sourceInstall.noMatches',
    'No available sources match “{0}”.',
    [query],
  );
  String sourceInstallWarning(String name) => _text(
    'sourceInstall.warning',
    'Could not refresh {0}. Check the repository and try again.',
    [name],
  );
  String get sourceInstallDirectoryFailed => _text(
    'sourceInstall.directoryFailed',
    'Could not load your repositories. Try refreshing the list.',
  );
  String sourceInstallVersion(int version) =>
      _text('sourceInstall.version', 'v{0}', [version]);
  String get sourceInstallWasm => _text('sourceInstall.wasm', 'WASM');

  String sourceInstallLanguage(String code) => switch (code.toLowerCase()) {
    'en' => _text('sourceInstall.languageEn', 'English'),
    'fa' => _text('sourceInstall.languageFa', 'Persian'),
    'ja' => _text('sourceInstall.languageJa', 'Japanese'),
    'zh' || 'zh-cn' || 'zh-tw' => _text('sourceInstall.languageZh', 'Chinese'),
    'ko' => _text('sourceInstall.languageKo', 'Korean'),
    'es' => _text('sourceInstall.languageEs', 'Spanish'),
    'fr' => _text('sourceInstall.languageFr', 'French'),
    'de' => _text('sourceInstall.languageDe', 'German'),
    'ru' => _text('sourceInstall.languageRu', 'Russian'),
    'pt' || 'pt-br' => _text('sourceInstall.languagePt', 'Portuguese'),
    'ar' => _text('sourceInstall.languageAr', 'Arabic'),
    'tr' => _text('sourceInstall.languageTr', 'Turkish'),
    'id' => _text('sourceInstall.languageId', 'Indonesian'),
    'vi' => _text('sourceInstall.languageVi', 'Vietnamese'),
    'all' || 'multi' => _text('sourceInstall.languageAll', 'Multi-language'),
    _ => code.toUpperCase(),
  };
  String get sourceInstallVariant =>
      _text('sourceInstall.variant', 'Choose a source to install');
}
