import 'dart:async';

import 'package:shared_preferences/shared_preferences.dart';

/// Widget tests have no platform storage channel. Keep preferences isolated
/// from installed copies of the application. Device tests use real storage.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  SharedPreferences.setMockInitialValues({});
  await testMain();
}
