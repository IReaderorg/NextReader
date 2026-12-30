import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnira/features/platform/data/platform_services_impl.dart';
import 'package:omnira/features/speech/speech_services.dart';
import 'package:omnira/platform/display.dart';
import 'package:omnira/platform/text_share_native.dart' as share;
import 'package:omnira/platform/text_share_result.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const links = MethodChannel('dev.omnira.app/deep_links');
  const sharing = MethodChannel('dev.omnira.app/share');
  setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.iOS);
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(links, null);
    messenger.setMockMethodCallHandler(sharing, null);
    links.setMethodCallHandler(null);
  });
  test('cold launch resolves the original destination only once', () async {
    String? pending = 'omnira://reader/7/2';
    messenger.setMockMethodCallHandler(links, (call) async {
      expect(call.method, 'initialDeepLink');
      final value = pending;
      pending = null;
      return value;
    });
    final channel = PlatformDeepLinkChannel();
    final selected = await channel.initialLink();
    expect(selected?.bookId, 7);
    expect(selected?.chapterIndex, 2);
    expect(await channel.initialLink(), isNull);
    pending = 'omnira://reader/7/2/3';
    expect(await channel.initialLink(), isNull);
  });
  test('iPhone uses the native share sheet and reader controls', () async {
    expect(share.supported, isTrue);
    messenger.setMockMethodCallHandler(sharing, (call) async {
      expect(call.method, 'shareText');
      expect(call.arguments, 'Excerpt');
      return true;
    });
    expect(await share.send('Excerpt'), TextShareResult.handedOff);
    expect(DeviceDisplay.screenSupport, ScreenWakeSupport.available);
    expect(speechSupported, isTrue);
  });
}
