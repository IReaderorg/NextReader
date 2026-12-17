import 'package:flutter/foundation.dart';
import 'package:integration_test/integration_test.dart';

import 'library_test.dart' as native;
import 'source_worker_test.dart' as worker;

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const nonce = String.fromEnvironment('NEXTREADER_PROBE_ID');
  binding.allTestsPassed.future.then((passed) {
    final status = passed && binding.results.isNotEmpty ? 'passed' : 'failed';
    debugPrintSynchronously(
      'NextReader probe $nonce $status (${binding.results.length} cases)',
    );
  });
  native.main();
  worker.main();
}
