part of 'wasm_backend_native.dart';

mixin _AttachmentOperations implements SourceAttachments {
  Future<String> _dir();
  Never _fail(SourceOperation operation, Object error, StackTrace stack);

  static final _session = Random.secure().nextInt(0x7fffffff);
  static int _sequence = 0;
  static const _cancelled = SourceFailure(SourceIssue.cancelled);
  static const _formats = {'txt', 'vtt', 'json'};

  AttachmentRequest<T> _attachment<T>(
    Source source,
    SourceOperation operation,
    Future<T> Function(
      String dir, wire.WasmSourceSelection selection, String id, void Function() current,
    ) load,
  ) {
    final id = 'file.$_session.${++_sequence}';
    final selection = wasmSelection(source);
    var stopped = false;
    String? pending;
    void current() {
      if (stopped) throw _cancelled;
    }

    Future<T> run() async {
      try {
        final directory = await _dir();
        current();
        pending = directory;
        final result = await load(directory, selection, id, current);
        current();
        return result;
      } on SourceFailure {
        rethrow;
      } catch (error, stack) {
        current();
        if (operation == SourceOperation.read && error.toString() == 'source.limit') {
          throw SourceFailure(SourceIssue.fileLimit, operation: operation, cause: error);
        }
        _fail(operation, error, stack);
      } finally {
        pending = null;
      }
    }

    Future<void> cancel() async {
      if (stopped) return;
      stopped = true;
      final dir = pending;
      if (dir == null) return;
      try {
        await api.wasmAttachmentCancel(dir: dir, selection: selection, operationId: id);
      } catch (_) {
        // The request deadline still applies. Never present a late result.
      }
    }

    return (result: run(), cancel: cancel);
  }

  @override
  AttachmentRequest<SourceAttachmentCatalog> attachmentCatalog(
    Source source,
    Uri book, {
    required bool Function() active,
  }) => _attachment(source, SourceOperation.catalog, (dir, selection, id, current) async {
    if (!active()) throw _cancelled;
    final page = await api.wasmAttachmentCatalog(
      dir: dir, selection: selection, bookUrl: book.toString(), operationId: id,
    );
    current();
    if (!active()) throw _cancelled;
    return (
      truncated: page.truncated,
      items: List<SourceAttachment>.unmodifiable([
        for (final item in page.items)
          if (_formats.contains(item.extension))
            (
              id: item.id,
              kind: item.kind,
              title: item.title,
              extension: item.extension,
              size: item.size,
              language: item.language,
              extractor: item.extractor,
              origins: List<String>.unmodifiable(item.origins),
            ),
      ]),
    );
  });

  @override
  AttachmentRequest<bool> exportAttachment(
    Source source,
    Uri book,
    SourceAttachment item, {
    required Future<bool> Function() approved,
  }) => _attachment(source, SourceOperation.read, (dir, selection, id, current) async {
    if (!_formats.contains(item.extension)) {
      throw const SourceFailure(SourceIssue.content);
    }
    if (!await approved()) throw _cancelled;
    current();
    final bytes = await api.wasmAttachmentFetch(
      dir: dir,
      selection: selection,
      bookUrl: book.toString(),
      id: item.id,
      approvedOrigins: item.origins,
      operationId: id,
      consent: true,
    );
    current();
    if (bytes.isEmpty || bytes.length > 2 * 1024 * 1024) {
      throw const SourceFailure(SourceIssue.fileLimit);
    }
    if (!await approved()) throw _cancelled;
    current();
    try {
      return await const DocumentSaver().pluginResult(item.filename, bytes);
    } catch (error) {
      throw SourceFailure(SourceIssue.unavailable, operation: SourceOperation.read, cause: error);
    }
  });
}
