import 'dart:async';

import 'package:flutter/foundation.dart';

import 'broker_gate.dart';
import 'codec.dart';
import 'contract.dart';
import 'platform_stub.dart' if (dart.library.io) 'platform_io.dart' as platform;

export 'contract.dart';

final class JsJob {
  JsJob._(this.result, this._cancel);
  final Future<Map<String, Object?>> result;
  final JsCancellation _cancel;

  Future<void> cancel() => _cancel.stop();
}

/// The caller authenticates script bytes and supplies the exact grants for that identity.
final class JsWorker {
  JsWorker({JsTransport? transport, JsBroker? broker})
    : _transport = transport ?? platform.createTransport(),
      _broker = broker ?? platform.fetch;

  final JsTransport _transport;
  final JsBroker _broker;
  final _running = <JsCancellation>{};
  bool _closed = false;
  static int _nextId = 0;

  Future<bool> available() async => !_closed && await _transport.available();

  JsJob run(JsRequest request) {
    final token = JsCancellation();
    final id = 'js_${DateTime.now().microsecondsSinceEpoch}_${_nextId++}';
    final task =
        Future.any<Map<String, Object?>>([
              _run(id, request, token),
              token.interrupted,
            ])
            .timeout(
              const Duration(seconds: 18),
              onTimeout: () {
                unawaited(token.stop('timeout'));
                throw const JsWorkerException('timeout');
              },
            )
            .whenComplete(() {
              _running.remove(token);
            });
    return JsJob._(task, token);
  }

  Future<Map<String, Object?>> _run(
    String id,
    JsRequest request,
    JsCancellation token,
  ) async {
    if (_closed) throw const JsWorkerException('unavailable');
    if (_running.length >= 2) throw const JsWorkerException('busy');
    _running.add(token);
    try {
      if (request.script.length > maxScriptBytes) invalid();
      final data = request.script.length > 64 << 10
          ? await compute(encodeRequest, request, debugLabel: 'Encode source')
          : encodeRequest(request);
      token.check();
      if (!await available()) throw const JsWorkerException('unavailable');
      token.check();
      final gate = BrokerGate(request.approvedOrigins, _broker, token);
      final output = await _transport.execute(
        JsExchange(
          id: id,
          request: data,
          approvedOrigins: request.approvedOrigins,
          fetch: gate.fetch,
          cancel: token,
        ),
      );
      token.check();
      final payload = (request.operation.kind, output);
      return output.length > 64 << 10
          ? await compute(
              decodeTerminal,
              payload,
              debugLabel: 'Read source result',
            )
          : decodeTerminal(payload);
    } on JsWorkerException {
      rethrow;
    } on TimeoutException {
      unawaited(token.stop('timeout'));
      throw const JsWorkerException('timeout');
    } on FormatException {
      throw const JsWorkerException('invalid');
    } on Object catch (_, stack) {
      Error.throwWithStackTrace(const JsWorkerException('worker'), stack);
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await Future.wait(_running.toList().map((token) => token.stop()));
  }
}
