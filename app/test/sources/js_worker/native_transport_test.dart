import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/data/js_worker/android_transport.dart';
import 'package:nextreader/features/sources/data/js_worker/js_worker.dart';
import 'package:nextreader/features/sources/data/js_worker/network.dart';
import 'package:nextreader/features/sources/data/js_worker/windows_transport.dart';
import 'package:path/path.dart' as path;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'the network broker rejects mixed DNS, local and reserved addresses',
    () {
      for (final value in [
        '127.0.0.1',
        '10.0.1.2',
        '169.254.169.254',
        '0.0.0.0',
        '172.20.1.1',
        '192.168.1.1',
        '100.64.0.1',
        '192.0.0.170',
        '192.0.2.1',
        '192.88.99.1',
        '198.18.1.1',
        '198.51.100.1',
        '203.0.113.1',
        '224.1.2.3',
        '255.255.255.255',
        '::1',
        '::',
        '::ffff:127.0.0.1',
        'fc00::1',
        'fe80::2',
        'ff00::',
        '64:ff9b::1',
        '2001:0::1',
        '2001:db8::2',
        '2002::1',
        '3fff::1',
      ]) {
        expect(selectPeer([InternetAddress(value)]), isNull, reason: value);
        expect(
          selectPeer([InternetAddress('8.8.8.8'), InternetAddress(value)]),
          isNull,
          reason: value,
        );
      }
      for (final value in ['8.8.8.8', '2606:4700:4700::1111']) {
        final address = InternetAddress(value);
        expect(selectPeer([address]), same(address));
      }
      expect(selectPeer([]), isNull);
    },
  );

  test('Windows frames preserve split headers, overreads and UTF-8', () async {
    final data = utf8.encode('雪');
    final frames = WorkerFrames(
      Stream.fromIterable([
        [0, 0],
        [0, 3, data[0]],
        [data[1], data[2], 0, 0, 0, 1, 65],
      ]),
    );
    addTearDown(frames.close);
    expect(await frames.read(), data);
    expect(await frames.read(), [65]);
    await expectLater(frames.read(), throwsA(isA<JsWorkerException>()));
  });

  test('Windows framing rejects zero, oversized and truncated input', () async {
    for (final bad in [
      [0, 0, 0, 0],
      [255, 255, 255, 255],
      [0, 0, 0, 2, 1],
    ]) {
      final frames = WorkerFrames(Stream.value(bad));
      await expectLater(frames.read(), throwsA(isA<JsWorkerException>()));
      await frames.close();
    }
  });

  test(
    'Android transports operation identity separately from plugin identity',
    () async {
      const channel = MethodChannel('dev.nextreader.app/source_worker');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final invocations = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        invocations.add(call.method);
        if (call.method == 'available') return true;
        final args = call.arguments as Map<Object?, Object?>;
        final request = jsonDecode(
          utf8.decode(args['request']! as Uint8List),
        ) as Map<String, Object?>;
        expect(args['id'], isNot('fixture'));
        expect(request['id'], 'fixture');
        expect(args['origins'], ['https://catalog.example.org']);
        return utf8.encode('{"v":1,"type":"result","output":{"Books":[]}}');
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final worker = JsWorker(transport: AndroidTransport());
      addTearDown(worker.close);
      final result = await worker.run(_request()).result;
      expect(result['type'], 'result');
      expect(invocations, ['available', 'run']);
    },
  );

  test(
    'Windows isolated supervisor uses a synthetic Dart broker',
    () async {
      final exe = path.normalize(
        path.absolute(
          '..',
          'engine',
          'js_windows_host',
          'target',
          'release',
          'nextreader-js-supervisor.exe',
        ),
      );
      if (!await File(exe).exists()) {
        fail('Build the verified release supervisor before this opt-in test.');
      }
      final worker = JsWorker(
        transport: WindowsTransport.testHarness(path.dirname(exe)),
        broker: (fetch, cancel) async {
          expect(fetch.url.toString(), 'https://catalog.example.org/page');
          return const JsReply(status: 200, body: 'reply');
        },
      );
      addTearDown(worker.close);
      final result = await worker.run(_request()).result;
      expect(result['output'], {
        'Books': [
          {'name': 'reply', 'path': 'book', 'cover': null},
        ],
      });
    },
    skip:
        !Platform.isWindows ||
        !const bool.fromEnvironment('NEXTREADER_TEST_WINDOWS_HOST'),
  );
}

JsRequest _request() => JsRequest(
  id: 'fixture',
  script: '''
    exports.default={id:'fixture', async searchNovels(q,p){
      const res=await fetch('https://catalog.example.org/page');
      return [{name:await res.text(), path:'book'}];
    }};
  ''',
  approvedOrigins: const {'https://catalog.example.org'},
  operation: const JsOperation.search(term: 'example'),
);
