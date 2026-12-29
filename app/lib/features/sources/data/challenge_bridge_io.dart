import '../../../bridge/wire.dart' show WasmSourceSelection;
import '../domain/wasm_backend.dart' show SiteLabels;
import '../domain/webview_handoff.dart';
import '../webview_challenge.dart';

/// Native platforms present the in-app WebView verification screen.
WebViewChallengeBridge createChallengeBridge() =>
    const NativeWebViewChallengeBridge();

Future<T> serverSourceRead<T>(
  WasmSourceSelection selection,
  Future<T> Function() read,
  bool Function() cancelled,
) => read();

Future<String> visitServerSite(
  WasmSourceSelection selection,
  Uri site, {
  required bool recoverSession,
  required SiteLabels labels,
  required bool Function() current,
  required Stream<void> changes,
}) async => throw UnsupportedError('source.webviewUnavailable');
