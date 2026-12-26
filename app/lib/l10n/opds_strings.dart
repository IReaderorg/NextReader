part of 'app_strings.dart';

extension OpdsStrings on AppStrings {
  String get opdsCatalog => _text('opds.catalog', 'OPDS catalog');
  String get opdsAddress => _text('opds.address', 'Catalog URL');
  String get opdsHint => _text(
    'opds.hint',
    'Use a public HTTPS catalog that does not require sign-in.',
  );
  String get opdsFailed => _text(
    'opds.failed',
    'Could not open this catalog. Check the address and try again.',
  );
  String get opdsEmpty =>
      _text('opds.empty', 'No supported books or catalogs on this page.');
  String opdsConfirm(String format) => _text(
    'opds.confirm',
    'Download and import this {0} book from the following host?',
    [format],
  );
  String get opdsImportFailed => _text(
    'opds.importFailed',
    'Could not import this book. Try again or choose another format.',
  );
  String get opdsImporting => _text(
    'opds.importing',
    'Downloading and importing book…',
  );
  String get opdsStopping => _text(
    'opds.stopping',
    'Cancelling… A save already in progress will finish.',
  );
  String get opdsCancelFailed => _text(
    'opds.cancelFailed',
    'Could not confirm cancellation. Waiting for the import result.',
  );
}
