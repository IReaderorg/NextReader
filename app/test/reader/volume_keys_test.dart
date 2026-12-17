import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/reader/presentation/volume_keys.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dev.nextreader.app/display');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final requests = <Object?>[];

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    requests.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'volumeNavigation');
      requests.add(call.arguments);
      return true;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  Future<void> press(String key) async {
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(MethodCall('volumeKey', key)),
      (_) {},
    );
  }

  test('hardware input is opt-in, scoped to the foreground reader and released on close', () async {
    final seen = <bool>[];
    final keys = ReaderVolumeKeys(seen.add);
    await keys.update(false);
    await press('up');
    expect(seen, isEmpty);
    await keys.update(true);
    await keys.update(true);
    await press('down');
    await press('invalid');
    await keys.update(false);
    await press('up');
    await keys.update(true);
    await press('up');
    await keys.dispose();
    await press('down');
    expect(seen, [false, true]);
    expect(requests, [true, false, true, false]);
  });

  test('a missing Android host leaves system keys alone', () async {
    messenger.setMockMethodCallHandler(channel, null);
    final seen = <bool>[];
    final keys = ReaderVolumeKeys(seen.add);
    await keys.update(true);
    await press('down');
    expect(seen, isEmpty);
    await keys.dispose();
  });
}
