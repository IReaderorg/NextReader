import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart' show tearDown;
import 'package:integration_test/integration_test.dart';

import 'library_test.dart' as native;

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const nonce = String.fromEnvironment('NEXTREADER_PROBE_ID');
  tearDown(() {
    debugPrintSynchronously(
      'NextReader progress $nonce ${binding.results.length}',
    );
  });
  binding.allTestsPassed.future.then((passed) {
    final success = passed && binding.results.isNotEmpty;
    final first = binding.failureMethodsDetails.firstOrNull;
    final index = first == null
        ? 0
        : binding.results.values.toList().indexOf(first) + 1;
    final status = success ? 'passed' : 'failed';
    final detail = success ? '' : ' at $index';
    debugPrintSynchronously(
      'NextReader probe $nonce $status (${binding.results.length} cases)$detail',
    );
  });
  native.main();
}
