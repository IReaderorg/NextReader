import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart' show ReadingScope;
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/library/presentation/backup_page.dart';
import 'package:nextreader/features/security/domain/app_lock.dart';
import 'package:nextreader/features/security/presentation/privacy_gate.dart';
import 'package:nextreader/features/security/security_controller.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/settings.dart' show ReadingPreferences;

import 'security/session_case.dart' show TestVault, TestVerifier;

final class _Archive implements BackupRepository, LegacyTextRecovery {
  final reading = Completer<void>();
  final saving = Completer<void>();
  final decisions = <bool>[];
  int changes = 0, writes = 0;
  bool fail = false;

  Future<T?> _run<T>(Future<bool> Function(T) approve, T report) async {
    await reading.future;
    final answer = await approve(report);
    decisions.add(answer);
    if (!answer) return null;
    await saving.future;
    if (fail) throw StateError('private archive');
    writes++;
    return report;
  }

  @override
  Future<bool> backup({bool Function()? stillApproved}) async {
    await reading.future;
    if (stillApproved?.call() == false) return false;
    writes++;
    return true;
  }

  @override
  Future<BackupReport?> restore(Future<bool> Function(BackupReport) approve) =>
      _run(approve, const (
        added: 2,
        duplicates: 1,
        unavailable: 0,
        quotes: 0,
        reviews: 0,
        translations: 0,
        warnings: [],
      ));

  @override
  Future<LegacyRecovery?> recoverLegacyText(
    Future<bool> Function(LegacyRecovery) approve,
  ) => _run(approve, (books: 2, chapters: 12));
}

final class _Flow {
  _Flow(this.tester, this.legacy);
  final WidgetTester tester;
  final bool legacy;
  final archive = _Archive();
  late final source = ValueNotifier(archive);
  Duration elapsed = Duration.zero;
  SecurityController controller() => SecurityController(
    AppLock(TestVault(), TestVerifier(), clock: () => elapsed),
    protect: (_) async => true,
    authenticate: (_) async => false,
    supportsDevice: () async => false,
  );
  late final security = controller();
  late final owner = ValueNotifier(security);
  late final NavigatorState navigator;
  late final AppStrings strings;

  Future<void> start({
    LockDelay? delay = LockDelay.immediate,
    bool exporting = false,
    ReadingPreferences? reading,
  }) async {
    addTearDown(source.dispose);
    addTearDown(security.dispose);
    addTearDown(owner.dispose);
    await security.load();
    if (delay != null) {
      await security.run(
        () => security.session.setSecret(SecretKind.pin, '7241'),
      );
      await security.run(() => security.session.changePrivacy(delay: delay));
    }
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('es'),
        supportedLocales: AppStrings.supportedLocales,
        localizationsDelegates: AppStrings.delegates,
        builder: (_, child) => ValueListenableBuilder<SecurityController>(
          valueListenable: owner,
          builder: (_, controller, _) => PrivacyGate(
            controller: controller,
            child: reading == null
                ? child!
                : ReadingScope(preferences: reading, child: child!),
          ),
        ),
        home: const Scaffold(),
      ),
    );
    await tester.pumpAndSettle();
    navigator = Navigator.of(tester.element(find.byType(Scaffold)));
    unawaited(
      navigator.push<void>(
        MaterialPageRoute(
          builder: (_) => ValueListenableBuilder<_Archive>(
            valueListenable: source,
            builder: (_, library, _) => BackupPage(
              library: library,
              onChanged: () => library.changes++,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    strings = tester.element(find.byType(BackupPage)).l10n;
    final pick = find.text(
      exporting
          ? strings.createBackup
          : legacy
          ? strings.backupRecoverText
          : strings.restoreBackup,
    );
    await tester.ensureVisible(pick);
    await tester.pumpAndSettle();
    await tester.tap(pick);
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
  }

  Future<void> frames() async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pump();
  }

  Future<void> cover() async {
    unawaited(
      navigator.push<void>(
        MaterialPageRoute(
          builder: (_) => const Scaffold(body: Text('other route')),
        ),
      ),
    );
    await frames();
  }

  Future<void> lockAndUnlock() async {
    security.lockNow();
    await frames();
    expect(security.sealed, isTrue);
    expect(await security.run(() => security.session.unlock('7241')), isTrue);
    await frames();
  }

  Future<void> preview() async {
    archive.reading.complete();
    await frames();
    expect(find.byType(AlertDialog), findsOneWidget);
  }

  Future<void> approve() async {
    await tester.tap(
      find.text(legacy ? strings.backupRecoverConfirm : strings.restore),
    );
    await frames();
    expect(archive.decisions, [true]);
  }

  void noDialog() {
    expect(find.byType(AlertDialog, skipOffstage: false), findsNothing);
    expect(find.byType(SnackBar, skipOffstage: false), findsNothing);
    expect(archive.decisions, [false]);
    expect(archive.writes, 0);
    expect(archive.changes, 0);
    expect(tester.takeException(), isNull);
  }
}

void main() {
  testWidgets('locking cancels a pending export even after unlock', (
    tester,
  ) async {
    final f = _Flow(tester, false);
    await f.start(exporting: true);
    await f.lockAndUnlock();
    f.archive.reading.complete();
    await f.frames();
    expect(f.archive.writes, 0);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a same-frame incognito toggle cancels a pending export', (
    tester,
  ) async {
    final reading = ReadingPreferences(null);
    addTearDown(reading.dispose);
    final f = _Flow(tester, false);
    await f.start(exporting: true, reading: reading);
    // The scope rebuild will only see the final, non-private value.
    await reading.update(incognito: true);
    await reading.update(incognito: false);
    f.archive.reading.complete();
    await f.frames();
    expect(f.archive.writes, 0);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final legacy in [false, true]) {
    final action = legacy ? 'legacy text' : 'restore';
    testWidgets('$action declines a preview during the exit animation', (
      tester,
    ) async {
      final f = _Flow(tester, legacy);
      await f.start();
      final list = find.descendant(
        of: find.byType(BackupPage),
        matching: find.byType(Scrollable),
      );
      for (final entry in [
        f.strings.createBackup,
        f.strings.restoreBackup,
        f.strings.backupRecoverText,
      ]) {
        // The busy page is still scrollable. Inspect each action on screen
        // while the picker is pending, including tiles evicted above it.
        final label = find.text(entry);
        await tester.scrollUntilVisible(
          label,
          entry == f.strings.createBackup ? -200 : 200,
          scrollable: list,
        );
        await tester.pump();
        expect(
          tester.getSemantics(label),
          isSemantics(isEnabled: false, hasTapAction: false),
        );
      }
      expect(f.archive.decisions, isEmpty);
      f.navigator.pop();
      await tester.pump();
      expect(find.byType(BackupPage), findsOneWidget);
      f.archive.reading.complete();
      await f.frames();
      f.noDialog();
    });

    testWidgets('$action never pushes a late preview above a new route', (
      tester,
    ) async {
      final f = _Flow(tester, legacy);
      await f.start();
      await f.cover();
      f.archive.reading.complete();
      await f.frames();
      expect(find.text('other route'), findsOneWidget);
      f.noDialog();
    });

    testWidgets('$action never resumes a pick after leaving and returning', (
      tester,
    ) async {
      final f = _Flow(tester, legacy);
      await f.start();
      await f.cover();
      f.navigator.pop();
      await f.frames();
      f.archive.reading.complete();
      await f.frames();
      f.noDialog();
    });

    testWidgets('$action cancels an open decision when the library changes', (
      tester,
    ) async {
      final f = _Flow(tester, legacy);
      await f.start();
      await f.preview();
      f.source.value = _Archive();
      await f.frames();
      f.noDialog();
      expect(f.source.value.changes, 0);
    });

    testWidgets('$action closes only its own review when covered', (
      tester,
    ) async {
      final f = _Flow(tester, legacy);
      await f.start();
      await f.preview();
      await f.cover();
      expect(find.text('other route'), findsOneWidget);
      f.navigator.pop();
      await f.frames();
      expect(find.byType(BackupPage), findsOneWidget);
      f.noDialog();
    });

    testWidgets('$action discards the picker from an earlier unlock', (
      tester,
    ) async {
      final f = _Flow(tester, legacy);
      await f.start();
      await f.lockAndUnlock();
      f.archive.reading.complete();
      await f.frames();
      f.noDialog();
    });

    testWidgets('$action does not revive approval after a lock', (
      tester,
    ) async {
      final f = _Flow(tester, legacy);
      await f.start();
      await f.preview();
      await f.lockAndUnlock();
      f.noDialog();
    });

    for (final delay in [null, LockDelay.minute]) {
      testWidgets(
        '$action allows a picker pause without an actual lock ($delay)',
        (tester) async {
          final f = _Flow(tester, legacy);
          await f.start(delay: delay);
          f.security.background();
          await f.frames();
          f.security.resume();
          await f.frames();
          expect(f.security.sealed, isFalse);
          await f.preview();
          await f.approve();
          f.archive.saving.complete();
          await f.frames();
          expect(f.archive.changes, 1);
          expect(f.archive.writes, 1);
          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets('$action waits for a temporarily covered picker to resume', (
      tester,
    ) async {
      final f = _Flow(tester, legacy);
      await f.start(delay: LockDelay.minute);
      f.security.background();
      await f.frames();
      f.archive.reading.complete();
      await f.frames();
      expect(find.byType(AlertDialog, skipOffstage: false), findsNothing);
      expect(f.archive.decisions, isEmpty);
      f.security.resume();
      await f.frames();
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.tap(find.text(f.strings.cancel));
      await f.frames();
      f.noDialog();
    });

    testWidgets('$action cancels a picker whose lock grace expires', (
      tester,
    ) async {
      final f = _Flow(tester, legacy);
      await f.start(delay: LockDelay.minute);
      f.security.background();
      f.archive.reading.complete();
      await f.frames();
      f.elapsed = const Duration(minutes: 2);
      f.security.resume();
      await f.frames();
      expect(f.security.sealed, isTrue);
      expect(
        await f.security.run(() => f.security.session.unlock('7241')),
        isTrue,
      );
      await f.frames();
      f.noDialog();
    });

    testWidgets('$action drops a review when the security owner changes', (
      tester,
    ) async {
      final f = _Flow(tester, legacy);
      await f.start();
      await f.preview();
      final next = f.controller();
      addTearDown(next.dispose);
      await next.load();
      f.owner.value = next;
      await f.frames();
      f.noDialog();
    });

    testWidgets('$action delivers an approved commit after Back once', (
      tester,
    ) async {
      final f = _Flow(tester, legacy);
      await f.start();
      await f.preview();
      await f.approve();
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(f.archive.changes, 0);
      f.navigator.pop();
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
      expect(find.byType(BackupPage, skipOffstage: false), findsNothing);
      f.archive.saving.complete();
      await f.frames();
      expect(f.archive.writes, 1);
      expect(f.archive.changes, 1);
      expect(find.byType(SnackBar), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('$action does not reopen a picker after a library swap', (
      tester,
    ) async {
      final f = _Flow(tester, legacy);
      await f.start();
      f.source.value = _Archive();
      await f.frames();
      f.source.value = f.archive;
      await f.frames();
      f.archive.reading.complete();
      await f.frames();
      f.noDialog();
    });

    testWidgets('$action delivers a commit to the original owner only', (
      tester,
    ) async {
      final f = _Flow(tester, legacy);
      await f.start();
      await f.preview();
      await f.approve();
      f.source.value = _Archive();
      await f.frames();
      f.archive.saving.complete();
      await f.frames();
      expect(f.archive.writes, 1);
      expect(f.archive.changes, 1);
      expect(f.source.value.changes, 0);
      expect(find.byType(SnackBar), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('$action reports a committed change silently after lock', (
      tester,
    ) async {
      final f = _Flow(tester, legacy);
      await f.start();
      await f.preview();
      await f.approve();
      await f.lockAndUnlock();
      f.archive.saving.complete();
      await f.frames();
      expect(f.archive.changes, 1);
      expect(f.archive.writes, 1);
      expect(find.byType(SnackBar), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('$action drops a stale error after lock', (tester) async {
      final f = _Flow(tester, legacy);
      await f.start();
      await f.preview();
      await f.approve();
      await f.lockAndUnlock();
      f.archive.fail = true;
      f.archive.saving.complete();
      await f.frames();
      expect(f.archive.changes, 0);
      expect(find.byType(SnackBar), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
}
