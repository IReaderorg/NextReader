import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/reader/display.dart' show DisplayRequest;
import 'package:nextreader/platform/browser_wake_lock.dart';

final class _Lock implements ScreenWakeHandle {
  @override
  bool released = false;
  @override
  void Function()? onRelease;
  int releases = 0;

  void revoke() {
    released = true;
    onRelease?.call();
  }

  @override
  Future<void> release() async {
    releases++;
    revoke();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'disposing an older reader cannot release a newer native request',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      const channel = MethodChannel('dev.nextreader.app/display');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <bool>[];
      final old = Completer<bool>();
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'keepScreenOn');
        calls.add(call.arguments as bool);
        if (calls.length == 1) return old.future;
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      var warnings = 0;
      final first = DisplayRequest(onUnavailable: () => warnings++);
      final second = DisplayRequest(onUnavailable: () => warnings++);
      first.update(true);
      second.update(true);
      first.update(false);
      old.complete(false);
      await Future<void>.delayed(Duration.zero);
      expect(warnings, 0);
      expect(calls, [true, true]);
      second.update(false);
      expect(calls, [true, true, false]);
    },
    skip: kIsWeb,
  );

  test(
    'unsupported, insecure and hidden pages cannot request a lock',
    () async {
      var count = 0;
      var secure = false, supported = true, visible = true;
      final browser = BrowserWakeLock(
        isSecure: () => secure,
        isSupported: () => supported,
        isVisible: () => visible,
        request: () async {
          count++;
          return _Lock();
        },
      );
      expect(browser.support, ScreenWakeSupport.insecure);
      expect(await browser.update(true), isFalse);
      secure = true;
      supported = false;
      expect(browser.support, ScreenWakeSupport.unsupported);
      expect(await browser.update(true), isFalse);
      visible = false;
      supported = true;
      expect(browser.support, ScreenWakeSupport.available);
      expect(await browser.update(true), isFalse);
      expect(count, 0);
    },
  );

  test('a late grant is released without touching the new reader', () async {
    final old = Completer<ScreenWakeHandle>();
    final first = _Lock(), second = _Lock();
    var count = 0, revoked = 0;
    final browser = BrowserWakeLock(
      isSecure: () => true,
      isSupported: () => true,
      isVisible: () => true,
      request: () => count++ == 0 ? old.future : Future.value(second),
    );
    final pending = browser.update(true, onReleased: () => revoked++);
    expect(await browser.update(false), isTrue);
    expect(await browser.update(true, onReleased: () => revoked++), isTrue);
    old.complete(first);
    expect(await pending, isFalse);
    expect(first.releases, 1);
    expect(first.onRelease, isNull);
    expect(second.released, isFalse);
    expect(await browser.update(false), isTrue);
    expect(await browser.update(false), isTrue);
    expect(second.releases, 1);
    expect(second.onRelease, isNull);
    expect(revoked, 0);
  });

  test('visibility handoff, denial, revocation and explicit retry', () async {
    var visible = true, count = 0, revoked = 0;
    final held = <_Lock>[];
    final browser = BrowserWakeLock(
      isSecure: () => true,
      isSupported: () => true,
      isVisible: () => visible,
      request: () async {
        if (count++ == 0) throw StateError('sensitive browser diagnostic');
        final handle = _Lock();
        held.add(handle);
        return handle;
      },
    );
    Future<bool> enable() => browser.update(true, onReleased: () => revoked++);
    await expectLater(
      enable(),
      throwsA(
        isA<ScreenWakeFailure>()
            .having((error) => error.operation, 'operation', 'request')
            .having((error) => error.cause, 'cause', isA<StateError>()),
      ),
    );
    expect(await enable(), isTrue);
    visible = false;
    held.single.revoke();
    expect(revoked, 0);
    expect(await browser.update(false), isTrue);
    visible = true;
    expect(await enable(), isTrue);
    held.last.revoke();
    held.last.revoke();
    expect(revoked, 1);
    expect(count, 3);
    await browser.update(false);
    expect(await enable(), isTrue);
    expect(count, 4);
    await browser.update(false);
    expect(revoked, 1);
  });
}
