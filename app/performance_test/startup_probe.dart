// Android profile only. The package-private fixture preflight is required
// before running the production Flutter entry point in a measured process.
import 'dart:async';
import 'dart:convert';
import 'dart:developer' show Timeline;
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'fixtures.dart';
import 'startup/fixture.dart';
import 'startup/journey.dart';

const _owner = String.fromEnvironment('NEXTREADER_PROBE_ID');
const _channel = MethodChannel('dev.nextreader.app.probe.startup');

void main() {
  String? nonce;
  var failed = false;
  var step = Step.launch;
  void mark(Step next) => step = next;
  void log(Map<String, Object?> values) {
    if (nonce == null || failed) return;
    final line = jsonEncode({'version': 1, ...values});
    debugPrintSynchronously('NextReader startup $nonce $line');
  }

  void fail() {
    log({'kind': 'failed', 'stage': step.name});
    failed = true;
  }

  runZonedGuarded(() async {
    if (!kProfileMode || !Platform.isAndroid || !allowedNonce(_owner)) return;
    WidgetsFlutterBinding.ensureInitialized();
    FlutterError.onError = (_) => fail();
    final before = Timeline.now;
    final request = await _channel.invokeMapMethod<String, Object?>(
      'open',
      _owner,
    );
    final elapsed = Timeline.now - before;
    if (request == null) return;
    final run = request['nonce'];
    if (run is! String || !allowedNonce(run)) return;
    nonce = run;
    final iteration = request['iteration'] as int;
    final mode = request['mode'];
    final seed = mode == 'seed' || mode == 'resume';
    if (seed || mode == 'check') {
      runApp(const SizedBox.shrink());
      await prepareFixture(
        seed: seed,
        existing: request['existing'] as bool,
        mark: mark,
        expectedLocation: (path) async =>
            await _channel.invokeMethod<bool>('location', {
              'owner': _owner,
              'path': path,
            }) ==
            true,
      );
      if (failed) return;
      mark(Step.seal);
      if (seed && await _channel.invokeMethod<bool>('seal', _owner) != true) {
        throw StateError('seal');
      }
      log({'kind': seed ? 'seeded' : 'verified', 'iteration': 0});
      return;
    }
    final condition = request['condition'];
    if (mode != 'measure' ||
        iteration < 1 ||
        iteration > 10 ||
        !{'cold', 'warm'}.contains(condition)) {
      throw StateError('scope');
    }
    final sample = await journey(
      () async => (await _channel.invokeMethod<int>('clock', _owner))!,
      mark,
    );
    if (failed) return;
    log({
      'kind': 'sample',
      'condition': condition,
      'iteration': iteration,
      'guardUs': elapsed + (request['guardUs'] as int),
      ...sample,
    });
    mark(Step.warm);
    if (condition == 'cold' &&
        await _channel.invokeMethod<bool>('warm', _owner) != true) {
      throw StateError('handoff');
    }
  }, (_, _) => fail());
}
