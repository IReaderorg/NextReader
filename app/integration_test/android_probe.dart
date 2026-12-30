import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart'
    show setUpAll, tearDown, tearDownAll;
import 'package:integration_test/integration_test.dart';
import 'package:omnira/features/reader/display.dart';

import 'android_details_cases.dart';
import 'android_illustrated_case.dart';
import 'android_schedule_case.dart';
import 'android_snapshot_case.dart';
import 'library_test.dart' as native;

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const nonce = String.fromEnvironment('OMNIRA_PROBE_ID');
  // Keep only the test window visible until the platform view has drawn.
  setUpAll(() async {
    await DisplayRequest.keepScreenOn(true);
  });
  tearDownAll(() async {
    await DisplayRequest.keepScreenOn(false);
  });
  tearDown(() {
    debugPrintSynchronously('Omnira progress $nonce ${binding.results.length}');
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
      'Omnira probe $nonce $status (${binding.results.length} cases)$detail',
    );
  });
  // The integration binding resets lifecycleState after every widget case.
  // This case must observe the actual Android resume event at launch.
  androidSnapshotCase();
  androidIllustratedCase();
  androidScheduleCase();
  native.main();
  androidDetailsCases();
}
