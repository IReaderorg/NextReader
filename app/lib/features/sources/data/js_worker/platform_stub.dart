import 'dart:typed_data';

import 'contract.dart';

JsTransport createTransport() => _Unavailable();

Future<JsReply?> fetch(JsFetch request, JsCancellation cancel) async => null;

final class _Unavailable implements JsTransport {
  @override
  Future<bool> available() async => false;

  @override
  Future<Uint8List> execute(JsExchange exchange) async =>
      throw const JsWorkerException('unavailable');
}
