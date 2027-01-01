part of 'app_strings.dart';

extension TranslationModelsStrings on AppStrings {
  String get modelsRefresh =>
      _text('translationModels.refresh', 'Refresh models');
  String get modelsSearch => _text('translationModels.search', 'Search models');
  String get modelsAddress => _text(
    'translationModels.address',
    'Enter the server URL without credentials, query parameters or a fragment.',
  );
  String get modelsNative => _text(
    'translationModels.native',
    'Refresh these models in the native app. You can still enter a model ID manually.',
  );
  String get modelsKey => _text('translationModels.key', 'API key (required)');
  String get modelsPrivate => _text(
    'translationModels.private',
    'Request the model list from this server? Any key you enter is sent to this server for this request only. The app does not save it or send your book or prompt.',
  );
  String get modelsPublic => _text(
    'translationModels.public',
    'Request the model list from this server? Your book, prompt and API key stay on this device.',
  );
  String get modelsFailed => _text(
    'translationModels.failed',
    'Could not refresh models. You can still enter a model ID manually.',
  );
  String get modelsTestConnection =>
      _text('translationModels.testConnection', 'Test connection');
  String get modelsTest => _text('translationModels.test', 'Test');
  String get modelsTestPrivate => _text(
    'translationModels.testPrivate',
    'Send a minimal ping to test this server? Any key you enter is sent for this test only. Your book and prompt stay on this device.',
  );
  String get modelsTestPublic => _text(
    'translationModels.testPublic',
    'Send a minimal ping to test this server? Your book, prompt and API key stay on this device.',
  );
  String modelsTestOk(int status, int ms) => _text(
    'translationModels.testOk',
    'Connected (HTTP {0}, {1} ms).',
    ['$status', '$ms'],
  );
  String modelsTestAuth(int status) => _text(
    'translationModels.testAuth',
    'Authentication failed (HTTP {0}). Check your API key and permissions.',
    ['$status'],
  );
  String get modelsTestNotFound => _text(
    'translationModels.testNotFound',
    'Endpoint not found (HTTP 404). Check the server URL and base path (for example /v1 or /api/v1).',
  );
  String get modelsTestRateLimit => _text(
    'translationModels.testRateLimit',
    'Rate limited (HTTP 429). Wait a moment or check your provider quota.',
  );
  String modelsTestRejected(int status) => _text(
    'translationModels.testRejected',
    'Server rejected the request (HTTP {0}). Check the server URL and provider type.',
    ['$status'],
  );
  String modelsTestHttpError(int status) => _text(
    'translationModels.testHttpError',
    'Server returned HTTP {0}. Check the server status or try again later.',
    ['$status'],
  );
  String get modelsTestTimeout => _text(
    'translationModels.testTimeout',
    'Connection timed out. Check your network, VPN, or server address.',
  );
  String get modelsTestFailed => _text(
    'translationModels.testFailed',
    'Could not reach the server. Check the URL and your internet connection.',
  );
}
