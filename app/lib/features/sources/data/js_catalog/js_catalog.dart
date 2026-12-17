import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../domain/registry.dart';
import '../../domain/source.dart';
import '../html_catalog.dart' show CoverCandidate;
import '../js_worker/js_worker.dart';
import 'mapping.dart';

/// Only the currently enabled installation can provide grants. Reading a script
/// is a local, integrity-checked operation supplied by the installation owner.
final class JsCatalog implements OrderedCatalog {
  JsCatalog({
    required this.registry,
    required this.worker,
    required this.readScript,
    this.onCover,
  }) {
    _changes = registry.changes.listen((_) => _invalidate());
  }

  final SourceRegistry registry;
  final CoverCandidate? onCover;
  final JsWorker worker;
  final Future<String> Function(Source) readScript;
  late final StreamSubscription<void> _changes;
  final _jobs = <JsJob>{};
  int _generation = 0;
  bool _disposed = false;

  @override
  Future<List<RemoteBook>> browse(Source source, String query, int page) {
    final operation = query.isEmpty
        ? JsOperation.popular(page: page)
        : JsOperation.search(term: query, page: page);
    return _request(source, operation, decodeBooks);
  }

  @override
  Future<List<RemoteBook>> browseOrdered(
    Source source,
    SourceOrder order,
    int page,
  ) async {
    if (!source.orders.contains(order) ||
        (order != SourceOrder.popular && order != SourceOrder.latest)) {
      throw const SourceFailure('This extension does not support this order.');
    }
    return _request(
      source,
      JsOperation.popular(page: page, latest: order == SourceOrder.latest),
      decodeBooks,
    );
  }

  @override
  Future<BookDetails> details(Source source, RemoteBook book) async {
    final path = sourceKey(source, book.url, KeyKind.book);
    return _request(
      source,
      JsOperation.novel(path: path),
      decodeDetails,
      book: book,
    );
  }

  @override
  Future<String> read(Source source, RemoteChapter chapter) async {
    final path = sourceKey(source, chapter.url, KeyKind.chapter);
    return _request(source, JsOperation.chapter(path: path), decodeChapter);
  }

  Future<T> _request<T>(
    Source source,
    JsOperation operation,
    CatalogResult<T> Function(CatalogPayload) decode, {
    RemoteBook? book,
  }) async {
    try {
      await registry.load();
      final entry = registry.find(source.id);
      final script = source.script;
      final edition = source.edition;
      final bundle = edition?.format == ExtensionFormat.ireaderJs;
      if (_disposed ||
          entry == null ||
          !entry.enabled ||
          !identical(entry.source, source) ||
          script == null ||
          edition == null ||
          edition.id != source.id ||
          (bundle
              ? !isIReaderJsEntry(source.id, edition.initializer)
              : edition.format != ExtensionFormat.lnreader) ||
          !script.origins.contains(source.base.origin)) {
        throw const SourceFailure(
          'Install or enable this source in Extensions.',
        );
      }

      final snapshot = registry.entries;
      final generation = _generation;
      void recheck() {
        // Stream delivery is asynchronous. Also reject a replaced snapshot
        // before its notification has arrived.
        if (_disposed ||
            _generation != generation ||
            !identical(snapshot, registry.entries)) {
          throw const SourceFailure('The source changed. Open it again.');
        }
      }

      final code = await readScript(source);
      recheck();
      final job = worker.run(
        JsRequest(
          id: bundle ? source.id : edition.packageName,
          format: edition.format,
          initFunction: edition.initializer,
          script: code,
          approvedOrigins: script.origins.toSet(),
          operation: operation,
        ),
      );
      _jobs.add(job);
      try {
        final result = await job.result;
        recheck();
        if (result['type'] == 'error') throw _failure(result['error']);
        final output = result['output']! as Map<String, Object?>;
        final decoded = await compute<CatalogPayload, CatalogResult<T>>(
          decode,
          (source: source, output: output, book: book),
          debugLabel: 'Read source catalog',
        );
        recheck();
        final remember = onCover;
        if (remember != null) {
          for (final candidate in decoded.covers.entries) {
            remember(source, candidate.key, candidate.value);
          }
        }
        return decoded.value;
      } finally {
        _jobs.remove(job);
      }
    } on SourceFailure {
      rethrow;
    } on JsWorkerException catch (e) {
      throw _failure(e.code);
    } on Object {
      throw const SourceFailure('The extension returned unreadable data.');
    }
  }

  void _invalidate() {
    _generation++;
    for (final job in _jobs.toList()) {
      unawaited(job.cancel());
    }
    _jobs.clear();
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    unawaited(_changes.cancel());
    _invalidate();
  }
}

SourceFailure _failure(Object? error) {
  // The worker only accepts canonical, public HTTPS origins. Never echo a
  // script exception, a URL path, or an arbitrary field in a UI message.
  if (error case {'OriginRequired': final String origin}
      when origin.length <= 264 && sourceUrl(origin).origin == origin) {
    return SourceFailure(
      'Review $origin before allowing this source to use it.',
    );
  }
  return SourceFailure(switch (error) {
    'cancelled' || 'Cancelled' => 'The source request was cancelled.',
    'timeout' || 'Deadline' => 'The source took too long to respond.',
    'busy' => 'Another source request is running. Try again shortly.',
    'unavailable' => 'This device cannot run the isolated source service.',
    'UnsupportedOperation' => 'This extension does not support that action.',
    'ResponseTooLarge' ||
    'OutputTooLarge' => 'The source response is too large.',
    {'Broker': _} => 'The source could not load an approved page.',
    _ => 'The extension could not complete this request.',
  });
}
