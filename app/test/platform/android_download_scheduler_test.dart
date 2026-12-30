import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnira/features/platform/data/platform_services_impl.dart';
import 'package:omnira/features/platform/domain/platform_settings.dart';

final class _Store implements PlatformSettingsStore {
  PlatformAutomationSettings value = const PlatformAutomationSettings();
  bool fail = false;

  @override
  Future<PlatformAutomationSettings> load() async => value;

  @override
  Future<void> save(PlatformAutomationSettings settings) async {
    if (fail) throw StateError('storage');
    value = settings;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const adapter = PlatformNotificationBridge();
  const channel = MethodChannel('dev.omnira.app/notifications');
  const manual = PlatformAutomationSettings();
  const accepted = PlatformAutomationSettings(
    backgroundSchedulingApproved: true,
  );
  const labels = (
    channel: 'Descargas',
    running: 'Descargando capítulos',
    done: 'Descargas completas',
    pause: 'Pausar todo',
    paused: 'Pausadas',
    resume: 'Reanudar',
    cancel: 'Cancelar',
  );
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  test('legacy true is not authorization for a persistent worker', () {
    final legacy = PlatformAutomationSettings.fromJson({
      'backgroundDownloadScheduling': true,
      'backgroundSchedulingApproved': 'true',
    });
    expect(legacy.backgroundSchedulingApproved, isFalse);
    expect(
      PlatformAutomationSettings.fromJson(accepted.toJson())
          .backgroundSchedulingApproved,
      isTrue,
    );
    expect(
      accepted.copyWith(wifiOnlyDownloads: false).backgroundSchedulingApproved,
      isTrue,
    );
  });

  test(
    'only explicit approval arms the native policy with localized labels',
    () async {
      final store = _Store();
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return call.method != 'downloadNotificationsAllowed';
      });
      expect(await adapter.supportsDownloadScheduling(), isTrue);
      expect(await adapter.downloadNotificationsAllowed(), isFalse);
      await adapter.applyDownloadSettings(
        store,
        manual,
        accepted,
        labels: labels,
      );
      final activation = calls.last.arguments as Map<Object?, Object?>;
      expect(activation['grantScheduling'], isTrue);
      final sent = activation['labels'] as Map<Object?, Object?>;
      expect(sent['running'], labels.running);
      expect(sent['resume'], labels.resume);
      expect(sent['cancel'], labels.cancel);
      expect(activation['wifiOnlyDownloads'], isTrue);
      await adapter.applyDownloadSettings(
        store,
        accepted,
        accepted,
        labels: labels,
        requestPermission: true,
      );
      final updated = calls.last.arguments as Map<Object?, Object?>;
      expect(updated['requestPermission'], isTrue);
      expect(updated['grantScheduling'], isFalse);
      expect(await adapter.scheduleDownloadQueue(), isTrue);
      expect(calls.last.method, 'scheduleDownloadQueue');
      expect(calls.last.arguments, isNull);
    },
  );

  test(
    'failed native enrollment rolls back and storage failure never arms',
    () async {
      final store = _Store();
      var calls = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls++;
        throw PlatformException(code: 'downloads.busy');
      });
      Future<void> enable() => adapter.applyDownloadSettings(
        store,
        manual,
        accepted,
        labels: labels,
      );
      await expectLater(enable(), throwsA(isA<PlatformException>()));
      expect(store.value.backgroundSchedulingApproved, isFalse);
      store.fail = true;
      await expectLater(enable(), throwsStateError);
      expect(calls, 1);
      await expectLater(
        adapter.scheduleDownloadQueue(),
        throwsA(isA<PlatformException>()),
      );
    },
  );

  test(
    'missing host and ambiguous replies cannot permit unrestricted dispatch',
    () async {
      expect(await adapter.supportsDownloadScheduling(), isFalse);
      expect(await adapter.downloadNotificationsAllowed(), isFalse);
      await expectLater(
        adapter.scheduleDownloadQueue(),
        throwsA(isA<MissingPluginException>()),
      );
      messenger.setMockMethodCallHandler(channel, (_) async => null);
      await expectLater(adapter.scheduleDownloadQueue(), throwsStateError);
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      expect(await adapter.scheduleDownloadQueue(), isFalse);
    },
  );
}
