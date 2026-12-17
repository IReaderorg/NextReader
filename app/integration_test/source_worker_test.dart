import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

const _channel = MethodChannel('dev.nextreader.app/source_worker');
const _origin = 'https://catalog.example.org';
const _script = '''
  exports.default = {
    id: 'fixture',
    async searchNovels(q, page) {
      const response = await fetch('https://catalog.example.org/?page=' + page);
      return [{name: q + await response.text(), path: 'opaque'}];
    }
  };
''';

Future<Map<String, Object?>> _run(String id, {bool approved = true}) async {
  final origins = approved ? const [_origin] : const <String>[];
  final request = jsonEncode({
    'v': 1,
    'type': 'run',
    'id': 'fixture',
    'script': _script,
    'origins': origins,
    'operation': {'kind': 'search', 'term': '雪', 'page': 2},
  });
  final result = await _channel.invokeMethod<Uint8List>('run', {
    'id': id,
    'request': utf8.encode(request),
    'origins': origins,
  });
  return jsonDecode(utf8.decode(result!)) as Map<String, Object?>;
}

Future<bool> _available() async {
  final available = await _channel.invokeMethod<bool>('available') ?? false;
  if (!available) {
    if (const bool.fromEnvironment('NEXTREADER_REQUIRE_JS_HOST')) {
      fail('The isolated worker must be enabled on this integration target.');
    }
    markTestSkipped('The isolated arm64 worker is disabled on this target.');
  }
  return available;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  debugPrint('NextReader worker probe started');
  final skipPlatform =
      kIsWeb || defaultTargetPlatform != TargetPlatform.android;

  testWidgets('isolated search uses only the approved synthetic broker', (
    tester,
  ) async {
    if (!await _available()) return;
    final events = <MethodCall>[];
    _channel.setMethodCallHandler((call) async {
      events.add(call);
      return {'status': 200, 'headers': <String, String>{}, 'body': 'fall'};
    });
    addTearDown(() => _channel.setMethodCallHandler(null));

    final denied = await _run('no-grant', approved: false);
    expect(denied['type'], 'error');
    expect(denied['error'], {'OriginRequired': _origin});
    expect(events, isEmpty);

    final result = await _run('approved');
    expect(events, hasLength(1));
    expect(events.single.method, 'fetch');
    final fetch = events.single.arguments as Map<Object?, Object?>;
    expect(fetch['id'], 'approved');
    expect(fetch['serial'], 1);
    expect(fetch['method'], 'GET');
    expect(fetch['url'], '$_origin/?page=2');
    expect(fetch['maxBytes'], 2 << 20);
    expect(fetch['remainingMs'], inInclusiveRange(1, 12000));
    expect(result['type'], 'result');
    expect(result['output'], {
      'Books': [
        {'name': '雪fall', 'path': 'opaque', 'cover': null},
      ],
    });
    debugPrint('NextReader broker permissions passed');
  }, skip: skipPlatform);

  testWidgets('cancellation discards a late broker reply', (tester) async {
    if (!await _available()) return;
    final entered = Completer<void>();
    final delayed = Completer<Object?>();
    _channel.setMethodCallHandler((call) async {
      final event = call.arguments as Map<Object?, Object?>;
      if (event['id'] == 'cancel-this') {
        if (!entered.isCompleted) entered.complete();
        return delayed.future;
      }
      return {'status': 200, 'headers': <String, String>{}, 'body': 'fresh'};
    });
    addTearDown(() {
      if (!delayed.isCompleted) delayed.complete(null);
      _channel.setMethodCallHandler(null);
    });

    final cancelled = expectLater(
      _run('cancel-this'),
      throwsA(
        isA<PlatformException>().having((e) => e.code, 'code', 'cancelled'),
      ),
    );
    await entered.future.timeout(const Duration(seconds: 10));
    expect(
      await _channel.invokeMethod<bool>('cancel', {'id': 'wrong-id'}),
      isFalse,
    );
    expect(
      await _channel.invokeMethod<bool>('cancel', {'id': 'cancel-this'}),
      isTrue,
    );
    await cancelled;
    delayed.complete({
      'status': 200,
      'headers': <String, String>{},
      'body': 'stale',
    });
    final next = await _run('next');
    expect(next['output'], {
      'Books': [
        {'name': '雪fresh', 'path': 'opaque', 'cover': null},
      ],
    });
    debugPrint('NextReader worker cancellation passed');
  }, skip: skipPlatform);
}
