part of 'app_strings.dart';

extension ShelfGridStrings on AppStrings {
  String shelfGridAuto(String v0) =>
      _text('shelfGrid.auto', 'Auto ({0})', [v0]);
  String get shelfGridPortrait =>
      _text('shelfGrid.portrait', 'Portrait');
  String get shelfGridLandscape =>
      _text('shelfGrid.landscape', 'Landscape');
  String shelfGridColumns(String v0, String v1) =>
      _text('shelfGrid.columns', '{0} columns in {1}', [v0, v1]);
}
