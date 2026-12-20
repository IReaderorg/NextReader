import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Simulate an Android host without the optional scheduler. An unanswered
/// platform message can otherwise keep the settings page loading in fake time.
void useManualDownloads(WidgetTester tester) {
  const channel = MethodChannel('dev.nextreader.app/notifications');
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (call) async {
    if (call.method == 'supportsDownloadScheduling') return false;
    throw MissingPluginException();
  });
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
}
