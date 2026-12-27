part of 'wasm_backend_native.dart';

mixin _AttachmentOperations on _SourceRequests implements SourceAttachments {
  static const _cancelled = SourceFailure(SourceIssue.cancelled);
  static const _formats = {'txt', 'vtt', 'json'};

  AttachmentRequest<T> _attachment<T>(
    Source source,
    SourceOperation operation,
    _SourceLoad<T> load,
  ) => _request(
    source,
    operation,
    load,
    stop: api.wasmAttachmentCancel,
    limit: operation == SourceOperation.read ? SourceIssue.fileLimit : null,
  );

  @override
  AttachmentRequest<SourceAttachmentCatalog> attachmentCatalog(
    Source source,
    Uri book, {
    required bool Function() active,
  }) => _attachment(source, SourceOperation.catalog, (
    dir,
    selection,
    id,
    current,
  ) async {
    if (!active()) throw _cancelled;
    if (!source.mayHaveContent) {
      return (items: const <SourceAttachment>[], truncated: false);
    }
    final page = await api.wasmAttachmentCatalog(
      dir: dir,
      selection: selection,
      bookUrl: book.toString(),
      operationId: id,
    );
    current();
    if (!active()) throw _cancelled;
    return (
      truncated: page.truncated,
      items: List<SourceAttachment>.unmodifiable([
        for (final item in page.items)
          if (_formats.contains(item.extension_) ||
              (item.extension_.isEmpty && item.libraryFormat != null))
            _attachmentItem(item),
      ]),
    );
  });

  SourceAttachment _attachmentItem(wire.AttachmentItem item) => (
    id: item.id,
    kind: item.kind,
    title: item.title,
    extension: item.extension_,
    libraryFormat: item.libraryFormat,
    size: item.size,
    language: item.language,
    extractors: List<String>.unmodifiable([
      ?item.extractor,
      ...?item.additionalExtractors,
    ]),
    origins: List<String>.unmodifiable(item.origins),
  );

  @override
  AttachmentRequest<int> importAttachment(
    Source source,
    Uri book,
    SourceAttachment item, {
    required Future<bool> Function() approved,
    required void Function() onCommitting,
  }) => _attachment(source, SourceOperation.read, (
    dir,
    selection,
    id,
    current,
  ) async {
    if (item.libraryFormat == null) {
      throw const SourceFailure(SourceIssue.unsupportedFormat);
    }
    final db = await EngineDatabase().path;
    final address = book.toString();
    if (!await approved()) throw _cancelled;
    current();
    final approvedOrigins = List<String>.unmodifiable(item.origins);
    final receipt = await api.wasmAttachmentPrepareImport(
      db: db,
      dir: dir,
      selection: selection,
      bookUrl: address,
      id: item.id,
      approvedOrigins: approvedOrigins,
      operationId: id,
      consent: true,
    );
    var saved = false;
    try {
      current();
      if (!await approved()) throw _cancelled;
      current();
      onCommitting();
      final bookId = await api.wasmAttachmentFinishImport(
        db: db,
        dir: dir,
        selection: selection,
        bookUrl: address,
        id: item.id,
        approvedOrigins: approvedOrigins,
        operationId: id,
        receipt: receipt,
        consent: true,
      );
      saved = true;
      return bookId;
    } finally {
      if (!saved) {
        try {
          await api.wasmAttachmentCancel(
            dir: dir,
            selection: selection,
            operationId: id,
          );
        } catch (_) {
          // The short-lived engine slot expires independently of this route.
        }
      }
    }
  });

  @override
  AttachmentRequest<bool> exportAttachment(
    Source source,
    Uri book,
    SourceAttachment item, {
    required Future<bool> Function() approved,
  }) => _attachment(source, SourceOperation.read, (
    dir,
    selection,
    id,
    current,
  ) async {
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
      throw SourceFailure(
        SourceIssue.unavailable,
        operation: SourceOperation.read,
        cause: error,
      );
    }
  });
}
