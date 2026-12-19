part of 'app_strings.dart';

extension CommonStrings on AppStrings {
  String get copied => _text('common.copied', 'Copied');
  String get copyFailed =>
      _text('common.copyFailed', 'Could not copy this text.');
}
