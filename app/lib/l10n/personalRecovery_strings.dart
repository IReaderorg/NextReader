part of 'app_strings.dart';

extension PersonalRecoveryStrings on AppStrings {
  String get personalRecoveryTitle =>
      _text('personalRecovery.title', 'Recover missing books');
  String get personalRecoveryHint => _text(
    'personalRecovery.hint',
    'Preview missing IReader books before adding them to this library.',
  );
  String get personalRecoveryEnable => _text(
    'personalRecovery.enable',
    'Select library books in Sync Content to use recovery.',
  );
  String personalRecoveryFetch(String destination) => _text(
    'personalRecovery.fetch',
    'Fetch a preview from {0} using the selected fields below?',
    [destination],
  );
  String get personalRecoveryScope => _text(
    'personalRecovery.scope',
    'Recovery only adds missing IReader favorites with supported public links. It leaves existing books unchanged, uploads nothing and never installs or activates sources.',
  );
  String get personalRecoveryPendingHint => _text(
    'personalRecovery.pendingHint',
    'Books without chapters go to pending migration.',
  );
  String get personalRecoveryPreview =>
      _text('personalRecovery.preview', 'Preview recovery');
  String personalRecoveryCounts(
    int added,
    int pending,
    int duplicates,
    int unavailable,
  ) => _text(
    'personalRecovery.counts',
    'New books: {0}\nPending migration: {1}\nAlready in library: {2}\nChapters missing text: {3}',
    [
      formatNumber(added),
      formatNumber(pending),
      formatNumber(duplicates),
      formatNumber(unavailable),
    ],
  );
  String get personalRecoverySample =>
      _text('personalRecovery.sample', 'Sample titles');
  String get personalRecoveryEmpty =>
      _text('personalRecovery.empty', 'No missing books to recover.');
  String get personalRecoveryApply =>
      _text('personalRecovery.apply', 'Add missing books');
  String personalRecoveryDone(int added, int pending) => _text(
    'personalRecovery.done',
    'Books added: {0}. Pending migration: {1}.',
    [formatNumber(added), formatNumber(pending)],
  );
}
