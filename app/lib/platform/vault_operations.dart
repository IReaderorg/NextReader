import 'dart:async';

Future<void>? _pending;

/// Order reads and writes across clients in this isolate. Keep a conditional
/// read and its write together. Only the caller receives the result or error.
Future<T> runVaultOperation<T>(Future<T> Function() operation) async {
  final previous = _pending;
  final done = Completer<void>();
  _pending = done.future;
  try {
    if (previous != null) await previous;
    return await operation();
  } finally {
    if (identical(_pending, done.future)) _pending = null;
    done.complete();
  }
}
