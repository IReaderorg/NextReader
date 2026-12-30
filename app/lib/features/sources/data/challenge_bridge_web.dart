import 'dart:async';
import 'dart:math' show Random;

import '../../../bridge/http/http_api.dart'
    show httpApiClient, scopedSourceRead;
import '../../../bridge/wire_web.dart'
    show WasmSourceSelection, WasmBookPageSnapshot;
import '../domain/book_page_actions.dart';
import '../domain/wasm_backend.dart' show SiteLabels;
import '../domain/webview_handoff.dart';

/// The server may complete verification before returning. A browser client
/// has no native WebView for an unresolved handoff.
WebViewChallengeBridge createChallengeBridge() =>
    const UnsupportedWebViewChallengeBridge();

String _visitKey() {
  final random = Random.secure();
  return List.generate(
    4,
    (_) => random.nextInt(0x7fffffff).toRadixString(16).padLeft(8, '0'),
  ).join();
}

Future<T> serverSourceRead<T>(
  WasmSourceSelection selection,
  Future<T> Function() read,
  bool Function() cancelled, {
  SiteLabels? labels,
}) async {
  final key = _visitKey();
  final client = httpApiClient;
  final watch = Timer.periodic(const Duration(milliseconds: 350), (
    timer,
  ) async {
    if (!cancelled()) return;
    timer.cancel();
    try {
      await client.call('wasm_close_source_site', {'visit': key});
    } catch (_) {
      // A lost connection must never repeat the source operation.
    }
  });
  try {
    return await scopedSourceRead(
      key,
      selection,
      read,
      labels: labels == null
          ? null
          : {..._strings(labels), 'fetch': labels.fetch},
    );
  } finally {
    watch.cancel();
  }
}

Map<String, String> _strings(SiteLabels labels) => {
  'back': labels.back,
  'reload': labels.reload,
  'close': labels.close,
  'confirm': labels.confirm,
  'consent': labels.consent,
};

/// Only a local desktop host can present a WebView2 surface. No browser
/// cookies, sign-in URL, rendered page or form fields cross this RPC.
Future<String> visitServerSite(
  WasmSourceSelection selection,
  Uri site, {
  required bool recoverSession,
  BookPageTarget? book,
  String? directory,
  Uri? page,
  int? chapterIndex,
  String? fetchLabel,
  Future<WebViewChallengeSolution?> Function()? open,
  void Function(WasmBookPageSnapshot)? received,
  void Function(String text)? chapterReceived,
  required SiteLabels labels,
  required bool Function() current,
  required Stream<void> changes,
}) async {
  if (!current()) return 'closed';
  final visit = _visitKey();
  final client = httpApiClient;
  var revoked = false;
  Future<void> cancel() async {
    if (revoked || current()) return;
    revoked = true;
    try {
      await client.call('wasm_close_source_site', {'visit': visit});
    } catch (_) {
      // A disconnected window also has a bounded server deadline.
    }
  }

  final watch = changes.listen((_) => unawaited(cancel()));
  try {
    final reply = await client.call('wasm_open_source_site', {
      'selection': selection.toJson(),
      'origin': site.origin,
      'recoverSession': recoverSession,
      'visit': visit,
      'labels': _strings(labels),
      'page': ?page?.toString(),
      'chapterIndex': ?chapterIndex,
      if (chapterIndex == null) 'fetchLabel': ?fetchLabel,
      if (chapterIndex != null) 'chapterFetchLabel': ?fetchLabel,
      if (book != null)
        'book': {
          'bookId': book.bookId,
          'revision': book.revision,
          'bookUrl': book.bookUrl.toString(),
        },
    });
    if (reply is Map && received != null && fetchLabel != null) {
      final result = WasmBookPageSnapshot.fromJson(
        reply.cast<String, dynamic>(),
      );
      if (revoked || !current()) {
        await client.call('wasm_book_page_close', {
          'sessionId': result.sessionId,
        });
        return 'closed';
      }
      received(result);
      return 'continued';
    }
    if (revoked || !current()) return 'closed';
    if (chapterIndex != null &&
        fetchLabel != null &&
        chapterReceived != null &&
        reply is Map &&
        reply.length == 1 &&
        reply['chapterText'] is String) {
      final text = reply['chapterText'] as String;
      if (text.isEmpty) throw const FormatException();
      chapterReceived(text);
      return 'chapterFetched';
    }
    if (reply == 'signedIn' && recoverSession) return 'signedIn';
    if (reply == 'continued' || reply == 'closed') return reply as String;
    throw const FormatException();
  } finally {
    await watch.cancel();
  }
}
