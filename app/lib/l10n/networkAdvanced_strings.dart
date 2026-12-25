part of 'app_strings.dart';

extension NetworkAdvancedStrings on AppStrings {
  String get networkAdvanced =>
      _text('networkAdvanced.advanced', 'Advanced network');
  String get networkAdvancedHint => _text(
    'networkAdvanced.advancedHint',
    'Host user agent, source cookies and cached responses',
  );
  String get networkAgent => _text('networkAdvanced.agent', 'Host user agent');
  String get networkClear =>
      _text('networkAdvanced.clear', 'Clear source session');
  String get networkClearHint => _text(
    'networkAdvanced.clearHint',
    'Remove cookies, cached HTTP and WebView responses, and temporary website permissions for this source? You may need to sign in again. Your books, settings and installation permissions stay unchanged.',
  );
  String get networkBrowser => _text(
    'networkAdvanced.browser',
    'External browsers keep their own cookies. Clearing a source session leaves those cookies in place.',
  );
  String get networkFailed => _text(
    'networkAdvanced.failed',
    'Network settings unavailable. Try again.',
  );
  String get networkCleared =>
      _text('networkAdvanced.cleared', 'Source session cleared');
}
