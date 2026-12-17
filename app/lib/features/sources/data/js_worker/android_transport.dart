import 'package:flutter/services.dart';

import 'contract.dart';

/// One method handler multiplexes disposable operations across all source clients.
final class AndroidTransport implements JsTransport {
  static const _channel = MethodChannel('dev.nextreader.app/source_worker');
  static final _active = <String, JsExchange>{};

  @override
  Future<bool> available() async {
    try {
      return await _channel.invokeMethod<bool>('available') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<Object?> _handle(MethodCall call) async {
    if (call.method != 'fetch') throw MissingPluginException();
    final args = call.arguments;
    if (args is! Map<Object?, Object?>) return null;
    final operation = _active[args['id']];
    if (operation == null || operation.cancel.isCancelled) return null;
    try {
      final reply = await operation.fetch(args);
      if (!identical(_active[operation.id], operation) ||
          operation.cancel.isCancelled) {
        return null;
      }
      return reply;
    } on JsWorkerException {
      return null;
    }
  }

  @override
  Future<Uint8List> execute(JsExchange exchange) async {
    exchange.cancel.check();
    final id = exchange.id;
    if (_active.containsKey(id)) throw const JsWorkerException('busy');
    if (_active.isEmpty) _channel.setMethodCallHandler(_handle);
    _active[id] = exchange;
    final unsubscribe = exchange.cancel.onCancel(() async {
      if (identical(_active[id], exchange)) {
        await _channel.invokeMethod<bool>('cancel', {'id': id});
      }
    });
    try {
      final terminal = await _channel.invokeMethod<Uint8List>('run', {
        'id': id,
        'request': exchange.request,
        'origins': exchange.approvedOrigins.toList(),
      });
      if (terminal == null) throw const JsWorkerException('worker');
      return terminal;
    } on MissingPluginException {
      throw const JsWorkerException('unavailable');
    } on PlatformException catch (e) {
      const known = {'invalid', 'cancelled', 'busy', 'timeout', 'unavailable'};
      throw JsWorkerException(known.contains(e.code) ? e.code : 'worker');
    } finally {
      unsubscribe();
      _active.remove(id);
      if (_active.isEmpty) _channel.setMethodCallHandler(null);
    }
  }
}
