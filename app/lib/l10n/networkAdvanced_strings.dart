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
  String get networkAgentSource =>
      _text('networkAdvanced.agentSource', 'Source user agent');
  String get networkAgentGlobal =>
      _text('networkAdvanced.agentGlobal', 'Global user agent');
  String get networkAgentHint => _text(
    'networkAdvanced.agentHint',
    'Override the User-Agent header sent to sites (leave blank to inherit default).',
  );
  String get networkAgentReset =>
      _text('networkAdvanced.agentReset', 'Reset to default');
  String get networkAgentDefault =>
      _text('networkAdvanced.agentDefault', 'Default');
  String get networkAgentInherited =>
      _text('networkAdvanced.agentInherited', 'Using global user agent');
  String get networkAgentInvalid => _text(
    'networkAdvanced.agentInvalid',
    'Enter a single-line User-Agent up to 512 characters.',
  );
  String get networkAgentSaved =>
      _text('networkAdvanced.agentSaved', 'User agent updated');
  String get networkRequestPace =>
      _text('networkAdvanced.requestPace', 'Request pace (Slow mode)');
  String get networkRequestPaceHint => _text(
    'networkAdvanced.requestPaceHint',
    'Add a pause between requests to this source to prevent rate limits on strict sites.',
  );
  String get networkRequestPaceOff =>
      _text('networkAdvanced.requestPaceOff', 'Normal (no delay)');
  String get networkRequestPaceGentle =>
      _text('networkAdvanced.requestPaceGentle', 'Gentle (0.5 s delay)');
  String get networkRequestPaceSlow =>
      _text('networkAdvanced.requestPaceSlow', 'Slow (1.5 s delay)');
  String get networkRequestPaceVerySlow =>
      _text('networkAdvanced.requestPaceVerySlow', 'Very slow (3 s delay)');
  String get networkRequestPaceSaved =>
      _text('networkAdvanced.requestPaceSaved', 'Request pace updated');
  String get networkBookCache =>
      _text('networkAdvanced.bookCache', 'Cached books');
  String networkBookCacheCount(String count, String size) => _text(
    'networkAdvanced.bookCacheCount',
    '{0} cached books · {1}',
    [count, size],
  );
  String get networkBookCacheEmpty =>
      _text('networkAdvanced.bookCacheEmpty', 'No cached books');
  String get networkBookCacheCleared =>
      _text('networkAdvanced.bookCacheCleared', 'Cached books cleared');
  String get networkCoverCache =>
      _text('networkAdvanced.coverCache', 'Cached covers');
  String networkCoverCacheCount(String count, String size) => _text(
    'networkAdvanced.coverCacheCount',
    '{0} cached covers · {1}',
    [count, size],
  );
  String get networkCoverCacheEmpty =>
      _text('networkAdvanced.coverCacheEmpty', 'No cached covers');
  String get networkCoverCacheCleared =>
      _text('networkAdvanced.coverCacheCleared', 'Cached covers cleared');
  String get networkUpdateCache =>
      _text('networkAdvanced.updateCache', 'Cached app updates');
  String networkUpdateCacheCount(String count, String size) => _text(
    'networkAdvanced.updateCacheCount',
    '{0} cached update packages · {1}',
    [count, size],
  );
  String get networkUpdateCacheEmpty =>
      _text('networkAdvanced.updateCacheEmpty', 'No cached app updates');
  String get networkUpdateCacheCleared =>
      _text('networkAdvanced.updateCacheCleared', 'Cached app updates cleared');
}
