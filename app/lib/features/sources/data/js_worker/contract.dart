import 'dart:async';
import 'dart:typed_data';

import '../../domain/source.dart' show ExtensionFormat;

const maxFrameBytes = 4 << 20;
const maxScriptBytes = 3 << 20;
const maxBodyBytes = 2 << 20;

class JsWorkerException implements Exception {
  const JsWorkerException(this.code);
  final String code;

  @override
  String toString() => 'Source worker failed ($code)';
}

enum JsKind { search, popular, novel, chapter }

final class JsOperation {
  const JsOperation.search({required String term, int page = 1})
    : this._(JsKind.search, term, page, false);
  const JsOperation.popular({int page = 1, bool latest = false})
    : this._(JsKind.popular, '', page, latest);
  const JsOperation.novel({required String path})
    : this._(JsKind.novel, path, 1, false);
  const JsOperation.chapter({required String path})
    : this._(JsKind.chapter, path, 1, false);

  const JsOperation._(this.kind, this.value, this.page, this.latest);
  final JsKind kind;
  final String value;
  final int page;
  final bool latest;
}

final class JsRequest {
  JsRequest({
    required this.id,
    required this.script,
    required Set<String> approvedOrigins,
    required this.operation,
    this.format = ExtensionFormat.lnreader,
    this.initFunction,
  }) : approvedOrigins = Set.unmodifiable(approvedOrigins);

  final String id;
  final String script;
  final Set<String> approvedOrigins;
  final JsOperation operation;
  final ExtensionFormat format;
  final String? initFunction;
}

final class JsFetch {
  const JsFetch({
    required this.serial,
    required this.url,
    required this.method,
    required this.headers,
    required this.body,
    required this.remaining,
    required this.maxBytes,
  });
  final int serial;
  final Uri url;
  final String method;
  final Map<String, String> headers;
  final String? body;
  final Duration remaining;
  final int maxBytes;
}

final class JsReply {
  const JsReply({
    required this.status,
    required this.body,
    this.headers = const {},
  });
  final int status;
  final String body;
  final Map<String, String> headers;
}

/// One shared cancellation signal for a single worker, its broker and any open socket.
final class JsCancellation {
  final _callbacks = <FutureOr<void> Function()>{};
  final _interruption = Completer<JsWorkerException>();
  JsWorkerException? _reason;
  bool get isCancelled => _reason != null;
  Future<Never> get interrupted =>
      _interruption.future.then<Never>((e) => throw e);

  void check() {
    if (_reason case final error?) throw error;
  }

  void Function() onCancel(FutureOr<void> Function() callback) {
    check();
    _callbacks.add(callback);
    return () => _callbacks.remove(callback);
  }

  Future<void> stop([String code = 'cancelled']) async {
    if (isCancelled) return;
    final reason = JsWorkerException(code);
    _reason = reason;
    _interruption.complete(reason);
    final callbacks = _callbacks.toList();
    _callbacks.clear();
    await Future.wait<void>(
      callbacks.map((callback) async {
        try {
          await callback();
        } on Object {
          // One closed resource must not prevent releasing the remaining resources.
        }
      }),
    ).timeout(const Duration(seconds: 1), onTimeout: () => <void>[]);
  }
}

typedef JsBroker = Future<JsReply?> Function(
  JsFetch fetch,
  JsCancellation cancel,
);
typedef JsFetchHandler = Future<Map<String, Object?>?> Function(
  Map<Object?, Object?> event,
);

final class JsExchange {
  const JsExchange({
    required this.id,
    required this.request,
    required this.approvedOrigins,
    required this.fetch,
    required this.cancel,
  });

  final String id;
  final Uint8List request;
  final Set<String> approvedOrigins;
  final JsFetchHandler fetch;
  final JsCancellation cancel;
}

abstract interface class JsTransport {
  Future<bool> available();
  Future<Uint8List> execute(JsExchange exchange);
}
