import '../../../bridge/api_client.dart' as api;
import '../../../bridge/engine.dart';
import '../../../bridge/platform_paths.dart';
import '../../../bridge/wire.dart' show WasmBookPageSnapshot;
import '../domain/book_page_actions.dart';
import '../domain/public_book_page.dart';
import '../domain/source.dart';
import 'source_errors.dart';

/// The native and HTTP clients both use opaque session and page handles.
/// No caller supplies a replacement URL, HTML, credentials or a parsed result.
final class EngineBookPage implements PublicBookPagePort {
  EngineBookPage({required this.plain});
  final bool plain;
  final _database = EngineDatabase();

  Future<T> _run<T>(Future<T> Function(String db, String dir) call) async {
    try {
      return await call(await _database.path, await wasmSourcesDirectory());
    } catch (error, stack) {
      Error.throwWithStackTrace(
        sourceAdapterFailure(SourceOperation.catalog, error),
        stack,
      );
    }
  }

  static const _actions = {
    BookPageAction.details: 'book_details',
    BookPageAction.chapters: 'chapters',
  };

  @override
  Future<PublicBookPage> open(BookPageTarget target) => _run((db, dir) async {
    final result = await api.wasmBookPageOpen(
      db: db,
      dir: dir,
      bookId: target.bookId,
      revision: target.revision,
      sourceId: target.sourceId,
      bookUrl: target.bookUrl.toString(),
      plain: plain,
    );
    return project(result);
  });

  static PublicBookPage project(WasmBookPageSnapshot result) => (
    sessionId: result.sessionId,
    pageId: result.pageId,
    origin: result.origin,
    actions: {
      for (final entry in _actions.entries)
        if (result.actions.contains(entry.value)) entry.key,
    },
    display: result.display,
    paragraphs: result.paragraphs,
  );

  @override
  Future<BookPageReview> prepare(
    String sessionId,
    String pageId,
    BookPageAction action,
  ) => _run((db, dir) async {
    final result = await api.wasmBookPagePrepare(
      db: db,
      dir: dir,
      sessionId: sessionId,
      pageId: pageId,
      action: _actions[action]!,
    );
    return (
      receipt: result.receipt,
      title: result.title,
      author: result.author,
      publicationStatus: result.publicationStatus,
      chapterCount: result.chapterCount,
    );
  });

  @override
  Future<void> apply(
    String sessionId,
    String pageId,
    BookPageAction action,
    String receipt,
  ) => _run(
    (db, dir) => api.wasmBookPageApply(
      db: db,
      dir: dir,
      sessionId: sessionId,
      pageId: pageId,
      action: _actions[action]!,
      receipt: receipt,
    ),
  );

  @override
  Future<void> discard(String sessionId, String receipt) => _run(
    (db, dir) => api.wasmBookPageDiscard(
      db: db,
      dir: dir,
      sessionId: sessionId,
      receipt: receipt,
    ),
  );

  @override
  Future<void> close(String sessionId) => _run(
    (db, dir) => api.wasmBookPageClose(db: db, dir: dir, sessionId: sessionId),
  );
}
