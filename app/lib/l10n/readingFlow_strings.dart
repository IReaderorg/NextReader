part of 'app_strings.dart';

extension ReadingFlowStrings on AppStrings {
  String get readingFlowFitWidth =>
      _text('readingFlow.fitWidth', 'Fit to width');
  String get readingFlowSinglePage =>
      _text('readingFlow.singlePage', 'Single page');
  String get readingFlowCancelPreview =>
      _text('readingFlow.cancelPreview', 'Stop preview');
  String get readingFlowActiveFont =>
      _text('readingFlow.activeFont', 'Current font');
  String readingFlowOfflineStyles(int saved, int total) => _text(
    'readingFlow.offlineStyles',
    'Downloaded styles · {0}/{1}',
    [formatNumber(saved), formatNumber(total)],
  );
}
