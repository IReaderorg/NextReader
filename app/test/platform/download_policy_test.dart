import 'package:flutter/foundation.dart' show TargetPlatform, kIsWeb;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/app_services.dart';
import 'package:omnira/features/platform/platform_services.dart';
import 'package:omnira/features/platform/presentation/platform_settings_page.dart';
import 'package:omnira/l10n/app_strings.dart';

const _channel = MethodChannel('dev.omnira.app/notifications');
const _active = PlatformAutomationSettings(
  backgroundDownloadScheduling: true,
  backgroundSchedulingApproved: true,
);

final class _Store implements PlatformSettingsStore {
  _Store(this.current);

  PlatformAutomationSettings current;
  int loads = 0;
  bool unreadable = false;

  @override
  Future<PlatformAutomationSettings> load() async {
    loads++;
    if (unreadable) throw StateError('private-load-canary');
    return current;
  }

  @override
  Future<void> save(PlatformAutomationSettings settings) async {
    current = settings;
  }
}

final class _Device {
  bool supported = true;
  bool allowed = false;
  bool rejected = false;
  int probes = 0;
  final policies = <Map<Object?, Object?>>[];

  Future<Object?> handle(MethodCall call) async {
    switch (call.method) {
      case 'supportsDownloadScheduling':
        probes++;
        return supported;
      case 'downloadNotificationsAllowed':
        return allowed;
      case 'configureBackgroundPolicy':
        policies.add(call.arguments as Map<Object?, Object?>);
        if (rejected) throw PlatformException(code: 'private-save-canary');
        return true;
      case 'openNotificationSettings':
        return true;
      default:
        throw MissingPluginException();
    }
  }
}

Future<AppStrings> _mount(
  WidgetTester tester,
  _Store store,
  _Device device, {
  String language = 'en',
  double scale = 1,
}) async {
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(_channel, device.handle);
  addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
  final services = AppServices.create(platformSettings: store);
  addTearDown(services.dispose);
  await tester.pumpWidget(
    AppServicesScope(
      services: services,
      child: MaterialApp(
        locale: Locale(language),
        supportedLocales: AppStrings.supportedLocales,
        localizationsDelegates: AppStrings.delegates,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: const PlatformSettingsPage(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return tester.element(find.byType(PlatformSettingsPage)).l10n;
}

SwitchListTile _toggle(WidgetTester tester, String title) =>
    tester.widget<SwitchListTile>(find.widgetWithText(SwitchListTile, title));

Future<void> _press(WidgetTester tester, String title) async {
  final target = find.text(title);
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  final android = TargetPlatformVariant.only(TargetPlatform.android);

  testWidgets(
    'quiet hours can be saved twice without starting a permission request',
    (tester) async {
      final store = _Store(_active.copyWith(quietHoursEnabled: false));
      final device = _Device();
      final s = await _mount(tester, store, device, language: 'es');
      await _press(tester, s.optionsQuietHint);
      expect(store.current.quietHoursEnabled, isTrue);
      expect(find.text(s.optionsQuietStart), findsOneWidget);
      expect(find.text(s.optionsQuietEnd), findsOneWidget);
      expect(find.text(s.retry), findsNothing);
      await _press(tester, s.optionsQuietHint);
      expect(store.current.quietHoursEnabled, isFalse);
      expect(find.text(s.optionsQuietStart), findsNothing);
      expect(device.policies, isEmpty);
      expect(tester.takeException(), isNull);
    },
    variant: android,
  );

  testWidgets(
    'legacy scheduling never starts without a new opt-in',
    (tester) async {
      final store = _Store(
        const PlatformAutomationSettings(
          wifiOnlyDownloads: false,
          quietHoursEnabled: true,
          backgroundUpdateIntervalHours: 72,
        ),
      );
      final device = _Device();
      final s = await _mount(tester, store, device, language: 'es');
      expect(device.policies, isEmpty);
      expect(_toggle(tester, s.optionsSchedule).value, isFalse);
      expect(_toggle(tester, s.optionsWifi).onChanged, isNull);
      expect(_toggle(tester, s.optionsCharging).onChanged, isNull);
      expect(_toggle(tester, s.optionsBattery).onChanged, isNull);
      expect(find.text(s.optionsNewChapter), findsNothing);
      expect(find.text(s.optionsInterval(72)), findsNothing);
      expect(find.textContaining('datos móviles'), findsWidgets);

      await _press(tester, s.optionsSchedule);
      expect(device.policies.single['requestPermission'], isFalse);
      expect(device.policies.single['labels'], {
        'channel': s.downloads,
        'running': 'Descargando capítulos',
        'done': 'Descargas completadas',
        'pause': s.downloadPauseAll,
        'paused': s.downloadPausedAll,
        'resume': s.downloadResumeAll,
        'cancel': s.cancelDownload,
      });
      expect(store.current.backgroundSchedulingApproved, isTrue);
      expect(_toggle(tester, s.optionsSchedule).value, isTrue);
      expect(_toggle(tester, s.optionsWifi).value, isFalse);
      await _press(tester, s.optionsWifi);
      await _press(tester, s.optionsCharging);
      await _press(tester, s.optionsBattery);
      expect(store.current.wifiOnlyDownloads, isTrue);
      expect(store.current.chargingOnlyBackground, isTrue);
      expect(store.current.pauseOnLowBattery, isFalse);
      expect(store.current.quietHoursEnabled, isTrue);
      expect(store.current.backgroundUpdateIntervalHours, 72);
      await _press(tester, s.optionsSchedule);
      expect(store.current.backgroundDownloadScheduling, isFalse);
      expect(_toggle(tester, s.optionsWifi).onChanged, isNull);
      expect(
        device.policies.every((p) => p['requestPermission'] == false),
        isTrue,
      );
    },
    variant: android,
    skip: kIsWeb,
  );

  testWidgets(
    'Android permission refusal keeps queued work enabled and can recover',
    (tester) async {
      final store = _Store(_active);
      final device = _Device();
      final s = await _mount(tester, store, device);
      expect(_toggle(tester, s.optionsProgress).onChanged, isNull);
      expect(_toggle(tester, s.optionsComplete).onChanged, isNull);
      await _press(tester, 'Request notification permission');
      expect(device.policies.single['requestPermission'], isTrue);
      expect(_toggle(tester, s.optionsSchedule).value, isTrue);
      expect(_toggle(tester, s.optionsProgress).onChanged, isNull);

      await _press(tester, s.optionsAndroid);
      device.allowed = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(_toggle(tester, s.optionsProgress).onChanged, isNotNull);
      await _press(tester, s.optionsProgress);
      await _press(tester, s.optionsComplete);
      expect(store.current.downloadProgressNotifications, isFalse);
      expect(store.current.downloadCompleteNotifications, isFalse);
      expect(device.policies.last['requestPermission'], isFalse);
      expect(tester.takeException(), isNull);
    },
    variant: android,
    skip: kIsWeb,
  );

  testWidgets(
    'a missing Android scheduler never applies saved restrictions',
    (tester) async {
      final device = _Device()..supported = false;
      final store = _Store(_active);
      await _mount(tester, store, device);
      expect(device.probes, 1);
      expect(store.loads, 0);
      expect(device.policies, isEmpty);
      expect(find.byType(SwitchListTile), findsNothing);
      expect(find.text('Downloads can use mobile data'), findsOneWidget);
    },
    variant: android,
    skip: kIsWeb,
  );

  testWidgets(
    'failed loads and native rollback are private and retryable',
    (tester) async {
      final store = _Store(_active)..unreadable = true;
      final device = _Device();
      final s = await _mount(tester, store, device);
      expect(find.textContaining('private-load-canary'), findsNothing);
      expect(find.byType(SwitchListTile), findsNothing);
      store.unreadable = false;
      await _press(tester, s.retry);
      device.rejected = true;
      await _press(tester, s.optionsWifi);
      expect(find.textContaining('private-save-canary'), findsNothing);
      expect(store.current.wifiOnlyDownloads, isTrue);
      expect(device.policies, hasLength(1));
      device.rejected = false;
      await _press(tester, s.retry);
      expect(_toggle(tester, s.optionsWifi).value, isTrue);
      expect(device.policies, hasLength(1));
      expect(tester.takeException(), isNull);
    },
    variant: android,
    skip: kIsWeb,
  );

  testWidgets(
    'download constraints and blocked alerts fit narrow scaled RTL',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(340, 760));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final s = await _mount(
        tester,
        _Store(_active),
        _Device(),
        language: 'fa',
        scale: 1.5,
      );
      final title = find.text(s.optionsSchedule);
      expect(Directionality.of(tester.element(title)), TextDirection.rtl);
      expect(_toggle(tester, s.optionsWifi).onChanged, isNotNull);
      expect(_toggle(tester, s.optionsProgress).onChanged, isNull);
      expect(find.text('Request notification permission'), findsNothing);
      expect(tester.takeException(), isNull);
    },
    variant: android,
    skip: kIsWeb,
  );

  testWidgets(
    'desktop uses the manual path without an Android channel request',
    (tester) async {
      final device = _Device();
      final store = _Store(_active);
      final labels = await _mount(tester, store, device);
      final windows = AppServicesScope.bookWindowsOf(
        tester.element(find.byType(PlatformSettingsPage)),
      ).supported;
      expect(device.probes, 0);
      expect(store.loads, windows ? 1 : 0);
      expect(device.policies, isEmpty);
      expect(find.byType(SwitchListTile), findsNWidgets(windows ? 1 : 0));
      expect(find.text(labels.optionsSchedule), findsNothing);
      expect(
        find.text(labels.readerWindowHint),
        windows ? findsOneWidget : findsNothing,
      );
      expect(find.text('Downloads can use mobile data'), findsOneWidget);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );
}
