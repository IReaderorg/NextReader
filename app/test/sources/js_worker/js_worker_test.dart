import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/data/js_worker/js_worker.dart';

const _origin = 'https://catalog.example.org';

JsRequest _request({
  Set<String> origins = const {_origin},
  String script = 'exports.default = {id:"fixture"};',
  JsOperation operation = const JsOperation.search(term: '雪', page: 2),
}) => JsRequest(
  id: 'fixture',
  script: script,
  approvedOrigins: origins,
  operation: operation,
);

Map<String, Object?> _fetch({
  int serial = 1,
  String url = '$_origin/search',
  int bytes = 40,
}) => {
  'url': url,
  'method': 'GET',
  'body': null,
  'headers': <String, String>{},
  'serial': serial,
  'remainingMs': 1000,
  'maxBytes': bytes,
};

const _result = {
  'v': 1,
  'type': 'result',
  'output': {'Books': <Object?>[]},
};

Matcher _failure(String code) =>
    throwsA(isA<JsWorkerException>().having((e) => e.code, 'code', code));

class _Transport implements JsTransport {
  _Transport(this.respond);

  final Future<Object> Function(JsExchange exchange) respond;
  final calls = <JsExchange>[];

  @override
  Future<bool> available() async => true;

  @override
  Future<Uint8List> execute(JsExchange exchange) async {
    calls.add(exchange);
    return utf8.encode(jsonEncode(await respond(exchange)));
  }
}

void main() {
  test('preserves exact identity and routes only approved requests', () async {
    final seen = <JsFetch>[];
    final transport = _Transport((call) async {
      final request =
          jsonDecode(utf8.decode(call.request)) as Map<String, Object?>;
      expect(request['id'], 'fixture');
      expect(request['origins'], [_origin]);
      expect(request['operation'], {'kind': 'search', 'term': '雪', 'page': 2});
      final reply = await call.fetch(_fetch());
      expect(reply, {
        'status': 200,
        'headers': <String, String>{},
        'body': 'ok',
      });
      return _result;
    });
    final worker = JsWorker(
      transport: transport,
      broker: (fetch, cancel) async {
        seen.add(fetch);
        return const JsReply(status: 200, body: 'ok');
      },
    );
    addTearDown(worker.close);
    final grants = {_origin};
    final job = worker.run(_request(origins: grants));
    grants.clear();
    expect(await job.result, _result);
    expect(seen.single.url.toString(), '$_origin/search');
    expect(seen.single.maxBytes, 40);
    expect(transport.calls.single.approvedOrigins, {_origin});
  });

  test('rejects malformed requests before the transport starts', () async {
    final transport = _Transport((_) async => _result);
    final worker = JsWorker(transport: transport);
    addTearDown(worker.close);
    for (final request in [
      _request(origins: {'http://catalog.example.org'}),
      _request(origins: {'https://127.0.0.1'}),
      _request(origins: {'$_origin/path'}),
      _request(operation: const JsOperation.search(term: 'test', page: 0)),
      _request(operation: const JsOperation.chapter(path: '')),
      _request(script: 'a' * ((3 << 20) + 1)),
    ]) {
      await expectLater(worker.run(request).result, _failure('invalid'));
    }
    expect(transport.calls, isEmpty);
  });

  test(
    'child cannot introduce grants, credentials, redirects or stale serials',
    () async {
      for (final bad in [
        _fetch(url: 'https://foreign.example.org/'),
        _fetch(url: 'https://catalog.example.org@evil.example.org/'),
        _fetch(serial: 2),
        _fetch(bytes: 3 << 20),
        _fetch()..['headers'] = {'authorization': 'blocked'},
        _fetch()..['method'] = 'CONNECT',
      ]) {
        var count = 0;
        final worker = JsWorker(
          transport: _Transport((call) async {
            await call.fetch(bad);
            return _result;
          }),
          broker: (fetch, cancel) async {
            count++;
            return null;
          },
        );
        await expectLater(worker.run(_request()).result, _failure('invalid'));
        expect(count, 0);
        await worker.close();
      }
    },
  );

  test('rejects untrusted output with the wrong operation shape', () async {
    final worker = JsWorker(
      transport: _Transport(
        (_) async => {
          'v': 1,
          'type': 'result',
          'output': {'Chapter': 'wrong'},
        },
      ),
    );
    addTearDown(worker.close);
    await expectLater(worker.run(_request()).result, _failure('invalid'));
  });

  test(
    'cancellation wakes an in-flight broker and ignores late content',
    () async {
      final start = Completer<void>();
      final reply = Completer<JsReply?>();
      final cancelled = Completer<void>();
      final worker = JsWorker(
        transport: _Transport((call) async {
          await call.fetch(_fetch());
          return _result;
        }),
        broker: (fetch, cancel) async {
          cancel.onCancel(cancelled.complete);
          start.complete();
          return reply.future;
        },
      );
      addTearDown(worker.close);
      final job = worker.run(_request());
      final result = expectLater(job.result, _failure('cancelled'));
      await start.future;
      await job.cancel();
      await cancelled.future;
      reply.complete(const JsReply(status: 200, body: 'late'));
      await result;
    },
  );
}
