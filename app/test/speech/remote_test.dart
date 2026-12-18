import 'package:flutter_test/flutter_test.dart';

import 'remote_checks.dart' as checks;

import 'session_checks.dart';

void main() {
  test(
    'Session authorization is bounded to the current book and queue',
    sessionChecks,
  );
  test(
    'Only loopback or credential-free HTTPS speech hosts',
    checks.serverAddresses,
  );
  test(
    'Coqui and Gradio send bounded text and decode WAVE output',
    checks.serverProtocols,
  );
  test(
    'No redirection, malformed audio, stale requests or error leakage',
    checks.blockedSpeech,
  );
}
