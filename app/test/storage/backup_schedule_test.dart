import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/platform/backup_schedule.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dev.nextreader.app/folders');
  const plan = (hours: 24, maximum: 5, covers: true);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.android);
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(channel, null);
  });

  test(
    'restore revokes first, cannot enroll while applying, and never resumes',
    () async {
      final calls = <String>[];
      final started = Completer<void>();
      final done = Completer<void>();
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return true;
      });
      final result = platformBackupSchedule.duringRestore(() async {
        expect(calls, ['revokeBackups']);
        started.complete();
        await done.future;
        return 42;
      });
      await started.future;
      await expectLater(
        platformBackupSchedule.approve(plan),
        throwsA(isA<StateError>()),
      );
      done.complete();
      expect(await result, 42);
      expect(calls, ['revokeBackups']);
    },
    skip: kIsWeb,
  );

  test(
    'revocation errors prevent restore, other platforms need no grant',
    () async {
      messenger.setMockMethodCallHandler(channel, (call) async => false);
      await expectLater(
        platformBackupSchedule.duringRestore(() async => fail('unsafe')),
        throwsA(isA<StateError>()),
      );
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      expect(await platformBackupSchedule.status(), isNull);
      expect(await platformBackupSchedule.duringRestore(() async => 42), 42);
    },
    skip: kIsWeb,
  );

  test('a browser never offers Android backup scheduling', () async {
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => fail('platform call'),
    );
    expect(await platformBackupSchedule.status(), isNull);
    expect(await platformBackupSchedule.duringRestore(() async => 42), 42);
  }, skip: !kIsWeb);
}
