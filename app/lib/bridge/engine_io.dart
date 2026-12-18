import 'generated/frb_generated.dart';

Future<void>? _initialized;
Future<void> ensureEngine() async {
  final current = _initialized ??= RustLib.init();
  try {
    await current;
  } catch (_) {
    if (identical(_initialized, current)) _initialized = null;
    rethrow;
  }
}
