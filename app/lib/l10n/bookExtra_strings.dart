part of 'app_strings.dart';

extension BookExtraStrings on AppStrings {
  String get bookWebsite =>
      _text('bookExtra.website', 'Open book website');
  String bookReadCount(int count, int total) => _text(
    'bookExtra.readCount',
    'Chapters read: {0} of {1}',
    [formatNumber(count), formatNumber(total)],
  );
  String bookTabCount(int count) =>
      _text('bookExtra.tabCount', '({0})', [formatNumber(count)]);
}
