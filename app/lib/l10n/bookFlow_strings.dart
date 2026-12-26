part of 'app_strings.dart';

extension BookFlowStrings on AppStrings {
  String get bookFlowRepairWarning => _text(
    'bookFlow.repairWarning',
    'Re-downloading contacts the source and replaces the selected offline copies when the downloads succeed. Missing chapters are not included.',
  );

  String get bookFlowDownloadHint => _text(
    'bookFlow.downloadHint',
    'Only linked chapters that aren’t already saved on this device will download. Existing copies stay unchanged.',
  );

  String bookFlowEligible(int count, int total) => _text(
    'bookFlow.eligible',
    'Eligible for download: {0} of {1}',
    [formatNumber(count), formatNumber(total)],
  );
}
