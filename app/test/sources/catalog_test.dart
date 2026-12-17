import 'package:flutter_test/flutter_test.dart';

import 'flow.dart' as flow;
import 'journey.dart' as journey;
import 'network.dart' as network;
import 'registry.dart' as registry;

void main() {
  test('isolate broken sources and never persist partial downloads', flow.main);
  test('browse through chapter text without unsafe links', journey.main);
  test('reject cross-origin, looping or oversized responses', network.main);
  test('persist changes without publishing failed writes', registry.main);
}
