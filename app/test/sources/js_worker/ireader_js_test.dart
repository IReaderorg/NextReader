import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/data/js_worker/js_worker.dart';
import 'package:nextreader/features/sources/domain/source.dart';

const _id = '3970612267773145070';
const _init = 'initFixture';
const _script = 'function initFixture(){return {registered:true}}';

final class _Capture implements JsTransport {
  final received = <Map<String, Object?>>[];

  @override
  Future<bool> available() async => true;

  @override
  Future<Uint8List> execute(JsExchange exchange) async {
    received.add(
      jsonDecode(utf8.decode(exchange.request)) as Map<String, Object?>,
    );
    return utf8.encode('{"v":1,"type":"result","output":{"Books":[]}}');
  }
}

void main() {
  late _Capture transport;
  late JsWorker worker;

  setUp(() {
    transport = _Capture();
    worker = JsWorker(transport: transport);
  });
  tearDown(() async {
    await worker.close();
  });

  JsRequest request({
    String id = _id,
    String? initializer = _init,
    ExtensionFormat format = ExtensionFormat.ireaderJs,
  }) => JsRequest(
    id: id,
    script: _script,
    format: format,
    initFunction: initializer,
    approvedOrigins: const {'https://catalog.example.org'},
    operation: const JsOperation.search(term: '雪'),
  );

  test('preserves the exact signed-64 identity and emits an initializer only for IReader JS', () async {
    await worker.run(request()).result;
    expect(transport.received.single['id'], _id);
    expect(transport.received.single['initFunction'], _init);
    await worker
        .run(
          request(
            format: ExtensionFormat.lnreader,
            id: 'fixture.en',
            initializer: null,
          ),
        )
        .result;
    expect(transport.received.last['id'], 'fixture.en');
    expect(transport.received.last, isNot(contains('initFunction')));
  });

  test('rejects ambiguous identities, wrong formats and non-identifier initializers before launch', () async {
    for (final malformed in [
      for (final id in ['0', '-1', '012', '+1', '1e5', '9223372036854775808'])
        request(id: id),
      for (final name in <String?>[
        null,
        '',
        'init',
        'init1',
        'init.exposed',
        'init()',
        'initX;',
        'init${'x' * 125}',
      ])
        request(initializer: name),
      request(format: ExtensionFormat.lnreader),
      request(format: ExtensionFormat.ireader),
    ]) {
      await expectLater(
        worker.run(malformed).result,
        throwsA(
          isA<JsWorkerException>().having((e) => e.code, 'code', 'invalid'),
        ),
      );
    }
    expect(transport.received, isEmpty);
  });
}
