import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:omnira/features/platform/domain/operation_progress.dart';
import 'package:omnira/features/platform/domain/platform_settings.dart';

final class _FakePort implements OperationNotificationPort {
  _FakePort({this.supported = true});

  @override
  final bool supported;

  int permissionRequests = 0;
  final List<OperationNotice> shown = [];
  final List<String> cleared = [];
  int clearedAll = 0;

  @override
  Future<void> ensurePermission() async {
    permissionRequests++;
  }

  @override
  Future<void> show(OperationNotice notice) async {
    shown.add(notice);
  }

  @override
  Future<void> clear(String id) async {
    cleared.add(id);
  }

  @override
  Future<void> clearAll() async {
    clearedAll++;
  }
}

void main() {
  test(
    'notification buttons apply only to the live task and current phase',
    () async {
      final port = _FakePort();
      final tracker = OperationTracker(port);
      addTearDown(tracker.dispose);
      final pending = Completer<bool>();
      final calls = <String>[];
      final running = OperationControls(
        pause: (
          label: 'Pausa',
          run: () {
            calls.add('pause');
            return pending.future;
          },
        ),
        cancel: (
          label: 'Cancelar',
          run: () async {
            calls.add('cancel');
            return true;
          },
        ),
      );
      final paused = OperationControls(
        resume: (
          label: 'Seguir',
          run: () async {
            calls.add('resume');
            return true;
          },
        ),
      );
      OperationNotice notice(
        OperationControls controls,
        OperationStatus status,
      ) => OperationNotice(
        id: 'downloads',
        kind: OperationKind.download,
        status: status,
        channel: 'Descargas',
        title: 'Descargas',
        controls: controls,
      );
      await tracker.report(notice(running, OperationStatus.running));
      final payload = port.shown.single.toPayload();
      expect(payload['actions'], {'pause': 'Pausa', 'cancel': 'Cancelar'});
      final token = payload['controlId']! as String;
      expect(await tracker.handleAction('downloads', token, 'resume'), isFalse);
      final first = tracker.handleAction('downloads', token, 'pause');
      expect(await tracker.handleAction('downloads', token, 'cancel'), isFalse);
      pending.complete(true);
      expect(await first, isTrue);
      await tracker.report(notice(paused, OperationStatus.paused));
      expect(await tracker.handleAction('downloads', token, 'pause'), isFalse);
      final next = port.shown.last.toPayload()['controlId']! as String;
      expect(await tracker.handleAction('downloads', next, 'resume'), isTrue);
      await tracker.clear('downloads');
      expect(await tracker.handleAction('downloads', next, 'resume'), isFalse);
      expect(calls, ['pause', 'resume']);
    },
  );

  test(
    'a late settings read cannot repost an already cleared operation',
    () async {
      final settings = Completer<PlatformAutomationSettings>();
      final port = _FakePort();
      final tracker = OperationTracker(
        port,
        loadSettings: () => settings.future,
      );
      addTearDown(tracker.dispose);
      final earlier = tracker.report(
        const OperationNotice(
          id: 'import',
          kind: OperationKind.bookImport,
          status: OperationStatus.running,
          channel: 'Import',
          title: 'Import',
        ),
      );
      await tracker.clear('import');
      settings.complete(const PlatformAutomationSettings());
      await earlier;
      expect(port.shown, isEmpty);
    },
  );

  test('OperationNotice.toPayload clamps counts and flags indeterminate', () {
    const indeterminate = OperationNotice(
      id: 'backup',
      kind: OperationKind.backup,
      status: OperationStatus.running,
      channel: 'Backup',
      title: 'Creating backup',
    );
    expect(indeterminate.toPayload(), {
      'id': 'backup',
      'kind': 'backup',
      'status': 'running',
      'channel': 'Backup',
      'title': 'Creating backup',
      'detail': null,
      'completed': 0,
      'total': 0,
      'indeterminate': true,
      'notifyOnFinish': true,
    });

    const clamped = OperationNotice(
      id: 'downloads',
      kind: OperationKind.download,
      status: OperationStatus.running,
      channel: 'Downloads',
      title: 'Downloading chapters',
      detail: '15/10',
      completed: 15,
      total: 10,
    );
    expect(clamped.toPayload()['completed'], 10);
    expect(clamped.toPayload()['total'], 10);
    expect(clamped.toPayload()['indeterminate'], isFalse);
  });

  test(
    'OperationTracker throttles intermediate updates and flushes boundaries',
    () async {
      final port = _FakePort();
      var now = DateTime(2026, 12, 29, 12, 0, 0);
      final tracker = OperationTracker(
        port,
        clock: () => now,
        throttle: const Duration(milliseconds: 250),
      );
      addTearDown(tracker.dispose);

      OperationNotice step(int done) => OperationNotice(
        id: 'downloads',
        kind: OperationKind.download,
        status: OperationStatus.running,
        channel: 'Downloads',
        title: 'Downloading chapters',
        completed: done,
        total: 5,
      );

      await tracker.report(step(0));
      now = now.add(const Duration(milliseconds: 50));
      await tracker.report(step(1)); // throttled
      now = now.add(const Duration(milliseconds: 50));
      await tracker.report(step(2)); // throttled
      now = now.add(const Duration(milliseconds: 200));
      await tracker.report(step(3)); // >250ms since step(0), delivered
      now = now.add(const Duration(milliseconds: 50));
      await tracker.report(step(5)); // boundary (done == total), delivered

      expect(port.permissionRequests, 1);
      expect(port.shown.map((e) => e.completed), [0, 3, 5]);
      expect(tracker.active.single.completed, 5);

      await tracker.report(
        const OperationNotice(
          id: 'downloads',
          kind: OperationKind.download,
          status: OperationStatus.completed,
          channel: 'Downloads',
          title: 'Downloads complete',
        ),
      );
      expect(tracker.active, isEmpty);
      expect(port.shown.last.status, OperationStatus.completed);
    },
  );

  test(
    'OperationTracker respects quiet hours and notification preferences',
    () async {
      final port = _FakePort();
      var settings = const PlatformAutomationSettings(
        quietHoursEnabled: true,
        quietStartHour: 22,
        quietEndHour: 8,
      );
      var now = DateTime(2026, 12, 29, 23, 0, 0);
      final tracker = OperationTracker(
        port,
        loadSettings: () async => settings,
        clock: () => now,
      );
      addTearDown(tracker.dispose);

      await tracker.report(
        const OperationNotice(
          id: 'library_update',
          kind: OperationKind.libraryUpdate,
          status: OperationStatus.running,
          channel: 'Updates',
          title: 'Updates',
        ),
      );
      expect(port.shown, isEmpty);
      expect(tracker.active, hasLength(1));

      // Move outside quiet hours; progress notifications now show.
      now = DateTime(2026, 12, 30, 10, 0, 0);
      await tracker.report(
        const OperationNotice(
          id: 'library_update',
          kind: OperationKind.libraryUpdate,
          status: OperationStatus.running,
          channel: 'Updates',
          title: 'Updates',
          completed: 2,
          total: 4,
        ),
      );
      expect(port.shown, hasLength(1));

      // Disable completion alerts: completion clears instead of posting alert.
      settings = settings.copyWith(downloadCompleteNotifications: false);
      tracker.invalidateSettings();
      await tracker.report(
        const OperationNotice(
          id: 'library_update',
          kind: OperationKind.libraryUpdate,
          status: OperationStatus.completed,
          channel: 'Updates',
          title: 'Library update finished',
        ),
      );
      expect(port.shown, hasLength(1));
      expect(port.cleared, ['library_update']);
    },
  );

  test(
    'OperationTracker.track reports running, completed, cancelled, and failed',
    () async {
      final port = _FakePort();
      final tracker = OperationTracker(port, throttle: Duration.zero);
      addTearDown(tracker.dispose);

      final result = await tracker.track<int>(
        id: 'import',
        kind: OperationKind.bookImport,
        channel: 'Import',
        runningTitle: 'Importing',
        doneTitle: 'Import done',
        run: (progress) async {
          progress(completed: 1, total: 2, detail: '1/2');
          return 2;
        },
      );
      expect(result, 2);
      expect(port.shown.map((e) => e.status), [
        OperationStatus.running,
        OperationStatus.running,
        OperationStatus.completed,
      ]);

      await tracker.track<bool>(
        id: 'backup',
        kind: OperationKind.backup,
        channel: 'Backup',
        runningTitle: 'Creating backup',
        doneTitle: 'Backup saved',
        wasCancelled: (saved) => !saved,
        run: (_) async => false,
      );
      expect(port.cleared, contains('backup'));

      await expectLater(
        tracker.track<void>(
          id: 'restore',
          kind: OperationKind.restore,
          channel: 'Backup',
          runningTitle: 'Restoring',
          doneTitle: 'Restored',
          failedTitle: 'Restore failed',
          run: (_) async => throw StateError('corrupt'),
        ),
        throwsStateError,
      );
      expect(port.shown.last.status, OperationStatus.failed);
      expect(port.shown.last.title, 'Restore failed');

      final unsupported = _FakePort(supported: false);
      final quietTracker = OperationTracker(unsupported);
      addTearDown(quietTracker.dispose);
      await quietTracker.report(
        const OperationNotice(
          id: 'backup',
          kind: OperationKind.backup,
          status: OperationStatus.running,
          channel: 'Backup',
          title: 'Creating backup',
        ),
      );
      expect(unsupported.shown, isEmpty);
      expect(quietTracker.active, hasLength(1));
    },
  );
}
