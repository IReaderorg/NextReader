import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/chapter_body.dart' show ReadingScope;
import 'package:omnira/features/more/app_updates.dart';
import 'package:omnira/features/more/presentation/info_pages.dart';
import 'package:omnira/features/more/presentation/more_page.dart';
import 'package:omnira/features/statistics/reading_activity.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/preview.dart';
import 'package:omnira/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Releases implements AppUpdates {
  _Releases({this.version = '2.0.0', this.notes = 'Release notes fixture'});

  final String version;
  final String notes;
  final checks = <String>[];
  Completer<void>? pending;

  @override
  Future<StableRelease> check(
    String installed, {
    required bool approved,
  }) async {
    expect(approved, isTrue);
    checks.add(installed);
    await pending?.future;
    return (version: version, notes: notes, updateAvailable: true);
  }
}

class _Installer implements AppInstaller {
  _Installer([
    this.target = InstallTarget.android,
    this.installPermission = true,
  ]);
  @override
  final InstallTarget target;
  final downloads = <_Transfer>[];
  final prunedVersions = <String>[];
  bool installPermission;
  int settings = 0;

  @override
  Future<String> installedVersion(String fallback) async => '1.4.0';

  @override
  Future<bool> canInstallPackages() async => installPermission;

  @override
  Future<void> pruneStalePackages(String installed) async {
    prunedVersions.add(installed);
  }

  @override
  UpdateTransfer start({required String installed, required String version}) {
    expect(installed, '1.4.0');
    expect(version, '2.0.0');
    final download = _Transfer();
    downloads.add(download);
    return download;
  }

  @override
  Future<void> openSettings() async {
    settings++;
  }
}

class _Transfer implements UpdateTransfer {
  final verification = Completer<void>();
  final _progress = StreamController<UpdateProgress>.broadcast();
  UpdateProgress? _latest;
  int installs = 0;
  bool discarded = false;
  PackageIssue? failure;
  String? folder;

  @override
  Future<void> get verified => verification.future;

  @override
  Stream<UpdateProgress> get progress => _progress.stream;

  @override
  UpdateProgress? get latestProgress => _latest;

  void emitProgress(UpdateProgress next) {
    _latest = next;
    if (!_progress.isClosed) _progress.add(next);
  }

  @override
  Future<String?> install({required bool Function() isCurrent}) async {
    expectSync(isCurrent(), isTrue);
    expectSync(verification.isCompleted, isTrue);
    expectSync(discarded, isFalse);
    installs++;
    if (failure case final issue?) throw issue;
    return folder;
  }

  @override
  Future<void> discard() async {
    discarded = true;
    if (!_progress.isClosed) unawaited(_progress.close());
  }
}

Future<ReadingPreferences> _preferences([
  Map<String, Object> data = const {},
]) async {
  SharedPreferences.setMockInitialValues(data);
  return ReadingPreferences(
    await SharedPreferences.getInstance(),
    restoreFont: false,
  );
}

Future<AppStrings> _start(
  WidgetTester tester,
  ReadingPreferences prefs,
  _Releases updates,
  _Installer installer, {
  bool manual = false,
  bool rtl = false,
}) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await tester.pumpWidget(
    ReadingScope(
      preferences: prefs,
      child: MaterialApp(
        locale: Locale(rtl ? 'ar' : 'en'),
        localizationsDelegates: AppStrings.delegates,
        supportedLocales: AppStrings.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(rtl ? 2 : 1)),
          child: child!,
        ),
        home: manual
            ? AboutPage(updates: updates, installer: installer)
            : AppUpdateNotice(
                updates: updates,
                installer: installer,
                child: const Scaffold(),
              ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return tester.element(find.byType(Scaffold).first).l10n;
}

Future<void> _tap(WidgetTester tester, String label) async {
  final button = find.text(label).last;
  await tester.ensureVisible(button);
  await tester.pump();
  await tester.tap(button);
  await tester.pump();
}

void main() {
  testWidgets(
    'a different Android signing identity leaves only manual recovery',
    (tester) async {
      final installer = _Installer();
      final s = await _start(
        tester,
        await _preferences(),
        _Releases(),
        installer,
      );
      await _tap(tester, s.updaterReview);
      await tester.pumpAndSettle();
      await _tap(tester, s.download);
      final transfer = installer.downloads.single;
      transfer.verification.complete();
      await tester.pumpAndSettle();
      transfer.failure = PackageIssue.incompatible;
      await _tap(tester, s.install);
      await tester.pumpAndSettle();
      expect(find.text(s.updaterIncompatible), findsOneWidget);
      expect(find.text(s.install), findsNothing);
      expect(find.text(s.retry), findsNothing);
      expect(find.text(s.aboutReleases), findsOneWidget);
      expect(transfer.discarded, isTrue);
      expect(installer.settings, 0);
    },
  );

  testWidgets('turning off checks retires an in-flight automatic update', (
    tester,
  ) async {
    final prefs = await _preferences();
    final installer = _Installer();
    final s = await _start(tester, prefs, _Releases(), installer);
    await _tap(tester, s.updaterReview);
    await tester.pumpAndSettle();
    await _tap(tester, s.download);
    final transfer = installer.downloads.single;
    await prefs.saveAppUpdater(false, notices: false);
    await tester.pump();
    expect(transfer.discarded, isTrue);
    transfer.verification.complete();
    await tester.pumpAndSettle();
    expect(find.text(s.install), findsNothing);
    expect(find.text(s.download), findsNothing);
    expect(find.text(s.cancelled), findsOneWidget);
    expect(find.text(s.updaterCancelled), findsNothing);
    expect(find.text(s.updaterDownloadAndroid), findsNothing);
    expect(transfer.installs, 0);
    expect(
      (await SharedPreferences.getInstance()).getBool('appUpdater.v1'),
      isFalse,
    );
    await _tap(tester, s.close);
    await tester.pumpAndSettle();
  });

  testWidgets(
    'Windows folder dismissal and collisions never imply a portable install',
    (tester) async {
      final installer = _Installer(InstallTarget.windows);
      final s = await _start(
        tester,
        await _preferences(),
        _Releases(),
        installer,
      );
      await _tap(tester, s.updaterReview);
      await tester.pumpAndSettle();
      await _tap(tester, s.download);
      final transfer = installer.downloads.single;
      transfer.verification.complete();
      await tester.pumpAndSettle();
      expect(find.text(s.updaterInstallWindows), findsOneWidget);
      transfer.failure = PackageIssue.dismissed;
      await _tap(tester, s.install);
      await tester.pumpAndSettle();
      expect(find.text(s.updaterPortableReady), findsNothing);
      transfer.failure = PackageIssue.exists;
      await _tap(tester, s.install);
      await tester.pumpAndSettle();
      expect(find.text(s.updaterExists), findsOneWidget);
      expect(transfer.discarded, isFalse);
      transfer.failure = null;
      transfer.folder = 'Omnira-v2.0.0';
      await _tap(tester, s.install);
      await tester.pumpAndSettle();
      expect(find.text(s.updaterPortableReady), findsOneWidget);
      expect(find.text('Omnira-v2.0.0'), findsOneWidget);
      expect(transfer.discarded, isTrue);
      expect(installer.downloads, hasLength(1));
    },
  );

  testWidgets(
    'default launch checks once and a download never installs by itself',
    (tester) async {
      final prefs = await _preferences();
      final updates = _Releases();
      final installer = _Installer();
      final s = await _start(tester, prefs, updates, installer);
      expect(prefs.appUpdater, isTrue);
      expect(updates.checks, ['1.4.0']);
      expect(find.text(s.appUpdateAvailable('2.0.0')), findsOneWidget);
      await _tap(tester, s.updaterReview);
      await tester.pumpAndSettle();
      expect(find.text('Release notes fixture'), findsOneWidget);
      expect(find.text(s.appUpdateVersions('1.4.0', '2.0.0')), findsOneWidget);
      expect(installer.downloads, isEmpty);
      expect(find.text(s.install), findsNothing);
      await _tap(tester, s.download);
      final transfer = installer.downloads.single;
      expect(find.text(s.install), findsNothing);
      transfer.verification.complete();
      await tester.pumpAndSettle();
      expect(transfer.installs, 0);
      transfer.failure = PackageIssue.permission;
      await _tap(tester, s.install);
      await tester.pumpAndSettle();
      expect(find.text(s.updaterPermission), findsOneWidget);
      expect(installer.settings, 0);
      await _tap(tester, s.settings);
      await tester.pumpAndSettle();
      expect(installer.settings, 1);
      expect(transfer.installs, 1);
      transfer.failure = null;
      await _tap(tester, s.install);
      await tester.pumpAndSettle();
      expect(transfer.installs, 2);
      expect(find.text(s.updaterConfirmAndroid), findsOneWidget);
      await _tap(tester, s.close);
      await tester.pumpAndSettle();
      expect(transfer.discarded, isTrue);
      expect(updates.checks, hasLength(1));
      final reopened = ReadingPreferences(
        await SharedPreferences.getInstance(),
        restoreFont: false,
      );
      expect(await reopened.reserveReleaseCheck(), isFalse);
    },
  );

  testWidgets(
    'opt-outs, invalid preferences, and private browsing suppress automatic checks',
    (tester) async {
      for (final data in <Map<String, Object>>[
        {'appUpdater.v1': false},
        {'appUpdateNotices.v1': false},
        {'appUpdater.v1': 'malformed'},
        {'incognito': true},
      ]) {
        final updates = _Releases();
        final prefs = await _preferences(data);
        await _start(tester, prefs, updates, _Installer());
        expect(updates.checks, isEmpty);
        expect(
          (await SharedPreferences.getInstance()).containsKey(
            'appUpdateNextCheck.v1',
          ),
          isFalse,
        );
        await tester.pumpWidget(const SizedBox.shrink());
      }
    },
  );

  testWidgets(
    'a failed signature cannot enable install and Back retires a late retry',
    (tester) async {
      final installer = _Installer();
      final s = await _start(
        tester,
        await _preferences(),
        _Releases(),
        installer,
      );
      await _tap(tester, s.updaterReview);
      await tester.pumpAndSettle();
      await _tap(tester, s.download);
      final first = installer.downloads.single;
      first.verification.completeError(PackageIssue.signature);
      await tester.pumpAndSettle();
      expect(find.text(s.updaterUntrusted), findsOneWidget);
      expect(find.text(s.install), findsNothing);
      expect(first.discarded, isTrue);
      await _tap(tester, s.retry);
      final retry = installer.downloads.last;
      expect(identical(first, retry), isFalse);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(retry.discarded, isTrue);
      retry.verification.complete();
      await tester.pumpAndSettle();
      expect(retry.installs, 0);
      expect(find.byType(AlertDialog), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'About keeps explicit checks available on a sideloaded iOS build',
    (tester) async {
      final prefs = await _preferences({'appUpdater.v1': false});
      final installer = _Installer(InstallTarget.ios);
      final updates = _Releases();
      final s = await _start(tester, prefs, updates, installer, manual: true);
      await _tap(tester, s.checkForUpdates);
      await tester.pumpAndSettle();
      expect(updates.checks, isEmpty);
      expect(find.text(s.appUpdateConsent), findsOneWidget);
      await _tap(tester, s.continueAction);
      await tester.pumpAndSettle();
      expect(updates.checks, ['1.4.0']);
      expect(prefs.appUpdater, isFalse);
      expect(find.text(s.updaterIos), findsOneWidget);
      expect(find.text(s.download), findsNothing);
      expect(find.text(s.install), findsNothing);
      expect(installer.downloads, isEmpty);
    },
  );

  testWidgets('dismissing one-time consent never contacts the service', (
    tester,
  ) async {
    final prefs = await _preferences({'appUpdateNotices.v1': false});
    final updates = _Releases();
    final s = await _start(tester, prefs, updates, _Installer(), manual: true);
    await _tap(tester, s.checkForUpdates);
    await tester.pumpAndSettle();
    expect(updates.checks, isEmpty);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(updates.checks, isEmpty);
    await _tap(tester, s.checkForUpdates);
    await tester.pumpAndSettle();
    await _tap(tester, s.continueAction);
    await tester.pumpAndSettle();
    await _tap(tester, s.close);
    await tester.pumpAndSettle();
    await _tap(tester, s.checkForUpdates);
    await tester.pumpAndSettle();
    await _tap(tester, s.cancel);
    await tester.pumpAndSettle();
    expect(updates.checks, ['1.4.0']);
    expect(prefs.appUpdateNotices, isFalse);
    expect(await prefs.reserveReleaseCheck(), isTrue);
  });

  testWidgets('About joins a pending launch check without a second prompt', (
    tester,
  ) async {
    final updates = _Releases()..pending = Completer<void>();
    final installer = _Installer();
    final s = await _start(tester, await _preferences(), updates, installer);
    expect(updates.checks, ['1.4.0']);
    unawaited(
      tester
          .state<NavigatorState>(find.byType(Navigator))
          .push<void>(
            MaterialPageRoute(
              builder: (_) => AboutPage(updates: updates, installer: installer),
            ),
          ),
    );
    await tester.pumpAndSettle();
    await _tap(tester, s.checkForUpdates);
    await tester.pumpAndSettle();
    expect(updates.checks, ['1.4.0']);
    updates.pending!.complete();
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    await _tap(tester, s.close);
    await tester.pumpAndSettle();
    await _tap(tester, s.checkForUpdates);
    await tester.pumpAndSettle();
    expect(updates.checks, ['1.4.0', '1.4.0']);
    expect(installer.downloads, isEmpty);
  });

  testWidgets('a backgrounded About check cannot surface a late offer', (
    tester,
  ) async {
    final updates = _Releases()..pending = Completer<void>();
    final s = await _start(
      tester,
      await _preferences(),
      updates,
      _Installer(),
      manual: true,
    );
    await _tap(tester, s.checkForUpdates);
    await tester.pumpAndSettle();
    expect(updates.checks, hasLength(1));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    updates.pending!.complete();
    await tester.pumpAndSettle();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text(s.appUpdateVersions('1.4.0', '2.0.0')), findsNothing);
    await _tap(tester, s.checkForUpdates);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
  });

  testWidgets('opting out during an About check suppresses its result', (
    tester,
  ) async {
    final prefs = await _preferences();
    final updates = _Releases()..pending = Completer<void>();
    final s = await _start(tester, prefs, updates, _Installer(), manual: true);
    await _tap(tester, s.checkForUpdates);
    await tester.pumpAndSettle();
    expect(updates.checks, hasLength(1));
    await prefs.saveAppUpdater(false, notices: false);
    updates.pending!.complete();
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text(s.appUpdateVersions('1.4.0', '2.0.0')), findsNothing);
    await _tap(tester, s.checkForUpdates);
    await tester.pumpAndSettle();
    expect(find.text(s.appUpdateConsent), findsOneWidget);
    expect(updates.checks, hasLength(1));
  });

  testWidgets('a large RTL notice opens on a narrow phone and skip persists', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final s = await _start(
      tester,
      await _preferences(),
      _Releases(),
      _Installer(),
      rtl: true,
    );
    await _tap(tester, s.updaterReview);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await _tap(tester, s.updaterSkip);
    await tester.pumpAndSettle();
    final prefs = ReadingPreferences(
      await SharedPreferences.getInstance(),
      restoreFont: false,
    );
    expect(prefs.acceptsRelease('2.0.0'), isFalse);
    expect(prefs.acceptsRelease('2.0.1'), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'returning from Android permission settings auto-launches install without redownload',
    (tester) async {
      final installer = _Installer(InstallTarget.android, false);
      final s = await _start(
        tester,
        await _preferences(),
        _Releases(),
        installer,
      );
      await _tap(tester, s.updaterReview);
      await tester.pumpAndSettle();

      // 3-step flow is visible before permission is granted.
      expect(find.text('2. ${s.updaterStepAllow}'), findsOneWidget);
      expect(find.text('3. ${s.install}'), findsOneWidget);

      await _tap(tester, s.download);
      final transfer = installer.downloads.single;
      transfer.emitProgress((
        receivedBytes: 12 * 1024 * 1024,
        totalBytes: 24 * 1024 * 1024,
        cached: false,
      ));
      await tester.pump();
      expect(
        find.text(s.updaterDownloadingProgress('50', '12.0 MB', '24.0 MB')),
        findsOneWidget,
      );

      // Completing verification with permission still missing surfaces Settings immediately.
      transfer.verification.complete();
      await tester.pumpAndSettle();
      expect(find.text(s.updaterPermission), findsOneWidget);
      expect(find.text(s.settings), findsOneWidget);
      expect(transfer.discarded, isFalse);

      // Returning without enabling permission keeps the APK and Settings prompt.
      await _tap(tester, s.settings);
      await tester.pumpAndSettle();
      expect(installer.settings, 1);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle(const Duration(milliseconds: 400));
      expect(find.text(s.updaterPermission), findsOneWidget);
      expect(transfer.installs, 0);
      expect(transfer.discarded, isFalse);

      // Returning after granting permission auto-launches Android's installer
      // without redownloading the APK.
      await _tap(tester, s.settings);
      await tester.pumpAndSettle();
      expect(installer.settings, 2);
      installer.installPermission = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(installer.downloads, hasLength(1));
      expect(transfer.installs, 1);
      expect(find.text(s.updaterConfirmAndroid), findsOneWidget);
    },
  );

  testWidgets(
    'cached download notice and formatted Markdown release notes render cleanly',
    (tester) async {
      final installer = _Installer();
      final s = await _start(
        tester,
        await _preferences(),
        _Releases(
          notes: '## Highlights\n- **Faster** chapter loading\n- Added `cover_cache` cleanup\n1. Check [release details](https://example.com)\n> Notes stay local',
        ),
        installer,
      );
      await _tap(tester, s.updaterReview);
      await tester.pumpAndSettle();

      // Raw markdown markers are stripped and formatted cleanly.
      expect(find.textContaining('## Highlights'), findsNothing);
      expect(find.textContaining('**Faster**'), findsNothing);
      expect(find.text('Highlights'), findsOneWidget);
      expect(find.textContaining('Faster chapter loading'), findsOneWidget);
      expect(find.textContaining('Added cover_cache cleanup'), findsOneWidget);
      expect(find.textContaining('Check release details'), findsOneWidget);
      expect(find.textContaining('Notes stay local'), findsOneWidget);

      await _tap(tester, s.download);
      final transfer = installer.downloads.single;
      transfer.emitProgress((
        receivedBytes: 24 * 1024 * 1024,
        totalBytes: 24 * 1024 * 1024,
        cached: true,
      ));
      transfer.verification.complete();
      await tester.pumpAndSettle();
      expect(find.text(s.updaterCachedVerified), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'download speed displays in MB/s and Cancel confirms before stopping an active download',
    (tester) async {
      final installer = _Installer();
      final s = await _start(
        tester,
        await _preferences(),
        _Releases(),
        installer,
      );
      await _tap(tester, s.updaterReview);
      await tester.pumpAndSettle();
      await _tap(tester, s.download);
      final transfer = installer.downloads.single;

      // Advance frame clock by 1s and emit 4 MB downloaded => 4.0 MB/s.
      await tester.pump(const Duration(seconds: 1));
      transfer.emitProgress((
        receivedBytes: 4 * 1024 * 1024,
        totalBytes: 20 * 1024 * 1024,
        cached: false,
      ));
      await tester.pump();
      expect(
        find.text(
          s.updaterDownloadingProgressSpeed(
            '20',
            '4.0 MB',
            '20.0 MB',
            '4.0 MB/s',
          ),
        ),
        findsOneWidget,
      );

      // Tapping Cancel asks for confirmation; dismissing keeps downloading.
      await _tap(tester, s.cancel);
      await tester.pump();
      expect(find.text(s.updaterCancelTitle), findsOneWidget);
      expect(transfer.discarded, isFalse);

      // Dismiss confirmation dialog by tapping its Cancel button.
      await _tap(tester, s.cancel);
      await tester.pump();
      expect(find.text(s.updaterCancelTitle), findsNothing);
      expect(transfer.discarded, isFalse);

      // Tapping Cancel again and confirming stops and discards the download.
      await _tap(tester, s.cancel);
      await tester.pump();
      await _tap(tester, s.updaterCancelAction);
      await tester.pumpAndSettle();
      expect(transfer.discarded, isTrue);
      expect(find.byType(AlertDialog), findsNothing);
    },
  );

  testWidgets(
    'MorePage surfaces a one-tap update badge next to About after Home banner is dismissed and clears on skip',
    (tester) async {
      final prefs = await _preferences();
      final installer = _Installer();
      final s = await _start(tester, prefs, _Releases(), installer);

      // Auto-check pruned stale packages and recorded the detected update.
      expect(installer.prunedVersions, ['1.4.0']);
      expect(appUpdateBadgeFor(prefs).value?.release.version, '2.0.0');

      // Dismiss the Home banner; badge persists for MorePage.
      await tester.tap(find.byTooltip(s.close));
      await tester.pumpAndSettle();
      expect(appUpdateBadgeFor(prefs).value?.release.version, '2.0.0');

      // Render MorePage and verify the one-tap badge appears next to About.
      await tester.pumpWidget(
        ReadingScope(
          preferences: prefs,
          child: StatisticsScope(
            activity: null,
            child: MaterialApp(
              localizationsDelegates: AppStrings.delegates,
              supportedLocales: AppStrings.supportedLocales,
              home: Scaffold(
                body: MorePage(
                  library: PreviewLibrary(),
                  settings: prefs,
                  onChanged: () {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final badgeFinder = find.text(s.updaterBadge('2.0.0'));
      await tester.scrollUntilVisible(badgeFinder, 250);
      await tester.ensureVisible(badgeFinder);
      await tester.pumpAndSettle();
      expect(badgeFinder, findsOneWidget);

      // Tapping the badge opens the update dialog directly without entering About.
      await tester.tap(badgeFinder);
      await tester.pumpAndSettle();
      expect(find.text(s.appUpdateAvailable('2.0.0')), findsOneWidget);

      // Choosing "Remind me in 7 days" clears the badge immediately.
      await _tap(tester, s.updaterLater);
      await tester.pumpAndSettle();
      expect(appUpdateBadgeFor(prefs).value, isNull);
      expect(find.text(s.updaterBadge('2.0.0')), findsNothing);
    },
  );

  test(
    'version helpers resolve stale manifests and reject matching releases',
    () {
      expect(resolveInstalledAppVersion('0.1.0', '1.0.3'), '1.0.3');
      expect(resolveInstalledAppVersion('0.1.0+1', '1.0.3'), '1.0.3');
      expect(resolveInstalledAppVersion('1.0.2', '1.0.0'), '1.0.2');
      expect(resolveInstalledAppVersion('1.0.3', '1.0.3'), '1.0.3');
      expect(resolveInstalledAppVersion('1.0.3+5', '1.0.3'), '1.0.3+5');

      expect(
        isNewerAppVersion(installed: '1.0.3', candidate: '1.0.3'),
        isFalse,
      );
      expect(
        isNewerAppVersion(installed: '1.0.3+5', candidate: '1.0.3'),
        isFalse,
      );
      expect(
        isNewerAppVersion(installed: '1.0.3.5', candidate: '1.0.3'),
        isFalse,
      );
      expect(
        isNewerAppVersion(installed: '1.0.4', candidate: '1.0.3'),
        isFalse,
      );
      expect(isNewerAppVersion(installed: '1.0.2', candidate: '1.0.3'), isTrue);
    },
  );

  testWidgets(
    'AppUpdateNotice suppresses banner and badge when release matches installed version',
    (tester) async {
      final prefs = await _preferences();
      final installer = _Installer();
      final sameVersion = _Releases(version: '1.4.0');
      final s = await _start(tester, prefs, sameVersion, installer);

      expect(find.text(s.appUpdateAvailable('1.4.0')), findsNothing);
      expect(appUpdateBadgeFor(prefs).value, isNull);
    },
  );
}
