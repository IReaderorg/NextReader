import 'package:flutter_test/flutter_test.dart';

import 'session_case.dart' as session;
import 'device_case.dart' as device;
import 'store_case.dart' as storage;

void main() {
  test('local lock, relock timeouts and atomic changes', session.main);
  test(
    'device confirmation and cooldown are bound to the current session',
    device.main,
  );
  test('private settings round trip or fail closed', storage.main);
}
