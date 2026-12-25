part of 'app_strings.dart';

extension CategoryOrderStrings on AppStrings {
  String get categoryOrderEmpty =>
      _text('categoryOrder.empty', 'Show empty categories');
  String get categoryOrderHint => _text(
    'categoryOrder.hint',
    'Show categories with no books on the library shelf.',
  );
  String get categoryOrderMove =>
      _text('categoryOrder.move', 'Drag to reorder or tap to move');
  String get categoryOrderFailed => _text(
    'categoryOrder.failed',
    'Could not confirm the category order. Reload and try again.',
  );
}
