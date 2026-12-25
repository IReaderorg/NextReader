part of 'app_strings.dart';

extension MigrationPickerStrings on AppStrings {
  String get migrationPickerSearch =>
      _text('migrationPicker.search', 'Search books in this source');
  String get migrationPickerPrevious =>
      _text('migrationPicker.previous', 'Previous page');
  String get migrationPickerLimit => _text(
    'migrationPicker.limit',
    'Shorten the search to 512 UTF-8 bytes or less.',
  );
  String migrationPickerCount(int count) => _text(
    'migrationPicker.count',
    'Linked books: {0}',
    [formatNumber(count)],
  );
}
