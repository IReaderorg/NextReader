import '../../../bridge/api_client_io.dart' as api;
import '../../../bridge/engine.dart';
import '../../../bridge/wire.dart'
    show WasmSourceSelection, WasmBookPageSnapshot;
import '../domain/book_page_actions.dart';
import '../domain/wasm_backend.dart' show SiteLabels;
import '../domain/webview_handoff.dart';
import '../webview_challenge.dart';

/// Native platforms present the in-app WebView verification screen.
WebViewChallengeBridge createChallengeBridge() =>
    const NativeWebViewChallengeBridge();

Future<T> serverSourceRead<T>(
  WasmSourceSelection selection,
  Future<T> Function() read,
  bool Function() cancelled, {
  SiteLabels? labels,
}) => read();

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
  if (recoverSession || directory == null || (book == null && page == null)) {
    throw UnsupportedError('source.webviewUnavailable');
  }
  final db = await EngineDatabase().path;
  if (!current()) return 'closed';
  if (chapterIndex != null &&
      book != null &&
      fetchLabel != null &&
      open != null &&
      chapterReceived != null) {
    final receipt = await api.wasmChapterPageBeginCapture(
      db: db,
      dir: directory,
      selection: selection,
      chapterUrl: site.toString(),
      bookId: book.bookId,
      revision: book.revision,
      chapterIndex: chapterIndex,
    );
    if (receipt == null) return current() ? 'native' : 'closed';
    var consumed = false;
    try {
      if (!current()) return 'closed';
      final reply = await open();
      if (!current() || reply == null) return 'closed';
      if (reply.cookies.isNotEmpty ||
          reply.finalUrl != site.toString() ||
          reply.html.isEmpty ||
          reply.html.length > 1024 * 1024) {
        throw const FormatException();
      }
      consumed = true;
      final text = await api.wasmChapterPageFinishCapture(
        db: db,
        dir: directory,
        receipt: receipt,
        finalUrl: reply.finalUrl,
        html: reply.html,
      );
      if (!current()) return 'closed';
      if (text == null || text.isEmpty) throw const FormatException();
      chapterReceived(text);
      return 'chapterFetched';
    } finally {
      if (!consumed) {
        await api.wasmChapterPageFinishCapture(
          db: db,
          dir: directory,
          receipt: receipt,
          finalUrl: site.toString(),
          html: null,
        );
      }
    }
  }
  if (fetchLabel == null ||
      book == null ||
      open == null ||
      received == null ||
      chapterIndex != null) {
    await api.wasmSourcePublicSite(
      db: db,
      dir: directory,
      selection: selection,
      pageUrl: site.toString(),
      bookId: book?.bookId,
      revision: book?.revision,
      chapterIndex: chapterIndex,
    );
    return current() ? 'native' : 'closed';
  }
  final ticket = await api.wasmBookPageBeginCapture(
    db: db,
    dir: directory,
    selection: selection,
    bookId: book.bookId,
    revision: book.revision,
    bookUrl: book.bookUrl.toString(),
  );
  if (ticket == null) return current() ? 'native' : 'closed';
  var accepted = false;
  try {
    if (!current()) return 'closed';
    final reply = await open();
    if (reply == null || !current()) return 'closed';
    if (reply.cookies.isNotEmpty ||
        reply.finalUrl != site.toString() ||
        reply.html.isEmpty ||
        reply.html.length > 1024 * 1024) {
      throw const FormatException();
    }
    final result = await api.wasmBookPageFinishCapture(
      db: db,
      dir: directory,
      sessionId: ticket.sessionId,
      pageId: ticket.pageId,
      finalUrl: reply.finalUrl,
      html: reply.html,
    );
    if (!current()) return 'closed';
    received(result);
    accepted = true;
    return 'continued';
  } finally {
    if (!accepted) {
      await api.wasmBookPageClose(
        db: db,
        dir: directory,
        sessionId: ticket.sessionId,
      );
    }
  }
}
